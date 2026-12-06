package scanner

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"uuid"

	"vvideo/internal/config"
	"vvideo/internal/library"
	"vvideo/internal/storage"
)

// stageSchema is the disposable per-scan database. baseline holds the
// directory's published entries in native columns (avoiding per-row gob
// serialization), observation both listing passes, delta only the entries
// that changed, and walk the subdirectories still to visit.
const stageSchema = `
CREATE TABLE baseline(
	name TEXT PRIMARY KEY,
	id TEXT UNIQUE,
	version TEXT NOT NULL,
	kind TEXT NOT NULL,
	fingerprint TEXT NOT NULL,
	size INTEGER NOT NULL,
	mtime INTEGER NOT NULL,
	effective_time INTEGER NOT NULL,
	state TEXT NOT NULL,
	present INTEGER NOT NULL,
	missing_streak INTEGER NOT NULL,
	missing_epoch INTEGER NOT NULL,
	observed_round INTEGER NOT NULL
);
CREATE TABLE observation(
	pass INTEGER,
	name TEXT,
	fingerprint TEXT,
	kind TEXT,
	size INTEGER,
	mtime INTEGER,
	directory INTEGER,
	PRIMARY KEY(pass,name)
);
CREATE TABLE delta(
	id TEXT PRIMARY KEY,
	name TEXT NOT NULL,
	version TEXT NOT NULL,
	kind TEXT NOT NULL,
	fingerprint TEXT NOT NULL,
	size INTEGER NOT NULL,
	mtime INTEGER NOT NULL,
	effective_time INTEGER NOT NULL,
	state TEXT NOT NULL,
	present INTEGER NOT NULL,
	missing_streak INTEGER NOT NULL,
	missing_epoch INTEGER NOT NULL,
	observed_round INTEGER NOT NULL,
	new_version INTEGER NOT NULL
);
CREATE TABLE walk(parent INTEGER,name TEXT,relative TEXT,identity TEXT,PRIMARY KEY(parent,name));
`

// stage is a scan's scratch database on local disk. It may use unsafe
// durability settings because it is deleted after the scan and on restart.
type stage struct {
	db   *sql.DB
	path string
}

// newStage opens a stage under the storage directory. The namespace hashes the
// database path, so only stages left by an interrupted scan of this database
// are removed.
func newStage(ctx context.Context, storageDir string) (*stage, error) {
	database := filepath.Join(storageDir, config.DatabaseFile)
	dir := filepath.Join(config.StageDir(storageDir), fmt.Sprintf("%x", sha256.Sum256([]byte(database))))
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	// The database-owner lock excludes another scan for this storage path.
	// Remove only disposable stages in this storage-specific namespace.
	directory, err := os.Open(dir)
	if err != nil {
		return nil, err
	}
	for {
		if ctx.Err() != nil {
			return nil, errors.Join(ctx.Err(), directory.Close())
		}
		batch, readErr := directory.ReadDir(storage.BatchSize)
		for _, entry := range batch {
			stem, ok := strings.CutSuffix(entry.Name(), ".sqlite")
			if !ok || entry.IsDir() || entry.Type()&os.ModeSymlink != 0 {
				continue
			}
			if _, err := uuid.Parse(stem); err != nil {
				continue
			}
			if err := os.Remove(filepath.Join(dir, entry.Name())); err != nil && !errors.Is(err, os.ErrNotExist) {
				return nil, errors.Join(err, directory.Close())
			}
		}
		if errors.Is(readErr, io.EOF) {
			break
		}
		if readErr != nil {
			return nil, errors.Join(readErr, directory.Close())
		}
	}
	if err := directory.Close(); err != nil {
		return nil, err
	}
	path := filepath.Join(dir, uuid.New().String()+".sqlite")
	// Set private permissions at creation, before SQLite writes media names.
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return nil, err
	}
	if err := file.Close(); err != nil {
		return nil, errors.Join(err, os.Remove(path))
	}
	db, err := sql.Open("sqlite", path+"?_pragma=synchronous(OFF)&_pragma=journal_mode(OFF)&_pragma=temp_store(MEMORY)")
	if err != nil {
		return nil, errors.Join(err, os.Remove(path))
	}
	db.SetMaxOpenConns(1)
	_, err = db.ExecContext(ctx, stageSchema)
	if err != nil {
		return nil, errors.Join(err, db.Close(), os.Remove(path))
	}
	return &stage{db: db, path: path}, nil
}

// Close closes and deletes the stage database.
func (s *stage) Close() error { return errors.Join(s.db.Close(), os.Remove(s.path)) }

// Reset clears everything but the walk table before the next directory.
func (s *stage) Reset(ctx context.Context) error {
	_, err := s.db.ExecContext(ctx, "DELETE FROM baseline;DELETE FROM observation;DELETE FROM delta;")
	return err
}

// baseline stages a batch of the directory's published entries.
func (s *stage) baseline(ctx context.Context, es []library.Entry) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	stmt, err := tx.PrepareContext(ctx, `INSERT INTO baseline(
		name,id,version,kind,fingerprint,size,mtime,effective_time,state,present,missing_streak,missing_epoch,observed_round
	) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)`)
	if err != nil {
		return err
	}
	defer stmt.Close()
	for _, e := range es {
		if _, err = stmt.ExecContext(ctx,
			e.Name, e.ID, e.Version, e.Kind, e.Fingerprint, e.Size, e.Mtime,
			e.EffectiveTime, e.State, e.Present, e.MissingStreak, e.MissingEpoch, e.ObservedRound,
		); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// observe stages one page of a listing pass.
func (s *stage) observe(ctx context.Context, pass int, es []Attributes) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	stmt, err := tx.PrepareContext(ctx, "INSERT INTO observation VALUES(?,?,?,?,?,?,?)")
	if err != nil {
		return err
	}
	defer stmt.Close()
	for _, a := range es {
		if _, err = stmt.ExecContext(ctx, pass, a.Name, a.Fingerprint, a.Kind, a.Size, a.Mtime, a.Directory); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// equal reports whether both listing passes saw exactly the same entries.
func (s *stage) equal(ctx context.Context) (bool, error) {
	var c1, c2 int
	if err := s.db.QueryRowContext(ctx, `SELECT
		(SELECT count(*) FROM observation WHERE pass=1),
		(SELECT count(*) FROM observation WHERE pass=2)`).Scan(&c1, &c2); err != nil {
		return false, err
	}
	if c1 != c2 {
		return false, nil
	}
	var mismatch bool
	err := s.db.QueryRowContext(ctx, `SELECT EXISTS(
		SELECT 1 FROM observation a
		LEFT JOIN observation b ON b.pass=2 AND b.name=a.name
		WHERE a.pass=1 AND (
			b.name IS NULL OR a.fingerprint!=b.fingerprint OR a.kind!=b.kind
			OR a.size!=b.size OR a.mtime!=b.mtime OR a.directory!=b.directory
		)
	)`).Scan(&mismatch)
	return !mismatch, err
}

// putDeltaBatch inserts a batch of changed/new entries into the delta table in
// a single stage transaction.
func (s *stage) putDeltaBatch(ctx context.Context, es []library.Entry) error {
	if len(es) == 0 {
		return nil
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	stmt, err := tx.PrepareContext(ctx, `INSERT INTO delta(
		id,name,version,kind,fingerprint,size,mtime,effective_time,state,present,missing_streak,missing_epoch,observed_round,new_version
	) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)`)
	if err != nil {
		return err
	}
	defer stmt.Close()
	for _, e := range es {
		if _, err = stmt.ExecContext(ctx,
			e.ID, e.Name, e.Version, e.Kind, e.Fingerprint, e.Size, e.Mtime,
			e.EffectiveTime, e.State, e.Present, e.MissingStreak, e.MissingEpoch, e.ObservedRound, e.NewVersion,
		); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// mergeOptions configures how observation pass 2 is compared against baseline.
type mergeOptions struct {
	ignored   func(string) bool
	hasIgnore bool
	force     bool
	resolve   func(string) (string, error)
}

// merge compares the second listing pass with the baseline using indexed SQL
// joins and stages ONLY the changed or added entries into delta. It returns
// the number of delta entries; zero means the directory needs no publication.
func (s *stage) merge(ctx context.Context, d library.Directory, options mergeOptions) (int64, error) {
	known, err := s.mergeBaseline(ctx, d, options)
	if err != nil {
		return 0, err
	}
	added, err := s.mergeNew(ctx, d, options.resolve)
	if err != nil {
		return 0, err
	}
	return known + added, nil
}

// mergeBaseline finds only baseline entries that differ from observation pass 2
// and stages them into delta in batches. Unchanged rows are skipped in SQL.
func (s *stage) mergeBaseline(ctx context.Context, d library.Directory, options mergeOptions) (int64, error) {
	var changed int64
	after := ""
	forceInt := 0
	if options.force {
		forceInt = 1
	}
	absentFilter := "b.present!=0"
	if options.hasIgnore {
		absentFilter = "(b.present!=0 OR b.state!='ignored')"
	}
	query := `SELECT b.id,b.version,b.name,b.kind,b.fingerprint,b.size,b.mtime,
			b.effective_time,b.state,b.present,b.missing_streak,b.missing_epoch,b.observed_round,
			o.name IS NOT NULL,coalesce(o.fingerprint,''),coalesce(o.kind,''),coalesce(o.size,0),coalesce(o.mtime,0)
		FROM baseline b
		LEFT JOIN observation o ON o.pass=2 AND o.directory=0 AND o.name=b.name
		WHERE b.id>? AND (
			(o.name IS NULL AND ` + absentFilter + `)
			OR (o.name IS NOT NULL AND (?!=0 OR b.fingerprint!=o.fingerprint OR b.present=0 OR b.state!='visible'))
		)
		ORDER BY b.id LIMIT ?`

	type diffRow struct {
		entry library.Entry
		found bool
		attr  Attributes
	}
	for {
		rows, err := s.db.QueryContext(ctx, query, after, forceInt, storage.BatchSize)
		batch, err := storage.Collect(rows, err, func(rows *sql.Rows) (diffRow, error) {
			var r diffRow
			r.entry.DirectoryID = d.ID
			r.entry.LibraryID = d.LibraryID
			err := rows.Scan(
				&r.entry.ID, &r.entry.Version, &r.entry.Name, &r.entry.Kind, &r.entry.Fingerprint,
				&r.entry.Size, &r.entry.Mtime, &r.entry.EffectiveTime, &r.entry.State,
				&r.entry.Present, &r.entry.MissingStreak, &r.entry.MissingEpoch, &r.entry.ObservedRound,
				&r.found, &r.attr.Fingerprint, &r.attr.Kind, &r.attr.Size, &r.attr.Mtime,
			)
			r.attr.Name = r.entry.Name
			return r, err
		})
		if err != nil || len(batch) == 0 {
			return changed, err
		}
		deltas := make([]library.Entry, 0, len(batch))
		for _, r := range batch {
			after = r.entry.ID
			e := r.entry
			origState, origPresent := e.State, e.Present
			var rowChanged bool
			if !r.found {
				e.Present = false
				if options.ignored(e.Name) {
					e.State = "ignored"
					e.MissingStreak = 0
				}
				rowChanged = e.State != origState || e.Present != origPresent
			} else {
				e.Present, e.State, e.MissingStreak, e.ObservedRound = true, "visible", 0, 0
				if e.Fingerprint != r.attr.Fingerprint || options.force {
					e = changedEntry(d, e.ID, r.attr)
					rowChanged = true
				} else if e.State != origState || e.Present != origPresent {
					rowChanged = true
				}
			}
			if rowChanged {
				deltas = append(deltas, e)
			}
		}
		if err := s.putDeltaBatch(ctx, deltas); err != nil {
			return 0, err
		}
		changed += int64(len(deltas))
	}
}

// mergeNew stages a new version for every file of the second pass that is
// not in the baseline, in batched stage transactions.
func (s *stage) mergeNew(ctx context.Context, d library.Directory, resolve func(string) (string, error)) (int64, error) {
	var added int64
	after := ""
	for {
		rows, err := s.db.QueryContext(ctx, `SELECT o.name,o.fingerprint,o.kind,o.size,o.mtime
			FROM observation o
			LEFT JOIN baseline b ON b.name=o.name
			WHERE o.pass=2 AND o.directory=0 AND b.id IS NULL AND o.name>?
			ORDER BY o.name LIMIT ?`, after, storage.BatchSize)
		batch, err := storage.Collect(rows, err, func(rows *sql.Rows) (Attributes, error) {
			var a Attributes
			return a, rows.Scan(&a.Name, &a.Fingerprint, &a.Kind, &a.Size, &a.Mtime)
		})
		if err != nil || len(batch) == 0 {
			return added, err
		}
		deltas := make([]library.Entry, 0, len(batch))
		for _, a := range batch {
			after = a.Name
			id, err := resolve(a.Name)
			if err != nil {
				return 0, err
			}
			deltas = append(deltas, changedEntry(d, id, a))
		}
		if err := s.putDeltaBatch(ctx, deltas); err != nil {
			return 0, err
		}
		added += int64(len(deltas))
	}
}

// changedEntry is a new version of a file in d, with attributes a.
func changedEntry(d library.Directory, id string, a Attributes) library.Entry {
	return library.Entry{
		ID: id, Version: uuid.New().String(), DirectoryID: d.ID, LibraryID: d.LibraryID,
		Name: a.Name, Kind: a.Kind, Fingerprint: a.Fingerprint, Size: a.Size,
		Mtime: a.Mtime, EffectiveTime: a.Mtime, State: "visible", Present: true, NewVersion: true,
	}
}

// deltaEntries reads up to storage.BatchSize staged delta entries ordered by ID.
func (s *stage) deltaEntries(ctx context.Context, d library.Directory) ([]library.Entry, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT id,name,version,kind,fingerprint,size,mtime,
		effective_time,state,present,missing_streak,missing_epoch,observed_round,new_version
		FROM delta ORDER BY id LIMIT ?`, storage.BatchSize+1)
	return storage.Collect(rows, err, func(rows *sql.Rows) (library.Entry, error) {
		var e library.Entry
		e.DirectoryID = d.ID
		e.LibraryID = d.LibraryID
		return e, rows.Scan(
			&e.ID, &e.Name, &e.Version, &e.Kind, &e.Fingerprint, &e.Size, &e.Mtime,
			&e.EffectiveTime, &e.State, &e.Present, &e.MissingStreak, &e.MissingEpoch,
			&e.ObservedRound, &e.NewVersion,
		)
	})
}

// materializeMerged applies delta onto baseline in the scratch database so a
// full generation build can page all entries without extra copies.
func (s *stage) materializeMerged(ctx context.Context) error {
	_, err := s.db.ExecContext(ctx, `INSERT OR REPLACE INTO baseline(
		name,id,version,kind,fingerprint,size,mtime,effective_time,state,present,missing_streak,missing_epoch,observed_round
	) SELECT name,id,version,kind,fingerprint,size,mtime,effective_time,state,present,missing_streak,missing_epoch,observed_round FROM delta`)
	return err
}

// merged pages the materialized next generation by media ID, marking rows whose
// version was created by this scan.
func (s *stage) merged(ctx context.Context, d library.Directory, after string) ([]library.Entry, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT b.id,b.name,b.version,b.kind,b.fingerprint,b.size,b.mtime,
		b.effective_time,b.state,b.present,b.missing_streak,b.missing_epoch,b.observed_round,
		coalesce(dl.new_version,0)
		FROM baseline b
		LEFT JOIN delta dl ON dl.id=b.id
		WHERE b.id>? ORDER BY b.id LIMIT ?`, after, storage.BatchSize)
	return storage.Collect(rows, err, func(rows *sql.Rows) (library.Entry, error) {
		var e library.Entry
		e.DirectoryID = d.ID
		e.LibraryID = d.LibraryID
		return e, rows.Scan(
			&e.ID, &e.Name, &e.Version, &e.Kind, &e.Fingerprint, &e.Size, &e.Mtime,
			&e.EffectiveTime, &e.State, &e.Present, &e.MissingStreak, &e.MissingEpoch,
			&e.ObservedRound, &e.NewVersion,
		)
	})
}

// queueSubdirectories adds the subdirectories of d seen in the second pass
// to the walk, recording each one's relative path and fingerprint.
func (s *stage) queueSubdirectories(ctx context.Context, d library.Directory) error {
	_, err := s.db.ExecContext(ctx, `INSERT INTO walk(parent,name,relative,identity)
		SELECT ?,name,CASE WHEN ?='.' THEN name ELSE ?||'/'||name END,fingerprint
		FROM observation WHERE pass=2 AND directory=1`, d.ID, d.Relative, d.Relative)
	return err
}

// nextSubdirectory returns the first queued subdirectory of parent named after
// after, or sql.ErrNoRows when none is left.
func (s *stage) nextSubdirectory(ctx context.Context, parent int64, after string) (name, relative, identity string, err error) {
	err = s.db.QueryRowContext(ctx, "SELECT name,relative,identity FROM walk WHERE parent=? AND name>? ORDER BY name LIMIT 1", parent, after).Scan(&name, &relative, &identity)
	return name, relative, identity, err
}

// forgetSubdirectories drops parent's walk rows once all were visited. A
// failure only leaves rows behind until the stage is deleted.
func (s *stage) forgetSubdirectories(ctx context.Context, parent int64) {
	s.db.ExecContext(ctx, "DELETE FROM walk WHERE parent=?", parent)
}

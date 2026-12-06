// Package library is the published media index: libraries, directories, media
// versions, cursor-paged listings and album anchors.
package library

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"time"
	"uuid"

	"vvideo/internal/config"
	"vvideo/internal/storage"
)

var (
	// ErrConflict means the client's cursor or version no longer matches the
	// published index; it relocates by anchor and retries.
	ErrConflict = errors.New("directory revision changed; relocate by anchor")
	// ErrUnavailable marks media or directories that are hidden, missing or
	// belong to an unmounted root.
	ErrUnavailable = errors.New("media or directory unavailable")
	// ErrInvalid marks malformed client input such as a bad cursor or sort.
	ErrInvalid = errors.New("invalid request")
)

const (
	// maxDepth bounds ancestor walks so a corrupted parent chain cannot loop.
	maxDepth = 1024
	// StabilityDelay is how long a new file version must keep the same
	// fingerprint before it is probed, so files still being copied are not.
	StabilityDelay = 60 * time.Second
)

// Library is one configured media root.
type Library struct {
	Cover       []CoverItem `json:"-"`
	ID          string      `json:"id"`
	Name        string      `json:"name"`
	Root        string      `json:"-"`
	Identity    string      `json:"-"`
	DirectoryID int64       `json:"directory_id"`
	Healthy     bool        `json:"healthy"`
}

// Directory is one indexed directory. Generation counts published listings;
// Revision changes whenever the visible order changes, invalidating cursors.
type Directory struct {
	Cover      []CoverItem `json:"-"`
	ID         int64       `json:"id"`
	LibraryID  string      `json:"library_id"`
	ParentID   int64       `json:"parent_id"`
	Relative   string      `json:"-"`
	Name       string      `json:"name"`
	Identity   string      `json:"-"`
	Generation int64       `json:"generation"`
	Revision   int64       `json:"revision"`
	State      string      `json:"state"`
}

// Entry holds one immutable file version and its published directory membership.
type Entry struct {
	ID             string `json:"id"`
	Version        string `json:"version"`
	DirectoryID    int64  `json:"directory_id"`
	LibraryID      string `json:"library_id"`
	Name           string `json:"name"`
	Kind           string `json:"kind"`
	Size           int64  `json:"size"`
	Mtime          int64  `json:"mtime"`
	Fingerprint    string `json:"-"`
	Width          int    `json:"width"`
	Height         int    `json:"height"`
	Rotation       int    `json:"rotation"`
	DurationMS     int64  `json:"duration_ms"`
	EffectiveTime  int64  `json:"effective_time"`
	CapturedRaw    string `json:"captured_raw"`
	CapturedSource string `json:"captured_source"`
	Status         string `json:"status"`
	Error          string `json:"error"`
	State          string `json:"state"`
	// The remaining fields are scanner bookkeeping and never leave the server.
	Present                                    bool  `json:"-"`
	MissingStreak, MissingEpoch, ObservedRound int64 `json:"-"`
	// NewVersion marks an entry whose version row is created by this build.
	NewVersion bool `json:"-"`
}

// Index reads and writes the published index in Store.
type Index struct{ Store *storage.Store }

// Register marks the configured media roots active, creating a library and its
// root directory for each new root, and deactivates roots no longer configured.
func (i *Index) Register(ctx context.Context, c config.Config) error {
	return i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, "UPDATE libraries SET active=0"); err != nil {
			return err
		}
		for _, root := range c.Media {
			id := uuid.New().String()
			if _, err := tx.ExecContext(ctx, "INSERT INTO libraries(id,root,name) VALUES(?,?,?) ON CONFLICT(root) DO UPDATE SET active=1", id, root, filepath.Base(root)); err != nil {
				return err
			}
			if err := tx.QueryRowContext(ctx, "SELECT id FROM libraries WHERE root=?", root).Scan(&id); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, "INSERT INTO directories(library_id,relative,name) VALUES(?,'.',?) ON CONFLICT(library_id,relative) DO NOTHING", id, filepath.Base(root)); err != nil {
				return err
			}
		}
		return nil
	})
}

// Libraries lists the active libraries by name.
func (i *Index) Libraries(ctx context.Context) ([]Library, error) {
	tx, err := i.Store.BeginRead(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	rows, err := tx.QueryContext(ctx, "SELECT l.id,l.name,l.root,l.identity,d.id,l.healthy FROM libraries l JOIN directories d ON d.library_id=l.id AND d.relative='.' WHERE l.active=1 ORDER BY l.name,l.id LIMIT 200")
	libs, err := storage.Collect(rows, err, func(rows *sql.Rows) (Library, error) {
		var l Library
		return l, rows.Scan(&l.ID, &l.Name, &l.Root, &l.Identity, &l.DirectoryID, &l.Healthy)
	})
	if err != nil {
		return nil, err
	}
	for n := range libs {
		if libs[n].Cover, err = coverIDs(ctx, tx, libs[n].DirectoryID); err != nil {
			return nil, err
		}
	}
	return libs, tx.Commit()
}

// directoryColumns selects a directory row d for scanDirectory.
const directoryColumns = `d.id,d.library_id,coalesce(d.parent_id,0),d.relative,d.name,d.identity,d.generation,d.revision,d.state`

// scanDirectory scans one row selected with directoryColumns.
func scanDirectory(row interface{ Scan(...any) error }) (Directory, error) {
	var d Directory
	err := row.Scan(&d.ID, &d.LibraryID, &d.ParentID, &d.Relative, &d.Name, &d.Identity, &d.Generation, &d.Revision, &d.State)
	return d, err
}

// scanDirectoryRow is scanDirectory for storage.Collect.
func scanDirectoryRow(rows *sql.Rows) (Directory, error) { return scanDirectory(rows) }

// Directory reads one directory row, whatever its state.
func (i *Index) Directory(ctx context.Context, id int64) (Directory, error) {
	return scanDirectory(i.Store.QueryRow(ctx, "SELECT "+directoryColumns+" FROM directories d WHERE d.id=?", id))
}

// Visible returns ErrUnavailable unless the directory and all its ancestors
// are visible and its library is active.
func (i *Index) Visible(ctx context.Context, id int64) error {
	tx, err := i.Store.BeginRead(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	return visible(ctx, tx, id)
}

// visible checks the chain in the same snapshot as the listing it protects.
func visible(ctx context.Context, tx *sql.Tx, id int64) error {
	var ok bool
	err := tx.QueryRowContext(ctx, `WITH RECURSIVE chain(id,parent_id,library_id,state,depth) AS (
		SELECT id,parent_id,library_id,state,1 FROM directories WHERE id=?
		UNION ALL
		SELECT d.id,d.parent_id,d.library_id,d.state,c.depth+1
		FROM chain c JOIN directories d ON d.id=c.parent_id WHERE c.state='visible' AND c.depth<?
	)
	SELECT EXISTS(SELECT 1 FROM chain c JOIN libraries l ON l.id=c.library_id
		WHERE c.parent_id IS NULL AND c.state='visible' AND l.active=1)`, id, maxDepth).Scan(&ok)
	if err == nil && !ok {
		return ErrUnavailable
	}
	return err
}

// Path returns the directories from the library root down to id, after
// checking that the whole chain is visible.
func (i *Index) Path(ctx context.Context, id int64) ([]Directory, error) {
	tx, err := i.Store.BeginRead(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	rows, err := tx.QueryContext(ctx, `WITH RECURSIVE chain(id,parent_id,library_id,state,depth) AS (
		SELECT id,parent_id,library_id,state,0 FROM directories WHERE id=?
		UNION ALL
		SELECT d.id,d.parent_id,d.library_id,d.state,c.depth+1
		FROM chain c JOIN directories d ON d.id=c.parent_id WHERE c.state='visible' AND c.depth<?
	)
	SELECT `+directoryColumns+`,l.active
	FROM chain c
	JOIN directories d ON d.id=c.id
	JOIN libraries l ON l.id=d.library_id
	ORDER BY c.depth DESC`, id, maxDepth)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	path := []Directory{}
	for rows.Next() {
		var d Directory
		var active bool
		if err := rows.Scan(&d.ID, &d.LibraryID, &d.ParentID, &d.Relative, &d.Name, &d.Identity, &d.Generation, &d.Revision, &d.State, &active); err != nil {
			return nil, err
		}
		if !active || d.State != "visible" {
			return nil, ErrUnavailable
		}
		path = append(path, d)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if len(path) == 0 || path[0].ParentID != 0 {
		return nil, ErrUnavailable
	}
	return path, tx.Commit()
}

// ChildObservation describes one subdirectory found during a scan round.
type ChildObservation struct {
	Parent                   Directory
	Relative, Name, Identity string
	Round                    int64
}

// GenerationBatch contains a bounded part of one unpublished generation.
type GenerationBatch struct {
	Directory  Directory
	Generation int64
	Entries    []Entry
	ObservedAt time.Time
}

// Publication describes a fully staged generation and its filesystem check.
type Publication struct {
	Directory  Directory
	Generation int64
	Identity   string
	Round      int64
	Validate   func() error
}

// DeltaPublication applies at most storage.BatchSize changed entries atomically
// to an already-published directory generation without copying unchanged rows.
type DeltaPublication struct {
	Directory  Directory
	Entries    []Entry
	Identity   string
	Round      int64
	ObservedAt time.Time
	Validate   func() error
}

// Child records a subdirectory observed in round under parent, creating it or
// making it visible again, and returns its current row.
func (i *Index) Child(ctx context.Context, observation ChildObservation) (Directory, error) {
	parent, relative, name, identity, round := observation.Parent, observation.Relative, observation.Name, observation.Identity, observation.Round
	var id int64
	err := i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, "INSERT INTO directories(library_id,parent_id,relative,name,identity,observed_round) VALUES(?,?,?,?,?,?) ON CONFLICT(library_id,relative) DO UPDATE SET observed_round=excluded.observed_round,state='visible',missing_streak=0", parent.LibraryID, parent.ID, relative, name, identity, round); err != nil {
			return err
		}
		return tx.QueryRowContext(ctx, "SELECT id FROM directories WHERE library_id=? AND relative=?", parent.LibraryID, relative).Scan(&id)
	})
	if err != nil {
		return Directory{}, err
	}
	return i.Directory(ctx, id)
}

const entryColumns = `e.media_id,e.version,e.directory_id,d.library_id,e.name,e.kind,v.size,e.mtime,v.fingerprint,v.width,v.height,v.rotation,v.duration_ms,e.effective_time,v.captured_raw,v.captured_source,v.status,v.error,e.state,e.present,e.missing_streak,e.missing_epoch,e.observed_round`

// ScanEntry scans one row selected with entryColumns.
func ScanEntry(row interface{ Scan(...any) error }) (Entry, error) {
	var e Entry
	err := row.Scan(&e.ID, &e.Version, &e.DirectoryID, &e.LibraryID, &e.Name, &e.Kind, &e.Size, &e.Mtime, &e.Fingerprint, &e.Width, &e.Height, &e.Rotation, &e.DurationMS, &e.EffectiveTime, &e.CapturedRaw, &e.CapturedSource, &e.Status, &e.Error, &e.State, &e.Present, &e.MissingStreak, &e.MissingEpoch, &e.ObservedRound)
	return e, err
}

// Baseline pages the published entries of d by media ID, after the given ID,
// selecting only the fields needed for scan comparison and rebuilds.
func (i *Index) Baseline(ctx context.Context, d Directory, after string) ([]Entry, error) {
	rows, err := i.Store.Query(ctx, `SELECT e.media_id,e.version,e.name,e.kind,v.size,e.mtime,v.fingerprint,e.effective_time,e.state,e.present,e.missing_streak,e.missing_epoch,e.observed_round
		FROM entries e
		JOIN versions v ON v.media_id=e.media_id AND v.version=e.version
		WHERE e.directory_id=? AND e.generation=? AND e.media_id>?
		ORDER BY e.media_id LIMIT ?`, d.ID, d.Generation, after, storage.BatchSize)
	return storage.Collect(rows, err, func(rows *sql.Rows) (Entry, error) {
		var e Entry
		e.DirectoryID = d.ID
		e.LibraryID = d.LibraryID
		return e, rows.Scan(
			&e.ID, &e.Version, &e.Name, &e.Kind, &e.Size, &e.Mtime, &e.Fingerprint,
			&e.EffectiveTime, &e.State, &e.Present, &e.MissingStreak, &e.MissingEpoch, &e.ObservedRound,
		)
	})
}

// scanEntryRow is ScanEntry for storage.Collect.
func scanEntryRow(rows *sql.Rows) (Entry, error) { return ScanEntry(rows) }

// scanID scans a single integer ID column.
func scanID(rows *sql.Rows) (int64, error) {
	var id int64
	return id, rows.Scan(&id)
}

// Media returns the published, visible version of one media item.
func (i *Index) Media(ctx context.Context, id string) (Entry, error) {
	e, err := ScanEntry(i.Store.QueryRow(ctx, `SELECT `+entryColumns+` FROM media m JOIN directories d ON d.id=m.directory_id JOIN libraries l ON l.id=d.library_id JOIN entries e ON e.media_id=m.id AND e.directory_id=d.id AND e.generation=d.generation JOIN versions v ON v.media_id=e.media_id AND v.version=e.version WHERE m.id=? AND l.active=1 AND e.state='visible'`, id))
	if err != nil {
		return e, err
	}
	return e, i.Visible(ctx, e.DirectoryID)
}

// BeginBuild registers the next generation of d and returns its number. The
// generation stays invisible until Publish.
func (i *Index) BeginBuild(ctx context.Context, d Directory) (int64, error) {
	gen := d.Generation + 1
	err := i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, "INSERT INTO builds(directory_id,generation,base_generation,base_revision) VALUES(?,?,?,?)", d.ID, gen, d.Generation, d.Revision)
		return err
	})
	return gen, err
}

// AddBatch writes up to storage.BatchSize entries of an unpublished generation
// in one transaction, creating version rows and probe jobs for new versions.
func (i *Index) AddBatch(ctx context.Context, batch GenerationBatch) error {
	d, gen, entries, now := batch.Directory, batch.Generation, batch.Entries, batch.ObservedAt
	if len(entries) > storage.BatchSize {
		return errors.New("build batch exceeds limit")
	}
	var business int64
	for _, e := range entries {
		if e.NewVersion {
			business++
		}
	}
	return i.Store.Write(ctx, business, func(tx *sql.Tx) error {
		entry, err := tx.PrepareContext(ctx, `INSERT INTO entries(directory_id,generation,media_id,version,name,kind,effective_time,mtime,state,present,missing_streak,missing_epoch,observed_round) VALUES(?,?,?,?,?,?,(SELECT effective_time FROM versions WHERE media_id=? AND version=?),?,?,?,?,?,?)`)
		if err != nil {
			return err
		}
		defer entry.Close()
		media, err := tx.PrepareContext(ctx, `INSERT INTO media(id,directory_id,name) VALUES(?,?,?) ON CONFLICT(directory_id,name) DO NOTHING`)
		if err != nil {
			return err
		}
		defer media.Close()
		version, err := tx.PrepareContext(ctx, `INSERT INTO versions(media_id,version,fingerprint,size,mtime,kind,effective_time) VALUES(?,?,?,?,?,?,?)`)
		if err != nil {
			return err
		}
		defer version.Close()
		job, err := tx.PrepareContext(ctx, `INSERT INTO jobs(media_id,version,kind,parameters,due,first_observed,fingerprint) VALUES(?,?,'probe','',?,?,?) ON CONFLICT(media_id,version,kind,parameters) DO NOTHING`)
		if err != nil {
			return err
		}
		defer job.Close()
		for _, e := range entries {
			if e.NewVersion {
				if _, err = media.ExecContext(ctx, e.ID, d.ID, e.Name); err != nil {
					return err
				}
				if _, err = version.ExecContext(ctx, e.ID, e.Version, e.Fingerprint, e.Size, e.Mtime, e.Kind, e.EffectiveTime); err != nil {
					return err
				}
				if _, err = job.ExecContext(ctx, e.ID, e.Version, now.Add(StabilityDelay).UnixMilli(), now.UnixMilli(), e.Fingerprint); err != nil {
					return err
				}
			}
			if _, err = entry.ExecContext(ctx, d.ID, gen, e.ID, e.Version, e.Name, e.Kind, e.ID, e.Version, e.Mtime, e.State, e.Present, e.MissingStreak, e.MissingEpoch, e.ObservedRound); err != nil {
				return err
			}
		}
		return nil
	})
}

// ApplyDelta atomically applies up to storage.BatchSize entry changes to d's
// current generation in a single transaction, avoiding O(N) generation copies on
// small updates while preserving crash atomicity and cursor revision checks.
func (i *Index) ApplyDelta(ctx context.Context, pub DeltaPublication) error {
	d, entries, now := pub.Directory, pub.Entries, pub.ObservedAt
	if d.Generation <= 0 || len(entries) == 0 || len(entries) > storage.BatchSize {
		return errors.New("delta publication out of bounds")
	}
	if err := pub.Validate(); err != nil {
		return err
	}
	var business int64
	for _, e := range entries {
		if e.NewVersion {
			business++
		}
	}
	return i.Store.Write(ctx, business, func(tx *sql.Tx) error {
		var base int64
		if err := tx.QueryRowContext(ctx, "SELECT generation FROM directories WHERE id=?", d.ID).Scan(&base); err != nil {
			return err
		}
		if base != d.Generation {
			return ErrConflict
		}
		var (
			mediaStmt   *sql.Stmt
			versionStmt *sql.Stmt
			jobStmt     *sql.Stmt
			upsertEntry *sql.Stmt
			updateEntry *sql.Stmt
			err         error
		)
		if business > 0 {
			if mediaStmt, err = tx.PrepareContext(ctx, `INSERT INTO media(id,directory_id,name) VALUES(?,?,?) ON CONFLICT(directory_id,name) DO NOTHING`); err != nil {
				return err
			}
			defer mediaStmt.Close()
			if versionStmt, err = tx.PrepareContext(ctx, `INSERT INTO versions(media_id,version,fingerprint,size,mtime,kind,effective_time) VALUES(?,?,?,?,?,?,?)`); err != nil {
				return err
			}
			defer versionStmt.Close()
			if jobStmt, err = tx.PrepareContext(ctx, `INSERT INTO jobs(media_id,version,kind,parameters,due,first_observed,fingerprint) VALUES(?,?,'probe','',?,?,?) ON CONFLICT(media_id,version,kind,parameters) DO NOTHING`); err != nil {
				return err
			}
			defer jobStmt.Close()
			if upsertEntry, err = tx.PrepareContext(ctx, `INSERT INTO entries(directory_id,generation,media_id,version,name,kind,effective_time,mtime,state,present,missing_streak,missing_epoch,observed_round)
				VALUES(?,?,?,?,?,?,(SELECT effective_time FROM versions WHERE media_id=? AND version=?),?,?,?,?,?,?)
				ON CONFLICT(directory_id,generation,media_id) DO UPDATE SET
					version=excluded.version,name=excluded.name,kind=excluded.kind,
					effective_time=excluded.effective_time,mtime=excluded.mtime,
					state=excluded.state,present=excluded.present,
					missing_streak=excluded.missing_streak,missing_epoch=excluded.missing_epoch,
					observed_round=excluded.observed_round`); err != nil {
				return err
			}
			defer upsertEntry.Close()
		}
		if int64(len(entries)) > business {
			if updateEntry, err = tx.PrepareContext(ctx, `UPDATE entries SET state=?,present=?,missing_streak=?,missing_epoch=?,observed_round=? WHERE directory_id=? AND generation=? AND media_id=?`); err != nil {
				return err
			}
			defer updateEntry.Close()
		}
		for _, e := range entries {
			if e.NewVersion {
				if _, err = mediaStmt.ExecContext(ctx, e.ID, d.ID, e.Name); err != nil {
					return err
				}
				if _, err = versionStmt.ExecContext(ctx, e.ID, e.Version, e.Fingerprint, e.Size, e.Mtime, e.Kind, e.EffectiveTime); err != nil {
					return err
				}
				if _, err = jobStmt.ExecContext(ctx, e.ID, e.Version, now.Add(StabilityDelay).UnixMilli(), now.UnixMilli(), e.Fingerprint); err != nil {
					return err
				}
				if _, err = upsertEntry.ExecContext(ctx, d.ID, d.Generation, e.ID, e.Version, e.Name, e.Kind, e.ID, e.Version, e.Mtime, e.State, e.Present, e.MissingStreak, e.MissingEpoch, e.ObservedRound); err != nil {
					return err
				}
			} else {
				if _, err = updateEntry.ExecContext(ctx, e.State, e.Present, e.MissingStreak, e.MissingEpoch, e.ObservedRound, d.ID, d.Generation, e.ID); err != nil {
					return err
				}
			}
		}
		dirty := 0
		if business > 0 {
			dirty = 1
		}
		_, err = tx.ExecContext(ctx, "UPDATE directories SET revision=revision+1,identity=?,observed_round=?,state='visible',missing_streak=0,versions_dirty=max(versions_dirty,?) WHERE id=?", pub.Identity, pub.Round, dirty, d.ID)
		return err
	})
}

// Publish makes generation gen the visible listing of d. validate re-checks
// the directory on disk before the writer is taken; ErrConflict means another
// publication replaced d's generation first.
func (i *Index) Publish(ctx context.Context, publication Publication) error {
	d, gen, identity, round, validate := publication.Directory, publication.Generation, publication.Identity, publication.Round, publication.Validate
	// Filesystem work happens before taking the writer.
	if err := validate(); err != nil {
		return err
	}
	return i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		var base int64
		if err := tx.QueryRowContext(ctx, "SELECT generation FROM directories WHERE id=?", d.ID).Scan(&base); err != nil {
			return err
		}
		if base != d.Generation {
			return ErrConflict
		}
		dirty := 0
		if base > 0 {
			dirty = 1
		}
		// Each build batch reads the version's current sort key in its writer
		// transaction. Probe completion also updates unpublished memberships.
		// Publication therefore needs no directory-size UPDATE / comparison.
		if _, err := tx.ExecContext(ctx, "UPDATE directories SET generation=?,revision=revision+1,identity=?,observed_round=?,state='visible',missing_streak=0,versions_dirty=max(versions_dirty,?) WHERE id=?", gen, identity, round, dirty, d.ID); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, "DELETE FROM builds WHERE directory_id=? AND generation=?", d.ID, gen)
		return err
	})
}

// staleMemberships is true for a directory row d that still has unpublished
// or superseded memberships. Each branch is a primary-key range probe.
const staleMemberships = `(EXISTS(SELECT 1 FROM entries WHERE directory_id=d.id AND generation<d.generation)
 OR EXISTS(SELECT 1 FROM entries WHERE directory_id=d.id AND generation>d.generation)
 OR EXISTS(SELECT 1 FROM builds WHERE directory_id=d.id))`

// Cleanup removes only unpublished/old memberships in bounded, revalidated
// transactions. Version/history records remain available for diagnosis. A
// read-only check first keeps unchanged directories from costing commits.
func (i *Index) Cleanup(ctx context.Context, id int64) error {
	var stale bool
	err := i.Store.QueryRow(ctx, "SELECT "+staleMemberships+" FROM directories d WHERE d.id=?", id).Scan(&stale)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil || !stale {
		return err
	}
	for {
		n := int64(0)
		err := i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
			res, err := tx.ExecContext(ctx, `DELETE FROM entries WHERE (directory_id,generation,media_id) IN (SELECT e.directory_id,e.generation,e.media_id FROM entries e JOIN directories d ON d.id=e.directory_id WHERE e.directory_id=? AND e.generation!=d.generation LIMIT ?)`, id, storage.BatchSize)
			if err != nil {
				return err
			}
			n, err = res.RowsAffected()
			return err
		})
		if err != nil {
			return err
		}
		if n == 0 {
			break
		}
	}
	return i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, "DELETE FROM builds WHERE directory_id=?", id); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, "UPDATE directories SET versions_dirty=1 WHERE id=?", id)
		return err
	})
}

// Recover finishes work interrupted by a crash: it cleans directories with
// stale memberships and requeues running jobs.
func (i *Index) Recover(ctx context.Context) error {
	var after int64
	for {
		rows, err := i.Store.Query(ctx, "SELECT d.id FROM directories d WHERE d.id>? AND "+staleMemberships+" ORDER BY d.id LIMIT ?", after, storage.BatchSize)
		ids, err := storage.Collect(rows, err, scanID)
		if err != nil {
			return err
		}
		if len(ids) == 0 {
			break
		}
		for _, id := range ids {
			if err = i.Cleanup(ctx, id); err != nil {
				return err
			}
			after = id
		}
	}
	for {
		var changed int64
		if err := i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
			result, err := tx.ExecContext(ctx, "UPDATE jobs SET state='queued',lease=0 WHERE id IN (SELECT id FROM jobs WHERE state='running' LIMIT ?)", storage.BatchSize)
			if err != nil {
				return err
			}
			changed, err = result.RowsAffected()
			return err
		}); err != nil {
			return err
		}
		if changed == 0 {
			return nil
		}
	}
}

// ResolveID returns the stable media ID for name in directory, or a new ID if
// the name has never been indexed there.
func (i *Index) ResolveID(ctx context.Context, directory int64, name string) (string, error) {
	var id string
	err := i.Store.QueryRow(ctx, "SELECT id FROM media WHERE directory_id=? AND name=?", directory, name).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return uuid.New().String(), nil
	}
	return id, err
}

package library

import (
	"context"
	"database/sql"
	"errors"

	"vvideo/internal/storage"
)

// CleanupVersions discards obsolete metadata and jobs only after old directory
// memberships are gone. Stable media IDs remain for path reappearance. Covers
// keep their version record until the LRU removes the corresponding file.
// Clean directories exit in O(1) via versions_dirty instead of scanning all media.
func (i *Index) CleanupVersions(ctx context.Context, directory int64) error {
	var dirty bool
	if err := i.Store.QueryRow(ctx, "SELECT versions_dirty FROM directories WHERE id=?", directory).Scan(&dirty); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil
		}
		return err
	}
	if !dirty {
		return nil
	}
	type version struct{ id, value string }
	afterID, afterVersion := "", ""
	for {
		rows, err := i.Store.Query(ctx, `SELECT v.media_id,v.version FROM media m JOIN versions v ON v.media_id=m.id WHERE m.directory_id=? AND (v.media_id,v.version)>(?,?) AND NOT EXISTS(SELECT 1 FROM entries e WHERE e.media_id=v.media_id AND e.version=v.version) AND NOT EXISTS(SELECT 1 FROM thumbnails t WHERE t.media_id=v.media_id AND t.version=v.version) AND NOT EXISTS(SELECT 1 FROM jobs j WHERE j.media_id=v.media_id AND j.version=v.version AND j.state='running') ORDER BY v.media_id,v.version LIMIT ?`, directory, afterID, afterVersion, storage.BatchSize)
		batch, err := storage.Collect(rows, err, func(rows *sql.Rows) (version, error) {
			var v version
			return v, rows.Scan(&v.id, &v.value)
		})
		if err != nil {
			return err
		}
		if len(batch) == 0 {
			var pinned bool
			if err := i.Store.QueryRow(ctx, `SELECT EXISTS(
				SELECT 1 FROM media m JOIN versions v ON v.media_id=m.id
				WHERE m.directory_id=? AND NOT EXISTS(SELECT 1 FROM entries e WHERE e.media_id=v.media_id AND e.version=v.version)
			)`, directory).Scan(&pinned); err != nil {
				return err
			}
			if !pinned {
				return i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
					_, err := tx.ExecContext(ctx, "UPDATE directories SET versions_dirty=0 WHERE id=?", directory)
					return err
				})
			}
			return nil
		}
		if err = i.Store.Write(ctx, 0, func(tx *sql.Tx) error {
			for _, v := range batch {
				// Revalidate ownership in the writer: an in-flight candidate or task may
				// have appeared after the reader finished materializing this small page.
				var used bool
				if err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM entries WHERE media_id=? AND version=?) OR EXISTS(SELECT 1 FROM thumbnails WHERE media_id=? AND version=?) OR EXISTS(SELECT 1 FROM jobs WHERE media_id=? AND version=? AND state='running')`, v.id, v.value, v.id, v.value, v.id, v.value).Scan(&used); err != nil {
					return err
				}
				if used {
					continue
				}
				if _, err := tx.ExecContext(ctx, "DELETE FROM jobs WHERE media_id=? AND version=?", v.id, v.value); err != nil {
					return err
				}
				if _, err := tx.ExecContext(ctx, "DELETE FROM versions WHERE media_id=? AND version=?", v.id, v.value); err != nil {
					return err
				}
			}
			return nil
		}); err != nil {
			return err
		}
		last := batch[len(batch)-1]
		afterID, afterVersion = last.id, last.value
	}
}

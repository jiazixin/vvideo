package library

import (
	"context"
	"database/sql"

	"vvideo/internal/storage"
)

// CoverItem identifies one member of a directory collage, in display order.
type CoverItem struct {
	MediaID string
	Version string
}

// CoverItems returns the immutable identities used by the wire and cache keys.
func CoverItems(entries []Entry) []CoverItem {
	items := make([]CoverItem, len(entries))
	for i, e := range entries {
		items[i] = CoverItem{e.ID, e.Version}
	}
	return items
}

// Both projections use the same published generation, eligibility and total order.
const coverFrom = ` FROM directories d
	CROSS JOIN entries e INDEXED BY entry_capture ON e.directory_id=d.id AND e.generation=d.generation
	JOIN versions v ON v.media_id=e.media_id AND v.version=e.version
	WHERE d.id=? AND d.state='visible' AND e.state='visible' AND v.status NOT IN ('failed','unsupported')
	ORDER BY e.effective_time DESC,e.media_id DESC LIMIT 4`

func coverIDs(ctx context.Context, tx *sql.Tx, id int64) ([]CoverItem, error) {
	rows, err := tx.QueryContext(ctx, "SELECT e.media_id,e.version"+coverFrom, id)
	return storage.Collect(rows, err, func(row *sql.Rows) (CoverItem, error) {
		var item CoverItem
		return item, row.Scan(&item.MediaID, &item.Version)
	})
}

func attachDirectoryCovers(ctx context.Context, tx *sql.Tx, dirs []Directory) error {
	if len(dirs) == 0 {
		return nil
	}
	stmt, err := tx.PrepareContext(ctx, "SELECT e.media_id,e.version"+coverFrom)
	if err != nil {
		return err
	}
	defer stmt.Close()
	for n := range dirs {
		rows, err := stmt.QueryContext(ctx, dirs[n].ID)
		items, err := storage.Collect(rows, err, func(row *sql.Rows) (CoverItem, error) {
			var item CoverItem
			return item, row.Scan(&item.MediaID, &item.Version)
		})
		if err != nil {
			return err
		}
		dirs[n].Cover = items
	}
	return nil
}

// DirectoryCoverItems reads the visible ancestor chain and up to four direct
// media in one snapshot. Callers release the snapshot before checking files.
func (i *Index) DirectoryCoverItems(ctx context.Context, id int64) ([]Entry, error) {
	tx, err := i.Store.BeginRead(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if err := visible(ctx, tx, id); err != nil {
		return nil, err
	}
	rows, err := tx.QueryContext(ctx, "SELECT "+entryColumns+coverFrom, id)
	return storage.Collect(rows, err, scanEntryRow)
}

// CoverDirectoryPage pages candidates by primary key. DirectoryCoverItems
// checks ancestor visibility in the snapshot that selects the actual sources.
func (i *Index) CoverDirectoryPage(ctx context.Context, after int64) ([]int64, error) {
	rows, err := i.Store.Query(ctx, `SELECT d.id FROM directories d
		CROSS JOIN libraries l ON l.id=d.library_id
		WHERE d.id>? AND d.state='visible' AND l.active=1 ORDER BY d.id LIMIT ?`, after, storage.BatchSize)
	return storage.Collect(rows, err, scanID)
}

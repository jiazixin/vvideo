package thumbnail

import (
	"database/sql"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/jobs"
	"vvideo/internal/library"
	"vvideo/internal/storage"
)

func BenchmarkThumbnailTouch(b *testing.B) {
	base := b.TempDir()
	db, err := storage.Open(b.Context(), filepath.Join(base, "index.sqlite"))
	if err != nil {
		b.Fatal(err)
	}
	b.Cleanup(func() { db.Close() })
	idx := &library.Index{Store: db}
	now := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	q := jobs.NewQueue(idx, nil, func() time.Time { return now })
	var cfg config.Config
	cfg.Thumbnail.Path = filepath.Join(base, "cache")
	cfg.Thumbnail.MaxSize = 1 << 30
	cfg.Thumbnail.Percent = 10
	eng := New(cfg, q)

	const count = 64
	items := make([]library.Entry, count)
	if err := db.Write(b.Context(), 0, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(b.Context(), "INSERT INTO libraries(id,root,name) VALUES('lib','/media','media')"); err != nil {
			return err
		}
		if _, err := tx.ExecContext(b.Context(), "INSERT INTO directories(id,library_id,relative,name,generation) VALUES(1,'lib','.','media',1)"); err != nil {
			return err
		}
		for i := range count {
			id := fmt.Sprintf("m%03d", i)
			items[i] = library.Entry{ID: id, Version: "v1", LibraryID: "lib"}
			if _, err := tx.ExecContext(b.Context(), "INSERT INTO media(id,directory_id,name) VALUES(?,1,?)", id, id+".jpg"); err != nil {
				return err
			}
			if _, err := tx.ExecContext(b.Context(), "INSERT INTO versions(media_id,version,fingerprint,size,mtime,kind,effective_time) VALUES(?,'v1','fp',100,1,'image',1)", id); err != nil {
				return err
			}
			key := eng.Key(items[i])
			if _, err := tx.ExecContext(b.Context(), "INSERT INTO thumbnails(key,media_id,version,size,accessed) VALUES(?,?,'v1',1024,?)", key, id, now.UnixMilli()); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		b.Fatal(err)
	}

	b.ReportAllocs()
	var n int
	commitsBefore := db.Metrics.Commits.Load()
	for b.Loop() {
		eng.Touch(b.Context(), items[n%count])
		n++
	}
	b.ReportMetric(float64(db.Metrics.Commits.Load()-commitsBefore)/float64(max(1, n)), "commits/op")
}

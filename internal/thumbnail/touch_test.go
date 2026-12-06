package thumbnail

import (
	"database/sql"
	"path/filepath"
	"testing"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/jobs"
	"vvideo/internal/library"
	"vvideo/internal/storage"
)

func TestTouchCoalescesWritesAndFlushesToLedger(t *testing.T) {
	t.Parallel()
	base := t.TempDir()
	db, err := storage.Open(t.Context(), filepath.Join(base, "index.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	idx := &library.Index{Store: db}
	now := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	q := jobs.NewQueue(idx, nil, func() time.Time { return now })
	var cfg config.Config
	cfg.Thumbnail.Path = filepath.Join(base, "cache")
	cfg.Thumbnail.MaxSize = 1 << 30
	cfg.Thumbnail.Percent = 10
	eng := New(cfg, q)

	item := library.Entry{ID: "m1", Version: "v1", LibraryID: "lib"}
	key := eng.Key(item)
	initial := now.Add(-5 * time.Minute).UnixMilli()
	if err := db.Write(t.Context(), 0, func(tx *sql.Tx) error {
		for _, stmt := range []string{
			"INSERT INTO libraries(id,root,name) VALUES('lib','/media','media')",
			"INSERT INTO directories(id,library_id,relative,name,generation) VALUES(1,'lib','.','media',1)",
			"INSERT INTO media(id,directory_id,name) VALUES('m1',1,'m1.jpg')",
			"INSERT INTO versions(media_id,version,fingerprint,size,mtime,kind,effective_time) VALUES('m1','v1','fp',100,1,'image',1)",
		} {
			if _, err := tx.ExecContext(t.Context(), stmt); err != nil {
				return err
			}
		}
		_, err := tx.ExecContext(t.Context(), "INSERT INTO thumbnails(key,media_id,version,size,accessed) VALUES(?,'m1','v1',1024,?)", key, initial)
		return err
	}); err != nil {
		t.Fatal(err)
	}

	commitsBefore := db.Metrics.Commits.Load()
	for range 50 {
		eng.Touch(t.Context(), item)
	}
	if got := db.Metrics.Commits.Load() - commitsBefore; got != 0 {
		t.Fatalf("coalesced touches committed %d times before flush, want 0", got)
	}
	if err := eng.FlushTouches(t.Context()); err != nil {
		t.Fatal(err)
	}
	if got := db.Metrics.Commits.Load() - commitsBefore; got != 1 {
		t.Fatalf("FlushTouches committed %d times, want 1", got)
	}
	var accessed int64
	if err := db.QueryRow(t.Context(), "SELECT accessed FROM thumbnails WHERE key=?", key).Scan(&accessed); err != nil {
		t.Fatal(err)
	}
	if accessed != now.UnixMilli() {
		t.Fatalf("accessed = %d, want %d", accessed, now.UnixMilli())
	}
}

func TestSubscribeNotifiesWaitersImmediately(t *testing.T) {
	t.Parallel()
	eng := &Engine{}
	item := library.Entry{ID: "m1", Version: "v1", LibraryID: "lib"}
	ready, unsubscribe := eng.Subscribe(item)
	defer unsubscribe()

	select {
	case <-ready:
		t.Fatal("waiter notified before ready")
	default:
	}

	eng.notifyReady(eng.Key(item))

	select {
	case <-ready:
	case <-time.After(time.Second):
		t.Fatal("waiter was not notified")
	}
}

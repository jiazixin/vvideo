package app

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/library"
	"vvideo/internal/thumbnail"
)

// The encoder pauses after it opens its inputs. This exercises the real
// background loop, foreground deduplication, source pins and shutdown without
// depending on the speed of an installed FFmpeg or on a listening socket.
func TestBackgroundDirectoryComposition(t *testing.T) {
	base := t.TempDir()
	var cfg config.Config
	cfg.Data = filepath.Join(base, "data")
	cfg.Thumbnail.Path = filepath.Join(base, "cache")
	cfg.Thumbnail.MaxSize = 32 << 20
	cfg.Workers.Thumbnail = 1
	root := filepath.Join(base, "media")
	cfg.Media = []string{root}
	if err := os.MkdirAll(filepath.Join(root, "pending"), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"a.jpg", "b.mp4", "pending/c.jpg"} {
		if err := os.WriteFile(filepath.Join(root, name), []byte("fixture"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	const script = `#!/bin/sh
if [ "$2" = "-encoders" ]; then echo 'V..... libwebp'; exit 0; fi
echo composing >> "$COVER_TEST_STARTED"
while [ ! -f "$COVER_TEST_RELEASE" ]; do sleep 0.02; done
for output do :; done
printf 'RIFFfixtureWEBP' > "$output"
`
	for _, name := range []string{"ffprobe", "ffmpeg"} {
		if err := os.WriteFile(filepath.Join(base, name), []byte(script), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	started, releaseEncoder := filepath.Join(base, "started"), filepath.Join(base, "release")
	t.Setenv("PATH", base+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("COVER_TEST_STARTED", started)
	t.Setenv("COVER_TEST_RELEASE", releaseEncoder)
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	a, err := New(ctx, cfg, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		stop, done := context.WithTimeout(context.Background(), 5*time.Second)
		defer done()
		if err := a.Shutdown(stop); err != nil {
			t.Error(err)
		}
	}()
	if err := a.Scanner.Run(ctx, false); err != nil {
		t.Fatal(err)
	}
	libs, err := a.Index.Libraries(ctx)
	if err != nil {
		t.Fatal(err)
	}
	items, err := a.Index.DirectoryCoverItems(ctx, libs[0].DirectoryID)
	if err != nil || len(items) != 2 {
		t.Fatal(len(items), err)
	}
	// Record two one-byte source thumbnails in the same ledger used by eviction.
	for _, item := range items {
		key := a.Thumbnails.Key(item)
		if err := os.WriteFile(filepath.Join(cfg.Thumbnail.Path, key+".webp"), []byte{1}, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := a.Store.Write(ctx, 0, func(tx *sql.Tx) error {
			if _, err := tx.ExecContext(ctx, "INSERT INTO thumbnails(key,media_id,version,size,accessed) VALUES(?,?,?,1,0)", key, item.ID, item.Version); err != nil {
				return err
			}
			_, err := tx.ExecContext(ctx, "UPDATE counters SET value=value+1 WHERE name='thumbnail_bytes'")
			return err
		}); err != nil {
			t.Fatal(err)
		}
	}
	if err := a.Start(ctx); err != nil {
		t.Fatal(err)
	}
	for {
		if _, err := os.Stat(started); err == nil {
			break
		} else if !errors.Is(err, os.ErrNotExist) {
			t.Fatal(err)
		}
		select {
		case <-ctx.Done():
			t.Fatal("background composer did not start")
		case <-time.After(10 * time.Millisecond):
		}
	}
	if err := a.Thumbnails.Evict(ctx, cfg.Thumbnail.MaxSize); err == nil {
		t.Fatal("cache reclaimed a source during composition")
	}
	for _, item := range items {
		if _, err := os.Stat(filepath.Join(cfg.Thumbnail.Path, a.Thumbnails.Key(item)+".webp")); err != nil {
			t.Fatal("lost pinned source", err)
		}
	}
	version := thumbnail.CoverVersion(a.Thumbnails.Parameters, library.CoverItems(items))
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			if err := a.Thumbnails.ComposeDirectoryCover(ctx, version, items); err != nil {
				t.Error(err)
			}
		})
	}
	if err := os.WriteFile(releaseEncoder, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	wg.Wait()
	runs, err := os.ReadFile(started)
	if err != nil || strings.Count(string(runs), "composing") != 1 {
		t.Fatalf("encoder runs=%q: %v", runs, err)
	}
	dirs, err := a.Index.Children(ctx, libs[0].DirectoryID, "", false)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.warmDirectoryCover(ctx, dirs.Items[0].ID); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("missing input: %v", err)
	}
	var queued int
	if err := a.Store.QueryRow(ctx, "SELECT count(*) FROM jobs WHERE kind='thumbnail'").Scan(&queued); err != nil || queued != 0 {
		t.Fatalf("background enqueued %d extractions: %v", queued, err)
	}
}

package tests

import (
	"bytes"
	"database/sql"
	"encoding/json/v2"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"vvideo/internal/app"
	"vvideo/internal/jobs"
	"vvideo/internal/library"
	"vvideo/internal/thumbnail"
)

func TestDirectoryCardSelectionAndHTTP(t *testing.T) {
	idx, scan, root := setup(t)
	ctx := t.Context()
	for _, dir := range []string{"album", "pure/nested"} {
		if err := os.MkdirAll(filepath.Join(root, dir), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"root.jpg", "album/a.jpg", "album/b.mp4", "album/c.jpg", "album/d.mp4", "album/e.jpg", "album/f.mp4", "album/g.jpg", "pure/nested/photo.jpg"} {
		if err := os.WriteFile(filepath.Join(root, name), []byte("fixture"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := scan.Run(ctx, false); err != nil {
		t.Fatal(err)
	}
	libs, err := idx.Libraries(ctx)
	if err != nil {
		t.Fatal(err)
	}
	children, err := idx.Children(ctx, libs[0].DirectoryID, "", false)
	if err != nil || len(children.Items) != 2 {
		t.Fatal(children, err)
	}
	album, pure := children.Items[0], children.Items[1]
	if len(libs[0].Cover) != 1 || len(pure.Cover) != 0 {
		t.Fatal("selection leaked descendant media")
	}
	// Tie every timestamp. IDs then determine the top four across both kinds.
	err = idx.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `UPDATE entries SET effective_time=42 WHERE directory_id=?`, album.ID)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	page, err := idx.List(ctx, album.ID, library.ListOptions{})
	if err != nil || len(page.Items) != 7 {
		t.Fatal(err, page)
	}
	setStatus := func(item library.Entry, status string) {
		t.Helper()
		if err := idx.Store.Write(ctx, 0, func(tx *sql.Tx) error {
			_, err := tx.ExecContext(ctx, "UPDATE versions SET status=? WHERE media_id=? AND version=?", status, item.ID, item.Version)
			return err
		}); err != nil {
			t.Fatal(err)
		}
	}
	setStatus(page.Items[0], "unsupported")
	setStatus(page.Items[2], "failed")
	items, err := idx.DirectoryCoverItems(ctx, album.ID)
	want := []library.Entry{page.Items[1], page.Items[3], page.Items[4], page.Items[5]}
	if err != nil || !slices.Equal(library.CoverItems(items), library.CoverItems(want)) {
		t.Fatalf("selection %v: %v", items, err)
	}
	q := jobs.NewQueue(idx, nil, time.Now)
	engine := thumbnail.New(scan.Config, q)
	server := (&app.App{Config: scan.Config, Index: idx, Queue: q, Thumbnails: engine}).Handler()
	version := thumbnail.CoverVersion(engine.Parameters, library.CoverItems(items))
	if version == thumbnail.CoverVersion("other", library.CoverItems(items)) {
		t.Fatal("parameters missing from version")
	}
	get := func(path string, code int, body string) *httptest.ResponseRecorder {
		t.Helper()
		r := httptest.NewRequest(http.MethodGet, path, nil)
		r.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		server.ServeHTTP(w, r)
		if w.Code != code || !strings.Contains(w.Body.String(), body) {
			t.Fatalf("%s: %d %s", path, w.Code, w.Body)
		}
		return w
	}
	rootPath := fmt.Sprintf("/api/directories/%d", libs[0].DirectoryID)
	get("/api/info", 200, `"directory_covers"`)
	get("/api/libraries", 200, thumbnail.CoverVersion(engine.Parameters, libs[0].Cover))
	childrenWire := get(rootPath+"/children", 200, version)
	var result struct {
		Items []struct {
			Name    string  `json:"name"`
			Version *string `json:"cover_version"`
		} `json:"items"`
	}
	if err := json.Unmarshal(childrenWire.Body.Bytes(), &result); err != nil || len(result.Items) != 2 || result.Items[1].Version != nil {
		t.Fatal("pure directory cover must be omitted", err)
	}
	get(rootPath+"/search?q=album", 200, version)
	get(fmt.Sprintf("/api/directories/%d/cover?version=unused", pure.ID), 404, "thumbnail_unavailable")
	base := fmt.Sprintf("/api/directories/%d/cover", album.ID)
	get(base, 400, `"path":"version","reason":"required"`)
	get("/api/directories/9999/cover?version=unused", 404, "not_found")
	get(base+"?version=old", 409, "revision_changed")
	url := base + "?version=" + version
	if get(url, 503, "thumbnail_pending").Header().Get("Retry-After") != "2" {
		t.Fatal("missing retry hint")
	}
	setStatus(page.Items[6], "failed")
	get(rootPath+"/children", 200, version)
	for _, item := range items {
		setStatus(item, "probe_ready")
	}
	get(url, 503, "thumbnail_pending")
	var queued int
	if err := idx.Store.QueryRow(ctx, "SELECT count(*) FROM jobs WHERE kind='thumbnail' AND priority>0").Scan(&queued); err != nil || queued != 4 {
		t.Fatalf("foreground queue=%d: %v", queued, err)
	}
	if err := os.MkdirAll(scan.Config.Thumbnail.Path, 0o700); err != nil {
		t.Fatal(err)
	}
	for n, item := range items {
		writeCoverTile(t, filepath.Join(scan.Config.Thumbnail.Path, engine.Key(item)+".webp"), n)
	}
	// The handler test uses a stand-in encoder. The pixel test below runs
	// the real FFmpeg when its required encoder is installed.
	bin := t.TempDir()
	const fake = "#!/bin/sh\nfor output do :; done\nprintf RIFFfixtureWEBP > \"$output\"\n"
	if err := os.WriteFile(filepath.Join(bin, "ffmpeg"), []byte(fake), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	w := get(url, 200, "WEBP")
	if w.Header().Get("ETag") != `"`+version+`"` || w.Header().Get("Cache-Control") != "private, max-age=31536000, immutable" || w.Header().Get("Content-Type") != "image/webp" {
		t.Fatal(w.Header())
	}
	// A cached collage still serves even after its source thumbnails are evicted.
	if err := os.Remove(filepath.Join(scan.Config.Thumbnail.Path, engine.Key(items[0])+".webp")); err != nil {
		t.Fatal(err)
	}
	if got := get(url, 200, "WEBP"); !bytes.Equal(got.Body.Bytes(), w.Body.Bytes()) {
		t.Fatal("cache hit changed bytes")
	}
	setStatus(items[0], "failed")
	get(url, 409, "revision_changed")
}

var tileColors = []color.RGBA{{220, 25, 25, 255}, {25, 210, 25, 255}, {25, 25, 210, 255}, {210, 210, 25, 255}}

// FFmpeg probes its input by content, so lossless PNG fixtures can stand in
// for cached thumbnails without spending four extra encoder processes per test.
func writeCoverTile(t *testing.T, path string, n int) {
	t.Helper()
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	img := image.NewRGBA(image.Rect(0, 0, 80, 40))
	for y := range 40 {
		for x := range 80 {
			c := tileColors[n]
			if x < 14 || x >= 66 {
				c = color.RGBA{240, 20, 240, 255}
			}
			img.SetRGBA(x, y, c)
		}
	}
	err = png.Encode(f, img)
	if err := errors.Join(err, f.Close()); err != nil {
		t.Fatal(err)
	}
}

func TestDirectoryCollageLayoutsAndLedger(t *testing.T) {
	if err := thumbnail.CheckEncoder(t.Context()); err != nil {
		t.Skipf("real collage pixels require FFmpeg with libwebp: %v", err)
	}
	idx, scan, root := setup(t)
	ctx := t.Context()
	for i := range 4 {
		if err := os.WriteFile(filepath.Join(root, fmt.Sprintf("%d.jpg", i)), []byte("fixture"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := scan.Run(ctx, false); err != nil {
		t.Fatal(err)
	}
	items, err := idx.DirectoryCoverItems(ctx, first(t, idx).DirectoryID)
	if err != nil || len(items) != 4 {
		t.Fatal(err, len(items))
	}
	engine := thumbnail.New(scan.Config, jobs.NewQueue(idx, nil, time.Now))
	cache := scan.Config.Thumbnail.Path
	if err := os.MkdirAll(cache, 0o700); err != nil {
		t.Fatal(err)
	}
	for i, item := range items {
		writeCoverTile(t, filepath.Join(cache, engine.Key(item)+".webp"), i)
	}
	var total int64
	for n := 1; n <= 4; n++ {
		selection := items[:n]
		version := thumbnail.CoverVersion(engine.Parameters, library.CoverItems(selection))
		var wg sync.WaitGroup
		errs := make(chan error, 4)
		for range 4 {
			wg.Go(func() { errs <- engine.ComposeDirectoryCover(ctx, version, selection) })
		}
		wg.Wait()
		close(errs)
		for err := range errs {
			if err != nil {
				t.Fatal(err)
			}
		}
		f, release, err := engine.OpenDirectoryCover(version)
		if err != nil {
			t.Fatal(err)
		}
		stat, err := f.Stat()
		if err != nil || stat.Mode().Perm() != 0o600 {
			t.Fatal(stat, err)
		}
		total += stat.Size()
		data, err := exec.CommandContext(ctx, "ffmpeg", "-v", "error", "-i", f.Name(), "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-").Output()
		f.Close()
		release()
		if err != nil || len(data) != 512*512*3 {
			t.Fatalf("%d inputs: %d bytes: %v", n, len(data), err)
		}
		check := func(x, y int, c color.RGBA, tolerance int) {
			t.Helper()
			base := 3 * (512*y + x)
			for i, want := range []uint8{c.R, c.G, c.B} {
				delta := int(data[base+i]) - int(want)
				if delta < -tolerance || delta > tolerance {
					t.Fatalf("%d tiles at (%d,%d): RGB %v, want %v", n, x, y, data[base:base+3], c)
				}
			}
		}
		// The colored edge bands of the landscape inputs are outside the center crop.
		check(12, 96, tileColors[0], 12)
		quadrants := [][]int{{0, 0, 0, 0}, {0, 1, 0, 1}, {0, 1, 0, 2}, {0, 1, 2, 3}}
		for i, index := range quadrants[n-1] {
			check(128+256*(i%2), 128+256*(i/2), tileColors[index], 10)
		}
		if n >= 2 {
			check(255, 100, color.RGBA{17, 26, 35, 255}, 16)
		}
		if n >= 3 {
			check(400, 255, color.RGBA{17, 26, 35, 255}, 16)
		}
	}
	if n, err := engine.Bytes(ctx); err != nil || n != total {
		t.Fatalf("ledger %d want %d: %v", n, total, err)
	}
	// The finished files and ledger survive restart, while abandoned temps do not.
	dir := filepath.Join(cache, "dir-covers")
	tmp, err := os.CreateTemp(dir, ".cover-*.webp")
	if err != nil {
		t.Fatal(err)
	}
	tmp.Close()
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(tmp.Name(), old, old); err != nil {
		t.Fatal(err)
	}
	engine = thumbnail.New(scan.Config, jobs.NewQueue(idx, nil, time.Now))
	if err := engine.Reconcile(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(tmp.Name()); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("stale temp survived", err)
	}
	version := thumbnail.CoverVersion(engine.Parameters, library.CoverItems(items))
	f, release, err := engine.OpenDirectoryCover(version)
	if err != nil {
		t.Fatal(err)
	}
	engine.Config.Thumbnail.MaxSize = 1
	if err := engine.Evict(ctx, 0); err == nil {
		t.Fatal("pinned cover evicted")
	}
	if _, err := os.Stat(f.Name()); err != nil {
		t.Fatal(err)
	}
	f.Close()
	release()
	if err := engine.Evict(ctx, 0); err != nil {
		t.Fatal(err)
	}
	if n, err := engine.Bytes(ctx); err != nil || n != 0 {
		t.Fatal(n, err)
	}
}

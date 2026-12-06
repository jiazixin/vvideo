package app

import (
	"encoding/binary"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/jobs"
	"vvideo/internal/library"
	"vvideo/internal/scanner"
	"vvideo/internal/storage"
)

func minimalMP4() []byte {
	box := func(kind string, body []byte) []byte {
		out := make([]byte, 8+len(body))
		binary.BigEndian.PutUint32(out[:4], uint32(len(out)))
		copy(out[4:8], kind)
		copy(out[8:], body)
		return out
	}
	ftyp := box("ftyp", []byte("isom\x00\x00\x02\x00isom"))
	mdat := box("mdat", make([]byte, 256<<10))
	moov := box("moov", box("mvhd", make([]byte, 100)))
	out := make([]byte, 0, len(ftyp)+len(mdat)+len(moov))
	out = append(out, ftyp...)
	out = append(out, mdat...)
	out = append(out, moov...)
	return out
}

func BenchmarkIndexHints(b *testing.B) {
	base := b.TempDir()
	base, err := config.Canonical(base)
	if err != nil {
		b.Fatal(err)
	}
	root := filepath.Join(base, "media")
	if err := os.Mkdir(root, 0o700); err != nil {
		b.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "trailer.mp4"), minimalMP4(), 0o600); err != nil {
		b.Fatal(err)
	}
	env := map[string]string{"VVIDEO_AUTH__TOKEN": "benchtoken", "VVIDEO_MEDIA": fmt.Sprintf(`[%q]`, root)}
	cfg, err := config.Load(config.Source{
		WorkDir:   base,
		LookupEnv: func(k string) (string, bool) { v, ok := env[k]; return v, ok },
	})
	if err != nil {
		b.Fatal(err)
	}
	db, err := storage.Open(b.Context(), cfg.Database())
	if err != nil {
		b.Fatal(err)
	}
	b.Cleanup(func() { db.Close() })
	idx := &library.Index{Store: db}
	if err := idx.Register(b.Context(), cfg); err != nil {
		b.Fatal(err)
	}
	sc := &scanner.Scanner{Config: cfg, Index: idx}
	if err := sc.Run(b.Context(), false); err != nil {
		b.Fatal(err)
	}
	libs, err := idx.Libraries(b.Context())
	if err != nil {
		b.Fatal(err)
	}
	page, err := idx.List(b.Context(), libs[0].DirectoryID, library.ListOptions{})
	if err != nil || len(page.Items) != 1 {
		b.Fatalf("list: %v items=%d", err, len(page.Items))
	}
	item := page.Items[0]
	srv := &App{
		Config: cfg,
		Index:  idx,
		Stream: NewStreamHandler(idx, jobs.NewPriority(time.Now)),
	}
	handler := srv.Handler()
	target := fmt.Sprintf("/api/media/%s/index?version=%s", item.ID, item.Version)

	b.ReportAllocs()
	for b.Loop() {
		req := httptest.NewRequest(http.MethodGet, target, nil)
		req.Header.Set("Authorization", "Bearer benchtoken")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			b.Fatalf("status=%d body=%s", w.Code, w.Body.String())
		}
	}
}

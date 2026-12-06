package scanner

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/library"
	"vvideo/internal/storage"
)

func benchScannerFixture(b *testing.B, count int) (*Scanner, string) {
	b.Helper()
	base := b.TempDir()
	base, err := config.Canonical(base)
	if err != nil {
		b.Fatal(err)
	}
	root := filepath.Join(base, "media")
	if err := os.Mkdir(root, 0o700); err != nil {
		b.Fatal(err)
	}
	for i := range count {
		if err := os.WriteFile(filepath.Join(root, fmt.Sprintf("clip-%06d.mp4", i)), []byte("fixture"), 0o600); err != nil {
			b.Fatal(err)
		}
	}
	env := map[string]string{"VVIDEO_AUTH__TOKEN": "test", "VVIDEO_MEDIA": fmt.Sprintf(`[%q]`, root)}
	c, err := config.Load(config.Source{
		WorkDir:   base,
		LookupEnv: func(k string) (string, bool) { v, ok := env[k]; return v, ok },
	})
	if err != nil {
		b.Fatal(err)
	}
	db, err := storage.Open(b.Context(), c.Database())
	if err != nil {
		b.Fatal(err)
	}
	b.Cleanup(func() { db.Close() })
	index := &library.Index{Store: db}
	if err := index.Register(b.Context(), c); err != nil {
		b.Fatal(err)
	}
	s := &Scanner{Config: c, Index: index, now: time.Now}
	if err := s.Run(b.Context(), false); err != nil {
		b.Fatal(err)
	}
	return s, root
}

func BenchmarkScanSingleChange(b *testing.B) {
	const files = 5000
	s, root := benchScannerFixture(b, files)
	target := filepath.Join(root, "clip-000000.mp4")
	var seq int
	b.ReportAllocs()
	for b.Loop() {
		seq++
		b.StopTimer()
		if err := os.WriteFile(target, fmt.Appendf(nil, "changed-%08d", seq), 0o600); err != nil {
			b.Fatal(err)
		}
		commitsBefore := s.Index.Store.Metrics.Commits.Load()
		b.StartTimer()
		if err := s.Run(b.Context(), false); err != nil {
			b.Fatal(err)
		}
		b.StopTimer()
		b.ReportMetric(float64(s.Index.Store.Metrics.Commits.Load()-commitsBefore), "commits/op")
		b.StartTimer()
	}
}

func BenchmarkScanUnchanged(b *testing.B) {
	const files = 5000
	s, _ := benchScannerFixture(b, files)
	b.ReportAllocs()
	for b.Loop() {
		if err := s.Run(b.Context(), false); err != nil {
			b.Fatal(err)
		}
	}
}

package library

import (
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/storage"
)

func benchIndexFixture(b *testing.B) (*Index, Directory) {
	b.Helper()
	base := b.TempDir()
	db, err := storage.Open(b.Context(), filepath.Join(base, "index.sqlite"))
	if err != nil {
		b.Fatal(err)
	}
	b.Cleanup(func() { db.Close() })
	idx := &Index{Store: db}
	if err := idx.Register(b.Context(), config.Config{Media: []string{filepath.Join(base, "media")}}); err != nil {
		b.Fatal(err)
	}
	libs, err := idx.Libraries(b.Context())
	if err != nil {
		b.Fatal(err)
	}
	d, err := idx.Directory(b.Context(), libs[0].DirectoryID)
	if err != nil {
		b.Fatal(err)
	}
	return idx, d
}

func BenchmarkSearchSubtree(b *testing.B) {
	const total = 50000
	idx, d := benchIndexFixture(b)
	gen, err := idx.BeginBuild(b.Context(), d)
	if err != nil {
		b.Fatal(err)
	}
	now := time.Now()
	for offset := 0; offset < total; offset += storage.BatchSize {
		end := min(total, offset+storage.BatchSize)
		batch := make([]Entry, 0, end-offset)
		for j := offset; j < end; j++ {
			batch = append(batch, Entry{
				ID:            fmt.Sprintf("m%08d", j),
				Version:       fmt.Sprintf("v%08d", j),
				Name:          fmt.Sprintf("vacation_beach_clip_%08d.mp4", j),
				Kind:          "video",
				Fingerprint:   fmt.Sprint(j),
				Size:          1024,
				Mtime:         int64(j),
				EffectiveTime: int64(j),
				NewVersion:    true,
				Present:       true,
				State:         "visible",
			})
		}
		if err := idx.AddBatch(b.Context(), GenerationBatch{Directory: d, Generation: gen, Entries: batch, ObservedAt: now}); err != nil {
			b.Fatal(err)
		}
	}
	if err := idx.Publish(b.Context(), Publication{
		Directory: d, Generation: gen, Identity: "bench", Round: 1, Validate: func() error { return nil },
	}); err != nil {
		b.Fatal(err)
	}

	for _, tc := range []struct {
		name  string
		query string
		want  int
	}{
		{"absent", "zzzznomatch", 0},
		{"unique_tail", fmt.Sprintf("%08d", total-1), 1},
		{"broad_cap", "vacation", 200},
	} {
		b.Run(tc.name, func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				r, err := idx.Search(b.Context(), d.ID, tc.query)
				if err != nil {
					b.Fatal(err)
				}
				if len(r.Items) != tc.want {
					b.Fatalf("got %d items, want %d", len(r.Items), tc.want)
				}
			}
		})
	}
}

func BenchmarkChildrenWithCovers(b *testing.B) {
	idx, root := benchIndexFixture(b)
	now := time.Now()
	for i := range 100 {
		name := fmt.Sprintf("album-%03d", i)
		child, err := idx.Child(b.Context(), ChildObservation{
			Parent:   root,
			Relative: name,
			Name:     name,
			Identity: name,
			Round:    1,
		})
		if err != nil {
			b.Fatal(err)
		}
		gen, err := idx.BeginBuild(b.Context(), child)
		if err != nil {
			b.Fatal(err)
		}
		batch := make([]Entry, 0, 8)
		for j := range 8 {
			batch = append(batch, Entry{
				ID:            fmt.Sprintf("c%03d-m%02d", i, j),
				Version:       "v1",
				Name:          fmt.Sprintf("img-%02d.jpg", j),
				Kind:          "image",
				Fingerprint:   "fp",
				Size:          512,
				Mtime:         int64(j + 1),
				EffectiveTime: int64(j + 1),
				NewVersion:    true,
				Present:       true,
				State:         "visible",
			})
		}
		if err := idx.AddBatch(b.Context(), GenerationBatch{Directory: child, Generation: gen, Entries: batch, ObservedAt: now}); err != nil {
			b.Fatal(err)
		}
		if err := idx.Publish(b.Context(), Publication{
			Directory: child, Generation: gen, Identity: name, Round: 1, Validate: func() error { return nil },
		}); err != nil {
			b.Fatal(err)
		}
	}
	b.ReportAllocs()
	for b.Loop() {
		p, err := idx.Children(b.Context(), root.ID, "", false)
		if err != nil {
			b.Fatal(err)
		}
		if len(p.Items) != 100 || len(p.Items[0].Cover) != 4 {
			b.Fatalf("unexpected children=%d cover=%d", len(p.Items), len(p.Items[0].Cover))
		}
	}
}

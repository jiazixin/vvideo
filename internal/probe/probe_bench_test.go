package probe

import (
	"bytes"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"testing"
	"time"

	"vvideo/internal/library"
)

func BenchmarkProbeImage(b *testing.B) {
	dir := b.TempDir()
	img := image.NewRGBA(image.Rect(0, 0, 640, 480))
	for y := range 480 {
		for x := range 640 {
			img.SetRGBA(x, y, color.RGBA{R: uint8(x), G: uint8(y), B: 128, A: 255})
		}
	}

	var jpegBuf bytes.Buffer
	if err := jpeg.Encode(&jpegBuf, img, &jpeg.Options{Quality: 85}); err != nil {
		b.Fatal(err)
	}
	jpegPath := filepath.Join(dir, "sample.jpg")
	if err := os.WriteFile(jpegPath, jpegBuf.Bytes(), 0o600); err != nil {
		b.Fatal(err)
	}

	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, img); err != nil {
		b.Fatal(err)
	}
	pngPath := filepath.Join(dir, "sample.png")
	if err := os.WriteFile(pngPath, pngBuf.Bytes(), 0o600); err != nil {
		b.Fatal(err)
	}

	heicBytes, err := os.ReadFile("testdata/grid-exif-rot.heic")
	if err != nil {
		b.Fatal(err)
	}
	heicPath := filepath.Join(dir, "sample.heic")
	if err := os.WriteFile(heicPath, heicBytes, 0o600); err != nil {
		b.Fatal(err)
	}

	mtime := time.Date(2025, 1, 2, 3, 4, 5, 0, time.UTC).UnixNano()
	cases := []struct {
		name string
		path string
		file string
	}{
		{"jpeg", jpegPath, "sample.jpg"},
		{"png", pngPath, "sample.png"},
		{"heic", heicPath, "sample.heic"},
	}

	for _, tc := range cases {
		b.Run(tc.name, func(b *testing.B) {
			info, err := os.Stat(tc.path)
			if err != nil {
				b.Fatal(err)
			}
			entry := library.Entry{
				Name:  tc.file,
				Kind:  "image",
				Size:  info.Size(),
				Mtime: mtime,
			}
			b.ReportAllocs()
			for b.Loop() {
				f, err := os.Open(tc.path)
				if err != nil {
					b.Fatal(err)
				}
				r, err := Run(b.Context(), f, entry)
				f.Close()
				if err != nil {
					b.Fatal(err)
				}
				if r.Width <= 0 || r.Height <= 0 {
					b.Fatalf("invalid dimensions: %+v", r)
				}
			}
		})
	}
}

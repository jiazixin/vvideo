package probe

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"testing"
	"time"

	"vvideo/internal/library"
)

func TestImageFastPathSkipsFFprobe(t *testing.T) {
	// Point PATH to a failing ffprobe so any accidental subprocess spawn fails the test.
	fakeBin := t.TempDir()
	if err := os.WriteFile(filepath.Join(fakeBin, "ffprobe"), []byte("#!/bin/sh\necho unexpected ffprobe >&2\nexit 1\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", fakeBin+string(os.PathListSeparator)+os.Getenv("PATH"))

	img := image.NewRGBA(image.Rect(0, 0, 320, 200))
	img.SetRGBA(0, 0, color.RGBA{R: 255, A: 255})

	var jpegBuf bytes.Buffer
	if err := jpeg.Encode(&jpegBuf, img, nil); err != nil {
		t.Fatal(err)
	}
	var pngBuf bytes.Buffer
	if err := png.Encode(&pngBuf, img); err != nil {
		t.Fatal(err)
	}
	var gifBuf bytes.Buffer
	if err := gif.Encode(&gifBuf, img, nil); err != nil {
		t.Fatal(err)
	}

	// Synthetic VP8 (lossy) WebP: 320x200
	vp8 := make([]byte, 30)
	copy(vp8[0:4], "RIFF")
	binary.LittleEndian.PutUint32(vp8[4:8], uint32(len(vp8)-8))
	copy(vp8[8:12], "WEBP")
	copy(vp8[12:16], "VP8 ")
	binary.LittleEndian.PutUint32(vp8[16:20], 10)
	vp8[20] = 0 // keyframe
	vp8[23], vp8[24], vp8[25] = 0x9d, 0x01, 0x2a
	binary.LittleEndian.PutUint16(vp8[26:28], 320)
	binary.LittleEndian.PutUint16(vp8[28:30], 200)

	// Synthetic VP8L (lossless) WebP: 320x200
	vp8l := make([]byte, 30)
	copy(vp8l[0:4], "RIFF")
	binary.LittleEndian.PutUint32(vp8l[4:8], uint32(len(vp8l)-8))
	copy(vp8l[8:12], "WEBP")
	copy(vp8l[12:16], "VP8L")
	binary.LittleEndian.PutUint32(vp8l[16:20], 10)
	vp8l[20] = 0x2f
	binary.LittleEndian.PutUint32(vp8l[21:25], uint32(319)|uint32(199)<<14)

	// Synthetic VP8X (extended) WebP: 256x512 (tests 24-bit +1 boundary where low byte is 0xff)
	vp8x := make([]byte, 30)
	copy(vp8x[0:4], "RIFF")
	binary.LittleEndian.PutUint32(vp8x[4:8], uint32(len(vp8x)-8))
	copy(vp8x[8:12], "WEBP")
	copy(vp8x[12:16], "VP8X")
	binary.LittleEndian.PutUint32(vp8x[16:20], 10)
	// w-1 = 255 (0xff, 0x00, 0x00); h-1 = 511 (0xff, 0x01, 0x00)
	vp8x[24], vp8x[25], vp8x[26] = 0xff, 0x00, 0x00
	vp8x[27], vp8x[28], vp8x[29] = 0xff, 0x01, 0x00

	heicData, err := os.ReadFile("testdata/grid-exif-rot.heic")
	if err != nil {
		t.Fatal(err)
	}

	mtime := time.Date(2025, 5, 1, 0, 0, 0, 0, time.UTC).UnixNano()
	for _, tc := range []struct {
		name    string
		data    []byte
		wantW   int
		wantH   int
		wantRot int
		wantSrc string
	}{
		{"a.jpg", jpegBuf.Bytes(), 320, 200, 0, "mtime"},
		{"a.png", pngBuf.Bytes(), 320, 200, 0, "mtime"},
		{"a.gif", gifBuf.Bytes(), 320, 200, 0, "mtime"},
		{"lossy.webp", vp8, 320, 200, 0, "mtime"},
		{"lossless.webp", vp8l, 320, 200, 0, "mtime"},
		{"extended.webp", vp8x, 256, 512, 0, "mtime"},
		{"photo.heic", heicData, 1200, 800, 90, "exif_datetime_original"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := filepath.Join(t.TempDir(), tc.name)
			if err := os.WriteFile(p, tc.data, 0o600); err != nil {
				t.Fatal(err)
			}
			f, err := os.Open(p)
			if err != nil {
				t.Fatal(err)
			}
			defer f.Close()
			got, err := Run(t.Context(), f, library.Entry{Name: tc.name, Kind: "image", Size: int64(len(tc.data)), Mtime: mtime})
			if err != nil {
				t.Fatalf("Run(%s): %v", tc.name, err)
			}
			if got.Width != tc.wantW || got.Height != tc.wantH || got.Rotation != tc.wantRot || got.CapturedSource != tc.wantSrc {
				t.Fatalf("got %+v, want %dx%d rot=%d src=%s", got, tc.wantW, tc.wantH, tc.wantRot, tc.wantSrc)
			}
		})
	}
}

func FuzzDecodeWebPHeader(f *testing.F) {
	f.Add([]byte("RIFF\x16\x00\x00\x00WEBPVP8 \x0a\x00\x00\x00\x00\x00\x00\x9d\x01\x2a\x40\x01\xc8\x00"))
	f.Add([]byte("RIFF\x16\x00\x00\x00WEBPVP8L\x0a\x00\x00\x00\x2f\x3f\x01\x1c\x00\x00\x00\x00\x00\x00"))
	f.Add([]byte("RIFF\x16\x00\x00\x00WEBPVP8X\x0a\x00\x00\x00\x08\x00\x00\x00\xff\x00\x00\xff\x01\x00"))
	f.Fuzz(func(t *testing.T, data []byte) {
		w, h, _, _, rot, ok := decodeWebPHeader(data, bytes.NewReader(data))
		if ok && (w <= 0 || h <= 0 || rot%90 != 0 || rot < 0 || rot >= 360) {
			t.Fatalf("implausible webp result: w=%d h=%d rot=%d", w, h, rot)
		}
	})
}

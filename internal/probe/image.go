package probe

import (
	"bytes"
	"encoding/binary"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"os"

	"vvideo/internal/library"
)

const (
	// imageHeaderPrefix covers EXIF plus standard JPEG/PNG/GIF/WebP headers in one read.
	imageHeaderPrefix = 256 << 10
	// maxImageConfigBytes bounds header scanning when large metadata precedes a JPEG SOF marker.
	maxImageConfigBytes = 4 << 20
	// maxWebPChunks bounds RIFF chunk traversal when searching for an EXIF chunk.
	maxWebPChunks = 64
)

// probeImageFast extracts dimensions, rotation and EXIF/HEIF capture time in-process
// without spawning ffprobe. It returns ok=false on unrecognized or malformed inputs
// so Run falls back to ffprobe.
func probeImageFast(f *os.File, e library.Entry) (Result, bool) {
	r := Result{Width: 1, Height: 1, EffectiveTime: e.Mtime, CapturedSource: "mtime"}
	if IsHEIF(e.Name) {
		size := e.Size
		if size <= 0 {
			if info, err := f.Stat(); err == nil {
				size = info.Size()
			}
		}
		if size > 0 && applyHEIF(&r, f, library.Entry{Name: e.Name, Size: size, Mtime: e.Mtime}) {
			return r, true
		}
		return Result{}, false
	}

	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return Result{}, false
	}
	head, err := io.ReadAll(io.LimitReader(f, imageHeaderPrefix))
	if err != nil || len(head) < 12 {
		return Result{}, false
	}

	if w, h, exifRaw, exifOffset, exifRot, ok := decodeWebPHeader(head, f); ok {
		r.Width, r.Height = w, h
		if exifRaw != "" {
			r.CapturedRaw = exifRaw
			r.EffectiveTime, r.CapturedSource = CapturedTime(exifRaw, exifOffset, e.Mtime)
		}
		if exifRot != 0 {
			r.Rotation = exifRot
		}
		return r, true
	}

	cfg, format, err := image.DecodeConfig(bytes.NewReader(head))
	if err != nil && len(head) == imageHeaderPrefix {
		// Retry with a larger bounded read when large APP metadata precedes the JPEG SOF marker.
		if _, seekErr := f.Seek(0, io.SeekStart); seekErr == nil {
			cfg, format, err = image.DecodeConfig(io.LimitReader(f, maxImageConfigBytes))
		}
	}
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return Result{}, false
	}
	r.Width, r.Height = cfg.Width, cfg.Height
	if format == "jpeg" {
		raw, offset, rot := exifFromBytes(head)
		if raw != "" {
			r.CapturedRaw = raw
			r.EffectiveTime, r.CapturedSource = CapturedTime(raw, offset, e.Mtime)
		}
		if rot != 0 {
			r.Rotation = rot
		}
	}
	return r, true
}

// decodeWebPHeader parses VP8, VP8L and VP8X WebP dimensions and optional EXIF chunk
// per RFC 9649 without decoding pixel data.
func decodeWebPHeader(head []byte, r io.ReaderAt) (w, h int, raw, offset string, rotation int, ok bool) {
	if len(head) < 30 || string(head[0:4]) != "RIFF" || string(head[8:12]) != "WEBP" {
		return 0, 0, "", "", 0, false
	}
	chunk := string(head[12:16])
	chunkSize := binary.LittleEndian.Uint32(head[16:20])
	payload := head[20:]
	switch chunk {
	case "VP8 ":
		// Lossy VP8 bitstream: 3-byte frame tag (bit 0 == 0 for keyframe),
		// 3-byte start code 0x9d 0x01 0x2a, then 16-bit LE width/height (low 14 bits).
		if chunkSize < 10 || len(payload) < 10 || payload[0]&1 != 0 ||
			payload[3] != 0x9d || payload[4] != 0x01 || payload[5] != 0x2a {
			return 0, 0, "", "", 0, false
		}
		w = int(binary.LittleEndian.Uint16(payload[6:8]) & 0x3fff)
		h = int(binary.LittleEndian.Uint16(payload[8:10]) & 0x3fff)
	case "VP8L":
		// Lossless VP8L bitstream: 0x2f signature followed by 14-bit (w-1) and 14-bit (h-1).
		if chunkSize < 5 || len(payload) < 5 || payload[0] != 0x2f {
			return 0, 0, "", "", 0, false
		}
		bits := binary.LittleEndian.Uint32(payload[1:5])
		w = int(bits&0x3fff) + 1
		h = int((bits>>14)&0x3fff) + 1
	case "VP8X":
		// Extended WebP: 4-byte flags (bit 3 = EXIF present), 24-bit LE (w-1), 24-bit LE (h-1).
		if chunkSize < 10 || len(payload) < 10 {
			return 0, 0, "", "", 0, false
		}
		flags := payload[0]
		w = 1 + (int(payload[4]) | int(payload[5])<<8 | int(payload[6])<<16)
		h = 1 + (int(payload[7]) | int(payload[8])<<8 | int(payload[9])<<16)
		if flags&0x08 != 0 {
			raw, offset, rotation = readWebPExif(head, r)
		}
	default:
		return 0, 0, "", "", 0, false
	}
	if w <= 0 || h <= 0 {
		return 0, 0, "", "", 0, false
	}
	return w, h, raw, offset, rotation, true
}

// readWebPExif scans bounded RIFF chunks in a VP8X WebP file for an EXIF chunk.
func readWebPExif(head []byte, r io.ReaderAt) (raw, offset string, rotation int) {
	riffSize := int64(binary.LittleEndian.Uint32(head[4:8])) + 8
	pos := int64(12)
	var hdr [8]byte
	for range maxWebPChunks {
		if pos+8 > riffSize {
			return "", "", 0
		}
		var chunkHdr []byte
		if pos+8 <= int64(len(head)) {
			chunkHdr = head[pos : pos+8]
		} else if r != nil {
			if _, err := r.ReadAt(hdr[:], pos); err != nil {
				return "", "", 0
			}
			chunkHdr = hdr[:]
		} else {
			return "", "", 0
		}
		size := int64(binary.LittleEndian.Uint32(chunkHdr[4:8]))
		dataStart := pos + 8
		if string(chunkHdr[:4]) == "EXIF" {
			if size <= 0 || size > maxExifSize || dataStart+size > riffSize {
				return "", "", 0
			}
			var exifData []byte
			if dataStart+size <= int64(len(head)) {
				exifData = head[dataStart : dataStart+size]
			} else if r != nil {
				exifData = make([]byte, size)
				if _, err := r.ReadAt(exifData, dataStart); err != nil {
					return "", "", 0
				}
			} else {
				return "", "", 0
			}
			exifData, _ = bytes.CutPrefix(exifData, []byte("Exif\x00\x00"))
			return tiff(exifData)
		}
		padded := size + (size & 1)
		if padded < 0 || dataStart+padded <= pos {
			return "", "", 0
		}
		pos = dataStart + padded
	}
	return "", "", 0
}

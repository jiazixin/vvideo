package thumbnail

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"vvideo/internal/library"
	"vvideo/internal/probe"
)

const directoryCoverDir = "dir-covers"

// CoverVersion hashes the ordered contributors and extraction settings.
// Length prefixes keep the inputs unambiguous independently of ID syntax.
func CoverVersion(params string, items []library.CoverItem) string {
	if len(items) == 0 {
		return ""
	}
	h := sha256.New()
	fmt.Fprintf(h, "dir-cover-v1:%d:%s", len(params), params)
	for _, item := range items {
		fmt.Fprintf(h, "%d:%s%d:%s", len(item.MediaID), item.MediaID, len(item.Version), item.Version)
	}
	return hex.EncodeToString(h.Sum(nil))
}

// PrepareDirectoryCache creates the managed subdirectory and rejects a link
// in its place before serving, evicting or reconciling a prior ledger.
func (e *Engine) PrepareDirectoryCache() error {
	dir := filepath.Join(e.Config.Thumbnail.Path, directoryCoverDir)
	if err := os.Mkdir(dir, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
		return err
	}
	info, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return errors.New("directory cover cache must be a directory")
	}
	return nil
}

// OpenDirectoryCover pins a composed WebP until the caller releases it.
func (e *Engine) OpenDirectoryCover(version string) (*os.File, func(), error) {
	if len(version) != sha256.Size*2 || strings.Trim(version, "0123456789abcdef") != "" {
		return nil, nil, library.ErrInvalid
	}
	return e.openKey(filepath.Join(directoryCoverDir, version))
}

// TouchDirectoryCover updates the shared LRU while the caller holds a pin.
func (e *Engine) TouchDirectoryCover(ctx context.Context, version string) {
	e.touchKey(ctx, filepath.Join(directoryCoverDir, version))
}

type composition struct {
	done chan struct{}
	err  error
}

// WarmDirectoryCover only uses spare cache capacity. Once full, periodic
// walks must not continuously displace covers that users are reading.
func (e *Engine) WarmDirectoryCover(ctx context.Context, version string, items []library.Entry) error {
	if f, release, err := e.OpenDirectoryCover(version); err == nil {
		f.Close()
		release()
		return nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	fits, err := e.hasRoom(ctx, int64(cap(e.workerSlots))*coverReserve)
	if err != nil || !fits {
		return err
	}
	return e.ComposeDirectoryCover(ctx, version, items)
}

// ComposeDirectoryCover coalesces foreground and background requests. A
// missing source returns os.ErrNotExist without queuing extraction work.
func (e *Engine) ComposeDirectoryCover(ctx context.Context, version string, items []library.Entry) error {
	if len(items) < 1 || len(items) > 4 || CoverVersion(e.Parameters, library.CoverItems(items)) != version {
		return library.ErrInvalid
	}
	for {
		e.mu.Lock()
		active := e.composing[version]
		if active == nil {
			active = &composition{done: make(chan struct{})}
			e.composing[version] = active
			e.mu.Unlock()
			func() {
				defer func() {
					e.mu.Lock()
					delete(e.composing, version)
					close(active.done)
					e.mu.Unlock()
				}()
				active.err = e.compose(ctx, version, items)
			}()
			return active.err
		}
		e.mu.Unlock()
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-active.done:
			// A canceled or timed-out owner does not fail another live caller.
			if (!errors.Is(active.err, context.Canceled) && !errors.Is(active.err, context.DeadlineExceeded)) || ctx.Err() != nil {
				return active.err
			}
		}
	}
}

func (e *Engine) compose(ctx context.Context, version string, items []library.Entry) error {
	if err := e.takeWorker(ctx); err != nil {
		return err
	}
	defer e.releaseWorker()
	if f, release, err := e.OpenDirectoryCover(version); err == nil {
		f.Close()
		release()
		return nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}

	args := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-filter_threads", "1", "-filter_complex_threads", "1"}
	for _, item := range items {
		f, release, err := e.Open(item)
		if err != nil {
			return err
		}
		defer release()
		defer f.Close()
		args = append(args, "-threads", "1", "-i", f.Name())
	}
	if err := e.Evict(ctx, int64(cap(e.workerSlots))*coverReserve); err != nil {
		return err
	}
	dir := filepath.Join(e.Config.Thumbnail.Path, directoryCoverDir)
	if err := e.PrepareDirectoryCache(); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".cover-*.webp")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	defer tmp.Close()
	args = append(args, "-filter_complex", collageFilter(len(items)), "-map", "[out]",
		"-frames:v", "1", "-c:v", Encoder, "-threads:v", "1", "-quality", coverQuality, "-y", tmp.Name())
	ctx, cancel := context.WithTimeout(ctx, coverTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "ffmpeg", args...)
	var diagnostics probe.Diagnostics
	cmd.Stderr = &diagnostics
	start := time.Now()
	if err := cmd.Run(); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return diagnostics.WrapContext(ctx, "ffmpeg", time.Since(start), err)
	}
	size, err := thumbnailOutputSize(tmp.Name())
	if err != nil {
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		return err
	}
	if err := tmp.Sync(); err != nil {
		return err
	}
	key := filepath.Join(directoryCoverDir, version)
	path := filepath.Join(e.Config.Thumbnail.Path, key+".webp")
	e.budget.Lock()
	defer e.budget.Unlock()
	if err := os.Rename(tmp.Name(), path); err != nil {
		return err
	}
	if err := e.Queue.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		return e.recordCover(ctx, tx, key, items[0], size)
	}); err != nil {
		os.Remove(path)
		return err
	}
	return nil
}

// collageFilter places center-cropped tiles on one finite dark frame.
func collageFilter(n int) string {
	var graph strings.Builder
	graph.WriteString("color=c=0x111A23:s=512x512:r=1:d=1[base0];")
	for i := range n {
		w, h, x, y := 254, 254, 0, 0
		switch n {
		case 1:
			w, h = 512, 512
		case 2:
			h, x = 512, 258*i
		case 3:
			if i == 0 {
				h = 512
			} else {
				x, y = 258, 258*(i-1)
			}
		case 4:
			x, y = 258*(i%2), 258*(i/2)
		}
		// Trim very wide/tall inputs before upscaling. Keeping a small margin
		// gives the final center crop room for integer rounding, while a
		// panoramic thumbnail cannot expand into a giant intermediate frame.
		fmt.Fprintf(&graph, "[%d:v]crop=w='min(iw,ceil(ih*%d/%d)+2)':h='min(ih,ceil(iw*%d/%d)+2)':exact=1,", i, w, h, h, w)
		fmt.Fprintf(&graph, "scale=%d:%d:force_original_aspect_ratio=increase,crop=%d:%d,setsar=1[t%d];", w, h, w, h, i)
		fmt.Fprintf(&graph, "[base%d][t%d]overlay=%d:%d", i, i, x, y)
		if i == n-1 {
			graph.WriteString("[out]")
		} else {
			fmt.Fprintf(&graph, "[base%d];", i+1)
		}
	}
	return graph.String()
}

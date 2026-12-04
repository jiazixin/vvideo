package app

import (
	"context"
	"errors"
	"net/http"
	"os"
	"time"

	"vvideo/internal/library"
	"vvideo/internal/thumbnail"
)

var errDirectoryCoverPending = errors.New("directory cover pending")

func (a *App) directoryCover(w http.ResponseWriter, r *http.Request) {
	id, err := directoryID(r)
	if err != nil {
		writeError(w, r, err)
		return
	}
	version := r.URL.Query().Get("version")
	if version == "" {
		writeError(w, r, invalidParameter("version", "required"))
		return
	}
	ctx := r.Context()
	items, err := a.Index.DirectoryCoverItems(ctx, id)
	if err != nil {
		writeError(w, r, err)
		return
	}
	if len(items) == 0 {
		writeError(w, r, thumbnailUnavailable)
		return
	}
	if version != thumbnail.CoverVersion(a.Thumbnails.Parameters, library.CoverItems(items)) {
		writeError(w, r, library.ErrConflict)
		return
	}

	f, release, err := a.Thumbnails.OpenDirectoryCover(version)
	if errors.Is(err, os.ErrNotExist) {
		err = a.prepareDirectoryCover(ctx, version, items)
		if err == nil {
			f, release, err = a.Thumbnails.OpenDirectoryCover(version)
		}
	}
	if errors.Is(err, errDirectoryCoverPending) || errors.Is(err, os.ErrNotExist) {
		w.Header().Set("Retry-After", "2")
		err = thumbnailPending
	}
	if err != nil {
		writeError(w, r, err)
		return
	}
	defer release()
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		writeError(w, r, err)
		return
	}
	w.Header().Set("Content-Type", "image/webp")
	w.Header().Set("ETag", `"`+version+`"`)
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	http.ServeContent(w, r, "directory.webp", info.ModTime(), f)
	touchCtx, cancel := context.WithTimeout(ctx, time.Second)
	defer cancel()
	a.Thumbnails.TouchDirectoryCover(touchCtx, version)
}

func (a *App) prepareDirectoryCover(ctx context.Context, version string, items []library.Entry) error {
	for _, item := range items {
		if item.Status == "discovered" {
			return errDirectoryCoverPending
		}
	}
	var missing []library.Entry
	for _, item := range items {
		f, release, err := a.Thumbnails.Open(item)
		if errors.Is(err, os.ErrNotExist) {
			if err := a.Queue.EnqueueThumbnail(ctx, item, a.Thumbnails.Parameters, true); err != nil {
				return err
			}
			missing = append(missing, item)
		} else if err != nil {
			return err
		} else {
			f.Close()
			release()
		}
	}
	if len(missing) > 0 {
		wait, cancel := context.WithTimeout(ctx, thumbnailWait)
		defer cancel()
		tick := time.NewTicker(thumbnailPoll)
		defer tick.Stop()
		for len(missing) > 0 {
			select {
			case <-wait.Done():
				return errDirectoryCoverPending
			case <-tick.C:
			}
			pending := missing[:0]
			for _, item := range missing {
				f, release, err := a.Thumbnails.Open(item)
				if errors.Is(err, os.ErrNotExist) {
					pending = append(pending, item)
					continue
				}
				if err != nil {
					return err
				}
				f.Close()
				release()
			}
			missing = pending
		}
	}
	return a.Thumbnails.ComposeDirectoryCover(ctx, version, items)
}

// dirCoverLoop scans a bounded page at a time. Idle passes sleep, and failed
// or missing sources never enqueue extraction on the background path.
func (a *App) dirCoverLoop(ctx context.Context) {
	var after int64
	for ctx.Err() == nil {
		ids, err := a.Index.CoverDirectoryPage(ctx, after)
		delay := 250 * time.Millisecond
		if err != nil || len(ids) == 0 {
			after = 0
			delay = time.Minute
		}
		if err != nil && ctx.Err() == nil {
			a.log().Warn("directory_cover_page_failed", "error", err)
		}
		for _, id := range ids {
			after = id
			err := a.warmDirectoryCover(ctx, id)
			if ctx.Err() != nil {
				return
			}
			if err != nil && !errors.Is(err, os.ErrNotExist) && !errors.Is(err, library.ErrUnavailable) {
				a.log().Warn("directory_cover_failed", "directory_id", id, "error", err)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}
	}
}

func (a *App) warmDirectoryCover(ctx context.Context, id int64) error {
	items, err := a.Index.DirectoryCoverItems(ctx, id)
	if err != nil || len(items) == 0 {
		return err
	}
	version := thumbnail.CoverVersion(a.Thumbnails.Parameters, library.CoverItems(items))
	return a.Thumbnails.WarmDirectoryCover(ctx, version, items)
}

// Package thumbnail generates one WebP cover per media version with FFmpeg and
// keeps the cover cache within its byte budget by LRU eviction.
package thumbnail

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/jobs"
	"vvideo/internal/library"
	"vvideo/internal/mediafs"
	"vvideo/internal/probe"
	"vvideo/internal/storage"
)

// Encoder is the FFmpeg encoder that writes cover images.
const Encoder = "libwebp"

const (
	coverDecodeThreads = 1
	// coverTimeout bounds extraction of one cover, including any first-frame fallback.
	coverTimeout = 60 * time.Second
	// maxCoverSize rejects implausibly large FFmpeg output.
	maxCoverSize = 8 << 20
	// coverReserve is the space set aside per cover worker before generating.
	coverReserve = 2 << 20
	// maxFreeSpaceGuard caps the free space eviction keeps on the cache
	// filesystem, which is otherwise 5% of its size.
	maxFreeSpaceGuard = 5_000_000_000
	// touchInterval coalesces cover accesses into one durable write.
	touchInterval = time.Minute
	// maxTrackedTouches bounds the in-memory touch coalescing maps.
	maxTrackedTouches = 16384
	// coverFilter scales covers to at most 640 px on either side and
	// coverQuality is the WebP quality; keep both in step with
	// probe.Parameters, which names them in the cache key.
	coverFilter  = "scale=w='min(640,iw)':h='min(640,ih)':force_original_aspect_ratio=decrease"
	coverQuality = "80"
)

// CheckEncoder verifies that the ffmpeg on PATH can write covers, so a build
// without libwebp fails at startup instead of failing every cover job.
func CheckEncoder(ctx context.Context) error {
	path, err := exec.LookPath("ffmpeg")
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	var stderr probe.Diagnostics
	cmd := exec.CommandContext(ctx, path, "-hide_banner", "-encoders")
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return stderr.Wrap(path+" -encoders", err)
	}
	for line := range strings.Lines(string(out)) {
		if f := strings.Fields(line); len(f) >= 2 && f[1] == Encoder {
			return nil
		}
	}
	return fmt.Errorf("%s has no %s encoder, which video covers require; install an FFmpeg build with libwebp (check: ffmpeg -hide_banner -encoders | grep %s)", path, Encoder, Encoder)
}

// Metrics counts this process's cover jobs since startup for progress logs.
type Metrics struct {
	Generated atomic.Int64
	// GenerateNS sums the run time of jobs that published a cover.
	GenerateNS atomic.Int64
	// Failed counts attempts that returned an error, excluding shutdown and
	// version changes; a job may fail several attempts before giving up.
	Failed atomic.Int64
}

// Engine generates, serves and evicts covers. pins counts open readers of
// each cover file and deleting marks files being evicted, so a cover is never
// removed while it is being served. budget serializes the byte ledger with
// publication, eviction and reconciliation.
type Engine struct {
	Logger       *slog.Logger // nil discards
	Config       config.Config
	Queue        *jobs.Queue
	Parameters   string
	Metrics      Metrics
	mu           sync.Mutex
	pins         map[string]int
	deleting     map[string]bool
	touched      map[string]int64
	dirtyTouches map[string]int64
	waiters      map[string][]chan struct{}
	budget       sync.Mutex
	composing    map[string]*composition
	workerSlots  chan struct{}
}

// New returns an Engine for the configured cache directory and cover settings.
func New(c config.Config, q *jobs.Queue) *Engine {
	return &Engine{
		Config: c, Queue: q, Parameters: probe.Parameters(c.Thumbnail.Percent),
		pins: make(map[string]int), deleting: make(map[string]bool),
		touched: make(map[string]int64), dirtyTouches: make(map[string]int64),
		waiters:   make(map[string][]chan struct{}),
		composing: make(map[string]*composition), workerSlots: make(chan struct{}, max(1, c.Workers.Thumbnail)),
	}
}

// Key is the cache file name stem of item's cover under the current settings.
func (e *Engine) Key(item library.Entry) string {
	return fmt.Sprintf("%x", sha256.Sum256([]byte(item.LibraryID+":"+item.ID+":"+item.Version+":"+e.Parameters)))
}

// Open opens item's cached cover and pins it against eviction until release is
// called. It fails with os.ErrNotExist when no cover is cached.
func (e *Engine) Open(item library.Entry) (*os.File, func(), error) {
	return e.openKey(e.Key(item))
}

func (e *Engine) openKey(key string) (*os.File, func(), error) {
	e.mu.Lock()
	if e.deleting[key] {
		e.mu.Unlock()
		return nil, nil, os.ErrNotExist
	}
	e.pins[key]++
	e.mu.Unlock()
	release := sync.OnceFunc(func() {
		e.mu.Lock()
		e.pins[key]--
		if e.pins[key] == 0 {
			delete(e.pins, key)
		}
		e.mu.Unlock()
	})
	f, err := os.Open(filepath.Join(e.Config.Thumbnail.Path, key+".webp"))
	if err != nil {
		release()
		return nil, nil, err
	}
	return f, release, nil
}

// Touch records an access to item's cover for LRU eviction, coalescing
// repeated accesses in memory and flushing updates in bounded batches.
func (e *Engine) Touch(ctx context.Context, item library.Entry) {
	e.touchKey(ctx, e.Key(item))
}

func (e *Engine) touchKey(ctx context.Context, key string) {
	nowMS := e.Queue.Now().UnixMilli()
	var flush bool
	e.mu.Lock()
	if e.touched == nil {
		e.touched = make(map[string]int64)
	}
	if e.dirtyTouches == nil {
		e.dirtyTouches = make(map[string]int64)
	}
	if prev, ok := e.touched[key]; ok && nowMS-prev < touchInterval.Milliseconds() {
		e.mu.Unlock()
		return
	}
	if len(e.touched) >= maxTrackedTouches {
		clear(e.touched)
	}
	if len(e.dirtyTouches) >= maxTrackedTouches {
		clear(e.dirtyTouches)
	}
	e.touched[key] = nowMS
	e.dirtyTouches[key] = nowMS
	flush = len(e.dirtyTouches) >= storage.BatchSize
	e.mu.Unlock()
	if flush {
		_ = e.FlushTouches(ctx)
	}
}

// FlushTouches persists coalesced cover LRU access timestamps in bounded
// transactions. LRU timestamps are advisory, so individual callers ignore
// transient write errors while Evict and Shutdown call FlushTouches explicitly.
func (e *Engine) FlushTouches(ctx context.Context) error {
	type touchItem struct {
		key string
		at  int64
	}
	for {
		var batch []touchItem
		e.mu.Lock()
		if len(e.dirtyTouches) == 0 {
			e.mu.Unlock()
			return nil
		}
		batch = make([]touchItem, 0, min(len(e.dirtyTouches), storage.BatchSize))
		for k, at := range e.dirtyTouches {
			batch = append(batch, touchItem{key: k, at: at})
			delete(e.dirtyTouches, k)
			if len(batch) >= storage.BatchSize {
				break
			}
		}
		e.mu.Unlock()
		err := e.Queue.Store.Write(ctx, 0, func(tx *sql.Tx) error {
			stmt, err := tx.PrepareContext(ctx, "UPDATE thumbnails SET accessed=? WHERE key=? AND accessed<?")
			if err != nil {
				return err
			}
			defer stmt.Close()
			for _, item := range batch {
				if _, err := stmt.ExecContext(ctx, item.at, item.key, item.at); err != nil {
					return err
				}
			}
			return nil
		})
		if err != nil {
			return err
		}
	}
}

// Subscribe returns a channel closed when item's cover finishes generating,
// plus a cancel function that removes the waiter if the caller stops waiting.
func (e *Engine) Subscribe(item library.Entry) (<-chan struct{}, func()) {
	key := e.Key(item)
	ch := make(chan struct{})
	e.mu.Lock()
	if e.waiters == nil {
		e.waiters = make(map[string][]chan struct{})
	}
	e.waiters[key] = append(e.waiters[key], ch)
	e.mu.Unlock()
	unsubscribe := sync.OnceFunc(func() {
		e.mu.Lock()
		list := e.waiters[key]
		for i, w := range list {
			if w == ch {
				list[i] = list[len(list)-1]
				list = list[:len(list)-1]
				break
			}
		}
		if len(list) == 0 {
			delete(e.waiters, key)
		} else {
			e.waiters[key] = list
		}
		e.mu.Unlock()
	})
	return ch, unsubscribe
}

func (e *Engine) notifyReady(key string) {
	e.mu.Lock()
	list := e.waiters[key]
	delete(e.waiters, key)
	e.mu.Unlock()
	for _, ch := range list {
		close(ch)
	}
}

// Bytes is the cover cache size recorded in the ledger.
func (e *Engine) Bytes(ctx context.Context) (int64, error) {
	var n int64
	err := e.Queue.Store.QueryRow(ctx, "SELECT value FROM counters WHERE name='thumbnail_bytes'").Scan(&n)
	return n, err
}

// Evict removes least recently used covers until reserve more bytes fit within
// thumbnail.max_size and the cache filesystem keeps its free-space guard. Pinned
// covers are skipped; it fails if nothing else can be removed.
func (e *Engine) Evict(ctx context.Context, reserve int64) error {
	type candidate struct {
		key            string
		size, accessed int64
	}
	cursor := candidate{accessed: math.MinInt64}
	e.budget.Lock()
	defer e.budget.Unlock()
	if err := e.FlushTouches(ctx); err != nil {
		return err
	}
	if err := os.MkdirAll(e.Config.Thumbnail.Path, 0o700); err != nil {
		return err
	}
	for {
		fits, err := e.hasRoom(ctx, reserve)
		if err != nil || fits {
			return err
		}
		rows, err := e.Queue.Store.Query(ctx, `SELECT key,size,accessed FROM thumbnails
			WHERE state='ready' AND (accessed,key)>(?,?) ORDER BY accessed,key LIMIT ?`,
			cursor.accessed, cursor.key, storage.BatchSize)
		batch, err := storage.Collect(rows, err, func(rows *sql.Rows) (candidate, error) {
			var c candidate
			return c, rows.Scan(&c.key, &c.size, &c.accessed)
		})
		if err != nil {
			return err
		}
		if len(batch) == 0 {
			return errors.New("thumbnail cache has no reclaimable space")
		}
		for _, c := range batch {
			cursor = c
			var removed bool
			if removed, err = e.evictCover(ctx, c.key, c.size); removed || err != nil {
				break
			}
		}
		if err != nil {
			return err
		}
	}
}

// hasRoom reads the ledger and filesystem guard without walking the cache.
func (e *Engine) hasRoom(ctx context.Context, reserve int64) (bool, error) {
	n, err := e.Bytes(ctx)
	if err != nil {
		return false, err
	}
	total, free, err := mediafs.Space(e.Config.Thumbnail.Path)
	if err != nil {
		return false, err
	}
	return n+reserve <= e.Config.Thumbnail.MaxSize && free >= min(total/20, maxFreeSpaceGuard)+reserve, nil
}

type coverSource struct {
	item     library.Entry
	file     *os.File
	validate func() error
}

// generateCover tries the configured position, then the first frame if seeking yielded no frame.
func (s *coverSource) generateCover(ctx context.Context, output string, percent float64) (int64, error) {
	ctx, cancel := context.WithTimeout(ctx, coverTimeout)
	defer cancel()
	var seconds float64
	if s.item.Kind == "video" {
		seconds = float64(s.item.DurationMS) / 1000 * percent / 100
	}
	size, err := s.extract(ctx, output, seconds)
	if seconds <= 0 || !errors.Is(err, errEmptyOutput) {
		return size, err
	}
	// FFmpeg may have advanced the offset of the inherited descriptor.
	if _, err := s.file.Seek(0, io.SeekStart); err != nil {
		return 0, err
	}
	return s.extract(ctx, output, 0)
}

func (s *coverSource) extract(ctx context.Context, output string, seconds float64) (int64, error) {
	args, err := s.coverArgs(ctx, output, seconds)
	if err != nil {
		return 0, err
	}
	cmd := exec.CommandContext(ctx, "ffmpeg", args...)
	cmd.ExtraFiles = []*os.File{s.file}
	var stderr probe.Diagnostics
	cmd.Stderr = &stderr
	start := time.Now()
	if err := cmd.Run(); err != nil {
		return 0, stderr.WrapContext(ctx, "ffmpeg", time.Since(start), err)
	}
	if err := s.validate(); err != nil {
		return 0, library.ErrConflict
	}
	return thumbnailOutputSize(output)
}

// coverArgs returns the FFmpeg arguments for the requested position. Zero starts at the first frame.
func (s *coverSource) coverArgs(ctx context.Context, output string, seconds float64) ([]string, error) {
	args := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-threads", strconv.Itoa(coverDecodeThreads)}
	filter := coverFilter
	var grid probe.Grid
	tiled := false
	if seconds > 0 && s.item.Kind == "video" {
		args = append(args, "-ss", strconv.FormatFloat(seconds, 'f', 3, 64))
	}
	if s.item.Kind != "video" {
		// FFmpeg versions differ on applying EXIF/irot rotation to images, so
		// the probed rotation is applied explicitly, matching the size the
		// client lays out.
		args = append(args, "-noautorotate")
		filter = rotation(s.item.Rotation) + filter
		if probe.IsHEIF(s.item.Name) {
			grid, tiled = probe.TileGrid(ctx, s.file)
			if _, err := s.file.Seek(0, io.SeekStart); err != nil {
				return nil, err
			}
		}
	}
	args = append(args, "-i", probe.ExtraFilePath())
	if tiled {
		args = append(args, "-filter_complex", grid.Filter()+","+filter+"[cover]", "-map", "[cover]")
	} else {
		args = append(args, "-map", "0:v:0", "-vf", filter)
	}
	return append(args, "-frames:v", "1", "-filter_threads", "1", "-filter_complex_threads", "1", "-c:v", Encoder, "-threads:v", "1", "-quality", coverQuality, "-y", output), nil
}

// evictCover deletes one cover and its ledger row unless a request has it pinned
// or another eviction is deleting it, reporting whether it was removed. The
// caller holds budget.
func (e *Engine) evictCover(ctx context.Context, key string, size int64) (bool, error) {
	e.mu.Lock()
	if e.pins[key] > 0 || e.deleting[key] {
		e.mu.Unlock()
		return false, nil
	}
	e.deleting[key] = true
	e.mu.Unlock()
	defer func() {
		e.mu.Lock()
		delete(e.deleting, key)
		e.mu.Unlock()
	}()
	if err := removeFile(filepath.Join(e.Config.Thumbnail.Path, key+".webp")); err != nil {
		return false, err
	}
	return true, e.forget(ctx, key, size)
}

// busy reports whether a request has key pinned or an eviction is deleting it.
func (e *Engine) busy(key string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.pins[key] > 0 || e.deleting[key]
}

// rotation returns the filters that turn an image clockwise by degrees.
func rotation(degrees int) string {
	switch degrees {
	case 90:
		return "transpose=clock,"
	case 180:
		return "hflip,vflip,"
	case 270:
		return "transpose=cclock,"
	}
	return ""
}

// Run generates one cover and records its outcome in Metrics.
func (e *Engine) Run(ctx context.Context, j jobs.Job) error {
	err := e.run(ctx, j, time.Now())
	if err != nil && ctx.Err() == nil && !errors.Is(err, library.ErrConflict) {
		e.Metrics.Failed.Add(1)
	}
	return err
}

func (e *Engine) run(ctx context.Context, j jobs.Job, start time.Time) error {
	item, err := e.Queue.Index.Media(ctx, j.MediaID)
	if err != nil || item.Version != j.Version {
		return library.ErrConflict
	}
	if j.Parameters != e.Parameters {
		return e.Queue.Finish(ctx, j, "stale", "thumbnail_parameters_changed")
	}
	if item.Kind == "video" && item.DurationMS <= 0 {
		return e.Queue.Finish(ctx, j, "failed", "unknown_duration")
	}
	if err := e.takeWorker(ctx); err != nil {
		return err
	}
	defer e.releaseWorker()
	if err = e.Evict(ctx, int64(cap(e.workerSlots))*coverReserve); err != nil {
		return err
	}
	f, validate, err := e.Queue.Index.OpenMedia(ctx, item)
	if err != nil {
		return err
	}
	defer f.Close()
	tmp, err := os.CreateTemp(e.Config.Thumbnail.Path, ".frame-*.webp")
	if err != nil {
		return err
	}
	temp := tmp.Name()
	tmp.Close()
	defer os.Remove(temp)
	source := coverSource{item: item, file: f, validate: validate}
	size, err := source.generateCover(ctx, temp, e.Config.Thumbnail.Percent)
	if err != nil {
		return err
	}
	if err = os.Chmod(temp, 0o600); err != nil {
		return err
	}
	output, err := os.OpenFile(temp, os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	err = output.Sync()
	output.Close()
	if err != nil {
		return err
	}
	key := e.Key(item)
	e.budget.Lock()
	if err = os.Rename(temp, filepath.Join(e.Config.Thumbnail.Path, key+".webp")); err != nil {
		e.budget.Unlock()
		return err
	}
	err = e.Queue.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		var current string
		if err := tx.QueryRowContext(ctx, `SELECT e.version FROM entries e JOIN directories d ON d.id=e.directory_id WHERE e.media_id=? AND e.generation=d.generation`, item.ID).Scan(&current); err != nil {
			return err
		}
		if current != item.Version {
			return library.ErrConflict
		}
		if err := e.recordCover(ctx, tx, key, item, size); err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, "UPDATE versions SET status='ready',error='' WHERE media_id=? AND version=?", item.ID, item.Version); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE jobs SET state='done',lease=0 WHERE id=?", j.ID)
		return err
	})
	if err != nil {
		os.Remove(filepath.Join(e.Config.Thumbnail.Path, key+".webp"))
		e.budget.Unlock()
		return err
	}
	e.budget.Unlock()
	e.notifyReady(key)
	elapsed := time.Since(start)
	e.Metrics.Generated.Add(1)
	e.Metrics.GenerateNS.Add(elapsed.Nanoseconds())
	e.logger().Debug("thumbnail_generated", "media_id", item.ID, "kind", item.Kind, "duration_ms", elapsed.Milliseconds())
	return e.Evict(ctx, 0)
}

var errEmptyOutput = errors.New("thumbnail output empty")

func thumbnailOutputSize(path string) (int64, error) {
	stat, err := os.Stat(path)
	if err != nil {
		return 0, fmt.Errorf("stat thumbnail output: %w", err)
	}
	size := stat.Size()
	switch {
	case size <= 0:
		return 0, fmt.Errorf("%w: size_bytes=%d", errEmptyOutput, size)
	case size > maxCoverSize:
		return 0, fmt.Errorf("thumbnail output oversized: size_bytes=%d max_bytes=%d", size, maxCoverSize)
	}
	return size, nil
}

// forget deletes a cover's ledger row and subtracts its size, once. The caller
// has already removed the file and holds budget.
func (e *Engine) forget(ctx context.Context, key string, size int64) error {
	return e.Queue.Store.Write(ctx, 0, func(tx *sql.Tx) error {
		var mediaID string
		if err := tx.QueryRowContext(ctx, "SELECT media_id FROM thumbnails WHERE key=?", key).Scan(&mediaID); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return nil
			}
			return err
		}
		r, err := tx.ExecContext(ctx, "DELETE FROM thumbnails WHERE key=?", key)
		if err != nil {
			return err
		}
		n, err := r.RowsAffected()
		if err != nil {
			return err
		}
		if n > 0 {
			if _, err = tx.ExecContext(ctx, "UPDATE counters SET value=max(0,value-?) WHERE name='thumbnail_bytes'", size); err != nil {
				return err
			}
			_, err = tx.ExecContext(ctx, "UPDATE directories SET versions_dirty=1 WHERE id=(SELECT directory_id FROM media WHERE id=?)", mediaID)
		}
		return err
	})
}

func (e *Engine) logger() *slog.Logger {
	if e.Logger == nil {
		return slog.New(slog.DiscardHandler)
	}
	return e.Logger
}

// recordCover charges a published file to the shared LRU. A collage references
// its first immutable source to satisfy the existing version foreign key.
func (e *Engine) recordCover(ctx context.Context, tx *sql.Tx, key string, source library.Entry, size int64) error {
	var prior int64
	err := tx.QueryRowContext(ctx, "SELECT size FROM thumbnails WHERE key=?", key).Scan(&prior)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO thumbnails(key,media_id,version,size,accessed) VALUES(?,?,?,?,?) ON CONFLICT(key) DO UPDATE SET size=excluded.size,accessed=excluded.accessed`, key, source.ID, source.Version, size, e.Queue.Now().UnixMilli()); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "UPDATE counters SET value=value+? WHERE name='thumbnail_bytes'", size-prior); err != nil {
		return err
	}
	return nil
}

// takeWorker shares the process limit between extraction and composition.
func (e *Engine) takeWorker(ctx context.Context) error {
	select {
	case e.workerSlots <- struct{}{}:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (e *Engine) releaseWorker() { <-e.workerSlots }

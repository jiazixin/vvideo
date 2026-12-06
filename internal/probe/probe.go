// Package probe reads media metadata with ffprobe and EXIF, and runs the probe
// jobs that fill in dimensions, duration and capture time.
package probe

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json/v2"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"vvideo/internal/jobs"
	"vvideo/internal/library"
	"vvideo/internal/mediafs"
)

const (
	// probeTimeout bounds one ffprobe run.
	probeTimeout = 60 * time.Second
	// maxProbeOutput bounds ffprobe's JSON output.
	maxProbeOutput = 1 << 20
	// maxDurationSeconds rejects durations of ten years or more as bogus.
	maxDurationSeconds = 10 * 365 * 24 * 60 * 60
)

// ffprobeEntries selects the fields Run reads from ffprobe's JSON output.
const ffprobeEntries = "format=duration:format_tags=creation_time:" +
	"stream=codec_type,width,height,duration:stream_tags=creation_time:stream_side_data=rotation"

// Result is the metadata of one media version. EffectiveTime is the sort time:
// the capture time when one is trustworthy, otherwise the modification time;
// CapturedSource records which.
type Result struct {
	Width, Height, Rotation     int
	DurationMS, EffectiveTime   int64
	CapturedRaw, CapturedSource string
}

// boundedBuffer rejects tool output beyond Limit, failing the command.
type boundedBuffer struct {
	bytes.Buffer
	Limit int
}

func (b *boundedBuffer) Write(p []byte) (int, error) {
	if b.Len()+len(p) > b.Limit {
		return 0, errors.New("tool output exceeds bound")
	}
	return b.Buffer.Write(p)
}

// Diagnostics keeps the start of a tool's stderr for error messages. It never
// fails a write, so verbose diagnostics cannot turn success into failure.
type Diagnostics struct {
	buf bytes.Buffer
}

const diagnosticsLimit = 2048

// Write implements io.Writer. It keeps output up to the diagnostics limit and
// discards the rest without failing the writer.
func (d *Diagnostics) Write(p []byte) (int, error) {
	if room := diagnosticsLimit - d.buf.Len(); room > 0 {
		d.buf.Write(p[:min(len(p), room)])
	}
	return len(p), nil
}

// Wrap annotates a tool failure with its captured stderr, if any.
func (d *Diagnostics) Wrap(tool string, err error) error {
	if text := strings.TrimSpace(d.buf.String()); text != "" {
		return fmt.Errorf("%s: %w: %s", tool, err, text)
	}
	return fmt.Errorf("%s: %w", tool, err)
}

// WrapContext annotates a tool failure with its run time, deadline status and captured stderr.
func (d *Diagnostics) WrapContext(ctx context.Context, tool string, elapsed time.Duration, err error) error {
	timeout := errors.Is(ctx.Err(), context.DeadlineExceeded)
	return d.Wrap(fmt.Sprintf("%s: duration_ms=%d timeout=%t", tool, elapsed.Milliseconds(), timeout), err)
}

// ExtraFilePath names, inside a child process, the first descriptor passed via
// exec.Cmd.ExtraFiles. Tools read media through it so the source path is never
// reopened by name.
func ExtraFilePath() string {
	if runtime.GOOS == "darwin" {
		return "/dev/fd/3"
	}
	return "/proc/self/fd/3"
}

// Run probes the open file f, the published version e, with a pure-Go fast path
// for common image formats and ffprobe for videos or unrecognized images.
func Run(ctx context.Context, f *os.File, e library.Entry) (Result, error) {
	if e.Kind == "image" && ctx.Err() == nil {
		if r, ok := probeImageFast(f, e); ok {
			return r, nil
		}
		if _, err := f.Seek(0, io.SeekStart); err != nil {
			return Result{}, err
		}
	}
	ctx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "ffprobe", "-v", "error", "-show_entries", ffprobeEntries, "-of", "json", ExtraFilePath())
	cmd.ExtraFiles = []*os.File{f}
	out := &boundedBuffer{Limit: maxProbeOutput}
	var stderr Diagnostics
	cmd.Stdout = out
	cmd.Stderr = &stderr
	start := time.Now()
	if err := cmd.Run(); err != nil {
		err = stderr.WrapContext(ctx, "ffprobe", time.Since(start), err)
		// An FFmpeg too old for HEIF still leaves the item properties.
		r := Result{Width: 1, Height: 1, EffectiveTime: e.Mtime, CapturedSource: "mtime"}
		if e.Kind == "image" && IsHEIF(e.Name) && applyHEIF(&r, f, e) {
			return r, nil
		}
		return Result{}, err
	}
	var data struct {
		Streams []struct {
			CodecType string `json:"codec_type"`
			Width     int    `json:"width"`
			Height    int    `json:"height"`
			Duration  string `json:"duration"`
			Tags      struct {
				CreationTime string `json:"creation_time"`
			} `json:"tags"`
			SideData []struct {
				Rotation int `json:"rotation"`
			} `json:"side_data_list"`
		} `json:"streams"`
		Format struct {
			Duration string `json:"duration"`
			Tags     struct {
				CreationTime string `json:"creation_time"`
			} `json:"tags"`
		} `json:"format"`
	}
	if err := json.Unmarshal(out.Bytes(), &data); err != nil {
		return Result{}, fmt.Errorf("ffprobe: invalid JSON output: %w", err)
	}
	r := Result{Width: 1, Height: 1, EffectiveTime: e.Mtime, CapturedSource: "mtime"}
	r.CapturedRaw = data.Format.Tags.CreationTime
	for _, s := range data.Streams {
		if s.CodecType == "video" {
			r.Width = max(1, s.Width)
			r.Height = max(1, s.Height)
			if len(s.SideData) > 0 {
				r.Rotation = s.SideData[0].Rotation
			}
			if r.CapturedRaw == "" {
				r.CapturedRaw = s.Tags.CreationTime
			}
			if data.Format.Duration == "" {
				data.Format.Duration = s.Duration
			}
			break
		}
	}
	duration, err := strconv.ParseFloat(data.Format.Duration, 64)
	if err == nil && duration > 0 && duration < maxDurationSeconds {
		r.DurationMS = int64(duration * 1000)
	}
	if r.CapturedRaw != "" {
		if t, err := time.Parse(time.RFC3339Nano, r.CapturedRaw); err == nil && plausible(t) {
			r.EffectiveTime = t.UnixNano()
			r.CapturedSource = "container_creation_time"
		}
	}
	if e.Kind == "image" && IsHEIF(e.Name) {
		applyHEIF(&r, f, e)
	} else if e.Kind == "image" {
		if _, err = f.Seek(0, io.SeekStart); err != nil {
			return r, err
		}
		raw, offset, rotation := Exif(f)
		if raw != "" {
			r.CapturedRaw = raw
			r.EffectiveTime, r.CapturedSource = CapturedTime(raw, offset, e.Mtime)
		}
		if rotation != 0 {
			r.Rotation = rotation
		}
	}
	return r, nil
}

// IsHEIF reports whether name is a HEIF or AVIF image by its extension.
func IsHEIF(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".heic", ".heif", ".avif":
		return true
	}
	return false
}

// applyHEIF takes the size, rotation and capture time of e's primary image
// from its HEIF item properties, reporting whether they could be read.
func applyHEIF(r *Result, f *os.File, e library.Entry) bool {
	h, err := ReadHEIF(f, e.Size)
	if err != nil {
		return false
	}
	r.Width, r.Height, r.Rotation = h.Width, h.Height, h.Rotation
	if h.CapturedRaw != "" {
		r.CapturedRaw = h.CapturedRaw
		r.EffectiveTime, r.CapturedSource = CapturedTime(h.CapturedRaw, h.Offset, e.Mtime)
	}
	return true
}

// Worker runs probe jobs. Rescan is called when the file on disk no longer matches the
// index so a scan can pick up the change.
type Worker struct {
	Queue      *jobs.Queue
	Parameters string
	tool       func(context.Context, *os.File, library.Entry) (Result, error)
	Rescan     func()
}

// Run probes the job's media version once its file has kept the same
// fingerprint for library.StabilityDelay, then stores the metadata and queues
// its cover.
func (w *Worker) Run(ctx context.Context, j jobs.Job) error {
	e, err := w.Queue.Index.Media(ctx, j.MediaID)
	if err != nil || e.Version != j.Version {
		return library.ErrConflict
	}
	f, validate, err := w.Queue.Index.OpenMedia(ctx, e)
	if err != nil {
		if w.Rescan != nil {
			w.Rescan()
		}
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	fp := mediafs.Fingerprint(info)
	if w.Queue.Now().UnixMilli()-j.FirstObserved < library.StabilityDelay.Milliseconds() || fp != j.Fingerprint {
		return w.Queue.Delay(ctx, j, fp)
	}
	tool := w.tool
	if tool == nil {
		tool = Run
	}
	r, err := tool(ctx, f, e)
	if err != nil {
		return err
	}
	if err = validate(); err != nil {
		if w.Rescan != nil {
			w.Rescan()
		}
		return library.ErrConflict
	}
	return w.save(ctx, j, e, r)
}

// save stores r for version e and queues the next step, unless a newer
// version was published while the tool ran.
func (w *Worker) save(ctx context.Context, j jobs.Job, e library.Entry, r Result) error {
	return w.Queue.Store.Write(ctx, 1, func(tx *sql.Tx) error {
		var current string
		if err := tx.QueryRowContext(ctx, `SELECT e.version FROM entries e JOIN directories d ON d.id=e.directory_id WHERE e.media_id=? AND e.generation=d.generation`, e.ID).Scan(&current); err != nil {
			return err
		}
		if current != e.Version {
			return library.ErrConflict
		}
		if _, err := tx.ExecContext(ctx, `UPDATE versions SET width=?,height=?,rotation=?,duration_ms=?,captured_raw=?,captured_source=?,effective_time=?,status='probe_ready' WHERE media_id=? AND version=?`, r.Width, r.Height, r.Rotation, r.DurationMS, r.CapturedRaw, r.CapturedSource, r.EffectiveTime, e.ID, e.Version); err != nil {
			return err
		}
		// A changed capture time reorders the directory. Leave it for
		// Index.PublishProbedTimes, which applies many results per revision
		// change so clients are not forced to relocate after every probe.
		state := "done"
		if r.EffectiveTime != e.EffectiveTime {
			state = "probed"
		}
		if _, err := tx.ExecContext(ctx, "UPDATE jobs SET state=?,lease=0 WHERE id=?", state, j.ID); err != nil {
			return err
		}
		if e.Kind == "video" && r.DurationMS <= 0 {
			_, err := tx.ExecContext(ctx, "UPDATE versions SET status='unsupported',error='unknown_duration' WHERE media_id=? AND version=?", e.ID, e.Version)
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO jobs(media_id,version,kind,parameters,due) VALUES(?,?,'thumbnail',?,?) ON CONFLICT(media_id,version,kind,parameters) DO NOTHING`, e.ID, e.Version, w.Parameters, w.Queue.Now().UnixMilli())
		return err
	})
}

// Parameters is the cover job parameter string for a cover taken at percent
// of the video's duration. Changing any part of it invalidates cached covers.
func Parameters(percent float64) string {
	return fmt.Sprintf("percent=%s;width=640;quality=80;format=webp", strconv.FormatFloat(percent, 'g', -1, 64))
}

// CapturedTime parses an EXIF original time only with its explicit offset; it
// never infers a timezone from a server or phone setting. Missing, unparsable or
// implausible times fall back to the file modification time.
func CapturedTime(raw, offset string, mtime int64) (int64, string) {
	if strings.TrimSpace(offset) == "" {
		return mtime, "mtime"
	}
	t, err := time.Parse("2006:01:02 15:04:05-07:00", raw+offset)
	if err != nil || !plausible(t) {
		return mtime, "mtime"
	}
	return t.UnixNano(), "exif_datetime_original"
}

func plausible(t time.Time) bool { return t.Year() >= 1970 && t.Year() <= 2100 }

package thumbnail

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"vvideo/internal/library"
	"vvideo/internal/probe"
)

func TestThumbnailOutputSize(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name    string
		size    int64
		wantErr string
	}{
		{"missing", -1, "stat thumbnail output:"},
		{"empty", 0, "thumbnail output empty: size_bytes=0"},
		{"oversized", maxCoverSize + 1, fmt.Sprintf("thumbnail output oversized: size_bytes=%d max_bytes=%d", maxCoverSize+1, maxCoverSize)},
		{"one byte", 1, ""},
		{"at limit", maxCoverSize, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "cover.webp")
			if tc.size >= 0 {
				if err := os.WriteFile(path, nil, 0o600); err != nil {
					t.Fatal(err)
				}
				if err := os.Truncate(path, tc.size); err != nil {
					t.Fatal(err)
				}
			}
			size, err := thumbnailOutputSize(path)
			if tc.wantErr == "" {
				if err != nil || size != tc.size {
					t.Errorf("got (%d, %v), want (%d, nil)", size, err, tc.size)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Errorf("got %v, want %q", err, tc.wantErr)
			}
			if tc.size < 0 && !errors.Is(err, fs.ErrNotExist) {
				t.Errorf("got %v, want fs.ErrNotExist", err)
			}
		})
	}
}

func TestFFmpegFailureDiagnostics(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name    string
		expired bool
		stderr  string
		want    string
	}{
		{"exit", false, "encoder failed\n", "ffmpeg: duration_ms=42 timeout=false: exit status 1: encoder failed"},
		{"deadline", true, "", "ffmpeg: duration_ms=42 timeout=true: signal: killed"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			cause := errors.New("exit status 1")
			if tc.expired {
				var cancel context.CancelFunc
				ctx, cancel = context.WithDeadline(ctx, time.Now())
				defer cancel()
				cause = errors.New("signal: killed")
			}
			var diagnostics probe.Diagnostics
			diagnostics.Write([]byte(tc.stderr))
			err := diagnostics.WrapContext(ctx, "ffmpeg", 42*time.Millisecond, cause)
			if err.Error() != tc.want || !errors.Is(err, cause) {
				t.Errorf("got %q, want %q wrapping %v", err, tc.want, cause)
			}
		})
	}
}

func TestCoverInputOptions(t *testing.T) {
	engine := &Engine{}
	engine.Config.Workers.Thumbnail = 32
	engine.Config.Thumbnail.Percent = 12.5
	args, err := engine.coverArgs(t.Context(), library.Entry{Kind: "video", DurationMS: 8000}, nil, "out.webp")
	if err != nil {
		t.Fatal(err)
	}
	input := slices.Index(args, "-i")
	if input < 0 {
		t.Fatal("missing input", args)
	}
	for option, want := range map[string]string{"-threads": "1", "-ss": "1.000"} {
		i := slices.Index(args[:input], option)
		if i < 0 || i+1 >= input || args[i+1] != want {
			t.Errorf("expected input option %s %s in %v", option, want, args)
		}
	}
}

package thumbnail

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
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
	t.Parallel()
	for _, tc := range []struct {
		name    string
		kind    string
		seconds float64
		wantSS  string
	}{
		{"video seek", "video", 1, "1.000"},
		{"video first frame", "video", 0, ""},
		{"image", "image", 1, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			source := coverSource{item: library.Entry{Kind: tc.kind}}
			args, err := source.coverArgs(t.Context(), "out.webp", tc.seconds)
			if err != nil {
				t.Fatal(err)
			}
			input := slices.Index(args, "-i")
			if input < 0 || input+1 >= len(args) || args[input+1] != probe.ExtraFilePath() {
				t.Fatalf("invalid input in %v", args)
			}
			threads := slices.Index(args[:input], "-threads")
			if threads < 0 || threads+1 >= input || args[threads+1] != "1" {
				t.Errorf("missing decoder thread limit in %v", args)
			}
			seek := slices.Index(args, "-ss")
			if tc.wantSS == "" {
				if seek >= 0 {
					t.Errorf("unexpected seek in %v", args)
				}
			} else if seek < 0 || seek+1 >= input || args[seek+1] != tc.wantSS {
				t.Errorf("want input option -ss %s in %v", tc.wantSS, args)
			}
			if slices.Contains(args[:input], "-noautorotate") != (tc.kind == "image") {
				t.Errorf("unexpected rotation options for %s in %v", tc.kind, args)
			}
		})
	}
}

func TestGenerateCover(t *testing.T) {
	const (
		empty      = `: > "$output"`
		write      = `printf cover > "$output"`
		fail       = `echo "encoder failed" >&2; exit 1`
		remove     = `rm "$output"`
		emptyError = "thumbnail output empty: size_bytes=0"
	)
	oversize := fmt.Sprintf(`dd if=/dev/zero of="$output" bs=1 count=1 seek=%d 2>/dev/null`, maxCoverSize)
	for _, tc := range []struct {
		name       string
		kind       string
		percent    float64
		onSeek     string
		atStart    string
		conflictAt int
		wantCalls  string
		wantError  string
	}{
		{"fallback rewinds", "video", 12.5, empty, write, 0, "1.000 start", ""},
		{"seek succeeds", "video", 12.5, write, fail, 0, "1.000", ""},
		{"seek fails", "video", 12.5, fail, write, 0, "1.000", "encoder failed"},
		{"fallback fails", "video", 12.5, empty, fail, 0, "1.000 start", "encoder failed"},
		{"both empty", "video", 12.5, empty, empty, 0, "1.000 start", emptyError},
		{"image empty", "image", 12.5, fail, empty, 0, "start", emptyError},
		{"zero percent empty", "video", 0, fail, empty, 0, "start", emptyError},
		{"seek conflict", "video", 12.5, empty, write, 1, "1.000", library.ErrConflict.Error()},
		{"fallback conflict", "video", 12.5, empty, write, 2, "1.000 start", library.ErrConflict.Error()},
		{"missing output", "video", 12.5, remove, write, 0, "1.000", "stat thumbnail output:"},
		{"oversized output", "video", 12.5, oversize, write, 0, "1.000", "thumbnail output oversized:"},
		{"oversized fallback", "video", 12.5, empty, oversize, 0, "1.000 start", "thumbnail output oversized:"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
			// Read fd 3 directly so each subprocess consumes the shared file offset.
			script := `#!/bin/sh
set -eu
position=start
previous=''
for arg do
    if [ "$previous" = "-ss" ]; then position=$arg; fi
    previous=$arg
done
output=$previous
echo "$position" >> "$output.calls"
[ "$(cat <&3)" = "source bytes" ] || { echo "source not at start" >&2; exit 2; }
case "$position" in
    start) ` + tc.atStart + ` ;;
    *) ` + tc.onSeek + ` ;;
esac
`
			if err := os.WriteFile(filepath.Join(dir, "ffmpeg"), []byte(script), 0o700); err != nil {
				t.Fatal(err)
			}
			input := filepath.Join(dir, "input")
			if err := os.WriteFile(input, []byte("source bytes"), 0o600); err != nil {
				t.Fatal(err)
			}
			f, err := os.Open(input)
			if err != nil {
				t.Fatal(err)
			}
			defer f.Close()
			output := filepath.Join(dir, "cover.webp")
			if err := os.WriteFile(output, nil, 0o600); err != nil {
				t.Fatal(err)
			}
			validations := 0
			source := coverSource{
				item: library.Entry{Kind: tc.kind, DurationMS: 8000},
				file: f,
				validate: func() error {
					validations++
					if validations == tc.conflictAt {
						return library.ErrConflict
					}
					return nil
				},
			}
			size, err := source.generateCover(t.Context(), output, tc.percent)
			if tc.wantError == "" {
				if err != nil || size != int64(len("cover")) {
					t.Errorf("got (%d, %v), want (%d, nil)", size, err, len("cover"))
				}
			} else if err == nil || !strings.Contains(err.Error(), tc.wantError) || size != 0 {
				t.Errorf("got (%d, %v), want (0, %q)", size, err, tc.wantError)
			}
			wantValidations := len(strings.Fields(tc.wantCalls))
			if tc.wantError == "encoder failed" {
				wantValidations--
				exit, ok := errors.AsType[*exec.ExitError](err)
				if !ok || exit.ExitCode() != 1 || !strings.HasPrefix(err.Error(), "ffmpeg:") {
					t.Errorf("expected wrapped ffmpeg exit status 1, got %v", err)
				}
			}
			if validations != wantValidations {
				t.Errorf("validated %d times, want %d", validations, wantValidations)
			}
			calls, err := os.ReadFile(output + ".calls")
			if err != nil {
				t.Fatal(err)
			}
			if got := strings.Join(strings.Fields(string(calls)), " "); got != tc.wantCalls {
				t.Errorf("ffmpeg positions = %q, want %q", got, tc.wantCalls)
			}
		})
	}
}

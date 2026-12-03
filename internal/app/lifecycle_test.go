package app

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"vvideo/internal/config"
	"vvideo/internal/storage"
)

func TestShutdownWaitsBeforeClosingStorage(t *testing.T) {
	t.Parallel()
	store, err := storage.Open(t.Context(), filepath.Join(t.TempDir(), "index.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := store.Close(); err != nil {
			t.Error(err)
		}
	})
	application := &App{Store: store, stopped: make(chan struct{})}
	release := make(chan struct{})
	application.wg.Go(func() { <-release })
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := application.Shutdown(ctx); !errors.Is(err, context.Canceled) {
		t.Fatalf("got %v, want context.Canceled", err)
	}
	var value int
	if err := store.QueryRow(t.Context(), "SELECT 1").Scan(&value); err != nil {
		t.Fatalf("storage closed underneath worker: %v", err)
	}
	close(release)
	ctx, cancel = context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	if err := application.Shutdown(ctx); err != nil {
		t.Fatal(err)
	}
	if err := application.Shutdown(ctx); err != nil {
		t.Fatal(err)
	}
	if err := store.QueryRow(ctx, "SELECT 1").Scan(&value); err == nil {
		t.Fatal("storage remained open after shutdown")
	}
}

func TestPendingScanPreservesForce(t *testing.T) {
	t.Parallel()
	application := &App{scanRequests: make(chan struct{}, 1)}
	application.Trigger(false)
	application.Trigger(true)
	application.Trigger(false)
	select {
	case <-application.scanRequests:
		if !application.forceScan.Swap(false) {
			t.Fatal("forced scan was downgraded")
		}
	default:
		t.Fatal("no scan scheduled")
	}
	select {
	case <-application.scanRequests:
		t.Fatal("pending requests did not coalesce")
	default:
	}
}

func TestStartupScan(t *testing.T) {
	// New checks for both tools. Scanning an empty library never invokes them.
	tools := t.TempDir()
	for _, name := range []string{"ffmpeg", "ffprobe"} {
		if err := os.WriteFile(filepath.Join(tools, name), []byte("#!/bin/sh\necho 'V..... libwebp'\n"), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", tools)
	for _, tc := range []struct {
		name              string
		onStartup, manual bool
	}{
		{"disabled", false, false},
		{"manual while disabled", false, true},
		{"enabled", true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			if err := os.Mkdir(filepath.Join(dir, "media"), 0o700); err != nil {
				t.Fatal(err)
			}
			settings := "auth: {token: fixture}\nmedia: [media]\nscan: {cron: '', on_startup: " + strconv.FormatBool(tc.onStartup) + "}\n"
			if err := os.WriteFile(filepath.Join(dir, "config.yaml"), []byte(settings), 0o600); err != nil {
				t.Fatal(err)
			}
			cfg, err := config.Load(config.Source{WorkDir: dir, Path: "config.yaml", Explicit: true})
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			a, err := New(ctx, cfg, nil)
			if err != nil {
				t.Fatal(err)
			}
			defer func() {
				stop, cancelStop := context.WithTimeout(t.Context(), 5*time.Second)
				defer cancelStop()
				if err := a.Shutdown(stop); err != nil {
					t.Error(err)
				}
			}()
			if err := a.Start(ctx); err != nil {
				t.Fatal(err)
			}
			if tc.manual {
				a.Trigger(false)
			}
			if !tc.onStartup && !tc.manual {
				if err := a.Shutdown(ctx); err != nil {
					t.Fatal(err)
				}
				// A request would either remain queued or create its staging directory
				// before checking cancellation. Shutdown joins the consumer first.
				_, err := os.Stat(config.StageDir(cfg.Data))
				if len(a.scanRequests) != 0 || !errors.Is(err, os.ErrNotExist) {
					t.Fatalf("unexpected startup scan: queued=%d, stage stat=%v", len(a.scanRequests), err)
				}
				return
			}
			for {
				var round int
				if err := a.Store.QueryRow(ctx, "SELECT applied_round FROM libraries").Scan(&round); err != nil {
					t.Fatal(err)
				}
				if round == 1 {
					break
				}
				select {
				case <-ctx.Done():
					t.Fatal("scan did not complete", ctx.Err())
				case <-time.After(10 * time.Millisecond):
				}
			}
		})
	}
}

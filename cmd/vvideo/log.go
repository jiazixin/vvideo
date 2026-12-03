package main

import (
	"io"
	"log/slog"
	"os"
	"path/filepath"

	"vvideo/internal/config"
)

// newLogger builds the configured logger and a function that releases its
// output: the log file, or nothing for stdout. A log file is
// appended to, never truncated or rotated, so external rotation must use
// copytruncate.
func newLogger(c config.Config, stdout io.Writer) (*slog.Logger, func() error, error) {
	w, closeOutput := stdout, func() error { return nil }
	if c.Log.File != "" {
		if err := os.MkdirAll(filepath.Dir(c.Log.File), 0o750); err != nil {
			return nil, nil, err
		}
		f, err := os.OpenFile(c.Log.File, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o640)
		if err != nil {
			return nil, nil, err
		}
		w, closeOutput = f, f.Close
	}
	options := &slog.HandlerOptions{Level: c.Log.Level}
	if c.Log.Format == "text" {
		return slog.New(slog.NewTextHandler(w, options)), closeOutput, nil
	}
	return slog.New(slog.NewJSONHandler(w, options)), closeOutput, nil
}

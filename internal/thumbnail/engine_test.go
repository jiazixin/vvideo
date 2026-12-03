package thumbnail

import (
	"slices"
	"testing"

	"vvideo/internal/library"
)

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

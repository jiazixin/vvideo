package library

import (
	"path/filepath"
	"strings"
	"testing"

	"vvideo/internal/storage"
)

func TestCoverQueryPlans(t *testing.T) {
	store, err := storage.Open(t.Context(), filepath.Join(t.TempDir(), "data.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	for _, projection := range []string{"e.media_id,e.version", entryColumns} {
		rows, err := store.Query(t.Context(), "EXPLAIN QUERY PLAN SELECT "+projection+coverFrom, 1)
		if err != nil {
			t.Fatal(err)
		}
		var plan strings.Builder
		for rows.Next() {
			var id, parent, unused int
			var detail string
			if err := rows.Scan(&id, &parent, &unused, &detail); err != nil {
				t.Fatal(err)
			}
			plan.WriteString(detail + "\n")
		}
		if err := rows.Err(); err != nil {
			t.Fatal(err)
		}
		rows.Close()
		t.Log(plan.String())
		if !strings.Contains(plan.String(), "SEARCH e USING INDEX entry_capture") || strings.Contains(plan.String(), "TEMP B-TREE") || strings.Contains(plan.String(), "SCAN ") {
			t.Fatal("cover selection requires indexed lookups in display order")
		}
	}
}

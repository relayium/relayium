//go:build !windows

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"testing"
)

// Use the real store. A successful inspect followed by another inspect isn't
// enough proof: assert the counter, then actually consume the entire allowance.
func TestInspectRetentionE2E(t *testing.T) {
	for _, tc := range []struct {
		name  string
		flags []string
		limit int
	}{
		{"default", nil, 0}, {"burn", []string{"--burn"}, 1},
		{"resumable", []string{"--resumable", "--max-downloads", "2"}, 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newUpEnv(t)
			rc, out, _ := e.up(append(tc.flags, "--json", e.src)...)
			if rc != 0 {
				t.Fatal("upload failed")
			}
			d := decodeUpDoc(t, out)
			t.Chdir(t.TempDir())
			withDownStdin(t, d.Link+"\n", false)
			for _, argv := range [][]string{{"inspect", "-", "--json"}, {"inspect", "--json", d.Link}} {
				var o, errOut bytes.Buffer
				if Run(argv, &o, &errOut) != 0 || errOut.Len() != 0 {
					t.Fatal("inspection failed")
				}
				var got map[string]any
				if json.Unmarshal(o.Bytes(), &got) != nil || len(got) != 7 || got["available"] != true || got["manifestVerified"] != true ||
					got["fileCount"] != float64(1) || got["totalBytes"] != float64(len(e.body)) || got["expiresAt"] != float64(d.ExpiresAt) ||
					got["burnAfterRead"] != (tc.limit == 1) {
					t.Fatal("bad or excessive inspection output")
				}
				v, present := got["maxDownloads"]
				if !present || (tc.limit == 1 && v != float64(1)) || (tc.limit != 1 && v != nil) {
					t.Fatal("inferred unknown limit")
				}
			}
			if entries, err := os.ReadDir("."); err != nil || len(entries) != 0 {
				t.Fatal("inspect wrote to disk")
			}
			f, err := e.store.GetStoredFile(context.Background(), d.ID)
			if err != nil || f.DownloadCount != 0 {
				t.Fatal("inspect consumed a download")
			}
			for range max(tc.limit, 1) {
				if e.download(d.Link) != e.body {
					t.Fatal("download after inspect failed")
				}
			}
			if tc.limit > 0 {
				var o, errOut bytes.Buffer
				var got map[string]any
				if Run([]string{"inspect", d.Link, "--json"}, &o, &errOut) != 1 || json.Unmarshal(o.Bytes(), &got) != nil || got["error"] != "unavailable" || got["available"] != false || got["manifestVerified"] != false || errOut.Len() != 0 {
					t.Fatal("missing safe spent-link diagnosis")
				}
			}
		})
	}
}

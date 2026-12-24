package xfer

import (
	"os"
	"path/filepath"
	"testing"
)

func TestTwoWayHistoryProtected(t *testing.T) {
	parent := t.TempDir()
	root := filepath.Join(parent, "work")
	meta := filepath.Join(root, ".relayium-sync")
	if err := os.MkdirAll(meta, 0700); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{filepath.Join(meta, "index"), filepath.Join(root, "extra")} {
		if err := os.WriteFile(p, []byte("original"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := BuildManifest([]string{root}); err == nil {
		t.Fatal("included private history")
	}
	if _, _, err := BuildManifest([]string{filepath.Join(meta, "index")}); err == nil {
		t.Fatal("allowed explicit state path")
	}
	if err := validateManifest(parent, Manifest{Files: []FileEntry{{Path: "work/.Relayium-sync/index"}}}); err == nil {
		t.Fatal("accepted peer control file")
	}
	if _, err := deleteExtras(parent, Manifest{Files: []FileEntry{{Path: "work/live"}}}); err == nil {
		t.Fatal("pruned paired directory")
	}
	for _, p := range []string{filepath.Join(meta, "index"), filepath.Join(root, "extra")} {
		if data, err := os.ReadFile(p); err != nil || string(data) != "original" {
			t.Fatal("data changed", err)
		}
	}
}

package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/relayium/relayium/internal/cloud"
)

func TestPendingEmptyListAndConfigHint(t *testing.T) {
	var b bytes.Buffer
	dir := t.TempDir()
	o := upOutput{stdout: &b, stderr: &b, json: true, configDir: dir + "/two words"}
	if upPending(dir, o) != 0 || !strings.Contains(b.String(), `"pending":[]`) {
		t.Fatal(b.String())
	}
	if !strings.HasSuffix(o.hint("id"), " --config-dir '"+o.configDir+"'") {
		t.Fatal(o.hint("id"))
	}
}

func TestCleanupKeepsRecordOnSpoolFailure(t *testing.T) {
	dir := t.TempDir()
	op := cloud.UpOperation{ID: strings.Repeat("a", 32), Version: 2}
	base := filepath.Join(cloud.UpJournalDir(dir), op.ID)
	// A nonempty directory makes Remove fail on every platform, even as root.
	nested := filepath.Join(base+".cipher", "entry")
	if err := os.MkdirAll(filepath.Dir(nested), 0700); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{nested, base + ".json"} {
		if err := os.WriteFile(name, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := removeUploadFiles(dir, op); err == nil {
		t.Fatal("expected spool removal failure")
	}
	if _, err := os.Stat(base + ".json"); err != nil {
		t.Fatal("record lost", err)
	}
	if err := os.Remove(nested); err != nil {
		t.Fatal(err)
	}
	if err := removeUploadFiles(dir, op); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(base + ".json"); !os.IsNotExist(err) {
		t.Fatal("record retained after success")
	}
}

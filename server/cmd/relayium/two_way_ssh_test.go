//go:build !windows

package main

import (
	"os"
	"strings"
	"testing"
)

func TestE2ETwoWayIncompatibleOverSSH(t *testing.T) {
	requireSSHE2E(t)
	bin := buildCLI(t)
	f := newSSHFixture(t)
	f.remoteShim(t, "exit 2\n")
	src, dst := t.TempDir(), t.TempDir()
	argv, env := f.pullCmd(bin, "--two-way", "--init", src, "localhost:"+dst)
	argv[1] = "sync"
	_, msg, code := runBounded(t, e2ePushTimeout, bin, argv[1:], "", env)
	if code != 1 || !strings.Contains(msg, "compatible Relayium") {
		t.Fatal(code, msg)
	}
	for _, dir := range []string{src, dst} {
		if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
			t.Fatal(entries, err)
		}
	}
}

//go:build unix

package sshx

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/relayium/relayium/internal/xfer"
)

func TestRemoteHasRelayiumProbeExit(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	for _, tc := range []struct {
		code          string
		found, failed bool
	}{{"0", true, false}, {"1", false, false}, {"127", false, false}, {"2", false, true}, {"255", false, true}} {
		if err := os.WriteFile(filepath.Join(dir, "ssh"), []byte("#!/bin/sh\nexit "+tc.code+"\n"), 0700); err != nil {
			t.Fatal(err)
		}
		found, err := RemoteHasRelayium(xfer.Endpoint{Host: "peer"}, Opts{})
		if found != tc.found || (err != nil) != tc.failed {
			t.Errorf("exit %s returned found=%v err=%v", tc.code, found, err)
		}
	}
}

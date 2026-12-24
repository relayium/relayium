package main

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// Exercise invalid targets at the installed-binary boundary.
// Missing input paths must never be read, and sync --watch must return promptly.
func TestSSHInvalidTargets(t *testing.T) {
	bin := buildCLIExe(t)
	cfg := t.TempDir()
	// A private ssh executable records any attempted launch. Even a regression
	// cannot reach the developer's SSH configuration or the network.
	trap := t.TempDir()
	sshName := "ssh"
	if runtime.GOOS == "windows" {
		sshName += ".exe"
	}
	self, err := os.ReadFile(os.Args[0])
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(trap, sshName), self, 0o700); err != nil {
		t.Fatal(err)
	}
	attempts := filepath.Join(trap, "ssh-attempts")
	source := filepath.Join(trap, "source.txt")
	if err := os.WriteFile(source, []byte("local fixture"), 0o600); err != nil {
		t.Fatal(err)
	}
	env := append(os.Environ(), "HOME="+cfg, "XDG_CONFIG_HOME="+cfg,
		"PATH="+trap, standinLogEnv+"="+attempts, standinRelayiumEnv+"=")
	cases := [][]string{
		{"sync", "--two-way", "--interval", "0s", source, "host:/data"}, {"sync", "--two-way", "--interval", "3s", source, "host:/data"},
		{"push", source, "me@-bad:dir"}, {"push", "-", "user@host name:file"},
		{"push", "-p", "65536", source, "host:dir"}, {"pull", "host:foo", "other:dir"},
		{"sync", "-i", "key", source, "relayium://host"}, {"sync", "--watch", source, "-bad:dir"},
		{"pull", "relayium://host", "-"}, {"push", "-", "-bad:file"},
		{"sync", "--two-way", source, "host:relative"}, {"sync", "--two-way", "--delete", source, "host:/data"},
	}
	for _, args := range cases {
		t.Run(strings.Join(args, " "), func(t *testing.T) {
			out, errout, code := runBounded(t, 5*time.Second, bin, args, "", env)
			if code != 2 || out != "" || errout == "" {
				t.Fatalf("exit=%d stdout=%q stderr=%q", code, out, errout)
			}
		})
	}
	if _, err := os.Stat(attempts); !os.IsNotExist(err) {
		t.Fatalf("invalid command launched SSH: %v", err)
	}
	entries, err := os.ReadDir(cfg)
	if err != nil || len(entries) != 0 {
		t.Fatalf("invalid commands wrote state: %v %v", entries, err)
	}
}

func TestSSHInvalidTargetPreservesStdin(t *testing.T) {
	pr, pw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer pr.Close()
	defer pw.Close()
	old := os.Stdin
	os.Stdin = pr
	defer func() { os.Stdin = old }()
	if _, err := pw.Write([]byte("untouched")); err != nil {
		t.Fatal(err)
	}
	// A closed writer bounds the read on Windows too, where anonymous pipes
	// do not support deadlines. Any consumed bytes make ReadFull fail at EOF.
	if err := pw.Close(); err != nil {
		t.Fatal(err)
	}
	var out, errout bytes.Buffer
	if code := Run([]string{"push", "-", "-bad:file"}, &out, &errout); code != 2 {
		t.Fatalf("exit=%d", code)
	}
	data := make([]byte, 9)
	if _, err := io.ReadFull(pr, data); err != nil || string(data) != "untouched" {
		t.Fatalf("stdin consumed: %q %v", data, err)
	}
}

package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPeriodicAfterFailureAndCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	attempts := 0
	if code := periodic(ctx, time.Millisecond, func() int {
		attempts++
		if attempts == 2 {
			cancel()
		}
		return 1
	}); code != 130 || attempts != 2 {
		t.Fatal(code, attempts)
	}
	if periodic(context.Background(), 0, func() int { return 3 }) != 3 {
		t.Fatal("conflict code lost")
	}
}

func TestE2ESyncOverSSH(t *testing.T) {
	requireSSHE2E(t)
	bin := buildCLI(t)
	f := newSSHFixture(t)
	f.remoteRelayium(t, bin)
	a := t.TempDir()
	b := filepath.Join(t.TempDir(), "two words'box")
	if err := os.Mkdir(b, 0700); err != nil {
		t.Fatal(err)
	}
	run := func(want int, args ...string) string {
		t.Helper()
		argv, env := f.pullCmd(bin, args...)
		argv[1] = "sync"
		out, msg, code := runBounded(t, e2ePushTimeout, bin, argv[1:], "", env)
		if code != want {
			t.Fatalf("%d want %d: %s %s", code, want, out, msg)
		}
		return msg
	}
	writeFile(t, filepath.Join(a, "first"), "a", 0600)
	writeFile(t, filepath.Join(b, "second"), "b", 0600)
	run(0, "--two-way", "--init", "--preview", a, "localhost:"+b)
	assertOnlyFile(t, a, "first", []byte("a"))
	assertOnlyFile(t, b, "second", []byte("b"))
	run(0, "--two-way", "--init", a, "localhost:"+b)
	for _, dir := range []string{a, b} {
		for name, want := range map[string]string{"first": "a", "second": "b"} {
			data, err := os.ReadFile(filepath.Join(dir, name))
			if err != nil || string(data) != want {
				t.Fatal(err, string(data))
			}
		}
	}
	writeFile(t, filepath.Join(a, "first"), "local", 0600)
	writeFile(t, filepath.Join(b, "first"), "remote", 0600)
	if msg := run(3, "--two-way", a, "localhost:"+b); !strings.Contains(msg, "conflicts 1") {
		t.Fatal(msg)
	}
	dst := filepath.Join(t.TempDir(), "missing")
	src := writePayload(t)
	run(0, "--check", "--checksum", src, "localhost:"+dst)
	if _, err := os.Stat(dst); !os.IsNotExist(err) {
		t.Fatal("check created destination")
	}
	run(0, "--checksum", src, "localhost:"+dst)
	assertOnlyFile(t, dst, "hello.bin", e2ePayload)
	if msg := run(0, "--checksum", src, "localhost:"+dst); !strings.Contains(msg, "0 sent, 1 unchanged") {
		t.Fatal(msg)
	}
}

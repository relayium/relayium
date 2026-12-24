package twoway

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func session(t *testing.T, a, b string, o Options) (Report, error) {
	t.Helper()
	ac, bc := net.Pipe()
	deadline := time.Now().Add(10 * time.Second)
	ac.SetDeadline(deadline)
	bc.SetDeadline(deadline)
	peer := make(chan error, 1)
	go func() { defer bc.Close(); peer <- Serve(context.Background(), bc, b) }()
	rep, err := Client(context.Background(), ac, a, o, io.Discard)
	ac.Close()
	if e := <-peer; e != nil && err == nil {
		err = e
	}
	return rep, err
}

func mustSync(t *testing.T, a, b string, o Options) Report {
	t.Helper()
	rep, err := session(t, a, b, o)
	if err != nil {
		t.Fatal(err)
	}
	return rep
}
func put(t *testing.T, dir, name, data string) {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}
func check(t *testing.T, dir, name, want string) {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, name))
	if err != nil || string(data) != want {
		t.Fatalf("%s: got %q want %q err %v", name, data, want, err)
	}
}
func missing(t *testing.T, dir, name string) {
	t.Helper()
	if _, err := os.Lstat(filepath.Join(dir, name)); !os.IsNotExist(err) {
		t.Fatalf("%s exists or inaccessible: %v", name, err)
	}
}
func remove(t *testing.T, dir, name string) {
	t.Helper()
	if err := os.Remove(filepath.Join(dir, name)); err != nil {
		t.Fatal(err)
	}
}
func TestReconcileAcrossRestarts(t *testing.T) {
	a, b := t.TempDir(), t.TempDir()
	put(t, a, "sub/a", "left")
	put(t, b, "b", "right")
	put(t, b, "empty", "")
	r := mustSync(t, a, b, Options{Init: true, Preview: true})
	if r.Sent != 1 || r.Received != 2 {
		t.Fatal(r)
	}
	missing(t, a, meta)
	missing(t, b, meta)
	missing(t, a, "b")
	mustSync(t, a, b, Options{Init: true})
	check(t, a, "b", "right")
	check(t, b, "sub/a", "left")
	check(t, a, "empty", "")
	r = mustSync(t, a, b, Options{})
	if r.Sent+r.Received+r.Conflicts != 0 {
		t.Fatal(r)
	}
	if (runtime.GOOS == "darwin" || runtime.GOOS == "linux") && r.Hashed != 0 {
		t.Fatal("no-op read data", r)
	}
	if mustSync(t, a, b, Options{Checksum: true}).Hashed != 3 {
		t.Fatal("forced scan missed files")
	}
	path := filepath.Join(b, "sub/a")
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	put(t, b, "sub/a", "edit")
	if err = os.Chtimes(path, st.ModTime(), st.ModTime()); err != nil {
		t.Fatal(err)
	}
	put(t, a, "b", "changed")
	r = mustSync(t, a, b, Options{})
	if r.Sent != 1 || r.Received != 1 {
		t.Fatal(r)
	}
	check(t, a, "sub/a", "edit")
	check(t, b, "b", "changed")
	matches, _ := filepath.Glob(filepath.Join(a, meta, "history", "*", "sub/a"))
	if len(matches) != 1 {
		t.Fatal(matches)
	}
	check(t, filepath.Dir(matches[0]), "a", "left")
}
func TestConflictAndTrash(t *testing.T) {
	a, b := t.TempDir(), t.TempDir()
	for _, name := range []string{"one", "both", "del", "keep", "restore"} {
		put(t, a, name, "old")
	}
	mustSync(t, a, b, Options{Init: true})
	put(t, b, "both", "right")
	put(t, a, "both", "left")
	remove(t, a, "one")
	put(t, b, "one", "new")
	remove(t, b, "del")
	remove(t, a, "restore")
	r := mustSync(t, a, b, Options{Trash: true, Preview: true})
	if r.Conflicts != 2 || r.Removed != 2 {
		t.Fatal(r)
	}
	check(t, a, "del", "old")
	check(t, b, "restore", "old")
	r = mustSync(t, a, b, Options{Trash: true})
	if r.Conflicts != 2 || r.Removed != 2 {
		t.Fatal(r)
	}
	missing(t, a, "del")
	missing(t, b, "restore")
	missing(t, a, "one")
	check(t, b, "one", "new")
	check(t, a, "both", "left")
	check(t, b, "both", "right")
	if r = mustSync(t, a, b, Options{}); r.Conflicts != 2 {
		t.Fatal(r)
	}
	put(t, a, "both", "right")
	put(t, a, "one", "new")
	remove(t, b, "keep")
	if r = mustSync(t, a, b, Options{}); r.Conflicts != 0 || r.Sent != 1 {
		t.Fatal(r)
	}
	check(t, b, "keep", "old")
}
func TestGuardMountIdentityLockAndMissingState(t *testing.T) {
	a, b, x, y := t.TempDir(), t.TempDir(), t.TempDir(), t.TempDir()
	put(t, a, "original", "keep")
	mustSync(t, a, b, Options{Init: true})
	mustSync(t, x, y, Options{Init: true})
	remove(t, b, "original")
	if _, err := session(t, a, b, Options{Trash: true}); err == nil {
		t.Fatal("accepted empty root removal")
	}
	for _, d := range []string{x, t.TempDir()} {
		if _, err := session(t, a, d, Options{}); err == nil {
			t.Fatal("accepted wrong directory")
		}
		missing(t, d, "original")
	}
	s, err := openSide(a, Options{})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := session(t, a, b, Options{}); err == nil {
		t.Fatal("ignored lock")
	}
	s.close()
	put(t, b, index, "{")
	if _, err := session(t, a, b, Options{}); err == nil {
		t.Fatal("accepted malformed state")
	}
	check(t, a, "original", "keep")
}
func TestNamespaceAndLinks(t *testing.T) {
	for _, n := range []string{"", ".", "../escape", "/root", "x/../y", "a\\b", "a:b", ".RELAYIUM-sync/state", "a\x00b"} {
		if validName(n) {
			t.Fatal(n)
		}
	}
	for _, pair := range [][2]string{{"data", "DATA"}, {"a", "A/b"}} {
		if _, err := union(tree{pair[0]: {}}, tree{pair[1]: {}}); err == nil {
			t.Fatal(pair)
		}
	}
	if runtime.GOOS == "windows" {
		return
	}
	a, b := t.TempDir(), t.TempDir()
	if err := os.Symlink(t.TempDir(), filepath.Join(a, "sym")); err != nil {
		t.Fatal(err)
	}
	if _, err := session(t, a, b, Options{Init: true}); err == nil {
		t.Fatal("accepted symlink")
	}
	missing(t, a, meta)
	missing(t, b, meta)
}
func TestReceiveAbortsBeforeClobber(t *testing.T) {
	a, b := t.TempDir(), t.TempDir()
	put(t, a, "data", "old")
	mustSync(t, a, b, Options{Init: true})
	s, err := openSide(a, Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer s.close()
	ctx := context.Background()
	if _, err = s.scan(ctx); err != nil {
		t.Fatal(err)
	}
	want := file{Size: 4, Hash: fmt.Sprintf("%x", sha256.Sum256([]byte("good")))}
	for _, body := range []string{"go", "evil"} {
		if err = s.receive(ctx, strings.NewReader(body), "data", want); err == nil {
			t.Fatal("accepted incomplete/corrupt file")
		}
		check(t, a, "data", "old")
	}
	put(t, a, "data", "concurrent")
	put(t, a, "new", "planted")
	for _, name := range []string{"data", "new"} {
		if err = s.receive(ctx, strings.NewReader("good"), name, want); err == nil {
			t.Fatalf("overwrote %s", name)
		}
	}
	check(t, a, "data", "concurrent")
	check(t, a, "new", "planted")
}
func TestWireRefusesMalformedManifest(t *testing.T) {
	for _, body := range []string{"{\"Path\":\"../escape\"}\n", "{\"Path\":\"bad\",\"s\":-1}\n", "{\"Path\":\"a\"}\n{\"Path\":\"a\"}\n", "{\"Path\":\"" + strings.Repeat("x", maxLine) + "\"}\n"} {
		ch := channel(bytes.NewBufferString(body + "{}\n"))
		if _, _, err := new(side).collect(context.Background(), ch, false); err == nil {
			t.Fatal("accepted invalid entry")
		}
	}
}

func TestUnconfirmedCommitDoesNotOverwriteFollowingEdit(t *testing.T) {
	a, b := t.TempDir(), t.TempDir()
	put(t, a, "book", "one")
	mustSync(t, a, b, Options{Init: true})
	old, err := os.ReadFile(filepath.Join(b, index))
	if err != nil {
		t.Fatal(err)
	}
	put(t, a, "book", "two")
	mustSync(t, a, b, Options{})
	// Model a restart with only one side's last index replacement persisted.
	put(t, b, index, string(old))
	put(t, b, "book", "three")
	put(t, b, "independent", "available")
	r := mustSync(t, a, b, Options{Trash: true})
	if r.Conflicts != 1 || r.Received != 1 {
		t.Fatal(r)
	}
	check(t, a, "book", "two")
	check(t, b, "book", "three")
	check(t, a, "independent", "available")
	if mustSync(t, a, b, Options{}).Conflicts != 1 {
		t.Fatal("lost conflict after restart")
	}
}

func TestDeleteGuardAndSymmetricDecisions(t *testing.T) {
	a, b := tree{}, tree{}
	for i := 0; i < 120; i++ {
		name := fmt.Sprint(i)
		a[name] = file{Hash: "unchanged"}
		if i > 100 {
			b[name] = a[name]
		}
	}
	if _, err := reconcile(a, b, a, nil, true); err == nil {
		t.Fatal("accepted mass deletion")
	}
	for _, useTrash := range []bool{true, false} {
		for _, base := range []string{"", "one", conflict} {
			for _, left := range []string{"", "one", "two", "three"} {
				for _, right := range []string{"", "one", "two", "three"} {
					makeTree := func(h string) tree {
						m := tree{"keep": {Hash: "same"}}
						if h != "" {
							m["item"] = file{Hash: h}
						}
						return m
					}
					x, y, z := makeTree(left), makeTree(right), makeTree(base)
					p, err := reconcile(x, y, z, nil, useTrash)
					if err != nil {
						t.Fatal(err)
					}
					q, err := reconcile(y, x, z, nil, useTrash)
					if err != nil {
						t.Fatal(err)
					}
					if len(p.trash) != len(q.remoteTrash) || len(p.send) != len(q.receive) || len(p.conflicts) != len(q.conflicts) {
						t.Fatal(base, left, right, p, q)
					}
					if left != right && len(p.send)+len(p.receive)+len(p.conflicts)+len(p.trash)+len(p.remoteTrash) != 1 {
						t.Fatal(p)
					}
					if !useTrash && len(p.trash)+len(p.remoteTrash) != 0 {
						t.Fatal("default removed files")
					}
					if left != right && left != base && right != base && len(p.conflicts) != 1 {
						t.Fatal("lost concurrent changes")
					}
				}
			}
		}
	}
}

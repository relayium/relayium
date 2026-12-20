package placement

import (
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestRepairFromVerifiedDomain(t *testing.T) {
	ctx := context.Background()
	data := []byte("opaque")
	o := Object{fmt.Sprintf("%x", sha256.Sum256(data)), int64(len(data))}
	dirs := []string{t.TempDir(), t.TempDir(), t.TempDir()}
	for _, d := range dirs {
		if err := os.Chmod(d, 0700); err != nil {
			t.Fatal(err)
		}
	}
	put := func(i int, b []byte) {
		if err := os.WriteFile(filepath.Join(dirs[i], o.Digest), b, 0600); err != nil {
			t.Fatal(err)
		}
	}
	put(0, []byte("broken"))
	yes := func() bool { return true }
	if o.Reconcile(ctx, dirs, yes) == nil {
		t.Fatal("accepted corrupt source")
	}
	put(1, data)
	calls := 0
	if o.Reconcile(ctx, dirs, func() bool { calls++; return calls == 1 }) == nil {
		t.Fatal("withdrawn plan")
	}
	if files, _ := os.ReadDir(dirs[2]); len(files) != 0 {
		t.Fatal("partial publication")
	}
	if o.Reconcile(ctx, []string{dirs[1], dirs[1]}, yes) == nil {
		t.Fatal("aliased domains")
	}
	if err := o.Reconcile(ctx, dirs, yes); err != nil {
		t.Fatal(err)
	}
	if err := o.Reconcile(ctx, dirs, yes); err != nil {
		t.Fatal(err)
	}
	put(1, []byte("broken"))
	for _, d := range []string{dirs[0], dirs[2]} {
		f, err := o.Verified(ctx, []string{d})
		if err != nil {
			t.Fatal(err)
		}
		f.Close()
	}
	if b, _ := os.ReadFile(filepath.Join(dirs[0], o.Digest)); string(b) != "broken" {
		t.Fatal("overwrote evidence")
	}
	cancelCtx, cancel := context.WithCancel(ctx)
	cancel()
	if o.Reconcile(cancelCtx, dirs, yes) == nil {
		t.Fatal("ignored cancellation")
	}
}

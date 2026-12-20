package placement

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"io"
	"testing"
	"time"
)

func fleet() (Request, []Candidate) {
	now := time.Unix(3000, 0)
	req := Request{100, 2, true, now, time.Minute}
	var nodes []Candidate
	for i, id := range []string{"a", "b", "c", "d"} {
		nodes = append(nodes, Candidate{id, id, true, true, false, 1000, 0, now, time.Millisecond, int64(100 + i)})
	}
	nodes[3].Domain = "c"
	return req, nodes
}
func TestSelection(t *testing.T) {
	r, n := fleet()
	picked, err := Select(r, n)
	if err != nil || picked[0].ID != "d" || picked[1].ID != "b" {
		t.Fatal(picked, err)
	}
	r.PreferSpeed = false
	picked, err = Select(r, n)
	if err != nil || picked[0].ID != "a" {
		t.Fatal(picked, err)
	}
	for _, invalidate := range []func(*Candidate){
		func(n *Candidate) { n.Ready = false }, func(n *Candidate) { n.Fleet = false }, func(n *Candidate) { n.Draining = true },
		func(n *Candidate) { n.Reserved = 901 }, func(n *Candidate) { n.Measured = n.Measured.Add(-time.Hour) }, func(n *Candidate) { n.Measured = n.Measured.Add(time.Second) },
	} {
		r, n = fleet()
		r.Copies = 3
		invalidate(&n[0])
		if got, err := Select(r, n); got != nil || err != ErrInsufficient {
			t.Fatal(got, err)
		}
	}
}

type fixture struct {
	data   []byte
	writes int
}

func (f *fixture) PutIfAbsent(_ context.Context, _ string, src io.Reader, _ int64) error {
	if f.data == nil {
		f.writes++
		f.data, _ = io.ReadAll(src)
	}
	return errors.New("lost reply")
}
func (f *fixture) Open(context.Context, string) (io.ReadCloser, error) {
	return io.NopCloser(bytes.NewReader(f.data)), nil
}
func TestReplicas(t *testing.T) {
	r, n := fleet()
	r.Copies = 3
	targets, _ := Select(r, n)
	data := bytes.Repeat([]byte{41}, 100)
	obj := Ciphertext{"object", 100, sha256.Sum256(data)}
	a, b, d := &fixture{}, &fixture{}, &fixture{}
	stores := map[string]Store{"a": a, "b": b, "d": d}
	run := func(src []byte) ([]string, error) {
		return Replicate(context.Background(), obj, bytes.NewReader(src), targets, stores)
	}
	if _, err := run(append(data, 1)); err == nil || d.writes != 0 {
		t.Fatal("extra bytes accepted")
	}
	for i := 0; i < 2; i++ {
		if got, err := run(data); err != nil || len(got) != 3 || a.writes != 1 || b.writes != 1 || d.writes != 1 {
			t.Fatal(got, err)
		}
	}
	b.data[2]++
	if got, err := run(data); err == nil || len(got) != 1 || got[0] != "d" {
		t.Fatal("false durability", got)
	}
}

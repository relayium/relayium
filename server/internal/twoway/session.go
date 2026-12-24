package twoway

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
)

const protocol = "relayium-two-way/1"

type hello struct {
	Protocol, Pair, Baseline string
	Options                  Options
}
type change struct {
	Path   string
	Hash   string `json:"h,omitempty"`
	Size   int64  `json:"s,omitempty"`
	Before string `json:"b,omitempty"`
}

type stream struct {
	*bufio.Reader
	*bufio.Writer
}

func channel(rw io.ReadWriter) stream {
	return stream{bufio.NewReaderSize(rw, maxLine), bufio.NewWriterSize(rw, 128<<10)}
}
func (c stream) put(v any) error {
	if err := json.NewEncoder(c.Writer).Encode(v); err != nil {
		return err
	}
	return c.Flush()
}
func (c stream) get(v any) error {
	line, err := c.ReadSlice(10)
	if err != nil {
		return err
	}
	return json.Unmarshal(line, v)
}

// Each phase has exactly one writer. Require a peer confirmation between
// phases, including before applying any pending deletions.
func (c stream) barrier(initiator bool, phase string) error {
	if initiator {
		if err := c.put(phase); err != nil {
			return err
		}
	}
	var got string
	if err := c.get(&got); err != nil {
		return err
	}
	if got != phase {
		return fmt.Errorf("unexpected sync phase, expected %s", phase)
	}
	if !initiator {
		return c.put(phase)
	}
	return nil
}

func (s *side) publish(ctx context.Context, c stream, delta bool) error {
	enc := json.NewEncoder(c.Writer)
	enc.SetEscapeHTML(false)
	for name, v := range s.live {
		if err := ctx.Err(); err != nil {
			return err
		}
		prev := s.prior.Files[name].Hash
		if delta && prev == v.Hash {
			continue
		}
		if err := enc.Encode(change{name, v.Hash, v.Size, prev}); err != nil {
			return err
		}
	}
	for name, prev := range s.prior.Files {
		if _, ok := s.live[name]; !ok {
			if err := enc.Encode(change{Path: name, Before: prev.Hash}); err != nil {
				return err
			}
		}
	}
	return c.put(change{})
}

func (s *side) collect(ctx context.Context, c stream, delta bool) (tree, map[string]bool, error) {
	peer := tree{}
	if delta {
		peer = maps.Clone(s.prior.Files)
	}
	seen := map[string]bool{}
	divergent := map[string]bool{}
	total := 0
	for {
		if err := ctx.Err(); err != nil {
			return nil, nil, err
		}
		var v change
		if err := c.get(&v); err != nil {
			return nil, nil, err
		}
		if v == (change{}) {
			break
		}
		total += len(v.Path)
		if !validName(v.Path) || seen[v.Path] || len(seen) >= 2*maxFiles || total > 2*maxPaths || v.Size < 0 || (v.Hash != "" && !validHash(v.Hash)) || (v.Hash == "" && v.Size != 0) {
			return nil, nil, errors.New("invalid remote manifest entry")
		}
		seen[v.Path] = true
		if v.Before != s.prior.Files[v.Path].Hash {
			divergent[v.Path] = true
		}
		if v.Hash == "" {
			delete(peer, v.Path)
		} else {
			peer[v.Path] = file{Hash: v.Hash, Size: v.Size}
		}
	}
	if !delta {
		for name := range s.prior.Files {
			if !seen[name] {
				divergent[name] = true
			}
		}
	}
	for _, entry := range peer {
		if entry.Hash == conflict {
			return nil, nil, errors.New("missing peer conflict comparison")
		}
	}
	return peer, divergent, nil
}

type Report struct {
	Sent, Received, Removed, Conflicts, Hashed int
	SentBytes, ReceivedBytes                   int64
}

func Client(ctx context.Context, rw io.ReadWriter, dir string, opts Options, log io.Writer) (Report, error) {
	return run(ctx, channel(rw), dir, true, opts, log)
}
func Serve(ctx context.Context, rw io.ReadWriter, dir string) error {
	_, err := run(ctx, channel(rw), dir, false, Options{}, io.Discard)
	return err
}

func run(ctx context.Context, c stream, dir string, client bool, opts Options, log io.Writer) (Report, error) {
	var rep Report
	var peer hello
	if !client {
		if err := c.get(&peer); err != nil {
			return rep, err
		}
		if peer.Protocol != protocol {
			return rep, errors.New("incompatible sync protocol")
		}
		opts = peer.Options
	}
	s, err := openSide(dir, opts)
	if err != nil {
		return rep, err
	}
	defer s.close()
	if opts.Init {
		if client {
			s.prior.Pair = rand.Text()
		} else {
			s.prior.Pair = peer.Pair
		}
	}
	h := hello{protocol, s.prior.Pair, s.prior.Files.digest(), opts}
	if client {
		if err = c.put(h); err != nil {
			return rep, err
		}
		if err = c.get(&peer); err != nil {
			return rep, err
		}
	}
	if peer.Pair != h.Pair || len(peer.Pair) != 26 || peer.Protocol != protocol || peer.Options != opts {
		return rep, errors.New("mismatched directory pair or incompatible peer")
	}
	if !client {
		if err = c.put(h); err != nil {
			return rep, err
		}
	}
	s.log = log
	verified, err := s.scan(ctx)
	if err != nil {
		return rep, err
	}
	rep.Hashed = s.hashed
	fmt.Fprintf(log, "Scanned %d files (%d hashed)\n", len(s.live), s.hashed)
	delta := h.Baseline == peer.Baseline
	if client {
		if err = s.publish(ctx, c, delta); err != nil {
			return rep, err
		}
	}
	remote, diverged, err := s.collect(ctx, c, delta)
	if err != nil {
		return rep, err
	}
	if !client {
		if err = s.publish(ctx, c, delta); err != nil {
			return rep, err
		}
	}
	p, err := reconcile(s.live, remote, s.prior.Files, diverged, opts.Trash)
	if err != nil {
		return rep, err
	}
	rep.Sent, rep.Received, rep.Removed, rep.Conflicts = len(p.send), len(p.receive), len(p.trash)+len(p.remoteTrash), len(p.conflicts)
	for _, name := range p.send {
		rep.SentBytes += s.live[name].Size
	}
	for _, name := range p.receive {
		rep.ReceivedBytes += remote[name].Size
	}
	for _, name := range p.conflicts {
		fmt.Fprintf(log, "Conflict (both originals retained): %q\n", name)
	}
	if opts.Preview {
		for _, name := range p.send {
			fmt.Fprintf(log, "send %q\n", name)
		}
		for _, name := range p.receive {
			fmt.Fprintf(log, "receive %q\n", name)
		}
		for _, name := range p.trash {
			fmt.Fprintf(log, "trash local %q\n", name)
		}
		for _, name := range p.remoteTrash {
			fmt.Fprintf(log, "trash remote %q\n", name)
		}
		return rep, c.barrier(client, "preview")
	}
	if err = c.barrier(client, "plan"); err != nil {
		return rep, err
	}
	if opts.Init {
		if err = s.Mkdir(meta, 0700); err != nil {
			return rep, err
		}
		if err = s.acquire(); err != nil {
			return rep, err
		}
		if err = s.save(tree{}, 0); err != nil {
			return rep, err
		}
	}
	if err = c.barrier(client, "ready"); err != nil {
		return rep, err
	}
	for _, upload := range []bool{true, false} {
		if upload == client {
			if err = s.send(ctx, c.Writer, p.send); err != nil {
				return rep, err
			}
			if err = c.put("end"); err != nil {
				return rep, err
			}
		} else {
			for i, name := range p.receive {
				s.progress("Receiving", i, len(p.receive))
				if err = s.receive(ctx, c.Reader, name, remote[name]); err != nil {
					return rep, err
				}
			}
			var end string
			if err = c.get(&end); err != nil {
				return rep, err
			}
			if end != "end" {
				return rep, errors.New("missing end of file stream")
			}
		}
	}
	if err = c.barrier(client, "verified"); err != nil {
		return rep, err
	}
	for _, name := range p.trash {
		if err = ctx.Err(); err != nil {
			return rep, err
		}
		if _, err = s.retain(ctx, name); err != nil {
			return rep, err
		}
		delete(s.live, name)
	}
	for _, name := range p.conflicts {
		s.live[name] = file{Hash: conflict}
	}
	if err = c.barrier(client, "commit "+s.live.digest()); err != nil {
		return rep, err
	}
	// A no-op should not rewrite a large index on every timer tick.
	if verified != s.prior.Verified || !maps.Equal(s.live, s.prior.Files) {
		if err = s.save(s.live, verified); err != nil {
			return rep, err
		}
	}
	return rep, c.barrier(client, "saved")
}

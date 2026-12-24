package twoway

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strings"
)

// Only operate through the pinned root. Also refuse in-tree symlinks, including
// a parent that used to be a real directory at scan time.
func (s *side) parents(name string, create bool) error {
	dir := path.Dir(name)
	if dir == "." {
		return nil
	}
	parent := ""
	for _, part := range strings.Split(dir, "/") {
		parent = path.Join(parent, part)
		st, err := s.Lstat(parent)
		if create && errors.Is(err, os.ErrNotExist) {
			if err = s.Mkdir(parent, 0700); err != nil {
				return err
			}
			continue
		}
		if err != nil {
			return err
		}
		if !st.IsDir() {
			return fmt.Errorf("invalid parent %q", parent)
		}
	}
	return nil
}

func (s *side) send(ctx context.Context, w io.Writer, names []string) error {
	for i, name := range names {
		s.progress("Sending", i, len(names))
		if err := s.parents(name, false); err != nil {
			return err
		}
		st, err := s.Lstat(name)
		if err != nil {
			return err
		}
		expected := s.live[name]
		if st.Size() != expected.Size {
			return fmt.Errorf("source size changed: %q", name)
		}
		v, err := s.read(ctx, name, st, w)
		if err != nil {
			return err
		}
		if v.Hash != expected.Hash {
			return fmt.Errorf("source changed: %q", name)
		}
	}
	return nil
}

// Move exactly the old destination into a private, per-run history tree.
// Rehash the moved inode before installing anything. If another writer wins,
// never overwrite it, even when attempting to restore the original.
func (s *side) retain(ctx context.Context, name string) (string, error) {
	if err := s.parents(name, false); err != nil {
		return "", err
	}
	old := s.live[name]
	st, err := s.Lstat(name)
	if err != nil {
		return "", err
	}
	if !st.Mode().IsRegular() || signature(st) != old.Stamp || st.Size() != old.Size {
		return "", fmt.Errorf("destination changed: %q", name)
	}
	backup := meta + "/history/" + s.run + "/" + name
	if err := s.parents(backup, true); err != nil {
		return "", err
	}
	if err := s.Rename(name, backup); err != nil {
		return "", err
	}
	moved, err := s.Lstat(backup)
	if err == nil && os.SameFile(st, moved) {
		var actual file
		actual, err = s.read(ctx, backup, moved, io.Discard)
		if err == nil && actual.Hash == old.Hash {
			return backup, nil
		}
	}
	return "", restore(s, name, backup, fmt.Errorf("could not confirm previous contents of %q", name))
}

func restore(s *side, name, backup string, cause error) error {
	if backup != "" {
		if err := s.Link(backup, name); err != nil {
			return fmt.Errorf("%w, original retained at %q: %v", cause, backup, err)
		}
		if err := s.Remove(backup); err != nil {
			return fmt.Errorf("%w, check %q: %v", cause, backup, err)
		}
	}
	return cause
}

func (s *side) receive(ctx context.Context, r io.Reader, name string, want file) error {
	tmp := meta + "/incoming-" + s.run
	f, err := s.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	defer s.Remove(tmp)
	h := sha256.New()
	n, err := io.CopyBuffer(io.MultiWriter(f, h), reader{ctx, io.LimitReader(r, want.Size)}, s.buf)
	if err == nil && (n != want.Size || hex.EncodeToString(h.Sum(nil)) != want.Hash) {
		err = fmt.Errorf("incomplete or mismatched content: %q", name)
	}
	if err == nil {
		err = flushFile(f)
	}
	staged, statErr := f.Stat()
	if err == nil {
		err = statErr
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	if err = s.parents(name, true); err != nil {
		return err
	}
	var backup string
	if _, ok := s.live[name]; ok {
		// Prove hard-link support before displacing an existing destination.
		probe := meta + "/probe-" + s.run
		if err = s.Link(tmp, probe); err != nil {
			return fmt.Errorf("destination needs hard links: %w", err)
		}
		if err = s.Remove(probe); err != nil {
			return err
		}
		backup, err = s.retain(ctx, name)
		if err != nil {
			return err
		}
	}
	// Link is a no-replace install, even if a new file appeared during transfer.
	if err = s.Link(tmp, name); err != nil {
		return restore(s, name, backup, err)
	}
	if err = s.Remove(tmp); err != nil {
		return err
	}
	st, err := s.Lstat(name)
	if err != nil {
		return err
	}
	if !os.SameFile(staged, st) || st.Size() != want.Size || !st.ModTime().Equal(staged.ModTime()) {
		return fmt.Errorf("destination changed during install: %q", name)
	}
	want.Stamp = signature(st)
	s.live[name] = want
	return nil
}

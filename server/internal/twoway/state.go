// Package twoway reconciles one pair of directories over an authenticated
// duplex stream. Only the initiating SSH client chooses the schedule.
package twoway

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/relayium/relayium/internal/inboxsend/sendlock"
)

const (
	meta     = ".relayium-sync"
	index    = meta + "/index.json"
	maxFiles = 1_000_000
	maxPaths = 128 << 20
	maxLine  = 32 << 10
)

type Options struct{ Init, Preview, Trash, Checksum bool }
type stamp struct {
	Device, Inode uint64
	Change, Mod   int64
}
type file struct {
	Hash  string
	Size  int64
	Stamp stamp
}
type tree map[string]file
type state struct {
	Pair     string
	Root     string
	Verified int64
	Files    tree
}
type side struct {
	*os.Root
	lock    *sendlock.Lock
	prior   state
	live    tree
	options Options
	run     string
	hashed  int
	log     io.Writer
	buf     []byte
}

func validName(name string) bool {
	for part := range strings.SplitSeq(name, "/") {
		if strings.EqualFold(part, meta) {
			return false
		}
	}
	return len(name) <= 4096 && name != "." && fs.ValidPath(name) && utf8.ValidString(name) &&
		!strings.ContainsAny(name, "\\:\x00") && filepath.IsLocal(filepath.FromSlash(name))
}

func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	_, err := hex.DecodeString(h)
	return err == nil
}

func (s *side) progress(phase string, i, total int) {
	if s.log != nil && i%10000 == 0 && total >= 10000 {
		fmt.Fprintf(s.log, "%s %d/%d files\n", phase, i, total)
	}
}

func (s *side) close() {
	s.lock.Release()
	s.Root.Close()
}

func openSide(dir string, opts Options) (*side, error) {
	abs, err := filepath.Abs(dir)
	if err != nil {
		return nil, err
	}
	info, err := os.Lstat(abs)
	if err != nil {
		return nil, err
	}
	if !info.IsDir() || filepath.Dir(abs) == abs {
		return nil, errors.New("use an existing real directory below the filesystem root")
	}
	abs, err = filepath.EvalSymlinks(abs)
	if err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(abs)
	if err != nil {
		return nil, err
	}
	s := &side{Root: root, options: opts, run: rand.Text(), buf: make([]byte, 128<<10)}
	ok := false
	defer func() {
		if !ok {
			s.close()
		}
	}()
	st, err := root.Lstat(meta)
	if opts.Init {
		if !errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("refusing initialization: check existing %s directory", meta)
		}
		s.prior = state{Root: abs, Files: tree{}}
	} else {
		if err != nil || !st.IsDir() {
			return nil, fmt.Errorf("missing or invalid %s: verify the mount and pair before using --init", meta)
		}
		if err := s.acquire(); err != nil {
			return nil, err
		}
		st, err = root.Lstat(index)
		if err != nil || !st.Mode().IsRegular() {
			return nil, errors.New("missing or invalid sync index")
		}
		f, err := root.Open(index)
		if err != nil {
			return nil, err
		}
		defer f.Close()
		dec := json.NewDecoder(io.LimitReader(f, 512<<20))
		if err = dec.Decode(&s.prior); err != nil {
			return nil, fmt.Errorf("invalid sync index: %w", err)
		}
		p := s.prior
		if dec.Decode(new(any)) != io.EOF || p.Root != abs || len(p.Pair) != 26 || p.Files == nil || len(p.Files) > maxFiles {
			return nil, errors.New("invalid or relocated sync index")
		}
		for name, v := range p.Files {
			if !validName(name) || (v.Hash != conflict && !validHash(v.Hash)) || v.Size < 0 {
				return nil, errors.New("corrupt baseline entry")
			}
		}
	}
	ok = true
	return s, nil
}

func (s *side) acquire() error {
	l, err := sendlock.Acquire(filepath.Join(s.Name(), meta, "lock"))
	if err != nil {
		return fmt.Errorf("cannot lock sync root: %w", err)
	}
	s.lock = l
	return nil
}

// Store the index by replacement. Never truncate the last committed baseline.
func (s *side) save(files tree, verified int64) error {
	tmp := meta + "/index-" + s.run
	f, err := s.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	defer s.Remove(tmp)
	w := bufio.NewWriter(f)
	next := state{Pair: s.prior.Pair, Root: s.prior.Root, Verified: verified, Files: files}
	err = json.NewEncoder(w).Encode(next)
	if err == nil {
		err = w.Flush()
	}
	if err == nil {
		err = f.Sync()
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return s.Rename(tmp, index)
}

func (s *side) scan(ctx context.Context) (int64, error) {
	s.live = tree{}
	now := time.Now().Unix()
	checked := s.prior.Verified
	full := s.options.Checksum || checked <= 0 || now < checked || now-checked >= 86400
	if full {
		checked = now
	}
	total := 0
	err := fs.WalkDir(s.FS(), ".", func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err = ctx.Err(); err != nil {
			return err
		}
		if path == "." {
			return nil
		}
		if path == meta && d.IsDir() && !s.options.Init {
			return fs.SkipDir
		}
		if !validName(path) {
			return fmt.Errorf("unsupported or reserved path %q", path)
		}
		if d.IsDir() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("refusing symbolic link or special file %q", path)
		}
		if n := len(s.live); s.log != nil && n != 0 && n%50000 == 0 {
			fmt.Fprintf(s.log, "Scanning: %d files\n", n)
		}
		total += len(path)
		if len(s.live) >= maxFiles || total > maxPaths {
			return errors.New("sync selection exceeds file or path budget")
		}
		prev := s.prior.Files[path]
		sig := signature(info)
		if !full && sig.Change != 0 && sig == prev.Stamp && info.Size() == prev.Size {
			s.live[path] = prev
			return nil
		}
		v, err := s.read(ctx, path, info, io.Discard)
		if err != nil {
			return err
		}
		s.hashed++
		s.live[path] = v
		return nil
	})
	return checked, err
}

type reader struct {
	ctx context.Context
	r   io.Reader
}

func (r reader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.r.Read(p)
}

func (s *side) read(ctx context.Context, name string, info fs.FileInfo, out io.Writer) (file, error) {
	if !info.Mode().IsRegular() {
		return file{}, fmt.Errorf("not a regular file: %q", name)
	}
	f, err := s.Open(name)
	if err != nil {
		return file{}, err
	}
	defer f.Close()
	before, err := f.Stat()
	if err != nil {
		return file{}, err
	}
	if !os.SameFile(info, before) || !before.Mode().IsRegular() || info.Size() != before.Size() || signature(info) != signature(before) {
		return file{}, fmt.Errorf("file changed: %q", name)
	}
	h := sha256.New()
	dst := io.Writer(h)
	if out != io.Discard {
		dst = io.MultiWriter(h, out)
	}
	n, err := io.CopyBuffer(dst, reader{ctx, io.LimitReader(f, info.Size())}, s.buf)
	if err != nil {
		return file{}, err
	}
	after, err := f.Stat()
	if err != nil {
		return file{}, err
	}
	if n != info.Size() || after.Size() != n || signature(before) != signature(after) {
		return file{}, fmt.Errorf("file changed during read: %q", name)
	}
	return file{Hash: hex.EncodeToString(h.Sum(nil)), Size: n, Stamp: signature(after)}, nil
}

func (t tree) names() []string {
	names := make([]string, 0, len(t))
	for k := range t {
		names = append(names, k)
	}
	slices.Sort(names)
	return names
}

func (t tree) digest() string {
	h := sha256.New()
	for _, name := range t.names() {
		v := t[name]
		fmt.Fprintf(h, "%s\x00%d\x00%s\n", name, v.Size, v.Hash)
	}
	return hex.EncodeToString(h.Sum(nil))
}

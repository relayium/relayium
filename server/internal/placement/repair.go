package placement

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"math"
	"os"
	"path/filepath"
	"time"
)

// RepairPlan is supplied by a trusted operator through the quorum catalog.
// Each root is a separate, pre-provisioned private storage domain. Only
// immutable ciphertext is allowed here, never live append sessions.
type RepairPlan struct {
	Expires int64    `json:"expires"`
	Objects []Object `json:"objects"`
}

type Object struct {
	Digest string `json:"digest"`
	Size   int64  `json:"size"`
}

func (o Object) valid() bool {
	b, err := hex.DecodeString(o.Digest)
	return err == nil && len(b) == sha256.Size && hex.EncodeToString(b) == o.Digest && o.Size >= 0 && o.Size < math.MaxInt64
}

func (p RepairPlan) Valid() bool {
	if p.Expires <= time.Now().Unix() || len(p.Objects) == 0 {
		return false
	}
	seen := map[string]bool{}
	for _, o := range p.Objects {
		if !o.valid() || seen[o.Digest] {
			return false
		}
		seen[o.Digest] = true
	}
	return true
}

type cancellable struct {
	ctx context.Context
	src io.Reader
}

func (c cancellable) Read(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	return c.src.Read(p)
}

func (o Object) matches(ctx context.Context, f *os.File) bool {
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(cancellable{ctx, f}, o.Size+1))
	return err == nil && n == o.Size && hex.EncodeToString(h.Sum(nil)) == o.Digest
}

func privateDirectory(path string) (os.FileInfo, error) {
	info, err := os.Lstat(path)
	if err != nil || !info.IsDir() || info.Mode().Perm()&0077 != 0 {
		return nil, ErrInvalid
	}
	return info, nil
}

// Verified opens the original or an independently published recovery copy.
// Never make a partially verified stream available to the caller.
func (o Object) Verified(ctx context.Context, roots []string) (*os.File, error) {
	if !o.valid() {
		return nil, ErrInvalid
	}
	for _, root := range roots {
		if _, err := privateDirectory(root); err != nil {
			continue
		}
		for _, suffix := range []string{"", ".recovered"} {
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			path := filepath.Join(root, o.Digest+suffix)
			info, err := os.Lstat(path)
			if err != nil || !info.Mode().IsRegular() || info.Size() != o.Size {
				continue
			}
			f, err := os.Open(path)
			if err != nil {
				continue
			}
			current, err := f.Stat()
			if err == nil && os.SameFile(info, current) && o.matches(ctx, f) {
				if _, err = f.Seek(0, io.SeekStart); err == nil {
					return f, nil
				}
			}
			f.Close()
		}
	}
	return nil, errors.New("no verified source")
}

func (o Object) publish(ctx context.Context, src *os.File, root string, permitted func() bool) error {
	f, err := os.CreateTemp(root, ".repair-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	if _, err = io.Copy(f, cancellable{ctx, io.NewSectionReader(src, 0, o.Size)}); err != nil {
		return err
	}
	if err = f.Sync(); err != nil {
		return err
	}
	if _, err = f.Seek(0, io.SeekStart); err != nil {
		return err
	}
	if !o.matches(ctx, f) {
		return errors.New("repair integrity failure")
	}
	if ctx.Err() != nil || !permitted() || ctx.Err() != nil {
		return errors.New("repair authorization expired")
	}
	// Hard-link publication cannot replace a corrupt original or a concurrent
	// winner. Re-read the winner, even when the link reported an error.
	linkErr := os.Link(f.Name(), filepath.Join(root, o.Digest+".recovered"))
	dst, err := o.Verified(ctx, []string{root})
	if err != nil {
		return errors.Join(linkErr, err)
	}
	dst.Close()
	d, err := os.Open(root)
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
}

// Reconcile makes one bounded-memory pass and repairs every available target
// even when another domain is offline. No copy is deleted on ambiguous failure.
func (o Object) Reconcile(ctx context.Context, roots []string, permitted func() bool) error {
	if len(roots) < 2 || len(roots) > 3 || permitted == nil || !permitted() {
		return ErrInvalid
	}
	var dirs []os.FileInfo
	var available []string
	var missing []string
	var src *os.File
	var failures []error
	for _, root := range roots {
		info, err := privateDirectory(root)
		if err != nil {
			failures = append(failures, ErrInvalid)
			continue
		}
		for _, other := range dirs {
			if os.SameFile(info, other) {
				return ErrInvalid
			}
		}
		dirs = append(dirs, info)
		available = append(available, root)
	}
	for _, root := range available {
		f, err := o.Verified(ctx, []string{root})
		if err != nil {
			missing = append(missing, root)
			continue
		}
		if src == nil {
			src = f
			defer f.Close()
		} else {
			f.Close()
		}
	}
	if src == nil {
		return errors.New("no intact replica")
	}
	for _, root := range missing {
		if err := o.publish(ctx, src, root, permitted); err != nil {
			failures = append(failures, err)
		}
	}
	return errors.Join(failures...)
}

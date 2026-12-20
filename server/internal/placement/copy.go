package placement

import (
	"context"
	"crypto/sha256"
	"errors"
	"io"
	"math"
)

// Store only exposes immutable ciphertext operations. PutIfAbsent must commit
// atomically; a retry must never overwrite another object at this ID.
type Store interface {
	PutIfAbsent(context.Context, string, io.Reader, int64) error
	Open(context.Context, string) (io.ReadCloser, error)
}

type Ciphertext struct {
	ID     string
	Size   int64
	SHA256 [32]byte
}

func valid(src io.Reader, obj Ciphertext) bool {
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(src, obj.Size+1))
	return err == nil && n == obj.Size && [32]byte(h.Sum(nil)) == obj.SHA256
}

// Replicate verifies the source before the first write. Success requires an
// independent, full readback on every target. A lost acknowledgement is
// recoverable only if that readback matches. Return partial evidence on error
// for reconciliation; never remove an object in response to ambiguity.
func Replicate(ctx context.Context, obj Ciphertext, source io.ReaderAt, targets []Candidate, stores map[string]Store) ([]string, error) {
	if obj.Size < 0 || obj.Size == math.MaxInt64 || obj.ID == "" || len(targets) < 1 || len(targets) > 3 || source == nil {
		return nil, ErrInvalid
	}
	domains, ids := map[string]bool{}, map[string]bool{}
	for _, n := range targets {
		if !n.Fleet || !n.Ready || n.Draining || n.Domain == "" || n.ID == "" || domains[n.Domain] || ids[n.ID] || stores[n.ID] == nil {
			return nil, ErrInvalid
		}
		domains[n.Domain], ids[n.ID] = true, true
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if !valid(io.NewSectionReader(source, 0, obj.Size+1), obj) {
		return nil, errors.New("source integrity failure")
	}
	var verified []string
	for _, n := range targets {
		if err := ctx.Err(); err != nil {
			return verified, err
		}
		dst := stores[n.ID]
		writeErr := dst.PutIfAbsent(ctx, obj.ID, io.NewSectionReader(source, 0, obj.Size), obj.Size)
		if err := ctx.Err(); err != nil {
			return verified, err
		}
		stream, err := dst.Open(ctx, obj.ID)
		if err != nil {
			return verified, errors.Join(writeErr, err)
		}
		ok := valid(stream, obj)
		if err := stream.Close(); err != nil {
			return verified, err
		}
		if !ok {
			return verified, errors.New("replica integrity failure")
		}
		verified = append(verified, n.ID)
	}
	return verified, nil
}

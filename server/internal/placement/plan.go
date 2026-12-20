// Package placement evaluates candidate fleet layouts without changing routing,
// entitlements, billing, or the authoritative location of any stored object.
package placement

import (
	"errors"
	"sort"
	"time"
)

var ErrInsufficient = errors.New("insufficient independent storage domains")
var ErrInvalid = errors.New("invalid placement input")

// A candidate is from an authenticated fleet inventory. Unknown measurements
// never qualify for preferred routing.
type Candidate struct {
	ID, Domain             string
	Fleet, Ready, Draining bool
	Free, Reserved         int64
	Measured               time.Time
	RTT                    time.Duration
	BytesPerSecond         int64
}

type Request struct {
	Bytes       int64
	Copies      int
	PreferSpeed bool
	Now         time.Time
	MaxAge      time.Duration
}

// Select returns exactly the requested number of distinct failure domains.
// PreferSpeed is an explicit simulation input, never a client entitlement.
func Select(req Request, nodes []Candidate) ([]Candidate, error) {
	if req.Copies < 1 || req.Copies > 3 || req.Bytes < 0 || req.Now.IsZero() || req.MaxAge <= 0 {
		return nil, ErrInvalid
	}
	seen := map[string]bool{}
	var eligible []Candidate
	for _, n := range nodes {
		if n.ID == "" || seen[n.ID] {
			return nil, ErrInvalid
		}
		seen[n.ID] = true
		if !n.Fleet || !n.Ready || n.Draining || n.Domain == "" || n.Reserved < 0 || n.Free < n.Reserved || n.Free-n.Reserved < req.Bytes {
			continue
		}
		age := req.Now.Sub(n.Measured)
		if n.Measured.IsZero() || age < 0 || age > req.MaxAge {
			continue
		}
		if req.PreferSpeed && (n.RTT <= 0 || n.BytesPerSecond <= 0) {
			continue
		}
		eligible = append(eligible, n)
	}
	seconds := func(n Candidate) float64 { return n.RTT.Seconds() + float64(req.Bytes)/float64(n.BytesPerSecond) }
	sort.Slice(eligible, func(i, j int) bool {
		a, b := eligible[i], eligible[j]
		if req.PreferSpeed && seconds(a) != seconds(b) {
			return seconds(a) < seconds(b)
		}
		if a.Free-a.Reserved != b.Free-b.Reserved {
			return a.Free-a.Reserved > b.Free-b.Reserved
		}
		return a.ID < b.ID
	})
	domains := map[string]bool{}
	var result []Candidate
	for _, n := range eligible {
		if domains[n.Domain] {
			continue
		}
		domains[n.Domain] = true
		result = append(result, n)
		if len(result) == req.Copies {
			return result, nil
		}
	}
	return nil, ErrInsufficient
}

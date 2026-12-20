package placement

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"path/filepath"
	"time"
)

// ReadPlan accepts only authoritative reads. In particular a missing key is a
// definitive withdrawal, not permission to look for an older plan elsewhere.
// Sockets must be private gateways provisioned for the same cluster and project.
func ReadPlan(ctx context.Context, sockets []string) ([]byte, int64, error) {
	for _, socket := range sockets {
		if !filepath.IsAbs(socket) {
			return nil, 0, ErrInvalid
		}
		if err := ctx.Err(); err != nil {
			return nil, 0, err
		}
		wire := &http.Transport{DisableKeepAlives: true, DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socket)
		}}
		client := http.Client{Transport: wire, Timeout: 5 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
		req, err := http.NewRequestWithContext(ctx, "GET", "http://localhost/v1/keys/repair_manifest", nil)
		if err != nil {
			return nil, 0, err
		}
		res, err := client.Do(req)
		if err != nil {
			continue
		}
		body, err := io.ReadAll(io.LimitReader(res.Body, 256<<10+1))
		res.Body.Close()
		if res.StatusCode == 503 {
			continue
		}
		if res.StatusCode != 200 {
			return nil, 0, ErrInvalid
		}
		if err != nil {
			continue
		}
		var doc struct {
			Value    []byte
			Revision int64 `json:"revision,string"`
		}
		if len(body) > 256<<10 || json.Unmarshal(body, &doc) != nil || doc.Revision <= 0 || len(doc.Value) == 0 {
			return nil, 0, ErrInvalid
		}
		return doc.Value, doc.Revision, nil
	}
	return nil, 0, errors.New("replica quorum unavailable")
}

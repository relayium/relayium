package cloud

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"time"

	"github.com/relayium/relayium/internal/storecrypto"
)

// Share the metadata stage with Download. Only Download can cross the
// boundary to the content endpoint, where a limited download is charged.
type fileMeta struct {
	EncManifest string `json:"encManifest"`
	// Malformed optional hints must not prevent a valid download.
	ExpiresAt     json.RawMessage `json:"expiresAt"`
	BurnAfterRead json.RawMessage `json:"burnAfterRead"`
}

// A stored encrypted manifest is at most 64 KiB. Allow for base64 and
// the surrounding JSON, including on responses with no Content-Length.
const maxMetaBody = 128 << 10

func (c *Client) fetchMeta(ctx context.Context, client *http.Client, idPath string) (fileMeta, error) {
	var m fileMeta
	// A metadata request is small. Bound the entire exchange, including the
	// body after headers, without imposing a deadline on the blob transfer.
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.Server+"/api/files/"+idPath+"/meta", nil)
	if err != nil {
		return m, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return m, fmt.Errorf("cloud: fetch metadata: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return m, downloadStatusError("fetch metadata", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxMetaBody+1))
	if err != nil {
		return m, fmt.Errorf("cloud: fetch metadata: %w", err)
	}
	if len(body) > maxMetaBody {
		return m, errors.New("cloud: fetch metadata: response too large")
	}
	if err = json.Unmarshal(body, &m); err != nil {
		return m, fmt.Errorf("cloud: fetch metadata: %w", err)
	}
	return m, nil
}

func (m fileMeta) open(key []byte) (storecrypto.Manifest, error) {
	enc, err := base64.StdEncoding.DecodeString(m.EncManifest)
	if err != nil {
		return storecrypto.Manifest{}, fmt.Errorf("cloud: fetch metadata: bad encManifest encoding: %w", err)
	}
	manifest, err := storecrypto.DecryptManifest(key, enc)
	if err != nil {
		return storecrypto.Manifest{}, fmt.Errorf("cloud: decrypt failed (wrong key, or corrupt/tampered manifest): %w", err)
	}
	return manifest, nil
}

var (
	ErrInvalidClaim       = errors.New("invalid link, key or server")
	ErrUnverifiedManifest = errors.New("wrong key or invalid manifest")
	ErrInspectMetadata    = errors.New("cannot obtain valid metadata")
)

// Inspection exposes only aggregate data. No filenames, keys or identifiers.
type Inspection struct {
	FileCount     int    `json:"fileCount"`
	TotalBytes    int64  `json:"totalBytes"`
	BurnAfterRead *bool  `json:"burnAfterRead"`
	MaxDownloads  *int64 `json:"maxDownloads"`
	ExpiresAt     *int64 `json:"expiresAt"`
}

// Inspect authenticates only the encrypted manifest. The deadline and policy
// are separate hints supplied by the server, independent of that manifest.
func (c *Client) Inspect(ctx context.Context, id, keyB64URL string) (*Inspection, error) {
	key, err := storecrypto.DecodeKey(keyB64URL)
	u, parseErr := url.Parse(c.Server)
	if err != nil || !usableID.MatchString(id) || parseErr != nil || u.Hostname() == "" || u.User != nil ||
		c.Server != u.Scheme+"://"+u.Host || checkSecureServer(c.Server) != nil {
		return nil, ErrInvalidClaim
	}
	// Keep the transport (including TLS settings), never cookies or redirect
	// policy. A 30x to /blob could otherwise use the last download.
	client := &http.Client{
		Timeout:       30 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	if c.HTTP != nil {
		client.Transport = c.HTTP.Transport
	}
	m, err := c.fetchMeta(ctx, client, url.PathEscape(id))
	if errors.Is(err, ErrLinkUnavailable) {
		return nil, ErrLinkUnavailable
	}
	if err != nil {
		return nil, ErrInspectMetadata
	}
	manifest, err := m.open(key)
	if err != nil {
		return nil, ErrUnverifiedManifest
	}
	res := &Inspection{FileCount: len(manifest.Files)}
	// DecryptManifest checks the file sizes and their sum.
	for _, f := range manifest.Files {
		res.TotalBytes += f.Size
	}
	// Ignore out-of-range dates that cannot be rendered as RFC3339.
	const lastRFC3339Second = 253402300799
	var expires int64
	if json.Unmarshal(m.ExpiresAt, &expires) == nil && expires > 0 && expires <= lastRFC3339Second {
		res.ExpiresAt = &expires
	}
	var burn *bool
	if json.Unmarshal(m.BurnAfterRead, &burn) == nil && burn != nil {
		res.BurnAfterRead = burn
		// /meta omits the cap. False also covers links limited to 2+ downloads.
		if *burn {
			one := int64(1)
			res.MaxDownloads = &one
		}
	}
	return res, nil
}

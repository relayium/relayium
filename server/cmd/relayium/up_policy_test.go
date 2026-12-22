package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/relayium/relayium/internal/cloud"
	"github.com/relayium/relayium/internal/storecrypto"
)

func TestUpLegacyConfirmation(t *testing.T) {
	// This server returns an expiry but predates policy reporting.
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("ttl") != "86400" || r.URL.Path != "/api/files" {
			t.Error("expected explicit 24h upload only")
		}
		io.Copy(io.Discard, r.Body)
		io.WriteString(w, `{"id":"oldserver","expiresAt":1999999999}`)
	}))
	defer srv.Close()
	dir := t.TempDir()
	if err := cloud.Save(dir, cloud.Creds{Server: srv.URL, AccessToken: "synthetic", AccountEmail: "test@example.com"}); err != nil {
		t.Fatal(err)
	}
	src := filepath.Join(t.TempDir(), "report")
	if err := os.WriteFile(src, []byte("legacy"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		flags       []string
		burn, limit string
	}{
		{nil, "false", "0"},
		{[]string{"--burn"}, "true", "1"},
		{[]string{"--max-downloads", "1"}, "true", "1"},
		{[]string{"--max-downloads", "3"}, "null", "null"},
	} {
		var out, stderr bytes.Buffer
		code := runUp(append([]string{src, "--config-dir", dir, "--json"}, tc.flags...), &out, &stderr)
		var doc map[string]json.RawMessage
		if code != 0 || json.Unmarshal(out.Bytes(), &doc) != nil || string(doc["burnAfterRead"]) != tc.burn || string(doc["maxDownloads"]) != tc.limit ||
			string(doc["expiresAt"]) != "1999999999" || strings.Contains(stderr.String(), "#k=") {
			t.Errorf("incorrect legacy policy for %v", tc.flags)
		}
	}
	if p := resolvedPolicy(cloud.UpOperation{}, cloud.UploadResult{}); p.MaxDownloads != nil || p.BurnAfterRead != nil {
		t.Fatal("an old journal with server defaults cannot prove the policy")
	}
}

func TestUpInvalidTTLRefused(t *testing.T) {
	for _, ttl := range []string{"0", "-1", "500ms"} {
		var msg bytes.Buffer
		if code := runUp([]string{"--ttl", ttl, "missing", "--config-dir", t.TempDir()}, io.Discard, &msg); code != 2 || !strings.Contains(msg.String(), "--ttl") {
			t.Errorf("did not refuse %q before credentials", ttl)
		}
	}
}

func TestDownUnavailableDoesNotTrustErrorBody(t *testing.T) {
	key := storecrypto.EncodeKey(make([]byte, 32))
	for _, tc := range []struct {
		code         int
		locale, want string
	}{
		{403, "C", "download refused (HTTP 403)"},
		{404, "zh_CN", "回下载校验"},
		{410, "C", "verification download"},
		{503, "C", "temporarily unavailable"},
	} {
		t.Setenv("LC_ALL", tc.locale)
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Error(w, "untrusted reason", tc.code)
		}))
		var out, stderr bytes.Buffer
		code := runDown([]string{srv.URL + "/d/missing#k=" + key, t.TempDir()}, &out, &stderr)
		srv.Close()
		msg := stderr.String()
		if code != 1 || out.Len() != 0 || !strings.Contains(msg, tc.want) || strings.Contains(msg, "untrusted") || strings.Contains(msg, key) ||
			strings.Contains(msg, "already used") || strings.Contains(msg, "--burn") != (tc.code == 404 || tc.code == 410) {
			t.Errorf("unsafe or missing hint for HTTP %d", tc.code)
		}
	}
}

func TestDownLostBlobUsesOnlyKnownPolicy(t *testing.T) {
	raw, err := storecrypto.GenerateKey()
	if err != nil {
		t.Fatal(err)
	}
	key := storecrypto.EncodeKey(raw)
	sealed, err := storecrypto.EncryptManifest(raw, storecrypto.Manifest{Files: []storecrypto.FileEntry{{Name: "private-name.bin", Size: 1}}})
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		status               int
		policy, locale, want string
	}{
		{404, `"burnAfterRead":true`, "C", "one download"},
		{410, `"burnAfterRead":true`, "zh_CN", "可能已用掉"},
		{404, `"expiresAt":1600000000,"burnAfterRead":true`, "C", "2020-09-13"},
		{410, `"expiresAt":1600000000`, "zh_CN", "2020-09-13"},
		{404, `"burnAfterRead":false`, "C", "available when"},
		{404, `"burnAfterRead":"true","expiresAt":"untrusted"`, "C", "available when"},
		{404, `"burnAfterRead":true,"expiresAt":4102444800`, "C", "one download"},
		{503, `"expiresAt":1600000000,"burnAfterRead":true`, "C", "temporarily unavailable"},
	} {
		t.Setenv("LC_ALL", tc.locale)
		var requests atomic.Int32
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			requests.Add(1)
			switch r.URL.Path {
			case "/api/files/example/meta":
				io.WriteString(w, `{"encManifest":"`+base64.StdEncoding.EncodeToString(sealed)+`",`+tc.policy+`}`)
			case "/api/files/example/blob":
				http.Error(w, "untrusted reason", tc.status)
			default:
				t.Error("unexpected probe")
				http.NotFound(w, r)
			}
		}))
		var out, stderr bytes.Buffer
		code := runDown([]string{srv.URL + "/d/example#k=" + key, t.TempDir()}, &out, &stderr)
		srv.Close()
		msg := stderr.String()
		if code != 1 || out.Len() != 0 || requests.Load() != 2 || !strings.Contains(msg, tc.want) ||
			strings.Contains(msg, "untrusted") || strings.Contains(msg, key) || strings.Contains(msg, "private-name.bin") ||
			strings.Contains(msg, "--burn") || (tc.status == 503 && strings.Contains(msg, "2020-09-13")) {
			t.Errorf("incorrect or unsafe %d hint, wanted %q, requests %d", tc.status, tc.want, requests.Load())
		}
	}
}

func TestUploadPolicyLegacyExpiryAndUncertainLimit(t *testing.T) {
	t.Setenv("LC_ALL", "C")
	var msg bytes.Buffer
	result := cloud.UploadResult{ExpiresAt: time.Now().Unix() + secsPerDay}
	policy := resolvedPolicy(cloud.UpOperation{MaxDownloads: 5}, result)
	policy.print(&msg, result)
	if !strings.Contains(msg.String(), "about 24 hours left") || !strings.Contains(msg.String(), "Max downloads: not reported") {
		t.Fatal("legacy display guessed a count or missed expiry")
	}
	bad := int64(-1)
	if p := resolvedPolicy(cloud.UpOperation{TTLSeconds: secsPerDay}, cloud.UploadResult{MaxDownloads: &bad}); p.MaxDownloads != nil || p.BurnAfterRead != nil {
		t.Fatal("negative limit must never appear unlimited")
	}
}

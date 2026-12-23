package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/relayium/relayium/internal/storecrypto"
)

func TestInspectOnlyMetadata(t *testing.T) {
	key := bytes.Repeat([]byte{22}, 32)
	secret := storecrypto.EncodeKey(key)
	enc, err := storecrypto.EncryptManifest(key, storecrypto.Manifest{Files: []storecrypto.FileEntry{
		{Name: "secret-name", Size: 37}, {Name: "empty", Size: 0}, {Name: "third", Size: 13},
	}})
	if err != nil {
		t.Fatal(err)
	}
	meta := fmt.Sprintf(`{"encManifest":%q,"size":9999`, base64.StdEncoding.EncodeToString(enc))
	for _, tc := range []struct {
		name         string
		status       int
		body, reason string
	}{
		{"legacy", 200, meta + "}", ""},
		{"malformed hints", 200, meta + `,"expiresAt":-1,"burnAfterRead":"true"}`, ""},
		{"burn", 200, meta + `,"expiresAt":1900000000,"burnAfterRead":true}`, ""},
		{"wrong key", 200, meta + "}", "manifest_unverified"},
		{"invalid manifest", 200, `{"encManifest":"secret-name"}`, "manifest_unverified"},
		{"redirect", 307, "", "metadata_error"},
		{"empty", 204, "", "metadata_error"},
		{"broken", 200, "secret-name", "metadata_error"},
		{"trailing junk", 200, meta + "}{}", "metadata_error"},
		{"oversize", 200, meta + "}" + strings.Repeat(" ", 130<<10), "metadata_error"},
		{"missing", 404, "secret-name", "unavailable"},
		{"gone", 410, "secret-name", "unavailable"},
		{"forbidden", 403, "secret-name", "metadata_error"},
		{"unreachable", 503, "secret-name", "metadata_error"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var requests atomic.Int32
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				requests.Add(1)
				if r.Method != "GET" || r.RequestURI != "/api/files/share/meta" || r.Header.Get("Authorization") != "" || r.Header.Get("Cookie") != "" || strings.Contains(fmt.Sprint(r.Header), secret) {
					t.Error("unexpected request, credentials or content access")
					w.WriteHeader(500)
					return
				}
				if tc.status == 307 {
					w.Header().Set("Location", "/api/files/share/blob")
				}
				w.WriteHeader(tc.status)
				if tc.status != 204 {
					fmt.Fprint(w, tc.body)
				}
			}))
			defer s.Close()
			inputKey := secret
			if tc.name == "wrong key" {
				inputKey = storecrypto.EncodeKey(make([]byte, 32))
			}
			var o, e bytes.Buffer
			args := []string{"inspect", "share#k=" + inputKey, "--server", s.URL, "--json"}
			rc := Run(args, &o, &e)
			var got map[string]any
			if requests.Load() != 1 || e.Len() != 0 || strings.Contains(o.String(), inputKey) || strings.Contains(o.String(), "secret-name") || json.Unmarshal(o.Bytes(), &got) != nil {
				t.Fatal("unsafe output or extra request")
			}
			if tc.reason != "" {
				v, exists := got["available"]
				if rc != 1 || got["error"] != tc.reason || got["manifestVerified"] != false || !exists || (tc.reason == "unavailable" && v != false) || (tc.reason != "unavailable" && v != nil) {
					t.Fatal("unexpected failure classification")
				}
				return
			}
			if rc != 0 || got["fileCount"] != float64(3) || got["totalBytes"] != float64(50) {
				t.Fatal("expected plaintext size from verified manifest")
			}
			if tc.name != "burn" {
				if got["expiresAt"] != nil || got["burnAfterRead"] != nil || got["maxDownloads"] != nil {
					t.Fatal("invented policy")
				}
				return
			}
			for locale, word := range map[string]string{"C": "File list verified", "zh_CN.UTF-8": "唯一一次下载"} {
				t.Setenv("LC_ALL", locale)
				o.Reset()
				if Run(args[:len(args)-1], &o, &e) != 0 || !strings.Contains(o.String(), word) || strings.Contains(o.String(), "secret-name") || strings.Contains(o.String(), secret) || e.Len() != 0 {
					t.Fatal("bad localized output")
				}
			}
		})
	}
}

func TestInspectRejectsBadInputPrivately(t *testing.T) {
	secret := storecrypto.EncodeKey(make([]byte, 32))
	for _, arg := range []string{"secret-name", "secret-name#k=bad", "../blob#k=" + secret, "id#k=" + secret + "\nmore", "id#k=" + secret + "#k=" + secret, "-bad#k=" + secret, "--json=" + secret, "https://bad.invalid/d/a/b#k=" + secret} {
		var o, e bytes.Buffer
		if Run([]string{"inspect", "--json", arg}, &o, &e) != 2 || strings.Contains(o.String()+e.String(), secret) || strings.Contains(o.String()+e.String(), "secret-name") {
			t.Fatal("unsafe input handling")
		}
	}
	for _, input := range []string{"", "first\nsecond", strings.Repeat("x", maxStdinClaim+1)} {
		withDownStdin(t, input, false)
		var o, e bytes.Buffer
		if Run([]string{"inspect", "-", "--json"}, &o, &e) != 2 || !strings.Contains(o.String(), `"error":"invalid_input"`) || e.Len() != 0 {
			t.Fatal("stdin refusal")
		}
	}
}

func TestStoredLinkRejectsUserInfoBeforeRequest(t *testing.T) {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls.Add(1)
		w.WriteHeader(http.StatusNotFound)
	}))
	defer srv.Close()
	key := storecrypto.EncodeKey(make([]byte, 32))
	for _, user := range []string{"sender.invalid", "sender.invalid:private"} {
		link := strings.Replace(srv.URL, "://", "://"+user+"@", 1) + "/d/share#k=" + key
		for _, args := range [][]string{{"inspect", link, "--json"}, {"down", link, t.TempDir()}} {
			var o, e bytes.Buffer
			rc := Run(args, &o, &e)
			output := o.String() + e.String()
			if rc != 2 || calls.Load() != 0 || strings.Contains(output, key) || strings.Contains(output, user) {
				t.Fatalf("%s: expected a private input error before any metadata request", args[0])
			}
			if args[0] == "inspect" && (!strings.Contains(o.String(), `"error":"invalid_input"`) || e.Len() != 0) {
				t.Fatal("inspect should report an invalid link as JSON")
			}
		}
	}
}

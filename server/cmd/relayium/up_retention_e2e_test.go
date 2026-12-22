//go:build !windows

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/relayium/relayium/account"
)

// Check the document independently of upDoc: false and zero must be present.
func requireUploadPolicy(t *testing.T, stdout string, limit int64) {
	t.Helper()
	var doc struct {
		BurnAfterRead *bool
		MaxDownloads  *int64
		ExpiresAt     int64
	}
	if err := json.Unmarshal([]byte(stdout), &doc); err != nil || doc.BurnAfterRead == nil || *doc.BurnAfterRead != (limit == 1) ||
		doc.MaxDownloads == nil || *doc.MaxDownloads != limit || doc.ExpiresAt <= 0 {
		t.Fatalf("missing or incorrect upload policy for limit %d", limit)
	}
}

func TestUpRetentionE2E(t *testing.T) {
	for _, tc := range []struct {
		name       string
		flags      []string
		ttl, limit int64
	}{
		{"default", nil, 86400, 0},
		{"resumable", []string{"--resumable"}, 86400, 0},
		{"ttl", []string{"--ttl", "30m"}, 1800, 0},
		{"burn", []string{"--burn"}, 86400, 1},
		{"burn-wins", []string{"--resumable", "--burn", "--max-downloads", "2", "--ttl", "1h"}, 3600, 1},
		{"one", []string{"--max-downloads", "1"}, 86400, 1},
		{"capped", []string{"--ttl", "7d", "--max-downloads", "99"}, 86400, 2},
		{"resumable-capped", []string{"--resumable", "--max-downloads", "99"}, 86400, 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := newUpEnv(t)
			// No explicit retention used to inherit this deployment's burn policy.
			for k, v := range map[string]int64{
				account.SettingDefaultRetention: 0, account.SettingMaxTTL: 86400,
				account.SettingMaxMaxDownloads: 2,
			} {
				if err := e.store.SetSetting(context.Background(), k, v, time.Now().Unix()); err != nil {
					t.Fatal(err)
				}
			}
			code, out, stderr := e.up(append(tc.flags, "--json", e.src)...)
			if code != 0 {
				t.Fatalf("up exit %d: %s", code, stderr)
			}
			d := decodeUpDoc(t, out)
			f, err := e.store.GetStoredFile(context.Background(), d.ID)
			if err != nil {
				t.Fatal(err)
			}
			if f.ExpiresAt-f.CreatedAt != tc.ttl || f.ExpiresAt != d.ExpiresAt || f.MaxDownloads != tc.limit || f.BurnAfterRead != (tc.limit == 1) {
				t.Fatalf("stored TTL %d, limit %d, burn %t", f.ExpiresAt-f.CreatedAt, f.MaxDownloads, f.BurnAfterRead)
			}
			requireUploadPolicy(t, out, tc.limit)
			downloads := tc.limit
			if downloads == 0 {
				downloads = 2
			}
			for i := range downloads {
				if got := e.download(d.Link); got != e.body {
					t.Fatalf("download %d: content changed", i+1)
				}
			}
			if tc.limit > 0 {
				var stdout, msg bytes.Buffer
				if code := runDown([]string{d.Link, t.TempDir()}, &stdout, &msg); code != 1 || stdout.Len() != 0 ||
					!strings.Contains(msg.String(), "404") || !strings.Contains(msg.String(), "--burn") || strings.Contains(msg.String(), "#k=") {
					t.Fatal("spent link should fail with a safe, actionable 404 hint")
				}
			}
		})
	}
}

func TestUploadPolicyText(t *testing.T) {
	for _, tc := range []struct {
		locale string
		flags  []string
		want   []string
	}{
		{"en_US.UTF-8", nil, []string{"Upload successful", "24 hours", "Burn after read: off", "Max downloads: unlimited"}},
		{"zh_CN.UTF-8", nil, []string{"上传成功", "有效期： 24 小时", "阅后即焚： 关闭", "最大下载次数： 不限"}},
		{"zh-Hans", []string{"--burn"}, []string{"阅后即焚： 开启", "最大下载次数： 1", "回下载校验"}},
		{"C", []string{"--max-downloads", "101", "--ttl", "7d"}, []string{"24 hours", "requested 7d", "Max downloads: 100"}},
	} {
		t.Run(tc.locale, func(t *testing.T) {
			t.Setenv("LC_ALL", tc.locale)
			e := newUpEnv(t)
			if err := e.store.SetSetting(context.Background(), account.SettingMaxTTL, 86400, time.Now().Unix()); err != nil {
				t.Fatal(err)
			}
			rc, stdout, stderr := e.up(append(tc.flags, e.src)...)
			_, secret, ok := strings.Cut(strings.TrimSpace(stdout), "#k=")
			if rc != 0 || !ok || strings.Count(stdout, "\n") != 1 || strings.Contains(stderr, secret) || strings.Contains(stderr, e.token) {
				t.Fatal("bad output separation")
			}
			for _, want := range tc.want {
				if !strings.Contains(stderr, want) {
					t.Errorf("summary missing %q", want)
				}
			}
		})
	}
}

// An old --resume operation may have left the policy to the server. Never
// silently give a single-use object the new repeatable default.
func TestUpResumePreservesLegacyServerDefault(t *testing.T) {
	e := newUpEnv(t)
	if err := e.store.SetSetting(context.Background(), account.SettingDefaultRetention, 0, time.Now().Unix()); err != nil {
		t.Fatal(err)
	}
	op := recordedResumableUp(t, e)
	code, stdout, _ := e.up("--resume", op.ID, "--json")
	if code != 0 {
		t.Fatalf("resume exit %d", code)
	}
	requireUploadPolicy(t, stdout, 1)
	doc := decodeUpDoc(t, stdout)
	f, err := e.store.GetStoredFile(context.Background(), doc.ID)
	if err != nil || f.ExpiresAt-f.CreatedAt != 3600 || !f.BurnAfterRead {
		t.Fatal("resume rewrote legacy retention")
	}
}

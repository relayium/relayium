package account

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/relayium/relayium/authx"
)

func TestCLIIdlePolicy(t *testing.T) {
	s, _ := newTestService(t)
	ctx := context.Background()
	const start int64 = 100000
	raw, user, d := idleExpiryBearer(t, s, start)
	_, other, _ := idleExpiryBearer(t, s, start)
	now := start + 1
	s.now = func() time.Time { return time.Unix(now, 0) }
	cookie := func(u User) string {
		token := authx.NewID()
		if err := s.store.CreateSession(ctx, Session{ID: token, UserID: u.ID, CreatedAt: now, ExpiresAt: now + 3600}); err != nil {
			t.Fatal(err)
		}
		return token
	}
	own, foreign := cookie(user), cookie(other)
	h := s.Routes()
	request := func(method, path, session, origin, body string, want int) string {
		t.Helper()
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		if session != "" {
			req.AddCookie(&http.Cookie{Name: sessionCookie, Value: session})
		} else {
			req.Header.Set("Authorization", "Bearer "+raw)
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Origin", origin)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != want {
			t.Fatalf("%s: status %d want %d", method, w.Code, want)
		}
		return w.Body.String()
	}
	const origin = "https://relayium.com"
	read := func() CLIIdlePolicy {
		b := request("GET", "/api/devices", own, origin, "", 200)
		var out struct{ Devices []deviceView }
		if json.Unmarshal([]byte(b), &out) != nil || len(out.Devices) != 1 || out.Devices[0].CLIIdle == nil || strings.Contains(b, authx.HashToken(raw)) {
			t.Fatal("bad policy view")
		}
		return *out.Devices[0].CLIIdle
	}
	p := read()
	if p.Never || p.Revision == "" {
		t.Fatal("expected 90-day default")
	}
	path := "/api/devices/" + d.ID + "/idle-expiry"
	body := func(never bool) string { return fmt.Sprintf(`{"never":%t,"revision":%q}`, never, p.Revision) }
	request("PUT", path, "", origin, body(true), 401)
	request("PUT", path, foreign, origin, body(true), 409)
	request("PUT", path, own, "https://example.test", body(true), 403)
	request("PUT", path, own, origin, `{"never":true}`, 400)
	request("PUT", path, own, origin, `{"never":true,"revision":"old"}`, 409)
	request("PUT", path, own, origin, body(true), 200)
	if !read().Never {
		t.Fatal("missing opt-in")
	}
	now += 2 * cliTokenIdleTTLSeconds
	if err := migrateCLITokenIdleExpiry(s.store.(*SQLiteStore).db, now); err != nil {
		t.Fatal(err)
	}
	if authenticateAt(t, s, raw, now) != 204 {
		t.Fatal("authentication")
	}
	if seen, expires := cliTokenTimes(t, s, raw); seen != now || expires != cliNeverIdle {
		t.Fatal("idle opt-in did not survive migration and use")
	}
	own = cookie(user)
	request("PUT", path, own, origin, body(false), 200)
	if read().Never {
		t.Fatal("opt out failed")
	}
	if _, exp := cliTokenTimes(t, s, raw); exp != now+cliTokenIdleTTLSeconds {
		t.Fatal("restore did not start new window")
	}
	now += cliTokenIdleTTLSeconds
	s.now = func() time.Time { return time.Unix(now, 0) }
	own = cookie(user)
	request("PUT", path, own, origin, body(true), 409)
	if authenticateAt(t, s, raw, now) != 401 {
		t.Fatal("expired bearer revived")
	}
}

func TestCLIIdlePolicyRestrictedToLiveCLILogins(t *testing.T) {
	s, _ := newTestService(t)
	ctx := context.Background()
	raw, u, d := idleExpiryBearer(t, s, 1000)
	session := authx.NewID()
	if err := s.store.CreateSession(ctx, Session{ID: session, UserID: u.ID, CreatedAt: 1000, ExpiresAt: 2000}); err != nil {
		t.Fatal(err)
	}
	policy := idlePolicy(authx.HashToken(raw), 0)
	policy.Never = true
	set := func(want bool) {
		ok, err := s.store.SetCLIIdlePolicy(ctx, u.ID, d.ID, authx.HashToken(session), policy, 1001)
		if err != nil || ok != want {
			t.Fatalf("got %t,%v", ok, err)
		}
	}
	for _, kind := range []string{"app", "browser", "cli"} {
		if _, err := s.store.(*SQLiteStore).db.Exec("UPDATE devices SET kind=? WHERE id=?", kind, d.ID); err != nil {
			t.Fatal(err)
		}
		set(kind == "cli")
	}
	if err := s.store.RevokeSession(ctx, session); err != nil {
		t.Fatal(err)
	}
	set(false)
	if err := s.store.DeleteDevice(ctx, d.ID, u.ID); err != nil {
		t.Fatal(err)
	}
	if authenticateAt(t, s, raw, 1002) != 401 {
		t.Fatal("never-idle credential survived device revocation")
	}
}

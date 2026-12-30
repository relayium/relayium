package account

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/relayium/relayium/authx"
	"golang.org/x/crypto/bcrypt"
	"golang.org/x/crypto/nacl/box"
)

type collectTest struct {
	*taskObjectHarness
	owner, token, secret string
	key                  inboxKeypair
	t                    *testing.T
}

func newCollectTest(t *testing.T) *collectTest {
	h := newTaskObjectHarness(t)
	owner := h.user(t, "collect@example.test")
	c := &collectTest{h, owner, h.bearer(t, owner, "browser"), authx.RandToken(), newInboxKeypair(t), t}
	c.acceptAgreement(collectionLocalNotice)
	return c
}
func (c *collectTest) do(method, path, bearer, session string, in any, code int) []byte {
	c.t.Helper()
	b, ok := in.([]byte)
	if !ok && in != nil {
		b, _ = json.Marshal(in)
	}
	req, err := http.NewRequest(method, c.ts.URL+path, bytes.NewReader(b))
	if err != nil {
		c.t.Fatal(err)
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	if session != "" {
		req.Header.Set("X-Collect-Session", session)
	}
	if method == "PATCH" {
		req.Header.Set("Content-Range", fmt.Sprintf("bytes 0-%d/%d", len(b)-1, len(b)))
	} else {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		c.t.Fatal(err)
	}
	defer res.Body.Close()
	body, _ := io.ReadAll(res.Body)
	if res.StatusCode != code {
		c.t.Fatalf("%s %s got %d want %d (%s)", method, path, res.StatusCode, code, body)
	}
	return body
}
func (c *collectTest) create(fixed bool, code int) collectLink {
	c.t.Helper()
	in := collectionCreate{Title: "Collect", Fixed: fixed, Weekly: true, TokenHash: authx.HashToken(c.secret), PublicKey: c.key.encoded, Files: 5, Bytes: 1000, Submissions: 5, Hours: 24}
	b := c.do("POST", "/api/collections", c.token, "", in, code)
	var l collectLink
	if code == 201 {
		if err := json.Unmarshal(b, &l); err != nil {
			c.t.Fatal(err)
		}
	}
	return l
}
func (c *collectTest) list() ([]collectLink, []collectEntry) {
	c.t.Helper()
	b := c.do("GET", "/api/collections", c.token, "", nil, 200)
	var o struct {
		Links   []collectLink
		Entries []collectEntry
	}
	if err := json.Unmarshal(b, &o); err != nil {
		c.t.Fatal(err)
	}
	return o.Links, o.Entries
}
func (c *collectTest) pin(l collectLink) string {
	b, _ := base64.RawURLEncoding.DecodeString(l.PinBox)
	p, ok := box.OpenAnonymous(nil, b, (*[32]byte)(c.key.priv.PublicKey().Bytes()), (*[32]byte)(c.key.priv.Bytes()))
	if !ok || len(p) != 6 {
		c.t.Fatal("bad pin box")
	}
	return string(p)
}
func (c *collectTest) init(token, pw string, code int) (string, string) {
	c.t.Helper()
	in := collectRequest{Token: token, Password: pw, Files: 1, Plain: 4, Wire: 24, Sealed: base64.RawURLEncoding.EncodeToString(make([]byte, 80)), Manifest: make([]byte, 48), Session: authx.RandToken()}
	b := c.do("POST", "/api/collect/uploads", "", "", in, code)
	var result struct{ UploadID string }
	if code == 200 {
		if err := json.Unmarshal(b, &result); err != nil || result.UploadID == "" {
			c.t.Fatal("missing id")
		}
	}
	return "/api/collect/uploads/" + result.UploadID, in.Session
}
func TestCollectionIsolationAndQuota(t *testing.T) {
	c := newCollectTest(t)
	l := c.create(false, 201)
	c.create(false, 429)
	other := c.bearer(t, c.user(t, "other@example.test"), "browser")
	c.do("POST", "/api/collections/"+l.ID+"/pause", other, "", nil, 404)
	c.do("GET", "/api/collections", "", "", nil, 401)
	info := string(c.do("POST", "/api/collect/open", "", "", collectRequest{Token: c.secret}, 200))
	if strings.Contains(info, c.owner) || strings.Contains(info, "@") || strings.Contains(info, "entries") {
		t.Fatal("guest disclosure")
	}
	for i := 0; i < 5; i++ {
		path, secret := c.init(c.secret, "", 200)
		c.init(c.secret, "", 429)
		c.do("GET", path, "", authx.RandToken(), nil, 404)
		c.do("GET", strings.Replace(path, "/collect", "", 1), c.token, "", nil, 404)
		c.do("POST", path+"/finalize", "", secret, nil, 409)
		c.do("PATCH", path, "", secret, make([]byte, 24), 200)
		c.do("POST", path+"/finalize", "", secret, nil, 200)
		c.do("POST", path+"/finalize", "", secret, nil, 200)
		links, entries := c.list()
		if len(entries) != 1 || links[0].UsedCount != int64(i+1) {
			t.Fatalf("bad count %+v %+v", links, entries)
		}
		file := "/api/files/" + entries[0].FileID
		private := "/api/collections/files/" + entries[0].FileID
		c.do("GET", file+"/meta", c.token, "", nil, 404)
		c.do("GET", file+"/blob", "", "", nil, 404)
		c.do("GET", private+"/meta", other, "", nil, 404)
		c.do("GET", private+"/blob", "", "", nil, 401)
		c.do("GET", private+"/meta", c.token, "", nil, 200)
		if len(c.do("GET", private+"/blob", c.token, "", nil, 200)) != 24 {
			t.Fatal("blob")
		}
		c.do("DELETE", file, c.token, "", nil, 404)
		c.do("DELETE", private, other, "", nil, 404)
		c.do("DELETE", private, c.token, "", nil, 200)
	}
	c.init(c.secret, "", 429)
	c.do("POST", "/api/collections/"+l.ID+"/close", c.token, "", nil, 204)
	c.secret = authx.RandToken()
	c.create(false, 201)
	c.init(c.secret, "", 429)
}
func TestCollectionAddress(t *testing.T) {
	c := newCollectTest(t)
	c.create(false, 201)
	f := c.create(true, 201)
	c.create(true, 429)
	pw := c.pin(f)
	c.init(f.ID, "", 401)
	path, sec := c.init(f.ID, pw, 200)
	route := "/api/collections/" + f.ID + "/"
	c.do("POST", route+"reset", c.token, "", nil, 204)
	c.do("PATCH", path, "", sec, make([]byte, 24), 410)
	c.init(f.ID, pw, 401)
	links, _ := c.list()
	pw = c.pin(links[0])
	c.do("POST", route+"pause", c.token, "", nil, 204)
	c.init(f.ID, pw, 410)
	c.do("POST", route+"resume", c.token, "", nil, 204)
	c.advance(7 * 24 * time.Hour)
	c.init(f.ID, pw, 410)
	links, _ = c.list()
	if len(links) != 1 || !links[0].Fixed || links[0].ID != f.ID || c.pin(links[0]) == pw {
		t.Fatal("address changed or pin stale")
	}
	c.init(f.ID, pw, 401)
	path, sec = c.init(f.ID, c.pin(links[0]), 200)
	c.do("DELETE", path, "", sec, nil, 204)
	c.init(f.ID, c.pin(links[0]), 200)
}

func TestCollectionWeeklySweepAndManualMode(t *testing.T) {
	c := newCollectTest(t)
	l := c.create(true, 201)
	old := c.pin(l)
	c.advance(7 * 24 * time.Hour)
	c.svc.ReapPendingUploads(c.svc.now().Unix())
	c.init(l.ID, old, 401)
	links, _ := c.list()
	if links[0].PinUntil != c.svc.now().Unix()+collectWeek || c.pin(links[0]) == old {
		t.Fatal("sweep did not rotate")
	}
	c.do("POST", "/api/collections/"+l.ID+"/weekly", c.token, "", nil, 204)
	links, _ = c.list()
	pw := c.pin(links[0])
	c.advance(8 * 24 * time.Hour)
	c.svc.ReapPendingUploads(c.svc.now().Unix())
	links, _ = c.list()
	if c.pin(links[0]) != pw || links[0].PinUntil != 0 {
		t.Fatal("manual PIN rotated")
	}
	c.init(l.ID, pw, 200)
}

func TestCollectionLimitsAndPlanChange(t *testing.T) {
	c := newCollectTest(t)
	ctx := t.Context()
	if err := c.svc.SeedPlans(ctx); err != nil {
		t.Fatal(err)
	}
	l := c.create(false, 201)
	c.create(true, 201)
	for _, p := range collectDefaults {
		if !p.valid() {
			t.Fatal(p)
		}
	}
	for _, tier := range []string{"plus", "pro", "max"} {
		if err := c.store.SetUserPlan(ctx, c.owner, tier, c.svc.now().Unix()); err != nil {
			t.Fatal(err)
		}
		c.do("POST", "/api/collections/"+l.ID+"/upgrade", c.token, "", nil, 204)
		links, _ := c.list()
		p := collectDefaults[tier]
		if links[1].ID != l.ID || links[1].Bytes != p.Bytes || links[1].Submissions != p.Submissions || links[1].Files != p.Files || links[0].Files != p.Files || links[1].Expires != l.Created+p.Hours*3600 {
			t.Fatal(links)
		}
		c.do("POST", "/api/collect/open", "", "", collectRequest{Token: c.secret}, 200)
	}
	if err := c.store.SetUserPlan(ctx, c.owner, "free", c.svc.now().Unix()); err != nil {
		t.Fatal(err)
	}
	body := c.do("POST", "/api/collect/open", "", "", collectRequest{Token: c.secret}, 200)
	var info struct{ Files int }
	if err := json.Unmarshal(body, &info); err != nil || info.Files != 5 {
		t.Fatal("downgrade did not clamp")
	}
	path, sec := c.init(c.secret, "", 200)
	c.do("PATCH", path, "", sec, make([]byte, 24), 200)
	if _, err := c.store.db.Exec("INSERT INTO collection_policy(tier,config) VALUES('free','{\"enabled\":false}')"); err != nil {
		t.Fatal(err)
	}
	c.do("POST", path+"/finalize", "", sec, nil, 410)
	c.init(c.secret, "", 410)
	_, entries := c.list()
	if len(entries) != 0 {
		t.Fatal("policy did not stop pending submission")
	}
}

func TestCollectionConcurrentAdmissionAndExpiry(t *testing.T) {
	c := newCollectTest(t)
	c.create(false, 201)
	const n = 8
	results := make(chan int, n)
	for i := 0; i < n; i++ {
		go func() {
			body, _ := json.Marshal(collectRequest{Token: c.secret, Files: 1, Plain: 4, Wire: 24, Sealed: base64.RawURLEncoding.EncodeToString(make([]byte, 80)), Manifest: make([]byte, 48), Session: authx.RandToken()})
			r, err := http.Post(c.ts.URL+"/api/collect/uploads", "application/json", bytes.NewReader(body))
			if err != nil {
				results <- 0
				return
			}
			r.Body.Close()
			results <- r.StatusCode
		}()
	}
	accepted := 0
	for i := 0; i < n; i++ {
		switch code := <-results; code {
		case 200:
			accepted++
		case 429:
		default:
			t.Errorf("unexpected %d", code)
		}
	}
	if accepted != 1 {
		t.Fatal(accepted)
	}
	c.advance(24 * time.Hour)
	c.init(c.secret, "", 410)
	c.svc.ReapPendingUploads(c.svc.now().Unix())
	links, entries := c.list()
	if len(links)+len(entries) != 0 {
		t.Fatal("expired link still listed")
	}
}
func TestCollectionSizeAndCreateGuards(t *testing.T) {
	c := newCollectTest(t)
	for i := 0; i < 3; i++ {
		c.secret = authx.RandToken()
		l := c.create(false, 201)
		in := collectRequest{Token: c.secret, Files: 1, Plain: 1001, Wire: 1021, Sealed: base64.RawURLEncoding.EncodeToString(make([]byte, 80)), Manifest: make([]byte, 48), Session: authx.RandToken()}
		c.do("POST", "/api/collect/uploads", "", "", in, 413)
		in.Files = 6
		in.Plain = 6
		in.Wire = 26
		c.do("POST", "/api/collect/uploads", "", "", in, 413)
		in.Files = 1
		in.Wire = 5
		c.do("POST", "/api/collect/uploads", "", "", in, 400)
		c.do("POST", "/api/collections/"+l.ID+"/close", c.token, "", nil, 204)
	}
	c.create(false, 429)
	c.advance(24 * time.Hour)
	c.secret = authx.RandToken()
	c.create(false, 201)
}

func TestCollectionPolicyStepUpAndAudit(t *testing.T) {
	ts, svc, store, _ := newAdminAuditServer(t)
	cookie := adminLoginCookie(t, ts)
	markStepUpForTest(t, svc, cookie.Value)
	form := url.Values{"tier": {"free"}}
	for k, v := range collectImage(collectDefaults["free"]) {
		if k != "enabled" {
			form.Set(k, fmt.Sprint(v))
		}
	}
	form.Set("files", "4")
	resp := postAdminForm(t, ts, cookie, "/admin/collections", form)
	tok := extractConfirmToken(t, readAll(t, resp))
	before, err := collectionPolicy(t.Context(), store.db, "free")
	if err != nil || !before.Enabled || before.Files != 5 {
		t.Fatal("applied before confirmation")
	}
	resp = postAdminForm(t, ts, cookie, "/admin/confirm", url.Values{"confirm_token": {tok}})
	resp.Body.Close()
	after, err := collectionPolicy(t.Context(), store.db, "free")
	if resp.StatusCode != 302 || err != nil || after.Enabled || after.Files != 4 {
		t.Fatalf("policy %d %+v %v", resp.StatusCode, after, err)
	}
	logs, err := store.ListAudit(t.Context(), 10, 0, auditCollectionPolicy)
	if err != nil || len(logs) != 1 || logs[0].Target != "free" || !strings.Contains(logs[0].Changes, "enabled") {
		t.Fatal("missing policy audit")
	}
}

func TestCollectionLinkAndIPAddressThrottles(t *testing.T) {
	c := newCollectTest(t)
	f := c.create(true, 201)
	pw := c.pin(f)
	wrong := "123456"
	if pw == wrong {
		wrong = "000000"
	}
	for i := 0; i < 12; i++ {
		c.do("POST", "/api/collect/open", "", "", collectRequest{Token: f.ID, Password: wrong}, 401)
	}
	c.init(f.ID, wrong, 429)
	c.advance(601 * time.Second)
	c.init(f.ID, pw, 200)
}

func TestCollectionStorageAndDailyQuota(t *testing.T) {
	c := newCollectTest(t)
	ctx := t.Context()
	c.create(false, 201)
	p := freePlanFallback()
	p.StorageBytes = 23
	if err := c.store.UpsertPlan(ctx, p); err != nil {
		t.Fatal(err)
	}
	c.init(c.secret, "", 429)
	p.StorageBytes = 1000
	if err := c.store.UpsertPlan(ctx, p); err != nil {
		t.Fatal(err)
	}
	path, sec := c.init(c.secret, "", 200)
	c.do("PATCH", path, "", sec, make([]byte, 24), 200)
	c.do("POST", path+"/finalize", "", sec, nil, 200)
	c.do("POST", path+"/finalize", "", sec, nil, 200)
	used, err := c.store.UserUploadedSince(ctx, c.owner, c.svc.now().Unix()-dayWindow)
	if err != nil || used != minBillableBytes {
		t.Fatalf("charged %d, want one minimum debit (%v)", used, err)
	}
	c.init(c.secret, "", 200)
}

func TestCollectionRecoverInitBySession(t *testing.T) {
	c := newCollectTest(t)
	link := c.create(false, 201)
	in := collectRequest{Token: c.secret, Files: 1, Plain: 4, Wire: 24, Sealed: base64.RawURLEncoding.EncodeToString(make([]byte, 80)), Manifest: make([]byte, 48), Session: authx.RandToken()}
	const endpoint = "/api/collect/uploads"
	first := c.do("POST", endpoint, "", "", in, 200)
	if again := c.do("POST", endpoint, "", "", in, 200); !bytes.Equal(first, again) {
		t.Fatal("retry returned different session")
	}
	in.Manifest[1] = 1
	c.do("POST", endpoint, "", "", in, 409)
	in.Manifest[1] = 0
	in.Files = 2
	c.do("POST", endpoint, "", "", in, 409)
	in.Files = 1
	if b := c.do("POST", "/api/collect/open", "", "", collectRequest{Token: c.secret}, 429); !bytes.Contains(b, []byte("busy")) {
		t.Fatal("expected concurrency feedback")
	}
	links, _ := c.list()
	if links[0].UsedCount != 1 || links[0].Pending != 1 || links[0].InvitationHash != authx.HashToken(c.secret) {
		t.Fatal("reservation count or invitation commitment")
	}
	c.do("POST", "/api/collections/"+link.ID+"/pause", c.token, "", nil, 204)
	c.do("POST", "/api/collections/"+link.ID+"/resume", c.token, "", nil, 204)
	c.do("POST", endpoint, "", "", in, 409)
	c.init(c.secret, "", 200)
}

func TestCollectionPrivateRefreshAndRollingUsage(t *testing.T) {
	c := newCollectTest(t)
	check := func(token, tag string, code int) (string, []byte) {
		t.Helper()
		req, err := http.NewRequest("GET", c.ts.URL+"/api/collections", nil)
		if err != nil {
			t.Fatal(err)
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		req.Header.Set("If-None-Match", tag)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer r.Body.Close()
		body, _ := io.ReadAll(r.Body)
		if r.StatusCode != code {
			t.Fatalf("refresh status %d, want %d", r.StatusCode, code)
		}
		if code == 304 && len(body) != 0 {
			t.Fatal("data on unchanged refresh")
		}
		if code != 401 && (r.Header.Get("Cache-Control") != "private, no-store" || r.Header.Get("ETag") == "") {
			t.Fatal("missing private validator")
		}
		return r.Header.Get("ETag"), body
	}
	usage := func(body []byte, count, held, creates int64) {
		t.Helper()
		var result struct {
			Day struct{ Count, Bytes, Pending, Creates, Next, NextCreate int64 }
		}
		if err := json.Unmarshal(body, &result); err != nil {
			t.Fatal(err)
		}
		d := result.Day
		if d.Count != count || d.Pending != held || d.Bytes != count*4 || d.Creates != creates || (d.Next > 0) != (count > held) || (d.NextCreate > 0) != (creates > 0) {
			t.Fatalf("wrong rolling use %+v", d)
		}
	}
	l := c.create(false, 201)
	tag, body := check(c.token, "", 200)
	usage(body, 0, 0, 1)
	check(c.token, tag, 304)
	check("", tag, 401)
	other := c.bearer(t, c.user(t, "anon@example.test"), "browser")
	_, body = check(other, tag, 200)
	if bytes.Contains(body, []byte(l.PublicKey)) {
		t.Fatal("cross-account disclosure")
	}
	path, secret := c.init(c.secret, "", 200)
	tag, body = check(c.token, tag, 200)
	usage(body, 1, 1, 1)
	c.do("PATCH", path, "", secret, make([]byte, 24), 200)
	c.do("POST", path+"/finalize", "", secret, nil, 200)
	tag, body = check(c.token, tag, 200)
	usage(body, 1, 0, 1)
	if bytes.Contains(body, []byte(secret)) || bytes.Contains(body, []byte(c.secret)) {
		t.Fatal("raw secrets in dashboard")
	}
	check(c.token, tag, 304)
	_, entries := c.list()
	c.do("DELETE", "/api/collections/files/"+entries[0].FileID, c.token, "", nil, 200)
	tag, body = check(c.token, tag, 200)
	usage(body, 1, 0, 1)
	c.do("POST", "/api/collections/"+l.ID+"/close", c.token, "", nil, 204)
	tag, body = check(c.token, tag, 200)
	usage(body, 1, 0, 1)
	c.advance(24 * time.Hour)
	_, body = check(c.token, tag, 200)
	usage(body, 0, 0, 0)
}

func (c *collectTest) personal(email, pw string, status int) collectLink {
	c.t.Helper()
	in := collectionCreate{Title: "My files", Fixed: true, Personal: true, AliasFor: email, Password: pw, PublicKey: c.key.encoded}
	raw := c.do("POST", "/api/collections", c.token, "", in, status)
	var l collectLink
	if status == 201 && (json.Unmarshal(raw, &l) != nil || !l.Personal || !l.Fixed || !l.Protected || l.AliasEmail != email || l.PinBox == "" || l.PinUntil != 0 || c.pin(l) != pw || bytes.Contains(raw, []byte(`"password"`))) {
		c.t.Fatal("invalid personal collection")
	}
	return l
}

func TestCollectionNamedAddress(t *testing.T) {
	c := newCollectTest(t)
	const email = "collect@example.test"
	const named = "email:" + email
	const pw = "012345"
	const guest = "guest-only"
	if _, err := c.store.db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	legacy := c.create(true, 201)
	pin := c.pin(legacy)
	c.do("PUT", "/api/collections/"+legacy.ID+"/settings", c.token, "", map[string]any{"title": legacy.Title, "revision": legacy.Revision, "emailAlias": true}, 400)
	if _, err := c.store.db.Exec("INSERT INTO collection_email_alias VALUES(?,?)", legacy.ID, authx.HashToken(email)); err != nil {
		t.Fatal(err)
	}
	c.init(named, pin, 401)
	l := c.personal(email, pw, 201)
	c.personal(email, pw, 429)
	c.init(l.ID, pw, 410)
	if pin != pw {
		c.init(named, pin, 401)
	}
	c.init(named, guest, 401)
	c.init(named, "", 401)
	c.init("email:other@example.test", pw, 401)
	c.do("POST", "/api/collections", c.token, "", collectionCreate{Title: "Guest", Password: guest, TokenHash: authx.HashToken(c.secret), PublicKey: c.key.encoded, Files: 2, Bytes: 1000, Submissions: 2, Hours: 1}, 201)
	c.init(c.secret, pw, 401)
	route := "/api/collections/" + l.ID + "/"
	for _, action := range []string{"reset", "weekly"} {
		c.do("POST", route+action, c.token, "", nil, 400)
	}
	edit := func(password string, code int) {
		c.do("PUT", route+"settings", c.token, "", map[string]any{"title": l.Title, "revision": l.Revision, "password": password}, code)
	}
	edit("", 400)
	edit("12345", 400)
	edit("abcdef", 400)
	edit("long-password", 400)
	edit(pw, 400)
	upload, session := c.init(named, pw, 200)
	edit("006280", 204)
	edit("456789", 409)
	links, _ := c.list()
	if links[0].ID != l.ID || c.pin(links[0]) != "006280" {
		t.Fatal("fixed address or sealed password changed unexpectedly")
	}
	c.do("PATCH", upload, "", session, make([]byte, 24), 410)
	c.init(named, pw, 401)
	for token, password := range map[string]string{named: "006280", legacy.ID: pin, c.secret: guest} {
		upload, session = c.init(token, password, 200)
		c.do("DELETE", upload, "", session, nil, 204)
	}
	c.do("POST", route+"pause", c.token, "", nil, 204)
	c.init(named, "006280", 401)
	c.do("POST", route+"close", c.token, "", nil, 204)
	c.init(named, "006280", 401)
}

func TestCollectionEmailOptInOnlyForVerifiedFixedAddress(t *testing.T) {
	c := newCollectTest(t)
	const email = "collect@example.test"
	const pw = "012345"
	c.personal(email, pw, 409)
	if _, err := c.store.db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []string{"", "12345", "1234567", "12345678", "12A456", " 12345", "１２３４５６", "        ", "12345678" + string(make([]byte, 72))} {
		c.personal(email, invalid, 400)
	}
	c.personal("", pw, 409)
	c.personal("other@example.test", pw, 409)
	c.do("POST", "/api/collections", c.token, "", collectionCreate{Title: "Old", Fixed: true, EmailAlias: true, PublicKey: c.key.encoded}, 400)
	l := c.personal(email, pw, 201)
	if _, err := c.store.db.Exec("UPDATE users SET email_verified=0 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	c.init("email:"+email, pw, 401)
	if _, err := c.store.db.Exec("UPDATE collections SET password_hash='' WHERE id=?", l.ID); err != nil {
		t.Fatal(err)
	}
	c.init(l.ID, "", 410)
	c.init("email:"+email, "", 401)
}

func TestCollectionEmailRequiresSixDigitsEvenWithPriorVerifier(t *testing.T) {
	c := newCollectTest(t)
	const email = "collect@example.test"
	const named = "email:" + email
	if _, err := c.store.db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	l := c.personal(email, "000358", 201)
	upload, session := c.init(named, "000358", 200)
	hash, err := bcrypt.GenerateFromPassword([]byte("prior-upload-only"), bcrypt.MinCost)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = c.store.db.Exec("UPDATE collections SET pin_box='',password_hash=? WHERE id=?", string(hash), l.ID); err != nil {
		t.Fatal(err)
	}
	c.init(named, "prior-upload-only", 401)
	c.do("PUT", "/api/collections/"+l.ID+"/settings", c.token, "", map[string]any{"title": l.Title, "revision": l.Revision, "password": "004291"}, 204)
	c.do("PATCH", upload, "", session, make([]byte, 24), 410)
	c.init(named, "prior-upload-only", 401)
	c.init(named, "004291", 200)
}

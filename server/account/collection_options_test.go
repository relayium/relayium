package account

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/relayium/relayium/authx"
)

func TestCollectionPreferencesAndSyncIsolation(t *testing.T) {
	c := newCollectTest(t)
	a := c.create(false, 201)
	other := c.user(t, "second@example.test")
	b := c.bearer(t, other, "browser")
	profile := "/api/collections/profile"
	c.do("PUT", profile, "", "", map[string]any{"owner": c.owner}, 401)
	c.do("PUT", profile, c.token, "", map[string]any{"owner": c.owner, "theme": "<script>"}, 400)
	c.do("PUT", profile, c.token, "", map[string]any{"owner": c.owner, "brand": "a\u202eb"}, 400)
	c.do("PUT", profile, c.token, "", map[string]any{"owner": c.owner, "email": true}, 409)
	c.do("PUT", profile, c.token, "", map[string]any{"owner": c.owner, "theme": "ocean", "welcome": "Hello", "brand": "Group"}, 204)
	sync := "/api/collections/sync"
	id := strings.Repeat("a", 64)
	start := map[string]string{"owner": c.owner, "mode": "enable", "syncId": id}
	c.do("PUT", sync, c.token, "", start, 204)
	c.do("PUT", sync, c.token, "", start, 409)
	c.do("PUT", sync, b, "", start, 400)
	start["owner"] = other
	c.do("PUT", sync, b, "", start, 204)
	start["owner"] = c.owner
	data := base64.RawURLEncoding.EncodeToString(make([]byte, 111))
	put := map[string]string{"owner": c.owner, "mode": "put", "link": a.ID, "syncId": id, "ciphertext": data}
	put["owner"] = other
	c.do("PUT", sync, b, "", put, 409)
	put["owner"] = c.owner
	c.do("PUT", sync, c.token, "", put, 204)
	c.do("PUT", sync, c.token, "", put, 409)
	get := sync + "?generation=" + id
	if !strings.Contains(string(c.do("GET", get, c.token, "", nil, 200)), data) || strings.Contains(string(c.do("GET", get, b, "", nil, 200)), data) {
		t.Fatal("wrong key scope")
	}
	guest := string(c.do("POST", "/api/collect/open", "", "", collectRequest{Token: c.secret}, 200))
	if !strings.Contains(guest, "Group") || !strings.Contains(guest, "ocean") || strings.Contains(guest, "syncId") || strings.Contains(guest, "email") || strings.Contains(guest, data) {
		t.Fatal("guest profile scope")
	}
	c.do("PUT", sync, c.token, "", map[string]string{"owner": c.owner, "mode": "disable", "syncId": strings.Repeat("b", 64)}, 409)
	c.do("PUT", sync, c.token, "", map[string]string{"owner": c.owner, "mode": "disable", "syncId": id}, 204)
	c.do("PUT", sync, c.token, "", put, 409)
	c.do("PUT", sync, c.token, "", start, 204)
	if strings.TrimSpace(string(c.do("GET", get, c.token, "", nil, 200))) != "{}" {
		t.Fatal("old keys not cleared")
	}
}

type collectionTestMail struct {
	calls        int
	fail         bool
	target, link string
}

func (m *collectionTestMail) SendCollectionNotice(to, link string) error {
	m.calls++
	m.target = to
	m.link = link
	if m.fail {
		return errors.New("temporary")
	}
	return nil
}

func TestCollectionHistoryAndMail(t *testing.T) {
	c := newCollectTest(t)
	c.create(false, 201)
	ctx := context.Background()
	db := c.store.db
	var m collectionTestMail
	tick := func() { c.svc.deliverCollectionMail(ctx, &m) }
	submit := func() {
		p, session := c.init(c.secret, "", 200)
		c.do("PATCH", p, "", session, make([]byte, 24), 200)
		for range 2 {
			c.do("POST", p+"/finalize", "", session, nil, 200)
		}
	}
	submit()
	tick()
	if m.calls != 0 {
		t.Fatal("sent without opt in")
	}
	if _, err := db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("INSERT INTO collection_profiles(owner,email) VALUES(?,1)", c.owner); err != nil {
		t.Fatal(err)
	}
	c.do("PUT", "/api/collections/profile", c.token, "", map[string]string{"owner": c.owner, "brand": "Studio"}, 204)
	submit()
	tick()
	if m.calls != 1 || m.link != "http://example.test/collect" || m.target != "collect@example.test" {
		t.Fatal("incorrect private notice")
	}
	submit()
	tick()
	if m.calls != 1 {
		t.Fatal("did not coalesce")
	}
	c.advance(15 * time.Minute)
	m.fail = true
	tick()
	tick()
	if m.calls != 2 {
		t.Fatal("mail retry storm")
	}
	c.advance(15 * time.Minute)
	m.fail = false
	tick()
	tick()
	if m.calls != 3 {
		t.Fatal("missing retry")
	}
	submit()
	c.do("PUT", "/api/collections/profile", c.token, "", map[string]any{"email": false, "owner": c.owner}, 204)
	c.advance(15 * time.Minute)
	tick()
	if m.calls != 3 {
		t.Fatal("opt out ignored")
	}
	p, err := c.svc.collectionProfileFor(ctx, c.owner)
	if err != nil || p.Email || p.Brand != "Studio" {
		t.Fatal("independent preferences overwritten")
	}
	history := "/api/collections/history"
	read := func() []collectionDay {
		var days []collectionDay
		if err := json.Unmarshal(c.do("GET", history, c.token, "", nil, 200), &days); err != nil {
			t.Fatal(err)
		}
		return days
	}
	other := c.bearer(t, c.user(t, "other@example.test"), "browser")
	if strings.TrimSpace(string(c.do("GET", history, other, "", nil, 200))) != "[]" {
		t.Fatal("cross account history")
	}
	_, entries := c.list()
	c.do("DELETE", "/api/collections/files/"+entries[0].FileID, c.token, "", nil, 200)
	var totals collectionDay
	for _, d := range read() {
		totals.Batches += d.Batches
		totals.Files += d.Files
		totals.Bytes += d.Bytes
	}
	if totals.Batches != 4 || totals.Files != 4 || totals.Bytes != 16 {
		t.Fatal("history is not idempotent")
	}
	var usage struct{ Collection map[string]int64 }
	if json.Unmarshal(c.do("GET", "/api/me/usage", c.token, "", nil, 200), &usage) != nil || usage.Collection["batches"] != 3 || usage.Collection["bytes"] != 12 {
		t.Fatal("native summary includes removed files")
	}
	c.advance(31 * 24 * time.Hour)
	if len(read()) != 0 {
		t.Fatal("history beyond retention")
	}
	if err := c.svc.reapCollections(ctx, c.clock.Load()); err != nil {
		t.Fatal(err)
	}
	var count int
	if db.QueryRow("SELECT count(*) FROM collection_daily").Scan(&count) != nil || count != 0 {
		t.Fatal("expired aggregates not removed")
	}
}

// The peak plan allows four active uploads, even when many guests present
// valid invitations together. Exercise both SQL admission and burst controls.
func TestCollectionBurstAdmission(t *testing.T) {
	c := newCollectTest(t)
	if err := c.svc.SeedPlans(t.Context()); err != nil {
		t.Fatal(err)
	}
	if err := c.store.SetUserPlan(t.Context(), c.owner, "max", c.clock.Load()); err != nil {
		t.Fatal(err)
	}
	c.create(false, 201)
	const n = 128
	gate := make(chan struct{})
	results := make(chan int, n)
	for range n {
		go func() {
			body, _ := json.Marshal(collectRequest{Token: c.secret, Files: 1, Plain: 4, Wire: 24, Sealed: base64.RawURLEncoding.EncodeToString(make([]byte, 80)), Manifest: make([]byte, 48), Session: authx.RandToken()})
			<-gate
			r, err := http.Post(c.ts.URL+"/api/collect/uploads", "application/json", bytes.NewReader(body))
			if err != nil {
				results <- 0
				return
			}
			r.Body.Close()
			results <- r.StatusCode
		}()
	}
	start := time.Now()
	close(gate)
	codes := map[int]int{}
	for range n {
		codes[<-results]++
	}
	t.Logf("128 parallel requests in %s, results %v", time.Since(start), codes)
	links, entries := c.list()
	if codes[200] != 4 || codes[429] != 124 || len(links) != 1 || links[0].Pending != 4 || len(entries) != 0 {
		t.Fatalf("unexpected reservations after burst: %v", codes)
	}
}

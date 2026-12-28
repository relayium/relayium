package account

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"
)

type notifyFunc func()

func (f notifyFunc) SendCollectionNotice(string, string) error { f(); return nil }

func TestCollectionPageAndDelivery(t *testing.T) {
	c := newCollectTest(t)
	a := c.create(false, 201)
	other := c.bearer(t, c.user(t, "another@example.test"), "browser")
	db := c.store.db
	ctx := t.Context()
	set := "/api/collections/" + a.ID + "/limits"
	limits := map[string]int{"files": 3, "submissions": 4, "bytes": 150}
	c.do("POST", set, other, "", limits, 404)
	c.do("POST", set, c.token, "", limits, 204)
	limits["files"] = 6
	c.do("POST", set, c.token, "", limits, 400)
	if _, err := db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("INSERT INTO collection_profiles(owner,email) VALUES(?,1)", c.owner); err != nil {
		t.Fatal(err)
	}
	submit := func() {
		p, key := c.init(c.secret, "", 200)
		c.do("PATCH", p, "", key, make([]byte, 24), 200)
		c.do("POST", p+"/finalize", "", key, nil, 200)
		c.do("POST", p+"/finalize", "", key, nil, 200)
	}
	ch, stop := c.svc.collectionWake.subscribe(inboxWakeKey{user: c.owner})
	defer stop()
	wrong, unsubscribe := c.svc.collectionWake.subscribe(inboxWakeKey{user: "other"})
	defer unsubscribe()
	submit()
	select {
	case <-ch:
	case <-time.After(time.Second):
		t.Fatal("no hint")
	}
	select {
	case <-wrong:
		t.Fatal("leaked event")
	default:
	}
	c.do("GET", "/api/collections/changes?since=0", c.token, "", nil, 200)
	c.do("GET", "/api/collections/changes?since=-1", c.token, "", nil, 400)
	c.do("GET", "/api/collections/changes?since=0", "", "", nil, 401)
	// Simulate killing a worker between claim and send.
	if _, err := db.Exec("UPDATE collection_profiles SET next_mail=? WHERE owner=?", c.clock.Load()+900, c.owner); err != nil {
		t.Fatal(err)
	}
	var sent int
	run := func() { sent++ }
	if c.svc.deliverCollectionMail(ctx, notifyFunc(run)) {
		t.Fatal("early claim")
	}
	c.advance(15 * time.Minute)
	c.svc.deliverCollectionMail(ctx, notifyFunc(func() {
		if c.svc.deliverCollectionMail(ctx, notifyFunc(run)) {
			t.Fatal("duplicate worker")
		}
		submit()
		sent++
	}))
	c.advance(15 * time.Minute)
	c.svc.deliverCollectionMail(ctx, notifyFunc(run))
	c.advance(15 * time.Minute)
	c.svc.deliverCollectionMail(ctx, notifyFunc(run))
	if sent != 2 {
		t.Fatalf("concurrent receipt lost or duplicated %d", sent)
	}
	submit()
	submit()
	for _, order := range []string{"recent", "expiry"} {
		base := "/api/collections?limit=1&order=" + order + "&link=" + a.ID
		type result struct {
			Total, Version int
			Entries        []collectEntry
			Next           string
		}
		seen := map[string]bool{}
		path := base
		for i := 0; i < 4; i++ {
			var page result
			if err := json.Unmarshal(c.do("GET", path, c.token, "", nil, 200), &page); err != nil {
				t.Fatal(err)
			}
			if page.Total != 4 || len(page.Entries) != 1 || page.Version != 4 || seen[page.Entries[0].FileID] || (i == 3) != (page.Next == "") {
				t.Fatalf("bad page %d: total=%d version=%d entries=%d", i, page.Total, page.Version, len(page.Entries))
			}
			seen[page.Entries[0].FileID] = true
			path = base + "&cursor=" + page.Next
		}
		var empty result
		if json.Unmarshal(c.do("GET", base, other, "", nil, 200), &empty) != nil || empty.Total != 0 || len(empty.Entries) != 0 {
			t.Fatal("cross account")
		}
		if json.Unmarshal(c.do("GET", base+"&until=1", c.token, "", nil, 200), &empty) != nil || empty.Total != 0 {
			t.Fatal("date scope")
		}
	}
	for _, params := range []string{"limit=0", "limit=101", "limit=20&cursor=fake", "order=invalid", "link=foo", "from=-1"} {
		c.do("GET", "/api/collections?"+params, c.token, "", nil, http.StatusBadRequest)
	}
}

func TestCollectionBoundedSMTP(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	release := make(chan struct{})
	defer close(release)
	go func() {
		conn, err := l.Accept()
		if err == nil {
			defer conn.Close()
			<-release
		}
	}()
	start := time.Now()
	m := SMTPMailer{Addr: l.Addr().String(), From: "test@example.test"}
	err = m.collectionSMTP("dest@example.test", []byte("test"), 100*time.Millisecond)
	if err == nil || time.Since(start) > 3*time.Second {
		t.Fatal("SMTP not bounded")
	}
}

func TestCollectionWaitCleanup(t *testing.T) {
	c := newCollectTest(t)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	r, _ := http.NewRequestWithContext(ctx, "GET", c.ts.URL+"/api/collections/changes?since=0", nil)
	r.Header.Set("Authorization", "Bearer "+c.token)
	_, err := http.DefaultClient.Do(r)
	if err == nil {
		t.Fatal("uncancelled request")
	}
	keys := strings.Repeat("&link="+strings.Repeat("a", 32), 65)
	c.do("GET", "/api/collections/sync?generation=x"+keys, c.token, "", nil, 400)
}

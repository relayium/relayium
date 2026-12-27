package account

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
)

type collectionPushTransport func(*http.Request) (*http.Response, error)

func (f collectionPushTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestCollectionPush(t *testing.T) {
	c := newCollectTest(t)
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := key.Bytes()
	if err != nil {
		t.Fatal(err)
	}
	c.svc.cfg.CollectionVAPID = base64.RawURLEncoding.EncodeToString(raw)
	c.svc.cfg.BaseURL = "https://example.test"
	cookie := c.cookie(t, c.owner)
	endpoint := "https://fcm.googleapis.com/fcm/send/" + strings.Repeat("abc", 16)
	put := func(method, addr string, want int) {
		payload, _ := json.Marshal(map[string]string{"owner": c.owner, "endpoint": addr})
		r, _ := http.NewRequest(method, c.ts.URL+"/api/collections/push", bytes.NewReader(payload))
		r.Header.Set("Content-Type", "application/json")
		r.AddCookie(cookie)
		resp, err := http.DefaultClient.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		if resp.StatusCode != want || bytes.Contains(b, []byte(endpoint)) {
			t.Fatalf("unexpected response %d", resp.StatusCode)
		}
	}
	put("PUT", "https://example.test/fcm/send/test", 400)
	put("PUT", endpoint, 204)
	put("GET", "", 200)
	ctx := context.Background()
	db := c.svc.collectDB()
	increment := func() {
		if _, err := db.Exec("INSERT INTO collection_events(owner,version) VALUES(?,1) ON CONFLICT(owner) DO UPDATE SET version=version+1", c.owner); err != nil {
			t.Fatal(err)
		}
	}
	increment()
	increment()
	status, calls := 503, 0
	client := &http.Client{Transport: collectionPushTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.Method != "POST" || r.ContentLength != 0 || r.URL.String() != endpoint || !strings.HasPrefix(r.Header.Get("Authorization"), "vapid t=") {
			t.Fatal("unexpected push")
		}
		return &http.Response{StatusCode: status, Body: http.NoBody, Header: http.Header{}}, nil
	})}
	send := func(want bool) {
		if c.svc.deliverCollectionPush(ctx, client) != want {
			t.Fatal("unexpected claim", calls)
		}
	}
	send(true)
	send(false)
	c.clock.Add(130)
	status = 201
	send(true)
	c.clock.Add(130)
	send(false)
	increment()
	status = 410
	send(true)
	c.clock.Add(130)
	send(false)
	put("PUT", endpoint, 204)
	increment()
	if _, err = db.Exec("UPDATE sessions SET revoked=1 WHERE user_id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	send(false)
	if calls != 3 {
		t.Fatal(calls)
	}
}

func TestCollectionPushDestinations(t *testing.T) {
	for _, v := range []string{"http://web.push.apple.com/abcdefghijklmnop", "https://web.push.apple.com.example.test/abcdefghijklmnop", "https://user@web.push.apple.com/abcdefghijklmnop", "https://127.0.0.1/test", "https://fcm.googleapis.com/other/abcdefghijklmnop", "https://web.push.apple.com:444/abcdefghijklmnop", "https://web.push.apple.com/abcdefghijklmnop?x=y"} {
		if pushAudience(v) != "" {
			t.Fatal("accepted non-push destination")
		}
	}
}

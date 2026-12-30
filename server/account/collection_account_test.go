package account

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/relayium/relayium/authx"
)

func testCollectionKeyFile(t *testing.T) string {
	t.Helper()
	name := filepath.Join(t.TempDir(), "collection.key")
	key := make([]byte, 32)
	if _, err := rand.Read(key); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(name, key, 0600); err != nil {
		t.Fatal(err)
	}
	return name
}

func (c *collectTest) accountRequest(method, path string, cookie *http.Cookie, in any, code int) []byte {
	c.t.Helper()
	b, err := json.Marshal(in)
	if err != nil {
		c.t.Fatal("fixture encoding")
	}
	req, err := http.NewRequest(method, c.ts.URL+path, bytes.NewReader(b))
	if err != nil {
		c.t.Fatal(err)
	}
	if cookie != nil {
		req.AddCookie(cookie)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Sec-Fetch-Site", "same-origin")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		c.t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != code {
		c.t.Fatalf("%s %s status %d, expected %d", method, path, res.StatusCode, code)
	}
	if code == 204 || code >= 400 {
		return nil
	}
	if res.Header.Get("Cache-Control") != "private, no-store" {
		c.t.Fatal("private response cache policy")
	}
	var buf bytes.Buffer
	if _, err = buf.ReadFrom(res.Body); err != nil {
		c.t.Fatal(err)
	}
	return buf.Bytes()
}

func (c *collectTest) acceptAgreement(notice string) {
	c.t.Helper()
	c.accountRequest("PUT", "/api/collections/agreement", c.cookie(c.t, c.owner), map[string]any{"owner": c.owner, "accepted": true, "notice": notice}, 204)
}

func TestCollectionAccountCustody(t *testing.T) {
	c := newCollectTest(t)
	cfg := testCollectionKeyFile(t)
	if err := c.svc.ConfigureCollectionKeys(cfg); err != nil {
		t.Fatal(err)
	}
	fresh := c.cookie(t, c.owner)
	session := c.cookie(t, c.owner)
	secret := collectionSecret{Owner: c.owner, Notice: collectionNotice, PrivateKey: base64.RawURLEncoding.EncodeToString(c.key.priv.Bytes()), Token: c.secret}
	in := collectionCreate{Title: "Account inbox", PublicKey: c.key.encoded, Hours: 12, Files: 2, Bytes: 1000, Submissions: 2, TokenHash: authx.HashToken(c.secret), AccountKey: &secret}
	const create = "/api/collections"
	const access = "/api/collections/account-keys"
	// Prior acceptance of local-only storage does not grant account custody.
	c.accountRequest("POST", create, session, in, 403)
	c.do("POST", create, c.token, "", in, 403)
	const agreement = "/api/collections/agreement"
	choice := map[string]any{"owner": c.owner, "notice": collectionNotice, "accepted": false}
	c.accountRequest("PUT", agreement, session, choice, 400)
	choice["accepted"] = true
	c.accountRequest("PUT", agreement, nil, choice, 401)
	c.accountRequest("PUT", agreement, c.cookie(t, c.user(t, "different@example.invalid")), choice, 400)
	c.do("PUT", agreement, c.token, "", choice, 401)
	c.acceptAgreement(collectionNotice)
	c.acceptAgreement(collectionNotice)
	c.do("POST", create, c.token, "", in, 403)
	legacy := in
	legacy.AccountKey = nil
	c.accountRequest("POST", create, session, legacy, 409)
	secret.Token = authx.RandToken()
	c.accountRequest("POST", create, session, in, 400)
	secret.Token = c.secret
	raw := c.accountRequest("POST", create, session, in, 201)
	var l collectLink
	if json.Unmarshal(raw, &l) != nil || !l.AccountManaged {
		t.Fatal("expected managed link")
	}
	checkPrivate := func(b []byte) {
		t.Helper()
		if bytes.Contains(b, []byte(secret.PrivateKey)) || bytes.Contains(b, []byte(secret.Token)) {
			t.Fatal("unexpected plaintext collection secret")
		}
	}
	checkPrivate(raw)
	dash := c.accountRequest("GET", create, fresh, nil, 200)
	checkPrivate(dash)
	if !bytes.Contains(dash, []byte(`"accountManaged":true`)) || !bytes.Contains(dash, []byte(`"accountAccess":true`)) {
		t.Fatal("missing account status")
	}
	var sealed []byte
	if err := c.svc.collectDB().QueryRow("SELECT sealed FROM collection_account_keys WHERE link=?", l.ID).Scan(&sealed); err != nil {
		t.Fatal(err)
	}
	checkPrivate(sealed)
	ask := map[string]any{"owner": c.owner, "links": []string{l.ID}}
	c.accountRequest("POST", access, nil, ask, 401)
	c.do("POST", access, c.token, "", ask, 401)
	other := c.user(t, "another@example.invalid")
	c.accountRequest("POST", access, c.cookie(t, other), ask, 403)
	c.accountRequest("POST", access, c.cookie(t, other), map[string]any{"owner": other, "links": []string{l.ID}}, 404)
	var got map[string]collectionSecret
	if json.Unmarshal(c.accountRequest("POST", access, fresh, ask, 200), &got) != nil || got[l.ID] != secret {
		t.Fatal("new session failed to restore")
	}
	open := c.do("POST", "/api/collect/open", "", "", collectRequest{Token: c.secret}, 200)
	checkPrivate(open)
	if !bytes.Contains(open, []byte(`"accountManaged":true`)) {
		t.Fatal("missing uploader disclosure")
	}
	c.init(c.secret, "", 409)
	sealed[len(sealed)-1] ^= 1
	if _, err := c.svc.collectDB().Exec("UPDATE collection_account_keys SET sealed=? WHERE link=?", sealed, l.ID); err != nil {
		t.Fatal(err)
	}
	c.accountRequest("POST", access, session, ask, 503)
}

func TestCollectionAccountMigration(t *testing.T) {
	c := newCollectTest(t)
	legacy := c.create(false, 201)
	if err := c.svc.ConfigureCollectionKeys(testCollectionKeyFile(t)); err != nil {
		t.Fatal(err)
	}
	cookie := c.cookie(t, c.owner)
	key := collectionSecret{Owner: c.owner, PrivateKey: base64.RawURLEncoding.EncodeToString(c.key.priv.Bytes()), Token: c.secret}
	in := map[string]any{"revision": legacy.Revision, "key": &key}
	path := "/api/collections/" + legacy.ID + "/account-key"
	c.accountRequest("PUT", path, cookie, in, 403)
	c.acceptAgreement(collectionNotice)
	c.accountRequest("PUT", path, cookie, in, 400)
	key.Notice = collectionNotice
	original := key.PrivateKey
	key.PrivateKey = base64.RawURLEncoding.EncodeToString(newInboxKeypair(t).priv.Bytes())
	c.accountRequest("PUT", path, cookie, in, 400)
	key.PrivateKey = original
	in["revision"] = legacy.Revision + 1
	c.accountRequest("PUT", path, cookie, in, 409)
	in["revision"] = legacy.Revision
	pending, ticket := c.init(c.secret, "", 200)
	c.accountRequest("PUT", path, cookie, in, 409)
	c.do("DELETE", pending, "", ticket, nil, 204)
	c.accountRequest("PUT", path, cookie, in, 204)
	c.accountRequest("PUT", path, cookie, in, 409)
	links, _ := c.list()
	if len(links) != 1 || !links[0].AccountManaged || links[0].PublicKey != legacy.PublicKey {
		t.Fatal("legacy identity changed")
	}
}

func TestCollectionAccountConfiguration(t *testing.T) {
	c := newCollectTest(t)
	key := testCollectionKeyFile(t)
	if c.svc.ConfigureCollectionKeys("") != nil || c.svc.ConfigureCollectionKeys(key) != nil || c.svc.ConfigureCollectionKeys(key) != nil {
		t.Fatal("first use or restart failed")
	}
	if c.svc.ConfigureCollectionKeys("") == nil || c.svc.ConfigureCollectionKeys(testCollectionKeyFile(t)) == nil {
		t.Fatal("previous key required")
	}
	if err := os.WriteFile(key, []byte("short"), 0600); err != nil {
		t.Fatal(err)
	}
	if c.svc.ConfigureCollectionKeys(key) == nil {
		t.Fatal("invalid file accepted")
	}
}

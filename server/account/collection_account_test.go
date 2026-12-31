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

func TestCollectionRetirementRollback(t *testing.T) {
	c := newCollectTest(t)
	const email = "collect@example.test"
	db := c.svc.collectDB()
	if _, err := db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	old := c.personal(email, "023056", 201)
	cfg := testCollectionKeyFile(t)
	if _, err := db.Exec(`CREATE TRIGGER fail_retire BEFORE DELETE ON collection_email_alias BEGIN SELECT RAISE(ABORT,'stop'); END`); err != nil {
		t.Fatal(err)
	}
	if c.svc.ConfigureCollectionKeys(cfg) == nil || c.svc.collectionKeys != nil {
		t.Fatal("partial startup")
	}
	links, _ := c.list()
	if len(links) != 1 || links[0].AliasEmail != email || links[0].Revision != old.Revision || links[0].State != "open" {
		t.Fatal("partial retirement")
	}
	if _, err := db.Exec("DROP TRIGGER fail_retire"); err != nil {
		t.Fatal(err)
	}
	if err := c.svc.ConfigureCollectionKeys(cfg); err != nil {
		t.Fatal(err)
	}
	if links, _ = c.list(); len(links) != 0 {
		t.Fatal("retirement was not retried")
	}
	c.acceptAgreement(collectionNotice)
	key := collectionSecret{Owner: c.owner, Notice: collectionNotice, PrivateKey: base64.RawURLEncoding.EncodeToString(c.key.priv.Bytes())}
	c.accountRequest("PUT", "/api/collections/"+old.ID+"/account-key", c.cookie(t, c.owner), map[string]any{"revision": old.Revision, "key": key}, 405)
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

func TestCollectionAccountFreshStart(t *testing.T) {
	c := newCollectTest(t)
	const email = "collect@example.test"
	db := c.svc.collectDB()
	if _, err := db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	legacy := c.personal(email, "023056", 201)
	c.create(false, 201)
	pinLink := c.create(true, 201)
	pending, ticket := c.init(c.secret, "", 200)
	const syncPath = "/api/collections/sync"
	gen := authx.RandToken()
	c.do("PUT", syncPath, c.token, "", map[string]string{"owner": c.owner, "mode": "enable", "syncId": gen}, 204)
	put := map[string]string{"owner": c.owner, "mode": "put", "syncId": gen, "link": legacy.ID, "ciphertext": base64.RawURLEncoding.EncodeToString(make([]byte, 111))}
	c.do("PUT", syncPath, c.token, "", put, 204)
	cfg := testCollectionKeyFile(t)
	if err := c.svc.ConfigureCollectionKeys(cfg); err != nil {
		t.Fatal(err)
	}
	c.acceptAgreement(collectionNotice)
	session := c.cookie(t, c.owner)
	const create = "/api/collections"
	if links, entries := c.list(); len(links) != 0 || len(entries) != 0 {
		t.Fatal("old links still occupy the inbox")
	}
	c.init("email:"+email, "023056", 401)
	c.init(c.secret, "", 410)
	c.init(pinLink.ID, c.pin(pinLink), 410)
	c.do("PATCH", pending, "", ticket, make([]byte, 24), 410)
	if raw := c.do("GET", syncPath+"?generation="+gen, c.token, "", nil, 200); string(bytes.TrimSpace(raw)) != "{}" {
		t.Fatal("retired copy exposed")
	}
	put["link"] = pinLink.ID
	c.do("PUT", syncPath, c.token, "", put, 409)
	c.do("POST", create+"/"+legacy.ID+"/resume", c.token, "", nil, 404)
	key := newInboxKeypair(t)
	secret := collectionSecret{Owner: c.owner, Notice: collectionNotice, PrivateKey: base64.RawURLEncoding.EncodeToString(key.priv.Bytes())}
	in := collectionCreate{Title: "Inbox", Fixed: true, Personal: true, AliasFor: "unverified@example.test", PublicKey: key.encoded, Password: "007023", AccountKey: &secret}
	c.accountRequest("POST", create, session, in, 409)
	in.AliasFor = email
	c.accountRequest("POST", create, c.cookie(t, c.user(t, "different@example.test")), in, 403)
	c.accountRequest("POST", create, session, in, 201)
	in.Password = "456789"
	c.accountRequest("POST", create, session, in, 429)
	if err := c.svc.ConfigureCollectionKeys(cfg); err != nil {
		t.Fatal(err)
	}
	links, _ := c.list()
	if len(links) != 1 || !links[0].AccountManaged || links[0].PublicKey != key.encoded || links[0].ID == legacy.ID {
		t.Fatal("restart changed managed link")
	}
	c.init("email:"+email, "023056", 401)
	c.do("POST", "/api/collect/open", "", "", collectRequest{Token: "email:" + email, Password: "007023"}, 200)
}

// A site may already have both kinds of address when it upgrades.
func TestCollectionRetirementMixedAccount(t *testing.T) {
	for _, tc := range []struct {
		name   string
		legacy bool
	}{
		{"managed-only", false},
		{"mixed", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			checkCollectionRetirement(t, tc.legacy)
		})
	}
}

func checkCollectionRetirement(t *testing.T, legacy bool) {
	c := newCollectTest(t)
	db := c.svc.collectDB()
	cfg := testCollectionKeyFile(t)
	if err := c.svc.ConfigureCollectionKeys(cfg); err != nil {
		t.Fatal(err)
	}
	c.acceptAgreement(collectionNotice)
	const email = "collect@example.test"
	if _, err := db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	want := 1
	if legacy {
		c.create(false, 201)
		want++
	}
	session := c.cookie(t, c.owner)
	key := newInboxKeypair(t)
	secret := collectionSecret{Owner: c.owner, Notice: collectionNotice, PrivateKey: base64.RawURLEncoding.EncodeToString(key.priv.Bytes())}
	in := collectionCreate{Title: "Keep", Fixed: true, Personal: true, AliasFor: email, PublicKey: key.encoded, Password: "003721", AccountKey: &secret}
	var keep collectLink
	if json.Unmarshal(c.accountRequest("POST", "/api/collections", session, in, 201), &keep) != nil {
		t.Fatal("missing managed link")
	}
	// Model the pre-upgrade database without the one-time marker.
	if _, err := db.Exec("DELETE FROM schema_migrations WHERE id='retire_pre_account_collections_v1'"); err != nil {
		t.Fatal(err)
	}
	if c.svc.ConfigureCollectionKeys(testCollectionKeyFile(t)) == nil {
		t.Fatal("accepted wrong key")
	}
	if links, _ := c.list(); len(links) != want {
		t.Fatal("retired addresses before verifying the key")
	}
	if err := c.svc.ConfigureCollectionKeys(cfg); err != nil {
		t.Fatal(err)
	}
	links, _ := c.list()
	if len(links) != 1 || links[0].ID != keep.ID || links[0].AliasEmail != email || links[0].Revision != keep.Revision || links[0].PinBox != keep.PinBox {
		t.Fatal("managed email was changed")
	}
	c.do("POST", "/api/collect/open", "", "", collectRequest{Token: "email:" + email, Password: "003721"}, 200)
	if legacy {
		c.init(c.secret, "", 410)
	}
	// An empty retirement must still consume the one-time migration.
	var applied, retired int
	if err := db.QueryRow(`SELECT
		(SELECT count(*) FROM schema_migrations WHERE id='retire_pre_account_collections_v1'),
		(SELECT count(*) FROM collection_retired)`).Scan(&applied, &retired); err != nil {
		t.Fatal(err)
	}
	if applied != 1 || retired != want-1 {
		t.Fatalf("migration records = %d, retired links = %d, want 1 and %d", applied, retired, want-1)
	}
	// A future restart must not retire new app-created links.
	c.secret = authx.RandToken()
	c.create(false, 201)
	if err := c.svc.ConfigureCollectionKeys(cfg); err != nil {
		t.Fatal(err)
	}
	if links, _ := c.list(); len(links) != 2 {
		t.Fatal("retirement ran twice")
	}
}

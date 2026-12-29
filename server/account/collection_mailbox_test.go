package account

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

const mailboxPath = "/api/collections/mailbox"

type testMailboxSender struct {
	Mailer
	codes chan string
}

func (m testMailboxSender) SendMailboxCode(address, code string) error {
	m.codes <- code
	return nil
}

func mailboxFixture(c *collectTest) func(string) mailboxInput {
	mail := testMailboxSender{c.svc.mailer, make(chan string, 1)}
	c.svc.mailer = mail
	return func(email string) mailboxInput {
		c.t.Helper()
		in := mailboxInput{Owner: c.owner, Mode: "start", Email: email}
		raw := c.do("POST", mailboxPath, c.token, "", in, 200)
		if json.Unmarshal(raw, &in) != nil || len(in.Request) != 64 {
			c.t.Fatal("missing request")
		}
		in.Code = <-mail.codes
		if len(in.Code) != 8 || strings.Contains(string(raw), in.Code) {
			c.t.Fatal("invalid mail challenge")
		}
		in.Mode = "verify"
		return in
	}
}

func TestCollectionMailboxLinkLifecycle(t *testing.T) {
	c := newCollectTest(t)
	start := mailboxFixture(c)
	const address = "team@example.test"
	l := c.create(true, 201)
	pin := c.pin(l)
	edit := func(email string, status int) {
		c.do("PUT", "/api/collections/"+l.ID+"/settings", c.token, "", map[string]any{"title": l.Title, "revision": l.Revision, "emailAlias": true, "aliasFor": email}, status)
	}
	edit(address, 409)
	in := start(address)
	c.do("POST", mailboxPath, c.token, "", in, 200)
	c.do("POST", mailboxPath, c.token, "", in, 400)
	var login string
	var verified bool
	if err := c.store.db.QueryRow("SELECT email,email_verified FROM users WHERE id=?", c.owner).Scan(&login, &verified); err != nil || login != "collect@example.test" || verified {
		t.Fatal("changed login")
	}
	c.init("email:"+address, pin, 401)
	edit(login, 409)
	edit("", 409)
	edit(address, 204)
	c.init("email:"+address, "", 401)
	upload, session := c.init("email:"+address, pin, 200)
	next := start("next@example.test")
	c.do("POST", mailboxPath, c.token, "", next, 200)
	c.do("PATCH", upload, "", session, make([]byte, 24), 410)
	c.init("email:"+address, pin, 401)
	c.init("email:"+next.Email, pin, 401)
	links, _ := c.list()
	if links[0].AliasEmail != "" {
		t.Fatal("published without opt-in")
	}
	l = links[0]
	edit(address, 409)
	edit(next.Email, 204)
	next.Mode = "remove"
	c.do("POST", mailboxPath, c.token, "", next, 200)
	c.do("POST", mailboxPath, c.token, "", next, 409)
	c.init("email:"+next.Email, pin, 401)
	c.init(l.ID, "", 401)
	c.init(l.ID, pin, 200)
}

func TestCollectionMailboxProofLimits(t *testing.T) {
	c := newCollectTest(t)
	start := mailboxFixture(c)
	other := c.user(t, "other@example.test")
	token := c.bearer(t, other, "browser")
	const email = "new@example.test"
	post := func(in mailboxInput, status int) { t.Helper(); c.do("POST", mailboxPath, c.token, "", in, status) }
	c.do("GET", mailboxPath, "", "", nil, 401)
	post(mailboxInput{Owner: c.owner, Mode: "start", Email: "broken"}, 400)
	in := start(email)
	c.do("POST", mailboxPath, token, "", in, 400)
	wrong := in
	wrong.Owner = other
	c.do("POST", mailboxPath, token, "", wrong, 400)
	wrong = in
	wrong.Email = "changed@example.test"
	for range 5 {
		post(wrong, 400)
	}
	post(in, 400)
	in = start(email)
	c.advance(10 * time.Minute)
	post(in, 400)
	old := start(email)
	in = start("other@example.test")
	post(old, 400)
	post(in, 409)
	in = start(email)
	post(mailboxInput{Owner: c.owner, Mode: "start", Email: email}, 429)
	post(in, 200)
}

func TestCollectionMailboxRelayFallback(t *testing.T) {
	c := newCollectTest(t)
	start := mailboxFixture(c)
	const relay = "hidden@privaterelay.appleid.com"
	if _, err := c.store.db.Exec("UPDATE users SET email=?,email_verified=1 WHERE id=?", relay, c.owner); err != nil {
		t.Fatal(err)
	}
	check := func(email string, bound bool) {
		var m collectionMailbox
		raw := c.do("GET", mailboxPath, c.token, "", nil, 200)
		if json.Unmarshal(raw, &m) != nil || m.Owner != c.owner || m.Email != email || m.Bound != bound || m.Relay == bound || !m.CanSend {
			t.Fatal("unexpected mailbox")
		}
	}
	check(relay, false)
	in := start("team@example.test")
	c.do("POST", mailboxPath, c.token, "", in, 200)
	check(in.Email, true)
	in.Mode = "remove"
	c.do("POST", mailboxPath, c.token, "", in, 200)
	check(relay, false)
}

func TestCollectionMailboxNoLoginAddress(t *testing.T) {
	c := newCollectTest(t)
	if _, err := c.store.db.Exec("UPDATE users SET email='', email_verified=0 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	c.svc.mailer = &LogMailer{}
	var m collectionMailbox
	if json.Unmarshal(c.do("GET", mailboxPath, c.token, "", nil, 200), &m) != nil || m.CanSend || m.Email != "" {
		t.Fatal("unexpected mailbox")
	}
	const email = "target@example.test"
	c.do("POST", mailboxPath, c.token, "", mailboxInput{Owner: c.owner, Mode: "start", Email: email}, 503)
	l := c.create(true, 201)
	c.init(l.ID, c.pin(l), 200)
	start := mailboxFixture(c)
	in := start(email)
	if _, err := c.store.db.Exec("UPDATE users SET credential_epoch=credential_epoch+1 WHERE id=?", c.owner); err != nil {
		t.Fatal(err)
	}
	if status := c.svc.changeMailbox(t.Context(), in); status != 400 {
		t.Fatalf("old proof after password change: %d", status)
	}
	in = start(email)
	c.do("POST", mailboxPath, c.token, "", in, 200)
	other := c.user(t, "other@example.test")
	another := *c
	another.owner = other
	another.token = c.bearer(t, other, "browser")
	attempt := mailboxFixture(&another)(email)
	c.do("POST", mailboxPath, another.token, "", attempt, 409)
}

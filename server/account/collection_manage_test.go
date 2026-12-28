package account

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestCollectionManagement(t *testing.T) {
	c := newCollectTest(t)
	l := c.create(false, 201)
	other := c.bearer(t, c.user(t, "someone@example.test"), "other")
	path := "/api/collections/" + l.ID + "/settings"
	edit := map[string]any{"title": "Course", "description": "Final work", "rate": 1, "password": "sample-pass", "revision": l.Revision, "freezeMinutes": 20, "expires": l.Expires - 60}
	c.do("PUT", path, other, "", edit, 404)
	c.do("PUT", path, c.token, "", edit, 204)
	c.do("PUT", path, c.token, "", edit, 409)
	open := map[string]any{"token": c.secret, "password": "sample-pass"}
	c.do("POST", "/api/collect/open", "", "", open, 429)
	delete(edit, "password")
	edit["freezeMinutes"] = 0
	edit["revision"] = l.Revision + 1
	c.do("PUT", path, c.token, "", edit, 204)
	c.init(c.secret, "wrongpw", 401)
	c.do("POST", "/api/collect/open", "", "", open, 200)
	p, key := c.init(c.secret, "sample-pass", 200)
	c.do("PATCH", p, "", key, make([]byte, 24), 200)
	c.do("POST", p+"/finalize", "", key, nil, 200)
	c.do("POST", p+"/finalize", "", key, nil, 200)
	c.init(c.secret, "sample-pass", 429)
	links, entries := c.list()
	x := links[0].Controls
	if x.Opens != 1 || x.Starts != 1 || x.Finishes != 1 || x.Failures != 1 || x.Rate != 1 || links[0].Title != "Course" || !links[0].Protected {
		t.Fatal("wrong metrics", x)
	}
	if len(entries) != 1 || entries[0].Status != "unread" || len(entries[0].Reference) != 12 {
		t.Fatal("missing reference")
	}
	mark := func(token, status string, code int, files ...string) {
		c.do("PUT", "/api/collections/marks", token, "", map[string]any{"files": files, "status": status}, code)
	}
	id := entries[0].FileID
	mark(other, "done", 404, id)
	mark(c.token, "done", 404, id, strings.Repeat("f", 32))
	_, entries = c.list()
	if entries[0].Status != "unread" {
		t.Fatal("partial update")
	}
	for _, m := range []string{"seen", "saved", "seen", "done", "saved"} {
		mark(c.token, m, 204, id)
	}
	for _, want := range []string{"done", "unread"} {
		b := c.do("GET", "/api/collections?status="+want, c.token, "", nil, 200)
		var out struct {
			Total   int
			Entries []collectEntry
		}
		if json.Unmarshal(b, &out) != nil || out.Total != len(out.Entries) || (out.Total == 1) != (want == "done") {
			t.Fatal("bad status", want)
		}
	}
	c.do("GET", "/api/collections?status=invalid", c.token, "", nil, 400)
}
func TestCollectionFixedSettings(t *testing.T) {
	c := newCollectTest(t)
	l := c.create(true, 201)
	path := "/api/collections/" + l.ID + "/settings"
	for _, m := range []map[string]any{{"password": ""}, {"expires": l.Expires}, {"rate": 31}, {"freezeMinutes": -1}} {
		m["title"] = "Address"
		m["revision"] = l.Revision
		c.do("PUT", path, c.token, "", m, 400)
	}
}

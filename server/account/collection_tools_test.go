package account

import (
	"bytes"
	"io"
	"net/http"
	"testing"
	"time"
)

func TestCollectionEditContinuityAndSlices(t *testing.T) {
	c := newCollectTest(t)
	l := c.create(false, 201)
	p, k := c.init(c.secret, "", 200)
	changes := map[string]any{"revision": l.Revision, "rate": 5, "title": "Edited title"}
	edit := "/api/collections/" + l.ID + "/settings"
	c.do("PUT", edit, c.token, "", changes, 204)
	c.do("PUT", edit, c.token, "", changes, 409)
	data := []byte("0123456789abcdefghijklmn")
	c.do("PATCH", p, "", k, data, 200)
	c.do("POST", p+"/finalize", "", k, nil, 200)
	_, rows := c.list()
	x := rows[0]
	hint := c.do("GET", "/api/collections?limit=1&versionOnly=1", c.token, "", nil, 200)
	if !bytes.Contains(hint, []byte(`"version":1`)) || bytes.Contains(hint, []byte(x.FileID)) || len(hint) > 200 {
		t.Fatal("unexpected poll response")
	}
	db := c.svc.collectDB()
	if _, err := db.Exec("DELETE FROM collection_references"); err != nil {
		t.Fatal(err)
	}
	for round := 0; round < 2; round++ {
		if err := backfillReferences(t.Context(), db); err != nil {
			t.Fatal(err)
		}
		var ref string
		if err := db.QueryRow("SELECT ref FROM collection_references").Scan(&ref); err != nil || ref != x.Reference {
			t.Fatal("historical reference", err)
		}
	}
	other := c.bearer(t, c.user(t, "second@example.test"), "browser")
	for _, token := range []string{c.token, other} {
		res := c.do("GET", "/api/collections?reference="+x.Reference, token, "", nil, 200)
		if bytes.Contains(res, []byte(x.FileID)) != (token == c.token) {
			t.Fatal("wrong account lookup")
		}
		res = c.do("POST", "/api/collections/manifests", token, "", map[string]any{"ids": []string{x.FileID}}, 200)
		if bytes.Contains(res, []byte(x.FileID)) != (token == c.token) {
			t.Fatal("wrong account metadata")
		}
	}
	for _, test := range []struct {
		h, token, want string
		code           int
	}{
		{"bytes=0-0", c.token, "0", 206}, {"bytes=7-11", c.token, "789ab", 206}, {"bytes=22-23", c.token, "mn", 206},
		{"bytes=2-24", c.token, "", 416}, {"bytes=2-3,5-6", c.token, "", 416}, {"bytes=2-3", other, "", 404},
	} {
		req, _ := http.NewRequest("GET", c.ts.URL+"/api/collections/files/"+x.FileID+"/blob", nil)
		req.Header.Set("Range", test.h)
		req.Header.Set("Authorization", "Bearer "+test.token)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(res.Body)
		res.Body.Close()
		if err != nil || res.StatusCode != test.code || test.want != "" && string(body) != test.want {
			t.Fatalf("%s %v %q", test.h, res.StatusCode, body)
		}
	}
	p, k = c.init(c.secret, "", 200)
	changes["revision"] = l.Revision + 1
	changes["password"] = "updated-pass"
	c.do("PUT", edit, c.token, "", changes, 204)
	changes["revision"] = l.Revision + 2
	delete(changes, "password")
	c.do("PUT", edit, c.token, "", changes, 204)
	c.do("PATCH", p, "", k, data, 410)
}
func TestCollectionScheduledForm(t *testing.T) {
	c := newCollectTest(t)
	l := c.create(false, 201)
	settings := "/api/collections/" + l.ID + "/settings"
	f := collectionForm{Start: l.Expires - 120, Fields: []string{"ID"}, Extensions: []string{"pdf"}, Thanks: "Thanks"}
	edit := map[string]any{"form": &f, "revision": l.Revision, "title": "Class"}
	c.do("PUT", settings, c.token, "", edit, 204)
	c.init(c.secret, "", 429)
	got, _ := c.list()
	if got[0].Form == nil || got[0].Form.Thanks != f.Thanks {
		t.Fatal("form not retained")
	}
	edit["revision"] = l.Revision + 1
	f.Extensions = []string{"../csv"}
	c.do("PUT", settings, c.token, "", edit, 400)
	f.Extensions = nil
	f.Start = l.Expires
	c.do("PUT", settings, c.token, "", edit, 400)
}

func TestCollectionQuietPeriod(t *testing.T) {
	p := quietPeriod{22 * 60, 7 * 60, "UTC"}
	if !p.valid() {
		t.Fatal("invalid schedule")
	}
	for _, h := range []int{0, 6, 7, 16, 21, 22, 23} {
		now := time.Date(2026, 3, 6, h, 30, 0, 0, time.UTC).Unix()
		until := p.until(now)
		if (until > now) != (h < 7 || h >= 22) || until > now+3600 {
			t.Fatal(h, until-now)
		}
	}
	p.Zone = "../UTC"
	if p.valid() {
		t.Fatal("invalid timezone accepted")
	}
}

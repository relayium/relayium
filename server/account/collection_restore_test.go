package account

import (
	"bytes"
	"net/http/httptest"
	"path/filepath"
	"testing"
)

// Central snapshots contain metadata. The independent blob store must also
// survive for a restored service to deliver the original bytes.
func TestCollectionSnapshotReadback(t *testing.T) {
	c := newCollectTest(t)
	link := c.create(false, 201)
	upload, session := c.init(c.secret, "", 200)
	payload := bytes.Repeat([]byte{1, 2, 3, 4}, 6)
	c.do("PATCH", upload, "", session, payload, 200)
	c.do("POST", upload+"/finalize", "", session, nil, 200)
	_, before := c.list()
	if len(before) != 1 {
		t.Fatal("missing source entry")
	}
	file := before[0].FileID
	snapshot := filepath.Join(t.TempDir(), "snapshot.db")
	if _, err := c.store.db.ExecContext(t.Context(), "VACUUM INTO ?", snapshot); err != nil {
		t.Fatal(err)
	}
	c.ts.Close()

	restored, err := OpenSQLite(snapshot)
	if err != nil {
		t.Fatal(err)
	}
	defer restored.Close()
	service := NewService(restored, &capturingMailer{}, c.svc.cfg)
	service.SetBlobStore(c.blobs)
	c.ts = httptest.NewServer(service.Routes())
	defer c.ts.Close()
	links, entries := c.list()
	if len(links) != 1 || links[0].ID != link.ID || links[0].UsedCount != 1 || len(entries) != 1 || entries[0].FileID != file {
		t.Fatal("restored link, count or file differs")
	}
	path := "/api/collections/files/" + file
	c.do("GET", path+"/meta", c.token, "", nil, 200)
	if got := c.do("GET", path+"/blob", c.token, "", nil, 200); !bytes.Equal(got, payload) {
		t.Fatal("restored entry returned different bytes")
	}
}

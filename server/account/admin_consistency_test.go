package account

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

type unavailableCountsStore struct{ Store }

func (s *unavailableCountsStore) NodeFileCounts(ctx context.Context, n int64) (map[string]NodeFileCount, error) {
	return nil, errors.New("fixture unavailable")
}
func TestFleetDistinguishesUnavailableCountsFromEmptyNode(t *testing.T) {
	store := newTestStore(t)
	ctx := context.Background()
	owner, err := store.UpsertUserByEmail(ctx, "fixture@example.com", "")
	if err != nil {
		t.Fatal(err)
	}
	node, err := store.UpsertNode(ctx, Node{ID: "test-draining", OwnerType: "fleet", URLs: []string{"turn:x:3478"}, CreatedAt: 1, LastSeenAt: 1700000000, Draining: true})
	if err != nil {
		t.Fatal(err)
	}
	if err := store.CreateStoredFile(ctx, StoredFile{ID: "f", UserID: owner.ID, BlobKey: "b", EncManifest: []byte("m"), Size: 10, NodeID: node.ID, CreatedAt: 1, ExpiresAt: 1700100000}); err != nil {
		t.Fatal(err)
	}
	for _, fault := range []bool{false, true} {
		var db Store = store
		if fault {
			db = &unavailableCountsStore{Store: store}
		}
		s := NewService(db, nil, Config{})
		s.now = func() time.Time { return time.Unix(1700000500, 0) }
		d, err := s.buildAdminFleetData(httptest.NewRequest(http.MethodGet, "/fleet", nil), adminHomeData{})
		if err != nil || len(d.Nodes) != 1 {
			t.Fatalf("fixture: nodes=%d err=%v", len(d.Nodes), err)
		}
		n := d.Nodes[0]
		t.Logf("count unavailable=%v draining=%v live=%d blockers=%d", fault, n.Draining, n.StoredFileCount, n.DeleteBlockers)
		if n.FileCountUnknown != fault || (!fault && n.StoredFileCount != 1) || n.DeleteBlockers != 1 {
			t.Error("wrong fleet state")
		}
	}
}
func TestAdminSettingsRollBackOnPartialFailure(t *testing.T) {
	ts, s, db := newAdminSettingsServer(t)
	cookie := adminLogin(t, ts)
	form, _ := url.ParseQuery("max_file_size_mb=10&daily_quota_mb=100&default_ttl_hours=12&max_ttl_hours=48&default_retention=0&default_max_downloads=5&max_max_downloads=100&storage_disk_cap_mb=0&node_traffic_default_gb=50")
	if _, err := db.db.Exec("CREATE TRIGGER fail_next BEFORE INSERT ON settings WHEN (SELECT COUNT(*) FROM settings)>0 BEGIN SELECT RAISE(ABORT,'second write failed'); END"); err != nil {
		t.Fatal(err)
	}
	observe := func() int {
		n := 0
		for k := range parseSettingsForm(form) {
			if _, ok, _ := db.GetSetting(context.Background(), k); ok {
				n++
			}
		}
		return n
	}
	before := observe()
	w := callAdminHandler(s.handleAdminSettings, cookie, form, nil)
	after := observe()
	t.Logf("HTTP %d stored settings %d -> %d", w.Code, before, after)
	if w.Code != 500 || after != before {
		t.Error("partial write persisted")
	}
}

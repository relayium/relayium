package account

import (
	"context"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/relayium/relayium/internal/inbox"
)

// Signal only after the request's initial authoritative read has completed.
// A racing initial read would otherwise hide a lost inter-instance wake.
type observedInboxStore struct {
	*SQLiteStore
	empty chan struct{}
}

func (s *observedInboxStore) CountPendingInboxTasks(ctx context.Context, deviceID, userID string) (int64, error) {
	count, err := s.SQLiteStore.CountPendingInboxTasks(ctx, deviceID, userID)
	if err == nil && count == 0 {
		select {
		case s.empty <- struct{}{}:
		default:
		}
	}
	return count, err
}

func sharedInboxService(t *testing.T, file string) (*taskHarness, <-chan struct{}) {
	t.Helper()
	db, err := OpenSQLite(file)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	observed := &observedInboxStore{db, make(chan struct{}, 1)}
	svc := NewService(observed, &capturingMailer{}, Config{BaseURL: "http://example.test", SessionTTL: time.Hour})
	ts := httptest.NewServer(svc.Routes())
	t.Cleanup(ts.Close)
	clock := new(atomic.Int64)
	clock.Store(time.Now().Unix())
	svc.now = func() time.Time { return time.Unix(clock.Load(), 0) }
	return &taskHarness{&deviceHarness{ts: ts, svc: svc, store: db}, clock}, observed.empty
}

func TestInboxWakeAcrossServices(t *testing.T) {
	file := filepath.Join(t.TempDir(), "shared.db")
	a, readA := sharedInboxService(t, file)
	b, readB := sharedInboxService(t, file)
	for _, side := range []struct {
		from, to *taskHarness
		read     <-chan struct{}
		name     string
	}{{a, b, readB, "east"}, {b, a, readA, "west"}} {
		user := side.from.user(t, side.name+"@example.test")
		tg := side.from.enrolTarget(t, user, "receiver", inbox.AutoAcceptAuto, true)
		path := "/api/devices/" + tg.deviceID + "/inbox/pending"
		req, err := http.NewRequest(http.MethodGet, side.to.ts.URL+path+"?wait=4", nil)
		if err != nil {
			t.Fatal(err)
		}
		withBearer(tg.token)(req)
		got := make(chan *http.Response, 1)
		go func() { response, _ := side.to.ts.Client().Do(req); got <- response }()
		select {
		case <-side.read:
		case <-time.After(2 * time.Second):
			t.Fatal("initial empty lookup missing")
		}
		side.from.queueTask(t, tg, "queued-"+side.name)
		start := time.Now()
		select {
		case resp := <-got:
			if resp == nil || resp.StatusCode != http.StatusOK {
				t.Fatal("wait failed")
			}
			out := decodeJSONBody(t, resp)
			if out["changed"] != true || out["waited"] != true || len(out["tasks"].([]any)) != 0 {
				t.Fatal("expected a hint without delivery material")
			}
			t.Log("post-commit delay", time.Since(start))
		case <-time.After(2 * time.Second):
			t.Fatal("missed cross-instance commit")
		}
		tasks := decodeJSONBody(t, side.to.do(t, http.MethodGet, path, withBearer(tg.token)))["tasks"].([]any)
		if len(tasks) != 1 {
			t.Fatal("expected one pending delivery")
		}
	}
}

func TestInboxWakeBatchesStayScoped(t *testing.T) {
	for _, s := range inbox.TaskStates() {
		if strings.Contains(pendingWakeStates, "'"+s+"'") == inbox.IsTerminalTaskState(s) {
			t.Fatal("incorrect wake state", s)
		}
	}
	h := newTaskHarness(t)
	user := h.user(t, "batch@example.test")
	tg := h.enrolTarget(t, user, "batch", inbox.AutoAcceptAuto, true)
	h.queueTask(t, tg, "batch")
	keys := make([]inboxWakeKey, 1024)
	for i := range keys {
		keys[i] = inboxWakeKey{user, strconv.Itoa(i)}
	}
	keys[5] = inboxWakeKey{"other", tg.deviceID}
	keys[1023] = inboxWakeKey{user, tg.deviceID}
	active, err := h.store.pendingInboxKeys(t.Context(), keys)
	if err != nil || len(active) != 1 || active[0] != keys[1023] {
		t.Fatal("unexpected batch", err, len(active))
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := h.store.pendingInboxKeys(ctx, keys); err == nil {
		t.Fatal("ignored cancellation")
	}
}

type countingInboxProbe struct{ calls atomic.Int64 }

func (r *countingInboxProbe) pendingInboxKeys(context.Context, []inboxWakeKey) ([]inboxWakeKey, error) {
	r.calls.Add(1)
	return nil, nil
}
func TestInboxWakeRetiresWhenIdle(t *testing.T) {
	var hub inboxWakeHub
	reader := new(countingInboxProbe)
	for i := 0; i < 100; i++ {
		_, end := hub.subscribe(inboxWakeKey{"u", strconv.Itoa(i)})
		hub.watchShared(reader)
		end()
	}
	deadline := time.Now().Add(3 * time.Second)
	for {
		hub.mu.Lock()
		idle := !hub.probing && hub.count == 0 && len(hub.waiters) == 0
		hub.mu.Unlock()
		if idle {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("idle watcher leaked")
		}
		time.Sleep(time.Millisecond * 10)
	}
	if reader.calls.Load() != 0 {
		t.Fatal("probed an empty set")
	}
}

package account

import (
	"context"
	"github.com/relayium/relayium/internal/inbox"
	"net/http"
	"testing"
	"time"
)

func TestInboxWakeIsolationAndBounds(t *testing.T) {
	var h inboxWakeHub
	k := inboxWakeKey{"u", "d"}
	a, release := h.subscribe(k)
	b, finish := h.subscribe(k)
	if c, _ := h.subscribe(k); c != nil {
		t.Fatal("unbounded waiters")
	}
	h.notify(inboxWakeKey{"anonymous", "d"})
	h.notify(inboxWakeKey{"u", "other"})
	if len(a) != 0 || len(b) != 0 {
		t.Fatal("cross-device notification")
	}
	h.notify(k)
	h.notify(k)
	if len(a) != 1 || len(b) != 1 {
		t.Fatal("missed or duplicated hint")
	}
	if !awaitInboxChange(context.Background(), a, 1) {
		t.Fatal("lost early notification")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if awaitInboxChange(ctx, a, 1) {
		t.Fatal("wake on cancellation")
	}
	release()
	release()
	finish()
	if h.count != 0 || len(h.waiters) != 0 {
		t.Fatal("leak")
	}
}
func TestInboxWakeAfterCommit(t *testing.T) {
	h := newTaskHarness(t)
	u := h.user(t, "wake@example.test")
	tg := h.enrolTarget(t, u, "server", inbox.AutoAcceptAuto, true)
	path := "/api/devices/" + tg.deviceID + "/inbox/pending"
	body := decodeJSONBody(t, h.do(t, "GET", path, withBearer(tg.token)))
	if body["maxWaitSeconds"] == nil {
		t.Fatal("missing capability")
	}
	got := make(chan *http.Response, 1)
	go func() { got <- h.do(t, "GET", path+"?wait=4", withBearer(tg.token)) }()
	deadline := time.Now().Add(2 * time.Second)
	for {
		h.svc.inboxWake.mu.Lock()
		ready := h.svc.inboxWake.count == 1
		h.svc.inboxWake.mu.Unlock()
		if ready {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("no listener")
		}
		time.Sleep(time.Millisecond)
	}
	h.queueTask(t, tg, "queued")
	select {
	case resp := <-got:
		result := decodeJSONBody(t, resp)
		if result["waited"] == true && result["changed"] != true {
			t.Fatal("woke without a change")
		}
		if result["waited"] == true && len(result["tasks"].([]any)) != 0 {
			t.Fatal("wait leaked tasks")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("committed task didn't wake receiver")
	}
	tasks := decodeJSONBody(t, h.do(t, "GET", path, withBearer(tg.token)))["tasks"].([]any)
	if len(tasks) != 1 {
		t.Fatal("pending task lost")
	}
}

func TestInboxWakeTimeoutAndAuthority(t *testing.T) {
	h := newTaskHarness(t)
	u := h.user(t, "timeout@example.test")
	tg := h.enrolTarget(t, u, "server", inbox.AutoAcceptAuto, true)
	path := "/api/devices/" + tg.deviceID + "/inbox/pending?wait="
	if resp := h.do(t, "GET", path+"1", withBearer("not-a-device")); resp.StatusCode == 200 {
		t.Fatal("unauthorized watch")
	}
	out := decodeJSONBody(t, h.do(t, "GET", path+"13", withBearer(tg.token)))
	if out["waited"] != nil {
		t.Fatal("accepted excessive deadline")
	}
	start := time.Now()
	out = decodeJSONBody(t, h.do(t, "GET", path+"1", withBearer(tg.token)))
	if out["waited"] != true || out["changed"] != false || time.Since(start) < time.Second {
		t.Fatal("invalid deadline")
	}
}

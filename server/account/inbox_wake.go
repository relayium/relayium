package account

import (
	"context"
	"strings"
	"sync"
	"time"
)

const inboxWaitLimit = 12

// Process-local hints only. Never hold a store transaction or delivery keys
// while waiting. A shared-store probe covers commits from another instance.
type inboxWakeKey struct{ user, device string }
type inboxWakeHub struct {
	mu      sync.Mutex
	waiters map[inboxWakeKey]map[chan struct{}]struct{}
	count   int
	probing bool
}

func (h *inboxWakeHub) subscribe(key inboxWakeKey) (<-chan struct{}, func()) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.count >= 1024 || len(h.waiters[key]) >= 2 {
		return nil, func() {}
	}
	if h.waiters == nil {
		h.waiters = make(map[inboxWakeKey]map[chan struct{}]struct{})
	}
	if h.waiters[key] == nil {
		h.waiters[key] = make(map[chan struct{}]struct{})
	}
	ch := make(chan struct{}, 1)
	h.waiters[key][ch] = struct{}{}
	h.count++
	return ch, func() {
		h.mu.Lock()
		defer h.mu.Unlock()
		if _, ok := h.waiters[key][ch]; ok {
			delete(h.waiters[key], ch)
			h.count--
			if len(h.waiters[key]) == 0 {
				delete(h.waiters, key)
			}
		}
	}
}
func (h *inboxWakeHub) notify(key inboxWakeKey) {
	h.mu.Lock()
	defer h.mu.Unlock()
	for ch := range h.waiters[key] {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}
func awaitInboxChange(ctx context.Context, ch <-chan struct{}, seconds int) bool {
	timer := time.NewTimer(time.Duration(seconds) * time.Second)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return false
	case <-ch:
		return true
	}
}

// Local signals remain immediate. For stores shared by multiple processes,
// coalesce all sleeping devices into one bounded, read-only probe per tick.
// A missed hint or a busy store always falls back to the original deadline.
type inboxWakeReader interface {
	pendingInboxKeys(context.Context, []inboxWakeKey) ([]inboxWakeKey, error)
}

const inboxProbeInterval = 750 * time.Millisecond

func (h *inboxWakeHub) watchShared(reader inboxWakeReader) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if !h.probing && h.count > 0 {
		h.probing = true
		go h.probeShared(reader)
	}
}

func (h *inboxWakeHub) probeShared(reader inboxWakeReader) {
	for {
		time.Sleep(inboxProbeInterval)
		h.mu.Lock()
		// Decide whether to retire under the same lock as watchShared, so a
		// registration racing the last unsubscribe cannot miss the next tick.
		if h.count == 0 {
			h.probing = false
			h.mu.Unlock()
			return
		}
		keys := make([]inboxWakeKey, 0, len(h.waiters))
		for key := range h.waiters {
			keys = append(keys, key)
		}
		h.mu.Unlock()
		ctx, cancel := context.WithTimeout(context.Background(), inboxProbeInterval/2)
		pending, err := reader.pendingInboxKeys(ctx, keys)
		cancel()
		if err == nil {
			for _, key := range pending {
				h.notify(key)
			}
		}
	}
}

// Enumerate live states so idx_inbox_tasks_claim can skip saved history.
const pendingWakeStates = "('queued','notified','downloading','verifying','attention_required','failed_retryable')"

// Bound the number of SQL parameters independently of the waiter limit.
// No task data leaves SQLite. In particular a probe must never mark tasks
// notified or change their lease, authorization, or retry state.
func (s *SQLiteStore) pendingInboxKeys(ctx context.Context, keys []inboxWakeKey) ([]inboxWakeKey, error) {
	var pending []inboxWakeKey
	for len(keys) > 0 {
		n := min(len(keys), 128)
		args := make([]any, 0, 2*n)
		for _, k := range keys[:n] {
			args = append(args, k.user, k.device)
		}
		keys = keys[n:]
		rows, err := s.reader().QueryContext(ctx, `WITH watched(owner,device) AS (VALUES `+strings.Repeat("(?,?),", n-1)+`(?,?))
 SELECT owner,device FROM watched
 WHERE EXISTS (SELECT 1 FROM inbox_tasks
 WHERE target_device_id=watched.device AND user_id=watched.owner AND state IN `+pendingWakeStates+`)`, args...)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var k inboxWakeKey
			if err := rows.Scan(&k.user, &k.device); err != nil {
				rows.Close()
				return nil, err
			}
			pending = append(pending, k)
		}
		if err := rows.Close(); err != nil {
			return nil, err
		}
		if err := rows.Err(); err != nil {
			return nil, err
		}
	}
	return pending, nil
}

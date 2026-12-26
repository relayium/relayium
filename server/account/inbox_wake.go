package account

import (
	"context"
	"sync"
	"time"
)

const inboxWaitLimit = 12

// Process-local hints only. Never hold a store transaction or delivery keys
// while waiting. Other instances, restarts and missed signals use the deadline.
type inboxWakeKey struct{ user, device string }
type inboxWakeHub struct {
	mu      sync.Mutex
	waiters map[inboxWakeKey]map[chan struct{}]struct{}
	count   int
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

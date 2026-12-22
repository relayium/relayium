package account

import (
	"context"
	"errors"
	"github.com/relayium/relayium/authx"
	"net/http"
	"net/http/httptest"
	"testing"
)

type revokeUnavailable struct{ Store }

func (revokeUnavailable) RevokeSession(context.Context, string) error {
	return errors.New("unavailable")
}
func TestWebLogoutRetry(t *testing.T) {
	s, _ := newTestService(t)
	ctx := context.Background()
	_, u, _ := idleExpiryBearer(t, s, 1000)
	sess := Session{ID: authx.NewID(), UserID: u.ID, CreatedAt: s.now().Unix(), ExpiresAt: s.now().Unix() + 3600}
	if err := s.store.CreateSession(ctx, sess); err != nil {
		t.Fatal(err)
	}
	store := s.store
	send := func(owner string, want int) {
		req := httptest.NewRequest("POST", "/api/auth/logout", nil)
		req.AddCookie(&http.Cookie{Name: sessionCookie, Value: sess.ID})
		req.Header.Set("X-Relayium-Logout-Owner", owner)
		w := httptest.NewRecorder()
		s.Routes().ServeHTTP(w, req)
		if w.Code != want || (len(w.Result().Cookies()) > 0) != (want == 200) {
			t.Fatalf("HTTP %d, expected %d and cookie cleared only on success", w.Code, want)
		}
		if _, ok, err := store.GetSession(ctx, sess.ID); err != nil || ok != (want != 200) {
			t.Fatal("unexpected session state")
		}
	}
	send("another-user", 409)
	s.store = revokeUnavailable{store}
	send(u.ID, 500)
	s.store = store
	send(u.ID, 200)
	send(u.ID, 200)
}

package account

import (
	"context"
	"io"
	"net/http"
	"testing"
)

func TestRangeRequiresOnlyBytesThatWillBeServed(t *testing.T) {
	for _, allow := range []int64{5, 6, 10} {
		ts, s, store, mail := newFileServer(t)
		cookie := loginCookie(t, ts, mail, "rangeaudit@example.com")
		ctx := context.Background()
		u, _ := store.UpsertUserByEmail(ctx, "rangeaudit@example.com", "")
		setUserPlanWith(t, store, u.ID, 1<<30, 1<<30, 3*86400)
		resp := postUpload(t, ts, cookie, "?ttl=0", uploadBody([]byte("m"), []byte("0123456789")))
		var up struct{ ID string }
		decodeJSON(t, resp, &up)
		used, err := s.currentMonthTraffic(ctx, u.ID)
		if err != nil {
			t.Fatal(err)
		}
		setUserPlanWith(t, store, u.ID, 1<<30, used+allow, 3*86400)
		left, unlimited, err := s.remainingTraffic(ctx, u.ID)
		if err != nil || unlimited || left != allow {
			t.Fatalf("fixture mismatch %d %v %v", left, unlimited, err)
		}
		req, _ := http.NewRequest("GET", ts.URL+"/api/files/"+up.ID+"/blob", nil)
		req.Header.Set("Range", "bytes=4-")
		br, err := ts.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		buf, _ := io.ReadAll(br.Body)
		br.Body.Close()
		t.Logf("object=10 tail=6 remaining=%d status=%d tail_match=%t", left, br.StatusCode, string(buf) == "456789")
		if allow < 6 {
			if br.StatusCode != http.StatusTooManyRequests {
				t.Fatalf("over-budget range admitted: %d", br.StatusCode)
			}
		} else if br.StatusCode != 206 || string(buf) != "456789" {
			t.Errorf("tail did not fit")
		}
	}
}

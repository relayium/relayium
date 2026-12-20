package placement

import (
	"context"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

func TestPlanAuthority(t *testing.T) {
	dir, err := os.MkdirTemp("", "p1-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socket := func(name string, status int, response string) string {
		path := filepath.Join(dir, name)
		l, err := net.Listen("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path != "/v1/keys/repair_manifest" || r.Method != "GET" {
				t.Error("wrong route")
			}
			w.WriteHeader(status)
			w.Write([]byte(response))
		})}
		t.Cleanup(func() { srv.Close() })
		go srv.Serve(l)
		return path
	}
	good := socket("ok", 200, `{"value":"eA==","revision":"34"}`)
	bad := socket("down", 503, "")
	payload, rev, err := ReadPlan(context.Background(), []string{bad, good})
	if err != nil || rev != 34 || string(payload) != "x" {
		t.Fatal(rev, err)
	}
	for _, first := range []string{socket("absent", 404, ""), socket("malformed", 200, "{}"), socket("denied", 403, "")} {
		if _, _, err := ReadPlan(context.Background(), []string{first, good}); err == nil {
			t.Fatal("bypassed refusal")
		}
	}
}

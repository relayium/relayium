package account

import (
	"encoding/json"
	"net/http"
	"net/url"
	"strconv"
)

const auditCollectionPolicy = "collection.policy"

func parseCollectPolicy(form url.Values) (collectPolicy, error) {
	p := collectPolicy{Enabled: form.Get("enabled") == "1"}
	for name, dst := range map[string]*int64{"links": &p.Links, "files": &p.Files, "submissions": &p.Submissions, "bytes": &p.Bytes, "hours": &p.Hours, "createsDay": &p.CreatesDay, "submissionsDay": &p.SubmissionsDay, "bytesDay": &p.BytesDay, "concurrent": &p.Concurrent} {
		n, err := strconv.ParseInt(form.Get(name), 10, 64)
		if err != nil {
			return p, err
		}
		*dst = n
	}
	if !p.valid() {
		return p, errCollectUnavailable
	}
	return p, nil
}
func collectImage(p collectPolicy) map[string]any {
	return map[string]any{"enabled": p.Enabled, "links": p.Links, "files": p.Files, "submissions": p.Submissions, "bytes": p.Bytes, "hours": p.Hours, "createsDay": p.CreatesDay, "submissionsDay": p.SubmissionsDay, "bytesDay": p.BytesDay, "concurrent": p.Concurrent}
}
func (s *Service) adminCollectionPolicy(w http.ResponseWriter, r *http.Request) {
	p, err := parseCollectPolicy(r.PostForm)
	tier := r.PostForm.Get("tier")
	if _, ok := collectDefaults[tier]; !ok || err != nil || s.collectDB() == nil {
		collectFail(w, 400)
		return
	}
	b, err := json.Marshal(p)
	if err != nil {
		collectFail(w, 500)
		return
	}
	_, err = s.collectDB().ExecContext(r.Context(), `INSERT INTO collection_policy(tier,config) VALUES(?,?) ON CONFLICT(tier) DO UPDATE SET config=excluded.config`, tier, string(b))
	if err != nil {
		collectFail(w, 500)
		return
	}
	http.Redirect(w, r, s.AdminPath()+"/fleet#collection", http.StatusFound)
}

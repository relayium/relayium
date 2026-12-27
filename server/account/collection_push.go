package account

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"database/sql"
	"encoding/base64"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/relayium/relayium/authx"
	"github.com/relayium/relayium/httpx"
)

// An endpoint is a sensitive push capability. It is bound to one browser
// session, never returned by GET and never logged. No payload is transmitted.
const collectionPushSchema = `
CREATE TABLE IF NOT EXISTS collection_quiet(
 session TEXT PRIMARY KEY REFERENCES collection_push(session) ON DELETE CASCADE,
 start INTEGER NOT NULL, stop INTEGER NOT NULL, zone TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS collection_push(
 session TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
 owner TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 endpoint TEXT NOT NULL UNIQUE, sent INTEGER NOT NULL, due INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS collection_push_owner ON collection_push(owner);
`

func (s *Service) collectionPushKey() (*ecdsa.PrivateKey, string) {
	encoded := s.cfg.CollectionVAPID
	if encoded == "" || !strings.HasPrefix(s.cfg.BaseURL, "https://") {
		return nil, ""
	}
	b, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return nil, ""
	}
	key, err := ecdsa.ParseRawPrivateKey(elliptic.P256(), b)
	if err != nil {
		return nil, ""
	}
	raw, err := key.PublicKey.Bytes()
	if err != nil {
		return nil, ""
	}
	return key, base64.RawURLEncoding.EncodeToString(raw)
}

// Web Push only needs the subscription endpoint for a zero-length ping.
// Accept only known vendor endpoint shapes. There is no custom host fallback.
func pushAudience(endpoint string) string {
	u, err := url.Parse(endpoint)
	if err != nil || len(endpoint) > 2048 || u.Scheme != "https" || u.User != nil || u.Host != u.Hostname() ||
		u.Fragment != "" || u.RawQuery != "" || u.ForceQuery || u.RawPath != "" || strings.Contains(u.Path, "..") {
		return ""
	}
	var prefix string
	switch u.Host {
	case "fcm.googleapis.com":
		prefix = "/fcm/send/"
	case "updates.push.services.mozilla.com":
		prefix = "/wpush/v2/"
	case "web.push.apple.com":
		prefix = "/"
	default:
		return ""
	}
	token, ok := strings.CutPrefix(u.Path, prefix)
	if !ok || len(token) < 16 {
		return ""
	}
	for _, c := range token {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || strings.ContainsRune("-_:.=", c)) {
			return ""
		}
	}
	return "https://" + u.Host
}

type quietPeriod struct {
	Start int    `json:"start"`
	Stop  int    `json:"stop"`
	Zone  string `json:"zone"`
}

func (p quietPeriod) valid() bool {
	if p.Start < 0 || p.Stop < 0 || p.Stop >= 1440 || p.Start >= 1440 || p.Zone == "" || p.Zone == "Local" || len(p.Zone) > 64 {
		return false
	}
	_, err := time.LoadLocation(p.Zone)
	return err == nil
}
func (p quietPeriod) until(now int64) int64 {
	loc, err := time.LoadLocation(p.Zone)
	if err != nil {
		return now
	}
	t := time.Unix(now, 0).In(loc)
	minute := t.Hour()*60 + t.Minute()
	if p.Start == p.Stop || (p.Start < p.Stop && (minute < p.Start || minute >= p.Stop)) || (p.Start > p.Stop && minute >= p.Stop && minute < p.Start) {
		return now
	}
	// Recheck hourly across daylight-saving transitions. The queued version
	// is untouched, so arrivals during the quiet window coalesce.
	return now + int64(min(60, (p.Stop-minute+1440)%1440)*60-t.Second())
}

func (s *Service) collectionPush(w http.ResponseWriter, r *http.Request, u User) {
	cookie, err := r.Cookie(sessionCookie)
	if err != nil {
		collectFail(w, 403)
		return
	}
	session, db, ctx := authx.HashToken(cookie.Value), s.collectDB(), r.Context()
	_, key := s.collectionPushKey()
	switch r.Method {
	case "GET":
		var active bool
		if err = db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM collection_push WHERE session=? AND owner=?)", session, u.ID).Scan(&active); err != nil {
			collectFail(w, 503)
			return
		}
		httpx.WriteJSON(w, 200, map[string]any{"key": key, "active": active})
	case "DELETE":
		if _, err = db.ExecContext(ctx, "DELETE FROM collection_push WHERE session=? AND owner=?", session, u.ID); err != nil {
			collectFail(w, 503)
			return
		}
		w.WriteHeader(204)
	case "PUT":
		if key == "" {
			collectFail(w, 503)
			return
		}
		var in struct {
			Endpoint, Owner string
			Quiet           *quietPeriod
		}
		r.Body = http.MaxBytesReader(w, r.Body, 4096)
		if httpx.DecodeStrictJSONBody(w, r, &in) != nil || in.Owner != u.ID || pushAudience(in.Endpoint) == "" {
			collectFail(w, 400)
			return
		}
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			collectFail(w, 503)
			return
		}
		defer tx.Rollback()
		if _, err = tx.ExecContext(ctx, "DELETE FROM collection_push WHERE endpoint=? OR session=?", in.Endpoint, session); err != nil {
			collectFail(w, 503)
			return
		}
		result, err := tx.ExecContext(ctx, `INSERT INTO collection_push(session,owner,endpoint,sent)
 SELECT id,user_id,?,coalesce((SELECT version FROM collection_events WHERE owner=?),0)
 FROM sessions WHERE id=? AND user_id=? AND revoked=0 AND expires_at>? AND
 (SELECT count(*) FROM collection_push WHERE owner=?)<10`, in.Endpoint, u.ID, session, u.ID, s.now().Unix(), u.ID)
		if err != nil {
			collectFail(w, 503)
			return
		}
		if n, _ := result.RowsAffected(); n != 1 {
			collectFail(w, 429)
			return
		}
		if in.Quiet != nil && in.Quiet.Start != in.Quiet.Stop {
			hours := in.Quiet
			if !hours.valid() {
				collectFail(w, 400)
				return
			}
			if _, err = tx.ExecContext(ctx, "INSERT INTO collection_quiet(session,start,stop,zone) VALUES(?,?,?,?)", session, hours.Start, hours.Stop, hours.Zone); err != nil {
				collectFail(w, 503)
				return
			}
		}
		if tx.Commit() != nil {
			collectFail(w, 503)
			return
		}
		w.WriteHeader(204)
	}
}

func (s *Service) wakeCollectionPush() {
	if s.cfg.CollectionVAPID == "" || !s.collectionPushBusy.TryLock() {
		return
	}
	go func() {
		defer s.collectionPushBusy.Unlock()
		ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
		defer cancel()
		transport := &http.Transport{DialContext: guardedDialContext(false), DisableKeepAlives: true}
		client := &http.Client{Transport: transport, Timeout: 8 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
		for range 32 {
			if !s.deliverCollectionPush(ctx, client) {
				break
			}
		}
	}()
}

func (s *Service) deliverCollectionPush(ctx context.Context, c *http.Client) bool {
	key, pub := s.collectionPushKey()
	if key == nil {
		return false
	}
	db, now := s.collectDB(), s.now().Unix()
	var session, endpoint string
	var version int64
	err := db.QueryRowContext(ctx, `UPDATE collection_push SET due=? WHERE session=(
 SELECT p.session FROM collection_push p JOIN sessions s ON p.session=s.id AND s.user_id=p.owner
 JOIN users u ON p.owner=u.id JOIN collection_events e ON p.owner=e.owner
 WHERE p.due<=? AND p.sent<e.version AND u.deleted_at=0 AND s.revoked=0 AND s.expires_at>?
 ORDER BY p.due LIMIT 1)
 RETURNING session,endpoint,(SELECT version FROM collection_events e WHERE e.owner=collection_push.owner)`, now+120, now, now).Scan(&session, &endpoint, &version)
	if err != nil {
		return false
	}
	var hours quietPeriod
	err = db.QueryRowContext(ctx, "SELECT start,stop,zone FROM collection_quiet WHERE session=?", session).Scan(&hours.Start, &hours.Stop, &hours.Zone)
	if err != nil && err != sql.ErrNoRows {
		return false
	}
	if err == nil {
		if until := hours.until(now); until > now {
			_, err = db.ExecContext(ctx, "UPDATE collection_push SET due=? WHERE session=? AND endpoint=? AND due=?", until, session, endpoint, now+120)
			return err == nil
		}
	}
	audience := pushAudience(endpoint)
	if audience == "" {
		return false
	}
	token, err := jwt.NewWithClaims(jwt.SigningMethodES256, jwt.MapClaims{"aud": audience, "exp": now + 3600, "sub": s.cfg.BaseURL}).SignedString(key)
	if err != nil {
		return false
	}
	req, err := http.NewRequestWithContext(ctx, "POST", endpoint, http.NoBody)
	if err != nil {
		return false
	}
	req.Header.Set("Authorization", "vapid t="+token+", k="+pub)
	req.Header.Set("TTL", "900")
	req.Header.Set("Topic", "collection")
	response, err := c.Do(req)
	if err != nil {
		return true
	}
	response.Body.Close()
	switch {
	case response.StatusCode == 404 || response.StatusCode == 410:
		_, _ = db.ExecContext(ctx, "DELETE FROM collection_push WHERE session=? AND endpoint=? AND due=?", session, endpoint, now+120)
	case response.StatusCode >= 200 && response.StatusCode < 300:
		_, _ = db.ExecContext(ctx, "UPDATE collection_push SET sent=?,due=? WHERE session=? AND endpoint=? AND due=?", version, now+15, session, endpoint, now+120)
	}
	return true
}

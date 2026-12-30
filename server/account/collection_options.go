package account

import (
	"context"
	"database/sql"
	"encoding/base64"
	"errors"
	"html"
	"net/http"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/relayium/relayium/httpx"
)

// All tables are additive for previous clients. History has no names, addresses
// or content keys, and isn't used for admission, billing or retention decisions.
const collectionOptionsSchema = `
CREATE TABLE IF NOT EXISTS collection_events(
 owner TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
 version INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS collection_profiles(
 owner TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
 brand TEXT NOT NULL DEFAULT '', welcome TEXT NOT NULL DEFAULT '', theme TEXT NOT NULL DEFAULT '',
 email INTEGER NOT NULL DEFAULT 0, pending INTEGER NOT NULL DEFAULT 0, next_mail INTEGER NOT NULL DEFAULT 0,
 sync_id TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS collection_mail_due ON collection_profiles(next_mail) WHERE pending=1;
CREATE TABLE IF NOT EXISTS collection_copies(
 link TEXT PRIMARY KEY REFERENCES collections(id) ON DELETE CASCADE, ciphertext TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS collection_daily(
 owner TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, day INTEGER NOT NULL,
 batches INTEGER NOT NULL, files INTEGER NOT NULL, bytes INTEGER NOT NULL,
 PRIMARY KEY(owner,day)
);
CREATE INDEX IF NOT EXISTS collection_daily_expiry ON collection_daily(day);
`

type collectionStyle struct {
	Brand   string `json:"brand"`
	Welcome string `json:"welcome"`
	Theme   string `json:"theme"`
}

type collectionProfile struct {
	Copies int `json:"copies"`
	collectionStyle
	Email         bool   `json:"email"`
	MailAvailable bool   `json:"mailAvailable"`
	SyncID        string `json:"syncId"`
}

func (s *Service) collectionProfileFor(ctx context.Context, owner string) (p collectionProfile, err error) {
	return readCollectionProfile(ctx, s.collectDB(), owner)
}

func readCollectionProfile(ctx context.Context, q collectQuery, owner string) (p collectionProfile, err error) {
	err = q.QueryRowContext(ctx, `SELECT brand,welcome,theme,email,sync_id FROM collection_profiles WHERE owner=?`, owner).Scan(&p.Brand, &p.Welcome, &p.Theme, &p.Email, &p.SyncID)
	if errors.Is(err, sql.ErrNoRows) {
		err = nil
	}
	return
}

func (s *Service) canMailCollection(u User) bool {
	_, ok := s.mailer.(collectionMailer)
	return ok && u.EmailVerified && u.Email != "" && u.DeletedAt == 0 && s.cfg.BaseURL != ""
}

func validCollectionText(v string, limit int) bool {
	return utf8.RuneCountInString(v) <= limit && strings.IndexFunc(v, func(r rune) bool {
		return (unicode.IsControl(r) && r != '\n') || unicode.Is(unicode.Cf, r)
	}) < 0
}

func (s *Service) updateCollectionProfile(w http.ResponseWriter, r *http.Request, u User) {
	var in struct {
		Owner string `json:"owner"`
		collectionStyle
		Email *bool `json:"email"`
	}
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil || in.Owner != u.ID || !validCollectionText(in.Brand, 40) || strings.Contains(in.Brand, "\n") || !validCollectionText(in.Welcome, 240) ||
		(in.Theme != "" && in.Theme != "ocean" && in.Theme != "forest" && in.Theme != "sunset") {
		collectFail(w, 400)
		return
	}
	// An old appearance form must never silently reverse an opt-out in another tab.
	if in.Email != nil {
		if *in.Email && !s.canMailCollection(u) {
			collectFail(w, 409)
			return
		}
		res, err := s.collectDB().ExecContext(r.Context(), `INSERT INTO collection_profiles(owner,email)
 SELECT ?,? WHERE EXISTS(SELECT 1 FROM users WHERE id=? AND deleted_at=0 AND (?=0 OR email_verified=1))
 ON CONFLICT(owner) DO UPDATE SET email=excluded.email,
 pending=CASE WHEN excluded.email=0 THEN 0 ELSE collection_profiles.pending END`, u.ID, *in.Email, u.ID, *in.Email)
		collectionChanged(w, res, err)
		return
	}
	res, err := s.collectDB().ExecContext(r.Context(), `INSERT INTO collection_profiles(owner,brand,welcome,theme)
 SELECT ?,?,?,? WHERE EXISTS(SELECT 1 FROM users WHERE id=? AND deleted_at=0)
 ON CONFLICT(owner) DO UPDATE SET brand=excluded.brand,welcome=excluded.welcome,theme=excluded.theme`,
		u.ID, strings.TrimSpace(in.Brand), strings.TrimSpace(in.Welcome), in.Theme, u.ID)
	collectionChanged(w, res, err)
}

func collectionChanged(w http.ResponseWriter, res sql.Result, err error) {
	if err != nil {
		collectFail(w, 503)
		return
	}
	n, err := res.RowsAffected()
	if err != nil || n != 1 {
		collectFail(w, 409)
		return
	}
	w.WriteHeader(204)
}

// syncId is a commitment to a random, client-held sync code. Its value is
// public to the owner. Only encrypted, per-address immutable copies are stored.
func (s *Service) collectionSync(w http.ResponseWriter, r *http.Request, u User) {
	var in struct {
		Owner      string `json:"owner"`
		Mode       string `json:"mode"`
		SyncID     string `json:"syncId"`
		Link       string `json:"link"`
		Ciphertext string `json:"ciphertext"`
	}
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil || in.Owner != u.ID || !validCollectHex(in.SyncID, 64) {
		collectFail(w, 400)
		return
	}
	ctx, db := r.Context(), s.collectDB()
	switch in.Mode {
	case "enable":
		res, err := db.ExecContext(ctx, `INSERT INTO collection_profiles(owner,sync_id)
 SELECT ?,? WHERE EXISTS(SELECT 1 FROM users WHERE id=? AND deleted_at=0)
 ON CONFLICT(owner) DO UPDATE SET sync_id=excluded.sync_id WHERE sync_id=''`, u.ID, in.SyncID, u.ID)
		collectionChanged(w, res, err)
	case "put":
		b, err := base64.RawURLEncoding.Strict().DecodeString(in.Ciphertext)
		if !validCollectHex(in.Link, 32) || err != nil || len(b) < 60 || len(b) > 512 || base64.RawURLEncoding.EncodeToString(b) != in.Ciphertext {
			collectFail(w, 400)
			return
		}
		res, err := db.ExecContext(ctx, `INSERT INTO collection_copies(link,ciphertext)
 SELECT c.id,? FROM collections c JOIN collection_profiles p ON p.owner=c.owner
 WHERE c.owner=? AND c.id=? AND p.sync_id=? AND c.id NOT IN (SELECT link FROM collection_retired) ON CONFLICT(link) DO NOTHING`, in.Ciphertext, u.ID, in.Link, in.SyncID)
		collectionChanged(w, res, err)
	case "disable":
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			collectFail(w, 503)
			return
		}
		defer tx.Rollback()
		res, err := tx.ExecContext(ctx, `UPDATE collection_profiles SET sync_id='' WHERE owner=? AND sync_id=?`, u.ID, in.SyncID)
		if err != nil {
			collectFail(w, 503)
			return
		}
		if n, err := res.RowsAffected(); err != nil || n != 1 {
			collectFail(w, 409)
			return
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM collection_copies WHERE link IN (SELECT id FROM collections WHERE owner=?)`, u.ID); err != nil || tx.Commit() != nil {
			collectFail(w, 503)
			return
		}
		w.WriteHeader(204)
	default:
		collectFail(w, 400)
	}
}

func (s *Service) collectionCopies(w http.ResponseWriter, r *http.Request, u User) {
	args := []any{u.ID, r.URL.Query().Get("generation")}
	var filter string
	if ids, ok := r.URL.Query()["link"]; ok {
		if len(ids) > 64 {
			collectFail(w, 400)
			return
		}
		for _, id := range ids {
			if !validCollectHex(id, 32) {
				collectFail(w, 400)
				return
			}
			args = append(args, id)
		}
		filter = " AND b.link IN (" + strings.Repeat("?,", len(ids)-1) + "?)"
	}
	rows, err := s.collectDB().QueryContext(r.Context(), `SELECT b.link,b.ciphertext FROM collection_copies b
 JOIN collections c ON c.id=b.link JOIN collection_profiles p ON c.owner=p.owner
 WHERE c.owner=? AND p.sync_id=? AND p.sync_id<>'' AND c.id NOT IN (SELECT link FROM collection_retired)`+filter, args...)
	if err != nil {
		collectFail(w, 503)
		return
	}
	defer rows.Close()
	result := map[string]string{}
	for rows.Next() {
		var id, box string
		if rows.Scan(&id, &box) != nil {
			collectFail(w, 503)
			return
		}
		result[id] = box
	}
	if rows.Err() != nil {
		collectFail(w, 503)
		return
	}
	httpx.WriteJSON(w, 200, result)
}

type collectionDay struct {
	Day     int64 `json:"day"`
	Batches int64 `json:"batches"`
	Files   int64 `json:"files"`
	Bytes   int64 `json:"bytes"`
}

func (s *Service) collectionHistory(w http.ResponseWriter, r *http.Request, u User) {
	now := s.now().Unix()
	rows, err := s.collectDB().QueryContext(r.Context(), `SELECT day,batches,files,bytes FROM collection_daily WHERE owner=? AND day>=? ORDER BY day DESC`, u.ID, now/dayWindow-29)
	if err != nil {
		collectFail(w, 503)
		return
	}
	defer rows.Close()
	days := []collectionDay{}
	for rows.Next() {
		var d collectionDay
		if rows.Scan(&d.Day, &d.Batches, &d.Files, &d.Bytes) != nil {
			collectFail(w, 503)
			return
		}
		days = append(days, d)
	}
	if rows.Err() != nil {
		collectFail(w, 503)
		return
	}
	httpx.WriteJSON(w, 200, days)
}

// A minimal optional summary for native account views. No invitation, title,
// encrypted secrets or links are exposed by the usage endpoint.
func (s *Service) collectionSummary(ctx context.Context, owner string, now int64) map[string]int64 {
	db := s.collectDB()
	if db == nil {
		return nil
	}
	var batches, files, size, expiry int64
	err := db.QueryRowContext(ctx, `SELECT count(*),coalesce(sum(e.files),0),coalesce(sum(e.plain),0),coalesce(min(f.expires_at),0)
 FROM collection_entries e JOIN collections c ON c.id=e.link JOIN stored_files f ON f.id=e.file_id
 WHERE c.owner=? AND c.id NOT IN (SELECT link FROM collection_retired) AND f.user_id=c.owner AND f.purpose=? AND e.committed>0 AND f.expires_at>? AND e.file_expires>?`, owner, collectionPurpose, now, now).Scan(&batches, &files, &size, &expiry)
	if err != nil {
		return nil
	}
	return map[string]int64{"batches": batches, "files": files, "bytes": size, "nextExpiry": expiry}
}

func recordCollectionDay(ctx context.Context, tx *sql.Tx, owner string, e collectEntry, now int64) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO collection_daily(owner,day,batches,files,bytes) VALUES(?,?,1,?,?)
 ON CONFLICT(owner,day) DO UPDATE SET batches=batches+1,files=files+excluded.files,bytes=bytes+excluded.bytes`, owner, now/dayWindow, e.Files, e.Plain)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO collection_events(owner,version) VALUES(?,1)
 ON CONFLICT(owner) DO UPDATE SET version=version+1`, owner)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `UPDATE collection_profiles SET pending=1 WHERE owner=? AND email=1`, owner)
	return err
}

type collectionMailer interface{ SendCollectionNotice(string, string) error }

func (m *SMTPMailer) SendCollectionNotice(address, link string) error {
	const subject = "Relayium · New file submission"
	const message = "New files are waiting for your review. Only open files you trust. Manage email alerts on the collection page."
	return m.sendCollection(address, subject, message+"\n"+link, "<p>"+message+`</p><p><a href="`+html.EscapeString(link)+`">Review submissions</a></p>`)
}

// One worker per service. Do not hold a SQL transaction or block uploads and
// cleanup on SMTP. The persistent claim also coalesces notices across servers.
func (s *Service) wakeCollectionMail() {
	m, ok := s.mailer.(collectionMailer)
	if !ok || s.cfg.BaseURL == "" || !s.collectionMailBusy.TryLock() {
		return
	}
	go func() {
		defer s.collectionMailBusy.Unlock()
		ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
		defer cancel()
		for range 16 {
			if !s.deliverCollectionMail(ctx, m) {
				return
			}
		}
	}()
}

func (s *Service) deliverCollectionMail(ctx context.Context, m collectionMailer) bool {
	db, now := s.collectDB(), s.now().Unix()
	var owner, address string
	var version int64
	claim := now + 900
	err := db.QueryRowContext(ctx, `UPDATE collection_profiles SET next_mail=? WHERE owner=(
 SELECT owner FROM collection_profiles WHERE pending=1 AND next_mail<=? AND email=1 ORDER BY next_mail,owner LIMIT 1)
 AND pending=1 AND email=1 AND next_mail<=? RETURNING owner,coalesce((SELECT version FROM collection_events e WHERE e.owner=collection_profiles.owner),0)`, claim, now, now).Scan(&owner, &version)
	if err != nil {
		return false
	}
	err = db.QueryRowContext(ctx, `SELECT u.email FROM users u JOIN collection_profiles p ON p.owner=u.id
 WHERE u.id=? AND u.deleted_at=0 AND u.email_verified=1 AND p.email=1 AND p.pending=1 AND p.next_mail=? AND EXISTS(
 SELECT 1 FROM collections c JOIN collection_entries e ON c.id=e.link JOIN stored_files f ON f.id=e.file_id
 WHERE c.owner=u.id AND c.id NOT IN (SELECT link FROM collection_retired) AND f.user_id=u.id AND f.expires_at>? AND e.committed>0)`, owner, claim, now).Scan(&address)
	// A crash, temporary DB failure or SMTP timeout leaves pending set. The
	// claim expires at the normal digest boundary. A submission arriving
	// during SMTP advances version and cannot be erased by this worker.
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return true
	}
	if err == nil && (ctx.Err() != nil || m.SendCollectionNotice(address, strings.TrimRight(s.cfg.BaseURL, "/")+"/collect") != nil) {
		return true
	}
	ack, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_, _ = db.ExecContext(ack, `UPDATE collection_profiles SET pending=0 WHERE owner=? AND email=1 AND next_mail=? AND
 coalesce((SELECT version FROM collection_events WHERE owner=?),0)=?`, owner, claim, owner, version)
	return true
}

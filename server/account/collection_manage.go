package account

import (
	"context"
	"database/sql"
	"errors"
	"github.com/relayium/relayium/httpx"
	"golang.org/x/crypto/bcrypt"
	"net/http"
	"strings"
)

const collectionManagementSchema = `
CREATE TABLE IF NOT EXISTS collection_forms(link TEXT PRIMARY KEY REFERENCES collections(id) ON DELETE CASCADE,settings TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS collection_references(upload TEXT PRIMARY KEY REFERENCES collection_entries(upload_id) ON DELETE CASCADE,ref TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS collect_ref ON collection_references(ref);
CREATE TABLE IF NOT EXISTS collection_ref_migration(id INTEGER PRIMARY KEY, cursor TEXT NOT NULL, done INTEGER NOT NULL);
INSERT OR IGNORE INTO collection_ref_migration VALUES(1,'',0);
CREATE TABLE IF NOT EXISTS collection_denials(link TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS collect_denied ON collection_denials(link,at);
CREATE INDEX IF NOT EXISTS collect_denial_expiry ON collection_denials(at);
CREATE TABLE IF NOT EXISTS collection_controls(
 link TEXT PRIMARY KEY REFERENCES collections(id) ON DELETE CASCADE,
 opens INTEGER NOT NULL DEFAULT 0, starts INTEGER NOT NULL DEFAULT 0,
 finishes INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
 last_denial INTEGER NOT NULL DEFAULT 0, frozen INTEGER NOT NULL DEFAULT 0,
 rate INTEGER NOT NULL DEFAULT 0, changes INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS collection_marks(
 upload TEXT PRIMARY KEY REFERENCES collection_entries(upload_id) ON DELETE CASCADE,
 status TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS collection_rate_window(
 link TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
 started INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS collection_rate_budget ON collection_rate_window(link,started);
`

type collectionControls struct {
	Recent     int64 `json:"recent"`
	Opens      int64 `json:"opens"`
	Starts     int64 `json:"starts"`
	Finishes   int64 `json:"finishes"`
	Failures   int64 `json:"failures"`
	LastDenial int64 `json:"lastDenial"`
	Frozen     int64 `json:"frozen"`
	Rate       int64 `json:"rate"`
	Changes    int64 `json:"changes"`
}

func enrichCollectionControls(ctx context.Context, db collectReader, owner string, links []collectLink) error {
	rows, err := db.QueryContext(ctx, `SELECT link,opens,starts,finishes,failures,last_denial,frozen,rate,changes
 FROM collection_controls WHERE link IN (SELECT id FROM collections WHERE owner=?)`, owner)
	if err != nil {
		return err
	}
	defer rows.Close()
	index := make(map[string]*collectionControls, len(links))
	for i := range links {
		index[links[i].ID] = &links[i].Controls
	}
	for rows.Next() {
		var id string
		var c collectionControls
		if err = rows.Scan(&id, &c.Opens, &c.Starts, &c.Finishes, &c.Failures, &c.LastDenial, &c.Frozen, &c.Rate, &c.Changes); err != nil {
			return err
		}
		if target := index[id]; target != nil {
			*target = c
		}
	}
	return rows.Err()
}

// A link may lower its own burst allowance, never raise the process or
// plan limits. Check inside the same transaction as admission.
func recordCollectionStart(ctx context.Context, tx *sql.Tx, link string, now int64) error {
	if _, err := tx.ExecContext(ctx, "DELETE FROM collection_rate_window WHERE link=? AND started<=?", link, now-60); err != nil {
		return err
	}
	res, err := tx.ExecContext(ctx, `INSERT INTO collection_controls(link,starts) VALUES(?,1)
 ON CONFLICT(link) DO UPDATE SET starts=starts+1 WHERE frozen<=?
 AND (rate=0 OR (SELECT count(*) FROM collection_rate_window WHERE link=? AND started>?)<rate)`, link, now, link, now-60)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n != 1 {
		return errCollectFull
	}
	_, err = tx.ExecContext(ctx, "INSERT INTO collection_rate_window(link,started) VALUES(?,?)", link, now)
	return err
}

func (s *Service) editCollection(w http.ResponseWriter, r *http.Request, u User) {
	var in struct {
		Title, Description string
		Password           *string
		EmailAlias         *bool
		AliasFor           string
		Expires            *int64
		Rate               int64
		FreezeMinutes      *int64
		Revision           int64
		Form               *collectionForm
	}
	r.Body = http.MaxBytesReader(w, r.Body, 8192)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil {
		collectFail(w, 400)
		return
	}
	in.Title, in.Description = strings.TrimSpace(in.Title), strings.TrimSpace(in.Description)
	if in.Title == "" || !validCollectionText(in.Title, 80) || strings.Contains(in.Title, "\n") || !validCollectionText(in.Description, 500) || in.Rate < 0 || in.Rate > 30 ||
		(in.FreezeMinutes != nil && (*in.FreezeMinutes < 0 || *in.FreezeMinutes > 1440)) {
		collectFail(w, 400)
		return
	}
	ctx, db, now := r.Context(), s.collectDB(), s.now().Unix()
	l, err := readCollectLink(db.QueryRowContext(ctx, "SELECT "+collectFields+" FROM collections WHERE owner=? AND id=?", u.ID, r.PathValue("link")))
	if err != nil || l.State == "closed" || l.Expires <= now {
		collectFail(w, 404)
		return
	}
	if in.Revision != l.Revision {
		collectFail(w, 409)
		return
	}
	if in.EmailAlias != nil || in.AliasFor != "" {
		collectFail(w, 400)
		return
	}
	if l.Fixed && ((in.Password != nil && !l.Personal) || in.Expires != nil) {
		collectFail(w, 400)
		return
	}
	if in.Expires != nil && *in.Expires != l.Expires {
		_, p, err := s.collectPolicyFor(ctx, u.ID)
		original, oldErr := collectionPolicy(ctx, db, l.Tier)
		if err != nil || oldErr != nil || !p.Enabled || *in.Expires <= now || *in.Expires > l.Created+min(original.Hours, p.Hours)*3600 {
			collectFail(w, 400)
			return
		}
		l.Expires = *in.Expires
	}
	if in.Form != nil && !in.Form.valid(l.Expires) {
		collectFail(w, 400)
		return
	}
	if in.Form == nil && in.Expires != nil {
		old, e := readCollectForm(ctx, db, l.ID)
		if e != nil || !old.valid(l.Expires) {
			collectFail(w, 400)
			return
		}
	}
	if in.Password != nil {
		pw := *in.Password
		if (l.Personal && !validPersonalPassword(pw)) || (pw != "" && (len(pw) < 6 || len(pw) > 72)) {
			collectFail(w, 400)
			return
		}
		if !s.collectAttempts.take("reset/"+u.ID, 12, 60, now) {
			collectFail(w, 429)
			return
		}
		if l.Personal {
			if bcrypt.CompareHashAndPassword([]byte(l.PasswordHash), []byte(pw)) == nil {
				collectFail(w, 400)
				return
			}
			if err := l.storePIN([]byte(pw), now, false); err != nil {
				collectFail(w, 503)
				return
			}
		} else if pw == "" {
			l.PasswordHash = ""
		} else {
			h, err := bcrypt.GenerateFromPassword([]byte(pw), bcrypt.DefaultCost)
			if err != nil {
				collectFail(w, 503)
				return
			}
			l.PasswordHash = string(h)
		}
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		collectFail(w, 503)
		return
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, `UPDATE collections SET title=?,description=?,expires=?,password_hash=?,pin_box=?,revision=revision+1 WHERE id=? AND owner=? AND revision=? AND expires>?`,
		in.Title, in.Description, l.Expires, l.PasswordHash, l.PinBox, l.ID, u.ID, in.Revision, now)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if n, _ := res.RowsAffected(); n != 1 {
		collectFail(w, 409)
		return
	}
	// Move only currently authorized reservations forward. Never revive a
	// revoked session from an earlier password, pause or rotation.
	if in.Password == nil && in.Expires == nil && in.Form == nil && (in.FreezeMinutes == nil || *in.FreezeMinutes == 0) {
		if _, err = tx.ExecContext(ctx, `UPDATE collection_entries SET revision=revision+1 WHERE link=? AND revision=? AND committed=0`, l.ID, in.Revision); err != nil {
			collectFail(w, 503)
			return
		}
	}
	if err = writeCollectForm(ctx, tx, l.ID, in.Form); err != nil {
		collectFail(w, 503)
		return
	}
	var until int64
	if in.FreezeMinutes != nil && *in.FreezeMinutes > 0 {
		until = now + 60*(*in.FreezeMinutes)
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO collection_controls(link,rate,frozen) VALUES(?,?,?)
 ON CONFLICT(link) DO UPDATE SET rate=excluded.rate, frozen=CASE WHEN ? THEN excluded.frozen ELSE frozen END`, l.ID, in.Rate, until, in.FreezeMinutes != nil)
	if err != nil || tx.Commit() != nil {
		collectFail(w, 503)
		return
	}
	w.WriteHeader(204)
}

func (s *Service) markCollection(w http.ResponseWriter, r *http.Request, u User) {
	var in struct {
		Files  []string
		Status string
	}
	r.Body = http.MaxBytesReader(w, r.Body, 8192)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil || len(in.Files) == 0 || len(in.Files) > 100 {
		collectFail(w, 400)
		return
	}
	switch in.Status {
	case "read", "saved", "done", "unread", "seen":
	default:
		collectFail(w, 400)
		return
	}
	ctx, now := r.Context(), s.now().Unix()
	tx, err := s.collectDB().BeginTx(ctx, nil)
	if err != nil {
		collectFail(w, 503)
		return
	}
	defer tx.Rollback()
	for _, id := range in.Files {
		var upload, link string
		err = tx.QueryRowContext(ctx, `SELECT e.upload_id,e.link FROM collection_entries e JOIN collections c ON c.id=e.link JOIN stored_files f ON f.id=e.file_id
 WHERE c.owner=? AND f.user_id=c.owner AND f.purpose=? AND e.file_id=? AND e.committed>0 AND e.file_expires>? AND f.expires_at>?`, u.ID, collectionPurpose, id, now, now).Scan(&upload, &link)
		if errors.Is(err, sql.ErrNoRows) {
			collectFail(w, 404)
			return
		}
		if err != nil {
			collectFail(w, 503)
			return
		}
		mode := in.Status
		if mode == "seen" {
			mode = "read"
		}
		// Passive reads cannot undo a user's explicit completion or saved status.
		res, err := tx.ExecContext(ctx, `INSERT INTO collection_marks(upload,status) VALUES(?,?)
 ON CONFLICT(upload) DO UPDATE SET status=excluded.status WHERE status<>excluded.status AND
 (?<>'seen' OR status='unread') AND (?<>'saved' OR status<>'done')`, upload, mode, in.Status, in.Status)
		if err != nil {
			collectFail(w, 503)
			return
		}
		if n, _ := res.RowsAffected(); n > 0 {
			_, err = tx.ExecContext(ctx, `INSERT INTO collection_controls(link,changes) VALUES(?,1)
    ON CONFLICT(link) DO UPDATE SET changes=changes+1`, link)
			if err != nil {
				collectFail(w, 503)
				return
			}
		}
	}
	if tx.Commit() != nil {
		collectFail(w, 503)
		return
	}
	w.WriteHeader(204)
}

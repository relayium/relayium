package account

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
)

// Collection uploads never inherit public share, pair-room or device-task permissions.
// Counters outlive a file deletion. A pending slot is paired with one upload session
// and its independent guest credential, not with a reusable public link.
const collectionPurpose = "collection"
const collectionSchema = collectionOptionsSchema + collectionMailboxSchema + `
CREATE TABLE IF NOT EXISTS collection_policy (
 tier TEXT PRIMARY KEY, config TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS collections (
 id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 token_hash TEXT NOT NULL UNIQUE, public_key TEXT NOT NULL, password_hash TEXT NOT NULL,
 title TEXT NOT NULL, description TEXT NOT NULL, created INTEGER NOT NULL,
 expires INTEGER NOT NULL, state TEXT NOT NULL, tier TEXT NOT NULL,
 max_files INTEGER NOT NULL, max_submissions INTEGER NOT NULL, max_bytes INTEGER NOT NULL,
 epoch INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1,
 fixed INTEGER NOT NULL DEFAULT 0, pin_until INTEGER NOT NULL DEFAULT 0, pin_box TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS collection_email_alias (
 link TEXT PRIMARY KEY REFERENCES collections(id) ON DELETE CASCADE,
 email_hash TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS collection_alias_lookup ON collection_email_alias(email_hash);
CREATE UNIQUE INDEX IF NOT EXISTS collection_fixed ON collections(owner) WHERE fixed=1 AND state<>'closed';
CREATE INDEX IF NOT EXISTS collections_by_owner ON collections(owner,created);
CREATE INDEX IF NOT EXISTS collection_pin_due ON collections(pin_until) WHERE fixed=1 AND pin_until>0 AND state!='closed';
CREATE INDEX IF NOT EXISTS collections_due ON collections(expires);
CREATE TABLE IF NOT EXISTS collection_entries (
 upload_id TEXT PRIMARY KEY, link TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
 session_hash TEXT NOT NULL UNIQUE, sealed TEXT NOT NULL, files INTEGER NOT NULL,
 plain INTEGER NOT NULL, wire INTEGER NOT NULL, created INTEGER NOT NULL,
 revision INTEGER NOT NULL, committed INTEGER NOT NULL DEFAULT 0,
 file_id TEXT NOT NULL DEFAULT '', file_expires INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS collection_by_link ON collection_entries(link,committed);
CREATE UNIQUE INDEX IF NOT EXISTS collection_by_file ON collection_entries(file_id) WHERE file_id <> '';
` + collectionManagementSchema + collectionPushSchema + collectionAccountSchema

type collectPolicy struct {
	Enabled        bool  `json:"enabled"`
	Links          int64 `json:"links"`
	Files          int64 `json:"files"`
	Submissions    int64 `json:"submissions"`
	Bytes          int64 `json:"bytes"`
	Hours          int64 `json:"hours"`
	CreatesDay     int64 `json:"createsDay"`
	SubmissionsDay int64 `json:"submissionsDay"`
	BytesDay       int64 `json:"bytesDay"`
	Concurrent     int64 `json:"concurrent"`
}

const collectMB = 1000000

var collectDefaults = map[string]collectPolicy{
	"free": {true, 1, 5, 5, 10 * collectMB, 24, 3, 5, 10 * collectMB, 1},
	"plus": {true, 3, 30, 30, 1000 * collectMB, 72, 0, 0, 0, 2},
	"pro":  {true, 10, 100, 100, 5000 * collectMB, 168, 0, 0, 0, 3},
	"max":  {true, 30, 300, 500, 10000 * collectMB, 336, 0, 0, 0, 4},
}

func (p collectPolicy) valid() bool {
	return p.Links >= 1 && p.Links <= 100 && p.Files >= 1 && p.Files <= 1000 && p.Submissions >= 1 && p.Submissions <= 2000 &&
		p.Bytes >= 1 && p.Bytes <= 1<<40 && p.Hours >= 1 && p.Hours <= 24*30 && p.CreatesDay >= 0 && p.CreatesDay <= 10000 &&
		p.SubmissionsDay >= 0 && p.SubmissionsDay <= 100000 && p.BytesDay >= 0 && p.BytesDay <= 1<<44 && p.Concurrent >= 1 && p.Concurrent <= maxSessionsPerUser
}

type collectLink struct {
	AccountManaged bool            `json:"accountManaged,omitempty"`
	AliasEmail     string          `json:"aliasEmail,omitempty"`
	Form           *collectionForm `json:"form,omitempty"`
	Copied         bool            `json:"copied"`
	// Only the owner sees this commitment. Validate a recovered URL locally
	// without transmitting the invitation or needing its optional password.
	InvitationHash string             `json:"invitationHash,omitempty"`
	Pending        int64              `json:"pending"`
	ID             string             `json:"id"`
	Owner          string             `json:"-"`
	PublicKey      string             `json:"publicKey"`
	PasswordHash   string             `json:"-"`
	Title          string             `json:"title"`
	Description    string             `json:"description"`
	Created        int64              `json:"created"`
	Expires        int64              `json:"expires"`
	State          string             `json:"state"`
	Tier           string             `json:"tier"`
	Files          int64              `json:"files"`
	Submissions    int64              `json:"submissions"`
	Bytes          int64              `json:"bytes"`
	Epoch          int64              `json:"-"`
	Revision       int64              `json:"revision"`
	Controls       collectionControls `json:"controls"`
	Personal       bool               `json:"personal,omitempty"`
	Fixed          bool               `json:"fixed"`
	PinUntil       int64              `json:"pinUntil"`
	PinBox         string             `json:"pinBox,omitempty"`
	Protected      bool               `json:"protected"`
	UsedBytes      int64              `json:"usedBytes"`
	UsedFiles      int64              `json:"usedFiles"`
	UsedCount      int64              `json:"usedCount"`
}

type collectEntry struct {
	Status      string `json:"status"`
	Reference   string `json:"reference"`
	UploadID    string `json:"-"`
	Link        string `json:"link"`
	SessionHash string `json:"-"`
	Sealed      string `json:"sealed"`
	Files       int64  `json:"files"`
	Plain       int64  `json:"plain"`
	Wire        int64  `json:"wire"`
	Created     int64  `json:"-"`
	Revision    int64  `json:"-"`
	Committed   int64  `json:"committed"`
	FileID      string `json:"fileId"`
	FileExpires int64  `json:"fileExpires"`
}
type collectReader interface {
	collectQuery
	QueryContext(context.Context, string, ...any) (*sql.Rows, error)
}

type collectQuery interface {
	QueryRowContext(context.Context, string, ...any) *sql.Row
}

func (s *SQLiteStore) collectionDB() *sql.DB { return s.db }
func (s *Service) collectDB() *sql.DB {
	if store, ok := s.store.(interface{ collectionDB() *sql.DB }); ok {
		return store.collectionDB()
	}
	return nil
}

var errCollectFull = errors.New("collection limit")
var errCollectUnavailable = errors.New("collection unavailable")

func collectionPolicy(ctx context.Context, q collectQuery, tier string) (collectPolicy, error) {
	p, known := collectDefaults[tier]
	if !known {
		return p, errCollectUnavailable
	}
	var raw string
	err := q.QueryRowContext(ctx, "SELECT config FROM collection_policy WHERE tier=?", tier).Scan(&raw)
	if err == sql.ErrNoRows {
		return p, nil
	}
	if err != nil {
		return p, err
	}
	if json.Unmarshal([]byte(raw), &p) != nil || !p.valid() {
		return p, errCollectUnavailable
	}
	return p, nil
}

const collectFields = "id,owner,public_key,password_hash,title,description,created,expires,state,tier,max_files,max_submissions,max_bytes,epoch,revision,fixed,pin_until,pin_box,token_hash,personal"

func readCollectLink(row interface{ Scan(...any) error }) (l collectLink, err error) {
	err = row.Scan(&l.ID, &l.Owner, &l.PublicKey, &l.PasswordHash, &l.Title, &l.Description, &l.Created, &l.Expires, &l.State, &l.Tier, &l.Files, &l.Submissions, &l.Bytes, &l.Epoch, &l.Revision, &l.Fixed, &l.PinUntil, &l.PinBox, &l.InvitationHash, &l.Personal)
	l.Fixed = l.Fixed || l.Personal
	l.Protected = l.PasswordHash != ""
	return
}

const collectEntryFields = "upload_id,link,session_hash,sealed,files,plain,wire,created,revision,committed,file_id,file_expires"

func readCollectEntry(row interface{ Scan(...any) error }) (collectEntry, error) {
	return scanCollectionEntry(row, false)
}
func collectionReference(id string) string {
	hash := sha256.Sum256([]byte("receipt/" + id))
	return fmt.Sprintf("%X", hash[:6])
}
func scanCollectionEntry(row interface{ Scan(...any) error }, withStatus bool) (e collectEntry, err error) {
	fields := []any{&e.UploadID, &e.Link, &e.SessionHash, &e.Sealed, &e.Files, &e.Plain, &e.Wire, &e.Created, &e.Revision, &e.Committed, &e.FileID, &e.FileExpires}
	if withStatus {
		fields = append(fields, &e.Status)
	}
	err = row.Scan(fields...)
	if err == nil && withStatus {
		e.Reference = collectionReference(e.FileID)
	}
	return
}

// All counts and reservations are computed on the serialized SQLite writer.
// Pending sessions count against every collection limit. Converting a reservation
// to a receipt happens inside the stored-file + daily quota transaction.
type collectUsage struct{ Open, DayCount, DayBytes, LinkCount, LinkBytes, LinkFiles, Pending, PendingWire, PendingDaily int64 }

func usageForCollection(ctx context.Context, q collectQuery, owner, id string, now int64) (u collectUsage, err error) {
	err = q.QueryRowContext(ctx, `SELECT
 (SELECT count(*) FROM collections WHERE owner=?1 AND fixed=0 AND personal=0 AND state IN ('open','paused') AND expires>?3),
 count(*) FILTER (WHERE committed>?4 OR committed=0),
 coalesce(sum(plain) FILTER (WHERE committed>?4 OR committed=0),0),
 count(*) FILTER (WHERE link=?2 AND ((fixed=0 AND personal=0) OR committed>?4 OR committed=0)),
 coalesce(sum(plain) FILTER (WHERE link=?2 AND ((fixed=0 AND personal=0) OR committed>?4 OR committed=0)),0),
 coalesce(sum(files) FILTER (WHERE link=?2 AND ((fixed=0 AND personal=0) OR committed>?4 OR committed=0)),0),
 count(*) FILTER (WHERE committed=0),
 coalesce(sum(wire) FILTER (WHERE committed=0),0),
 coalesce(sum(max(wire,65536)) FILTER (WHERE committed=0),0)
 FROM collection_entries e JOIN collections c ON c.id=e.link
 WHERE c.owner=?1 AND (e.committed>0 OR (e.revision=c.revision AND EXISTS(SELECT 1 FROM upload_sessions s WHERE s.id=e.upload_id)))`, owner, id, now, now-dayWindow).
		Scan(&u.Open, &u.DayCount, &u.DayBytes, &u.LinkCount, &u.LinkBytes, &u.LinkFiles, &u.Pending, &u.PendingWire, &u.PendingDaily)
	return
}

type collectAccess struct {
	Entry            collectEntry
	Tier             string
	Remaining, Daily int64
}
type collectContextKey struct{}

func guestAccess(ctx context.Context) *collectAccess {
	a, _ := ctx.Value(collectContextKey{}).(*collectAccess)
	return a
}
func collectionSessionAllowed(ctx context.Context, r UploadSessionRow) bool {
	a := guestAccess(ctx)
	if r.Purpose != collectionPurpose {
		return a == nil
	}
	return a != nil && a.Entry.UploadID == r.ID && a.Entry.Wire == r.MaxSize
}

func validateCollection(ctx context.Context, q collectQuery, a *collectAccess, owner string, now int64, adding bool) error {
	if a == nil {
		return errCollectUnavailable
	}
	e := a.Entry
	link, err := readCollectLink(q.QueryRowContext(ctx, `SELECT `+collectFields+` FROM collections WHERE id=? AND owner=? AND
 EXISTS(SELECT 1 FROM users u WHERE u.id=owner AND u.deleted_at=0 AND u.upload_epoch=epoch)`, e.Link, owner))
	if err != nil {
		return err
	}
	// A cosmetic edit can race the read of this entry before finalization.
	if !adding && link.Revision != e.Revision {
		if err = q.QueryRowContext(ctx, "SELECT revision FROM collection_entries WHERE upload_id=? AND link=? AND session_hash=? AND committed=0", e.UploadID, e.Link, e.SessionHash).Scan(&e.Revision); err != nil {
			return err
		}
	}
	if link.State != "open" || link.Expires <= now || link.Revision != e.Revision || link.pinExpired(now) {
		return errCollectUnavailable
	}
	p, err := collectionPolicy(ctx, q, a.Tier)
	if err != nil {
		return err
	}
	if link.Fixed {
		link.Files = p.Files
		link.Bytes = p.Bytes
		link.Submissions = p.Submissions
	}
	if !p.Enabled || e.Files > min(link.Files, p.Files) {
		return errCollectUnavailable
	}
	u, err := usageForCollection(ctx, q, owner, link.ID, now)
	if err != nil {
		return err
	}
	if adding {
		u.LinkCount++
		u.LinkBytes += e.Plain
		u.DayCount++
		u.DayBytes += e.Plain
		u.Pending++
		if u.PendingWire+e.Wire > a.Remaining || u.PendingDaily+max(e.Wire, int64(minBillableBytes)) > a.Daily {
			return errCollectFull
		}
	}
	if u.Pending > p.Concurrent || (!link.Fixed && u.Open > p.Links) || u.LinkCount > min(link.Submissions, p.Submissions) || u.LinkBytes > min(link.Bytes, p.Bytes) ||
		(p.SubmissionsDay > 0 && u.DayCount > p.SubmissionsDay) || (p.BytesDay > 0 && u.DayBytes > p.BytesDay) {
		return errCollectFull
	}
	return nil
}

func reserveCollection(ctx context.Context, tx *sql.Tx, r UploadSessionRow) error {
	a := guestAccess(ctx)
	if !collectionSessionAllowed(ctx, r) {
		return errCollectUnavailable
	}
	if err := validateCollection(ctx, tx, a, r.UserID, r.CreatedAt, true); err != nil {
		return err
	}
	e := a.Entry
	if err := recordCollectionStart(ctx, tx, e.Link, r.CreatedAt); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, `INSERT INTO collection_entries(upload_id,link,session_hash,sealed,files,plain,wire,created,revision) VALUES(?,?,?,?,?,?,?,?,?)`,
		r.ID, e.Link, e.SessionHash, e.Sealed, e.Files, e.Plain, e.Wire, r.CreatedAt, e.Revision)
	return err
}
func commitCollection(ctx context.Context, tx *sql.Tx, f StoredFile, now int64) error {
	a := guestAccess(ctx)
	if a == nil || a.Entry.Wire != f.Size || a.Entry.UploadID != f.UploadSessionID {
		return errCollectUnavailable
	}
	if err := validateCollection(ctx, tx, a, f.UserID, now, false); err != nil {
		return err
	}
	res, err := tx.ExecContext(ctx, `UPDATE collection_entries SET committed=?,file_id=?,file_expires=?
 WHERE upload_id=? AND link=? AND session_hash=? AND wire=? AND committed=0`,
		now, f.ID, f.ExpiresAt, f.UploadSessionID, a.Entry.Link, a.Entry.SessionHash, f.Size)
	if err != nil {
		return err
	}
	n, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if n != 1 {
		return errCollectUnavailable
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO collection_references(upload,ref) VALUES(?,?)`, a.Entry.UploadID, collectionReference(f.ID)); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO collection_controls(link,finishes) VALUES(?,1)
 ON CONFLICT(link) DO UPDATE SET finishes=finishes+1`, a.Entry.Link); err != nil {
		return err
	}
	return recordCollectionDay(ctx, tx, f.UserID, a.Entry, now)
}

// Expired links retain separate receipts only while a file or a rolling
// limit still depends on them. The normal blob reaper owns storage cleanup.
func (s *Service) reapCollections(ctx context.Context, now int64) error {
	db := s.collectDB()
	if db == nil {
		return nil
	}
	s.wakeCollectionMail()
	s.wakeCollectionPush()
	if err := backfillReferences(ctx, db); err != nil {
		return err
	}
	if _, err := db.ExecContext(ctx, `DELETE FROM collection_denials WHERE rowid IN
      (SELECT rowid FROM collection_denials WHERE at<=? ORDER BY at LIMIT 512)`, now-3600); err != nil {
		return err
	}
	if _, err := db.ExecContext(ctx, `DELETE FROM collection_daily WHERE day<?`, now/dayWindow-29); err != nil {
		return err
	}
	// Rotate in small batches. Access checks enforce pin_until even when the
	// sweep is delayed. An owner arriving first can also refresh an expired PIN.
	rows, err := db.QueryContext(ctx, `SELECT `+collectFields+` FROM collections WHERE fixed=1 AND state!='closed' AND pin_until>0 AND pin_until<=? ORDER BY pin_until LIMIT 12`, now)
	if err != nil {
		return err
	}
	due, err := readCollectLinks(rows)
	if err != nil {
		return err
	}
	for i := range due {
		if err := s.rotateDuePIN(ctx, &due[i], now); err != nil && !errors.Is(err, errCollectUnavailable) {
			return err
		}
	}
	_, err = db.ExecContext(ctx, `DELETE FROM collection_entries WHERE
 (committed=0 AND NOT EXISTS(SELECT 1 FROM upload_sessions WHERE id=upload_id)) OR
 (committed>0 AND committed<=? AND file_expires<=? AND EXISTS(SELECT 1 FROM collections c WHERE c.id=link AND (c.fixed=1 OR c.personal=1 OR c.expires<=? OR c.state='closed')))`, now-dayWindow, now, now)
	if err != nil {
		return err
	}
	_, err = db.ExecContext(ctx, `DELETE FROM collections WHERE created<=? AND (expires<=? OR state='closed')
 AND NOT EXISTS(SELECT 1 FROM collection_entries WHERE link=collections.id)`, now-dayWindow, now)
	return err
}

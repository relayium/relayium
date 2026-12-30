package account

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"strings"
	"unicode/utf8"

	"github.com/relayium/relayium/authx"
	"github.com/relayium/relayium/httpx"
	"github.com/relayium/relayium/internal/inbox"
	"golang.org/x/crypto/bcrypt"
	"golang.org/x/crypto/nacl/box"
)

type collectReadKey struct{}

func (s *Service) registerCollectionRoutes(mux *http.ServeMux) {
	if s.collectDB() == nil {
		return
	}
	owner := func(pattern string, h func(http.ResponseWriter, *http.Request, User)) {
		mux.HandleFunc(pattern, s.RequireAuth(func(w http.ResponseWriter, r *http.Request, u User) {
			w.Header().Set("Cache-Control", "private, no-store")
			h(w, r.WithContext(context.WithValue(r.Context(), collectReadKey{}, u.ID)), u)
		}))
	}
	owner("GET /api/collections/mailbox", s.collectionMailboxHandler)
	owner("POST /api/collections/mailbox", s.collectionMailboxHandler)
	owner("GET /api/collections", s.listCollections)
	mux.HandleFunc("PUT /api/collections/agreement", s.RequireSession(s.acceptCollectionAgreement))
	mux.HandleFunc("POST /api/collections/account-keys", s.RequireSession(s.readCollectionKeys))
	mux.HandleFunc("PUT /api/collections/{link}/account-key", s.RequireSession(s.migrateCollectionKey))
	owner("POST /api/collections/manifests", s.collectionManifests)
	for _, method := range []string{"GET", "PUT", "DELETE"} {
		owner(method+" /api/collections/push", s.collectionPush)
	}
	owner("GET /api/collections/changes", s.collectionChanges)
	owner("GET /api/collections/history", s.collectionHistory)
	owner("PUT /api/collections/{link}/settings", s.editCollection)
	owner("PUT /api/collections/marks", s.markCollection)
	owner("PUT /api/collections/profile", s.updateCollectionProfile)
	owner("PUT /api/collections/sync", s.collectionSync)
	owner("GET /api/collections/sync", s.collectionCopies)
	owner("POST /api/collections", s.createCollection)
	owner("POST /api/collections/{link}/{action}", s.modifyCollection)
	owner("GET /api/collections/files/{id}/meta", func(w http.ResponseWriter, r *http.Request, _ User) { s.handleFileMeta(w, r) })
	owner("GET /api/collections/files/{id}/blob", func(w http.ResponseWriter, r *http.Request, _ User) { s.handleFileBlob(w, r) })
	owner("DELETE /api/collections/files/{id}", s.handleDeleteFile)
	mux.HandleFunc("POST /api/collect/open", s.openCollection)
	mux.HandleFunc("POST /api/collect/uploads", s.openCollection)
	mux.HandleFunc("PATCH /api/collect/uploads/{uploadId}", s.withCollection(s.handleUploadChunk))
	mux.HandleFunc("GET /api/collect/uploads/{uploadId}", s.withCollection(s.handleUploadStatus))
	mux.HandleFunc("POST /api/collect/uploads/{uploadId}/finalize", s.withCollection(s.handleUploadFinalize))
	mux.HandleFunc("DELETE /api/collect/uploads/{uploadId}", s.withCollection(s.cancelCollection))
}
func collectFail(w http.ResponseWriter, code int) { http.Error(w, http.StatusText(code), code) }
func validCollectHex(raw string, n int) bool {
	if len(raw) != n {
		return false
	}
	_, err := hex.DecodeString(raw)
	return err == nil && strings.ToLower(raw) == raw
}
func (l collectLink) pinExpired(now int64) bool {
	return l.Fixed && l.PinUntil > 0 && now >= l.PinUntil
}

const collectWeek = 7 * 86400
const collectForever = 253402300799

// Store a verifier and a sealed copy for the originating browser. The PIN
// authorizes delivery only. It is never a decryption key or part of a URL.
func (l *collectLink) resetPIN(now int64, weekly bool) error {
	var raw []byte
	for {
		value, err := rand.Int(rand.Reader, big.NewInt(1000000))
		if err != nil {
			return err
		}
		raw = []byte(fmt.Sprintf("%06d", value.Int64()))
		if bcrypt.CompareHashAndPassword([]byte(l.PasswordHash), raw) != nil {
			break
		}
	}
	return l.storePIN(raw, now, weekly)
}

func (l *collectLink) storePIN(raw []byte, now int64, weekly bool) error {
	pk, err := inbox.ValidatePublicKey(inbox.KeyAlgX25519SealedBoxV1, l.PublicKey)
	if err != nil {
		return err
	}
	hash, err := bcrypt.GenerateFromPassword(raw, bcrypt.DefaultCost)
	if err != nil {
		return err
	}
	sealed, err := box.SealAnonymous(nil, raw, (*[32]byte)(pk), rand.Reader)
	if err != nil {
		return err
	}
	l.PinBox = base64.RawURLEncoding.EncodeToString(sealed)
	l.PasswordHash = string(hash)
	l.PinUntil = 0
	if weekly {
		l.PinUntil = now + collectWeek
	}
	return nil
}
func (s *Service) rotateDuePIN(ctx context.Context, l *collectLink, now int64) error {
	if !l.pinExpired(now) || l.State == "closed" {
		return nil
	}
	if err := l.resetPIN(now, true); err != nil {
		return err
	}
	res, err := s.collectDB().ExecContext(ctx, `UPDATE collections SET password_hash=?,pin_box=?,pin_until=?,revision=revision+1
 WHERE id=? AND revision=? AND pin_until>0 AND pin_until<=?`, l.PasswordHash, l.PinBox, l.PinUntil, l.ID, l.Revision, now)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil || n != 1 {
		return errCollectUnavailable
	}
	l.Revision++
	return nil
}
func (s *Service) collectPolicyFor(ctx context.Context, id string) (Plan, collectPolicy, error) {
	plan, err := s.planForUser(ctx, id)
	if err != nil {
		return plan, collectPolicy{}, err
	}
	p, err := collectionPolicy(ctx, s.collectDB(), plan.ID)
	return plan, p, err
}
func readCollectLinks(rows *sql.Rows) ([]collectLink, error) {
	defer rows.Close()
	links := []collectLink{}
	for rows.Next() {
		link, err := readCollectLink(rows)
		if err != nil {
			return nil, err
		}
		links = append(links, link)
	}
	return links, rows.Err()
}
func (s *Service) listCollections(w http.ResponseWriter, r *http.Request, u User) {
	ctx, db, now := r.Context(), s.collectDB(), s.now().Unix()
	// Poll the authenticated owner's event counter without materializing a
	// dashboard. The query can also be sent to older servers as a 1-row page.
	if r.URL.Query().Get("versionOnly") == "1" {
		version, err := collectionVersion(ctx, db, u.ID)
		if err != nil {
			collectFail(w, 503)
			return
		}
		w.Header().Set("Cache-Control", "private, no-store")
		httpx.WriteJSON(w, 200, map[string]any{"owner": u.ID, "version": version, "entries": []any{}, "links": []any{}, "next": ""})
		return
	}
	plan, p, err := s.collectPolicyFor(ctx, u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	// Read the dashboard on one snapshot. An expired PIN may require a
	// write. Finish that work outside the read transaction and take a
	// fresh snapshot once, keeping the normal path at one links query.
	// Session validation reads the store too. Finish it before holding a SQLite snapshot.
	accepted, err := s.collectionAccepted(ctx, u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	accountAccess := accepted && s.collectionKeys != nil && s.collectionBrowser(r, u)
	pool := db
	if store, ok := s.store.(interface{ reader() *sql.DB }); ok {
		pool = store.reader()
	}
	var links []collectLink
	var snapshot *sql.Tx
	for attempt := 0; ; attempt++ {
		snapshot, err = pool.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			collectFail(w, 503)
			return
		}
		rows, err := snapshot.QueryContext(ctx, `SELECT `+collectFields+` FROM collections WHERE owner=?
 AND ((expires>? AND state!='closed') OR EXISTS(SELECT 1 FROM collection_entries e JOIN stored_files f ON f.id=e.file_id WHERE e.link=collections.id AND f.expires_at>?))
 ORDER BY personal DESC,fixed DESC,created DESC,id DESC`, u.ID, now, now)
		if err != nil {
			snapshot.Rollback()
			collectFail(w, 503)
			return
		}
		links, err = readCollectLinks(rows)
		if err != nil {
			snapshot.Rollback()
			collectFail(w, 503)
			return
		}

		due := false
		for i := range links {
			if links[i].pinExpired(now) && links[i].State != "closed" {
				due = true
				break
			}
		}
		if !due {
			break
		}
		snapshot.Rollback()
		if attempt != 0 {
			collectFail(w, 503)
			return
		}
		for i := range links {
			if err := s.rotateDuePIN(ctx, &links[i], now); err != nil && !errors.Is(err, errCollectUnavailable) {
				collectFail(w, 503)
				return
			}
		}
	}
	defer snapshot.Rollback()
	// One grouped query for the dashboard. A closed address may still have
	// many live submissions awaiting review.
	totals, err := snapshot.QueryContext(ctx, `SELECT e.link, count(*),sum(e.plain),sum(e.files),
 count(*) FILTER(WHERE e.committed=0),
 count(*) FILTER(WHERE e.committed=0 OR e.committed>?1),
 coalesce(sum(e.plain) FILTER(WHERE e.committed=0 OR e.committed>?1),0),
 coalesce(min(e.committed) FILTER(WHERE e.committed>?1),0)
 FROM collection_entries e JOIN collections c ON c.id=e.link
 WHERE c.owner=?2 AND ((e.committed>0 AND ((c.fixed=0 AND c.personal=0) OR e.committed>?1))
 OR (e.committed=0 AND e.revision=c.revision AND EXISTS(SELECT 1 FROM upload_sessions s WHERE s.id=e.upload_id)))
 GROUP BY e.link`, now-dayWindow, u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	var day struct {
		Count      int64 `json:"count"`
		Bytes      int64 `json:"bytes"`
		Pending    int64 `json:"pending"`
		Next       int64 `json:"next"`
		Creates    int64 `json:"creates"`
		NextCreate int64 `json:"nextCreate"`
	}
	counts := make(map[string]collectUsage)
	for totals.Next() {
		var id string
		var usage collectUsage
		var first int64
		if err := totals.Scan(&id, &usage.LinkCount, &usage.LinkBytes, &usage.LinkFiles, &usage.Pending, &usage.DayCount, &usage.DayBytes, &first); err != nil {
			totals.Close()
			collectFail(w, 503)
			return
		}
		counts[id] = usage
		day.Count += usage.DayCount
		day.Bytes += usage.DayBytes
		day.Pending += usage.Pending
		if first > 0 && (day.Next == 0 || first+dayWindow < day.Next) {
			day.Next = first + dayWindow
		}
	}
	totals.Close()
	if totals.Err() != nil {
		collectFail(w, 503)
		return
	}
	if err := snapshot.QueryRowContext(ctx, `SELECT count(*),coalesce(min(created)+?,0) FROM collections WHERE owner=? AND fixed=0 AND personal=0 AND created>?`, dayWindow, u.ID, now-dayWindow).Scan(&day.Creates, &day.NextCreate); err != nil {
		collectFail(w, 503)
		return
	}
	mailbox, err := s.mailbox(ctx, snapshot, u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	for i := range links {
		l := &links[i]
		usage := counts[l.ID]
		l.Pending = usage.Pending
		l.UsedBytes = usage.LinkBytes
		l.UsedCount = usage.LinkCount
		l.UsedFiles = usage.LinkFiles
		if l.Fixed {
			if l.Personal && mailbox.Email != "" && l.State != "closed" {
				var active bool
				if err = snapshot.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM collection_email_alias WHERE link=? AND email_hash=?)", l.ID, authx.HashToken(mailbox.Email)).Scan(&active); err != nil {
					collectFail(w, 503)
					return
				}
				if active {
					l.AliasEmail = mailbox.Email
				}
			}
			l.Files = p.Files
			l.Bytes = p.Bytes
			l.Submissions = p.Submissions
		}
		if l.Expires <= now {
			l.State = "expired"
		}
	}
	page, ok := parseCollectionPage(r.URL.Query())
	if !ok {
		collectFail(w, 400)
		return
	}
	version, err := collectionVersion(ctx, snapshot, u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	where, args := page.filter(u.ID, now)
	if ref := r.URL.Query().Get("reference"); ref != "" {
		if !validCollectHex(strings.ToLower(ref), 12) {
			collectFail(w, 400)
			return
		}
		match, e := findCollectionReference(ctx, snapshot, u.ID, strings.ToUpper(ref), now)
		if e != nil {
			collectFail(w, 409)
			return
		}
		where += " AND e.file_id=?"
		args = append(args, match)
	}
	profile, err := readCollectionProfile(ctx, snapshot, u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	profile.MailAvailable = s.canMailCollection(u)
	if profile.SyncID != "" {
		profile.Copies, err = collectionCopied(ctx, snapshot, u.ID, profile.SyncID, links)
		if err != nil {
			collectFail(w, 503)
			return
		}
	}
	if err = markAccountCollections(ctx, snapshot, u.ID, links); err != nil {
		collectFail(w, 503)
		return
	}
	if err = enrichCollectionControls(ctx, snapshot, u.ID, links); err != nil {
		collectFail(w, 503)
		return
	}
	// Committed entries are immutable. Link counters include status changes. Every new submission increments
	// version, and removal or expiry reduces total within a filter.
	var total int
	overview, err := collectionOverview(ctx, snapshot, u.ID, now, links, &total)
	if err != nil {
		collectFail(w, 503)
		return
	}
	simple := page.Link == "" && page.From == 0 && page.Until == 0 && r.URL.Query().Get("reference") == ""
	switch {
	case simple && page.Status == "":
		// total already covers all live entries.
	case simple && (page.Status == "pending" || page.Status == "soon"):
		total = overview[page.Status]
	default:
		if err = snapshot.QueryRowContext(ctx, "SELECT count(*)"+where, args...).Scan(&total); err != nil {
			collectFail(w, 503)
			return
		}
	}
	result := map[string]any{"collectionAgreement": s.collectionAgreement(), "collectionEnabled": accepted, "accountAccess": accountAccess, "mailbox": mailbox, "fixedCodeAvailable": true, "overview": overview, "slices": true, "profile": profile, "owner": u.ID, "tier": plan.ID, "policy": p, "links": links, "version": version, "total": total, "day": day}
	body, err := json.Marshal([]any{page, result, r.URL.Query().Get("reference")})
	if err != nil {
		collectFail(w, 503)
		return
	}
	tag := fmt.Sprintf(`W/"%x"`, sha256.Sum256(body))
	w.Header().Set("ETag", tag)
	if r.Header.Get("If-None-Match") == tag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	entries, next, err := page.list(ctx, snapshot, where, args)
	if err != nil {
		collectFail(w, 503)
		return
	}
	snapshot.Rollback() // never hold a reader while writing to a slow client
	result["entries"], result["next"] = entries, next
	body, err = json.Marshal(result)
	if err != nil {
		collectFail(w, 503)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(body)
}

func validPersonalPassword(pw string) bool {
	return len(pw) == 6 && strings.Trim(pw, "0123456789") == ""
}

// Accept the previous email password format for existing verifiers only.
// All new codes have exactly six digits, including any leading zeroes.
func validMailboxCredential(pw string) bool {
	return validPersonalPassword(pw) || (len(pw) <= 72 && utf8.RuneCountInString(strings.TrimSpace(pw)) >= 8)
}

// Bind the exact verified mailbox selected by the owner in the creation transaction.
func bindPersonalCollection(ctx context.Context, tx *sql.Tx, id string, u User, expected string) error {
	if !validMailbox(expected) {
		return errCollectUnavailable
	}
	res, err := tx.ExecContext(ctx, `INSERT INTO collection_email_alias(link,email_hash)
        SELECT c.id,? FROM collections c JOIN users u ON u.id=c.owner
        WHERE c.id=? AND c.personal=1 AND u.id=? AND (`+effectiveMailbox+`)=? AND u.deleted_at=0
        ON CONFLICT(link) DO UPDATE SET email_hash=excluded.email_hash`, authx.HashToken(expected), id, u.ID, expected)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil || n != 1 {
		return errCollectUnavailable
	}
	return nil
}

type collectionCreate struct {
	AccountKey                                         *collectionSecret `json:"accountKey,omitempty"`
	AliasFor                                           string
	EmailAlias                                         bool
	Form                                               *collectionForm
	Title, Description, PublicKey, Password, TokenHash string
	Fixed, Weekly, Personal                            bool
	Files, Bytes, Submissions, Hours                   int64
}

func (s *Service) createCollection(w http.ResponseWriter, r *http.Request, u User) {
	if !s.collectAttempts.take("create/"+u.ID, 24, 60, s.now().Unix()) {
		collectFail(w, 429)
		return
	}
	accepted, err := s.collectionAccepted(r.Context(), u.ID)
	if err != nil || !accepted {
		collectFail(w, 403)
		return
	}
	var in collectionCreate
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil {
		collectFail(w, 400)
		return
	}
	ctx, db, now := r.Context(), s.collectDB(), s.now().Unix()
	in.Title = strings.TrimSpace(in.Title)
	_, err = inbox.ValidatePublicKey(inbox.KeyAlgX25519SealedBoxV1, in.PublicKey)
	if err != nil || in.EmailAlias || (!in.Personal && in.AliasFor != "") ||
		(in.Personal && (!in.Fixed || in.Weekly || in.TokenHash != "" || !validPersonalPassword(in.Password))) ||
		(in.Fixed && !in.Personal && in.Password != "") || in.Title == "" || utf8.RuneCountInString(in.Title) > 80 || utf8.RuneCountInString(in.Description) > 500 ||
		(!in.Fixed && (!validCollectHex(in.TokenHash, 64) || (in.Password != "" && (len(in.Password) < 6 || len(in.Password) > 72)))) {
		collectFail(w, 400)
		return
	}
	plan, p, err := s.collectPolicyFor(ctx, u.ID)
	if err != nil || !p.Enabled {
		collectFail(w, 403)
		return
	}
	epoch, err := s.store.UploadEpoch(ctx, u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	l := collectLink{ID: authx.NewID(), Owner: u.ID, PublicKey: in.PublicKey, Title: in.Title, Description: in.Description, Created: now, State: "open", Tier: plan.ID, Files: in.Files, Submissions: in.Submissions, Bytes: in.Bytes, Epoch: epoch, Revision: 1, Fixed: in.Fixed, Personal: in.Personal}
	if in.Fixed {
		l.Files = p.Files
		l.Submissions = p.Submissions
		l.Bytes = p.Bytes
		l.Expires = collectForever
		if in.Personal {
			// Never issue a second URL for the personal address.
			in.TokenHash = authx.HashToken(authx.RandToken())
		} else {
			in.TokenHash = authx.HashToken(l.ID)
			if err := l.resetPIN(now, in.Weekly); err != nil {
				collectFail(w, 503)
				return
			}
		}
	} else {
		if in.Hours < 1 || in.Hours > p.Hours || l.Files < 1 || l.Files > p.Files || l.Submissions < 1 || l.Submissions > p.Submissions || l.Bytes < 1 || l.Bytes > p.Bytes {
			collectFail(w, 400)
			return
		}
		l.Expires = now + in.Hours*3600
	}
	l.InvitationHash = in.TokenHash
	// A stale web client cannot silently create another browser-bound link.
	if s.collectionKeys != nil && in.AccountKey == nil && s.collectionBrowser(r, u) {
		collectFail(w, 409)
		return
	}
	if in.AccountKey != nil {
		if s.collectionKeys == nil || !s.collectionBrowser(r, u) {
			collectFail(w, 403)
			return
		}
		if !in.AccountKey.matches(l) {
			collectFail(w, 400)
			return
		}
		l.AccountManaged = true
	}
	if in.Personal {
		if err := l.storePIN([]byte(in.Password), now, false); err != nil {
			collectFail(w, 503)
			return
		}
	} else if in.Password != "" {
		hash, err := bcrypt.GenerateFromPassword([]byte(in.Password), bcrypt.DefaultCost)
		if err != nil {
			collectFail(w, 503)
			return
		}
		l.PasswordHash = string(hash)
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		collectFail(w, 503)
		return
	}
	defer tx.Rollback()
	var active, created int64
	if err = tx.QueryRowContext(ctx, `SELECT count(*) FILTER (WHERE expires>? AND state!='closed'),count(*) FILTER (WHERE created>?)
 FROM collections WHERE owner=? AND fixed=? AND personal=?`, now, now-dayWindow, u.ID, l.Fixed && !l.Personal, l.Personal).Scan(&active, &created); err != nil {
		collectFail(w, 503)
		return
	}
	if (l.Fixed && (active >= 1 || created >= 3)) || (!l.Fixed && (active >= p.Links || (p.CreatesDay > 0 && created >= p.CreatesDay))) {
		collectFail(w, 429)
		return
	}
	createdRow, err := tx.ExecContext(ctx, `INSERT INTO collections (`+collectFields+`)
 SELECT ?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,? WHERE EXISTS(SELECT 1 FROM users WHERE id=? AND upload_epoch=? AND deleted_at=0)`,
		l.ID, u.ID, l.PublicKey, l.PasswordHash, l.Title, l.Description, now, l.Expires, l.State, l.Tier, l.Files, l.Submissions, l.Bytes, epoch, 1, l.Fixed && !l.Personal, l.PinUntil, l.PinBox, in.TokenHash, l.Personal, u.ID, epoch)
	if err != nil {
		collectFail(w, 409)
		return
	}
	if in.Form != nil && !in.Form.valid(l.Expires) {
		collectFail(w, 400)
		return
	}
	if in.Personal {
		if bindPersonalCollection(ctx, tx, l.ID, u, in.AliasFor) != nil {
			collectFail(w, 409)
			return
		}
		l.AliasEmail = in.AliasFor
	}
	if in.AccountKey != nil && s.collectionKeys.save(ctx, tx, l, *in.AccountKey) != nil {
		collectFail(w, 503)
		return
	}
	if n, err := createdRow.RowsAffected(); err != nil || n != 1 || writeCollectForm(ctx, tx, l.ID, in.Form) != nil || tx.Commit() != nil {
		collectFail(w, 409)
		return
	}
	l.Form = in.Form
	l.Protected = l.PasswordHash != ""
	httpx.WriteJSON(w, 201, l)
}
func (s *Service) modifyCollection(w http.ResponseWriter, r *http.Request, u User) {
	ctx, db, now := r.Context(), s.collectDB(), s.now().Unix()
	l, err := readCollectLink(db.QueryRowContext(ctx, "SELECT "+collectFields+" FROM collections WHERE id=? AND owner=?", r.PathValue("link"), u.ID))
	if err != nil || l.State == "closed" || l.Expires <= now {
		collectFail(w, 404)
		return
	}
	switch r.PathValue("action") {
	case "pause":
		if l.State == "paused" {
			w.WriteHeader(204)
			return
		}
		l.State = "paused"
	case "resume":
		if l.State == "open" {
			w.WriteHeader(204)
			return
		}
		l.State = "open"
	case "close":
		l.State = "closed"
	case "reset", "weekly":
		if !s.collectAttempts.take("reset/"+u.ID, 12, 60, now) {
			collectFail(w, 429)
			return
		}
		if !l.Fixed || l.Personal {
			collectFail(w, 400)
			return
		}
		weekly := l.PinUntil != 0
		if r.PathValue("action") == "weekly" {
			weekly = !weekly
		}
		if err = l.resetPIN(now, weekly); err != nil {
			collectFail(w, 503)
			return
		}
	case "limits":
		var in struct{ Files, Submissions, Bytes int64 }
		if l.Fixed || httpx.DecodeStrictJSONBody(w, r, &in) != nil {
			collectFail(w, 400)
			return
		}
		plan, p, err := s.collectPolicyFor(ctx, u.ID)
		if err != nil || !p.Enabled || plan.ID != l.Tier || in.Files < 1 || in.Files > p.Files || in.Submissions < 1 || in.Submissions > p.Submissions || in.Bytes < 1 || in.Bytes > p.Bytes {
			collectFail(w, 400)
			return
		}
		l.Files, l.Submissions, l.Bytes = in.Files, in.Submissions, in.Bytes
	case "upgrade":
		plan, p, err := s.collectPolicyFor(ctx, u.ID)
		if err != nil || !p.Enabled || l.Fixed || l.Tier == plan.ID || collectDefaults[plan.ID].Links <= collectDefaults[l.Tier].Links || p.Bytes <= l.Bytes || p.Files < l.Files || p.Submissions < l.Submissions || l.Created+p.Hours*3600 < l.Expires {
			collectFail(w, 400)
			return
		}
		l.Tier = plan.ID
		l.Files = p.Files
		l.Bytes = p.Bytes
		l.Submissions = p.Submissions
		l.Expires = l.Created + p.Hours*3600
	default:
		collectFail(w, 400)
		return
	}
	result, err := db.ExecContext(ctx, `UPDATE collections SET state=?,tier=?,max_files=?,max_submissions=?,max_bytes=?,expires=?,password_hash=?,pin_until=?,pin_box=?,revision=revision+1 WHERE id=? AND owner=? AND revision=?`,
		l.State, l.Tier, l.Files, l.Submissions, l.Bytes, l.Expires, l.PasswordHash, l.PinUntil, l.PinBox, l.ID, u.ID, l.Revision)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if n, _ := result.RowsAffected(); n != 1 {
		collectFail(w, 409)
		return
	}
	w.WriteHeader(204)
}

func collectionStatus(err error) int {
	if errors.Is(err, errCollectFull) {
		return 429
	}
	if errors.Is(err, errCollectUnavailable) || errors.Is(err, sql.ErrNoRows) {
		return 410
	}
	return 503
}

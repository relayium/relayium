package account

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"net/http"
	"strings"
	"sync"

	"github.com/relayium/relayium/authx"
	"github.com/relayium/relayium/httpx"
	"github.com/relayium/relayium/internal/inbox"
	"github.com/relayium/relayium/internal/storecrypto"
	"golang.org/x/crypto/bcrypt"
)

// Bound memory and CPU even when a link circulates widely. Both entry points
// share the same verifier budgets, including attempts from different networks.
type collectBudget struct {
	until int64
	count int
}
type collectThrottle struct {
	mu        sync.Mutex
	keys      map[string]collectBudget
	comparing int
}

func (g *collectThrottle) take(key string, limit int, seconds, now int64) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.keys == nil {
		g.keys = make(map[string]collectBudget)
	}
	b := g.keys[key]
	if b.until <= now {
		if len(g.keys) >= 16384 {
			for k, v := range g.keys {
				if v.until <= now {
					delete(g.keys, k)
				}
			}
			if len(g.keys) >= 16384 {
				return false
			}
		}
		b = collectBudget{until: now + seconds}
	}
	if b.count >= limit {
		return false
	}
	b.count++
	g.keys[key] = b
	return true
}

// Refund successful verifications so a classroom behind a single NAT can
// send more than six submissions without sharing a PIN-failure budget.
func (g *collectThrottle) refund(key string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	b := g.keys[key]
	if b.count > 0 {
		b.count--
		g.keys[key] = b
	}
}
func (g *collectThrottle) verify(l collectLink, password, ip string, now int64) int {
	if l.Fixed && !l.Protected {
		return 401
	}
	if !l.Protected {
		return 0
	}
	if len(password) < 6 || len(password) > 72 || (l.Fixed && !l.Personal && len(password) != 6) {
		return 401
	}
	client, target := "pin/"+ip+"/"+l.ID, "address/"+l.ID
	if !g.take(client, 12, 600, now) || !g.take(target, 60, 600, now) {
		return 429
	}
	g.mu.Lock()
	if g.comparing >= 8 {
		g.mu.Unlock()
		return 429
	}
	g.comparing++
	g.mu.Unlock()
	defer func() { g.mu.Lock(); g.comparing--; g.mu.Unlock() }()
	if bcrypt.CompareHashAndPassword([]byte(l.PasswordHash), []byte(password)) != nil {
		return 401
	}
	g.refund(client)
	g.refund(target)
	return 0
}

type collectRequest struct {
	AccountNotice                    string `json:"accountNotice,omitempty"`
	Token, Password, Sealed, Session string
	Files, Plain, Wire               int64
	Manifest                         []byte
}

func (in collectRequest) validUpload() bool {
	sealed, err := base64.RawURLEncoding.Strict().DecodeString(in.Sealed)
	if err != nil || len(sealed) != inbox.SealedBoxBytes || len(in.Sealed) != 107 || !validCollectHex(in.Session, 64) ||
		len(in.Manifest) < 16 || len(in.Manifest) > maxManifestBytes || in.Files < 1 || in.Files > 1000 || in.Plain <= 0 || in.Plain > 1<<40 {
		return false
	}
	// AES-GCM adds a 16-byte tag and a 4-byte frame length per nonempty
	// chunk. The owner checks each file boundary against the encrypted manifest.
	chunks := (in.Plain + storecrypto.ChunkSize - 1) / storecrypto.ChunkSize
	return in.Wire >= in.Plain+20*chunks && in.Wire <= in.Plain+20*(chunks+in.Files-1) && (in.Wire-in.Plain)%20 == 0
}

// Recover only an exact repeat of an init whose acknowledgement was lost.
// This endpoint never discloses a committed file or resumes another browser's
// upload. PATCH and finalize still verify the session and the live revision.
func (s *Service) replayCollectionInit(w http.ResponseWriter, r *http.Request, l collectLink, in collectRequest) bool {
	ctx := r.Context()
	e, err := readCollectEntry(s.collectDB().QueryRowContext(ctx, "SELECT "+collectEntryFields+" FROM collection_entries WHERE session_hash=? AND link=?", authx.HashToken(in.Session), l.ID))
	if err == sql.ErrNoRows {
		return false
	}
	if err != nil {
		collectFail(w, 503)
		return true
	}
	if e.Committed != 0 || e.Revision != l.Revision || e.Files != in.Files || e.Plain != in.Plain || e.Wire != in.Wire || e.Sealed != in.Sealed {
		collectFail(w, 409)
		return true
	}
	row, found, err := s.store.GetUploadSession(ctx, e.UploadID, l.Owner)
	if err != nil {
		collectFail(w, 503)
		return true
	}
	if !found || row.Done || row.Purpose != collectionPurpose || row.Received != 0 || row.MaxSize != in.Wire || !bytes.Equal(row.EncManifest, in.Manifest) {
		collectFail(w, 409)
		return true
	}
	writeCollectInit(w, row.ID)
	return true
}

func writeCollectInit(w http.ResponseWriter, id string) {
	httpx.WriteJSON(w, 200, map[string]any{"uploadId": id, "chunkSize": chunkSizeFor(collectionPurpose)})
}

func (s *Service) openCollection(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	ctx, db, now, ip := r.Context(), s.collectDB(), s.now().Unix(), s.rateLimitIP(r)
	if !s.collectAttempts.take("ip/"+ip, 90, 60, now) {
		collectFail(w, 429)
		return
	}
	var in collectRequest
	r.Body = http.MaxBytesReader(w, r.Body, 100<<10)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil {
		collectFail(w, 400)
		return
	}
	var l collectLink
	var err error
	unavailable := false
	if email, alias := strings.CutPrefix(in.Token, "email:"); alias {
		if len(email) > 254 || !validMailboxCredential(in.Password) {
			collectFail(w, 401)
			return
		}
		email = normEmail(email)
		// Never disclose account existence, a schedule or a frozen state before
		// verifying the independent personal password.
		l, err = readCollectLink(db.QueryRowContext(ctx, `SELECT `+collectFields+` FROM collections
            WHERE personal=1 AND state='open' AND id IN (SELECT link FROM collection_email_alias WHERE email_hash=?)
            AND EXISTS(SELECT 1 FROM users u WHERE u.id=collections.owner AND (`+effectiveMailbox+`)=?
                AND u.deleted_at=0 AND u.upload_epoch=collections.epoch)`, authx.HashToken(email), email))
		if err != nil || !l.Protected || l.Expires <= now || l.pinExpired(now) {
			unavailable = true
			l = collectLink{ID: authx.HashToken("alias/" + email), Fixed: true, Personal: true, Protected: true, PasswordHash: string(dummyBcryptHash)}
		}
	} else {
		if !validCollectHex(in.Token, 32) && !validCollectHex(in.Token, 64) {
			collectFail(w, 400)
			return
		}
		l, err = readCollectLink(db.QueryRowContext(ctx, `SELECT `+collectFields+` FROM collections WHERE token_hash=? AND personal=0 AND fixed=? AND
 EXISTS(SELECT 1 FROM users u WHERE u.id=owner AND u.deleted_at=0 AND u.upload_epoch=epoch)`, authx.HashToken(in.Token), len(in.Token) == 32))
		if err != nil || l.State != "open" || l.Expires <= now || l.pinExpired(now) {
			collectFail(w, 410)
			return
		}
	}
	if code := s.collectAttempts.verify(l, in.Password, ip, now); code != 0 {
		if code == 401 && in.Password != "" && !unavailable {
			_, _ = db.ExecContext(ctx, "DELETE FROM collection_denials WHERE at<=?", now-3600)
			_, _ = db.ExecContext(ctx, "INSERT INTO collection_denials(link,at) VALUES(?,?)", l.ID, now)
			_, _ = db.ExecContext(ctx, `INSERT INTO collection_controls(link,failures,last_denial) VALUES(?,1,?)
    ON CONFLICT(link) DO UPDATE SET failures=failures+1,last_denial=excluded.last_denial`, l.ID, now)
		}
		collectFail(w, code)
		return
	}
	if unavailable {
		collectFail(w, 401)
		return
	}
	form, err := readCollectForm(ctx, db, l.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if form.Start > now {
		httpx.WriteJSON(w, 429, map[string]any{"reason": "scheduled", "start": form.Start})
		return
	}
	var frozen int64
	if err = db.QueryRowContext(ctx, "SELECT coalesce((SELECT frozen FROM collection_controls WHERE link=?),0)", l.ID).Scan(&frozen); err != nil {
		collectFail(w, 503)
		return
	}
	if frozen > now {
		httpx.WriteJSON(w, 429, map[string]string{"reason": "frozen"})
		return
	}
	plan, p, err := s.collectPolicyFor(ctx, l.Owner)
	if err != nil || !p.Enabled {
		collectFail(w, 410)
		return
	}
	if l.Fixed {
		l.Files = p.Files
		l.Bytes = p.Bytes
		l.Submissions = p.Submissions
	}
	if err = db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM collection_account_keys WHERE link=?)", l.ID).Scan(&l.AccountManaged); err != nil {
		collectFail(w, 503)
		return
	}
	starting := r.URL.Path == "/api/collect/uploads"
	if starting && ((l.AccountManaged && in.AccountNotice != collectionNotice) || (!l.AccountManaged && in.AccountNotice != "")) {
		collectFail(w, 409)
		return
	}
	if starting {
		if !in.validUpload() {
			collectFail(w, 400)
			return
		}
		if s.replayCollectionInit(w, r, l, in) {
			return
		}
	}
	usage, err := usageForCollection(ctx, db, l.Owner, l.ID, now)
	if err != nil {
		collectFail(w, 503)
		return
	}
	remaining := min(l.Bytes, p.Bytes) - usage.LinkBytes
	count := min(l.Submissions, p.Submissions) - usage.LinkCount
	if p.BytesDay > 0 {
		remaining = min(remaining, p.BytesDay-usage.DayBytes)
	}
	if p.SubmissionsDay > 0 {
		count = min(count, p.SubmissionsDay-usage.DayCount)
	}
	if usage.Pending >= p.Concurrent {
		httpx.WriteJSON(w, 429, map[string]string{"reason": "busy"})
		return
	}
	if remaining <= 0 || count <= 0 || (!l.Fixed && usage.Open > p.Links) {
		httpx.WriteJSON(w, 429, map[string]string{"reason": "full"})
		return
	}
	st, err := s.ResolveSettingsStrict(ctx)
	if err != nil || st.MaxFileSize <= 0 || s.blobs == nil {
		collectFail(w, 503)
		return
	}
	if !starting {
		profile, err := s.collectionProfileFor(ctx, l.Owner)
		if err != nil {
			collectFail(w, 503)
			return
		}
		_, _ = db.ExecContext(ctx, `INSERT INTO collection_controls(link,opens) VALUES(?,1)
   ON CONFLICT(link) DO UPDATE SET opens=opens+1`, l.ID)
		httpx.WriteJSON(w, 200, map[string]any{"accountManaged": l.AccountManaged, "form": form, "remainingCount": count, "style": profile.collectionStyle, "title": l.Title, "description": l.Description, "files": min(p.Files, l.Files), "remaining": min(remaining, st.MaxFileSize), "maxWire": st.MaxFileSize, "expires": l.Expires, "publicKey": l.PublicKey})
		return
	}
	if in.Files > min(l.Files, p.Files) || in.Plain > remaining || in.Wire > st.MaxFileSize {
		collectFail(w, 413)
		return
	}
	if !s.collectAttempts.take("init/"+l.ID, 30, 60, now) {
		collectFail(w, 429)
		return
	}
	node, _, billable, err := s.placeUpload(ctx, l.Owner, in.Wire)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if node == "" && s.diskUsage != nil && s.blobDiskMax > 0 {
		if used, _, err := s.diskUsage(); err != nil || used >= uint64(s.blobDiskMax) {
			collectFail(w, 503)
			return
		}
	}
	a := &collectAccess{Tier: plan.ID, Remaining: 1 << 60, Daily: 1 << 60,
		Entry: collectEntry{UploadID: authx.NewID(), Link: l.ID, SessionHash: authx.HashToken(in.Session), Sealed: in.Sealed, Files: in.Files, Plain: in.Plain, Wire: in.Wire, Revision: l.Revision}}
	if billable {
		if over, err := s.overGlobalStorage(ctx, in.Wire); err != nil || over {
			collectFail(w, 503)
			return
		}
		storage, unlimited, err := s.remainingStorage(ctx, l.Owner)
		if err != nil {
			collectFail(w, 503)
			return
		}
		if !unlimited {
			a.Remaining = storage
		}
		traffic, unlimited, err := s.remainingTraffic(ctx, l.Owner)
		if err != nil {
			collectFail(w, 503)
			return
		}
		if !unlimited {
			a.Remaining = min(a.Remaining, traffic)
		}
		a.Daily, err = s.remainingDailyQuota(ctx, l.Owner)
		if err != nil {
			collectFail(w, 503)
			return
		}
	}
	ttl := st.MaxTTL
	if plan.RetentionSecs > 0 {
		ttl = min(ttl, plan.RetentionSecs)
	}
	if ttl <= 0 {
		collectFail(w, 503)
		return
	}
	row := UploadSessionRow{ID: a.Entry.UploadID, UserID: l.Owner, BlobKey: authx.RandToken(), NodeID: node, Billable: billable, EncManifest: in.Manifest, TTL: ttl, Purpose: collectionPurpose, MaxSize: in.Wire, CreatedAt: now}
	ok, err := s.store.CreateUploadSession(context.WithValue(ctx, collectContextKey{}, a), row, maxSessionsPerUser)
	if err != nil {
		collectFail(w, collectionStatus(err))
		return
	}
	if !ok {
		collectFail(w, 429)
		return
	}
	writeCollectInit(w, row.ID)
}
func (s *Service) withCollection(handler func(http.ResponseWriter, *http.Request, User)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "private, no-store")
		ctx, db, now := r.Context(), s.collectDB(), s.now().Unix()
		id, secret := r.PathValue("uploadId"), r.Header.Get("X-Collect-Session")
		if !validCollectHex(secret, 64) || !validCollectHex(id, 32) {
			collectFail(w, 404)
			return
		}
		e, err := readCollectEntry(db.QueryRowContext(ctx, "SELECT "+collectEntryFields+" FROM collection_entries WHERE upload_id=? AND session_hash=?", id, authx.HashToken(secret)))
		if err != nil && err != sql.ErrNoRows {
			collectFail(w, 503)
			return
		}
		if err != nil {
			collectFail(w, 404)
			return
		}
		if e.Committed > 0 {
			if r.Method == "POST" {
				httpx.WriteJSON(w, 200, map[string]any{"id": e.FileID, "expiresAt": e.FileExpires})
				return
			}
			collectFail(w, 404)
			return
		}
		var owner string
		if err = db.QueryRowContext(ctx, "SELECT owner FROM collections WHERE id=?", e.Link).Scan(&owner); err != nil {
			if err != sql.ErrNoRows {
				collectFail(w, 503)
				return
			}
			collectFail(w, 410)
			return
		}
		plan, err := s.planForUser(ctx, owner)
		if err != nil {
			collectFail(w, 503)
			return
		}
		a := &collectAccess{Entry: e, Tier: plan.ID}
		if r.Method != "DELETE" {
			if err = validateCollection(ctx, db, a, owner, now, false); err != nil {
				collectFail(w, collectionStatus(err))
				return
			}
		}
		r.Header.Del(uploadPipelineHeader)
		handler(w, r.WithContext(context.WithValue(ctx, collectContextKey{}, a)), User{ID: owner})
		if r.Method == http.MethodPost {
			s.collectionWake.notify(inboxWakeKey{user: owner})
			s.wakeCollectionMail()
			s.wakeCollectionPush()
		}
	}
}
func (s *Service) cancelCollection(w http.ResponseWriter, r *http.Request, u User) {
	ctx := r.Context()
	sess, ok, err := s.store.GetUploadSession(ctx, r.PathValue("uploadId"), u.ID)
	if err != nil || !ok || sess.Done || !collectionSessionAllowed(ctx, sess) {
		collectFail(w, 404)
		return
	}
	s.reapOpenUpload(ctx, sess, s.now().Unix())
	w.WriteHeader(204)
}

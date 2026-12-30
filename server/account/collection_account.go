package account

import (
	"context"
	"crypto/aes"
	gcipher "crypto/cipher"
	"crypto/ecdh"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/relayium/relayium/authx"
	"github.com/relayium/relayium/httpx"
)

// Only account-managed file collection links use this custody boundary.
// The database holds authenticated envelopes. The service, with access to
// the separately provisioned wrapping key, CAN recover their contents.
const collectionNotice = "collection-account-v1"

const collectionAccountSchema = `
CREATE TABLE IF NOT EXISTS collection_agreements(
 owner TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
 notice TEXT NOT NULL, accepted INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS collection_account_keys(
 link TEXT PRIMARY KEY REFERENCES collections(id) ON DELETE CASCADE,
 sealed BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS collection_account_config(
 singleton INTEGER PRIMARY KEY CHECK(singleton=1), fingerprint BLOB NOT NULL
);
`

const collectionLocalNotice = "collection-local-v1"

func (s *Service) collectionAgreement() string {
	if s.collectionKeys != nil {
		return collectionNotice
	}
	return collectionLocalNotice
}

func (s *Service) collectionAccepted(ctx context.Context, owner string) (bool, error) {
	var accepted bool
	err := s.collectDB().QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM collection_agreements WHERE owner=? AND notice=?)", owner, s.collectionAgreement()).Scan(&accepted)
	return accepted, err
}

// Account opt-in never changes an existing link or uploads its private key.
// The same account must explicitly accept a switch from local to managed keys.
func (s *Service) acceptCollectionAgreement(w http.ResponseWriter, r *http.Request, u User) {
	w.Header().Set("Cache-Control", "private, no-store")
	if !s.collectionBrowser(r, u) {
		collectFail(w, 403)
		return
	}
	var in struct {
		Owner, Notice string
		Accepted      bool
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1024)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil || in.Owner != u.ID || !in.Accepted || in.Notice != s.collectionAgreement() {
		collectFail(w, 400)
		return
	}
	ctx := r.Context()
	_, p, err := s.collectPolicyFor(ctx, u.ID)
	if err != nil || !p.Enabled {
		collectFail(w, 403)
		return
	}
	res, err := s.collectDB().ExecContext(ctx, "INSERT INTO collection_agreements(owner,notice,accepted) SELECT id,?,? FROM users WHERE id=? AND deleted_at=0 ON CONFLICT(owner) DO UPDATE SET notice=excluded.notice,accepted=CASE WHEN notice=excluded.notice THEN accepted ELSE excluded.accepted END", in.Notice, s.now().Unix(), u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if n, err := res.RowsAffected(); err != nil || n != 1 {
		collectFail(w, 403)
		return
	}
	w.WriteHeader(204)
}

type collectionKeyring struct{ box gcipher.AEAD }

// ConfigureCollectionKeys runs once at startup, before serving requests.
// An existing deployment must never silently fall back or create a replacement
// key when its secret mount is missing. Never log file paths or key material.
func (s *Service) ConfigureCollectionKeys(path string) error {
	db := s.collectDB()
	invalid := errors.New("file collection key unavailable or inconsistent with database")
	if db == nil {
		if path == "" {
			return nil
		}
		return invalid
	}
	if path == "" {
		var configured bool
		if err := db.QueryRow(`SELECT EXISTS(SELECT 1 FROM collection_account_config) OR EXISTS(SELECT 1 FROM collection_account_keys)`).Scan(&configured); err != nil || configured {
			return invalid
		}
		return nil
	}
	if !filepath.IsAbs(path) {
		return invalid
	}
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() != 32 || (runtime.GOOS != "windows" && info.Mode().Perm()&0077 != 0) {
		return invalid
	}
	raw, err := os.ReadFile(path)
	defer clear(raw)
	if err != nil || len(raw) != 32 || [32]byte(raw) == [32]byte{} {
		return invalid
	}
	block, err := aes.NewCipher(raw)
	if err != nil {
		return invalid
	}
	box, err := gcipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return invalid
	}
	binding := sha256.Sum256(raw)
	if _, err = db.Exec(`INSERT INTO collection_account_config(singleton,fingerprint)
 SELECT 1,? WHERE NOT EXISTS(SELECT 1 FROM collection_account_keys)
 ON CONFLICT(singleton) DO NOTHING`, binding[:]); err != nil {
		return invalid
	}
	var ok bool
	if err = db.QueryRow("SELECT fingerprint=? FROM collection_account_config WHERE singleton=1", binding[:]).Scan(&ok); err != nil || !ok {
		return invalid
	}
	s.collectionKeys = &collectionKeyring{box: box}
	return nil
}

// Keep recovery fields out of collectLink, guest APIs, dashboards and logs.
type collectionSecret struct {
	Owner      string `json:"owner"`
	Notice     string `json:"notice"`
	PrivateKey string `json:"privateKey"`
	Token      string `json:"token"`
}

func (k collectionSecret) matches(l collectLink) bool {
	if k.Owner != l.Owner || k.Notice != collectionNotice || len(k.PrivateKey) != 43 {
		return false
	}
	raw, err := base64.RawURLEncoding.Strict().DecodeString(k.PrivateKey)
	if err != nil || len(raw) != 32 {
		return false
	}
	priv, err := ecdh.X25519().NewPrivateKey(raw)
	if err != nil || base64.RawURLEncoding.EncodeToString(priv.PublicKey().Bytes()) != l.PublicKey {
		return false
	}
	if l.Fixed {
		return k.Token == ""
	}
	return validCollectHex(k.Token, 64) && authx.HashToken(k.Token) == l.InvitationHash
}

func accountBinding(l collectLink) []byte {
	b, _ := json.Marshal([]string{collectionNotice, l.Owner, l.ID, l.PublicKey, l.InvitationHash})
	return b
}
func (v *collectionKeyring) save(ctx context.Context, tx *sql.Tx, l collectLink, k collectionSecret) error {
	if v == nil || !k.matches(l) {
		return errCollectUnavailable
	}
	raw, err := json.Marshal(k)
	if err != nil {
		return err
	}
	defer clear(raw)
	sealed := v.box.Seal(nil, nil, raw, accountBinding(l))
	_, err = tx.ExecContext(ctx, "INSERT INTO collection_account_keys(link,sealed) VALUES(?,?)", l.ID, sealed)
	return err
}

// Only the same site's signed-in browser may handle the account copy.
// No device bearer token, guest invitation or upload code grants this access.
func (s *Service) collectionBrowser(r *http.Request, u User) bool {
	if site := r.Header.Get("Sec-Fetch-Site"); site != "" && site != "same-origin" {
		return false
	}
	browser, ok := s.UserFromRequest(r)
	return ok && browser.ID == u.ID
}

func (s *Service) readCollectionKeys(w http.ResponseWriter, r *http.Request, u User) {
	w.Header().Set("Cache-Control", "private, no-store")
	if s.collectionKeys == nil || !s.collectionBrowser(r, u) {
		collectFail(w, 403)
		return
	}
	var in struct {
		Owner string
		Links []string
	}
	r.Body = http.MaxBytesReader(w, r.Body, 8192)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil || len(in.Links) == 0 || len(in.Links) > 64 {
		collectFail(w, 400)
		return
	}
	if in.Owner != u.ID {
		collectFail(w, 403)
		return
	}
	for _, id := range in.Links {
		if !validCollectHex(id, 32) {
			collectFail(w, 400)
			return
		}
	}
	now := s.now().Unix()
	args := []any{u.ID, now}
	for _, id := range in.Links {
		args = append(args, id)
	}
	rows, err := s.collectDB().QueryContext(r.Context(), `SELECT c.id,c.public_key,c.token_hash,(c.fixed OR c.personal),k.sealed
 FROM collection_account_keys k JOIN collections c ON c.id=k.link
 WHERE c.owner=?1 AND ((c.state!='closed' AND c.expires>?2) OR EXISTS (
 SELECT 1 FROM collection_entries e JOIN stored_files f ON f.id=e.file_id WHERE e.link=c.id AND f.expires_at>?2))
 AND c.id IN (?`+strings.Repeat(",?", len(in.Links)-1)+")", args...)
	if err != nil {
		collectFail(w, 503)
		return
	}
	defer rows.Close()
	out := make(map[string]collectionSecret)
	for rows.Next() {
		l := collectLink{Owner: u.ID}
		var sealed []byte
		if rows.Scan(&l.ID, &l.PublicKey, &l.InvitationHash, &l.Fixed, &sealed) != nil {
			collectFail(w, 503)
			return
		}
		raw, err := s.collectionKeys.box.Open(nil, nil, sealed, accountBinding(l))
		if err != nil {
			collectFail(w, 503)
			return
		}
		var secret collectionSecret
		err = json.Unmarshal(raw, &secret)
		clear(raw)
		if err != nil || !secret.matches(l) {
			collectFail(w, 503)
			return
		}
		out[l.ID] = secret
	}
	if rows.Err() != nil {
		collectFail(w, 503)
		return
	}
	if len(out) != len(in.Links) {
		collectFail(w, 404)
		return
	}
	httpx.WriteJSON(w, 200, out)
}

func (s *Service) migrateCollectionKey(w http.ResponseWriter, r *http.Request, u User) {
	w.Header().Set("Cache-Control", "private, no-store")
	if s.collectionKeys == nil || !s.collectionBrowser(r, u) {
		collectFail(w, 403)
		return
	}
	if accepted, err := s.collectionAccepted(r.Context(), u.ID); err != nil || !accepted {
		collectFail(w, 403)
		return
	}
	var in struct {
		Revision int64
		Key      collectionSecret
	}
	r.Body = http.MaxBytesReader(w, r.Body, 2048)
	if httpx.DecodeStrictJSONBody(w, r, &in) != nil || in.Key.Owner != u.ID {
		collectFail(w, 400)
		return
	}
	ctx := r.Context()
	tx, err := s.collectDB().BeginTx(ctx, nil)
	if err != nil {
		collectFail(w, 503)
		return
	}
	defer tx.Rollback()
	l, err := readCollectLink(tx.QueryRowContext(ctx, "SELECT "+collectFields+" FROM collections WHERE owner=? AND id=?", u.ID, r.PathValue("link")))
	if err != nil {
		collectFail(w, 404)
		return
	}
	if !in.Key.matches(l) {
		collectFail(w, 400)
		return
	}
	// Bump the revision so a stale disclosure cannot admit an upload across
	// this transition. Let the owner finish any active uploads first.
	res, err := tx.ExecContext(ctx, `UPDATE collections SET revision=revision+1 WHERE owner=? AND id=? AND revision=?
 AND NOT EXISTS(SELECT 1 FROM collection_account_keys WHERE link=collections.id)
 AND NOT EXISTS(SELECT 1 FROM collection_entries e JOIN upload_sessions s ON s.id=e.upload_id WHERE e.link=collections.id AND e.committed=0 AND e.revision=collections.revision)`, u.ID, l.ID, in.Revision)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if n, err := res.RowsAffected(); err != nil || n != 1 {
		collectFail(w, 409)
		return
	}
	if s.collectionKeys.save(ctx, tx, l, in.Key) != nil || tx.Commit() != nil {
		collectFail(w, 503)
		return
	}
	w.WriteHeader(204)
}

func markAccountCollections(ctx context.Context, tx *sql.Tx, owner string, links []collectLink) error {
	if len(links) == 0 {
		return nil
	}
	rows, err := tx.QueryContext(ctx, "SELECT k.link FROM collections c JOIN collection_account_keys k ON k.link=c.id WHERE c.owner=?", owner)
	if err != nil {
		return err
	}
	defer rows.Close()
	managed := make(map[string]bool)
	for rows.Next() {
		var id string
		if err = rows.Scan(&id); err != nil {
			return err
		}
		managed[id] = true
	}
	for i := range links {
		links[i].AccountManaged = managed[links[i].ID]
	}
	return rows.Err()
}

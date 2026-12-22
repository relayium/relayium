package account

import (
	"context"
	"database/sql"
	"math"
	"net/http"

	"github.com/relayium/relayium/authx"
	"github.com/relayium/relayium/httpx"
)

// Zero belongs to legacy writers and is migrated at startup. This sentinel
// survives migration. A prior server can still revoke or shorten it on use.
const cliNeverIdle int64 = math.MaxInt64

type CLIIdlePolicy struct {
	Never    bool   `json:"never"`
	Revision string `json:"revision"`
}

// Bind confirmation to the current credential, not just the device row.
// A new login reuses the row but MUST default to 90 days again.
func idlePolicy(hash string, deadline int64) CLIIdlePolicy {
	return CLIIdlePolicy{Never: deadline == cliNeverIdle, Revision: authx.HashToken("cli-idle-v1:" + hash)}
}

const liveCLI = ` FROM cli_tokens t
 JOIN devices d ON d.id=t.device_id AND d.user_id=t.user_id
 JOIN users u ON u.id=t.user_id
 WHERE t.user_id=? AND d.kind='cli' AND u.deleted_at=0 AND t.idle_expires_at>?`

func (s *SQLiteStore) CLIIdlePolicies(ctx context.Context, user string, now int64) (map[string]CLIIdlePolicy, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT t.device_id,t.token_hash,t.idle_expires_at"+liveCLI, user, now)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make(map[string]CLIIdlePolicy)
	for rows.Next() {
		var id, hash string
		var deadline int64
		if err := rows.Scan(&id, &hash, &deadline); err != nil {
			return nil, err
		}
		out[id] = idlePolicy(hash, deadline)
	}
	return out, rows.Err()
}

func (s *SQLiteStore) SetCLIIdlePolicy(ctx context.Context, user, device, sessionHash string, desired CLIIdlePolicy, now int64) (bool, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	var hash string
	var deadline int64
	err = tx.QueryRowContext(ctx, "SELECT t.token_hash,t.idle_expires_at"+liveCLI+`
 AND t.device_id=? AND EXISTS (SELECT 1 FROM sessions WHERE id=? AND user_id=t.user_id AND revoked=0 AND expires_at>?)`,
		user, now, device, sessionHash, now).Scan(&hash, &deadline)
	if err == sql.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	current := idlePolicy(hash, deadline)
	if desired.Revision != current.Revision {
		return false, nil
	}
	if desired.Never != current.Never {
		// Restoring expiry starts a fresh window, even after 90+ idle days.
		deadline = now + cliTokenIdleTTLSeconds
		if desired.Never {
			deadline = cliNeverIdle
		}
		if _, err := tx.ExecContext(ctx, "UPDATE cli_tokens SET idle_expires_at=? WHERE token_hash=?", deadline, hash); err != nil {
			return false, err
		}
	}
	return true, tx.Commit()
}

func (s *Service) handleCLIIdlePolicy(w http.ResponseWriter, r *http.Request, u User) {
	var in struct {
		Never    *bool  `json:"never"`
		Revision string `json:"revision"`
	}
	if err := httpx.DecodeJSONBody(w, r, &in); err != nil || in.Never == nil || in.Revision == "" {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	cookie, err := r.Cookie(sessionCookie)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	policy := CLIIdlePolicy{Never: *in.Never, Revision: in.Revision}
	ok, err := s.store.SetCLIIdlePolicy(r.Context(), u.ID, r.PathValue("id"), authx.HashToken(cookie.Value), policy, s.now().Unix())
	if err != nil {
		http.Error(w, "server error", http.StatusInternalServerError)
		return
	}
	if !ok {
		http.Error(w, "credential changed or unavailable", http.StatusConflict)
		return
	}
	httpx.WriteJSON(w, http.StatusOK, policy)
}

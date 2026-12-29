package account

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"database/sql"
	"fmt"
	"math/big"
	"net/http"
	"strings"

	"github.com/relayium/relayium/authx"
	"github.com/relayium/relayium/httpx"
)

// A collection mailbox grants no login, password recovery or notification rights.
// Only a successfully verified override is stored. Without it, an already
// verified login email can be used unless another owner has bound that address.
const collectionMailboxSchema = `
CREATE TABLE IF NOT EXISTS collection_mailboxes (
 owner TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
 email TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS collection_mail_proofs (
 owner TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
 request_hash TEXT NOT NULL, proof TEXT NOT NULL,
 epoch INTEGER NOT NULL, expires INTEGER NOT NULL, remaining INTEGER NOT NULL
);
`

// Shared by the dashboard, alias activation and both guest admission paths.
// u is the current users row in the caller's query.
const effectiveMailbox = `coalesce((SELECT email FROM collection_mailboxes WHERE owner=u.id),
 CASE WHEN u.email_verified=1 AND NOT EXISTS(SELECT 1 FROM collection_mailboxes WHERE email=u.email AND owner<>u.id)
 THEN u.email ELSE '' END)`

type collectionMailbox struct {
	Owner   string `json:"owner"`
	Email   string `json:"email"`
	Bound   bool   `json:"bound"`
	Relay   bool   `json:"relay"`
	CanSend bool   `json:"canSend"`
}

type mailboxSender interface {
	SendMailboxCode(address, code string) error
}

func (m *SMTPMailer) SendMailboxCode(address, code string) error {
	const en = "Enter this code in Relayium to use this email for file collection links. It expires in 10 minutes. Never share it. If you didn't request it, ignore this email."
	const zh = "请在 Relayium 中输入此验证码，将该邮箱用于文件收集链接。验证码 10 分钟内有效，请勿转发。如非本人操作，请忽略此邮件。"
	return m.sendCollection(address, "Relayium · Collection email verification · 收件邮箱验证",
		code+"\n\n"+en+"\n\n"+zh, "<p><strong>"+code+"</strong></p><p>"+en+"</p><p>"+zh+"</p>")
}

func (m *LogMailer) SendMailboxCode(address, code string) error {
	if !m.RevealLinks {
		return errCollectUnavailable
	}
	m.logf("Local collection mailbox code for %s: %s", address, code)
	return nil
}

func (s *Service) mailboxSender() mailboxSender {
	if log, ok := s.mailer.(*LogMailer); ok && !log.RevealLinks {
		return nil
	}
	mail, _ := s.mailer.(mailboxSender)
	return mail
}

func (s *Service) mailbox(ctx context.Context, q collectQuery, owner string) (collectionMailbox, error) {
	m := collectionMailbox{Owner: owner, CanSend: s.mailboxSender() != nil}
	err := q.QueryRowContext(ctx, `SELECT `+effectiveMailbox+`,EXISTS(SELECT 1 FROM collection_mailboxes WHERE owner=u.id)
        FROM users u WHERE u.id=? AND u.deleted_at=0`, owner).Scan(&m.Email, &m.Bound)
	if !validMailbox(m.Email) {
		m.Email = ""
	}
	m.Relay = strings.HasSuffix(m.Email, "@privaterelay.appleid.com")
	return m, err
}

func validMailbox(email string) bool {
	return email != "" && len(email) <= 254 && email == normEmail(email) && strings.Count(email, "@") == 1 &&
		!strings.ContainsAny(email, " \t\r\n") && validRegistrationEmail(email)
}

type mailboxInput struct {
	Owner, Mode, Email, Request, Code string
}

func (s *Service) collectionMailboxHandler(w http.ResponseWriter, r *http.Request, u User) {
	var in mailboxInput
	if r.Method == http.MethodPost {
		r.Body = http.MaxBytesReader(w, r.Body, 2048)
		if httpx.DecodeStrictJSONBody(w, r, &in) != nil || in.Owner != u.ID {
			collectFail(w, 400)
			return
		}
		in.Email = normEmail(in.Email)
		if !validMailbox(in.Email) {
			collectFail(w, 400)
			return
		}
		switch in.Mode {
		case "start":
			s.startMailboxProof(w, r, in)
			return
		case "verify", "remove":
			if status := s.changeMailbox(r.Context(), in); status != 0 {
				collectFail(w, status)
				return
			}
		default:
			collectFail(w, 400)
			return
		}
	}
	m, err := s.mailbox(r.Context(), s.collectDB(), u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	httpx.WriteJSON(w, 200, m)
}

// The high-entropy request secret stays with the requesting client. The
// database contains neither it nor the code, including during delivery.
func mailboxProof(in mailboxInput) string {
	return authx.HashToken(strings.Join([]string{"collection-mail-v1", in.Owner, in.Email, in.Request, in.Code}, "\x00"))
}

func (s *Service) startMailboxProof(w http.ResponseWriter, r *http.Request, in mailboxInput) {
	mail := s.mailboxSender()
	if mail == nil {
		collectFail(w, 503)
		return
	}
	now := s.now().Unix()
	if !s.collectAttempts.take("mailbox/"+in.Owner, 5, 900, now) ||
		!s.collectAttempts.take("mailbox-ip/"+s.rateLimitIP(r), 20, 900, now) ||
		!s.collectAttempts.take("mailbox-target/"+authx.HashToken(canonicalEmail(in.Email)), 5, 900, now) {
		collectFail(w, 429)
		return
	}
	n, err := rand.Int(rand.Reader, big.NewInt(100000000))
	if err != nil {
		collectFail(w, 503)
		return
	}
	in.Request = authx.RandToken()
	in.Code = fmt.Sprintf("%08d", n)
	key := authx.HashToken(in.Request)
	db := s.collectDB()
	res, err := db.ExecContext(r.Context(), `INSERT INTO collection_mail_proofs(owner,request_hash,proof,epoch,expires,remaining)
 SELECT id,?,?,credential_epoch,?,5 FROM users WHERE id=? AND deleted_at=0
 ON CONFLICT(owner) DO UPDATE SET request_hash=excluded.request_hash,proof=excluded.proof,
 epoch=excluded.epoch,expires=excluded.expires,remaining=5`, key, mailboxProof(in), now+600, in.Owner)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if n, _ := res.RowsAffected(); n != 1 {
		collectFail(w, 409)
		return
	}
	if err := mail.SendMailboxCode(in.Email, in.Code); err != nil {
		_, _ = db.ExecContext(context.WithoutCancel(r.Context()), "DELETE FROM collection_mail_proofs WHERE owner=? AND request_hash=?", in.Owner, key)
		collectFail(w, 503)
		return
	}
	httpx.WriteJSON(w, 200, map[string]string{"request": in.Request})
}

func (s *Service) changeMailbox(ctx context.Context, in mailboxInput) int {
	tx, err := s.collectDB().BeginTx(ctx, nil)
	if err != nil {
		return 503
	}
	defer tx.Rollback()
	if in.Mode == "verify" {
		if !validCollectHex(in.Request, 64) || len(in.Code) != 8 {
			return 400
		}
		var proof string
		// Consume one try under the write lock. A new request, revoked session
		// epoch, expired challenge or another account cannot reuse this proof.
		err = tx.QueryRowContext(ctx, `UPDATE collection_mail_proofs SET remaining=remaining-1
 WHERE owner=? AND request_hash=? AND expires>? AND remaining>0
 AND epoch=(SELECT credential_epoch FROM users WHERE id=? AND deleted_at=0)
 RETURNING proof`, in.Owner, authx.HashToken(in.Request), s.now().Unix(), in.Owner).Scan(&proof)
		if err == sql.ErrNoRows {
			return 400
		}
		if err != nil {
			return 503
		}
		if subtle.ConstantTimeCompare([]byte(proof), []byte(mailboxProof(in))) != 1 {
			if tx.Commit() != nil {
				return 503
			}
			return 400
		}
		// Only a person who proved receipt gets a conflict response.
		var conflict bool
		err = tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE email=? AND id<>?)
 OR EXISTS(SELECT 1 FROM collection_mailboxes WHERE email=? AND owner<>?)`, in.Email, in.Owner, in.Email, in.Owner).Scan(&conflict)
		if err != nil {
			return 503
		}
		if conflict {
			return 409
		}
	}
	prev, err := s.mailbox(ctx, tx, in.Owner)
	if err != nil {
		return 503
	}
	if in.Mode == "remove" {
		if !prev.Bound || prev.Email != in.Email {
			return 409
		}
		res, err := tx.ExecContext(ctx, "DELETE FROM collection_mailboxes WHERE owner=? AND email=?", in.Owner, in.Email)
		if err != nil {
			return 503
		}
		if n, _ := res.RowsAffected(); n != 1 {
			return 409
		}
	} else if prev.Email != in.Email {
		_, err = tx.ExecContext(ctx, `INSERT INTO collection_mailboxes(owner,email) VALUES(?,?)
 ON CONFLICT(owner) DO UPDATE SET email=excluded.email`, in.Owner, in.Email)
		if err != nil {
			return 503
		}
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM collection_mail_proofs WHERE owner=?", in.Owner); err != nil {
		return 503
	}
	if prev.Email != in.Email || in.Mode == "remove" {
		// Never publish a replacement or fallback address implicitly.
		if _, err = tx.ExecContext(ctx, `UPDATE collections SET revision=revision+1 WHERE owner=? AND fixed=1 AND state<>'closed'
 AND id IN (SELECT link FROM collection_email_alias)`, in.Owner); err != nil {
			return 503
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM collection_email_alias WHERE link IN
 (SELECT id FROM collections WHERE owner=? AND fixed=1)`, in.Owner); err != nil {
			return 503
		}
	}
	if tx.Commit() != nil {
		return 503
	}
	return 0
}

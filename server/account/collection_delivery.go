package account

import (
	"context"
	"crypto/tls"
	"database/sql"
	"errors"
	"net"
	"net/http"
	"net/smtp"
	"strconv"
	"strings"
	"time"
)

// A submission has already committed when its wakeup is sent. Registration
// before the read closes the race with a submit between successive waits.
// No identifying data is sent on this connection, only a change hint.
func collectionVersion(ctx context.Context, db collectReader, owner string) (int64, error) {
	var n int64
	err := db.QueryRowContext(ctx, "SELECT version FROM collection_events WHERE owner=?", owner).Scan(&n)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	return n, err
}
func (s *Service) collectionChanges(w http.ResponseWriter, r *http.Request, u User) {
	since, err := strconv.ParseInt(r.URL.Query().Get("since"), 10, 64)
	if err != nil || since < 0 {
		collectFail(w, 400)
		return
	}
	ch, unsubscribe := s.collectionWake.subscribe(inboxWakeKey{user: u.ID})
	defer unsubscribe()
	if ch == nil {
		collectFail(w, 429)
		return
	}
	n, err := collectionVersion(r.Context(), s.collectDB(), u.ID)
	if err != nil {
		collectFail(w, 503)
		return
	}
	if n != since || awaitInboxChange(r.Context(), ch, 45) {
		w.WriteHeader(200)
		return
	}
	w.WriteHeader(204)
}

// Bound the whole exchange, including the greeting and the final reply.
// No other transactional mail shares this worker.
func (m *SMTPMailer) sendCollection(to, subject, plain, html string) error {
	return m.collectionSMTP(to, m.buildMessage(to, subject, plain, html), 20*time.Second)
}
func (m *SMTPMailer) collectionSMTP(to string, body []byte, budget time.Duration) error {
	if strings.ContainsAny(to+m.From, "\r\n") {
		return errors.New("invalid recipient")
	}
	host, _, err := net.SplitHostPort(m.Addr)
	if err != nil {
		return err
	}
	until := time.Now().Add(budget)
	dialer := net.Dialer{Deadline: until}
	conn, err := dialer.Dial("tcp", m.Addr)
	if err != nil {
		return err
	}
	defer conn.Close()
	if err = conn.SetDeadline(until); err != nil {
		return err
	}
	c, err := smtp.NewClient(conn, host)
	if err != nil {
		return err
	}
	defer c.Close()
	if yes, _ := c.Extension("STARTTLS"); yes {
		if err = c.StartTLS(&tls.Config{ServerName: host, MinVersion: tls.VersionTLS12}); err != nil {
			return err
		}
	}
	if m.Auth != nil {
		if err = c.Auth(m.Auth); err != nil {
			return err
		}
	}
	if err = c.Mail(m.From); err != nil {
		return err
	}
	if err = c.Rcpt(to); err != nil {
		return err
	}
	data, err := c.Data()
	if err != nil {
		return err
	}
	if _, err = data.Write(body); err != nil {
		return err
	}
	if err = data.Close(); err != nil {
		return err
	}
	// DATA acceptance is authoritative even if QUIT loses its response.
	_ = c.Quit()
	return nil
}

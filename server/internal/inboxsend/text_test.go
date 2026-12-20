package inboxsend

import (
	"bytes"
	"context"
	"testing"

	"github.com/relayium/relayium/internal/inbox"
	"github.com/relayium/relayium/internal/inboxmanifest"
	"github.com/relayium/relayium/internal/inboxsend/sendtest"
)

func TestInboxText(t *testing.T) {
	for _, resume := range []bool{false, true} {
		w := newWorld(t, 4<<20)
		ctx := context.Background()
		msg := []byte("第一行\n🌍 second line\n")
		req := SendRequest{To: w.target.id, Text: msg, Resumable: resume}
		if _, err := w.session().Send(ctx, req); err == nil || w.env.Faults.Hits(sendtest.KeyInit) != 0 {
			t.Fatal("unsupported receiver charged")
		}
		e := enrolWith(inbox.AutoAcceptAuto)
		e.Capabilities = append(e.Capabilities, inbox.CapTextV1)
		if _, err := w.target.client.Enrol(ctx, e); err != nil {
			t.Fatal(err)
		}
		res, err := w.session().Send(ctx, req)
		if err != nil {
			t.Fatal(err)
		}
		d := w.receive(res.TaskID)
		if d.manifest.Kind() != inboxmanifest.KindText || !bytes.Equal(d.files[""], msg) || bytes.Contains(d.blob, msg) || bytes.Contains(w.notice.Bytes(), msg) {
			t.Fatal("text delivery or confidentiality failure")
		}
		for _, b := range w.journalFiles() {
			if bytes.Contains(b, msg) {
				t.Fatal("plaintext journal")
			}
		}
	}
}
func TestInboxTextBounds(t *testing.T) {
	for _, m := range [][]byte{{}, {255}, bytes.Repeat([]byte("x"), MaxMessageBytes+1)} {
		if _, err := (SendRequest{Text: m}).plan(); err == nil {
			t.Fatal("invalid message")
		}
	}
	if _, err := (SendRequest{Text: []byte("x"), Paths: []string{"x"}}).plan(); err == nil {
		t.Fatal("mixed inputs")
	}
	if _, err := (SendRequest{Text: bytes.Repeat([]byte("x"), MaxMessageBytes)}).plan(); err != nil {
		t.Fatal(err)
	}
}

func TestInboxTextRetryAfterCapabilityLoss(t *testing.T) {
	fastBackoff(t)
	w := newWorld(t, 4<<20)
	e := enrolWith(inbox.AutoAcceptAuto)
	e.Capabilities = append(e.Capabilities, inbox.CapTextV1)
	ctx := context.Background()
	if _, err := w.target.client.Enrol(ctx, e); err != nil {
		t.Fatal(err)
	}
	stopped, cancel := cancelAt(w, atPatch, 0)
	defer cancel()
	msg := []byte("sensitive retry message")
	_, err := w.session().Send(stopped, SendRequest{To: w.target.id, Text: msg, Resumable: true})
	if err == nil {
		t.Fatal("interruption missing")
	}
	j := theRecord(t, w)
	if !j.RequiresText || bytes.Contains(spoolBytes(t, w, j.ID), msg) {
		t.Fatal("invalid protected retry state")
	}
	if _, err = w.target.client.Enrol(ctx, enrolWith(inbox.AutoAcceptAuto)); err != nil {
		t.Fatal(err)
	}
	before := len(w.env.Faults.Patches())
	if _, err = w.session().Retry(ctx, j.ID); err == nil || len(w.env.Faults.Patches()) != before {
		t.Fatal("resumed without capability")
	}
	if _, err = w.target.client.Enrol(ctx, e); err != nil {
		t.Fatal(err)
	}
	res, err := w.session().Retry(ctx, j.ID)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(w.receive(res.TaskID).files[""], msg) || w.env.Faults.Hits(sendtest.KeyInit) != 1 {
		t.Fatal("wrong retry identity")
	}
}

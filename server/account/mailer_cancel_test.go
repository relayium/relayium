package account

import (
	"context"
	"net"
	"testing"
	"time"
)

func TestSMTPHonorsCancellationDuringGreeting(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	m := NewSMTPMailer(listener.Addr().String(), "fixture@example.invalid", "", "")
	go func() { done <- m.SendAccountDeletionReminder(ctx, "test@example.invalid", 1234, "") }()
	listener.(*net.TCPListener).SetDeadline(time.Now().Add(3 * time.Second))
	c, err := listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	cancel()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("cancelled send succeeded")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("mailer still waiting after cancellation")
	}
}

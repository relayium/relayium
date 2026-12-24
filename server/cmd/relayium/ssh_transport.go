package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"path/filepath"
	"strings"
	"time"

	"github.com/relayium/relayium/internal/sshx"
	"github.com/relayium/relayium/internal/xfer"
)

func looksRemote(s string) bool {
	if filepath.VolumeName(s) != "" {
		return false
	}
	e, err := xfer.ParseEndpoint(s)
	return err != nil || e.IsRemote()
}

func validateTarget(s, identity string, port int, config string) error {
	if strings.HasPrefix(s, daemonScheme) {
		if identity != "" || port != 0 {
			return errors.New("SSH options cannot be used with relayium://")
		}
		return nil
	}
	e, err := xfer.ParseEndpoint(s)
	if err != nil || !e.IsRemote() || filepath.VolumeName(s) != "" || strings.Contains(s, "://") || strings.HasPrefix(s, "@") || strings.ContainsAny(e.Path, "\r\n\x00") {
		return errors.New("expected an SSH target [user@]host:path")
	}
	for _, part := range []string{e.User, e.Host} {
		for _, c := range part {
			if !strings.ContainsRune("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._", c) {
				return errors.New("invalid SSH host or user (use an SSH config alias for IPv6)")
			}
		}
	}
	if port < 0 || port > 65535 || config != "" {
		return errors.New("invalid SSH port or incompatible --config-dir")
	}
	return nil
}

func monitorSSH(c io.Closer) func() {
	s, ok := c.(*sshx.Session)
	if !ok {
		return func() {}
	}
	ctx, cancel := transferSignalContext()
	stop := stopSSHOnCancel(ctx, s)
	return func() { stop(); cancel() }
}

func finishSSH(c io.Closer) error {
	if s, ok := c.(*sshx.Session); ok {
		return closeBounded(s, pushStdinCloseGrace)
	}
	return c.Close()
}

// Reap the owned ssh child before returning, including on signal while blocked.
func stopSSHOnCancel(ctx context.Context, s *sshx.Session) func() {
	done := make(chan struct{})
	stop := context.AfterFunc(ctx, func() { _ = s.Abort(); close(done) })
	return func() {
		if !stop() {
			<-done
		}
	}
}

func sshSync(ctx context.Context, dest string, f syncFlags, m xfer.Manifest, paths []string, opts xfer.SendOpts, stderr io.Writer) (xfer.Report, error) {
	ep, err := xfer.ParseEndpoint(dest)
	if err != nil {
		return xfer.Report{}, err
	}
	cmd := "relayium __recv -- " + sshx.ShellQuote(ep.Path)
	if f.check {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
	}
	s, err := sshx.Dial(ep, cmd, sshx.Opts{IdentityFile: f.identity, Port: f.port})
	if err != nil {
		return xfer.Report{}, err
	}
	defer stopSSHOnCancel(ctx, s)()
	var rep xfer.Report
	if f.check {
		rep, err = xfer.CheckSync(s, len(m.Files), opts)
	} else {
		p := newSendProgress(stderr)
		opts.Progress = p.report
		rep, err = xfer.Send(s, m, paths, opts)
		p.finish()
	}
	if err != nil {
		_ = s.Abort()
		return rep, fmt.Errorf("SSH sync failed (check peer version and access): %w", err)
	}
	return rep, finishSSH(s)
}

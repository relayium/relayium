package main

import (
	"context"
	"fmt"
	"io"
	"strings"
	"time"

	"github.com/relayium/relayium/internal/sshx"
	"github.com/relayium/relayium/internal/twoway"
	"github.com/relayium/relayium/internal/xfer"
)

func runTwoWayHelper(args []string, stderr io.Writer) int {
	if len(args) != 2 || args[0] != "--" || !strings.HasPrefix(args[1], "/") {
		return 2
	}
	if err := twoway.Serve(context.Background(), helperStdio(), args[1]); err != nil {
		fmt.Fprintln(stderr, "remote sync:", termSafe(err.Error()))
		return 1
	}
	return 0
}

func runTwoWay(srcs []string, dest string, f syncFlags, stderr io.Writer) int {
	ep, err := xfer.ParseEndpoint(dest)
	if err != nil || strings.HasPrefix(dest, daemonScheme) || !strings.HasPrefix(ep.Path, "/") || len(srcs) != 1 || f.watch || f.check || f.del || f.strictDelete || len(f.excludes) > 0 || f.interval != 0 && (f.initPair || f.preview) {
		fmt.Fprintln(stderr, "use sync --two-way <dir> [user@]host:/dir [--init | --interval 1h] [--preview] [--checksum] [--trash]. Use --init once before scheduling, minimum interval 1m")
		return 2
	}
	ctx, cancel := transferSignalContext()
	defer cancel()
	opts := twoway.Options{Init: f.initPair, Preview: f.preview, Trash: f.trash, Checksum: f.checksum}
	return periodic(ctx, f.interval, func() int {
		fmt.Fprintf(stderr, "%s SSH two-way sync (preview=%t)\n", time.Now().Format(time.RFC3339), opts.Preview)
		s, err := sshx.Dial(ep, "relayium __twoway -- "+sshx.ShellQuote(ep.Path), sshx.Opts{IdentityFile: f.identity, Port: f.port})
		if err != nil {
			fmt.Fprintln(stderr, err)
			return 1
		}
		defer stopSSHOnCancel(ctx, s)()
		rep, err := twoway.Client(ctx, s, srcs[0], opts, stderr)
		if err != nil {
			_ = s.Abort()
			fmt.Fprintln(stderr, "two-way sync failed (both peers require compatible Relayium builds):", termSafe(err.Error()))
			return 1
		}
		if err = finishSSH(s); err != nil {
			fmt.Fprintln(stderr, err)
			return 1
		}
		fmt.Fprintf(stderr, "send %d (%d bytes), receive %d (%d bytes), trash %d, conflicts %d\n", rep.Sent, rep.SentBytes, rep.Received, rep.ReceivedBytes, rep.Removed, rep.Conflicts)
		if rep.Conflicts > 0 {
			return 3
		}
		return 0
	})
}

// One foreground scheduler, including failed iterations. The next interval
// starts after completion, so even long catch-up runs cannot overlap.
func periodic(ctx context.Context, interval time.Duration, once func() int) int {
	for ctx.Err() == nil {
		code := once()
		if interval == 0 && ctx.Err() == nil {
			return code
		}
		select {
		case <-ctx.Done():
			return 130
		case <-time.After(interval):
		}
	}
	return 130
}

// Command relayium-repair reconciles explicitly authorized ciphertext mirrors.
// It never opens the account database or updates ownership or billing.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"time"

	"github.com/relayium/relayium/internal/placement"
)

func run(ctx context.Context, sockets, roots []string, read string) error {
	raw, revision, err := placement.ReadPlan(ctx, sockets)
	if err != nil {
		return err
	}
	var plan placement.RepairPlan
	if json.Unmarshal(raw, &plan) != nil || !plan.Valid() {
		return placement.ErrInvalid
	}
	ctx, cancel := context.WithDeadline(ctx, time.Unix(plan.Expires, 0))
	defer cancel()
	permitted := func() bool {
		_, current, err := placement.ReadPlan(ctx, sockets)
		return err == nil && revision == current && ctx.Err() == nil && time.Now().Unix() < plan.Expires
	}
	var failed int
	for _, obj := range plan.Objects {
		if err := ctx.Err(); err != nil {
			return err
		}
		if read != "" {
			if read != obj.Digest {
				continue
			}
			f, err := obj.Verified(ctx, roots)
			if err != nil {
				return err
			}
			defer f.Close()
			if !permitted() {
				return placement.ErrInvalid
			}
			_, err = io.CopyN(os.Stdout, f, obj.Size)
			return err
		}
		if err := obj.Reconcile(ctx, roots, permitted); err != nil {
			failed++
		}
	}
	if read != "" {
		return placement.ErrInvalid
	}
	if failed != 0 {
		return errors.New("incomplete replicas")
	}
	return nil
}

func main() {
	gateways := flag.String("gateways", "", "private gateway sockets, path-list separated")
	mirrors := flag.String("mirrors", "", "private ciphertext directories, path-list separated")
	read := flag.String("read", "", "verified ciphertext digest to stream to stdout")
	every := flag.Duration("every", 0, "repeat interval, zero for one pass")
	flag.Parse()
	sockets, roots := filepath.SplitList(*gateways), filepath.SplitList(*mirrors)
	if len(sockets) == 0 || len(roots) < 2 || len(roots) > 3 || (*every != 0 && (*every < time.Second || *read != "")) {
		flag.Usage()
		os.Exit(2)
	}
	for _, root := range roots {
		if !filepath.IsAbs(root) {
			flag.Usage()
			os.Exit(2)
		}
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt)
	defer cancel()
	for {
		err := run(ctx, sockets, roots, *read)
		if err != nil {
			fmt.Fprintln(os.Stderr, "replica verification or recovery incomplete")
			if *every == 0 {
				os.Exit(1)
			}
		}
		if *every == 0 {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(*every):
		}
	}
}

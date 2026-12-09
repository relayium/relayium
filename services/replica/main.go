package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	etcd "go.etcd.io/etcd/client/v3"
)

func openMember(ep string, tc *tls.Config) (*etcd.Client, error) {
	u, err := url.Parse(ep)
	if err != nil || u.Hostname() == "" || u.User != nil || u.Path != "" || u.Fragment != "" || u.RawQuery != "" {
		return nil, errors.New("invalid member URL")
	}
	if tc == nil {
		if u.Scheme != "http" || !net.ParseIP(u.Hostname()).IsLoopback() {
			return nil, errors.New("test endpoints require HTTP on a loopback IP")
		}
	} else if u.Scheme != "https" {
		return nil, errors.New("member URL requires HTTPS")
	}
	return etcd.New(etcd.Config{Endpoints: []string{ep}, TLS: tc, DialTimeout: 2 * time.Second})
}

func run() error {
	project := flag.String("project", "", "project identifier")
	socket := flag.String("socket", "", "Unix socket inside a private directory")
	endpoints := flag.String("endpoints", "", "comma-separated etcd member URLs")
	cluster := flag.String("cluster-id", "", "expected etcd cluster ID in hexadecimal")
	ca := flag.String("ca", "", "etcd CA PEM")
	cert := flag.String("cert", "", "project etcd client certificate PEM")
	key := flag.String("key", "", "project etcd client private key PEM")
	local := flag.Bool("test-loopback", false, "allow plaintext loopback endpoints for local tests")
	flag.Parse()
	id, err := strconv.ParseUint(*cluster, 16, 64)
	if err != nil || id == 0 || !identifier.MatchString(*project) || !filepath.IsAbs(*socket) || flag.NArg() != 0 {
		return errors.New("provide a project, absolute socket path and hexadecimal cluster ID")
	}
	dir, err := os.Stat(filepath.Dir(*socket))
	if err != nil || !dir.IsDir() || dir.Mode().Perm()&0077 != 0 {
		return errors.New("socket parent must be an existing private directory (0700)")
	}
	var tc *tls.Config
	if !*local {
		pem, err := os.ReadFile(*ca)
		if err != nil {
			return err
		}
		roots := x509.NewCertPool()
		if !roots.AppendCertsFromPEM(pem) {
			return errors.New("invalid CA PEM")
		}
		pair, err := tls.LoadX509KeyPair(*cert, *key)
		if err != nil {
			return err
		}
		tc = &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: roots, Certificates: []tls.Certificate{pair}}
	}
	s := service{
		prefix: "/relayium/v1/" + *project + "/", cluster: id,
		connect: func(ep string) (*etcd.Client, error) { return openMember(ep, tc) },
	}
	defer func() {
		for _, p := range s.peers {
			p.Close()
		}
	}()
	seeds := strings.Split(*endpoints, ",")
	for _, ep := range seeds {
		client, err := s.connect(ep)
		if err != nil {
			return err
		}
		s.peers = append(s.peers, client)
	}
	l, err := net.Listen("unix", *socket)
	if err != nil {
		return err
	}
	defer l.Close()
	if err := os.Chmod(*socket, 0600); err != nil {
		return err
	}
	srv := http.Server{
		Handler: s.handler(), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second,
		WriteTimeout: 30 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16 << 10,
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	directory, err := etcd.New(etcd.Config{Endpoints: seeds, TLS: tc, DialTimeout: 2 * time.Second})
	if err != nil {
		return err
	}
	defer directory.Close()
	refreshed := make(chan struct{})
	go func() {
		defer close(refreshed)
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()
		for {
			probe, cancel := context.WithTimeout(ctx, 2*time.Second)
			s.refresh(probe, directory)
			cancel()
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()
	done := make(chan struct{})
	go func() {
		defer close(done)
		<-ctx.Done()
		grace, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		srv.Shutdown(grace)
	}()
	err = srv.Serve(l)
	stop()
	<-done
	<-refreshed
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return fmt.Errorf("serve replica: %w", err)
}
func main() {
	if err := run(); err != nil {
		log.Fatal(err)
	}
}

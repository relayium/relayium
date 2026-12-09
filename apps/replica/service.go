// Command replica exposes a project's replicated transactions over a private Unix socket.
package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	etcd "go.etcd.io/etcd/client/v3"
)

const requestTimeout = 15 * time.Second

var identifier = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,128}$`)

type change struct {
	Key      string  `json:"key"`
	Revision *int64  `json:"revision,string"`
	Value    *[]byte `json:"value,omitempty"`
	Delete   bool    `json:"delete,omitempty"`
}
type command struct {
	Changes []change `json:"changes"`
}
type receipt struct {
	Digest  string `json:"digest"`
	Applied bool   `json:"applied"`
}
type result struct {
	Applied  bool  `json:"applied"`
	Revision int64 `json:"revision,string"`
}
type service struct {
	prefix    string
	mu        sync.Mutex
	peers     []*etcd.Client
	preferred atomic.Pointer[etcd.Client]
	cluster   uint64
	connect   func(string) (*etcd.Client, error)
}

func respond(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(body)
}

// Use a single-endpoint client so Status and the transaction reach the same member.
func (s *service) status(ctx context.Context, p *etcd.Client) *etcd.StatusResponse {
	probe, cancel := context.WithTimeout(ctx, 750*time.Millisecond)
	defer cancel()
	st, err := p.Status(probe, p.Endpoints()[0])
	if err != nil || st.Header.ClusterId != s.cluster || st.Leader == 0 {
		return nil
	}
	return st
}

func (s *service) leader(ctx context.Context) (*etcd.Client, error) {
	preferred := s.preferred.Load()
	if preferred != nil {
		if st := s.status(ctx, preferred); st != nil && st.Header.MemberId == st.Leader {
			return preferred, nil
		}
	}
	s.mu.Lock()
	peers := slices.Clone(s.peers)
	s.mu.Unlock()
	for _, p := range peers {
		if p == preferred {
			continue
		}
		if st := s.status(ctx, p); st != nil && st.Header.MemberId == st.Leader {
			s.preferred.Store(p)
			return p, nil
		}
	}
	return nil, errors.New("leader unavailable")
}

// Keep a separate client for membership discovery. Data requests always go to
// a verified member of the pinned cluster, through a single-endpoint connection.
func (s *service) refresh(ctx context.Context, directory *etcd.Client) {
	members, err := directory.MemberList(ctx)
	if err != nil || members.Header.ClusterId != s.cluster {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	var peers []*etcd.Client
	var urls []string
	for _, m := range members.Members {
		if m.IsLearner {
			continue
		}
		for _, ep := range m.ClientURLs {
			if slices.Contains(urls, ep) {
				continue
			}
			var p *etcd.Client
			for _, known := range s.peers {
				if known.Endpoints()[0] == ep {
					p = known
					break
				}
			}
			if p == nil {
				p, err = s.connect(ep)
				if err != nil {
					continue
				}
			}
			peers = append(peers, p)
			urls = append(urls, ep)
		}
	}
	if len(peers) == 0 {
		return
	}
	directory.SetEndpoints(urls...)
	for _, old := range s.peers {
		if !slices.Contains(peers, old) {
			s.preferred.CompareAndSwap(old, nil)
			old.Close()
		}
	}
	s.peers = peers
}

func (s *service) handler() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /v1/keys/{key}", s.get)
	m.HandleFunc("PUT /v1/requests/{id}", s.put)
	return m
}

func (s *service) get(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("key")
	if !identifier.MatchString(key) {
		http.Error(w, "invalid key", 400)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), requestTimeout)
	defer cancel()
	p, err := s.leader(ctx)
	if err != nil {
		http.Error(w, "quorum unavailable", 503)
		return
	}
	reply, err := p.Get(ctx, s.prefix+"keys/"+key)
	if err != nil || reply.Header.ClusterId != s.cluster {
		http.Error(w, "quorum unavailable", 503)
		return
	}
	if len(reply.Kvs) == 0 {
		http.NotFound(w, r)
		return
	}
	kv := reply.Kvs[0]
	if kv.Value == nil {
		kv.Value = []byte{}
	}
	respond(w, 200, struct {
		Value    []byte `json:"value"`
		Revision int64  `json:"revision,string"`
	}{kv.Value, kv.ModRevision})
}

func (s *service) put(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	var cmd command
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 256<<10))
	decoder.DisallowUnknownFields()
	if !identifier.MatchString(id) || decoder.Decode(&cmd) != nil || decoder.Decode(&struct{}{}) != io.EOF {
		http.Error(w, "invalid command", 400)
		return
	}
	if len(cmd.Changes) == 0 || len(cmd.Changes) > 32 {
		http.Error(w, "invalid command", 400)
		return
	}
	var cmp []etcd.Cmp
	var writes []etcd.Op
	seen := map[string]bool{}
	for _, ch := range cmd.Changes {
		validRevision := ch.Revision != nil && *ch.Revision >= 0
		hasOperation := ch.Delete != (ch.Value != nil)
		if !identifier.MatchString(ch.Key) || seen[ch.Key] || !validRevision || !hasOperation {
			http.Error(w, "invalid change", 400)
			return
		}
		seen[ch.Key] = true
		key := s.prefix + "keys/" + ch.Key
		cmp = append(cmp, etcd.Compare(etcd.ModRevision(key), "=", *ch.Revision))
		if ch.Delete {
			writes = append(writes, etcd.OpDelete(key))
		} else {
			writes = append(writes, etcd.OpPut(key, string(*ch.Value)))
		}
	}
	body, _ := json.Marshal(cmd)
	hash := sha256.Sum256(body)
	digest := hex.EncodeToString(hash[:])
	rk := s.prefix + "requests/" + id
	store := func(applied bool) etcd.Op {
		b, _ := json.Marshal(receipt{digest, applied})
		return etcd.OpPut(rk, string(b))
	}
	mutation := etcd.OpTxn(cmp, append(writes, store(true)), []etcd.Op{store(false)})
	ctx, cancel := context.WithTimeout(r.Context(), requestTimeout)
	defer cancel()
	p, err := s.leader(ctx)
	if err != nil {
		http.Error(w, "retry with same request ID", 503)
		return
	}
	tx, err := p.Txn(ctx).If(etcd.Compare(etcd.Version(rk), "=", 0)).Then(mutation).Else(etcd.OpGet(rk)).Commit()
	if err != nil {
		http.Error(w, "retry with same request ID", 503)
		return
	}
	// A leadership change in flight gives an ambiguous response. The receipt makes retry safe.
	st, err := p.Status(ctx, p.Endpoints()[0])
	if err != nil || st.Header.ClusterId != s.cluster || tx.Header.ClusterId != s.cluster ||
		st.Header.MemberId != st.Leader || st.Leader != tx.Header.MemberId || st.RaftTerm != tx.Header.RaftTerm {
		http.Error(w, "retry with same request ID", 503)
		return
	}
	res := result{Revision: tx.Header.Revision}
	if tx.Succeeded {
		res.Applied = tx.Responses[0].GetResponseTxn().Succeeded
	} else {
		kv := tx.Responses[0].GetResponseRange().Kvs[0]
		var rec receipt
		if err := json.Unmarshal(kv.Value, &rec); err != nil {
			http.Error(w, "invalid stored receipt", 500)
			return
		}
		if rec.Digest != digest {
			http.Error(w, "request ID already used", 409)
			return
		}
		res = result{rec.Applied, kv.ModRevision}
	}
	status := http.StatusOK
	if !res.Applied {
		status = http.StatusPreconditionFailed
	}
	respond(w, status, res)
}

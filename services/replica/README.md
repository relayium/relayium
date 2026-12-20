# Relayium replica service

Run one gateway per application on each application host. Each gateway serves HTTP on a private Unix socket and uses an application-specific certificate to access a shared etcd v3 cluster. The application computes a change and submits the affected values with their expected revisions. The values in this service are the authoritative replicated state. Side effects in another database or a payment or email provider need their own delivery protocol.

## Run a gateway

Build with `go build -o relayium-replica .` in this directory. Provide the client URLs of several current members and the cluster ID from a trusted administrator (`etcdctl --write-out=table endpoint status` reports it in hex). The gateway refreshes the voting member list and locates the leader. After replacing every bootstrap address, update the startup configuration before restarting the gateway.

Configure etcd with authenticated peer and client TLS, client certificate authentication and etcd authorization enabled. Use a dedicated cluster CA. Give the certificate's common-name user read/write access to exactly `/relayium/v1/PROJECT/` with a prefix grant. Use separate OS identities and private socket directories for mutually untrusted applications. The certificate, socket and directory belong to that project's service account. Database files, WALs and snapshots contain plaintext application records from all projects and require cluster administrator protection.

```sh
install -d -m 700 /run/buzzio-replica
./relayium-replica -project buzzio -socket /run/buzzio-replica/api.sock \
  -endpoints https://node1:2379,https://node2:2379,https://node3:2379 \
  -cluster-id "$CLUSTER_ID_HEX" -ca cluster-ca.pem -cert buzzio.pem -key buzzio.key
```

A second program uses its own project, credentials and socket. Configure the application's HTTP client to dial its local socket. On an unclean exit, verify the old process has stopped before removing its stale socket.

## Write contract

`GET /v1/keys/{key}` performs a linearizable read. It returns a base64 value and the key's modification revision, encoded as a decimal string. A missing key returns 404. Use revision `"0"` when the key must be absent.

`PUT /v1/requests/{id}` atomically changes up to 32 distinct keys. Identifiers accept 1–128 ASCII letters, digits, underscores or hyphens. The body limit is 256 KiB. For each key supply an expected revision and either a base64 value or `"delete":true`. For example, to create an account setting containing the UTF-8 text `UTC`:

```sh
curl --unix-socket /run/buzzio-replica/api.sock \
  -X PUT http://localhost/v1/requests/signup-345 \
  -H 'Content-Type: application/json' \
  -d '{"changes":[{"key":"account-345-zone","revision":"0","value":"VVRD"}]}'
```

| HTTP status | Application behavior |
| --- | --- |
| 200 | The leader applied the quorum-committed transaction. Return success. The response includes the original commit revision. |
| 412 | At least one expected revision differed. The service recorded that result and applied zero changes. Read the current state before proposing a new command with a new ID. |
| 409 | The request ID already identifies a different command. |
| 503, timeout or lost connection | Outcome unknown. Retry with the same ID, changes and order. |
| 400 | Correct the invalid command. |

The transaction compares the project-scoped request ID and persists a receipt together with the business changes. A retry gets the original result and revision, including a previous 412. Receipts survive leadership changes and snapshots. They currently persist for the lifetime of the project. Size the etcd quota for state and receipts, and monitor disk usage.

## Membership and recovery

Start with three etcd voters. In steady state a majority is `floor(voters/2)+1`. Three, five and ten voters require two, three and six respectively. Configure a voter per independent failure domain as available. Loss of quorum makes writes unavailable. Latency and throughput depend on the nodes, disks, links and workload.

Use the cluster administrator's etcd tools for membership changes. Add one learner, start it with the existing cluster configuration returned by etcd, and promote it after catch-up. During ordinary joins etcd transfers its Raft snapshot and subsequent entries automatically. Repeat for each new voter. Applications keep their socket address throughout.

For a staged transfer with Relayium, admit a **new learner** and let that learner catch up on a staging host. Its advertised peer endpoint must route to the active instance at each stage. Stop the learner cleanly, disable restart there, and archive its entire offline `member/` directory (default internal WAL layout). This copy carries that specific learner's identity, cluster configuration, Raft position, WAL, application values and receipts. Record its cluster ID, member ID and archive SHA-256 in a trusted administrative record.

1. Transfer the immutable archive with `relayium sync --checksum learner.tar.gz relayium://destination`. Use authenticated, pinned peers and a private staging directory.
2. Verify the received SHA-256 against the administrative record. Extract the verified archive into an empty private temporary data directory on the destination filesystem. Install it by renaming that directory into its new, unused data path. An incomplete transfer stays in staging.
3. Start that same learner identity once, using its correct TLS credentials and peer configuration. Check the cluster and member IDs, confirm it caught up with writes accepted during transport, then promote it. Never start both copies of a member.

For whole-cluster recovery, export with `etcdctl snapshot save`, verify the archive and use `etcdutl snapshot restore` into fresh directories. Restore creates a new logical cluster with new membership. Fence the old cluster, provision the recovered membership and explicitly configure gateways with the recovered cluster ID. Recovery preserves state up to the backup position. [etcd membership](https://etcd.io/docs/v3.6/op-guide/runtime-configuration/) · [etcd disaster recovery](https://etcd.io/docs/v3.6/op-guide/recovery/)

## Local acceptance

With Go, Python 3, OpenSSL, tar and etcd 3.6.17 tools (`etcd`, `etcdctl`, `etcdutl`) on PATH, run from this directory:

```sh
go mod verify
go vet ./...
go build -race -o /tmp/relayium-replica .
python3 tests/tls.py /tmp/relayium-replica
python3 tests/partition.py /tmp/relayium-replica
python3 tests/cluster.py /tmp/relayium-replica --nodes 5 --relayium /path/to/relayium
python3 tests/cluster.py /tmp/relayium-replica --nodes 10 --relayium /path/to/relayium
```

The cluster tests create disposable data and identities under a private temporary directory, bind loopback ports, and run independent processes on one host. The `-test-loopback` flag permits plaintext connections exclusively to loopback IP addresses for these fixtures. Production gateways use verified TLS.

## Verified ciphertext mirror recovery

The optional `server/cmd/relayium-repair` worker takes a plan from the
`repair_manifest` key of a dedicated gateway project. Use the transaction API
above with a unique request ID and expected revision. Encode the following
JSON as the value, replacing the placeholders with a future Unix timestamp,
the trusted lowercase SHA-256 of the ciphertext, and its exact byte count.

```json
{"expires":0,"objects":[{"digest":"<64 lowercase hex digits>","size":1234}]}
```

Provision two or three independent owner-only directories. Seed at least one
with an immutable regular file named by its digest. The worker runs without
privileges. Use only sockets for the same trusted cluster and project, in
private directories. Never use an append spool or a user-writable path.

```sh
relayium-repair -gateways /run/replica/a.sock:/run/replica/b.sock \
  -mirrors /mnt/one/private:/mnt/two/private -every 5m
```

Without `-every`, one pass returns nonzero on incomplete redundancy. With
`-read DIGEST` instead, the worker streams a verified copy to stdout. Send
stdout to a private staging file and require success before use. A timeout,
lost gateway or 503 moves to the next gateway. A missing plan, malformed
response or refusal stops the pass. The worker checks the revision again
before publication and verifies the saved copy. A plan withdrawal cannot
recall a publication or read already in progress.

The original file remains intact. A verified replacement uses the suffix
`.recovered` and requires atomic hard links and directory sync. If both
names are corrupt, quarantine the bad files under operator control and
reconcile again. Allow scratch space for one object per worker. A crash may
leave private .repair-* files. Remove abandoned scratch only with workers
stopped. Expiry stops authorization. Lifecycle deletion of both names remains
the operator's responsibility. The worker does not discover production
objects, change account placement, or process billing. Rehearse with
`python3 -B tests/failover.py /absolute/path/to/gateway /absolute/path/to/relayium-repair`
and local etcd tools on PATH.

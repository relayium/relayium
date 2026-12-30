package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log"
	"mime"
	"net/http"
	"os"
	ossignal "os/signal"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/relayium/relayium/account"
	"github.com/relayium/relayium/admincmd"
	coturnwire "github.com/relayium/relayium/internal/coturnbridge/wire"
	"github.com/relayium/relayium/internal/signal"
	"github.com/relayium/relayium/internal/storage"
	"github.com/relayium/relayium/selfupdate"
)

const lanMaxPeers = 50 // LAN room peer cap (H4); tunable.

const (
	activationQueueCapacity = 256
	activationWriteTimeout  = 2 * time.Second
)

// activationIncrementer is deliberately narrower than account.Store. The
// aggregate is additive SQLite capability, not a requirement imposed on every
// account-store fake or future backend implementation.
type activationIncrementer interface {
	IncrementActivationFunnel(context.Context, string, account.ActivationStage) error
}

type activationWrite struct {
	period string
	stage  account.ActivationStage
}

// activationRecorder separates a product action from aggregate persistence.
// Record is a non-blocking bounded enqueue; one worker performs short bounded
// database calls. A full queue or write failure loses only an aggregate count,
// never the pairing action that produced it.
type activationRecorder struct {
	store  activationIncrementer
	now    func() time.Time
	logf   func(string, ...any)
	writes chan activationWrite
}

func newActivationRecorder(ctx context.Context, store activationIncrementer, now func() time.Time, logf func(string, ...any), capacity int) *activationRecorder {
	if capacity < 1 {
		capacity = 1
	}
	r := &activationRecorder{store: store, now: now, logf: logf, writes: make(chan activationWrite, capacity)}
	go r.run(ctx)
	return r
}

func (r *activationRecorder) Record(stage account.ActivationStage) {
	if r == nil || r.store == nil || !stage.Valid() {
		if r != nil && r.logf != nil {
			r.logf("activation funnel: invalid stage rejected")
		}
		return
	}
	write := activationWrite{period: r.now().UTC().Format("200601"), stage: stage}
	select {
	case r.writes <- write:
	default:
		if r.logf != nil {
			r.logf("activation funnel: stage=%s queue full", stage)
		}
	}
}

func (r *activationRecorder) run(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case write := <-r.writes:
			writeCtx, cancel := context.WithTimeout(ctx, activationWriteTimeout)
			err := r.store.IncrementActivationFunnel(writeCtx, write.period, write.stage)
			cancel()
			if err != nil && r.logf != nil {
				// Deliberately omit the database error. It can carry paths or SQL;
				// the fixed stage plus generic failure is enough for operations.
				r.logf("activation funnel: stage=%s write failed", write.stage)
			}
		}
	}
}

type activationHooks struct {
	recorder *activationRecorder
}

func logPairLifecycleWriteFailure() {
	log.Print("pairing-code lifecycle write failed; queued for retry")
}

func (h activationHooks) afterMint() {
	h.recorder.Record(account.ActivationCodeMinted)
}

func (h activationHooks) admitted(activity signal.PairActivity) {
	if activity.Opened {
		h.recorder.Record(account.ActivationRoomOpened)
	}
	if activity.Paired {
		h.recorder.Record(account.ActivationRoomPaired)
	}
}

// releaseRepo is the GitHub repo the admin release check polls for the
// newest release tag. Same repo cmd/relayium-node/update.go:23 uses for its
// own updateRepo constant.
const releaseRepo = "relayium/relayium"

// sessionTTL 是登录会话的**绝对**有效期。没有空闲超时也没有滑动续期，所以这个数字
// 就是"一枚泄漏的 cookie 还能用多久"的上限，同时也是共用设备上"忘了登出"的窗口。
// 原来是 30 天，砍到 14 天：仍然覆盖正常使用节奏（两周内至少开一次），泄漏窗口减半。
//
// 只影响**新签发**的会话——已有的行在签发时就写死了 expires_at，按原值走完；
// cookie 的 Expires 取自同一个值，两边不会脱节。
const sessionTTL = 14 * 24 * time.Hour

func newID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// acceptancePeerIDLogFormat is the one line the deterministic hook writes per
// invocation. `scripts/test/android-interop-oracle.py` parses exactly this
// shape out of the acceptance server's log, and
// `scripts/test/android-interop-oracle-test.mjs` reads this constant from this
// file, so the producer and the consumer cannot drift apart silently.
const acceptancePeerIDLogFormat = "relayium-acceptance-peer-id seq=%d id=%s"

// acceptancePeerIDGenerator installs deterministic websocket peer ids only for
// the repository's loopback acceptance server. Production keeps newID. The
// three guards are deliberately redundant: this hook controls the link-role
// ordering and must never be usable by a public or normally configured server.
//
// The deterministic branch also logs EVERY invocation through logf, one line
// per accepted websocket, with the invocation's own sequence number. The id
// list cycles, so six ids cannot tell six accepted sockets from twelve; the
// sequence can. idgen runs once per accepted /ws before any join check, so the
// count includes sockets that never joined, were refused or reconnected. The
// sequence is the atomic counter's value, so concurrent accepts may log out of
// order but never share or skip a number.
//
// The default branch (no ids configured, which is every real server) returns
// newID itself: no wrapper, no counter, and logf is never called. An unsafe or
// malformed configuration is refused before anything is logged.
func acceptancePeerIDGenerator(raw, addr, mailTransport string, releaseCheck bool, logf func(format string, args ...any)) (func() string, error) {
	if strings.TrimSpace(raw) == "" {
		return newID, nil
	}
	if !loopbackListen(addr) || releaseCheck || mailTransport != mailTransportDevLogLinks {
		return nil, fmt.Errorf("RELAYIUM_ACCEPTANCE_PEER_IDS requires a loopback listener, RELAYIUM_RELEASE_CHECK=false, and mail transport %q", mailTransportDevLogLinks)
	}
	parts := strings.Split(raw, ",")
	ids := make([]string, 0, len(parts))
	for _, part := range parts {
		id := strings.TrimSpace(part)
		decoded, err := hex.DecodeString(id)
		if err != nil || len(decoded) != 8 {
			return nil, fmt.Errorf("RELAYIUM_ACCEPTANCE_PEER_IDS entry %q must be exactly 16 hexadecimal characters", id)
		}
		ids = append(ids, id)
	}
	if len(ids) < 2 {
		return nil, errors.New("RELAYIUM_ACCEPTANCE_PEER_IDS requires at least two ids")
	}
	if logf == nil {
		return nil, errors.New("RELAYIUM_ACCEPTANCE_PEER_IDS requires a logger for its per-socket sequence")
	}
	var next atomic.Uint64
	return func() string {
		seq := next.Add(1)
		id := ids[(seq-1)%uint64(len(ids))]
		logf(acceptancePeerIDLogFormat, seq, id)
		return id
	}, nil
}

// formatDuplicateRefundEvidence is the -billing-duplicate-list summary line.
// consecutive_failures is the job's attempts counter, which counts consecutive
// failures and resets on success. liabilities_unknown=true means no complete
// inspection is recorded yet: the liability list is unknown, not empty.
// cancel_contradictions > cancel_reconfirmed means Stripe reported the duplicate
// live after it was recorded canceled. cancel_hold and hold_evidence show why
// automatic cancellation is held and its append-only history.
func formatDuplicateRefundEvidence(evidence account.DuplicateRefundEvidence) string {
	return fmt.Sprintf("billing duplicate evidence: job=%s duplicate_subscription=%s canonical_subscription=%s invoice=%s state=%s canceled=%t resolution=%s consecutive_failures=%d revision=%d liability_revision=%d liability_digest=%s manual_reason=%s has_error=%t payments=%d action=%s action_state=%s action_generation=%d discovered_at=%d liabilities_unknown=%t post_cancel_inspected=%t cancel_contradictions=%d cancel_reconfirmed=%d cancel_hold=%q hold_evidence=%s", evidence.JobID, evidence.DuplicateSubscriptionID, evidence.CanonicalSubscriptionID, evidence.InvoiceID, evidence.State, evidence.SubscriptionCanceled, evidence.Resolution, evidence.Attempts, evidence.Revision, evidence.LiabilityRevision, evidence.LiabilityDigest, evidence.ManualReason, evidence.HasError, len(evidence.Payments), evidence.ActionID, evidence.ActionState, evidence.ActionGeneration, evidence.DiscoveredAt, evidence.LiabilitiesUnknown, evidence.PostCancelInspected, evidence.CancelContradictions, evidence.CancelReconfirmed, evidence.CancelHold, evidence.HoldEvidence)
}

// splitURLs parses a comma-separated URL flag, trimming spaces and dropping empties.
func splitURLs(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}

// parseTURNRelays parses the RELAYIUM_TURN_RELAYS JSON array into a relay pool.
// A malformed value is logged and ignored (falling back to the single -turn-urls
// relay) rather than aborting startup — TURN is best-effort infrastructure.
func parseTURNRelays(s string) []account.RelayConfig {
	if strings.TrimSpace(s) == "" {
		return nil
	}
	var relays []account.RelayConfig
	if err := json.Unmarshal([]byte(s), &relays); err != nil {
		log.Printf("relayium: ignoring RELAYIUM_TURN_RELAYS — invalid JSON: %v", err)
		return nil
	}
	return relays
}

// ── the deployment health surface ───────────────────────────────────────────
//
// The route patterns, the exact success bodies and the readiness failure modes
// below are the product half of an interface relayium-ops already depends on:
// its auto-deploy path polls http://127.0.0.1:8080/readyz after every restart
// and matches the body as a whole line, and a rollback is what happens when it
// does not. They are frozen in contracts/ops-deploy-v1.json, and
// ops_deploy_contract_test.go drives THESE handlers — not a copy of them —
// against that document.
//
// Extracted from main() for exactly that reason. Nothing else changed: same
// patterns, same order of checks, same statuses, same bodies, same timeout.

// healthzPath is the liveness route. `http.ServeMux` treats a pattern with no
// trailing slash as an exact match, so /healthz/ is deliberately NOT this route.
const healthzPath = "/healthz"

// readyzPath is the readiness route the deploy path polls.
const readyzPath = "/readyz"

// healthzBody and readyzBody are written WITHOUT a trailing newline. The deploy
// poll is `curl -sf ... | grep -qx ready`, which is satisfied either way — but
// the contract freezes what is actually sent, not what a particular consumer
// happens to tolerate.
//
// They are written for every method, including HEAD. net/http then suppresses
// the entity body of a HEAD response at the server, so a HEAD probe is accepted,
// answers 200 and carries the Content-Length — and delivers no bytes. That is
// the wire behaviour, and contracts/ops-deploy-v1.json's probe.bodylessMethods
// is where it is frozen.
const healthzBody = "ok"
const readyzBody = "ready"

// readyzDatabaseTimeout bounds the readiness database ping. It is deliberately
// short: a readiness probe that blocks is indistinguishable, to the deploy
// script's own timeout, from a server that never came up.
const readyzDatabaseTimeout = 2 * time.Second

// readinessProbe is the set of dependencies /readyz consults, resolved fresh on
// every request.
//
// A nil func is the "not available" state rather than a separate flag, so the
// two ways each dependency can be unready — absent, and present but failing —
// stay the two branches they have always been.
type readinessProbe struct {
	// pingDatabase is nil when the server started without a usable database.
	pingDatabase func(ctx context.Context) error
	// blobsReady is nil when the blob store is not open.
	blobsReady func() error
}

// registerHealthRoutes installs the liveness and readiness routes on mux.
//
// probe is called once per readiness request so that dependencies wired after
// registration are still observed.
func registerHealthRoutes(mux *http.ServeMux, probe func() readinessProbe) {
	mux.HandleFunc(healthzPath, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(healthzBody))
	})
	mux.HandleFunc(readyzPath, func(w http.ResponseWriter, r *http.Request) {
		p := probe()
		if p.pingDatabase == nil {
			http.Error(w, "database unavailable", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), readyzDatabaseTimeout)
		defer cancel()
		if err := p.pingDatabase(ctx); err != nil {
			http.Error(w, "database unavailable", http.StatusServiceUnavailable)
			return
		}
		if p.blobsReady == nil {
			http.Error(w, "blob storage unavailable", http.StatusServiceUnavailable)
			return
		}
		if err := p.blobsReady(); err != nil {
			http.Error(w, "blob storage unavailable", http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(readyzBody))
	})
}

// defaultListenAddress is the central service's listen address when neither
// -addr nor RELAYIUM_ADDR overrides it. Its port is frozen in
// contracts/ops-deploy-v1.json: the deploy path's readiness poll and its
// post-restart API probe both address 127.0.0.1:8080 directly.
const defaultListenAddress = ":8080"

func main() {
	// `relayium-server admin ...` is the local, privileged admin-passkey manager
	// (server/admincmd). It is dispatched before ANYTHING else — before the .env
	// file, flag parsing, mail/billing validation, the database's full boot
	// migrations and every background job — so running it against a live
	// production database opens only the admin tables and touches nothing else.
	if len(os.Args) > 1 && os.Args[1] == "admin" {
		os.Exit(admincmd.Main(os.Args[2:], os.Stdout, os.Stderr))
	}

	// Load an optional .env file before computing flag defaults, so each flag
	// can fall back to a RELAYIUM_* variable. Precedence: explicit CLI flag >
	// real environment variable > .env file > built-in default. The .env path
	// itself comes from a real env var (it can't be in the not-yet-loaded file).
	if err := loadDotEnv(envStr("RELAYIUM_ENV_FILE", ".env")); err != nil {
		log.Printf("WARNING: read env file: %v", err)
	}

	addr := flag.String("addr", envStr("RELAYIUM_ADDR", defaultListenAddress), "listen address")
	static := flag.String("static", envStr("RELAYIUM_STATIC", "../web/dist"), "static files directory")
	dbPath := flag.String("db", envStr("RELAYIUM_DB", "relayium.db"), "SQLite database path (':memory:' for ephemeral)")
	baseURL := flag.String("base-url", envStr("RELAYIUM_BASE_URL", "http://localhost:8080"), "public base URL for links/redirects")
	googleID := flag.String("google-id", envStr("RELAYIUM_GOOGLE_ID", ""), "Google OAuth client ID")
	googleSecret := flag.String("google-secret", envStr("RELAYIUM_GOOGLE_SECRET", ""), "Google OAuth client secret")
	smtpAddr := flag.String("smtp-addr", envStr("RELAYIUM_SMTP_ADDR", ""), "SMTP host:port (empty = log magic links instead of emailing)")
	smtpFrom := flag.String("smtp-from", envStr("RELAYIUM_SMTP_FROM", "noreply@relayium.com"), "magic link From address")
	smtpUser := flag.String("smtp-user", envStr("RELAYIUM_SMTP_USER", ""), "SMTP username (set with -smtp-pass for authenticated providers; empty = unauthenticated relay)")
	smtpPass := flag.String("smtp-pass", envStr("RELAYIUM_SMTP_PASS", ""), "SMTP password (used with -smtp-user)")
	mailTransport := flag.String("mail-transport", envStr("RELAYIUM_MAIL_TRANSPORT", mailTransportAuto),
		`mail transport: "auto" (SMTP when -smtp-addr is set, otherwise a REDACTED log), "smtp" (require SMTP; refuse to boot without -smtp-addr), or "dev-log-links" (print full credential links; requires no SMTP and a literal local base URL — local development only)`)
	turnSecret := flag.String("turn-secret", envStr("RELAYIUM_TURN_SECRET", ""), "coturn static-auth-secret (empty disables TURN)")
	turnURLs := flag.String("turn-urls", envStr("RELAYIUM_TURN_URLS", ""), "comma-separated TURN URLs (e.g. turn:host:3478,turns:host:5349)")
	// 默认留空：见下面 defaultSTUNFrom 的注释——默认值不再是第三方 STUN。
	stunURLs := flag.String("stun-urls", envStr("RELAYIUM_STUN_URLS", ""), "comma-separated STUN URLs (empty: derived from -turn-urls, since coturn answers STUN on the same host:port)")
	turnRelays := flag.String("turn-relays", envStr("RELAYIUM_TURN_RELAYS", ""), `JSON array of TURN relays for the multi-relay pool, e.g. [{"id":"asia-tok","region":"asia","urls":["turn:tok:3478"],"secret":"..."}]; empty uses -turn-urls only`)
	redisAddr := flag.String("redis-addr", envStr("RELAYIUM_REDIS_ADDR", ""), "DISABLED, ignored: the direct coturn->Redis relay-byte ingest keys usage by coturn's restart-reset session id and would bill the wrong user; it stays off until a re-keyed ingest (F02) replaces it. Setting it only logs a warning at startup.")
	coturnMeteringRelays := flag.String("coturn-metering-relays", envStr("RELAYIUM_COTURN_METERING_RELAYS", ""), "coturn metering bridges allowed to report relay bytes (F02), as <relay-id>=<sha256 hex of its token>[,...]; empty disables the ingest route")
	coturnMeteringMode := flag.String("coturn-metering-mode", envStr("RELAYIUM_COTURN_METERING_MODE", account.CoturnMeteringShadow), "coturn metering ingest mode: shadow (measure only, never writes the billable ledger) or billable (needs -coturn-metering-billable-since)")
	coturnMeteringSince := flag.Int64("coturn-metering-billable-since", envInt64("RELAYIUM_COTURN_METERING_BILLABLE_SINCE", 0), "unix seconds: billable mode bills only coturn allocations first observed and first received at or after this time (no retroactive billing)")
	nodeToken := flag.String("node-token", envStr("RELAYIUM_NODE_TOKEN", ""), "fleet bootstrap bearer token for relay-node /api/nodes/* (empty disables the node API)")
	enableUserNodes := flag.Bool("enable-user-nodes", envBool("RELAYIUM_ENABLE_USER_NODES", true), "serve per-user BYO node tokens (account-bound relay/storage nodes)")
	directDownload := flag.Bool("direct-download", envBool("RELAYIUM_DIRECT_DOWNLOAD", false), "allow a user's own storage node to serve their stored downloads directly to clients that opt in (default off = central proxies everything). Fleet-hosted downloads are always proxied regardless of this flag; see docs/direct-download-deploy.md before enabling on an upgrade")
	enablePreUpload := flag.Bool("enable-preupload", envBool("RELAYIUM_ENABLE_PREUPLOAD", false), "let a sender stage encrypted files against a pairing code while its room waits for a peer (default OFF. Before a peer joins, the room's own joinability deadlines govern. Once a peer joins, that ciphertext is retained for the room owner plan's retention snapshot, clamped to 1-14 days and measured from the later of the join and the last upload byte the server committed, so a transfer that is still moving bytes is never cut off by the clock. It ends sooner in three ways: the receiver completes it (server/account/pairroom_complete.go), the owning account releases the whole room by hand (GET /api/pair-rooms, DELETE /api/pair-rooms/{id}, server/account/pairroom_owner.go), or the account is deleted. Plan for the second: only a receiver whose browser writes the files to disk itself can complete at all, so every Firefox, Safari and phone receiver saves normally and completes nothing, and those abandoned rooms are reclaimed when their retention window runs out. See server/account/pairroom.go)")
	releaseCheck := flag.Bool("release-check", envBool("RELAYIUM_RELEASE_CHECK", true), "ask GitHub hourly for the newest release and offer it in /admin (default on; sends no instance data)")
	enableGoogle := flag.Bool("enable-google", envBool("RELAYIUM_ENABLE_GOOGLE", false), "enable Google OAuth login (disabled by default)")
	enableApple := flag.Bool("enable-apple", envBool("RELAYIUM_ENABLE_APPLE", false), "enable Sign in with Apple (disabled by default)")
	appleClientIDs := flag.String("apple-client-ids", envStr("RELAYIUM_APPLE_CLIENT_IDS", ""), "comma-separated Apple aud allowlist: app Bundle ID + web Services ID")
	appleAppIDs := flag.String("apple-app-ids", envStr("RELAYIUM_APPLE_APP_IDS", ""), "comma-separated Apple appIDs (<TeamID>.<BundleID>) for the Universal Links AASA file; empty = 404")
	appleServicesID := flag.String("apple-services-id", envStr("RELAYIUM_APPLE_SERVICES_ID", ""), "Apple Services ID (web Sign in with Apple client_id)")
	appleTeamID := flag.String("apple-team-id", envStr("RELAYIUM_APPLE_TEAM_ID", ""), "Apple Team ID (client_secret issuer)")
	appleKeyID := flag.String("apple-key-id", envStr("RELAYIUM_APPLE_KEY_ID", ""), "Apple .p8 Key ID (client_secret JWT kid)")
	applePrivKeyFile := flag.String("apple-private-key-file", envStr("RELAYIUM_APPLE_PRIVATE_KEY_FILE", ""), "path to the Apple Sign in with Apple .p8 private key")
	appleDomainAssoc := flag.String("apple-domain-assoc-file", envStr("RELAYIUM_APPLE_DOMAIN_ASSOC_FILE", ""), "path to apple-developer-domain-association.txt")
	// App Store PURCHASES, which share nothing with the Sign in with Apple flags
	// above — no Team ID, no .p8, no client secret. Empty (the default) means no
	// verifier is built, and BOTH App Store routes answer 503: the authenticated
	// intake POST /api/billing/apple/transaction and Apple's own
	// POST /api/apple/notifications. Set, the file must be complete or the server
	// refuses to boot. See server/apple_store.go.
	appleStoreConfig := flag.String("apple-store-config-file", envStr("RELAYIUM_APPLE_STORE_CONFIG_FILE", ""), "path to the App Store verifier's JSON config (environment, app identities, Apple root CA file); empty = OFF, and both POST /api/billing/apple/transaction and POST /api/apple/notifications answer 503")
	appleServerIssuer := flag.String("apple-server-api-issuer-id", envStr("RELAYIUM_APPLE_SERVER_API_ISSUER_ID", ""), "App Store Server API issuer id; required with App Store billing")
	appleServerKeyID := flag.String("apple-server-api-key-id", envStr("RELAYIUM_APPLE_SERVER_API_KEY_ID", ""), "App Store Server API key id; required with App Store billing")
	appleServerKeyFile := flag.String("apple-server-api-private-key-file", envStr("RELAYIUM_APPLE_SERVER_API_PRIVATE_KEY_FILE", ""), "App Store Server API ES256 .p8 key; required with App Store billing")
	appleServerAPIProbe := flag.Bool("apple-server-api-probe", false, "probe App Store Server API credentials and TEST delivery for every configured app/environment, then exit")
	appleServerAPIProbeEnvironment := flag.String("apple-server-api-probe-environment", "all", "probe target: all, Production, or Sandbox (used only with -apple-server-api-probe)")
	enableMagic := flag.Bool("enable-magic", envBool("RELAYIUM_ENABLE_MAGIC", false), "enable email magic-link login (disabled by default)")
	adminBrowserRequiredFlag := flag.String("admin-browser-required", envStr("RELAYIUM_ADMIN_BROWSER_REQUIRED", "false"), "require a locally authorized browser profile before admin access (true/false)")
	adminLegacyTrapFlag := flag.String("admin-legacy-trap", envStr("RELAYIUM_ADMIN_LEGACY_TRAP", "false"), "permanently ban admin access for visits to retired /admin (requires custom path and IP allowlist)")
	adminAllowedIPs := flag.String("admin-allowed-ips", envStr("RELAYIUM_ADMIN_ALLOWED_IPS", ""), "admin IP allowlist; empty disables IP restriction")
	adminTrustedProxies := flag.String("admin-trusted-proxies", envStr("RELAYIUM_ADMIN_TRUSTED_PROXIES", ""), "trusted admin proxy IPs/CIDRs; empty ignores forwarded headers")
	adminPathFlag := flag.String("admin-path", envStr("RELAYIUM_ADMIN_PATH", ""), "admin console path (default /admin); keep deployment values in server configuration")
	adminUser := flag.String("admin-user", envStr("RELAYIUM_ADMIN_USER", "admin"), "admin dashboard username at /admin (defaults to 'admin')")
	// Admin sign-in is Passkey-only (docs/admin-passkeys.md). The console is
	// switched on by RELAYIUM_ADMIN_ENABLED; the two legacy secrets below are
	// still ACCEPTED so an existing host config keeps booting, but neither is
	// ever compared against anything: a non-empty legacy password only serves
	// as the "on" hint when RELAYIUM_ADMIN_ENABLED is unset, and the TOTP
	// secret is ignored without even being parsed.
	adminEnabledFlag := flag.String("admin-enabled", envStr("RELAYIUM_ADMIN_ENABLED", ""), "enable the Passkey-only admin console at /admin (true/false). Unset: enabled only when the deprecated RELAYIUM_ADMIN_PASS is non-empty")
	// The deprecated secrets are deliberately NOT used as flag defaults: a flag
	// default is printed by -h, which would echo a legacy password or TOTP
	// secret from the environment/.env to the terminal. Only their PRESENCE
	// matters (legacyAdminSecretsSet below), never their value.
	adminPass := flag.String("admin-pass", "", "DEPRECATED, never used to sign in: when RELAYIUM_ADMIN_ENABLED is unset, a non-empty value (or a non-empty RELAYIUM_ADMIN_PASS) only enables /admin (Passkey-only)")
	adminTOTPSecret := flag.String("admin-totp-secret", "", "DEPRECATED and ignored (as is RELAYIUM_ADMIN_TOTP_SECRET): admin sign-in and step-up are Passkey-only")
	genAdminTOTP := flag.Bool("gen-admin-totp", false, "REMOVED: admin TOTP no longer exists (exits with an error)")
	blobDir := flag.String("blob-dir", envStr("RELAYIUM_BLOB_DIR", "./blobs"), "directory for stored-transfer ciphertext blobs")
	maxFileSize := flag.Int64("max-file-size", envInt64("RELAYIUM_MAX_FILE_SIZE", 1<<30), "stored-transfer max single-file size in bytes (default 1 GiB)")
	nodeTrafficDefault := flag.Int64("node-traffic-default", envInt64("RELAYIUM_NODE_TRAFFIC_DEFAULT", 1<<40), "default monthly relay-traffic cap per official node in bytes, 0 = unlimited (default 1 TiB)")
	rateLimitDivisor := flag.Int("rate-limit-divisor", int(envInt64("RELAYIUM_RATE_LIMIT_DIVISOR", 1)),
		"split per-instance abuse thresholds (login lockout, /api/ice, register, /ws, pairing breaker) across N round-robin instances; leave 1 for a single instance or an IP-hash LB (see the multi-instance-state-migration doc in relayium-ops, §7.5)")
	dailyQuota := flag.Int64("daily-quota", envInt64("RELAYIUM_DAILY_QUOTA", 200<<20), "stored-transfer per-account upload quota per 24h in bytes (default 200 MiB)")
	fileTTL := flag.Int64("file-ttl", envInt64("RELAYIUM_FILE_TTL", 86400), "stored-transfer default link TTL in seconds (default 1 day)")
	// Must be >= the longest plan retention (Max = 14 days in defaultPlans), or
	// this global clamp silently caps a paying user below what their plan — and
	// the pricing page — promises. planRetentionCap narrows it per tier; this is
	// only the outer bound. NOTE: SeedSettings writes this into the settings
	// table on FIRST boot only, so on an existing deployment the admin backend's
	// value wins and has to be raised there too.
	fileTTLMax := flag.Int64("file-ttl-max", envInt64("RELAYIUM_FILE_TTL_MAX", 1209600), "stored-transfer max link TTL in seconds (default 14 days — the longest plan retention)")
	defaultRetention := flag.Int64("default-retention", envInt64("RELAYIUM_DEFAULT_RETENTION", 0),
		"stored-transfer default retention policy when an upload requests none: 0=burn, 1=ttl, 2=count")
	defaultMaxDownloads := flag.Int64("default-max-downloads", envInt64("RELAYIUM_DEFAULT_MAX_DOWNLOADS", 5),
		"stored-transfer default download-count cap used by the count retention policy (default 5)")
	maxMaxDownloads := flag.Int64("max-max-downloads", envInt64("RELAYIUM_MAX_MAX_DOWNLOADS", 100),
		"stored-transfer hard ceiling on a requested download-count cap (default 100)")
	accountGraceDays := flag.Int64("account-grace-days", envInt64("RELAYIUM_ACCOUNT_GRACE_DAYS", 30),
		"grace period in days between a self-deletion request and GC's hard purge of the account (default 30)")
	accountReminderDays := flag.Int64("account-purge-reminder-days", envInt64("RELAYIUM_ACCOUNT_PURGE_REMINDER_DAYS", 3),
		"days before purge the one-time pre-purge reminder email is sent (default 3)")
	// Deliberately long by default: the audit trail is read AFTER an incident,
	// and incidents surface late. See account.auditRetentionDefault.
	//
	// This window is NOT scoped to machine-written rows: shortening it deletes
	// ADMIN audit rows of that age too (the machine-row ceiling is the only
	// part that spares human rows). And it only takes effect at all when
	// stored transfers are enabled — GC, which runs the prune, is constructed
	// solely in that branch below.
	auditRetentionDays := flag.Int64("audit-retention-days", envInt64("RELAYIUM_AUDIT_RETENTION_DAYS", 730),
		"how long admin audit-log rows are kept, in days (default 730 = 2 years; 0 uses the built-in default); applies to ADMIN rows too, and only runs when stored transfers are enabled")
	trustedProxies := flag.String("trusted-proxies", envStr("RELAYIUM_TRUSTED_PROXIES", ""), "comma-separated CIDRs (or IPs) of reverse proxies whose X-Forwarded-For is trusted; empty (default) ignores XFF and uses the direct peer IP")
	blobDiskMax := flag.Int64("blob-disk-max", envInt64("RELAYIUM_BLOB_DISK_MAX", 0),
		"global blob-volume high-water mark in bytes; new uploads 503 once used >= this (0 disables the global soft cap)")
	stripeSecretKey := flag.String("stripe-secret-key", envStr("RELAYIUM_STRIPE_SECRET_KEY", ""), "Stripe secret API key (sk_...); empty disables billing (/api/billing/* 404)")
	stripeWebhookSecret := flag.String("stripe-webhook-secret", envStr("RELAYIUM_STRIPE_WEBHOOK_SECRET", ""), "Stripe webhook signing secret (whsec_...)")
	stripePortalConfig := flag.String("stripe-portal-config", envStr("RELAYIUM_STRIPE_PORTAL_CONFIG", ""), "required dedicated Stripe Billing Portal configuration id; plan switching disabled and cancellation at period end")
	billingHoldSecret := flag.String("billing-hold-secret", envStr("RELAYIUM_BILLING_HOLD_SECRET", ""), "HMAC secret for bounded post-deletion billing holds")
	billingDeletionRefund := flag.String("billing-deletion-refund", "", "operator-only: cancellation outbox id whose audited manual resource must be refunded, then exit")
	billingDeletionMetered := flag.String("billing-deletion-metered", "", "operator-only: cancellation outbox id whose metered subscription must be reconciled and canceled, then exit")
	billingDeletionList := flag.String("billing-deletion-list", "", "operator-only: list sanitized cancellation evidence for one outbox id, then exit")
	billingDeletionResource := flag.String("billing-deletion-resource", "", "operator-only: exact kind:id journal resource selected for -billing-deletion-refund")
	billingDeletionActor := flag.String("billing-deletion-actor", "", "operator-only: accountable actor for a manual billing refund")
	billingDeletionReason := flag.String("billing-deletion-reason", "", "operator-only: audited reason for a manual billing refund")
	billingDuplicateList := flag.String("billing-duplicate-list", "", "operator-only: list sanitized duplicate-refund evidence for one job or duplicate subscription, then exit")
	billingDuplicateRefund := flag.String("billing-duplicate-refund", "", "operator-only: resolve one durable manual duplicate refund job or subscription, then exit")
	billingDuplicateActor := flag.String("billing-duplicate-actor", "", "operator-only: accountable actor for a duplicate refund")
	billingDuplicateReason := flag.String("billing-duplicate-reason", "", "operator-only: audited reason for a duplicate refund")
	billingDuplicateExpectedLiabilityRevision := flag.Int64("billing-duplicate-expected-liability-revision", -1, "operator-only: exact liability revision printed by -billing-duplicate-list")
	billingDuplicateAutoCancel := flag.Bool("billing-duplicate-auto-cancel", envBool("RELAYIUM_BILLING_DUPLICATE_AUTO_CANCEL", true), "automatically cancel a discovered duplicate Stripe subscription (inline webhook and worker); false keeps liability inspection but never cancels")
	billingDuplicateExpectedDigest := flag.String("billing-duplicate-expected-digest", "", "operator-only: exact liability digest printed by -billing-duplicate-list")
	billingAppleLegacyList := flag.String("billing-apple-legacy-list", "", "operator-only: list sanitized recovery evidence for one supported Apple attempt id or account email, then exit")
	billingAppleLegacyRelease := flag.String("billing-apple-legacy-release", "", "operator-only: release one evidence-approved Apple attempt id or account email, then exit")
	billingAppleLegacyActor := flag.String("billing-apple-legacy-actor", "", "operator-only: accountable actor for an Apple purchase recovery")
	billingAppleLegacyReason := flag.String("billing-apple-legacy-reason", "", "operator-only: owner-approved reason for an Apple purchase recovery")
	billingAppleLegacyExpectedDigest := flag.String("billing-apple-legacy-expected-digest", "", "operator-only: exact digest printed by -billing-apple-legacy-list")
	// Deprecated and ignored: relay bandwidth is now bounded by each account's
	// per-plan monthly traffic quota (billing plans phase-1), not this global
	// allowance. Kept as an accepted-but-unused flag/env so a deployment whose
	// service unit or .env still passes -relay-monthly-free /
	// RELAYIUM_RELAY_MONTHLY_FREE keeps booting (flag.Parse fatals on an unknown
	// flag). Safe to drop from the host config at leisure.
	_ = flag.Int64("relay-monthly-free", envInt64("RELAYIUM_RELAY_MONTHLY_FREE", 0),
		"deprecated: superseded by per-plan monthly traffic quota; accepted but ignored")
	redactSecretFlagDefaults(flag.CommandLine)
	flag.Parse()
	if *stripeSecretKey != "" && *stripePortalConfig == "" {
		log.Fatal("RELAYIUM_STRIPE_PORTAL_CONFIG is required when Stripe billing is enabled")
	}
	if (*stripeSecretKey != "" || *appleStoreConfig != "") && *billingHoldSecret == "" {
		log.Fatal("RELAYIUM_BILLING_HOLD_SECRET is required when provider billing is enabled")
	}

	if *genAdminTOTP {
		log.Fatal("-gen-admin-totp was removed: admin sign-in is Passkey-only; enroll a passkey with `relayium-server admin enroll start` (docs/admin-passkeys.md)")
	}

	// Not in Go's built-in MIME table; the PWA manifest should be served as JSON.
	_ = mime.AddExtensionType(".webmanifest", "application/manifest+json")

	// Admin enablement is decided before the database opens, like the rest of
	// the config validation: a contradictory value fails every boot.
	adminPath, err := account.ResolveAdminPath(*adminPathFlag)
	if err != nil {
		log.Fatal(err)
	}
	if _, err := account.ParseAdminAccessPolicy(*adminAllowedIPs, *adminTrustedProxies); err != nil {
		log.Fatal(err)
	}
	adminBrowserRequired, err := strconv.ParseBool(*adminBrowserRequiredFlag)
	if err != nil {
		log.Fatal("invalid admin-browser-required: expected true or false")
	}
	adminLegacyTrap, err := strconv.ParseBool(*adminLegacyTrapFlag)
	if err != nil {
		log.Fatal("invalid admin-legacy-trap: expected true or false")
	}
	if err := account.ValidateAdminBrowserPolicy(adminPath, *adminAllowedIPs, adminLegacyTrap); err != nil {
		log.Fatal(err)
	}
	legacyPass, legacyTOTP := legacyAdminSecretsSet(*adminPass, *adminTOTPSecret)
	adminEnabled, adminNotes, err := resolveAdminEnabled(*adminEnabledFlag, legacyPass, legacyTOTP)
	if err != nil {
		log.Fatalf("%v", err)
	}
	for _, n := range adminNotes {
		log.Print(n)
	}

	// Mail transport is resolved here, for the same reason: a contradictory
	// mail configuration must be a failed boot on every startup, not a surprise
	// the first time someone asks for a password reset. The plan is also what
	// authorizes plaintext links, so it is decided once, before anything else
	// can read the flags.
	mailCfg, err := planMail(*mailTransport, *smtpAddr, *smtpFrom, *smtpUser, *baseURL)
	if err != nil {
		log.Fatalf("mail: %v", err)
	}
	log.Print(mailCfg.Summary)
	for _, w := range mailCfg.Warnings {
		log.Print(w)
	}

	// Web Sign in with Apple's .p8 key must parse at boot, not on the first
	// login attempt — a broken key should never ship a login button that 500s.
	var applePrivKey *ecdsa.PrivateKey
	if *applePrivKeyFile != "" {
		raw, err := os.ReadFile(*applePrivKeyFile)
		if err != nil {
			log.Fatalf("apple: reading private key file %q: %v", *applePrivKeyFile, err)
		}
		applePrivKey, err = account.LoadApplePrivateKey(raw)
		if err != nil {
			log.Fatalf("apple: parsing private key %q: %v", *applePrivKeyFile, err)
		}
	}
	if *enableApple && *appleServicesID != "" {
		var missing []string
		if *appleTeamID == "" {
			missing = append(missing, "RELAYIUM_APPLE_TEAM_ID")
		}
		if *appleKeyID == "" {
			missing = append(missing, "RELAYIUM_APPLE_KEY_ID")
		}
		if applePrivKey == nil {
			missing = append(missing, "RELAYIUM_APPLE_PRIVATE_KEY_FILE")
		}
		if len(missing) > 0 {
			log.Fatalf("apple: web Sign in with Apple requires %s", strings.Join(missing, ", "))
		}
		// The web id_token's aud is the Services ID; verifyAppleIDToken checks it
		// against AppleClientIDs. Without this, /api/auth/methods reports apple:true
		// and boot succeeds, but every web login fails at callback with "aud not in
		// allowlist" — a broken button that only fails once a real user tries it.
		allowed := false
		for _, id := range splitURLs(*appleClientIDs) {
			if id == *appleServicesID {
				allowed = true
				break
			}
		}
		if !allowed {
			log.Fatal("apple: RELAYIUM_APPLE_SERVICES_ID must be included in RELAYIUM_APPLE_CLIENT_IDS")
		}
	}

	// App Store transaction verification, read and BUILT here — for the same
	// reason as the .p8 above, and one more. A trust file that is missing, a
	// bundle id that is a typo or an environment that is spelled "production"
	// must fail on every startup, not on the first purchase; and the deployment
	// that discovers it must not be the one whose customer has already paid.
	// Nothing is installed yet: the account service does not exist here, and the
	// verifier only reaches it below (appleStore.install). An unconfigured
	// deployment — every current one — gets the zero value and no verifier at
	// all, which is what keeps POST /api/billing/apple/transaction on 503.
	appleStore, err := loadAppleStore(*appleStoreConfig)
	if err != nil {
		// The message already names the rule and the file; it is not wrapped
		// again here, because a boot failure is read in a hurry.
		log.Fatalf("%v", err)
	}
	var appleSubscriptionAPI *account.AppleServerAPIClient
	if appleStore.verifier != nil {
		if *appleServerIssuer == "" || *appleServerKeyID == "" || *appleServerKeyFile == "" {
			log.Fatal("App Store billing requires RELAYIUM_APPLE_SERVER_API_ISSUER_ID, RELAYIUM_APPLE_SERVER_API_KEY_ID, and RELAYIUM_APPLE_SERVER_API_PRIVATE_KEY_FILE")
		}
		raw, readErr := os.ReadFile(*appleServerKeyFile)
		if readErr != nil {
			log.Fatalf("apple: reading App Store Server API key: %v", readErr)
		}
		key, keyErr := account.LoadApplePrivateKey(raw)
		if keyErr != nil {
			log.Fatalf("apple: parsing App Store Server API key: %v", keyErr)
		}
		appleSubscriptionAPI, err = account.NewAppleServerAPIClient(account.AppleServerAPIConfig{IssuerID: *appleServerIssuer, KeyID: *appleServerKeyID, PrivateKey: key}, appleStore.verifier)
		if err != nil {
			log.Fatalf("apple: App Store Server API configuration: %v", err)
		}
	}
	if *appleServerAPIProbe {
		if appleSubscriptionAPI == nil || len(appleStore.probeApps) == 0 {
			log.Fatal("apple probe: App Store verifier, API credentials, and at least one app are required")
		}
		selected, selectErr := account.ParseAppleProbeEnvironment(*appleServerAPIProbeEnvironment)
		if selectErr != nil {
			log.Fatalf("apple probe: %v", selectErr)
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Duration(len(appleStore.probeApps)*len(appleStore.verifier.Environments()))*2*time.Minute)
		defer cancel()
		if err := appleSubscriptionAPI.ProbeTestNotificationsFor(ctx, appleStore.probeApps, selected, os.Stdout); err != nil {
			log.Fatalf("apple probe: %v", err)
		}
		return
	}

	// X-Forwarded-For is only trusted from configured reverse proxies; otherwise
	// the direct peer IP is authoritative (see signal.IPExtractor). welcome.ip
	// reports that exact value; LAN rooms (signal.RoomKey) and abuse limits
	// derive an IPv4-address or IPv6-/64 key from it.
	trustedNets, err := parseTrustedProxies(*trustedProxies)
	if err != nil {
		log.Fatalf("%v", err)
	}
	ipx := signal.NewIPExtractor(trustedNets)
	// Loopback is always trusted (same-host reverse proxy); additional non-loopback
	// proxy CIDRs come from -trusted-proxies. Logged so a misconfigured deployment
	// (real client IPs showing as the proxy address) is diagnosable from the boot log.
	log.Printf("client-IP: X-Forwarded-For trusted from loopback + %d configured proxy CIDR(s)", len(trustedNets))

	// Short external codes resolve to fresh opaque, in-memory room generations.
	// The registry exists before the WebSocket observer is built, so that
	// observer can never encounter an uninitialized resolver.
	// Every background loop runs on bg's context, so a graceful shutdown can stop
	// them (and briefly wait for them) before the database is closed under them.
	bg := newBackgroundGroup()
	pairReg := signal.NewPairRegistry(signal.CodeTTLSeconds, func() int64 { return time.Now().Unix() })
	// The type assertion inside SetPairCodes is what installs relay attribution
	// in production, and a failed assertion is SILENT — issuance would simply
	// go back to recyclable code-shaped tokens, which is the billing bug the
	// whole mechanism exists to remove. Assert it here, against the concrete
	// value production actually passes, so wrapping pairReg in anything that
	// does not carry attribution is a compile error rather than a quiet
	// downgrade discovered from a metering report.
	var _ account.RelayAttribution = pairReg
	bg.Go(func(ctx context.Context) { pairReg.Run(ctx, time.Minute) })
	hub := signal.NewHub()
	// Pre-upload lifecycle hook. A pairing code whose sender staged files while
	// waiting has ciphertext bound to it with a five-minute join deadline, and the
	// only trustworthy witness that somebody actually joined is this server's own
	// view of the room — see account.Service.MarkPairRoomJoined for why a client
	// claim is not acceptable here.
	//
	// Held behind an atomic because /ws is registered before the account service
	// exists (and the service does not exist at all when the database is down, in
	// which case a code room simply has no pre-uploaded ciphertext to bind). The
	// observer runs on the connection's read goroutine, so the actual work is
	// handed to a goroutine: a database write must never delay a peer's join.
	var pairJoined atomic.Pointer[func(code string)]
	var pairActivity atomic.Pointer[func(activity signal.PairActivity)]
	// Renewal grants. Held behind an atomic for the same reason pairJoined is:
	// /ws is registered before the account service exists, and with the
	// database down there is no issuer to renew against — in which case a
	// relayed transfer simply runs out its credential and ends truthfully,
	// exactly as it does today.
	var grants atomic.Pointer[signal.GrantRegistry]
	peerIDGenerator, err := acceptancePeerIDGenerator(envStr("RELAYIUM_ACCEPTANCE_PEER_IDS", ""), *addr, *mailTransport, *releaseCheck, log.Printf)
	if err != nil {
		log.Fatal(err)
	}
	handle := signal.ServeWSHooked(hub, peerIDGenerator, signal.WSHooks{
		Join: func(room, id string, peers int, members []string) {
			// The registry verifies both the six digits and this mint's opaque room
			// generation. An old socket left in a reused code's prior room is inert.
			// owner and tag come back from the SAME read, so the grant opened below
			// can never be frozen against a generation these digits have since left.
			code, owner, tag, activity, current := pairReg.ObserveAdmittedRoomAttrib(room, peers)
			if !current {
				return
			}
			if fn := pairActivity.Load(); fn != nil {
				// Non-blocking bounded enqueue only; no database operation runs on
				// the WebSocket connection's join goroutine.
				(*fn)(activity)
			}
			if peers < 2 {
				return // the first admitted socket is not a pair-room lifecycle join
			}
			// Renewal authority is frozen HERE, on the admission that first made
			// this room hold two, from the membership the hub captured under the
			// lock that admitted it. Only on the Paired transition: a later
			// re-observation must never re-point authority at a replacement that
			// took a slot a departure freed.
			if activity.Paired {
				if g := grants.Load(); g != nil {
					g.Open(room, owner, tag, members)
				}
			}
			if fn := pairJoined.Load(); fn != nil {
				go (*fn)(code)
			}
		},
		Leave: func(room, id string) {
			// A frozen member's socket going away ends the grant immediately and
			// irreversibly. A reconnect arrives with a new server-stamped id, so
			// it is a different member — the same conclusion the clients reach
			// from their own established identity.
			if g := grants.Load(); g != nil {
				g.Depart(room, id)
			}
		},
		Renew: func(room, id string, req signal.RenewRequest) {
			if g := grants.Load(); g != nil {
				g.Request(room, id, req)
			}
		},
	})
	// Per-IP concurrent /ws connection cap (H4). Acquired after the room is
	// resolved and before the websocket upgrade; released when the handler returns.
	ipConns := signal.NewIPConnLimiter()
	// Global concurrent /ws connection cap (L8), independent of client IP: the
	// per-IP cap above stops one address from hogging the server, but an
	// attacker who rotates source IPs gets a fresh budget from every new one,
	// and nothing bounded the sum. See signal.maxGlobalConns for the derivation.
	//
	// Deliberately NOT wrapped in account.PerInstanceThreshold like the rate
	// limiters below: dividing reconstructs a correct global figure only for
	// something that resets over a time window, so round-robin skew averages
	// out every cycle (see PerInstanceThreshold's doc). A live concurrency
	// gauge has no window to average over — a connection opened on instance A
	// simply stays counted there for its whole (possibly hours-long) lifetime,
	// so an unlucky run of routing could park one instance well above n/N with
	// nothing to correct it. IPConnLimiter above is the same kind of gauge and
	// is likewise never divided; this follows that precedent. The tradeoff:
	// in a round-robin multi-instance deployment this cap is enforced
	// per-process rather than truly globally (each instance can independently
	// admit up to maxGlobalConns), so the effective ceiling is instances ×
	// maxGlobalConns. sticky/IP-hash routing (the deployment's recommended
	// setup per PerInstanceThreshold's doc) avoids this entirely, and even
	// round-robin still bounds the total to a small multiple of the intended
	// figure rather than leaving it unbounded.
	globalConns := signal.NewGlobalConnLimiter()

	// Short codes for cross-network realtime rendezvous. Minting one requires a
	// signed-in account: POST /api/pair resolves a session cookie (web) or a CLI
	// bearer token, so the code has an owner to attribute relay usage to (see
	// pairUser and the route registration below). JOINING the code's room is
	// anonymous — the receiver signs in nowhere, it just presents the code to
	// /ws?code= and /api/ice?code=. A code is exactly signal.CodeLen decimal
	// digits (signal.CodeAlphabet), so every client can offer a numeric keypad
	// and the copy can say "six digits" without listing an alphabet. Note this is
	// NOT the same six digits as the SAS: the code admits you to the room, the
	// SAS authenticates the peer keys.
	// Pure in-memory — works even if the DB is unavailable.
	// TTL 是 signal.CodeTTLSeconds（5 分钟），理由写在那个常量上；导出成常量是因为
	// CLI 的报错文案要照着说「有效 5 分钟」，行为和文案必须取自同一个来源。
	// div lowers the per-instance thresholds below for a round-robin multi-instance
	// deployment; 1 (the default, and correct for a single instance or an IP-hash
	// LB) leaves them unchanged. See account.PerInstanceThreshold / spec §7.5.
	div := *rateLimitDivisor
	pairLimiter := signal.NewRateLimiter(account.PerInstanceThreshold(10, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { pairLimiter.Run(ctx, time.Minute) })
	// Separate limiter for /ws code-join attempts. The budget and the reasoning
	// live on wsJoinPerIPPerMinute (wsroute.go), next to the handler that spends
	// it; it is deliberately the same figure as iceLimiter below.
	wsCodeLimiter := signal.NewRateLimiter(account.PerInstanceThreshold(wsJoinPerIPPerMinute, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { wsCodeLimiter.Run(ctx, time.Minute) })
	// Global (non-per-IP) breaker on INVALID pairing-code join attempts: sheds
	// brute-force load and signals attacks. It never affects valid-code joins —
	// which is also why it is not a ceiling on guessing (see GuessBreaker).
	// The breaker is global (not per-IP), so IP-hash routing can't consolidate it
	// across instances — dividing its trip threshold is the main use of the divisor.
	guessBreaker := signal.NewGuessBreaker(account.PerInstanceThreshold(200, div), time.Minute, 30*time.Second, func() int64 { return time.Now().Unix() })
	// H1: /api/ice pairing-code → TURN-credential endpoint. Per-endpoint REQUEST
	// cap, 5/min/IP — same figure as the /ws request cap so neither endpoint is
	// the looser path for repeated-request load.
	iceLimiter := signal.NewRateLimiter(account.PerInstanceThreshold(5, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { iceLimiter.Run(ctx, time.Minute) })
	// The cross-endpoint cap on how many DIFFERENT codes one address may try.
	// ONE object, wired into both /ws (below) and /api/ice (SetCodeGuessLimiter):
	// they are two halves of a single validity oracle, and while each held its own
	// budget an attacker who split guesses between them got the sum — about 10
	// candidates a minute from one address against a 1e6 code space, twice the
	// number the design claimed. Sharing the object is the fix; do not give either
	// endpoint its own. Per-process, like every limiter here (see
	// PerInstanceThreshold for the multi-instance caveat).
	codeGuessBudget := signal.NewCodeGuessLimiter(account.PerInstanceThreshold(pairingGuessesPerIPPerMinute, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { codeGuessBudget.Run(ctx, time.Minute) })
	// H2a: register endpoint (email-bomb + Sybil surface). 5/min/IP.
	registerLimiter := signal.NewRateLimiter(account.PerInstanceThreshold(5, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { registerLimiter.Run(ctx, time.Minute) })

	// Admin passkey */begin: 10/min/IP is generous for a human (one begin per
	// login) yet caps a begin-flood that would otherwise fill the ceremony table.
	passkeyBeginLimiter := signal.NewRateLimiter(account.PerInstanceThreshold(10, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { passkeyBeginLimiter.Run(ctx, time.Minute) })

	// Browser OAuth starts (Google, Apple web): each writes a ten-minute
	// server-side state row. 20/min/IP leaves room for a human retrying while
	// capping a single-source flood; the store adds a global outstanding budget.
	oauthStartLimiter := signal.NewRateLimiter(account.PerInstanceThreshold(20, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { oauthStartLimiter.Run(ctx, time.Minute) })

	// Blob downloads are proxied through central, so bound the per-IP request rate
	// on the public /api/files/{id}/blob endpoint. 120/min/IP is generous for a
	// human (or a resuming multi-GET download of one big file) yet blunts a single
	// source hammering a public link to amplify central egress. Metering (charged
	// to the file owner) is the primary cap; this is defence-in-depth against a
	// burst before the eventually-consistent traffic gate reacts.
	downloadLimiter := signal.NewRateLimiter(account.PerInstanceThreshold(120, div), time.Minute, func() int64 { return time.Now().Unix() })
	bg.Go(func(ctx context.Context) { downloadLimiter.Run(ctx, time.Minute) })

	store, dbErr := account.OpenSQLite(*dbPath)
	if dbErr != nil && dbOpenFailureIsFatal(*baseURL) {
		// A public (https) deployment without its database is not "degraded", it
		// is broken: accounts, billing and stored transfers are all gone while
		// the process stays up, so systemd never restarts it. Exit non-zero and
		// let Restart=on-failure retry. A local/dev run keeps the LAN-only mode.
		log.Fatalf("open db: %v (base URL %q is a public deployment; refusing to run without the database)", dbErr, *baseURL)
	}
	if *billingAppleLegacyList != "" {
		if dbErr != nil || store == nil {
			log.Fatal("Apple legacy purchase evidence: database unavailable")
		}
		evidence, err := account.ListAppleLegacyPurchaseRecoveryEvidence(context.Background(), store, *billingAppleLegacyList)
		if err != nil {
			log.Fatalf("Apple legacy purchase evidence: %v", err)
		}
		log.Printf("Apple purchase recovery evidence: attempt=%s bundle=%s product=%s state=%s continuation=%q recovery_shape=%s app_instance_bound=%t arm_bound=%t authority_environment=%q authority_epoch=%d subjects=%d sources=%d renewals=%d external_subjects=%d incidents=%d eligible=%t blockers=%v digest=%s", evidence.AttemptID, evidence.BundleID, evidence.ProductID, evidence.AttemptState, evidence.ContinuationState, evidence.RecoveryShape, evidence.AppInstanceBound, evidence.ArmBound, evidence.AuthorityEnvironment, evidence.AuthorityEpoch, evidence.SubjectCount, evidence.SourceCount, evidence.RenewalCount, evidence.ExternalSubjectCount, evidence.IncidentCount, evidence.Eligible, evidence.Blockers, evidence.Digest)
		return
	}
	if *billingAppleLegacyRelease != "" {
		if dbErr != nil || store == nil {
			log.Fatal("Apple legacy purchase release: database unavailable")
		}
		result, err := account.ReleaseAppleLegacyPurchase(context.Background(), store, *billingAppleLegacyRelease, *billingAppleLegacyActor, *billingAppleLegacyReason, *billingAppleLegacyExpectedDigest)
		if err != nil {
			log.Fatalf("Apple legacy purchase release: %v", err)
		}
		log.Printf("Apple purchase recovery release: attempt=%s recovery_shape=%s next_authority_epoch=%d status=succeeded", result.AttemptID, result.Shape, result.Epoch)
		return
	}
	if *billingDuplicateList != "" {
		if dbErr != nil || store == nil {
			log.Fatal("billing duplicate list: database unavailable")
		}
		evidence, err := account.ListDuplicateRefundEvidence(context.Background(), store, *billingDuplicateList)
		if err != nil {
			log.Fatalf("billing duplicate list: %v", err)
		}
		log.Print(formatDuplicateRefundEvidence(evidence))
		for _, liability := range evidence.Liabilities {
			log.Printf("billing duplicate invoice: invoice=%s status=%s amount_paid=%d manual_reason=%s payments=%d", liability.InvoiceID, liability.Status, liability.AmountPaid, liability.ManualReason, len(liability.Payments))
			for _, payment := range liability.Payments {
				log.Printf("billing duplicate payment: invoice=%s invoice_payment=%s type=%s payment_intent=%s payment_record=%s charge=%s amount=%d refunded=%d", liability.InvoiceID, payment.InvoicePaymentID, payment.PaymentType, payment.PaymentIntentID, payment.PaymentRecordID, payment.ChargeID, payment.AmountPaid, payment.AmountRefunded)
			}
		}
		return
	}
	if *billingDuplicateRefund != "" {
		if dbErr != nil || store == nil || *stripeSecretKey == "" {
			log.Fatal("billing duplicate refund: database or Stripe unavailable")
		}
		result, err := account.ResolveDuplicateRefund(context.Background(), store, account.NewStripeClient(*stripeSecretKey, *stripeWebhookSecret, *stripePortalConfig), *billingDuplicateRefund, *billingDuplicateActor, *billingDuplicateReason, *billingDuplicateExpectedLiabilityRevision, *billingDuplicateExpectedDigest)
		if err != nil {
			log.Fatalf("billing duplicate refund: %v", err)
		}
		log.Printf("billing duplicate refund: action=%s state=%s", result.ActionID, result.State)
		return
	}
	if *billingDeletionList != "" {
		if dbErr != nil || store == nil {
			log.Fatalf("billing deletion list: database unavailable")
		}
		evidence, err := account.ListBillingDeletionManualEvidence(context.Background(), store, *billingDeletionList)
		if err != nil {
			log.Fatalf("billing deletion list: %v", err)
		}
		log.Printf("billing deletion evidence: outbox=%s subject=%s generation=%d state=%s cutoff=%d resources=%d", evidence.OutboxID, evidence.SubjectID, evidence.Generation, evidence.State, evidence.CreatedAt, len(evidence.Resources))
		for _, resource := range evidence.Resources {
			log.Printf("billing deletion resource: kind=%s id=%s status=%s created=%d manual=%t terminal=%t", resource.Kind, resource.ID, resource.Status, resource.ProviderCreatedAt, resource.Manual, resource.Terminal)
		}
		return
	}
	if *billingDeletionRefund != "" {
		if dbErr != nil || store == nil {
			log.Fatalf("billing deletion refund: database unavailable")
		}
		if *stripeSecretKey == "" {
			log.Fatal("billing deletion refund: Stripe is not configured")
		}
		result, err := account.ResolveBillingDeletionRefund(context.Background(), store, account.NewStripeClient(*stripeSecretKey, *stripeWebhookSecret, *stripePortalConfig), *billingDeletionRefund, *billingDeletionResource, *billingDeletionActor, *billingDeletionReason)
		if err != nil {
			log.Fatalf("billing deletion refund: %v", err)
		}
		log.Printf("billing deletion refund: action=%s refund=%s status=%s", result.ActionID, result.RefundID, result.Status)
		return
	}
	if *billingDeletionMetered != "" {
		if dbErr != nil || store == nil || *stripeSecretKey == "" {
			log.Fatal("billing deletion metered reconciliation: database or Stripe unavailable")
		}
		if err := account.ResolveBillingDeletionMetered(context.Background(), store, account.NewStripeClient(*stripeSecretKey, *stripeWebhookSecret, *stripePortalConfig), *billingDeletionMetered, *billingDeletionResource, *billingDeletionActor, *billingDeletionReason); err != nil {
			log.Fatalf("billing deletion metered reconciliation: %v", err)
		}
		log.Printf("billing deletion metered reconciliation: outbox=%s resource=%s status=succeeded", *billingDeletionMetered, *billingDeletionResource)
		return
	}
	// Checked only now, after every operator command above has exited: those
	// use authenticated Stripe API calls and never verify a webhook, so they
	// keep working on a host that has not been given the signing secret.
	if err := stripeServingConfigError(*stripeSecretKey, *stripeWebhookSecret); err != nil {
		log.Fatal(err)
	}
	var readyBlobs *storage.DiskStore

	mux := http.NewServeMux()
	var adminTrapGuard func(http.Handler) http.Handler
	// Liveness and readiness. The bodies, statuses, exact route patterns and the
	// two-second database bound are frozen in contracts/ops-deploy-v1.json,
	// because the production deploy path polls /readyz and treats anything else
	// as a failed release. The closure is read PER REQUEST, not captured once:
	// readyBlobs is still nil here and is assigned further down, so a probe that
	// snapshotted it would report "blob storage unavailable" forever.
	registerHealthRoutes(mux, func() readinessProbe {
		probe := readinessProbe{}
		if dbErr == nil && store != nil {
			probe.pingDatabase = store.Ping
		}
		if readyBlobs != nil {
			probe.blobsReady = readyBlobs.Ready
		}
		return probe
	})
	mux.HandleFunc("/ws", wsRoute{
		reqLimiter:   wsCodeLimiter,
		guessBudget:  codeGuessBudget,
		guessBreaker: guessBreaker,
		ipx:          ipx,
		validate:     pairReg.Validate,
		resolvePair:  pairReg.RoomFor,
		globalConns:  globalConns,
		ipConns:      ipConns,
		handle:       handle,
		lanMaxPeers:  lanMaxPeers,
	}.handler())
	if dbErr != nil {
		// /api/pair mints cross-network pairing codes owned by a logged-in user, so
		// without accounts it is simply not registered — LAN transfer is unaffected.
		log.Printf("WARNING: open db: %v — account features disabled; LAN transfer unaffected", dbErr)
	} else {
		// The ONLY production construction of a link-revealing LogMailer. Its
		// RevealLinks value comes from the validated plan above, never from a
		// flag read here — see planMail for the three conditions that must hold
		// together before it can be true.
		var mailer account.Mailer = &account.LogMailer{Log: log.Default(), RevealLinks: mailCfg.RevealLinks}
		if mailCfg.UseSMTP {
			mailer = account.NewSMTPMailer(*smtpAddr, *smtpFrom, *smtpUser, *smtpPass)
		}
		acct := account.NewService(store, mailer, account.Config{
			RateLimitDivisor:     div,
			BaseURL:              *baseURL,
			CollectionVAPID:      os.Getenv("RELAYIUM_COLLECTION_VAPID_KEY"),
			SessionTTL:           sessionTTL,
			MagicTTL:             15 * time.Minute,
			VerifyTTL:            24 * time.Hour,
			ResetTTL:             time.Hour,
			GoogleClientID:       *googleID,
			GoogleSecret:         *googleSecret,
			GoogleRedirect:       *baseURL + "/api/auth/google/callback",
			STUNURLs:             defaultSTUNFrom(splitURLs(*stunURLs), splitURLs(*turnURLs)),
			TURNURLs:             splitURLs(*turnURLs),
			TURNSecret:           *turnSecret,
			TURNRelays:           parseTURNRelays(*turnRelays),
			TURNCredTTL:          turnCredTTL,
			EnableGoogle:         *enableGoogle,
			EnableApple:          *enableApple,
			AppleClientIDs:       splitURLs(*appleClientIDs),
			AppleServicesID:      *appleServicesID,
			AppleTeamID:          *appleTeamID,
			AppleKeyID:           *appleKeyID,
			AppleRedirect:        *baseURL + "/api/auth/apple/web/callback",
			ApplePrivateKey:      applePrivKey,
			AppleDomainAssocFile: *appleDomainAssoc,
			EnableMagic:          *enableMagic,
			AdminUser:            *adminUser,
			AdminEnabled:         adminEnabled,
			AdminPath:            adminPath,
			AdminBrowserRequired: adminBrowserRequired,
			AdminLegacyTrap:      adminLegacyTrap,
			AdminAllowedIPs:      *adminAllowedIPs,
			AdminTrustedProxies:  *adminTrustedProxies,
			MaxFileSize:          *maxFileSize,
			NodeTrafficDefault:   *nodeTrafficDefault,
			DailyQuota:           *dailyQuota,
			DefaultTTL:           *fileTTL,
			MaxTTL:               *fileTTLMax,
			DefaultRetention:     *defaultRetention,
			DefaultMaxDownloads:  *defaultMaxDownloads,
			MaxMaxDownloads:      *maxMaxDownloads,
			AccountGraceDays:     *accountGraceDays,
			AccountReminderDays:  *accountReminderDays,
			NodeToken:            *nodeToken,
			EnableUserNodes:      *enableUserNodes,
			StripeSecretKey:      *stripeSecretKey,
			StripeWebhookSecret:  *stripeWebhookSecret,
			StripePortalConfig:   *stripePortalConfig,
			BillingHoldSecret:    *billingHoldSecret,
			ReleaseCheck:         *releaseCheck,

			DisableBillingDuplicateAutoCancel: !*billingDuplicateAutoCancel,
		})
		if err := acct.ConfigureCollectionKeys(os.Getenv("RELAYIUM_COLLECTION_KEY_FILE")); err != nil {
			log.Fatal(err)
		}
		// Device-IP retention is an account privacy obligation, not a stored-file
		// feature, so it runs even if blob storage (and its GC) is disabled.
		bg.Go(func(ctx context.Context) { acct.RunDeviceIPPruner(ctx, time.Minute) })
		activation := newActivationRecorder(bg.ctx, store, time.Now, log.Printf, activationQueueCapacity)
		activationHook := activationHooks{recorder: activation}
		observeActivity := activationHook.admitted
		pairActivity.Store(&observeActivity)
		if *stripeSecretKey != "" {
			if err := acct.ValidateStripeCatalog(context.Background()); err != nil {
				log.Fatalf("Stripe catalog preflight: %v", err)
			}
		}
		// The live pairing-code registry, whole. Two things need it, and they need
		// to be looking at the SAME object:
		//
		//   - /api/ice resolves an anonymous code to its owner so it can hand out
		//     TURN credentials for it — otherwise code transfers are STUN-only and
		//     fail across strict NATs.
		//   - the pre-upload lifecycle keeps a code alive for as long as the room
		//     it names is joinable, and takes it away when that room is void. A
		//     code that expired on its own five-minute mint TTL while its upload
		//     was still running would leave ciphertext behind a credential nobody
		//     can present (server/account/pairroom.go, syncPairCode).
		// It carries a THIRD thing, and it carries it in this one call on
		// purpose: the relay attribution index (signal/attrib.go), which names
		// what a credential's bytes are billed as for as long as anything can
		// still report them — well past the point where those six digits have
		// been minted again for somebody else. Wiring it separately would make
		// "forgot the second call" a silent downgrade to recyclable code-shaped
		// tokens in production, which is the billing bug it exists to remove.
		// TestProductionWiringIssuesTaggedAttribution pins that this call alone
		// is enough.
		acct.SetPairCodes(pairReg)

		// Renewal: a legitimately paired transfer may ask for a fresh relay
		// credential instead of being forced to re-pair when its first hour
		// runs out. Everything that decides WHO may ask lives in the grant
		// registry; everything that decides WHETHER the account may have
		// another hour is acct.RenewRelayGrant, and every one of its gates
		// fails closed.
		//
		// Replies are delivered through the hub, so a peer that left between
		// the request and the answer is simply not there to send to — the hub
		// resolves the target under its own lock and drops the frame. Nothing
		// here holds a reference to a socket.
		grantReg := signal.NewGrantRegistry(
			turnCredTTL,
			func() int64 { return time.Now().Unix() },
			acct.RenewRelayGrant,
			func(room, peerID string, data json.RawMessage) {
				hub.Relay(room, signal.Envelope{Type: signal.TypeICEGrant, To: peerID, Data: data})
			},
			// The current continuous credential segment for a generation —
			// its first and latest expiry in one snapshot — so a grant created
			// on the paired admission inherits what /api/ice already handed
			// out, and anchors its rate floor to the EARLIEST of it.
			pairReg.IssuedSegmentForTag,
			// Attribution retention for an ACCEPTED round only. Deliberately
			// not the issuer's own notification: that fires before anything
			// decides to publish, and would extend the authority the decision
			// is judged against.
			pairReg.RetainTag,
		)
		// The initial /api/ice credentials count towards a grant's life too: a
		// grant has to know the ACTUAL latest expiry for its generation, and the
		// first pair of credentials is issued before — or after — the two peers
		// ever meet. Without this a freshly paired room would look like it had
		// nothing to renew.
		pairReg.SetIssuedObserver(grantReg.NoteIssued)
		grants.Store(grantReg)
		// One sweep loop, no timer per grant: it retires grants whose last
		// credential has expired. Departures are handled synchronously by the
		// Leave hook, so this only has to catch the lapsed ones.
		bg.Go(func(ctx context.Context) { grantReg.Run(ctx, time.Minute) })

		// Pre-upload (staging ciphertext against a waiting code) is opt-in and off
		// by default: turning it on is a standing storage commitment, not a
		// half-built feature. Both feature-specific exits are built and tested.
		//
		// Receiver completion stays the authoritative end of a joined room: its
		// ciphertext goes when the receiver completes it (pairroom_complete.go),
		// when the account releases the room (pairroom_owner.go), or when the
		// account is deleted. Only a receiver whose browser writes files to disk
		// itself may complete, so every Firefox, Safari and phone receiver saves
		// its files and completes nothing.
		//
		// Those rooms are no longer held forever. A joined room also carries the
		// owner plan's retention snapshot as a deadline, refreshed by genuine
		// committed upload progress (server/account/pairroom.go,
		// pairRoomJoinedExpiry), so a transfer that is still moving bytes is never
		// cut off by the clock while an abandoned room is reclaimed when its
		// retention window runs out. The commitment is bounded by that window.
		acct.SetPreUpload(*enablePreUpload)
		if *enablePreUpload {
			log.Printf("pairing-code pre-upload: ENABLED - a joined room's ciphertext is retained for the room owner plan's retention snapshot, and genuine upload progress refreshes that deadline; it goes sooner when its receiver completes it, when the account releases the room (DELETE /api/pair-rooms/{id}), or when the account is deleted. Receivers that cannot write files to disk themselves (Firefox, Safari, phones) save normally and complete nothing, so those abandoned rooms are reclaimed when their retention window runs out")
		}
		// Now that the lifecycle owner exists, let the /ws join observer above
		// reach it. Bounded context: this is a background write, and a stuck
		// database must not leave a goroutine per join alive forever.
		//
		// The failure is REPORTED here rather than swallowed inside the account
		// layer, and it is not the end of the matter: MarkPairRoomJoined queues an
		// observation it could not persist, the retry loop below finishes it, and
		// until it does the room is not voided on the deadline it should already
		// have shed. The websocket join itself is never affected — the peers are
		// connected either way; what is at stake is only the ciphertext staged for
		// them.
		markJoined := func(code string) {
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			if err := acct.MarkPairRoomJoined(ctx, code); err != nil {
				logPairLifecycleWriteFailure()
			}
		}
		pairJoined.Store(&markJoined)
		// Short ticker, not the ten-minute GC: a queued join holds its code's only
		// room slot until it lands, and the room it belongs to is held out of every
		// void path meanwhile. Nothing expires the observation itself (see
		// pairJoinQueue), so this is about landing it promptly, not beating a clock.
		//
		// Started whatever -enable-preupload says, on purpose. The queue only ever
		// receives an entry when a room exists to be joined, so with the feature off
		// this is a map read every fifteen seconds — and a queue that can fill with
		// no drainer running is worth a great deal more than that. It also keeps
		// rooms opened before the flag was turned OFF from losing their joins.
		bg.Go(func(ctx context.Context) { acct.RunPairJoinRetries(ctx, 15*time.Second) })
		acct.SetClientIP(ipx.IP) // H3: trusted-proxy-aware observed client IP
		acct.SetRateLimitIP(ipx.RateLimitKey)
		acct.SetICELimiter(iceLimiter)
		// The same object the /ws route holds: one distinct-code budget per IP
		// across both validity oracles, not one per endpoint.
		acct.SetCodeGuessLimiter(codeGuessBudget)
		acct.SetGuessBreaker(guessBreaker) // shared /ws breaker: /api/ice feeds it, /ws sheds on it
		acct.SetRegisterLimiter(registerLimiter)
		acct.SetPasskeyBeginLimiter(passkeyBeginLimiter)
		acct.SetOAuthStartLimiter(oauthStartLimiter)
		acct.SetDownloadLimiter(downloadLimiter)
		acct.SetDirectDownload(*directDownload)
		// The App Store verifier, if one was configured. Installed HERE, after
		// everything it depends on has already been read and validated: by this
		// point a broken configuration has long since ended the process, so the
		// only two outcomes left are a service with a fully-built verifier and a
		// service that never heard of one. There is no partially-activated state
		// to reason about, and no order in which a purchase could be verified
		// against half a configuration.
		appleStore.install(acct)
		if appleSubscriptionAPI != nil {
			acct.SetAppleSubscriptionReconciler(appleSubscriptionAPI)
			bg.Go(func(ctx context.Context) { acct.RunAppleSubscriptionReconciler(ctx, 15*time.Minute) })
		}
		// Notification retention is account storage maintenance, not blob-storage
		// maintenance. Keep it outside the stored-transfers branch so deployments
		// that deliberately disable file storage still bound completed Apple
		// subscription identifiers. Unfinished work is never age-pruned.
		appleNotificationPruner := &account.AppleNotificationPruner{
			Store: store,
			Now:   func() int64 { return time.Now().Unix() },
			Log:   log.Default(),
		}
		bg.Go(func(ctx context.Context) { appleNotificationPruner.Run(ctx, 10*time.Minute) })
		// /api/pair requires a logged-in owner: the receiver still joins the code
		// room anonymously via /ws?code= and /api/ice?code=, but minting a
		// cross-network rendezvous code needs an account for attribution. The
		// owner may authenticate with a session cookie (web) or a CLI bearer
		// token — pairUser accepts either.
		//
		// acct.PairMintRefusal is B3's gate (server/account/pairmint.go): an owner
		// whose monthly combined traffic allowance is spent gets no code, because
		// with that meter empty BOTH cross-network paths are closed to them and the
		// digits would name a rendezvous they cannot complete. It runs here rather
		// than only on the choose screen because this is the authoritative place —
		// the Web preflight can be stale by the time the button is clicked, and a
		// CLI/bearer client never asks it. It fails OPEN on a read error.
		mux.Handle("POST /api/pair", acct.CSRFGuard(signal.PairHandler(pairReg, pairLimiter, ipx, pairUser(acct), acct.PairMintRefusal, activationHook.afterMint)))
		// Relay-node register/heartbeat: bearer-authenticated (not cookie/CSRF),
		// so mounted directly on the root mux like /api/pair above. No-op when
		// NodeToken is unset.
		acct.RegisterNodeRoutes(mux)
		if disk, derr := storage.NewDiskStore(*blobDir); derr != nil {
			log.Printf("WARNING: open blob dir %q: %v — stored transfers disabled", *blobDir, derr)
		} else {
			readyBlobs = disk
			acct.SetBlobStore(disk)
			// M3b: global disk soft cap over the blob volume (0 = disabled).
			if *blobDiskMax > 0 {
				blobPath := *blobDir
				acct.SetDiskGuard(func() (uint64, uint64, error) { return storage.DiskUsage(blobPath) }, *blobDiskMax)
				log.Printf("global blob-disk soft cap: 503 once %d bytes used on %s volume", *blobDiskMax, blobPath)
			}
			// Sweep temp files orphaned by a crash mid-Put (write→rename); the GC
			// never reaps these. Anything older than an hour can't be an in-flight
			// upload, so it is safe to delete at startup.
			if removed, cerr := disk.CleanupTemp(time.Hour); cerr != nil {
				log.Printf("WARNING: cleanup orphaned temp blobs: %v", cerr)
			} else if removed > 0 {
				log.Printf("cleaned up %d orphaned temp blob(s)", removed)
			}
			if err := acct.SeedSettings(context.Background()); err != nil {
				log.Printf("WARNING: seed settings: %v", err)
			}
			if err := acct.SeedPlans(context.Background()); err != nil {
				log.Printf("WARNING: seed plans: %v", err)
			}
			if err := acct.MigrateFreeTrafficCap(context.Background()); err != nil {
				log.Printf("WARNING: migrate free traffic cap: %v", err)
			}
			gc := &account.GC{
				Store:          store,
				Blobs:          disk,
				Now:            func() int64 { return time.Now().Unix() },
				Log:            log.Default(),
				BlobFor:        acct.BlobForNode,
				Mailer:         mailer,
				ReminderWindow: acct.ReminderWindowSeconds,
				ReactivateLink: acct.IssueReactivateLink,
				ReapSessions:   acct.ReapPendingUploads,
				SweepPairRooms: acct.SweepPairRooms,
				AuditRetention: *auditRetentionDays * 86400,
			}
			bg.Go(func(ctx context.Context) { gc.Run(ctx, 10*time.Minute) })
			// Placement's other precondition. Node liveness comes from the
			// heartbeat, which travels node→central; blob writes travel
			// central→node. A node with its blob port shut satisfies the first
			// and fails the second, so without this it keeps being handed
			// uploads that can only ever 500.
			prober := &account.StorageProber{
				Store: store,
				Now:   time.Now,
				Probe: acct.ProbeNodeStorage,
				Log:   log.Default(),
			}
			bg.Go(func(ctx context.Context) { prober.Run(ctx, 2*time.Minute) })
			log.Printf("stored transfers enabled: blobs in %s", *blobDir)
		}
		if *releaseCheck {
			// Printed unconditionally, because this ships to self-hosters and it
			// changes what their server does on the network. It reads a public API
			// and uploads nothing about the instance; what GitHub can observe is
			// this machine's egress IP asking on a timer.
			//
			// It names api.github.com, which is the host actually contacted
			// (selfupdate's defaultAPIBase) — NOT github.com, which is only the
			// download host and is never reached by this poller. The stated
			// purpose of this line is to let a self-hoster act on it, and an
			// egress allowlist built from the wrong hostname fails closed: the
			// check silently never succeeds and /admin quietly says it has never
			// checked. It also says "at startup and then hourly", because
			// ReleaseChecker.Run checks once immediately and central restarts on
			// every deploy — "hourly" undercounts the requests it will see.
			log.Printf("release check enabled: asking api.github.com at startup and then hourly for the newest %s release, to offer it in /admin. "+
				"No instance data is sent. Set RELAYIUM_RELEASE_CHECK=false to turn it off.", releaseRepo)
			checker := &account.ReleaseChecker{
				Store: store,
				Now:   time.Now,
				Latest: func(ctx context.Context) (string, error) {
					// Per-check deadline. selfupdate.DefaultHTTPClient sets NO
					// blanket Client.Timeout on purpose — it is tuned for
					// multi-MB archive downloads and bounds only the fast phases
					// (connect, TLS, time-to-first-byte) — so a server that
					// sends headers and then stalls the body wedges this call
					// forever, and Run calls CheckOnce SERIALLY: the poller
					// never ticks again and the panel silently stops updating.
					// This request is a few hundred bytes of JSON, so a deadline
					// on the whole request is right here even though it would
					// be wrong for a download.
					ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
					defer cancel()
					return selfupdate.LatestTag(ctx, selfupdate.Options{Repo: releaseRepo})
				},
				Log: log.Default(),
			}
			bg.Go(func(ctx context.Context) { checker.Run(ctx, time.Hour) })
		}
		// The direct coturn->Redis ingest is deliberately inert: see
		// guardCoturnRedisMetering. The flag stays parseable so an existing
		// unit file or env keeps booting; it just no longer starts anything.
		guardCoturnRedisMetering(*redisAddr, log.Printf)
		// The re-keyed coturn ingest (F02): a dedicated, metering-only route.
		// Misconfiguration stops startup rather than running a billing ingest
		// in an unintended mode.
		if h, err := coturnMeteringRoute(acct, *coturnMeteringRelays, *coturnMeteringMode, *coturnMeteringSince); err != nil {
			log.Fatalf("coturn metering: %v", err)
		} else if h != nil {
			mux.Handle("POST "+coturnwire.Path, h)
			log.Printf("coturn metering ingest enabled at %s (mode %s)", coturnwire.Path, *coturnMeteringMode)
		}
		mux.Handle("/api/", acct.Routes())
		acct.RegisterAdmin(mux)
		adminTrapGuard = acct.AdminLegacyTrapGuard
		acct.RegisterDevicePage(mux) // GET /device on the root mux (see RegisterDevicePage)

		if *stripeSecretKey != "" {
			// Periodic safety net for a MISSED customer.subscription.deleted webhook:
			// Stripe stops retrying an undeliverable event after ~3 days, which would
			// leave a canceled user on a paid plan forever. This sweep downgrades any
			// Stripe-paid user whose subscription no longer exists on Stripe. Webhooks
			// remain the primary, immediate path; this is the eventual-consistency net.
			bg.Go(func(ctx context.Context) {
				t := time.NewTicker(6 * time.Hour)
				defer t.Stop()
				for {
					acct.ReconcileStripeSubscriptions(ctx)
					acct.ReconcileBillingCancellations(ctx)
					acct.DiscoverStripeDuplicates(ctx) // enqueue-only (N-0930-11); the worker below acts
					acct.ReconcileDuplicateRefunds(ctx)
					select {
					case <-ctx.Done():
						return
					case <-t.C:
					}
				}
			})
		}
	}

	// Universal Links / Sign in with Apple domain association. A more specific
	// pattern than "/", so it wins over the SPA fallback. Dormant (404) until
	// RELAYIUM_APPLE_APP_IDS is set.
	// Release mirror for hosts that cannot reach github.com (see release_mirror.go).
	mux.HandleFunc("GET "+mirrorPrefix, handleReleaseMirror)
	mux.HandleFunc("GET /.well-known/apple-app-site-association", appleAppSiteAssociation(splitURLs(*appleAppIDs)))
	mux.HandleFunc("GET /.well-known/apple-developer-domain-association.txt", appleDomainAssociation(*appleDomainAssoc))

	mux.Handle("/", spaHandler(*static))

	// Hash the SPA's inline scripts once at startup so the CSP can drop
	// 'unsafe-inline' from script-src without a per-request nonce on the static
	// shell (which is served as a plain file). Recomputed from the built files,
	// so a Vite rebuild never silently breaks the policy.
	spaHashes := spaScriptHashes(*static)
	var rootHandler http.Handler = mux
	if adminTrapGuard != nil {
		rootHandler = adminTrapGuard(rootHandler)
	}

	// Explicit timeouts instead of http.ListenAndServe's unbounded defaults.
	// ReadHeaderTimeout caps the request-header read phase, which is the Slowloris
	// surface, and — crucially — stops applying once /ws is hijacked into a
	// long-lived WebSocket, so it can't sever active transfers. IdleTimeout
	// reaps keep-alive connections that go silent. We deliberately set no
	// ReadTimeout/WriteTimeout: those cover the whole request/response and would
	// kill open WebSockets mid-session (the ping/pong keepalive in the WS handler
	// detects dead peers instead).
	srv := &http.Server{
		Addr:              *addr,
		Handler:           securityHeaders(spaHashes, rootHandler),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	warnInsecureCookieConfig(*baseURL, *addr)
	log.Printf("relayium signaling server listening on %s", *addr)
	stopCtx, stopSignals := ossignal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stopSignals()
	go func() {
		// After the first signal, restore default handling: a second SIGTERM or
		// Ctrl-C kills at once instead of waiting out the drain.
		<-stopCtx.Done()
		stopSignals()
	}()
	var closeStore func() error
	if dbErr == nil && store != nil {
		closeStore = store.Close
	}
	if err := serveUntilStopped(stopCtx, srv, bg, closeStore, shutdownDrainTimeout, backgroundStopTimeout, log.Printf); err != nil {
		log.Fatal(err)
	}
}

// shutdownDrainTimeout bounds how long a SIGTERM waits for in-flight HTTP
// requests (chunk appends, finalizes, webhooks) before their connections are
// closed. The production unit (relayium-ops deploy/relayium.service) sets no
// TimeoutStopSec, so systemd's default of 90 s applies before SIGKILL; the
// drain plus backgroundStopTimeout plus the store close stays well below it.
// It is deliberately NOT maxAppendLifetime (10 min): a deploy must not wait
// that long, and an append cut here keeps the bytes it already wrote (they are
// fsynced; the blob size is the resume authority).
const shutdownDrainTimeout = 20 * time.Second

// backgroundStopTimeout bounds the wait for background loops to return after
// their context is cancelled. A loop mid-sweep that ignores its context is
// abandoned after this, and the store is closed under it.
const backgroundStopTimeout = 5 * time.Second

// dbOpenFailureIsFatal reports whether a database open failure must end the
// process. A public deployment (https base URL — the same signal the cookie
// Secure flag keys on) exits so its supervisor restarts it; a local run keeps
// the LAN-transfer-only degraded mode.
func dbOpenFailureIsFatal(baseURL string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(baseURL)), "https://")
}

// backgroundGroup owns the process's long-running background loops: one
// cancellable context for all of them and a WaitGroup to wait for them.
type backgroundGroup struct {
	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup
}

func newBackgroundGroup() *backgroundGroup {
	ctx, cancel := context.WithCancel(context.Background())
	return &backgroundGroup{ctx: ctx, cancel: cancel}
}

// Go runs f on its own goroutine with the group's context.
func (b *backgroundGroup) Go(f func(ctx context.Context)) {
	b.wg.Add(1)
	go func() {
		defer b.wg.Done()
		f(b.ctx)
	}()
}

// stop cancels every loop and waits up to timeout for them to return. It
// reports whether they all did.
func (b *backgroundGroup) stop(timeout time.Duration) bool {
	b.cancel()
	done := make(chan struct{})
	go func() {
		b.wg.Wait()
		close(done)
	}()
	t := time.NewTimer(timeout)
	defer t.Stop()
	select {
	case <-done:
		return true
	case <-t.C:
		return false
	}
}

// httpServer is the part of *http.Server the shutdown sequence drives.
type httpServer interface {
	ListenAndServe() error
	Shutdown(ctx context.Context) error
	Close() error
}

// serveUntilStopped serves until the listener fails or stop is done, then shuts
// down in dependency order: stop accepting and drain in-flight requests (bounded
// by drain, then force-closed), cancel and briefly wait for background loops,
// and finally close the store — exactly once, after nothing should still be
// writing. A listener failure (port in use, …) is returned for a non-zero exit;
// a signal-initiated stop returns nil, so a clean shutdown exits 0 even when
// the drain had to be cut short (that is logged, not escalated: the stop was
// asked for).
func serveUntilStopped(stop context.Context, srv httpServer, bg *backgroundGroup, closeStore func() error,
	drain, bgWait time.Duration, logf func(string, ...any)) error {
	served := make(chan error, 1)
	go func() { served <- srv.ListenAndServe() }()
	select {
	case err := <-served:
		// The listener itself failed; nothing was served to drain.
		bg.cancel()
		return err
	case <-stop.Done():
	}
	logf("shutdown: signal received; draining in-flight requests for up to %s", drain)
	ctx, cancel := context.WithTimeout(context.Background(), drain)
	defer cancel()
	if err := srv.Shutdown(ctx); err != nil {
		logf("shutdown: drain incomplete (%v); closing remaining connections", err)
		_ = srv.Close()
	}
	if err := <-served; err != nil && !errors.Is(err, http.ErrServerClosed) {
		logf("shutdown: server: %v", err)
	}
	if !bg.stop(bgWait) {
		logf("shutdown: background loops still running after %s; closing the store anyway", bgWait)
	}
	if closeStore != nil {
		if err := closeStore(); err != nil {
			logf("shutdown: close store: %v", err)
		}
	}
	logf("shutdown: complete")
	return nil
}

// secretBearingFlags are flags whose default is read from the environment or
// .env and can carry a credential. -h prints a flag's DefValue, so for these
// the DISPLAYED default is blanked. Only that help metadata changes: the
// flag's Value (what the server actually uses) and the precedence explicit
// flag > env > .env > built-in are untouched. Non-secret defaults (listen
// address, limits, URLs) stay visible. redis-addr is listed because a Redis
// URL can embed a password, even though the ingest it configures is disabled.
var secretBearingFlags = []string{
	"smtp-pass", "google-secret", "turn-secret", "turn-relays", "node-token",
	"stripe-secret-key", "stripe-webhook-secret", "billing-hold-secret", "redis-addr",
	// The deprecated admin secrets already default to "" (never env-derived);
	// listed so a future edit cannot quietly reintroduce the R5 leak.
	"admin-pass", "admin-totp-secret", "admin-path", "admin-allowed-ips", "admin-trusted-proxies",
}

// redactSecretFlagDefaults blanks the help-display default of every
// secretBearingFlags entry registered on fs. It must run after the flags are
// defined and before fs.Parse; it never reads or changes a flag's value.
func redactSecretFlagDefaults(fs *flag.FlagSet) {
	for _, name := range secretBearingFlags {
		if f := fs.Lookup(name); f != nil {
			f.DefValue = ""
		}
	}
}

// legacyAdminSecretsSet reports only whether the deprecated admin password and
// TOTP secret are present — from the explicit flags or from the environment
// (which already includes the .env file). The values are never returned,
// stored, compared or logged.
func legacyAdminSecretsSet(passFlag, totpFlag string) (pass, totp bool) {
	return passFlag != "" || os.Getenv("RELAYIUM_ADMIN_PASS") != "",
		totpFlag != "" || os.Getenv("RELAYIUM_ADMIN_TOTP_SECRET") != ""
}

// resolveAdminEnabled decides whether /admin is on. explicit is
// RELAYIUM_ADMIN_ENABLED / -admin-enabled ("" = unset). legacyPass and
// legacyTOTP report whether the deprecated secrets are set; their VALUES never
// reach this function, so no secret can be logged or compared here.
//
//   - explicit true/false wins.
//   - unset + legacy password set: on, with a migration warning. This is the
//     only thing the old password still does — it is an enablement hint for a
//     host config written before Passkey-only, never an authenticator.
//   - unset + no legacy password: off (the dashboard stays disabled by default).
//
// The returned notes are log lines; none contains a secret.
func resolveAdminEnabled(explicit string, legacyPass, legacyTOTP bool) (bool, []string, error) {
	var notes []string
	enabled := false
	switch strings.ToLower(strings.TrimSpace(explicit)) {
	case "":
		if legacyPass {
			enabled = true
			notes = append(notes, "WARNING: /admin is enabled only because the deprecated RELAYIUM_ADMIN_PASS is set. Admin sign-in is Passkey-only and that password is NEVER used to sign in; set RELAYIUM_ADMIN_ENABLED=true and remove RELAYIUM_ADMIN_PASS (docs/admin-passkeys.md).")
		}
	case "1", "true", "yes", "on":
		enabled = true
		if legacyPass {
			notes = append(notes, "WARNING: RELAYIUM_ADMIN_PASS is set but ignored (admin sign-in is Passkey-only); remove it from the host config.")
		}
	case "0", "false", "no", "off":
		enabled = false
	default:
		return false, nil, fmt.Errorf("invalid RELAYIUM_ADMIN_ENABLED %q (want true or false)", explicit)
	}
	if legacyTOTP {
		notes = append(notes, "WARNING: RELAYIUM_ADMIN_TOTP_SECRET is set but ignored (admin step-up is Passkey-only); remove it from the host config.")
	}
	return enabled, notes, nil
}

// coturnRedisMeteringDisabledLog is the one startup line printed when
// -redis-addr / RELAYIUM_REDIS_ADDR is set.
const coturnRedisMeteringDisabledLog = "metering: -redis-addr/RELAYIUM_REDIS_ADDR is set but the direct coturn->Redis relay-byte ingest is DISABLED and nothing was started: it keys usage by coturn's raw session id, which restarts from zero on every coturn restart and is shared across coturn hosts, so a reused id collides with an earlier allocation: the usage ledger now refuses a report whose user does not own that id, and keep-max folds a same-user reuse into the old total, so those relay bytes would go unmetered or undercounted. It stays off until the re-keyed ingest (F02) replaces it; unset the variable to silence this line."

// guardCoturnRedisMetering is the whole of the -redis-addr wiring. It never
// starts the metering worker, its Redis subscription or its silence watchdog.
//
// Invariant (money): no coturn byte report may reach the usage ledger through
// this path. usage_events.alloc_id is the ledger's primary key, and coturn's
// session ids are reused (reset on restart, shared across hosts). RecordUsage
// refuses a report whose (user_id, node_id) does not match the row already
// holding that id (ErrUsageAllocOwnerMismatch, B-L4), so a reused id no longer
// charges another user — but the later allocation then goes unmetered, and a
// same-user reuse is folded into the old keep-max total and undercounted. The
// ingest therefore stays disabled until the re-keyed ingest (F02) replaces it.
// Failing safe here means leaving coturn traffic unmetered, exactly as
// production already runs (the flag is unset there), rather than crashing the
// server or metering it wrongly.
//
// It returns whether ingest was started, which is always false; the return
// value exists so a test pins that contract.
func guardCoturnRedisMetering(redisAddr string, logf func(format string, args ...any)) (started bool) {
	if redisAddr == "" {
		return false
	}
	logf("%s", coturnRedisMeteringDisabledLog)
	return false
}

// coturnMeteringRoute builds the coturn metering ingest handler, or returns
// nil when no relay identity is configured (the route then does not exist
// and a bridge's reports stay spooled on its host).
//
// Money: any startup that is not billable — shadow mode, or the ingest
// disabled here — demotes every existing billable binding to shadow before
// returning, so those allocations' bytes from this period are never billed
// after a later billable startup. Allocations central has not yet seen are
// not covered here: they stay unbilled only if that later startup uses a
// fresh billable-since, after this period. An error means no handler and
// refuses startup.
func coturnMeteringRoute(acct *account.Service, relays, mode string, billableSince int64) (http.Handler, error) {
	if strings.TrimSpace(relays) == "" {
		if err := acct.CoturnMeteringDisabled(context.Background()); err != nil {
			return nil, err
		}
		return nil, nil
	}
	ids, err := account.ParseCoturnMeteringRelays(relays)
	if err != nil {
		return nil, err
	}
	h, err := acct.CoturnMeteringHandler(account.CoturnMeteringConfig{Relays: ids, Mode: mode, BillableSince: billableSince})
	if err != nil {
		return nil, err
	}
	return h, nil
}

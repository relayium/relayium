<p align="center">
  <img src="web/public/og-image.jpg" alt="Relayium — end-to-end encrypted peer-to-peer file and text transfer" width="640">
</p>

<h1 align="center">Relayium</h1>

<p align="center">
  <strong>Open-source, end-to-end encrypted peer-to-peer file transfer — and ephemeral encrypted text — right in your browser.</strong><br>
  On a LAN, realtime files and messages move directly between devices; across networks, an encrypted relay forwards only ciphertext it cannot read.
</p>

<p align="center">
  <a href="https://relayium.com/"><img src="https://img.shields.io/badge/live%20demo-relayium.com-aa3bff" alt="Live demo"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0%20%2F%20Apache--2.0-blue" alt="License: AGPL-3.0 (server, web) / Apache-2.0 (apps)"></a>
  <img src="https://img.shields.io/badge/status-active%20development-2ea44f" alt="Status: Active development">
  <img src="https://img.shields.io/badge/built%20with-Go%20%C2%B7%20Svelte%20%C2%B7%20WebRTC-2ea44f" alt="Built with Go, Svelte, WebRTC">
</p>

---

## What is Relayium?

Relayium is a serious attempt at a **next-generation file and ephemeral text transfer protocol**:
press one button to send, and the software picks the right path while keeping content
**end-to-end encrypted by default** — the keys only ever exist on the sender and the receiver.

Two up-to-date browsers do not choose between the two at all — on a LAN and in a pairing-code
(cross-network) room alike. Picking the other device opens **one shared workspace**: a single
end-to-end encrypted connection with one verification step, a composer visible by default and the
file and folder controls under it, so files and messages travel together without reconnecting
between them. Across networks that same one connection is carried by the encrypted relay, which
forwards only ciphertext, and it runs under a bounded lifetime derived from the relay credential —
the workspace warns before that boundary and ends the link truthfully at it. Where both peers
support it, a connection that has carried real user activity in the last ten minutes can ask for a
fresh relay credential before that boundary, subject to current account, quota and relay policy
checks. The boundary moves only once the connection has verifiably migrated onto the new credential:
a connection with no such activity, one that is refused, or one whose migration does not complete
keeps the expiry it already had and still ends truthfully at it. None of this promises a particular
session length, an unlimited connection or a faster transfer, and the CLI does not renew at all.
A browser peer that does not announce the shared-workspace capability — an older
Relayium Web build — is shown a notice saying so and offered no transfer controls, rather than a
quietly degraded path: the separate file and message flows the Web client used to fall back to have
been removed. The released macOS client and the CLI are not that fallback; they are current clients
connecting over their own supported protocol surfaces — see **Delivery status** below for what each
one ships today.

The same protocol also carries **ephemeral text**. When both devices are online, a message session
opens an independent end-to-end encrypted connection — with its own optional verification code to compare — and carries a link,
a command, or a block of multiline code instead of a file. (Inside the shared workspace above it is
not a separate connection: that message lane rides the one link you already verified.)
On a LAN, browser messages move directly;
cross-network browser sessions use TURN that carries only ciphertext; CLI text follows the
pairing-code relay rule described under the CLI modes below in the published CLI (v0.29.4), and is
direct-only in CLI v0.26.0 and earlier and with an older CLI peer.
Messages are session-scoped:
never stored by Relayium, and gone from its session when that session ends. There is no offline messaging
or server-side history, though either endpoint can retain received text — one message is at most
**65,536 UTF-8 bytes**, delivered byte for byte,
and anything larger is a file.

The production web app and CLI are live, and the CLI and node binaries are still
in **pre-1.0 versioning** (`v0.x`). The macOS app is on its own track and is at
**1.5.12**: a Developer ID-signed, Apple-notarized and stapled build, published
as a direct download from its own GitHub Release,
[`macos-v1.5.12`](https://github.com/relayium/relayium/releases/tag/macos-v1.5.12).
Public macOS releases before the 1.4 series are universal (Apple silicon and Intel);
from the 1.4 series on, every macOS release on every channel is built for Macs
with Apple silicon only, on macOS 13 or later.
A separately versioned Mac App Store release is also public, currently
[1.4.10](https://apps.apple.com/app/id6801142976). The two channels share the
app's core transfer capabilities but are released independently, so a version on
one channel may include changes the other does not have yet. An Android public preview is published as a
direct APK. Windows has an unsigned x64 desktop preview with in-app email/password
login, available from [Apps](https://relayium.com/apps). Automatic updating is not
enabled. Download Relayium for [iPhone and iPad on the App Store][ios-app].
Windows and Linux also support the CLI.

> 👉 **Try it now: [relayium.com](https://relayium.com/)** — use two devices on
> the same LAN without an account, or sign in to create a cross-network pairing
> code.

## Why not just use Snapdrop / PairDrop?

Those are great, and Relayium starts from the same "browser + WebRTC + LAN-style" idea. The difference
is **how seriously we take end-to-end encryption**:

- **App-layer E2E + SAS, not just WebRTC's DTLS.** WebRTC's DTLS fingerprints are exchanged *through the
  signaling server*, so a malicious server could MITM them. Relayium adds an **X25519 + AEAD layer on top
  of the DataChannel** — keys never reach the server — plus a commit-then-reveal handshake that always
  runs and always fails closed on tampering. On top of that sits an **optional short verification code
  (SAS)**: turn on *advanced verification* (off by default) and two humans can compare it out of band to
  detect a key-swapping server.
- **A protocol, not just a page.** The crypto layer is deliberately decoupled
  from transport. The same X25519/AEAD/SAS implementation backs the browser, the
  shipped CLI and the released macOS app, and the wire is specified in
  [`docs/protocol/`](docs/protocol) so anything else can speak it (see
  [Delivery status](#delivery-status)).

## Features

- 🔒 **End-to-end encrypted** — per-transfer ephemeral X25519 keys → AES-256-GCM per chunk. Keys never leave the two devices.
- 🛡️ **Optional SAS verification code** — turn on *advanced verification* (off by default) and both browsers show a six-digit code derived from the X25519 endpoint public keys; in the published CLI (v0.29.4) a pairing-code session's code is derived from the keys the two ends exchanged (`--verify` stops for it), and only the older CLI-to-CLI pairing — CLI v0.26.0 and earlier, or an older CLI peer — keeps the one derived from the pinned TLS certificate fingerprints. Matching it out of band detects endpoint impersonation or key substitution — when someone actually compares it. It is a different value from the six-digit pairing code, and the encryption never depends on it: commit-then-reveal and AEAD integrity fail closed either way.
- 📡 **Private paths, stated precisely** — on a LAN, realtime file bytes flow directly over WebRTC. Cross-network browser sessions use a TURN relay by design, but it carries only end-to-end encrypted ciphertext; in the published CLI (v0.29.4), pairing-code sessions (`send`/`receive`, `text`, `pair`) go through that same ciphertext-only TURN relay whenever the server issues one, `push`/`sync` over daemon-direct stay direct, and `up`/`down` and `inbox send` deliberately use hosted encrypted storage like a browser stored link. In CLI v0.26.0 and earlier the CLI's transfer modes are direct-only apart from `up`/`down`. Stored download links are encrypted in your browser first, and the server holds only ciphertext it has no key for (see [docs/billing-transparency.md](docs/billing-transparency.md)).
- 📦 **Multi-file batches** (up to 1,000) — streamed straight to disk where supported; other browsers may buffer in memory.
- ✅ **Per-file SHA-256 integrity check** on the receiving end.
- 💬 **Ephemeral encrypted text** — send a link, a command, or a block of multiline code to a device that's online right now, over a connection of its own that is end-to-end encrypted, with the same optional SAS comparison as a transfer. Relayium never stores message bodies or server-side history; either endpoint can retain received text. At most 65,536 UTF-8 bytes per message, delivered exactly as typed; anything larger is a file.
- 🌐 **English and 简体中文** — the two maintained product languages, auto-detected and switchable; any other language resolves to English. Seven earlier locales (日本語, 한국어, Deutsch, Français, العربية, Español, Português) stay reachable as archived tutorial pages rather than as product languages.
- 📥 **Device Inbox / My Devices** — sign in to send a file to another device on your account. Enable receiving in the app or configure the CLI receiver. [Setup and platform guide](docs/device-inbox-guide.md) · [中文指南](docs/device-inbox-guide.zh-CN.md)
- ⚡ **Browser-first** — just open a URL; installing the CLI is optional. Realtime files and text on the same LAN need **no account**; creating a cross-network file or text pairing code requires sign-in, while anyone joining with that code needs no account. Creating stored download links and using Device Inbox also require sign-in.
- 💳 **A free tier, not a free service** — direct paths are unmetered and always free: same-LAN browser transfers, and the CLI's direct modes (`push`/`sync` over daemon-direct and `serve`/daemon-direct, plus — in CLI v0.26.0 and earlier, and with an older CLI peer, where they are direct-only — pairing-code `send`/`receive` and `text`). In the published CLI (v0.29.4), a pairing-code session (`send`/`receive`, `text`, `pair`) that the server issues a TURN relay sends every byte through it, and those relayed bytes count toward the monthly traffic allowance of the account that minted the code when the relay that carries them reports them as billable usage — the relay nodes Relayium operates do, while Relayium's coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance — their legacy usage ingest is disabled, and their optional accounting ingest is off by default and, if configured in shadow mode, records measurements without writing to the billing ledger, usage periods or any allowance. Being relayed is therefore not by itself being billed, and accepted billable usage does count; a session that goes peer to peer is unmetered. `relayium up` is deliberately not one of them: it stores an encrypted copy in Relayium's hosted storage, exactly like a stored download link created in the browser. What is metered is what costs real money to run — **relay bandwidth** that a relay reports as billable usage (cross-network browser sessions and, in the published CLI (v0.29.4), CLI pairing sessions), and **temporary encrypted hosted storage**. They are bounded by four separate limits, not one: a **monthly traffic allowance** that counts hosted uploads, hosted downloads and billable relayed bytes together; a **storage cap** on how much ciphertext you keep live at once, which is occupancy rather than a monthly total; a **retention window**; and a rolling **daily upload quota**. Every account, Free included, gets an allowance of each, and the paid tiers (Plus, Pro, Max) raise them. Current figures are at [relayium.com/pricing](https://relayium.com/pricing) rather than in this file, because an operator can edit a plan. Running your own relay/storage node takes the node-local paths out of metering: bytes relayed through your own node, and uploads that land on it, are neither metered nor charged against the daily quota, although files on your node still count toward the storage cap. A download from your own node is free only when the server operator has turned direct downloads on (relayium.com has not), the node is set up to serve them, and the client opts into fetching straight from it; every other download — including every browser download — goes through the central proxy, so Relayium really carries those bytes and still meters them.
- 🪶 **Self-hostable footprint** — one static SPA + a single Go server binary, with optional CLI and node binaries.

## Command-line client (CLI)

Prefer the terminal? Install the self-hostable, end-to-end-encrypted CLI in one command:

```sh
curl -fsSL https://relayium.com/install.sh | sh
```

**Free and open source — and direct in the direct modes below.** In these modes the CLI connects your
machines directly: file and message bytes never pass through Relayium's servers, and nothing is metered.
`serve` + `push`/`sync` over daemon-direct is always one of them. In CLI v0.26.0 and earlier, and with an
older CLI peer, the pairing-code modes are too: there `send`/`receive`/`text` touch our servers at all
only for a tiny rendezvous handshake (never the content). In the published CLI (v0.29.4), a pairing-code
session goes through a TURN relay whenever the server issues one, so it can be relayed and metered — see
`send` / `receive` below.

**Two CLI surfaces are hosted rather than direct, and both are asynchronous.** The first is the stored-link
pair `relayium up` / `relayium down`: `up` uploads a client-side-encrypted copy to Relayium's hosted storage
so that a browser can open the link, which is the whole point of it — and that means it counts against your
account plan's storage cap, monthly traffic allowance, daily upload quota and retention window, exactly like
a stored download link created in the browser. Downloading with `relayium down` still needs no account.
Keep independent backups of important files. Transfers can fail and stored links can stop working
before expiry. Save the complete link securely. The web app keeps new keys in tab memory by default,
with optional local retention for up to seven days, capped by link expiry.

Since CLI v0.29.1, `relayium up ./report.pdf` requests 24 hours of repeat
downloads by default. On older CLIs, use `relayium up --ttl 1d ./report.pdf`.
The server can shorten the window. With `--burn` or `--max-downloads 1`, a
verification download uses the only download.

With CLI v0.29.2 or later, pass a trusted link to `relayium inspect - --json`
on standard input to verify the file list without using a download. This
checks neither the file contents nor how many downloads remain.

For automation, check `burnAfterRead`, `maxDownloads` and `expiresAt` in the
`--json` result before downloading. Zero means unlimited downloads until expiry.
A null limit means the limit is unknown. A positive limit is the total number of
downloads allowed, including any verification downloads.

On servers supporting per-device idle expiry, CLI credentials expire after 90 idle days by default.
In your web account, select the CLI device and confirm the option to disable idle expiry only for
a trusted device. Revoke it if the device is lost. Restoring the default starts a new 90-day window.
A new login uses the default even on the same device.

Since CLI v0.27.5, a download refused because a destination already exists prints commands to back up
the existing path or retry in a different directory. It never moves or overwrites the existing file automatically.
In the published CLI v0.29.4, `relayium login` and `relayium up` refuse a plain `http://` server
unless it is a loopback address (a local development server), and `up` accepts `--config-dir`.
Since CLI v0.27.4, `relayium up` automatically uses recoverable, chunked uploads when the complete
encrypted request body exceeds 1 MiB. Add `--resumable` to opt in for smaller transfers. Before sending file
data it encrypts once into a private local ciphertext copy (so it needs disk space for the whole encrypted
transfer) and records the operation. After an interruption, even in a new process,
`relayium up --resume <operation>` continues the same upload session from that same copy and key, for the
same account and server, sending only the bytes beyond the server's durable offset; it never rereads or
re-encrypts the source files and never silently starts a replacement upload. `relayium up --discard
<operation>` removes only the local recovery state — it does not cancel a remote object or refund traffic.
Interrupted requests can already have consumed traffic, so there is no zero-replay guarantee, and a
small single-request upload started without `--resumable` cannot resume its bytes. CLI v0.27.2 and v0.27.3
require `--resumable` for cross-process upload recovery; earlier versions must be upgraded first.
Since v0.27.2, the CLI also keeps a stable per-server CLI installation identity in the configuration
directory: on a capable server, approving a new
login for the same account reuses that installation's device entry and rotates its token. The identity is
a lookup hint, never a credential; copying the configuration directory copies it, and a separate
`--config-dir` is a separate installation. See
[CLI installation identity and resumable uploads](docs/cli-resumable-upload.md).
Hosted expiry has five choices — 1 hour, 1 day, 3 days, 7 days and 14 days — and the account's plan
decides which of those choices are available. Using an allowance means usage is counted against that
limit; it does not mean a per-transfer charge. Free accounts pay nothing, and paid plans are flat plans.
The second is **Device Inbox**, which is hosted and asynchronous too: the encrypted task waits in Relayium's
queue while the target machine is offline; the CLI can be that machine's receive side and, since v0.27.0,
can also send into one of your machines' inboxes (see below).
Neither surface hands Relayium a key — `up` keeps it in the link's `#k=` fragment, and Device Inbox seals
the content key to a public key the receiving machine published.

**SSH direct transfers and scheduled two-way sync (v0.29.4).** Install the
same CLI on both hosts. Verify the SSH host key and run
`ssh -o BatchMode=yes -o StrictHostKeyChecking=yes peer 'relayium version'`.
The remote account needs a POSIX shell and the CLI on its non-interactive PATH.
Use a dedicated SSH alias such as `peer`. No Relayium account or daemon is required.

```sh
relayium push ./sample.txt peer:/srv/incoming
relayium pull peer:/srv/incoming/sample.txt ./restored
relayium sync --two-way --init --preview ./lab peer:/srv/lab
relayium sync --two-way --init ./lab peer:/srv/lab
relayium sync --two-way --interval 1h ./lab peer:/srv/lab
```

Use separate test folders first. Initialize once, then run the foreground timer
on just one side. Conflicting edits are preserved on both sides. Missing files
are restored by default. Keep a separate backup and preserve `.relayium-sync`.
See [setup and recovery](docs/CLI-SSH-RETIREMENT.md) and the
[NAS verification walkthrough in Chinese](docs/NAS-SSH-VERIFY.zh-CN.md).

The other transfer modes remain available:

- **`text` — ephemeral encrypted messages** — run `relayium text` with no code on one machine to mint a code (with your account, as `send` does); it prints the exact `relayium text 483920` command the other machine runs, then waits in the live session for it. Both machines must be online at the same time: this is not a mailbox. One line per message interactively; pipe stdin (`pbpaste | relayium text 483920`) to send multiline content or exact bytes. End-to-end encrypted — in the published CLI (v0.29.4) over the same end-to-end encrypted link as `send` / `receive` below, and in CLI v0.26.0 and earlier (or with an older CLI peer) over a pinned-TLS direct connection of its own, exactly like a file transfer; Relayium stores no message body or server-side history, though either endpoint can retain text. Verification is opt-in: add `--verify` to stop and compare the SAS (that needs a terminal to answer, so a piped `--verify` run refuses rather than pretending it was confirmed); `--yes` is still accepted and means the same as the default. One message is at most 65,536 bytes of UTF-8 — anything larger is a file. In CLI v0.26.0 and earlier it is CLI to CLI and direct-only: exactly as with file transfers, the terminal and the browser are separate transports and don't pair with each other. In the published CLI (v0.29.4), the other end may also be `relayium pair`, a Relayium app or the web page, the session follows the same relay rule as `send` / `receive` below, and `--config-dir` selects the credential directory used to mint the code.
- **`send` / `receive` by pairing code** — `relayium send ./file.zip` mints a code with your account (after `relayium login`) and prints what the other end runs: `relayium receive 483920`. Codes are 6 digits and last 5 minutes; the receiver needs no account. In CLI v0.26.0 and earlier, and in v0.27.0 against an older `relayium` CLI, it is cross-network and direct peer-to-peer — a small rendezvous handshake introduces the two ends and the file goes straight between them. This mode is direct-only: with no direct path between the two machines the transfer fails rather than falling back to a relay, which is this mode's limit and not a claim about Relayium as a whole — the apps and the web page relay a cross-network transfer by design, over ciphertext the relay cannot read. With that older pairing the code pairs two CLIs only: typed into a Relayium app or the web page it cannot connect (the CLI moves bytes over a direct pinned-TLS connection, the apps over WebRTC), and both ends say so instead of failing obscurely. Sending to someone with a browser or an app instead? Use `relayium up` for a download link. **In the published CLI (v0.29.4)**, the other end may be a current `relayium` (`receive` or `pair`), a Relayium app or the web page, over an end-to-end encrypted link. Whenever the server issues a TURN relay for the code, every byte goes through that relay — even when the two ends could reach each other directly, on one LAN too — and the relayed bytes count toward the monthly traffic allowance of the account that minted the code when the relay that carries them reports them as billable usage (the relay nodes Relayium operates do, while Relayium's coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance — their legacy usage ingest is disabled, and their optional accounting ingest is off by default and, if configured in shadow mode, records measurements without writing to the billing ledger, usage periods or any allowance); the relay carries only ciphertext it cannot read. Only when no relay is issued (none configured, or the allowance is used up) does the session go peer to peer, and then it needs a direct path. Against an older `relayium` CLI the direct-only CLI pairing above is used unchanged. `send` also accepts `--config-dir` for the credential used to mint the code.
- **`pair` — a live two-way session (since CLI v0.27.0)** — `relayium pair` mints a code (after `relayium login`); the other side runs `relayium pair <code>` or types it into a Relayium app or the web page, with no account needed to join. Once linked, files, folders and messages go both ways, as often as you like, until either side leaves; received files go into `--dest` and are only ever created new. It follows the same relay and allowance rule as `send` / `receive`; CLI v0.26.0 and earlier do not have it.
- **`serve` + `push relayium://` daemon direct** — `relayium serve --dir ~/inbox` then `relayium push ./file relayium://host` (server-to-server over pinned TLS; no relay, no SSH, no code — the listener approves each new pusher on its first push and remembers it). This is the direct route between two servers you control, and it needs no Relayium account on either side: a listener accepts a pusher only when that pusher's fingerprint is in the listener's own `authorized_fingerprints` file. Being logged in grants nobody filesystem access, and the two decisions are independent. For a non-interactive listener, pre-authorize with `relayium authorize <fingerprint>` using the *same* `--config-dir` the listener runs with; a running listener honors it on the next connection without a restart. `serve` listens on every interface unless you pass `--bind ADDR`, so firewall the port or bind it narrowly, and it requires `--dir` to be an existing writable directory before it binds.

In CLI v0.26.0 and earlier, the CLI's **Device Inbox is the receive side only** — it accepts files your account sends to that machine, and no command in those releases sends into an inbox (you send to one from the Web or a native app). The published CLI (v0.29.4) includes the sending side: `relayium inbox send --to <device> <path...>` encrypts on your machine, uploads only ciphertext and queues it for one of your own enrolled devices; queued is not saved, and `relayium inbox sent` (or `--wait`) reports when that device has saved it. Like `relayium up`, it uses Relayium's hosted storage. To move files between two of your own servers, use `serve` with `push`/`sync` above.

Keep a folder mirrored with **`sync`** — over daemon-direct, incremental (only changed files transfer), optionally `--delete` to mirror and `--watch` to re-sync in real time:

```sh
relayium sync ./site relayium://host --delete --watch
```

For a one-command transfer of a large directory, see the [cross-server sync walkthrough](https://relayium.com/guides/sync-a-large-folder-between-servers/).

For `--delete`, the receiving listener must have been started with
`--allow-delete`; otherwise nothing is deleted and the sender is told so.
Deletion is confined to the
top-level directories that transfer actually sends, so mirroring `./site` can prune stale files inside `site/`
and can never touch a sibling folder, an unrelated file, or another source's tree under the listener's `--dir`.
An empty source refuses outright on both ends.

CLI v0.28.3 automatically splits a direct sync into batches of up to 100,000
regular files and a 32 MiB directory index per batch. Keep `relayium serve`
running without `--once` for multi-batch sync. Multi-batch sync refuses
`--delete` before any files are sent. Use v0.28.3 or later at both ends for
durable checkpoints. Rerun the same command after a disconnect or receiver
restart to skip verified files and reuse a matching checkpoint for a file of at
least 1 MiB. Receiver checkpoints use space under its `--config-dir`.

With v0.29.1 on both ends, a persistent `serve` reports receiver verification
progress. An ordinary sync reconnects up to eight times after a temporary
interruption, continuing the current batch. A sync with `--delete` disables
this reconnect within an attempt.

Since CLI v0.28.1, sync shows byte and file progress. Use `sync --check` to check the authorized
connection before hashing or sending file data, with a receiver that stays running after the check.
Use repeatable `--exclude PATTERN` flags to skip paths you specify. Exclusions also apply to
`--watch`, and cannot be combined with `--delete`.

Since CLI v0.28.2, `relayium sync --preview ./data relayium://receiver.example`
lists candidate relative paths and sizes locally using only file metadata. It uses
your `--exclude` rules and can run with the receiver offline. It never opens or
hashes file contents. Run the command without `--preview` to sync and see how
many files the receiver saved, matched or failed to save. The receipt identifies
whether existing files were matched using SHA-256 or size and modification time.

Full docs at [relayium.com/cli](https://relayium.com/cli); prebuilt binaries on the [releases page](https://github.com/relayium/relayium/releases).

CLI and relayium-node v0.27.3 are a security maintenance release: the binaries are rebuilt with Go 1.26.10 to
address [GO-2026-6809](https://pkg.go.dev/vuln/GO-2026-6809) in certificate verification, and their application
code and Go dependency versions keep the v0.27.2 baseline. `relayium update` installs the CLI; a node is
updated with `relayium-node update`.

### Verify a download

You do not have to take a release on trust. Every archive on the releases page — the `relayium` CLI for
macOS, Linux and Windows, and the `relayium-node` relay — is published by a GitHub Actions workflow that
records a **build-provenance attestation**: a signed statement that this exact file was built by this
repository's release workflow from a tagged commit. With the [GitHub CLI](https://cli.github.com/) installed:

```sh
gh attestation verify relayium_darwin_arm64.tar.gz --repo relayium/relayium
```

It exits `0` only if the file's SHA-256 matches an attestation issued for `relayium/relayium`; a file that
was altered after the build — or built anywhere else — fails. Each release also ships a `checksums.txt`
(SHA-256 of every archive) with a detached signature, `checksums.txt.sig`, made with the project's release
key. `relayium update` does this for you: it verifies that signature against a public key built into the
binary, then the downloaded archive's SHA-256 against `checksums.txt`, and refuses to install on a mismatch.
`relayium update --force` also disables the built-in downgrade guard and minimum-version floor (earlier
releases behave the same way, though only the help from v0.27.0 on says so), so it can install an older release,
even one below a security fix; use it only for a deliberate rollback.
The `install.sh` one-liner checks the same signature with `openssl`. In the source on `main` it refuses to
install when `openssl` is missing rather than falling back to checksum-only verification, unless you set
`RELAYIUM_ALLOW_UNSIGNED=1`; the copy relayium.com serves changes when the site is next deployed.

The macOS app is a separate download: it is signed with a Developer ID certificate, notarized by Apple and
stapled, so Gatekeeper verifies it when you first open it. To check by hand:
`spctl --assess --type execute --verbose /Applications/Relayium.app`.

## How does Relayium compare?

|                          | **Relayium**            | AirDrop          | WeTransfer / Drive | Snapdrop / PairDrop |
| ------------------------ | :---------------------: | :--------------: | :----------------: | :-----------------: |
| Cross-platform           | ✅ any browser          | ❌ Apple only    | ✅                 | ✅                  |
| Content path             | LAN direct; cross-network ciphertext relay | direct | uploaded | LAN direct |
| End-to-end encrypted     | ✅ X25519 + AES-256-GCM | ✅               | ❌ / at rest only  | ⚠️ DTLS only        |
| MITM verification (SAS)  | ✅ 6-digit code, opt-in | n/a              | n/a                | ❌                  |
| No install               | ✅                      | ✅               | ⚠️ size limits      | ✅                  |
| No account               | ⚠️ LAN\*                | ✅               | ⚠️ size limits      | ✅                  |
| Server-imposed size cap  | ⚠️ none for realtime\*\* | ❌ none          | ✅ (e.g. 2 GB free) | ❌ none             |
| Open source              | ✅ AGPL-3.0 / Apache-2.0 | ❌               | ❌                 | ✅                  |

\* Realtime files and text over the **same LAN** need no account. Creating a cross-network **pairing code**
for files or text requires sign-in; anyone joining with that code needs no account. Creating a
**stored download link** also requires sign-in.

\*\* The "no cap" applies to **realtime** transfers only, and it is a property of the path rather
than a promise: the bytes go device to device, so no server decides how big they may be. The
**stored download link** path is different, because Relayium is holding the ciphertext — it is
bounded by a per-file size cap, a per-account daily quota, a monthly traffic allowance and a
retention window, all shown in the app and at [relayium.com/pricing](https://relayium.com/pricing).
Comparing an unbounded realtime transfer against WeTransfer's 2 GB is comparing two different
things; the stored-link path is the one that is actually like theirs.

The gap from Snapdrop/PairDrop is the **application-layer E2E + SAS**: WebRTC's DTLS fingerprints are
exchanged *through the signaling server*, so a malicious server could MITM them. Relayium adds an
X25519 + AES-256-GCM layer **on top of** the DataChannel (keys never reach the server) plus a commit-then-reveal
handshake and an optional short code two humans can compare out of band.

## How it works

```
┌─────────────┐   WebSocket (signaling)   ┌────────────────────┐   WebSocket (signaling)   ┌─────────────┐
│  Browser A  │◀─────────────────────────▶│  Signaling server  │◀─────────────────────────▶│  Browser B  │
│  (sender)   │                           │  (Go) groups peers │                           │ (receiver)  │
│             │                           │  by public IP and  │                           │             │
│             │                           │  relays SDP/ICE/key │                          │             │
└──────┬──────┘                           └────────────────────┘                           └──────┬──────┘
       │                                                                                          │
       └──────────────── WebRTC DataChannel (content, end-to-end encrypted) ─────────────────────┘
                      LAN: direct · browser cross-network: TURN carries ciphertext only
```

1. Both browsers connect to the signaling server over WebSocket and are grouped into a **room by public IP**:
   the exact address over IPv4, the address's `/64` prefix over IPv6 (where each device usually has its own
   global address). This is a "probably the same network" heuristic, not proof of proximity or trust; devices
   that reach the server over different address families or IPv6 prefixes land in different rooms (a VPN may
   cause this) and can use a pairing code instead.
2. The sender creates a WebRTC offer (carrying its X25519 public key); the server relays it to the receiver.
3. ICE candidates are exchanged, the DataChannel opens, and both sides derive shared session keys via ECDH.
4. With *advanced verification* on (off by default), both screens show a **SAS code** derived from the
   X25519 endpoint public keys — comparing it out of band detects endpoint impersonation or key
   substitution. The commit-then-reveal handshake that makes the SAS meaningful runs either way, and a
   mismatched reveal fails the connection whether or not anyone is looking at a code.
5. The receiver explicitly **accepts** (this click is the user gesture that lets the browser stream to disk).
6. The sender chunks each file, encrypts every chunk with AES-256-GCM, and streams it over the DataChannel;
   the receiver decrypts, writes to disk, and verifies SHA-256 per file.

## Security model

- **Threat model:** the signaling server may passively observe or try to impersonate either endpoint; the
  network may be eavesdropped. The server can read **no file or message content**, and — when advanced
  verification is on and a person actually compares them — a browser SAS compared out of band detects
  X25519 endpoint-key substitution. In the published CLI (v0.29.4) a pairing-code session's SAS
  (`--verify`) is derived from the exchanged keys; the older CLI-to-CLI pairing — CLI v0.26.0 and
  earlier, or an older CLI peer — uses a separate SAS derived from the two pinned TLS certificate
  fingerprints to detect endpoint impersonation during rendezvous. With the
  comparison off, the residual exposure is precisely that: an active substitution of the signalling
  endpoints goes unnoticed by the humans. It buys the attacker nothing against a passive server, and the
  commit-then-reveal check that bounds it still runs unconditionally.
- **Keys:** two different key regimes, for two different questions. A **realtime transfer** (browser
  or CLI) uses a fresh **ephemeral X25519 keypair per transfer** with no long-term endpoint identity,
  and ECDH yields the session keys — which is why its SAS is compared per session. **Device Inbox**
  is the one place with **persistent device identity**: a device you enrolled registers a long-term
  X25519 public key under your account (rotatable, revocable), and a task's content key is sealed to
  it, so an inbox delivery is bound to a device rather than to a live session. Neither regime
  authenticates the other's path, and no private key ever reaches the server in either.
- **Encryption:** each chunk is AES-256-GCM with a unique nonce. The nonce counter is **global across a batch**
  (it never resets per file), so no nonce is ever reused under a session key.
- **Integrity:** per-chunk GCM tag **and** a per-file SHA-256 verified end-to-end.
- **Anti-MITM:** the browser SAS is derived from the two X25519 endpoint public keys; comparing it out of
  band detects endpoint impersonation or key substitution. Displaying it and stopping for that comparison
  is opt-in (*advanced verification*, off by default; `--verify` in the CLI) — the commitment check that
  makes a ~20-bit code worth comparing is not, and rejects a mismatched reveal on every connection.
- **Metadata minimization:** the server sees room membership (public IP; IPv6 grouped by `/64`), a device nickname, presence,
  and signaling envelopes. On a LAN, content travels directly over the DataChannel; cross-network browser
  TURN carries only end-to-end encrypted ciphertext; in the published CLI (v0.29.4) pairing-code
  sessions also use that ciphertext-only TURN relay whenever the server issues one, while `up`/`down`
  and `inbox send` move client-side-encrypted ciphertext through hosted storage; in CLI v0.26.0 and
  earlier CLI transfers are direct-only except `up`/`down`. Relayium never stores
  message bodies.

That's what the server *can't* see. For what it *does* record — TURN relay bytes, stored-transfer
sizes, quota bookkeeping — and exactly what that's billed against, see
[`docs/billing-transparency.md`](docs/billing-transparency.md): a code-grounded, file-and-line-linked
account of the metering and billing paths, so the privacy claim above is something you can verify
rather than take on faith.

The server also keeps three first-party, identifier-free monthly aggregate action totals for the
cross-network pairing path: successful code mints, the first admitted socket for each live code, and
the first transition to two admitted peers. They are bounded, best-effort lower-bound counts—not
unique users, a cohort, or an exact conversion rate. Any displayed ratio is division of same-month
action totals, not cohort conversion. Persistence contains only UTC month, one of those three fixed
stages, and a nonnegative integer count. The full implementation and privacy contract is
documented in [`docs/activation-funnel.md`](docs/activation-funnel.md).

> ⚠️ Relayium is pre-1.0 and has **not** had an independent security audit.
> Don't rely on it for high-stakes threats yet. Issues and review are very
> welcome.

## Quick start (run it locally)

**Prerequisites:** Go 1.26.12+ and Node 24 (the version CI builds and tests with).

```bash
# 1. Build the web client
cd web
npm install
npm run build          # outputs web/dist/

# 2. Build and run the signaling server (it serves the static client too)
cd ../server
go build -o relayium-server .
./relayium-server -addr :8080 -static ../web/dist
```

Then find the machine's LAN IP (`ipconfig getifaddr en0` on macOS, `hostname -I` on Linux) and open
`http://<LAN-IP>:8080` **on two devices on the same network**. They'll discover each other within a couple
of seconds; on a LAN, choosing the other device opens the shared workspace, where the same screen
sends files and messages while both devices are online.

> **HTTPS note:** the Web Crypto API and streaming-to-disk require a **secure context**. `localhost` counts,
> but any real deployment must be served over **HTTPS** (e.g. behind Caddy/nginx/Cloudflare). The live site
> at [relayium.com](https://relayium.com/) runs over HTTPS.

The frontend dev server (`cd web && npm run dev`) is handy for UI work, but WebSocket signaling is same-origin —
for an actual two-device transfer, serve the built `dist/` from the Go server as above.

## Browser support

| Browser        | Transfer | Large files                                                            |
| -------------- | :------: | ---------------------------------------------------------------------- |
| Chrome / Edge  |    ✅    | Streamed to disk via `showSaveFilePicker` / `showDirectoryPicker`.     |
| Firefox        |    ✅    | Buffered in memory; Relayium warns above ~256 MB (a conservative estimate, not a hard limit). |
| Safari         |    ✅    | Buffered in memory; Relayium warns above ~256 MB (a conservative estimate, not a hard limit). |

Same-LAN / same-public-IP file and text transfers work with no account. Cross-network browser sessions use
an encrypted TURN relay by design, which only ever sees ciphertext. Creating a cross-network file or text
pairing code requires sign-in; joining with that code does not.

## Delivery status

| Platform | Availability | What to expect |
| --- | --- | --- |
| **Web** | [Live at relayium.com](https://relayium.com/) | LAN and cross-network file/text transfer, encrypted stored links, accounts, and usage controls. |
| **CLI and nodes** | [Published on GitHub](https://github.com/relayium/relayium/releases) | Pairing-code transfer, encrypted links, direct transfer, folder sync, self-hosting, and relay/storage nodes. |
| **macOS** | [1.5.12 direct download](https://github.com/relayium/relayium/releases/tag/macos-v1.5.12) and [1.4.10 on the Mac App Store](https://apps.apple.com/app/id6801142976) | The independently versioned channels share the core transfer capabilities, are released on their own schedules, and use Developer ID/Sparkle and Mac App Store/StoreKit delivery respectively. |
| **Android** | Direct-APK public preview, from its own `android-v*` GitHub Release | Five screens — Transfer, Nearby, Inbox, Cloud, Account: pairing transfers either direction, nearby devices with no code, Device Inbox receiving with durable history, encrypted stored links, and an account. Inbox receives while the app is open. Stored-link uploads can continue with a foreground notification. Received files live in app-private storage; exporting elsewhere is explicit. No Google Play listing and no Play Services. |
| **Windows** | Unsigned x64 desktop preview, web app or CLI | Download the preview from the Apps page. It may have bugs; automatic updating is not enabled. |
| **iPhone and iPad** | [App Store][ios-app] or web | The app requires iOS 16 or iPadOS 16 or later. Use Device Inbox for your own devices. Open Files → On My iPhone or On My iPad → Relayium → Received for saved files. |
| **Linux** | Web or [CLI](https://relayium.com/cli) | Use the browser for one-time transfers and the CLI for a persistent Device Inbox receiver. |

Relayium currently maintains English and Simplified Chinese; the seven earlier
locales are archived translations, not product languages. Detailed native
implementation notes, release evidence, acceptance procedures, and future work
live in [`docs/`](docs/) rather than on this project overview.

**On iOS:** The App Store offers iOS 0.6.1. Version 0.6.3 is a release candidate.
Internal testers can install build 25 through TestFlight.
The source in `apps/ios/` is at version `0.6.3`. See the
[platform guide](docs/device-inbox-guide.md) for setup and the
[native client notes](apps/README.md) for candidate builds.

**On Android:** `apps/android/` is a native Kotlin/Compose client, at version
`0.3.9` (versionCode 18), offered as a **public preview** distributed as a direct
APK — no Google Play listing and no Google Play Services dependency of any kind.
It has five destinations — Transfer, Nearby, Inbox, Cloud and Account. The Transfer and Nearby session messages each have a Copy button:

* **Transfer** joins an existing transfer (a six-digit code or a `cross-network`
  link, anonymously) and now **mints** one too, under a signed-in account.
* **Nearby** finds other Relayium devices with no code at all, either on the
  local link alone — contacting no Relayium server — or through the code-less
  rendezvous room the Web and macOS clients join. That room is offered first,
  because it is the only one a browser or the Mac app is ever in, and it shows
  this device's public IP as the server observed it (the room is keyed by that
  address over IPv4 and by its `/64` over IPv6). Nothing connects without an
  explicit selection or an accepted prompt.
* **Inbox** is a real Device Inbox receiver: it enrols a key, holds the
  receiving policy (off / ask / automatic), decrypts deliveries and keeps a
  durable history with grant-based open, share and export. **Check now** asks
  central for finished deliveries immediately, without interrupting a transfer
  in progress or answering anything on the user's behalf. An outgoing send can
  be removed, and a delivery the other device has not saved yet can be
  cancelled; a cancel central refuses deletes nothing.
* **Cloud** sends and opens zero-knowledge `#k=` stored links, with resumable
  uploads for large selections.
* **Account** covers email/password sign-in, registration with verification,
  password reset, and browser-approved sign-in for accounts that have no
  password.

There is also an `ACTION_SEND` share target and a QR entry point.
Device Inbox receives while the app is open. You can enable alerts for new
arrivals. A stored-link upload can continue with a foreground notification
when you switch apps. After interruption, reopen Relayium to resume a large
upload. Received files and messages live in app-private,
account-scoped storage rather than a folder the user picks, because Android
gives an unattended writer no safe way to commit into a SAF tree; saving a copy
out is a separate explicit action, and clearing the app's data or uninstalling
it deletes those copies. Everything above is verified on the AOSP 36 emulator
against the real Go backend and the shipped Apple transport — not on a physical
handset, and no device certification is claimed.

It checks for updates when the user asks it to, from a button on its own
Transfer screen: it reads a small metadata document from relayium.com over HTTPS, and if
a newer build is published it opens the download page in the system browser. Relayium never
downloads or installs anything itself, and the app holds no installer
permission; Android asks the user to confirm, and will only replace an installed
Relayium with an APK carrying the same signing certificate. `available: false`
in [`web/android-release.json`](web/android-release.json) means no download is
currently published, which the app reports as such rather than as "up to date".

**Self-hosting:** a root [`Dockerfile`](Dockerfile) + [`docker-compose.yml`](docker-compose.yml) build a
single self-contained image (`docker compose up -d --build`). See [`docs/self-hosting.md`](docs/self-hosting.md).

See [`docs/`](docs/) for the full design spec and the manual acceptance procedure.

## Project structure

```
relayium/
├── web/                       # Svelte SPA (client)
│   ├── src/App.svelte          #   UI, transfer orchestration
│   ├── src/lib/crypto.ts       #   X25519 + AES-256-GCM + SAS (libsodium)
│   ├── src/lib/webrtc.ts       #   RTCPeerConnection / DataChannel setup
│   ├── src/lib/signaling.ts    #   WebSocket signaling client
│   ├── src/lib/transfer.ts     #   batch framing, chunking, integrity
│   ├── src/lib/filesink.ts     #   stream-to-disk / directory / Blob fallback
│   └── src/lib/i18n.svelte.ts  #   runes-driven i18n (en + zh, archive alongside)
├── server/                    # Go signaling server
│   ├── main.go                 #   HTTP + WebSocket + static file serving
│   ├── account/, ext/, httpx/, authx/, selfupdate/  #   importable outside internal/, see note below
│   └── internal/signal/        #   hub (rooms by public IPv4 / IPv6 /64), envelopes
└── docs/                      # design spec + manual test procedure
```

`server/account`, `server/ext`, `server/httpx`, `server/authx`, and `server/selfupdate` live outside
`internal/` so they're importable by other Go modules — everything else under `server/internal/` stays
Go-`internal/`-only by design. Importable does not mean stable: these packages' API is not yet frozen and
may change without notice until this note says otherwise.

## FAQ

**Is Relayium free?**
The software is free and open source — see [License](#license) for which license covers which part,
and self-host it with no limits at all. The hosted service has a **free tier** rather than being
free without limit. Free forever, unmetered: same-LAN realtime files and text (no account), and
the CLI's direct modes — `push`/`sync` over daemon-direct and `serve`/daemon-direct, plus, in CLI
v0.26.0 and earlier and with an older CLI peer, pairing-code `send`/`receive` and `text`, which are
direct-only there.
Metered: cross-network **relay bandwidth** that a relay reports as billable usage, and **temporary
hosted storage** for stored download links, including the ones `relayium up` creates — the two things that cost real money to
run. In the published CLI (v0.29.4), a pairing-code session (`send`/`receive`, `text`, `pair`)
that the server issues a TURN relay is relayed too, and its relayed bytes count toward the monthly
traffic allowance of the account that minted the code when the relay that carries them reports them as
billable usage — the relay nodes Relayium operates do, while Relayium's coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance — their legacy usage ingest is disabled, and their optional accounting ingest is off by default and, if configured in shadow mode, records measurements without writing to the billing ledger, usage periods or any allowance; it is unmetered when it goes peer to peer. They are bounded by four separate limits every account has, Free
included: a **monthly traffic allowance** (hosted uploads + hosted downloads + billable relayed bytes,
combined), a **storage cap** on how much you keep stored at once, a **retention window**, and a
rolling **daily upload quota**. Paid tiers (Plus, Pro, Max) raise all four; current figures are at
[relayium.com/pricing](https://relayium.com/pricing). Creating a cross-network pairing code for
files or text requires sign-in; joining with that code does not. Creating a stored download link,
or sending to your own machine with Device Inbox, also requires sign-in.

**Do my files get uploaded to a server?**
On a LAN, file bytes stream directly between devices over WebRTC. Cross-network browser transfers use a
TURN relay by design, but it sees only end-to-end encrypted ciphertext, never readable files, names, or keys.
The CLI's `push`/`sync` over daemon-direct never route bytes through us, and neither do `send`/`receive`
and `text` in CLI v0.26.0 and earlier or with an older CLI peer; in the published CLI (v0.29.4), a
pairing-code session sends its ciphertext through the TURN relay whenever the server issues one.
`relayium up` and `relayium inbox send` deliberately upload ciphertext. Stored download links, whether created in the browser
or by `relayium up`, are encrypted before upload, so the server stores ciphertext.

**Is it really end-to-end encrypted?**
Yes. A per-transfer X25519 key exchange derives an AES-256-GCM key; keys exist only on the sender and
receiver. With advanced verification on, a 6-digit SAS code shown on both screens lets you detect a man-in-the-middle on the signalling endpoints; it is separate from the 6-digit pairing code, and the encryption itself does not depend on anyone comparing it.

**Do I need the iPhone or iPad app?**

For a one-time transfer, open Relayium in both browsers. To receive through
Device Inbox, install the [App Store app][ios-app],
sign in to the same account and enable Receiving. If you switch apps, receiving
may continue briefly. Reopen Relayium to catch up.

**Can I send files between different operating systems — say a Windows PC and an iPhone?**
Yes. Relayium runs in the browser, so it's fully cross-platform: Windows ↔ iPhone, Android ↔ Mac,
and Linux ↔ other devices. You can also [get the apps](https://relayium.com/apps) for
iPhone, iPad and Mac, the Android and Windows previews, or the CLI for macOS, Linux and Windows.

**What's the file-size limit?**
Realtime transfer has no server-imposed limit. In Chrome/Edge files stream straight to disk (size bound only by free space).
In Firefox/Safari they're buffered in memory, so Relayium warns above roughly 256 MB — a deliberately conservative estimate, not a hard limit.
That missing cap is not a recommendation: a realtime transfer rides one live session, so either side closing or
reloading the page ends it (brief transport drops can resume while both pages remain active). For large files use a
stored download link. Keep the sender page open until its upload finishes; after that the link remains available
until expiry even when either side closes the tab. Stored links are the bounded path: a per-file size cap, a
per-account daily quota, a monthly traffic allowance and a retention window, all shown in the app and at
[relayium.com/pricing](https://relayium.com/pricing). Realtime is at its best for quick small files and text.

**Can I send text, not just files?**
Yes. When both devices are online you can open a message session — its own end-to-end encrypted
peer-to-peer connection, with its own optional SAS to compare: links, commands, and multiline code arrive
exactly as typed, up to 65,536 UTF-8 bytes per message. Relayium never stores message bodies or server-side
history; there's no offline messaging, though either endpoint can retain received text. Anything
larger goes as a file. The terminal has its own equivalent, `relayium text <code>` — in the
published CLI (v0.29.4) it can also meet a Relayium app or the web page; in CLI v0.26.0 and earlier it
is CLI to CLI only, since the two transports don't pair there.

**Can I send across different networks / over the internet?**
Yes — via a pairing code. Browser cross-network sessions use an encrypted TURN relay by design that only
ever sees ciphertext. Creating a file or text code requires sign-in; joining with that code does not. See the
[Security page](https://relayium.com/security).

**How is this different from Snapdrop or PairDrop?**
Same browser + WebRTC + LAN idea, but Relayium adds an application-layer E2E encryption layer
(X25519 + AES-256-GCM) and an optional SAS verification code on top of WebRTC's DTLS — so a malicious signaling
server can't read or MITM the transfer undetected. See the [comparison table](#how-does-relayium-compare).

## Contributing

Issues, ideas, and PRs are welcome — especially security review of the crypto and transfer layers.

```bash
# Web tests / type-check
(cd web && npx vitest run && npm run check)

# Server tests: the ordinary lane, then the ~20-minute real-time relay-renewal tests under -race
scripts/test/go-local.sh          # or: scripts/test/go-local.sh ordinary
```

Plain `go test ./...` is not enough: the relay-renewal tests wait out real credentials and push
`server/cmd/relayium` past Go's 10-minute package default. The script uses CI's exact selectors, but it is a
subset of the Go workflow, not all of it — see [`docs/CI-PLATFORM-BOUNDARY.md`](docs/CI-PLATFORM-BOUNDARY.md).

Please read [`docs/superpowers/specs/`](docs/superpowers/specs/) for the design rationale before proposing
larger changes — but read it as **dated design history, not as current implementation authority**. Those
plans and specs record what was intended on the day they were written; several describe slices that were
later reshaped, deferred, or dropped. When a spec and the code disagree, the code, its tests, and the wire
contracts in [`docs/protocol/`](docs/protocol) are what is true. See
[`docs/superpowers/README.md`](docs/superpowers/README.md).

## License

Relayium is **open core** — different parts of this repository use different open-source licenses,
chosen per part rather than one blanket license for everything. See the [`LICENSE`](LICENSE) file for
the full index; in short:

| Part | License | What that means for you |
| --- | --- | --- |
| [`server/`](server) (signaling server, relay node, CLI) and [`web/`](web) (the app you use at relayium.com) | [AGPL-3.0](server/LICENSE) | You can run, study, modify, and redistribute it freely — including self-hosting it for yourself or your org. The one extra condition versus a permissive license: if you modify it and run your modified version as a network service for *other* people, you must publish your changes' source under the same license. This is what stops someone taking the whole stack (SEO content included) and standing up a competing hosted service without giving back. |
| [`apps/`](apps) (RelayiumKit and the macOS, iOS, Android and Windows clients) | [Apache-2.0](apps/LICENSE) | A fully permissive license — use it, embed it, ship modified versions closed-source if you like, no obligation to publish changes. It's Apache-2.0 rather than AGPL specifically so these clients can be distributed through the Apple App Store, whose terms conflict with GPL-family "no further restrictions" clauses. |
| [`docs/`](docs) (including the wire protocol spec in `docs/protocol/`) | [CC BY 4.0](docs/LICENSE) | Implement the protocol however you like, in any codebase, under any license — just credit Relayium as the source of the spec. Same terms for the rest of the docs (design notes, testing procedures). |

**If you already have a copy of Relayium from before this relicensing** (any commit prior to the one that
added this table), that copy remains MIT-licensed forever — relicensing doesn't and can't revoke a license
already granted. It only applies to versions published from here on.

Contributions are accepted under the [DCO](DCO) (sign off your commits with `git commit -s`) — see
[CONTRIBUTING.md](CONTRIBUTING.md#license).

[ios-app]: https://apps.apple.com/app/id6801142976

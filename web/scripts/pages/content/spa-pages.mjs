// web/scripts/pages/content/spa-pages.mjs — English copy for the SPA routes
// that have no localized static twin: /pricing, /cli and /device-inbox. All are
// public pages (the router calls /pricing "public marketing"), all were
// invisible to any crawler that doesn't run JavaScript, and none was in the
// sitemap before it was added here.
//
// Same doc shape as the mode pages (cross-network.mjs et al.) so shells.mjs can
// render all of them through one prose renderer. Copy mirrors
// src/lib/i18n/en.ts (pricingPage.* / cliPage.*) so the crawlable text and the
// rendered app say the same thing — deliberately with NO prices in it, because
// the plan tiers come from the billing API at runtime and a number hardcoded
// here would be the next "1,000 vs 10" to go stale.

import appleListing from "../../../mac-app-store-release.json" with { type: "json" };

export const pricing = {
  // title/description mirror pageMeta()'s pricing branch exactly (pricingPage
  // title + " · Relayium", and pricingPage.subtitle) — see the note in shells.mjs.
  title: "Simple, honest pricing · Relayium",
  description:
    "Same-network file and live-text transfers are always free. Billable cross-network relay traffic and hosted links draw on your plan's monthly traffic allowance and storage cap. Relay traffic and uploads your own node carries don't use the traffic allowance, but files stored on it still count toward your storage cap, and downloads served through Relayium still count.",
  hero: {
    h1: "Simple, honest pricing",
    pitch:
      "Same-network file and live-text transfers are always free. Billable cross-network relay traffic and hosted links draw on your plan's monthly traffic allowance and storage cap. Relay traffic and uploads your own node carries don't use the traffic allowance, but files stored on it still count toward your storage cap, and downloads served through Relayium still count.",
    cta: "See the plans",
  },
  how: {
    heading: "Always free",
    steps: [
      "Local network (LAN) transfers — instant, no account needed.",
      "The CLI's server-to-server modes — relayium serve with push or sync — go straight between your own machines and never touch Relayium's servers, so they use no allowance. The CLI's pairing-code sessions (send / receive for files, text for ephemeral text, and pair) can be metered: whenever the server issues a relay for the code, every byte goes through that encrypted relay, and it counts toward the monthly traffic allowance of the account that minted the code when the relay reports it as billable usage — the relay nodes Relayium operates do, while Relayium's coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance — their legacy usage ingest is disabled, and their optional accounting ingest is off by default and, if configured in shadow mode, records measurements without writing to the billing ledger, usage periods or any allowance. That is usage accounting, not a per-transfer charge. Minting a pair, send or text code needs an account with traffic allowance left; joining one never needs an account.",
      "End-to-end encrypted: files have no size limit, while live text needs both ends online and leaves no message bodies or server-side history on Relayium servers — each device can still copy or keep what it receives. On direct paths, your files and messages go straight between devices — they never touch our servers.",
    ],
  },
  why: {
    heading: "What you pay for",
    items: [
      {
        title: "Relay bandwidth",
        desc: "Cross-network file or text transfers in the browser, and the CLI's pairing-code sessions whenever the server issues a relay, go through an encrypted relay by design rather than as a fallback, so they connect through strict firewalls and NATs. Those bytes count against the same monthly traffic allowance as hosted uploads and downloads when the relay that carries them reports them as billable usage, as the relay nodes Relayium operates do (its coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance: their optional accounting ingest is off by default and, if configured in shadow mode, only records measurements); every account gets one, and paid plans raise it. This uses real bandwidth.",
      },
      {
        title: "Temporary hosted storage",
        desc: "Send to someone who's offline; we hold the encrypted file until they download it or it expires, then it's deleted. It occupies your storage cap while it is live, and the bytes moved count against your monthly traffic.",
      },
      {
        title: "Higher limits",
        desc: "Four separate limits rise as you move up tiers: the monthly traffic allowance, the cap on storage held live at once, the retention window, and the daily upload quota.",
      },
      {
        title: "No ads, no data selling",
        desc: "Relay bandwidth and hosted storage are our only real costs, so that's all paid plans fund. It keeps Relayium sustainable and independent.",
      },
    ],
  },
  compare: {
    heading: "Carry your own traffic: run your own node",
    items: [
      {
        title: "Bring your own node",
        body: "Relayium is open source. Spin up your own relay + storage node on any machine you control — a VPS, a home server, an old laptop — with a single install command. Bytes relayed through it and uploads stored on it stop using your monthly traffic allowance, though those files still count toward your storage cap, and every download of them is carried by Relayium and counts as usual. You bring the bandwidth; we provide the software.",
      },
    ],
  },
  faq: {
    heading: "Frequently asked questions",
    items: [
      {
        q: "Is it really free?",
        a: "Yes for the direct paths. Same-network file or live-text transfers and the CLI's server-to-server modes (serve with push or sync) are end-to-end encrypted and completely free — you don't even need an account to receive a file or join a text session. Files are unlimited in size; ephemeral text requires both devices online, and Relayium servers keep no message bodies or server-side history — though each device can copy or keep the text it receives. Cross-network relay — in the browser, and in the CLI's pairing-code sessions whenever the server issues a relay — and hosted storage draw on allowances that every account gets, Free included: a monthly traffic allowance counting billable relayed bytes — those the relay nodes Relayium operates report; its coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance: their optional accounting ingest is off by default and, if configured in shadow mode, only records measurements — together with hosted uploads and downloads, a separate cap on storage held live at once, a retention window, and a daily upload limit. You pay only when you need more.",
      },
      {
        q: "What's the difference between direct and relayed transfers?",
        a: "A direct transfer sends files or live text straight from one device to the other — fastest, and free; that's how same-network browser transfers and the CLI's server-to-server modes (serve with push or sync) work. Cross-network browser transfers, and the CLI's pairing-code sessions (send / receive, text, pair) whenever the server issues a relay, go through an encrypted relay by design rather than as a fallback, so they connect reliably through strict firewalls and NATs — the relay only ever carries ciphertext, and the bytes it moves count against the same monthly traffic allowance as hosted uploads and downloads when that relay reports them as billable usage — the relay nodes Relayium operates do, while Relayium's coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance — their legacy usage ingest is disabled, and their optional accounting ingest is off by default and, if configured in shadow mode, records measurements without writing to the billing ledger, usage periods or any allowance.",
      },
      {
        q: "Why is there a paid tier at all?",
        a: "Relay bandwidth and hosted storage cost real money. Rather than run ads or sell data, we charge for exactly those costs, so the project stays sustainable and independent. Anything that's free for us to run stays free for you.",
      },
      {
        q: "Can I avoid paying entirely?",
        a: "Your own node can reduce metered traffic. Relayium is open source, so you can host relay and storage on hardware you control. Bytes relayed through it and uploads stored on it stop counting against your monthly traffic allowance. Files stored on it still count toward your storage cap, and downloads Relayium carries — including every download of those files — still use your allowance. Add a node from your account page.",
      },
      {
        q: "Can I change plans later?",
        a: "Anytime. Upgrades apply immediately (prorated); downgrades take effect at the end of your current billing period, and you can cancel a pending downgrade whenever you like — no refunds or surprise charges.",
      },
      {
        q: "How does billing and cancellation work?",
        a: "Payments are handled securely by Stripe. Cancel anytime from Manage billing; your plan stays active until the end of the paid period, then reverts to Free.",
      },
    ],
  },
  learnHeading: "Learn more",
};

// The crawlable /cli. It has to carry the same taxonomy and the same product
// claims as the rendered page, because a non-rendering client sees only this.
//
// Three things this shell got wrong until now, all of them claims rather than
// wording:
//
//   * Device Inbox was absent entirely. The mode that answers "get this file
//     onto my server" did not exist for any crawler, so the mode list read as
//     six. (2026-09-30: pair makes it seven, and the CLI now sends into an
//     inbox too — `relayium inbox send`.)
//   * "Verified and resumable … every file … an interrupted transfer resumes"
//     was a blanket promise over all modes. Neither half is true across the
//     board: the zero-dependency tar fallback verifies nothing, and resume is
//     two different per-mode behaviours rather than one property — `sync`
//     continues a partial destination on a LATER run, `relayium down` reconnects
//     and continues by HTTP Range WITHIN one run (and deletes the partial output
//     when it gives up), and push/pull do neither. The first correction here
//     over-swung to "resume is a sync feature", which is its own untrue
//     sentence; see the security item below.
//   * The --server answer omitted `text`, which takes it too.
//
// And the install step said one command downloads a binary "for your OS", with
// Windows as an aside — which reads as though `curl … | sh` covers Windows.
export const cli = {
  // title/description mirror cliPage.metaTitle / metaDesc exactly — see the note
  // on `pricing` above.
  title: "Relayium CLI — encrypted file and text transfer from the terminal",
  description:
    "A single binary for macOS, Linux and Windows: send by pairing code, open a live two-way session, push server-to-server, mirror a folder, share ephemeral text, upload now and download later, or send to and receive into a Device Inbox. Free and open source.",
  hero: {
    h1: "Relayium CLI",
    pitch: "Move files between machines — directly, through your devices, or with Relayium Cloud.",
    cta: "Install the CLI",
  },
  how: {
    heading: "Install",
    steps: [
      "macOS and Linux: one command downloads a prebuilt binary and puts it on your PATH — curl -fsSL https://relayium.com/install.sh | sh",
      "The installer checks the release's signature with openssl before it installs anything, and refuses to install when openssl is missing. RELAYIUM_ALLOW_UNSIGNED=1 overrides that and installs with checksum-only verification.",
      "Windows: download the portable ZIP for x64 or ARM64 from the releases page and put relayium.exe anywhere on your PATH. The installer above is a POSIX shell script and does not run on Windows; relayium update also cannot replace a running .exe there, so it prints the download URL instead.",
      "Or build from source with Go.",
      "Then relayium --help lists every command, and relayium help <command> prints that command's own usage — offline, with no account and no network request.",
    ],
  },
  why: {
    heading: "Choose by task",
    items: [
      {
        title: "Cloud",
        desc: "Another device can be offline. relayium up encrypts on this machine, uploads only the ciphertext and prints a link; relayium down fetches and decrypts it anywhere, with no account. Uploading requires relayium login and counts against your account's storage cap, traffic allowance, daily quota and retention window. The key travels in the link's #k= fragment and never reaches the server, which stores ciphertext including file names: the encrypted copy stays stored until its retention expires, but losing the link loses the only key that can decrypt it. It is the same link the website makes. A download recovers inside the run that started it: relayium down reconnects a dropped or stalled connection up to five attempts and continues by HTTP Range from the last complete encrypted frame, and when those attempts are spent it deletes the partial output instead of leaving a truncated file. An upload can be made recoverable only by choosing it before it starts: on a current CLI (relayium up --help lists --resumable), relayium up --resumable encrypts once into a private local ciphertext copy and records the operation, and after an interruption, even in a new process, relayium up --resume <operation> continues the same upload session from that same copy and key, for the same account and server, without rereading your files or silently starting a replacement upload. relayium up --discard <operation> removes only the local recovery state; it does not cancel anything on the server or refund traffic, and an interrupted request can already have used traffic.",
      },
      {
        title: "Device Inbox",
        desc: "Another device can be offline. Send files into a folder on a machine you own — from a browser, a native app, or the CLI with relayium inbox send — and receive them there with the CLI's own receiver. relayium inbox devices lists the account's devices, inbox send --to <device> encrypts and queues a delivery (sending needs only relayium login), and inbox sent, cancel and retry follow it up; queued is not saved, and --wait stays until the device reports it saved. To move files directly between two of your own servers, use serve with push or sync. Both ends must be signed in to the same account, and receiving stays off until someone at that machine turns it on there. If the machine is offline the encrypted task waits in the queue; until that machine reports it wrote the file to disk, the status says the ciphertext is uploaded, never that it arrived. The content key is sealed to a public key that machine published, so Relayium never sees the plaintext, the file names or the folder structure, and an existing file is never overwritten. There is no official Relayium container image.",
      },
      {
        title: "text",
        desc: "Both devices are online. Ephemeral encrypted messages between two terminals: one runs relayium text to mint a 6-digit pairing code — that side needs relayium login — and the other joins with the printed relayium text CODE, which needs no account. Both ends stay online for the session; it is an end-to-end encrypted session, Relayium servers keep no message bodies and no server-side history, and the machine on the other end can of course copy or keep what it receives. One message is at most 65,536 bytes of UTF-8; anything larger is a file. The other end can also be relayium pair, a Relayium app or the web page, and whenever the server issues a relay for the code every message goes through it; the relayed bytes count toward the traffic allowance of the account that minted the code when the relay reports them as billable usage (the relay nodes Relayium operates do; its coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance: their optional accounting ingest is off by default and, if configured in shadow mode, only records measurements). Verification is opt-in: --verify stops to compare the SAS and needs a terminal to answer.",
      },
      {
        title: "send / receive",
        desc: "Both devices are online. Send files to another person across networks. relayium send mints a 6-digit pairing code, good for 5 minutes, and prints the exact command the other end runs; minting needs relayium login and the receiver needs no account. The other end can be relayium receive, relayium pair, a Relayium app or the web page. Whenever the server issues a relay for the code, every byte goes through that encrypted relay — even when the two ends could reach each other directly — and counts toward the monthly traffic allowance of the account that minted the code when the relay reports it as billable usage (the relay nodes Relayium operates do, while Relayium's coturn TURN servers can also contribute accepted usage when configured for billable accounting, subject to authentication, attribution and accounting acceptance — their legacy usage ingest is disabled, and their optional accounting ingest is off by default and, if configured in shadow mode, records measurements without writing to the billing ledger, usage periods or any allowance); only when no relay is issued do the two ends connect peer to peer. Both ends print a 6-digit verification code (SAS) derived from the keys the two ends exchanged, a different value from the pairing code. Comparing it out of band is optional (--verify stops for it) and confirms the keys were not substituted and that the rendezvous service did not impersonate either endpoint; it authenticates the endpoints, not every network hop, and only when someone actually compares it.",
      },
      {
        title: "pair",
        desc: "Both devices are online. A live, two-way session with another device: once linked, files, folders and messages go both ways until either side leaves. relayium pair mints a 6-digit code (that side needs relayium login); the other side runs relayium pair CODE, which needs no account, or types the code into a Relayium app or the web page. In the session /send offers files or folders, /accept saves what was offered into --dest, /decline refuses it and /quit leaves; --accept accepts every batch without asking. Received files are only ever created new under --dest, and nothing existing is overwritten. The same relay rule as send / receive applies, and --verify stops to compare the SAS before anything is accepted or sent.",
      },
      {
        title: "serve",
        desc: "A machine you manage. The direct server-to-server listener: one host runs relayium serve, the other pushes straight into its --dir over a pinned TLS 1.3 connection. No relay, no SSH, no pairing code, no account. Trust is that host's authorized_fingerprints file and nothing else — logging in to a Relayium account grants no one filesystem access here. In a terminal it asks you to approve each new pusher once; with no terminal an unknown pusher is rejected, so pre-authorize it with relayium authorize. --bind is empty by default, which listens on every interface including public ones.",
      },
      {
        title: "sync",
        desc: "A machine you manage. Use SSH for two-way sync with matching clients. Preview and initialize once before starting --interval. For a one-way mirror use relayium://. Current receivers compare size and SHA-256. Use --checksum to require content comparison on the receiver. sync resumes across runs: it skips matching files and can reuse verified prefixes. An interrupted file without a verified prefix starts again. Use --check to test the connection without sending file data and --exclude to apply your own filters. With the current CLI, one command automatically splits large selections into batches of up to 100,000 regular files and a 32 MiB directory index each. Use both current endpoints for receiver checkpoints on files of at least 1 MiB. Restart the same sync to reuse a matching checkpoint. Keep serve running without --once for multiple batches. Multi-batch sync refuses --delete. --watch provides ongoing synchronization. A mirror keeps the current state only. With the current CLI on both ends and serve running without --once, ordinary sync reconnects up to eight times after a temporary interruption and shows receiver verification progress. A sync with --delete disables reconnect within an attempt.",
      },
    ],
  },
  compare: {
    heading: "Security & integrity",
    items: [
      {
        title: "Verification is per-mode, not a blanket promise",
        body: "push, pair, send and receive verify every transferred file by SHA-256. Current receivers compare size and SHA-256. Use --checksum to require content comparison on the receiver. Cloud and Device Inbox verify on the receiving side before anything is written, and Device Inbox reports saved only once the file is durably on disk. The SAS that pair, send, receive and text print authenticates the endpoints only if someone actually compares it out of band.",
      },
      {
        title: "Resume means three different things, and none covers every mode",
        body: "sync resumes across runs: it skips matching files and can reuse verified prefixes. An interrupted file without a verified prefix starts again. relayium down resumes within a single run: it reconnects a dropped or stalled download by itself, up to five attempts, and continues by HTTP Range from the last complete encrypted frame; against a server that ignores Range it restarts the file inside that same run, and once the attempts are spent it deletes the partial output rather than leaving a truncated file — so a fresh relayium down starts from the beginning. relayium up resumes only when started with --resumable on a current CLI: relayium up --resume <operation> continues that same upload from its private local encrypted copy, even in a new process. push does not resume: it refuses a destination that already exists before any bytes are sent, so there is never a partial file to continue from, and --no-resume is accepted there only for compatibility. A copy or a mirror is also not a versioned backup — sync --delete propagates a deletion at the source, and nothing here keeps an earlier version of a file you overwrote.",
      },
      {
        title: "Logging in grants no filesystem access",
        body: "serve and push relayium:// trust exactly one thing — the fingerprint list on the receiving host — and that decision is separate from any Relayium account. Identity and trust live in ~/.config/relayium/, or wherever --config-dir points: this host's persistent key, the fingerprints of listeners you have pushed to (pinned on first contact and refused if they later change), and, on a listener, the pushers allowed to connect.",
      },
    ],
  },
  faq: {
    heading: "Frequently asked questions",
    items: [
      {
        q: "Do I need an account?",
        a: "For most of the CLI, no. push, serve, sync, relayium down, and joining a pair, send or text session with a code someone gave you all need no account. An account is required to upload with relayium up, to mint a pairing code for pair, send or text, and on both ends of Device Inbox. Signing in never grants anyone access to your filesystem. A current CLI keeps, in each configuration directory, a stable installation identity per server, so signing in again there reuses that installation's device entry and replaces its token rather than adding a device; the identity is a lookup hint, not a credential, copying the directory copies it, and a separate --config-dir is a separate installation.",
      },
      {
        q: "Can the other device be offline?",
        a: "In two modes. Cloud stores the encrypted file until someone fetches the link, and Device Inbox queues the encrypted task until that device comes back — an offline target is valid there, not a refusal. Everything else is live: text, send / receive and pair need both ends in the session at once — Relayium may relay the encrypted bytes but stores nothing — and serve and sync need the listener running.",
      },
      {
        q: "Which transfers can resume?",
        a: "Three, and they resume in different senses. sync resumes across runs: it skips matching files and can reuse verified prefixes. An interrupted file without a verified prefix starts again. relayium down resumes within a single run: it reconnects a dropped or stalled download on its own, up to five attempts, continuing by HTTP Range from the last complete encrypted frame, and deletes the partial output after the last failed attempt — so running it again starts from the beginning. relayium up resumes only if you chose --resumable before it started, on a current CLI: relayium up --resume <operation> continues the same upload session from its private local encrypted copy, for the same account and server, even after the process exited, and relayium up --discard <operation> removes only that local state. push does not resume: it refuses a destination that already exists before any bytes are sent, and --no-resume is accepted there only for compatibility.",
      },
      {
        q: "How does verification differ by mode?",
        a: "push, pair, send and receive verify every transferred file by SHA-256. pair, send and receive additionally print a 6-digit SAS derived from the keys the two ends exchanged, which proves something only if someone compares it out of band — --verify stops for that. text has the same optional SAS and no files to verify. Current receivers compare size and SHA-256. Use --checksum to require content comparison on the receiver. Cloud and Device Inbox verify on the receiving side before writing.",
      },
      {
        q: "Which platforms does it run on?",
        a: "macOS, Linux and Windows — a single static binary. macOS and Linux install with one shell command; Windows is a portable ZIP from the releases page, because that installer is a POSIX shell script.",
      },
      {
        q: "Can I point it at my own server?",
        a: "Yes — --server https://your-domain points login, up, down, pair, send, receive and text at a self-hosted Relayium instance, so pairing codes are minted by your server too. login and up require https:// — a plain http:// server is refused unless it is on this machine (loopback). For up it must be the server you are logged in to; the token is never sent elsewhere.",
      },
    ],
  },
  learnHeading: "CLI guides",
};

export const deviceInbox = {
  iosDownload: { href: appleListing.url, label: "Download on the App Store for iPhone and iPad" },
  // title/description mirror deviceInboxPage.metaTitle / metaDesc exactly — see
  // the note on `pricing` above. shells.test.mjs asserts the equality, because
  // the SPA overwrites the served <head> on boot and a mismatch means a
  // rendering crawler and a non-rendering one read two different pages.
  title: "Device Inbox — send to your own phone, tablet, Mac, PC or server · Relayium",
  description:
    "Send a file from your browser to your phone, tablet, computer or server. Relayium encrypts it in the browser, queues it while that device is offline, and calls it saved only after the device has verified and durably written it to disk.",
  hero: {
    h1: "Device Inbox",
    pitch:
      "Send a file from any browser to your own phone, tablet, Mac, PC, NAS or server. It is encrypted before it leaves the browser, it waits in a queue while the device is offline, and it is only ever called saved once that device says it wrote the file to disk.",
    cta: "Set up a device inbox",
  },
  how: {
    heading: "How it works",
    steps: [
      "Sign in on the receiving device and switch receiving on. Choose a folder if prompted. Mobile apps use their own storage.",
      "In any browser: sign in to the same account and pick the device on this page. Your browser encrypts the files and seals the content key to that device before anything is uploaded.",
      "Relayium stores ciphertext and routing state. It cannot read the file, its name or the folder it is bound for, and it holds no key that could open it.",
      "If you chose to review deliveries, accept the transfer on the receiving device. It decrypts and verifies the file locally, then saves it without overwriting existing files.",
      "Uploaded is not saved: while the target is offline, downloading or verifying, the transfer is still on its way. Saved appears only after that device has decrypted the file, checked it against its manifest and committed it durably to the folder.",
    ],
  },
  why: {
    heading: "Your platform",
    items: [
      {
        title: "Linux server — available now",
        desc: "An always-on VPS, NAS or home server. Sign in once, download the short installer and read it before it gets root: it creates /srv/relayium-inbox, makes a dedicated low-privilege account, enrols the receive key and installs a hardened systemd system unit that starts now and after every reboot. Files land in /srv/relayium-inbox, nothing existing is overwritten, and systemctl status, journalctl, inbox pause/resume and inbox disable control it.",
      },
      {
        title: "Linux desktop — available now",
        desc: "Your own workstation receiving into your own home directory, via the CLI and a systemd --user service. Deliberately not the unattended server deployment: a user service stops when you log out unless you enable lingering, which needs root once.",
      },
      {
        title: "macOS — available now",
        desc: "The Mac app is published: install it from the Apps page, sign in to the same account, choose a receive folder and set Receiving to Ask every time or Automatic. It receives while it is running, including with its window closed, and Open at Login brings it back after you log in again. It is not a system daemon — quit it and it stops receiving, which is what the launchd command-line receiver below is for on a Mac you run unattended or administer over SSH.",
      },
      {
        title: "Windows — unsigned desktop preview",
        desc: "Get the unsigned Windows x64 desktop preview from the Apps page, sign in inside the app, select a receive folder and enable Receiving. Keep Relayium running; Quit or signing out of Windows stops receiving. The command-line receiver remains a foreground alternative. This is not a Windows system service.",
      },
      {
        title: "iPhone and iPad — available now",
        desc: "Install Relayium from the App Store and sign in to the same account. Open Device Inbox and set Receiving to Ask every time or Receive automatically from my account. Open Relayium → Received in the Files app to find saved files. Receiving may continue briefly when you switch apps. Reopen Relayium to catch up.",
      },
      {
        title: "Android — available now",
        desc: "The Android app receives too, since the 0.2.0 public preview: install the APK from the Apps page, sign in to the same account, open the Inbox screen and set Receiving to Ask or Automatic. It is off until you turn it on, and it receives on whichever screen you are on — but only while the app is open, with no background delivery. Deliveries land inside Relayium's own storage on the phone rather than a folder you pick; from the Inbox screen an entry can be opened, shared, or saved out to your own location. Clearing the app's data or uninstalling it deletes those copies. A phone can still be a sender instead: sign in at relayium.com in its browser and send from this page.",
      },
    ],
  },
  compare: {
    heading: "What it needs, and what it never does",
    items: [
      {
        title: "An account on both ends, and receiving switched on at the device",
        body: "Device Inbox is the one part of Relayium that writes to your own disk, so it is tied to an account rather than to a link anyone could hold. A device only accepts work from the account it is signed in to, and receiving stays off until someone with access to that machine turns it on there, choosing where deliveries land on the platforms that offer that choice. If the device is asleep or offline you can still send: the encrypted task waits in the queue and is delivered when it comes back.",
      },
      {
        title: "A share link is a different permission",
        body: "Relayium's public download links stay exactly what they were: whoever holds the full link can download that one file by hand. A link can never make one of your devices write to disk. The two permissions are deliberately separate, and holding a link gives no access to any device inbox.",
      },
      {
        title: "Boundaries that do not move",
        body: "Relayium never holds a key that can open your files, and file names and folder paths travel inside the encrypted manifest it never receives. An existing file is never overwritten, merged or deleted — a name collision gets a safe new name. Nothing received is opened, executed or unpacked, and received files are not made executable. A partly downloaded file is never presented as a complete one. You can pause receiving, revoke a device or delete queued work at any time.",
      },
    ],
  },
  faq: {
    heading: "Frequently asked questions",
    items: [
      {
        q: "Do I need an account?",
        a: "Yes, on both ends, and it has to be the same account. This is the only part of Relayium that writes to a disk you own, so it is tied to an account rather than to a link. There is no way to make someone else's device receive from you.",
      },
      {
        q: "What happens if the target device is offline?",
        a: "You can still send. The encrypted task waits in the queue at Relayium and is delivered when the device comes back online. An offline device is a valid target, not a refusal.",
      },
      {
        q: "Does 'uploaded' mean the file is on my machine?",
        a: "No, and Relayium never merges the two. While the target is offline, downloading or verifying, the transfer is shown as still on its way. Saved appears only after that device has decrypted the file, verified it against its manifest and committed it durably to the folder you chose.",
      },
      {
        q: "Can someone with a share link write to my device?",
        a: "No. A public download link lets whoever holds it download that one file by hand, and nothing more. Automatic receiving only accepts work from your own account, and only after someone at the device switched it on.",
      },
      {
        q: "Which platforms can receive today?",
        a: "Linux servers, through the published installer and a low-privilege systemd system service, and Linux desktops through the CLI and a systemd --user service. macOS can receive in the published Mac app, or through the same command-line receiver under launchd on a Mac you run unattended. Windows has an unsigned desktop preview that receives while Relayium is running in your signed-in session, plus a foreground CLI receiver. Android has a foreground preview receiver. iPhone and iPad can send and receive with the App Store app. Open Relayium to receive queued deliveries.",
      },
      {
        q: "Can Relayium read my files or their names?",
        a: "No. Your browser encrypts the files and seals the content key to the target device before anything is uploaded. File names and folder paths are inside the encrypted manifest. The server keeps ciphertext, sizes, timestamps and routing state, and holds no key that could open any of it.",
      },
    ],
  },
  learnHeading: "Read more",
};

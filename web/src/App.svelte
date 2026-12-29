<script lang="ts">
  import { onMount, tick } from "svelte";
  import { formatSize } from "./lib/format";
  import { fade } from "svelte/transition";
  import { ready } from "./lib/crypto";
  import { SignalingClient } from "./lib/signaling";
  import { lanDeviceId } from "./lib/lan-device-id";
  import { isCurrentPage, watchCurrentPage } from "./lib/current-page";
  import { labelPeers } from "./lib/peer-labels";
  import { wsURL } from "./lib/transfer-link";
  import { roomCode as roomCodeStore, initRoomFromLocation } from "./lib/room.svelte";
  import { noteCliPeer } from "./lib/cli-peer.svelte";
  import type { Conn, ConnPath, RtcConfig } from "./lib/webrtc";
  import { applyRename } from "./lib/apply-rename";
  import { CapsAnnouncer, recordPeerCaps, retainPeers, resetPeerCaps } from "./lib/peer-caps.svelte";
  import { pastedText } from "./lib/paste-text";
  import MessagePanel from "./lib/MessagePanel.svelte";
  import ConfirmModal from "./lib/ConfirmModal.svelte";
  import { confirmDialog } from "./lib/confirm-dialog.svelte";
  import Icon from "./lib/Icon.svelte";
  import { collecting } from "./lib/collection-activity.svelte";
  import { createWakeLock } from "./lib/wakelock";
  import { registerServiceWorker, drainSharedFiles } from "./lib/share-target";
  import { progressPercent } from "./lib/progress-percent";
  import { requestNotifyPermission, notifyTransfer } from "./lib/notify";
  import { MAX_FILES } from "./lib/transfer";
  import type { Xfer } from "./lib/transfer-model";
  import { createPeerWorkspace, type PeerWorkspace } from "./lib/peer-workspace.svelte";
  import { createUnifiedTextOpener } from "./lib/unified-text-open";
  import { createActivityAnnouncer, type ActivityEdge } from "./lib/activity-announcement";
  import { recordTransfer, loadHistory, clearHistory, historyEnabled, setHistoryEnabled, type HistEntry } from "./lib/history";
  import { relayProbes } from "./lib/relay-probes";
  import { chooseRtcConfig, fetchIceConfig, measureRelays, type IceConfig, type RelayAvailability, type RelayEntry } from "./lib/ice";
  import { createRelaySelection, parseRelayRtt, type RelayGate } from "./lib/relay-selection";
  import { createRelayHistory, HISTORY_STORAGE_KEY, recordTransferSample } from "./lib/relay-history";
  import type { TransferSample } from "./lib/mixed-file-session.svelte";
  import { relayFailNote } from "./lib/relay-status";
  import { relayDeadline, type RelayDeadline } from "./lib/relay-deadline";
  import { renewGrantConfig } from "./lib/ice";
  import { createRenewRoundClient } from "./lib/relay-renew-round";
  import type { IceGrant } from "./lib/relay-renew-wire";
  import type { Peer } from "./lib/protocol";
  import { lang, dir, messages, legalUrl, pageUrl, type Messages, type StatusKey } from "./lib/i18n.svelte";
  import { applyHeadMeta, pageMeta } from "./lib/page-meta";
  import { startBrowserThemeColor } from "./lib/browser-theme-color";
  import LiveRestart from "./lib/LiveRestart.svelte";
  import { hasFiles, dropTarget, pickedFromInput, filesFromDataTransfer, type PickedFile } from "./lib/drag";
  import { dropWorkspaceFiles } from "./lib/workspace-file-drop";
  import { outbox, setOutbox, clearOutbox, uploadedRefs, uploadedFingerprint } from "./lib/outbox.svelte";
  import { resetPreupload } from "./lib/preupload.svelte";
  import { createStoredReceiver } from "./lib/preupload-receive.svelte";
  import { peerSupportsPreupload } from "./lib/peer-caps.svelte";
  // The pre-upload lane decision, and the gate and drain that read it. Not
  // inline here, because the answer has three states and the middle one is a
  // state machine over two signalling frames whose order this component cannot
  // control — see handoff-lane.svelte.ts.
  import {
    drainFor, handoffOwed, liveLinkFor, noteRosterPeers, notePeerCaps,
    pendingCountFor, pendingFilesFor, resetHandoffLanes,
  } from "./lib/handoff-lane.svelte";
  // …and the sender-side stop in front of that handoff. Separate from the lane
  // on purpose: the lane answers "which transport owes this peer these entries",
  // which is a protocol question, and this answers "may they leave yet", which
  // is the user's. See handoff-authorization.svelte.ts.
  import {
    authorizeHandoff, handoffAllowed, revokeHandoff, type HandoffContext,
  } from "./lib/handoff-authorization.svelte";
  import StoredIncoming from "./lib/StoredIncoming.svelte";
  import { needsSendConfirmation, shownSasCode, autoAcceptsIncomingText } from "./lib/verify-gates";
  import { canReleaseConfirmedSend, queuedReleaseTarget } from "./lib/confirm-send";
  import { verifyPeers, setVerifyPeers } from "./lib/verify-pref.svelte";
  import TransferSpeedPref from "./lib/TransferSpeedPref.svelte";
  import { folderUploadSupported } from "./lib/platform";
  import { reveal } from "./lib/reveal";
  import Nav from "./lib/Nav.svelte";
  import { currentRoute, syncRouteFromLocation, downloadId, navigate, setNavGuard, PRICING_PATH, CROSS_PATH } from "./lib/router.svelte";
  import { loginOpen } from "./lib/login.svelte";
  import { showsTransferSurface, showsPeerRoster } from "./lib/transfer-surface";
  import Hero from "./lib/Hero.svelte";
  import DeviceRadar from "./lib/DeviceRadar.svelte";
  import LanInvite from "./lib/LanInvite.svelte";
  import LanPathRail from "./lib/LanPathRail.svelte";
  import QuotaNotice from "./lib/QuotaNotice.svelte";
  import {sameOfferSource,mixedDestination} from "./lib/mixed-consent";
  import TransferDetails from "./lib/TransferDetails.svelte";
  import {pickSaveTarget, supportsSharedFolder} from "./lib/filesink";
  import ReceiveActions from "./lib/ReceiveActions.svelte";
  import WorkspaceHeader from "./lib/WorkspaceHeader.svelte";
  import QueuedBatches from "./lib/QueuedBatches.svelte";
  import PendingFiles from "./lib/PendingFiles.svelte";
  import DebugPanel from "./lib/DebugPanel.svelte";
  import UpdateNotice from "./lib/UpdateNotice.svelte";

  // Route pages are code-split and loaded on first navigation, so they stay out of
  // the initial bundle (the LAN transfer home path is what loads first). The import
  // promise per route is memoized so a component's reactive prop changes (e.g.
  // CrossPage during a transfer) don't re-trigger the import or flash the await.
  const routeLoaders = {
    collect: () => import("./lib/CollectionPage.svelte"),
    receive: () => import("./lib/CollectionGuest.svelte"),
    download: () => import("./lib/DownloadPage.svelte"),
    cross: () => import("./lib/CrossPage.svelte"),
    offline: () => import("./lib/OfflinePage.svelte"),
    me: () => import("./lib/MePage.svelte"),
    cli: () => import("./lib/CliPage.svelte"),
    apps: () => import("./lib/AppsPage.svelte"),
    "device-inbox": () => import("./lib/DeviceInboxPage.svelte"),
    pricing: () => import("./lib/PricingPage.svelte"),
    "verify-email": () => import("./lib/VerifyEmail.svelte"),
    "reset-password": () => import("./lib/ResetPassword.svelte"),
    "set-password": () => import("./lib/SetPassword.svelte"),
    "magic-link": () => import("./lib/MagicLink.svelte"),
    "account-delete": () => import("./lib/AccountDeleteConfirm.svelte"),
    "account-reactivate": () => import("./lib/AccountReactivate.svelte"),
    // 不是路由，是首页折叠线以下那一大块 —— 借用同一个记忆化加载器，省得再写一套。
    "home-sections": () => import("./lib/HomeSections.svelte"),
  } as const;
  const routeCache = new Map<string, ReturnType<(typeof routeLoaders)[keyof typeof routeLoaders]>>();
  function routePage<K extends keyof typeof routeLoaders>(key: K): ReturnType<(typeof routeLoaders)[K]> {
    let p = routeCache.get(key);
    if (!p) { p = routeLoaders[key](); routeCache.set(key, p); }
    return p as ReturnType<(typeof routeLoaders)[K]>;
  }

  // Concise label for a completed transfer's history entry: the first file's
  // name, plus a "+N" count when the batch had more than one.
  const xferLabel = (x: Xfer) =>
    x.files.length === 1 ? x.files[0].name : `${x.files[0]?.name ?? "?"} +${x.files.length - 1}`;

  // Reactive state
  let connState = $state<"connecting" | "ready" | "reconnecting">("connecting");
  let unsupported = $state(false);
  let selfName = $state("");
  let selfId = $state("");
  let selfIP = $state("");
  let peers = $state<Peer[]>([]);

  /** 粘贴进来的草稿，交给面板预填。 */
  let textCompose = $state("");
  const workspace: PeerWorkspace = createPeerWorkspace({
    selfId: () => selfId,
    // Said, not swallowed. An over-limit selection is refused whole now, and a
    // refusal nobody sees is the silent truncation this replaced wearing a
    // different face. `flash` is the same notice a drop onto a peer that is too
    // old already uses.
    onSendRefused: () => flash(messages[lang()].tooManyFiles(MAX_FILES)),
    joined: () => joinedRoom,
    // The room refused or expired this page's membership. In a code room that is
    // exactly `linkDead` — a close before we ever joined — and it means no
    // rebuild offer will ever be delivered, so a link that drops afterwards is
    // terminal rather than recoverable.
    rejoinRefused: () => linkDead,
    relayDeadline: () => relayBound,
    // Relay renewal (docs/protocol/relay-renew-v1.md). Both halves are wired
    // here because both belong to the ROOM: the socket that carries the round
    // request is the server's authority for "this is one of the two original
    // peers", and the relay this page committed to is what a renewed
    // configuration has to be built against.
    requestRenewRound: (round, rid) => renewRounds.request(round, rid),
    renewedConfig,
    peerIds: () => peers.map((peer) => peer.id),
    unsupported: () => unsupported,
    signaling: () => signaling,
    // The one dependency that reaches a `link/1` transport constructor
    // (peer-workspace → mixed-session → peer-link), and so the one read that
    // records the room's commitment. See `linkRtcConfig`.
    rtcConfig: () => linkRtcConfig(),
    // Routing evidence only (relay-history.ts): never activity, never renewal.
    onTransferSample: (sample) => onTransferSample(sample),
    // The gate the link manager holds its first legal `link/1` frame behind —
    // this room's whole readiness, not only its relay agreement. See `roomGate`.
    relayGate: () => roomGate,
    requestNotify: requestNotifyPermission,
    // Pre-upload key handoff (frame kind 12). A PULL of the CURRENT set, asked
    // again on every (re)established transport — which is exactly the protocol's
    // retry rule, expressed as "there is no remembered partial state to be
    // wrong about".
    //
    // Room-guarded, because the pull happens LATE: it runs inside the send
    // chain, at seal time, which can be well after the frame was scheduled. A
    // stored object belongs to the room it was uploaded into, so a set pulled
    // while this page is between rooms could name objects the link's peer can
    // only 404 on. The room boundary already empties the set — the sender's own
    // `resetPreupload`/`startPreupload` on a re-mint, this effect's on the way
    // out; this covers the window around it, when `roomCode` has changed and the
    // socket is still bound to the room being left.
    //
    // And AUTHORIZATION-guarded, which is the sender-side stop itself. In a code
    // room with advanced verification on the batch waits for an explicit Send,
    // because the joiner might be someone who guessed a live code — but the
    // handoff does not travel in that batch. It rides the link, and a link
    // exists the moment the workspace is opened, which is the only way the code
    // the user is told to compare gets on screen. So without this the keys are
    // handed over one link BEFORE the person is asked anything, and there is no
    // second stop behind it: the receiver's accept step gates bytes landing on a
    // disk, and these bytes are already on a server that serves them to whoever
    // holds the key. `keysReleasedTo` is the answer, asked here — late, at the
    // wire — rather than remembered by whoever scheduled the frame.
    storedKeysToSend: (peerId) => (
      roomCode && roomCode === socketRoomKey && keysReleasedTo(peerId) ? uploadedRefs() : []
    ),
    onStoredKeys: (items) => storedReceiver.offer(items),
    supportsPreupload: peerSupportsPreupload,
  });
  /** Files a peer pre-uploaded and then handed us the keys to. Its own surface
   *  and its own accept step; see preupload-receive.svelte.ts. */
  const storedReceiver = createStoredReceiver();
  // 模板里读得最多的三个，取个短名字（getter 转发，响应式不丢）。
  const send = $derived(workspace.send);
  const recv = $derived(workspace.recv);
  const incoming = $derived(workspace.incoming);
  let combined=$state<{total:number;files:number;closed:number;bytes:number}>();
  const joined=$derived(incoming && !incoming.retry && storedReceiver.status==="prompt" &&
    sameOfferSource(incoming,storedReceiver.files) && supportsSharedFolder() ?
    {live:incoming,stored:storedReceiver.files,total:incoming.total+storedReceiver.total}:undefined);
  let choosingBoth = $state(false);
  function acceptDisplayed(snapshot:NonNullable<typeof joined>){
    if(choosingBoth || snapshot!==joined || snapshot.live!==workspace.incoming || snapshot.stored!==storedReceiver.files)return;
    choosingBoth = true;
    const files=[...snapshot.live.files,...snapshot.stored];
    combined={total:snapshot.total,files:files.length,closed:0,bytes:0};
    const stats=combined;
    const target=mixedDestination(files,()=>snapshot.live===workspace.incoming &&
      storedReceiver.status==="prompt"&&snapshot.stored===storedReceiver.files,bytes=>{
        if(combined===stats){stats.closed++;stats.bytes+=bytes;}
      });
    workspace.acceptFile(target);
    void storedReceiver.accept(target);
    void target.catch(() => {
      if (combined === stats) combined = undefined;
    }).finally(() => { choosingBoth = false; });
  }
  /** The one conversation lane there is: the link's own.
   *
   *  This used to be two getters. `workspace.text` deliberately RETAINED a
   *  non-idle legacy transcript while the link's lane was idle, and
   *  `surfaceText` existed to bypass that retention for every product side
   *  effect — auto-accept, the reveal/announcement, the new-message
   *  notification — because acting on a preserved transcript put an EARLIER
   *  peer's conversation on screen under the LINKED peer's name. With the legacy
   *  lane gone there is nothing to retain and nothing to bypass, so the router's
   *  answer and the surface's are the same object by construction rather than by
   *  two expressions somebody has to keep equal. */
  const surfaceText = $derived(workspace.text);
  function sendSurfaceText(body: string) { void workspace.sendText(body); }
  function acceptSurfaceText() { workspace.acceptText(); }
  function rejectSurfaceText() { workspace.rejectText(); }
  function clearSurfaceText() { workspace.clearText(); }
  function endSurfaceText() { workspace.endText(); }
  // 「高级验证」偏好，默认关。关的时候 SAS 不上屏，围绕比对它建立的额外确认步骤
  // 也一并省掉；开的时候完全恢复原来的行为。理由与边界写在 verify-pref 里——
  // 尤其是：这个开关**不**影响 commit-reveal / AEAD，也不影响接收文件的保存同意。
  const verifyOn = $derived(verifyPeers());
  /** 这条链路的 SAS，只有在偏好打开时才是可显示的。模板一律读这个而不是
   *  workspace.sasCode，避免某一处漏掉判断又把码渲染出来。 */
  const shownSas = $derived(shownSasCode(verifyOn, workspace.sasCode));

  /** Whether the unified panel's attachment controls are usable right now.
   *
   *  It asks the live workspace policy about the LINKED peer and nothing else.
   *  Deliberately not derived from the conversation: "is this conversation
   *  open?" and "can this link take another file?" are different questions, and
   *  answering the second with the first is what greyed the picker out during a
   *  live conversation. Picking during a transfer queues (see queuedBatches)
   *  rather than disabling, so this stays true through file work too; a torn-down
   *  or stale workspace has no linked peer and turns it off. */
  const unifiedAttachments = $derived(
    workspace.usingMixed && workspace.linkPeerId !== ""
      && !workspace.blocksNewIntent(workspace.linkPeerId),
  );

  /** How many links this page has torn down.
   *
   *  It exists to remount the unified MessagePanel, which keeps its draft in
   *  component state and stays mounted across a teardown (the transcript is
   *  still on screen). Without a remount, text typed for one peer would reappear
   *  in the composer of the NEXT authenticated link.
   *
   *  Counted on teardown and deliberately NEVER on establishment. The unified
   *  composer is on screen from "connecting…" onward precisely so that what
   *  someone types while the link comes up is not lost — and establishment is
   *  exactly when `linkGeneration` advances, so keying on that identity would
   *  delete what the composer exists to keep. An authenticated transport
   *  replacement holds the link, so it is not a teardown either. */
  let linkEpoch = $state(0);
  let hadLink = false;
  $effect(() => {
    const has = workspace.hasLink;
    if (hadLink && !has) linkEpoch++;
    hadLink = has;
  });

  // ── the unified workspace's one automatic step ───────────────────────────────
  // A mixed link is usually established by the FILE lane (files picked, dropped,
  // or handed over by the OS share sheet), which leaves the workspace promising a
  // composer that no one has opened. Open the text lane once per authenticated
  // link so the promise holds.
  //
  // "Once" is the safety property, not a nicety: every extra open raises another
  // consent prompt on the peer. The rule itself lives in unified-text-open.ts
  // where its lifecycle cases are directly testable; what stays here is only the
  // wiring. This effect deliberately writes NO state after the call and never
  // awaits it, so a resolution landing after Disconnect or a room switch is left
  // entirely to the lane's own attempt/generation guards — which is where it is
  // tested (peer-workspace.test.ts, mixed-text-session.test.ts).
  const textOpener = createUnifiedTextOpener();
  $effect(() => {
    const peerId = workspace.linkPeerId;
    const generation = workspace.linkGeneration;
    if (!peerId) return;
    if (!textOpener.shouldOpen({
      hasLink: workspace.hasLink,
      linkGeneration: generation,
      // The link's own lane. `workspace.text` IS that lane now, but this reads
      // it through the link so the sampling cannot drift if the router ever
      // grows a second answer again: a stale "ended" read here would permanently
      // suppress the single open this workspace promises. See surfaceText.
      textIdle: workspace.mixed.text.status === "idle",
    })) return;
    // Spend the generation BEFORE starting the open: openText is async, and a
    // synchronous re-evaluation between here and its first status write must not
    // be able to start a second one.
    textOpener.markOpened(generation);
    void workspace.openText(peerId);
  });

  // Client-local "recent transfers" log (localStorage-backed, this device only).
  // Refreshed after each recorded completion and on clear — never read live from
  // storage during render.
  let history = $state<HistEntry[]>(loadHistory());
  let historyKeep = $state(historyEnabled());
  let historyPreferenceFailed = $state(false);
  let notice = $state(""); // transient hint (e.g. "busy", "too many files")
  let dragActive = $state(false);
  let dragDepth = 0; // non-reactive: dragenter/dragleave fire per element; count to know when the drag truly leaves the window
  // The active room lives in the URL-driven store; read reactively here so a live
  // room switch (no reload) reconnects the socket via the effect below.
  const roomCode = $derived(roomCodeStore());
  let joinedRoom = $state(false);
  let linkDead = $state(false);
  // Why a relay is (not) available for this room — see RelayAvailability. Every
  // non-"ok" value used to be invisible: the UI only ever recognised "quota",
  // so a withheld or unreachable relay surfaced as a bare "connection failed".
  let relayStatus = $state<RelayAvailability>("ok");

  // Non-reactive locals
  let signaling: SignalingClient;
  // This installation's opaque LAN presence id (see lan-device-id.ts). Read once
  // at mount; "" when storage is unavailable, which simply means this browser
  // joins the way a client without the field does.
  let lanDevice = "";
  let socketRoomKey = ""; // which room the current socket is bound to; guards the reconnect effect
  let roomEpoch = 0; // bumped per room switch; discards a stale fetchIceServers response
  let reconnectTimer: ReturnType<typeof setTimeout> | undefined; // pending auto-reconnect after a WS drop
  // /api/ice 返回前的初始值。空列表：默认值放第三方 STUN 等于每次加载都可能先向它
  // 报到一次（公网 IP + 会话时序）。理由同 ice.ts 的 FALLBACK。
  let iceServers: RTCIceServer[] = [];
  // Multi-relay pool + the two peers' measured RTTs to it. Both sides run pickRelay
  // over the same (mine, theirs) data and converge on the same relay id — see the
  // relay-measurement block below.
  let relayPool = $state<RelayEntry[]>([]);
  // The credential boundary for a RELAYED unified link in this room, derived
  // once from the ICE config the moment it was fetched, and null whenever
  // nothing in that config relays (every LAN room, and a code room the server
  // issued no TURN username for). Derived here rather than inside the session
  // because `Date.now()` at FETCH time is what makes the skew correction a
  // duration on this clock — see relay-deadline.ts.
  let relayBound = $state<RelayDeadline | null>(null);
  let myRelayRtt = $state<Record<string, number>>({});
  let peerRelayRtt = $state<Record<string, number>>({});
  let selectedRelayId = $state<string | null>(null);
  // Build the RTCConfiguration for a new connection: prefer the relay the two
  // peers agreed is fastest, otherwise use every relay we were handed, and keep
  // "all" only when there is genuinely no relay (LAN). The reasoning — why
  // cross-network forces relay-only, and why a missing measurement must not
  // throw the pool away — is on chooseRtcConfig.
  //
  // It lives in ice.ts so it is unit-testable. In here it had no coverage at
  // all, and the case it got wrong (no relay selected yet on a pool-only
  // deployment) is exactly the one that stranded cross-network peers.
  //
  // The pool, the credentials and the transport policy are the same question for
  // every lane, so they are answered in one place. What differs is only WHICH
  // read of the relay choice reaches it, and that difference is the next two.
  const relayRtcConfig = (relayId: string | null): RtcConfig =>
    chooseRtcConfig({ iceServers, relays: relayPool }, relayId);
  /**
   * The read on the unified `link/1` path, and the only one that COMMITS.
   *
   * `takeChoice` rather than `selectedRelayId`, and that is not a rename: this
   * answer goes straight to the `link/1` transport constructor, so a read here
   * IS a connection committing to that relay for its whole life. The gate
   * records it, which is what stops a peer leaving later from taking the choice
   * back underneath a transport that already exists — see `relock` in
   * relay-selection.ts.
   */
  // Numeric, local-only browser performance entries. No room, address,
  // file, user or device identifiers. Keep only the latest sample per phase.
  let signalStart=0,connectStart=0;
  function measurePhase(name:string,duration:number){
    try{
      performance.clearMeasures("relayium."+name);
      performance.measure("relayium."+name,{start:0,duration:Math.max(0,duration)});
    }catch{/* unsupported in older engines */}
  }
  $effect(()=>{
    // Time the visible wait, including the relay gate. A cancelled attempt
    // must not contribute time to the next connection.
    const status = workspace.linkStatus;
    if (status === "connecting") {
      connectStart ||= performance.now();
      return;
    }
    if (status === "open" && connectStart) {
      measurePhase("pair.connection", performance.now() - connectStart);
    }
    connectStart = 0;
  });
  const linkRtcConfig = (): RtcConfig => {
    const id = relaySelection.takeChoice();
    if (id !== null) builtRelayIds.add(id);
    return relayRtcConfig(id);
  };
  /**
   * The relays this room has BUILT a connection on by agreement. A finished
   * transfer is evidence about a relay only if its observed path is one of
   * these — never a pool-fallback build. Room-scoped: emptied with the epoch.
   */
  let builtRelayIds = new Set<string>();

  // ── observed relay goodput (relay-history.ts / relay-performance.ts) ─────────────
  // Local, salted, bounded history of how completed transfers through each relay
  // actually went. It is what lets two peers that both have evidence prefer a
  // farther relay that moved their files much faster; with no evidence, or with
  // a peer that does not declare the same policy, the choice is the legacy RTT
  // one. Nothing here sends a byte or probes anything.
  const relayHistory = createRelayHistory({
    storage: {
      get: () => localStorage.getItem(HISTORY_STORAGE_KEY),
      set: (value) => localStorage.setItem(HISTORY_STORAGE_KEY, value),
    },
  });
  /** A coarse network class, where the browser offers one. No identifier. */
  function networkClass(): string {
    const type = (navigator as Navigator & { connection?: { type?: unknown } }).connection?.type;
    return typeof type === "string" ? type : "unknown";
  }
  /**
   * One clean batch finished on this side. Attributed to a relay only when the
   * connection's selected pair really ran through a relay this room agreed on
   * and built with; recorded only if it is still the same room afterwards.
   */
  function onTransferSample(sample: TransferSample) {
    measurePhase("live."+sample.dir+".duration",sample.activeMs);
    measurePhase("live."+sample.dir+".finalize",sample.finalizeMs);
    if(sample.writeMs!==undefined)measurePhase("live.recv.write",sample.writeMs);
    void recordTransferSample(relayHistory, {
      dir: sample.dir,
      bytes: sample.bytes,
      activeMs: sample.activeMs,
      creditWaitMs: sample.creditWaitMs,
      bufferWaitMs: sample.bufferWaitMs,
      finalizeMs: sample.finalizeMs,
      writeMs: sample.writeMs,
      stats: () => sample.link.conn.stats(),
    }, {
      epoch: relayMeasureEpoch + networkEpoch,
      pool: relayPool,
      builtIds: new Set(builtRelayIds),
      ownRtt: relaySelection.mine,
      net: networkClass(),
    }, () => relayMeasureEpoch + networkEpoch);
  }

  // ── nearest-relay selection ──────────────────────────────────────────────────────
  // Each peer measures its RTT to every pool relay; the maps are swapped over signaling
  // and both run pickRelay(mine, theirs) to converge on the fastest COMMON relay id
  // (symmetric → same result on both sides, no negotiation). Measurement starts at room
  // join, and each relay is published the moment it answers, so a dead node costs only
  // its own absence rather than the whole map.
  //
  // The one link/1 connection WAITS for that agreement — see relay-selection.ts — and by
  // the time one is wanted the wait is usually already over. It is also the only consumer
  // of the choice now, which is why `linkRtcConfig` may commit the room unconditionally:
  // there is no second, non-waiting reader left to record as a consumer that never was.
  // No effect on LAN either way (empty pool).
  let offline = $state(false);
  const probes = relayProbes(undefined, 5000);
  let relayMeasureEpoch = 0;
  let networkEpoch = 0;
  // The room's exchange, gate and choice. Plain (non-reactive) state on purpose:
  // rtcConfig() must read the value that is true at the instant a connection is
  // built, not the one a render happened to observe. The three $state fields
  // above are MIRRORS of it, kept for the debug panel.
  const relaySelection = createRelaySelection({
    // Sending only. The $state mirrors are written by syncRelayMirrors() after
    // the call that triggered this one, because `record` publishes BEFORE it
    // re-derives the choice — reading `selectedRelayId` from in here would
    // mirror the previous one.
    //
    // The goodput declaration rides in the SAME envelope as the RTT map, so a
    // peer can never weigh one against a stale copy of the other. Older clients
    // read `relayRtt` and ignore the sibling key.
    publish: (map, perf) => {
      if (!signaling) return;
      const envelope = perf ? { relayRtt: map, relayPerf: perf } : { relayRtt: map };
      for (const p of peers) if (p.id !== selfId) signaling.sendSignal(p.id, envelope);
    },
    performance: {
      estimate: (id, rttMs) => relayHistory.estimate(id, networkClass(), rttMs),
    },
  });
  function syncRelayMirrors() {
    myRelayRtt = relaySelection.mine;
    peerRelayRtt = relaySelection.theirs;
    selectedRelayId = relaySelection.selectedRelayId;
  }
  /**
   * This room's own `/api/ice` answer has not arrived yet.
   *
   * A real state now, and the point of the join no longer waiting for it: the
   * socket is opened and joined in the same turn the fetch starts, so for one
   * round trip this page is in a room whose pool, credentials and relay
   * deadline are all still coming. `relaySelection.suspend()` is what makes
   * that safe for the `link/1` path — it closes the gate `peer-link` holds its
   * first legal frame behind — and this flag is what keeps the room's relay
   * exchange from being decided against a pool of nothing.
   */
  let roomIcePending = false;
  /**
   * Relay maps that reached this page before the room had a pool to weigh them
   * against.
   *
   * Not droppable. A peer broadcasts its map when it sees this page join and
   * then once per probe that answers, so a peer that finished probing before we
   * arrived sends the greet and nothing after it — a map lost in this window is
   * lost for the ROOM, and the link is then built on the capped fallback rather
   * than the relay both peers agree is closest. `relaySelection.reset` empties
   * `theirs` when the pool lands, so these are replayed after it rather than
   * recorded now. Only real maps are held: everything else on this socket is a
   * frame `receive` would reject anyway.
   */
  let heldRelayRtt: Array<{ from: string; data: unknown }> = [];
  /** A peer's whole exchange is one greet plus one frame per relay it measured,
   *  and a pool is single digits — a backstop against a peer that never stops
   *  talking, not a working limit. */
  const HELD_RELAY_RTT_MAX = 32;
  /**
   * The peers a roster frame has NAMED during this window.
   *
   * A held map may only be departed by a roster that knew the peer. The hub
   * relays a signal and broadcasts a roster from two different goroutines, so a
   * roster computed before that peer joined can still reach this socket after
   * its map — and letting the older frame delete the newer one's evidence is
   * exactly the loss this buffer exists to prevent. Same discipline as
   * `relaySelection.noteRoster`, which cannot be reused here because it is
   * scoped to a room that already has a pool.
   */
  let heldRelayRoster = new Set<string>();
  /** A peer left before the pool arrived. Its map goes with it, exactly as
   *  `relaySelection.peerGone` drops one that had already been merged: a fresh
   *  grace a departed peer's measurements satisfy instantly is not a grace. */
  function dropHeldRelayRtt(peerId: string) {
    if (heldRelayRtt.length) heldRelayRtt = heldRelayRtt.filter((h) => h.from !== peerId);
  }
  /**
   * Work parked on this room's own `/api/ice` answer.
   *
   * `relaySelection.suspend()` closes the gate for the `link/1` path, and on its
   * own it is not enough for either half of this window:
   *
   *  - it releases on its OWN five-second deadline, which is a deadline about a
   *    peer that may never speak rather than about a configuration that has not
   *    arrived. A page that is merely slow to be answered would therefore build
   *    the very transport the join no longer waits in order to avoid: empty
   *    `iceServers`, empty pool, no credential, "all" transport policy — the
   *    default RTC configuration, committed to for the life of the connection.
   *  - and the retired file and text lanes never went through it at all, which
   *    is the reason the commit record below can now be unconditional.
   *
   * So readiness is ONE fact with ONE settler: `applyRoomIce`, running on this
   * room's real answer. There is deliberately no timeout of its own here.
   * `fetchIceConfig` already owns the per-attempt deadline, the retry, the
   * `Retry-After` cap and the decision about which failures are worth
   * repeating, and it can neither hang nor reject — an unreadable, stalled or
   * malformed `/api/ice` comes back as an `unavailable` STUN-only
   * configuration rather than as silence. That answer IS the fallback boundary,
   * and it is installed by the same call that opens this, so the degraded path
   * is reached by being told, never by giving up on being told.
   */
  let roomIceWaiters: Array<(live: boolean) => void> = [];
  /**
   * Wake everything parked, exactly once.
   *
   * `live: false` is a supersede — the room the work was parked for is gone —
   * and every caller abandons rather than building. The list is taken BEFORE
   * anything runs, so a callback that parks again (a link waiter handing itself
   * on to the relay gate) joins the next window rather than the one being
   * closed, and no waiter can be resolved twice.
   */
  function settleRoomIce(live: boolean) {
    if (roomIceWaiters.length === 0) return;
    const parked = roomIceWaiters;
    roomIceWaiters = [];
    for (const cb of parked) cb(live);
  }
  /**
   * **May this page build a transport for this room yet?**
   *
   * `true` once this room's own answer is installed, `false` when the wait was
   * superseded. One readiness answer for the whole page rather than one per call
   * site.
   *
   * It waits for the ANSWER, not for the relay agreement. `peer-link` waits for
   * both, because a `link/1` connection is long-lived and a mis-chosen relay
   * costs it twice the metered bandwidth for its whole life. This weaker wait is
   * what the retired lanes used, and it is kept because the page still has
   * non-link readiness questions to answer; nothing builds a transport from it.
   * So the wait ends in the turn `applyRoomIce` runs,
   * which is also why a LAN room, a codeless page and a STUN-only code are
   * exactly as immediate as they were: their answer settles this in the same
   * turn it lands, and once settled this resolves without yielding to a timer.
   */
  function whenRoomIce(): Promise<boolean> {
    if (!roomIcePending) return Promise.resolve(true);
    return new Promise<boolean>((resolve) => roomIceWaiters.push(resolve));
  }
  /**
   * The room's relay agreement, widened to the whole readiness question.
   *
   * `peer-link` asks this before it puts its first legal `link/1` frame on the
   * wire, and `relaySelection` can only answer the half it owns: "has this room
   * agreed on a relay yet?". During the window that question is being asked of a
   * selection that has no pool to agree about, and its own bounded deadline
   * answers "yes" five seconds in — for a room that still has no configuration
   * at all.
   *
   * Composed rather than corrected inside `relaySelection`, because the two
   * bounds are about different things and both are right. The configuration is
   * not bounded here at all (see `whenRoomIce`); the relay CHOICE stays bounded
   * exactly as it was, and that bound now starts from `reset` — that is, from
   * the moment a real pool exists to choose from.
   *
   * Ordering, which is what makes the second line safe: `applyRoomIce` runs
   * `startRelayMeasurement` — and so `reset`, synchronously — before it settles
   * this, so a waiter handed on below meets a gate already re-armed against THIS
   * room's pool. A pool-less answer leaves that gate open, so a LAN room and a
   * STUN-only code run the callback in the same turn, with no relay-map delay.
   */
  const roomGate: RelayGate = {
    ready: () => !roomIcePending && relaySelection.gate.ready(),
    notePeer: (peerId) => relaySelection.gate.notePeer(peerId),
    whenReady(cb) {
      if (!roomIcePending) { relaySelection.gate.whenReady(cb); return; }
      // Dropped on a supersede, exactly as `relaySelection.reset`/`suspend` drop
      // their own waiters and for the same reason: the socket, the peer and the
      // credentials it was parked for all belong to the room being left. Whoever
      // parked it has already been told — `workspace.resetRoom()` runs before
      // `resetRelaySelection`.
      roomIceWaiters.push((live) => { if (live) relaySelection.gate.whenReady(cb); });
    },
  };
  /**
   * Install the answer this room joined without.
   *
   * Everything here used to run before the socket existed. Nothing has moved
   * earlier — the pool, the credentials, the deadline and the transport
   * configuration all still start from the answer — and nothing that reads them
   * runs before this: what moved is the join, which reads none of them.
   */
  function applyRoomIce(ice: IceConfig) {
    iceServers = ice.iceServers;
    relayPool = ice.relays;
    relayStatus = ice.relayStatus;
    // The room's own credentials with their own expiry. Recomputed beside them
    // so the boundary can never outlive the config it came from.
    relayBound = relayDeadline(ice, Date.now());
    roomIcePending = false;
    // Resets the gate onto THIS pool and replays whatever was held for it. A
    // pool-less answer opens the gate in the same call, which is what keeps a
    // LAN room and a STUN-only code as immediate as they were.
    void startRelayMeasurement();
    // The peers that arrived during the window, re-noted against a pool that
    // now exists. `notePeer` is scoped to a room WITH one, so every roster frame
    // delivered before this line armed nothing at all — and `reset` has just
    // shut the gate again for a pooled room. Without this, a link parked below
    // would hand itself to a gate whose bounded grace nobody ever started, and
    // wait for a frame that in a two-peer code room has already been sent.
    // Departures cannot fire here: `reset` emptied the roster in the same turn.
    noteRelayPeers(peers.map((p) => p.id));
    // …and only now release what was parked, AFTER both: `reset` is what puts
    // THIS room's pool behind both config reads, and a build woken ahead of it
    // would read the previous room's — the whole thing the wait exists to stop.
    // `startRelayMeasurement` runs synchronously as far as `reset` and the
    // replay before it ever awaits a probe.
    settleRoomIce(true);
  }
  /**
   * The room's round exchange. One per page, rebound with the socket.
   *
   * Not recreated on a room switch — the socket object is reused too — but
   * `reset()` is called there, which settles every pending request with null.
   * Without that a grant issued for the room being LEFT could arrive after the
   * switch and be applied to the next room's link.
   */
  const renewRounds = createRenewRoundClient({
    send: (round, rid) => signaling?.sendIceRenew(round, rid),
  });

  /**
   * Turn a granted body into the configuration this link migrates onto.
   *
   * Three things happen here and each is deliberate:
   *
   *  - the body goes through the SAME sanitisers `/api/ice` does
   *    (`renewGrantConfig`), because a renewal introduces no second credential
   *    format and must not introduce a second parser;
   *  - the transport configuration is built by `chooseRtcConfig` against the
   *    relay this room already COMMITTED to, not a freshly re-measured one. A
   *    migration is not an opportunity to move the link to a different relay:
   *    the peers agreed on this one, and re-deciding here would mean the two
   *    sides could pick differently and never meet;
   *  - the boundary is derived at RECEIPT, against the clock now, exactly as
   *    the room's first configuration is. It is returned rather than installed
   *    — only a committed migration installs it.
   */
  function renewedConfig(grant: IceGrant) {
    const sanitized = renewGrantConfig({ iceServers: grant.iceServers, relays: grant.relays });
    if (!sanitized) return null;
    return {
      rtc: chooseRtcConfig(sanitized, relaySelection.selectedRelayId),
      deadline: relayDeadline(sanitized, Date.now()),
    };
  }

  function resetRelaySelection() {
    relayMeasureEpoch++; // supersede any in-flight measurement from the previous room
    builtRelayIds = new Set(); // and its builds: evidence never crosses rooms
    // Round requests belong to the room being left, along with its socket and
    // its credentials. Settled here — with the same discipline the gate's own
    // waiters get — so nothing can still be awaiting a grant when the next
    // room's window opens.
    renewRounds.reset();
    // Every build parked on the room being LEFT is superseded, never carried:
    // its peer, its socket and its credentials all belong to that room. Settled
    // FIRST, and with `live: false`, so nothing is still parked when the next
    // room's window opens below and nothing wakes up holding the wrong pool.
    // The same discipline `relaySelection.suspend()` applies to the gate's own
    // waiters, for the same reason — and exactly once, because `settleRoomIce`
    // empties the list before it runs a single callback.
    settleRoomIce(false);
    // The window opens here and closes in `applyRoomIce`. Held frames are
    // room-scoped like everything else: one rendezvous's measurements must
    // never be replayed into the next one's choice.
    roomIcePending = true;
    heldRelayRtt = [];
    heldRelayRoster = new Set();
    // Deliberately no deadline of this window's own — because `fetchIceConfig`
    // now genuinely has one. It bounds each attempt end to end (headers AND
    // body, `ICE_ATTEMPT_TIMEOUT_MS`) and classifies every failure into a
    // `relayStatus`, so it always answers; the only thing a timer here could do
    // is permit the empty configuration it exists to forbid — see
    // `whenRoomIce`. Until that bound existed this comment was a claim rather
    // than a fact: a `/api/ice` whose body never completed left this window
    // open for the life of the page.
    //
    // Suspended rather than emptied: the next room's pool is not known yet, and
    // saying "no relays" would open the gate for a window in which a link could
    // commit to a configuration belonging to neither room.
    //
    // **Called AFTER workspace.resetRoom(), and the order is load bearing.**
    // Suspending drops every waiter parked on the gate, because they belong to a
    // socket that no longer exists — so whatever parked them has to have been
    // told first. `resetRoom` closes the link manager, which rejects a held
    // `ensure` and drops a held offer; doing it the other way round would leave
    // a caller awaiting a promise nothing settles.
    relaySelection.suspend();
    syncRelayMirrors();
  }
  function broadcastRelayRtt() {
    relaySelection.greet();
  }
  // A peer on the roster is what starts the gate's bounded grace. Called from
  // the same handler as the greet above, because the two are the same fact seen
  // from both ends: we have somebody to send our map to, and somebody to wait a
  // bounded time for a map from.
  //
  // Deliberately roster-driven rather than capability-driven. A native peer
  // sends its capability hello BEFORE its relay greet and a browser peer sends
  // the greet first, so anything keyed on caps would arm the grace late for one
  // of the two — and late is exactly the failure this replaced. `peer-link`
  // notes the peer again from a request, an offer and an outbound intent, so a
  // roster frame that never arrives is not the only path.
  //
  // A roster is also the only thing that ever reports the OPPOSITE fact. The hub
  // sends `left` for a physical disconnect, but this page can miss one — its own
  // socket drops, and the roster it is handed on reconnect is the first and last
  // word on who left while it was away. So the frame is diffed, and the peers it
  // no longer names are retired through the same idempotent path an explicit
  // `left` takes: `relaySelection.peerGone` drops the departed peer's grace and,
  // with it, the RTT map a replacement peer's supposedly fresh grace would
  // otherwise settle on instantly, and `workspace.rosterPeerGone` retires what
  // the gate is holding on that peer's behalf.
  //
  // **Departures first, arrivals second.** A roster frame that swaps one peer
  // for another carries both, and arming the replacement's grace before the old
  // peer's map has gone is exactly the release this is closing.
  //
  // Scoped inside `relaySelection` to a room with a relay POOL, which a LAN room
  // never has — so the representative handoff `SignalingClient.onPeerLeft`
  // describes, where a roster id changes while the socket and DataChannel live
  // on, cannot reach any of this. See `noteRoster`.
  //
  function noteRelayPeers(ids: string[]) {
    const others = ids.filter((id) => id !== selfId);
    for (const gone of relaySelection.noteRoster(others)) workspace.rosterPeerGone(gone);
    // The same rule one round trip earlier. `noteRoster` is scoped to a room
    // with a pool, so during the pre-answer window it reports nothing at all —
    // which is exactly when the departed peer's map is in `heldRelayRtt` rather
    // than in the selection. Only a peer a PREVIOUS roster named may be departed
    // by this one; see `heldRelayRoster`.
    if (roomIcePending) {
      const present = new Set(others);
      if (heldRelayRtt.length) {
        heldRelayRtt = heldRelayRtt.filter((h) => present.has(h.from) || !heldRelayRoster.has(h.from));
      }
      heldRelayRoster = present;
    }
    for (const id of others) relaySelection.notePeer(id);
  }
  // Tell each peer what this build can do, so we know before ever offering a
  // connection. Same envelope as the relay-RTT broadcast above; peers that do not
  // understand it ignore it, and a peer that never announces is treated as not
  // supporting messages rather than probed for it.
  //
  // **Bounded and retiring, not one shot.** This used to be a loop that ran once
  // per roster event. A frame lost there is invisible here — this page stays
  // reactive and simply never learns what the peer speaks — but it is terminal
  // on a native pairing room, which waits a bounded window and then commits to a
  // legacy, composer-less lane it can never come back from. `CapsAnnouncer` owns
  // the repeat, the retirement on an answer, and the timer that stops when
  // nothing is owed.
  const capsAnnouncer = new CapsAnnouncer((peerId, signal) => signaling?.sendSignal(peerId, signal));
  /** Everyone in the room except this page. One expression, because the roster
   *  change and the current-page refresh below must not be able to disagree
   *  about who "the other peers" are — and because announcing to `selfId` would
   *  be a frame the server bounces and a hello this page recorded about itself. */
  const otherPeerIds = () => peers.filter((p) => p.id !== selfId).map((p) => p.id);
  function broadcastCaps() {
    if (!signaling) return;
    capsAnnouncer.rosterChanged(otherPeerIds());
  }
  // Begin this room's measurement. The pool must already be assigned: `reset`
  // closes the gate against it. Measuring starts HERE, at room join, and it is
  // the only half that does — the gate's bounded grace belongs to a peer and is
  // armed by `noteRelayPeers` below, because a code room routinely sits alone
  // for minutes and a deadline started at this line would expire before the
  // other person had typed the code.
  async function startRelayMeasurement() {
    const epoch = relayMeasureEpoch;
    relaySelection.reset(relayPool);
    // After `reset`, which empties `theirs`, and before anything can be built:
    // the maps that beat this room's answer are part of the first choice it
    // makes, not evidence for the choice after it.
    for (const held of heldRelayRtt) relaySelection.receive(held.from, held.data);
    heldRelayRtt = [];
    syncRelayMirrors();
    if (relayPool.length === 0) return;
    // Each relay is published — and broadcast — the moment it answers, not once
    // the whole pool has settled. Awaiting the pool meant one unreachable node
    // pinned every result at the 9 s probe timeout: nothing on the wire, nothing
    // to select from, on every transfer.
    await measureRelays(relayPool, (id, ms) => {
      if (epoch !== relayMeasureEpoch) return; // room switched mid-probe — discard
      relaySelection.record(id, ms);
      syncRelayMirrors();
    }, probes.run);
    if (epoch !== relayMeasureEpoch) return;
    relaySelection.finishMeasurement();
    syncRelayMirrors();
  }
  // Peer's measurement arrived: record it and re-derive the choice. We never reply
  // here (broadcasts fire on measure-done and on peer-join instead), so there is no
  // ping-pong loop.
  function onPeerRelayRtt(from: string, data: unknown) {
    // The relayium CLI joined this code room. Latched against the room and
    // CONSUMED here: nothing below understands a CLI handshake frame, and the
    // CLI exits on our capability hello about 0.2 s from now, so the roster
    // this verdict would otherwise be read from is about to be empty. See
    // cli-peer.svelte.ts for why a top-level `kind` is the safe discriminator.
    if (noteCliPeer(data, roomCode)) return;
    // A capability hello shares this envelope but is neither of the two things
    // below. The WebRTC handlers ignore it too (it carries no sdp/ice), which is
    // why it needs no generation tag.
    // A hello also SETTLES this peer's pre-upload lane, and it is recorded here
    // rather than read later because the roster prunes announcements: a peer
    // whose socket drops while its DataChannel keeps working must not read back
    // as "never announced" and lose its handoff.
    if (recordPeerCaps(from, data)) {
      notePeerCaps(from);
      // Only ever RETIRES what is owed. Answering a hello with a hello is how
      // two clients talk past each other for the life of the room.
      capsAnnouncer.didHearFrom(from);
      return;
    }
    // Validated inside `receive`: shape, entry count, finiteness and range. The
    // map is peer-authored input on an untrusted socket, and the id it names is
    // only ever compared against THIS room's pool — a relay this client was
    // never issued selects nothing.
    if (from !== selfId) {
      if (roomIcePending) {
        // Held, not recorded: `reset` is about to empty `theirs` against this
        // room's real pool, so recording now would be recording into a room
        // that is one call away from forgetting it. Parsed here so only real
        // maps are held — every SDP, candidate and hello on this socket is a
        // frame `receive` rejects anyway.
        if (parseRelayRtt(data) && heldRelayRtt.length < HELD_RELAY_RTT_MAX) {
          heldRelayRtt.push({ from, data });
        }
      } else if (relaySelection.receive(from, data)) {
        syncRelayMirrors();
      }
    }
    // Deliberately NOT an early return: the two fields share one envelope, and a
    // frame carrying both must not lose the rename because the map was consumed.
    const d = data as { rename?: string };
    if (typeof d.rename === "string") {
      peers = applyRename(peers, from, d.rename);
    }
  }
  const t = $derived<Messages>(messages[lang()]);
  // Same-installation pages are already collapsed into one entry by the hub, so
  // anything still sharing a name here is a genuinely different device and gets
  // a short id suffix — the same disambiguation the native chooser does. Only
  // the shown name changes; every action below still binds to the full peer id.
  const visiblePeers = $derived(labelPeers(peers.filter((p) => p.id !== selfId)));
  // Which peer's send card is expanded below the radar. Solo auto-selects; a
  // stale selection (peer left) falls back to none.
  let selectedPeerId = $state("");
  const effectiveSelected = $derived(
    visiblePeers.length === 1
      ? visiblePeers[0].id
      : visiblePeers.some((p) => p.id === selectedPeerId) ? selectedPeerId : "",
  );
  const selectedPeer = $derived(visiblePeers.find((p) => p.id === effectiveSelected) ?? null);

  // The chooser only renders a selector when there is something to choose. One
  // peer needs no radar (effectiveSelected already picked it), zero peers need no
  // blip surface at all — both cases were spending the largest block on the page
  // to say nothing. Rolling this back means rendering <DeviceRadar> unconditionally
  // again; no transfer, protocol or peer-card behaviour depends on it.
  const chooser = $derived<"empty" | "link" | "radar">(
    visiblePeers.length === 0 ? "empty" : visiblePeers.length === 1 ? "link" : "radar",
  );

  // Selecting a blip in the multi-peer radar reveals a card that can sit below the
  // fold on a phone, so bring it into view. Only ever from an explicit blip click —
  // the automatic single-peer selection must never move the page under the user.
  //
  // The scroll is instant rather than smooth. Measured in Chrome 1xx on this page
  // (headless *and* headful): scrollIntoView({block:"nearest", behavior:"smooth"})
  // scrolls by zero, while the identical call with behavior:"auto" scrolls
  // correctly — smooth scrolling itself is fine there (window.scrollTo smooth
  // works), so it is specific to this call. An animation preference must not be
  // able to swallow the reveal entirely, and `block: "nearest"` already moves the
  // minimum distance possible. This also makes the reduced-motion requirement
  // unconditional instead of a branch.
  let peerCardList = $state<HTMLElement | undefined>(undefined);
  async function selectFromRadar(id: string) {
    // The full radar only renders with multiple peers. Re-check at the event
    // boundary for the narrow race where peers disappear after render but before
    // the queued click is handled; automatic one-peer selection never calls here.
    const wasMultiple = visiblePeers.length >= 2;
    selectedPeerId = id;
    if (!wasMultiple) return;
    await tick();
    peerCardList?.scrollIntoView?.({ block: "nearest" });
  }

  /**
   * "A reload, a navigation or a version swap right now destroys work in flight."
   *
   * The stored-receive lane is part of this and is easy to leave out, because it
   * is the one transfer that does not look like one from the workspace's side:
   * no peer, no link, no `send`/`recv`. What it does have is a manifest fetch, a
   * consent prompt the user has not answered yet, and a download writing to a
   * save target — all of which a refresh, a Back, or the update banner reloading
   * the page would end mid-file, with the ciphertext's only keys held in this
   * tab's memory and nothing on the server that could hand them over again.
   */
  const busy = $derived(workspace.warnsOnLeave || storedReceiver.active() || collecting());
  /**
   * Whether a drop has nowhere to go.
   *
   * **`routes` is part of this, and its absence was a silent data loss.** The
   * paste handler has always required a peer that routes exact `link/1`; the
   * drop path checked only whether the peer was mid-intent. So a sole peer that
   * announced nothing, `text/1`, `LINK/1` or a later `link/2` still made
   * `dropTarget` answer "send": the overlay invited the drop, the drop was
   * accepted, and `workspace.sendFiles` handed the router a batch it drops.
   * The file went nowhere and nothing was said anywhere.
   *
   * A peer that cannot be reached is exactly as unable to take a drop as one
   * that is busy, so it belongs in the same predicate rather than in a second
   * check somewhere downstream.
   */
  const dropBusy = $derived(
    visiblePeers.length === 0
      || visiblePeers.every(
        (peer) => workspace.blocksNewIntent(peer.id) || !workspace.routes(peer.id),
      ),
  );
  // `storedReceiver` is part of this test because a pre-uploaded batch does not
  // need the peer any more: the ciphertext is on the server and the keys are
  // already here. Without it, a sender whose signalling socket dropped after the
  // handoff would empty the roster and take the unanswered prompt — and the
  // downloads behind it — off the screen, for a transfer that could still have
  // completed on its own.
  //
  // The route term is the sibling-product boundary and lives in
  // `transfer-surface.ts` with the reasoning: /cross-network draws this surface
  // for its pairing room and for nothing else, so a LAN neighbour appearing on
  // this Wi-Fi can never put a device card, a name or a same-network prompt on
  // the destination whose premise is that no shared network exists.
  const showTransfer = $derived(showsTransferSurface({
    route: currentRoute(),
    roomCode,
    busy,
    storedReceiveActive: storedReceiver.status !== "idle",
    visiblePeers: visiblePeers.length,
  }));

  // The window-wide drop only makes sense where the device cards are actually
  // rendered: the LAN page (unless unsupported), or the cross page once a
  // realtime peer is connected. Never on the download page.
  const surfaceShown = $derived(
    currentRoute() === "collect" || currentRoute() === "receive" || currentRoute() === "download" || currentRoute() === "offline" || currentRoute() === "me" || currentRoute() === "cli"
    || currentRoute() === "apps" || currentRoute() === "device-inbox"
    || currentRoute() === "pricing" || currentRoute() === "verify-email" || currentRoute() === "reset-password" || currentRoute() === "set-password"
    || currentRoute() === "magic-link" || currentRoute() === "account-delete" || currentRoute() === "account-reactivate"
      ? false
      : currentRoute() === "cross"
        ? showTransfer
        : !unsupported,
  );

  // An open LAN workspace owns its target even with several nearby devices.
  // New batches queue on that link; the roster's busy/first-peer rule is not it.
  const lanWorkspace = $derived(currentRoute() === "lan" && workspace.usingMixed);
  const lanAttachments = $derived(unifiedAttachments && workspace.routes(workspace.linkPeerId));
  const windowDropTarget = $derived(lanWorkspace
    ? lanAttachments ? "send" : "off"
    : dropTarget(visiblePeers.length, dropBusy));

  function receiveWorkspaceDrop(transfer: DataTransfer) {
    // A local target may consume the event before it reaches the window.
    // Completing this gesture must also dismiss the page-wide drag feedback.
    dragDepth = 0;
    dragActive = false;
    void dropWorkspaceFiles(transfer, () =>
      surfaceShown && lanWorkspace && lanAttachments
        ? { peerId: workspace.linkPeerId, generation: workspace.linkGeneration, epoch: linkEpoch }
        : null,
      (peerId, files) => workspace.sendFiles(peerId, files),
      (reason) => flash(reason === "changed" ? messages[lang()].workspace.dropChanged
        : messages[lang()].workspace.dropUnreadable));
  }

  function receiveWorkspaceWindowDrop(e: DragEvent) {
    if (!surfaceShown || !lanWorkspace || !lanAttachments || !e.dataTransfer) return;
    e.preventDefault();
    receiveWorkspaceDrop(e.dataTransfer);
  }

  // EVERY route renders inside the settings-style shell. The first cut wrapped
  // only the four transfer destinations and the result was two products — a
  // sidebar app on those four and the old top-bar site on /pricing, /cli,
  // /apps and /me, with a "Back to Relayium" link to get out.
  //
  // /d/<id> was the last exception, and it was a PRODUCT statement: a recipient
  // who opened a link is not inside the app and should not be handed its
  // navigation. The owner reversed it on 2026-09-22, having been shown the two
  // layouts side by side — "所有页面统一" includes the page a recipient lands
  // on. The reversal is the owner's; an executor may not quietly overrule a
  // decision that is written down, and this one was.
  //
  // The set is still written out rather than derived from the route table: it
  // is a statement about presentation, and a route appearing in it should be a
  // deliberate line in a diff. Nav keeps its own copy for the sidebar half; one
  // list per component is what keeps the two halves from being wrong
  // independently.
  const SHELL_ROUTES = [
    "lan", "cross", "offline", "device-inbox", "collect", "receive",
    "pricing", "cli", "apps", "me", "verify-email", "reset-password", "set-password", "magic-link",
    "account-delete", "account-reactivate",
    "download",
  ] as const;
  const shellRoute = $derived((SHELL_ROUTES as readonly string[]).includes(currentRoute()));
  // Pages built for a decision width — four pricing tiers side by side, the CLI
  // reference with its contents rail, the account page's two-column stats and
  // the apps grid — get a wider track than the 660px reading column the four
  // transfer destinations and the auth landings use.
  const WIDE_ROUTES = ["pricing", "cli", "apps", "me"] as const;
  const shellWide = $derived((WIDE_ROUTES as readonly string[]).includes(currentRoute()));
  // There was a toolbar here, and it echoed the destination's name above the
  // page. It is gone, and no replacement belongs in its place: on seven of the
  // eleven shell routes its label and the page's own <h1> were the SAME string
  // — "Cross-network transfer" was on screen three times at once (selected
  // sidebar row, toolbar, heading), and "Share a link", "Device Inbox",
  // "Personal center" and the three auth titles were on screen twice. On the
  // remaining four it was the short nav word over a longer title that already
  // says it ("CLI" over "Relayium CLI", "Apps" over "Get Relayium"). Either way
  // it named what the selected sidebar row already names, so what it added to
  // every page was a 44px band and one more thing to read. The route's identity
  // is the sidebar's selected row plus the page's one <h1>.

  // The neutral window surface, switched on <html> for the four shell routes.
  // `body`'s two accent-tinted radial washes are the "满屏紫" the reference's §3
  // warns about, and they are the one part of the old palette a wrapper class
  // cannot paint over: they are wider than <main>. A root class is the smallest
  // thing that can turn them off for four routes and leave them on for the rest
  // (:root.shell-route body, app.css).
  $effect(() => {
    document.documentElement.classList.toggle("shell-route", shellRoute);
    return () => document.documentElement.classList.remove("shell-route");
  });
  // The browser's theme-color follows what that class, the manual theme, the
  // OS scheme and the width make `body` paint (lib/browser-theme-color.ts).
  // Synchronous so Svelte keeps the returned teardown.
  onMount(() => startBrowserThemeColor());
  // A network change moves this device's vantage point: goodput recorded before
  // it is no longer evidence about the path from here.
  onMount(() => {
    offline = navigator.onLine === false;
    const changed = () => {
      offline = navigator.onLine === false;
      networkEpoch++; // invalidate pending getStats across network changes
      probes.reset();
      relayHistory.noteNetworkChange();
    };
    const wake = () => {
      if (!reconnectTimer || navigator.onLine === false) return;
      clearTimeout(reconnectTimer);
      reconnectTimer = undefined;
      scheduleReconnect(true);
    };
    window.addEventListener("online", wake);
    window.addEventListener("pageshow", wake);
    const connection = (navigator as Navigator & { connection?: EventTarget }).connection;
    connection?.addEventListener?.("change", changed);
    window.addEventListener("online", changed);
    window.addEventListener("offline", changed);
    return () => {
      connection?.removeEventListener?.("change", changed);
      window.removeEventListener("online", changed);
      window.removeEventListener("offline", changed);
      window.removeEventListener("online", wake);
      window.removeEventListener("pageshow", wake);
    };
  });

  // <head> upkeep, split in two on purpose. The meta/canonical/hreflang block
  // depends only on route + language, but it used to sit in the same effect as
  // the progress title — which reads `send`/`recv` and therefore re-ran on every
  // 192KB chunk, redoing ~14 querySelector/setAttribute calls hundreds of times
  // a second during a transfer. Keeping them apart means the DOM work happens
  // on navigation, and the hot path only touches document.title.
  $effect(() => {
    const meta = pageMeta(currentRoute(), messages[lang()]);
    // Upsert public canonical/og:url elements and remove them for private routes;
    // likewise replace or clear the hreflang cluster. Keeping this symmetric is
    // what makes private → public client navigation restore the public head.
    applyHeadMeta(document, meta, location.origin);
  });

  // Reflect transfer progress in the tab title (follows the language switch), and
  // fall back to the per-route title when nothing is in flight. Throttled at the
  // source: `send`/`recv` only change every UI_TICK_MS during a transfer.
  $effect(() => {
    const x = (send && !send.done && send) || (recv && !recv.done && recv);
    document.title = x
      ? `${pct(x)}% ${x.dir === "send" ? "↑" : "↓"} · Relayium`
      : pageMeta(currentRoute(), messages[lang()]).title;
  });

  // Notify when a transfer finishes and the user is on another tab/app, so a long
  // transfer needn't be babysat. Edge-detected per direction; each flag resets
  // when its card clears so the next transfer notifies again. notifyTransfer
  // itself no-ops when the tab is visible or permission wasn't granted.
  let sendNotified = false;
  let recvNotified = false;
  // 收到消息也提醒一声，但**只带发送方的名字，永远不带正文**：通知会渲染在锁屏上、
  // 共享的屏幕上、录屏里。边沿检测靠最后一条入站消息的 id，所以每条只提醒一次，而且
  // clearHistory 之后不会重播。
  // 读的是 surfaceText，和面板同一个会话：通知报的是**谁**发来的消息，而这个"谁"必须
  // 是屏幕上那条对话的对端。统一工作区里那是这条链路自己的通道；`workspace.text` 在这
  // 条通道就是屏幕上那条对话；这两者如今是同一个对象，读同一个是为了让它保持如此。
  let lastNotifiedMsgId = 0;
  $effect(() => {
    const last = surfaceText.history.at(-1);
    if (!last) { lastNotifiedMsgId = 0; return; }
    if (last.dir !== "in" || last.id <= lastNotifiedMsgId) return;
    lastNotifiedMsgId = last.id;
    void notifyTransfer(messages[lang()].text.newMessageFrom(nameOf(surfaceText.peerId)));
  });
  $effect(() => {
    const s = send;
    if (s?.done) {
      if (!sendNotified) {
        sendNotified = true;
        void notifyTransfer(statusText(messages[lang()], s));
        // Record exactly once per completed transfer, reusing this same one-shot
        // gate (client-local, best-effort — never touches the server).
        if (s.ok) {
          recordTransfer({ name: xferLabel(s), size: s.total, direction: "send", peer: nameOf(s.peer) });
          history = loadHistory();
        }
      }
    }
    else sendNotified = false;
  });
  $effect(() => {
    const r = recv;
    if (r?.done) {
      if (!recvNotified) {
        recvNotified = true;
        void notifyTransfer(statusText(messages[lang()], r));
        if (r.ok) {
          recordTransfer({ name: xferLabel(r), size: r.total, direction: "recv", peer: nameOf(r.peer) });
          history = loadHistory();
        }
      }
    }
    else recvNotified = false;
  });

  // Auto-dismiss a *successful* completion card after a few minutes so the user has
  // ample time to see the result, while back-to-back batches still don't stack stale
  // cards (a new transfer replaces the card immediately — the effect's cleanup
  // cancels this timer and the identity guard avoids clearing the new one). Failure
  // cards stay put (they need a read + a deliberate dismiss).
  const DISMISS_MS = 180_000; // 3 minutes
  $effect(() => {
    const s = send;
    if (s?.done && s.ok) {
      const timer = setTimeout(() => workspace.dismissSend(s), DISMISS_MS);
      return () => clearTimeout(timer);
    }
  });
  $effect(() => {
    const r = recv;
    if (r?.done && r.ok) {
      const timer = setTimeout(() => workspace.dismissRecv(r), DISMISS_MS);
      return () => clearTimeout(timer);
    }
  });

  // Hold a screen wake lock while any transfer is in flight so a phone locking
  // its screen mid-transfer doesn't tear down the connection. Centralised here so
  // every exit path (done/fail/cancel) releases without per-branch bookkeeping.
  const wake = createWakeLock();
  $effect(() => {
    // The stored lane counts for the same reason it counts as `busy`: a phone
    // that locks its screen while a pre-uploaded batch is downloading is a
    // suspended tab, and this transfer cannot be resumed from the other side —
    // the keys only exist here.
    const active = (send && !send.done) || (recv && !recv.done) || storedReceiver.active() || collecting();
    if (active) wake.acquire();
    else wake.release();
  });

  // `liveLinkFor` (the gate in front of every drain) and `drainFor` (the drain
  // itself, plus the one-way release behind it) are imported rather than written
  // here. Both used to read `peerSupportsPreupload` directly, and both were wrong
  // in the same way: that predicate answers "has not announced yet" as "cannot
  // take keys", and the roster frame that first names a peer ALWAYS arrives
  // before that peer's capability hello — so a batch that finished uploading
  // before anyone joined was released back to the live lane and re-sent, for a
  // peer perfectly able to be handed its keys. The three-state answer, why the
  // wait is bounded, and what an old peer still gets are all in
  // handoff-lane.svelte.ts.

  /**
   * The world an emission of the stored key set would happen in, right now.
   *
   * Every field is something a person could have checked, or something whose
   * change means they checked a different thing — so an authorization recorded
   * against one of these simply stops matching when any of them moves, and the
   * gate fails closed without anybody having to remember to revoke it. That is
   * deliberate: the emission does not go through the confirmation button, and an
   * inbound link the peer builds itself goes through no button at all, so
   * hiding a control cannot be the mechanism.
   *
   * `linkGeneration` is the identity of a LIVE link to THIS peer, or -1. Not
   * `linkPeerId` alone, which still names the peer of a link that has ENDED
   * (whose code is no longer on screen), and not another peer's link either: the
   * six digits the user compared belong to one authentication step with one
   * peer.
   */
  function handoffCtx(peerId: string): HandoffContext {
    return {
      peerId,
      roomCode: roomCode ?? "",
      linkGeneration: workspace.hasLink && workspace.linkPeerId === peerId
        ? workspace.linkGeneration : -1,
      verifyOn,
    };
  }
  /** Whether this peer's pre-uploaded keys may leave this device right now. One
   *  question, read by the pull that seals the frame, by the send gate that
   *  decides there is still something to do, and by the release control that
   *  describes what is left — so none of the three can mean a different thing by
   *  "already handed over". */
  function keysReleasedTo(peerId: string): boolean {
    return handoffAllowed(handoffCtx(peerId));
  }

  // Queued files (OS share sheet, or picked before pairing) auto-send the
  // moment there's exactly one reachable device and nothing else in flight;
  // with several devices the user picks one (the peer cards become targets).
  let pendingPeer = $state<Peer | null>(null);
  let dismissedPeerId = $state<string | null>(null);

  $effect(() => {
    // `liveLinkFor(peer)`, never `outbox().length` and never the peer-independent
    // `stagedCount()`. Three different bugs live in those differences, and all
    // three only exist once pre-upload can leave entries behind:
    //
    //  1. A queue whose only entry is still UPLOADING is not empty, but it has
    //     nothing for the live link. `outbox().length` passed, `takeOutbox()`
    //     returned [], and the peer was offered a batch with no files in it.
    //  2. `failUpload` (the room expired, the upload broke) moves an entry back
    //     to `staged` by rewriting the STATE array only — `files` is untouched.
    //     A reader that tracks `outbox()` alone therefore never re-runs, and the
    //     released file goes over neither transport. Reading the per-entry state
    //     is what makes this effect fire on exactly that transition.
    //  3. A batch that finished uploading before anyone joined has a
    //     `stagedCount()` of 0, so a gate on that number never opened and
    //     `drainFor`'s old-peer fallback — the only thing that can deliver those
    //     entries to a peer with no `preupload/1` — was never reached at all.
    //  4. And the answer that fallback turns on is not available yet when this
    //     effect first runs. The roster change that put `solo` here is the same
    //     handler that broadcasts OUR capabilities; the peer's own hello is a
    //     round trip behind it. So `liveLinkFor` holds a batch with uploaded
    //     entries in it until that peer's lane is settled, rather than reading
    //     silence as "cannot take keys" and spending the handoff on a peer that
    //     was about to say otherwise — handoff-lane.svelte.ts.
    //  5. And a fully pre-uploaded batch owes the live lane NOTHING — correctly,
    //     because the keys are the whole transfer — which is the ordinary shape
    //     of a code room: stage, mint, finalize, wait. A sender driven only by
    //     the live-lane count therefore does nothing at all with the ordinary
    //     case: no link is built, no frame kind 12 is emitted, and a batch whose
    //     ciphertext is already paid for arrives as silence. That debt is
    //     `handoffOwed`, and it is settled by a frame rather than by a batch, so
    //     no count the live lane keeps can see it.
    const solo = visiblePeers.length === 1 ? visiblePeers[0] : null;
    const liveOwed = solo ? liveLinkFor(solo.id) : 0;
    // Owed AND not yet handed over: either no link to this peer exists to carry
    // the frame, or one does and the keys are not authorized to leave it yet.
    // Both are things to act on. Neither survives the handoff actually
    // happening, which is what keeps the confirmation bar from coming straight
    // back one flush after the user answered it.
    const keysPending = solo !== null && handoffOwed(solo.id) > 0
      && !(workspace.hasLink && workspace.linkPeerId === solo.id && keysReleasedTo(solo.id));
    // `routes` as well as `blocksNewIntent`, and this is the difference between
    // them: `blocksNewIntent` answers "not right now" (a link owns the screen, a
    // disconnect is suppressed), while `routes` answers "not this device, ever".
    // Everything below arms a SEND — the frictionless auto-send, the pre-upload
    // handoff, and the confirmation bar with its Send. All three end at
    // `workspace.sendFiles`, which drops a batch for a peer that does not
    // announce exact `link/1`. Without this the bar would appear for an
    // unreachable peer, tell the user to compare a code that can never exist,
    // and lose the batch to a Send that reports nothing.
    if (solo && workspace.routes(solo.id) && (liveOwed > 0 || keysPending) && surfaceShown
      && !workspace.blocksNewIntent(solo.id)) {
      const peer = solo;
      // The extra sender confirmation belongs to advanced verification: its only
      // stated reason was "the joiner might be a code-guesser, so look at the SAS
      // before you send". With the preference off there is no SAS on screen to
      // look at, so the bar would be a prompt with nothing behind it. LAN was
      // always frictionless; a code room now matches it unless the user opted in.
      //
      // The exposure this accepts, stated plainly: someone who guesses a live
      // code and joins first can be the peer this offer goes to. What stops it
      // becoming a received file is the recipient's own accept step, which no
      // mode skips (autoAcceptsIncomingFile). Turning verification on restores
      // the sender-side confirmation as well.
      if (!needsSendConfirmation(verifyOn, roomCode)) {
        const files = drainFor(peer.id);
        // Only when there ARE some. An all-keys batch drains to nothing, and
        // calling through with it seals a manifest with no files in it and
        // raises a consent prompt on the peer for a transfer that does not
        // exist. What that batch needs is a link for its frame to travel on,
        // asked for as its own intent — never by opening a conversation nobody
        // asked for, and never by an empty batch. The keys themselves ride the
        // pull that follows attachment; with no confirmation in force that pull
        // already answers yes.
        if (files.length) workspace.sendFiles(peer.id, files);
        else workspace.prepareHandoff(peer.id);
        return;
      }
      // Code room, verification on: surface a confirmation bar instead of
      // auto-sending, so a code-guesser who joined never receives the files
      // automatically.
      if (!pendingPeer && peer.id !== dismissedPeerId) pendingPeer = peer;
      // The link is still built — and ONLY the link. The whole remedy this bar
      // offers is "compare the verification code before you send", and that code
      // does not exist until a link does; unlike a staged batch, an all-keys one
      // has no live-lane send that would ever build one, so the bar would sit
      // there telling the user to compare something they cannot see. Nothing is
      // drained and no authorization is recorded here, so the pull behind the
      // attachment still answers no.
      if (keysPending) workspace.prepareHandoff(peer.id);
    } else if (!pendingPeer || pendingPeer.id !== releaseTarget) {
      // The peer left, or the conditions changed — EXCEPT in the one state where
      // an empty roster does not mean the peer left: a bar armed for the peer of
      // a LIVE link whose signalling went away underneath a DataChannel that is
      // still carrying files. `releaseTarget` is what put that bar on screen, so
      // clearing it here would take it away again one tick after the user asked
      // for it, and leave the queue with no control that could reach it.
      pendingPeer = null;
    }
  });

  /**
   * Re-hand the peer the pre-uploaded set whenever that set changes.
   *
   * `attach()` already sends it on every (re)established transport, which covers
   * the ordinary case where everything was uploaded before anyone joined. This
   * covers the one that is not ordinary and is easy to lose: an upload that was
   * still IN FLIGHT when the peer joined is allowed to finish (the protocol
   * refuses only a new init), so a new object appears on an already-open link
   * minutes after the first handoff. Without this the receiver is never told
   * about it — and no clock ends it: the peer has joined, so the room has no
   * deadline and no fallback expiry, and an object no completion names is held
   * until its owner releases the room or the account is deleted.
   *
   * Re-sending the whole set rather than the delta is the protocol's own rule,
   * and it is why over-sending here is CHEAP — the receiver dedupes by id, so a
   * spurious re-send costs one frame and changes nothing. It is not free, and
   * that is what `uploadedFingerprint` is for: a `$derived` over `uploadedRefs()`
   * would allocate a new array on every unrelated state transition (a file
   * picked, an upload started, an entry removed), never compare equal, and
   * re-emit the whole set each time — O(N) frames per upload, O(N²) over an
   * N-file batch, every one of them a seal and a send. A string of the ids
   * settles, so the re-send happens once per genuinely new object.
   */
  const uploadedIds = $derived(uploadedFingerprint());
  $effect(() => {
    if (!uploadedIds || !workspace.hasLink) return;
    workspace.sendStoredKeys();
  });

  /**
   * The peer the workspace's standing release control acts on, or "".
   *
   * Read by the control's `{#if}` and by `releaseQueued` alike — see
   * queuedReleaseTarget, which exists so those two cannot disagree. Resolved
   * from the LINK, never from the roster: a peer whose signalling socket
   * dropped is gone from the roster while its DataChannel is still open, and
   * that is precisely when a user has queued files and a working link to send
   * them over.
   */
  const releaseTarget = $derived.by(() => {
    const peerId = workspace.hasLink ? workspace.linkPeerId : "";
    return queuedReleaseTarget({
      linkPeerId: peerId,
      // Everything this peer is still waiting on, whichever transport will
      // carry it. Not `outbox().length`: an entry still uploading is nobody's
      // to release. Not the peer-independent staged count either. And wider
      // than the live lane's own question, because the Send this control
      // re-arms hands over the keys as well: measured with the live lane's
      // ruler a fully pre-uploaded batch counts 0, renders no control at all,
      // and — after a Cancel, inside a workspace where the peer chooser is
      // gone — leaves those files with nothing on screen that can reach them.
      queued: peerId === "" ? 0 : pendingCountFor(peerId, keysReleasedTo(peerId)),
      // The same live policy every other outbound control reads, so the button
      // is never offered for a link that would refuse the batch anyway.
      blocked: peerId !== "" && workspace.blocksNewIntent(peerId),
    });
  });

  /**
   * Whether the confirmation bar's Send may release the batch right now.
   *
   * The bar can be armed before any link exists — a preselected batch (OS share
   * sheet, or files picked before the code was minted) arms it the instant the
   * one peer joins — and for a unified target the verification code it tells the
   * user to compare only exists once the workspace is open. Read both by the
   * handler and by the template, so the button cannot say one thing while the
   * handler does another.
   */
  const canRelease = $derived.by(() => {
    const target = pendingPeer;
    if (!target) return false;
    return canReleaseConfirmedSend({
      confirmed: needsSendConfirmation(verifyOn, roomCode),
      unified: workspace.routes(target.id),
      targetPeerId: target.id,
      // A LIVE link, never `linkPeerId` alone: that one still names the peer of a
      // link that has ended, and an ended link's code is not on screen.
      linkPeerId: workspace.hasLink ? workspace.linkPeerId : "",
      shownSas,
    });
  });

  function confirmSend() {
    // Fails closed, and not merely because the button is hidden: this is the one
    // step between a queued batch and a peer who may have guessed the code, so
    // it must not depend on a template branch to be correct.
    if (!pendingPeer || !canRelease) return;
    const id = pendingPeer.id;
    pendingPeer = null;
    // The authorization FIRST, and for exactly this world: this peer, this room,
    // this link, this preference. It is what the handoff pull answers to, and
    // that pull happens late — inside the send chain, at seal time — so anything
    // recorded after the release below would be a race with the frame it is
    // supposed to authorize.
    authorizeHandoff(handoffCtx(id));
    const files = drainFor(id);
    // Only when the live lane owes something: a batch that is all keys drains to
    // nothing, and sending that is an empty manifest and a consent prompt for a
    // transfer that does not exist.
    if (files.length) workspace.sendFiles(id, files);
    // And the keys, once, on the link whose code the user just compared.
    // `attach()` already asked for them — before this authorization existed —
    // and was told no, so nothing has carried them yet.
    if (handoffOwed(id)) workspace.sendStoredKeys();
  }
  function cancelSend() {
    if (pendingPeer) {
      dismissedPeerId = pendingPeer.id; // don't re-prompt this joiner; keep files queued for a different peer
      pendingPeer = null;
    }
  }

  // With advanced verification off, an incoming TEXT request opens straight into
  // the composer. The accept/reject pair existed to hold the session shut until
  // the SAS had been compared; with no SAS shown, it degrades into "a stranger
  // wants to talk to you — [Accept]", which nobody can answer more safely than
  // the composer itself can. Nothing is decrypted early by this: accept() is
  // exactly the step the session already required, and it is what installs the
  // message listener.
  //
  // Deliberately NOT extended to an incoming FILE request. That prompt is about
  // what lands on disk (and carries the user gesture the save-target picker
  // needs), so it stays in every mode — see ReceiveActions.
  //
  // Both halves read the surface: an automatic accept is only defensible for the
  // conversation the user is actually looking at. There is one conversation lane
  // now, so `surfaceText` and the router's answer are the same object — reading
  // the surface keeps that a property of the code rather than of the moment.
  $effect(() => {
    if (autoAcceptsIncomingText(verifyOn, surfaceText.status)) acceptSurfaceText();
  });

  // A newly actionable verification/consent step must not appear silently below
  // the phone viewport. Keep this separate from visual ordering: every activity
  // card is activity-first, but only a fresh decision-bearing edge gets one
  // minimal reveal. Progress and terminal updates never move the page again.
  type ActivityRevealTarget = "pending" | "incoming" | "file" | "text";
  // `lead` is the edge itself; the verification code is kept apart from it so a
  // unified workspace can decide whether this edge still needs to say the code.
  // Outside one — a link that has not been established yet — it is appended.
  type ActivityReveal = ActivityEdge & {
    key: string;
    target: ActivityRevealTarget;
  };
  let pendingReveal = $state<HTMLElement | undefined>(undefined);
  let incomingReveal = $state<HTMLElement | undefined>(undefined);
  let fileReveal = $state<HTMLElement | undefined>(undefined);
  let textReveal = $state<HTMLElement | undefined>(undefined);
  let activityAnnouncement = $state("");
  let revealedActivity = "";
  /** Which edge currently owns the live region.
   *
   *  Bumped where the region is cleared for a new edge, so the announcement that
   *  is still in flight for the previous one can tell that it was superseded
   *  before it ever rendered — the exact condition under which its sentence must
   *  NOT count as having been said. See Announcement.confirm. */
  let announcementTurn = 0;
  // The pinned trust header, kept so a reveal can measure it at the instant it
  // scrolls. Every cheaper option was measured and found wrong on a real tab: a
  // hardcoded reserve assumed 196px against a real 274px, and a ResizeObserver
  // binding still reported 54px — the header before the SAS row arrives — while
  // the reveal was already scrolling, leaving the consent card 121px behind it.
  let headEl = $state<HTMLElement | undefined>(undefined);
  // One link is one authentication step, so a unified workspace reads its code
  // out once and then leaves it visible in the persistent header instead of
  // repeating it for the file lane and again for text. The rule — and the fact
  // that its memory is scoped to *this* link, not to six digits that a later
  // link could repeat — lives in activity-announcement.ts, where it is tested.
  const announcer = createActivityAnnouncer();

  function activityReveal(): ActivityReveal | null {
    if (pendingPeer) {
      return {
        key: `pending:${pendingPeer.id}`,
        target: "pending",
        lead: t.confirmRecv(nameOf(pendingPeer.id)),
      };
    }
    if (incoming && workspace.sasCode) {
      return {
        // Keep the same identity after Accept turns `incoming` into the recv
        // progress card; that state transition must not reveal a second time.
        key: `file:recv:${incoming.from}`,
        target: "incoming",
        lead: t.requestHead(nameOf(incoming.from), incoming.files.length, formatSize(incoming.total)),
        // Undefined rather than "" so the announcer takes its no-code path and
        // reads the edge alone, instead of "…. Code . compare it with…".
        sas: shownSas || undefined,
        sasCompare: t.codeCompare,
      };
    }
    const file = [send, recv].find((x) => x && !x.done && workspace.sasCode);
    if (file) {
      return {
        key: `file:${file.dir}:${file.peer}`,
        target: "file",
        lead: statusText(t, file),
        sas: shownSas || undefined,
        sasCompare: t.codeCompare,
      };
    }
    // The surface: this edge is a reveal, a spoken identity and a verification
    // code, and all three have to describe the conversation the panel is
    // showing. Reading anything else here scrolls to a card that is not on
    // screen, names the wrong peer, and — worst — reads out one connection's
    // code under another's name, which is a verification step pointed at the
    // wrong connection.
    if (
      surfaceText.sasCode &&
      (surfaceText.status === "waitingAccept" || surfaceText.status === "incomingRequest")
    ) {
      const lead = surfaceText.status === "incomingRequest"
        ? t.text.requestHead(nameOf(surfaceText.peerId))
        : t.text.waitingAccept;
      return {
        key: `text:${surfaceText.status}:${surfaceText.peerId}`,
        target: "text",
        lead,
        sas: verifyOn ? surfaceText.sasCode : undefined,
        sasCompare: t.text.sasCompare,
      };
    }
    return null;
  }

  function revealElement(target: ActivityRevealTarget): HTMLElement | undefined {
    if (target === "pending") return pendingReveal;
    if (target === "incoming") return incomingReveal;
    if (target === "file") return fileReveal;
    return textReveal;
  }

  $effect(() => {
    const candidate = activityReveal();
    if (!candidate) {
      // Load-bearing for more than tidiness: the reveal key is peer+lane and
      // carries no link generation, so a second link to the same peer computes
      // the SAME key. This reset is what stops the guard below from swallowing
      // that new link's authentication edge. It is reachable on every relink
      // because a link cannot be replaced in place — peer-link's establish()
      // refuses while one is current — and with no link there is no SAS, so no
      // sas-bearing candidate survives the gap. e2e/mixed-link.mjs drives that
      // exact sequence with a consent left pending across the teardown.
      revealedActivity = "";
      return;
    }
    if (candidate.key === revealedActivity) return;
    revealedActivity = candidate.key;
    activityAnnouncement = "";
    const turn = ++announcementTurn;
    void (async () => {
      await tick();
      const current = activityReveal();
      if (!current || current.key !== candidate.key) return;
      // Legacy surfaces keep the previous "<edge>. Code <sas>. <compare>"
      // sentence verbatim; only a mixed link ever drops the code, and only after
      // this same link already said it.
      const announcement = announcer.announce(current, {
        mixed: workspace.usingMixed,
        linkGeneration: workspace.linkGeneration,
        codeLabel: t.codeLabel,
      });
      activityAnnouncement = announcement.text;
      await tick();
      // Confirm only what a person could actually have heard. This tick is the
      // flush, so surviving it means the sentence really is in the live region;
      // a newer edge that took the region first has already cleared it and taken
      // the turn, and coalesced both writes, so its own sentence must be the one
      // that carries the code. Erring this way can repeat a code that was on
      // screen for one frame — never lose the only announcement of it.
      if (announcementTurn === turn) announcement.confirm();
      // Intentionally instant. Smooth scrollIntoView has measured as a zero-scroll
      // no-op in Chrome on this page, while nearest+auto reveals correctly and
      // satisfies reduced-motion without a preference branch.
      //
      // "nearest" is the long-standing behaviour and stays that way: it scrolls
      // the minimum, so a decision already on screen never moves the page.
      //
      // A unified workspace cannot use it. Its anchor sits inside a card whose
      // consent buttons are below the fold, and "nearest" does nothing at all for
      // an anchor that is itself already visible — measured on a real 390x844
      // tab: scrollY 13, Accept/Decline at 879. So place the anchor explicitly,
      // just below a header measured HERE. Both numbers are read in the same
      // synchronous block as the scroll, which is the only way they can describe
      // the same frame: the header grows by its SAS row (54px → 188px) in the
      // very update that produces this edge.
      const target = revealElement(current.target);
      if (workspace.usingMixed && target && headEl) {
        const gap = 12; // --space-3
        // Clear the box the anchor belongs to, not just the anchor. MessagePanel
        // keeps its anchor INSIDE the card, within its padding, so aligning the
        // anchor alone left the card's top edge 5px behind the header. The
        // markers App places itself are siblings ahead of their card, where the
        // two tops coincide and this min() changes nothing.
        const anchorTop = target.getBoundingClientRect().top;
        const box = target.closest(".ui-card, .ui-callout");
        const visualTop = box ? Math.min(anchorTop, box.getBoundingClientRect().top) : anchorTop;
        const top = visualTop + window.scrollY
          - headEl.getBoundingClientRect().height - gap;
        window.scrollTo({ top: Math.max(0, top), behavior: "auto" });
      } else {
        target?.scrollIntoView?.({ block: "nearest" });
      }
    })();
  });

  // ── ?debug=1 diagnostics ─────────────────────────────────────────────────────────
  // Read-only WebRTC stats surfaced in-page (phones have no dev console). Never
  // auto-uploaded — the user copies what to share. ?debug=1 turns it on and REMEMBERS
  // it (localStorage), because room entry rewrites the URL: the pairing code lives in
  // the # fragment and enterRoom drops the query string, so a one-shot ?debug=1 would
  // vanish. Persisting lets a phone enable it once on the base URL, then open a code
  // link normally and still get the panel. ?debug=0 turns it back off.
  function readDebugFlag(): boolean {
    const q = new URLSearchParams(location.search).get("debug");
    try {
      if (q === "1") { localStorage.setItem("relayium-debug", "1"); return true; }
      if (q === "0") { localStorage.removeItem("relayium-debug"); return false; }
      return localStorage.getItem("relayium-debug") === "1";
    } catch { return q === "1"; } // storage disabled (private mode) — honour the URL only
  }
  let debugOn = $state(readDebugFlag());
  function closeDebug() {
    try { localStorage.removeItem("relayium-debug"); } catch { /* ignore */ }
    debugOn = false;
  }

  // Separate, *synchronous* onMount: Svelte only honours a cleanup function
  // returned directly, so anything registered in the async onMount below can
  // never be torn down (its return value is a Promise, which Svelte ignores).
  onMount(() => {
    window.addEventListener("popstate", onPopState);
    return () => {
      window.removeEventListener("popstate", onPopState);
      wake.destroy(); // 摘掉它自己挂的 visibilitychange
      workspace.stop();
    };
  });

  onMount(async () => {
    document.documentElement.lang = lang();
    document.documentElement.dir = dir(lang());
    initRoomFromLocation();
    syncRouteFromLocation();
    registerServiceWorker();
    // Pick up any files launched into the app via the OS share sheet (installed
    // PWA, Android/Chromium). The auto-send effect routes them once a peer is up.
    // A failed hand-off must be said out loud: without it the app opens as if
    // nothing had been shared (the cached plaintext is already deleted by then).
    drainSharedFiles().then(({ files, failed }) => {
      if (files.length > MAX_FILES) flash(messages[lang()].tooManyFiles(MAX_FILES));
      else if (files.length) setOutbox(files.map((file) => ({ file })));
      if (failed) flash(messages[lang()].shareTargetFailed);
    });
    if (!window.isSecureContext || !crypto.subtle) {
      unsupported = true;
      return;
    }
    await ready();
    selfName = deviceName();
    // Started here and awaited at the bottom — see `switchRoom` for why the two
    // are concurrent. This is the half that matters most for a pairing code
    // opened straight from a link: the room is in the URL at first paint, so
    // under the serial order the very first join of the session waited a whole
    // round trip on a fetch it does not need.
    const pending = fetchIceConfig(roomCode);
    // The gate starts OPEN, which is right for a page that has its
    // configuration and wrong for one that is still fetching it. Suspending
    // closes it for exactly this window and arms the bounded deadline that
    // bounds a configuration which may never arrive at all.
    resetRelaySelection();
    lanDevice = await lanDeviceId();
    signalStart=performance.now();
    signaling = new SignalingClient(wsURL(location, roomCode), selfName, undefined, {
      // LAN room only. A pairing-code room is a two-participant capability room
      // — announcing the installation there would merge a user's own two tabs
      // into one participant and break pairing a browser with itself. Read as a
      // getter because switchRoom() rebinds this same client to another room.
      deviceId: () => (roomCode ? "" : lanDevice),
      active: () => isCurrentPage(),
    });
    // The server's half of the renewal round exchange. Registered once on the
    // client instance, so it survives the `reconnect()` a room switch performs.
    signaling.onIceGrant((data) => renewRounds.accept(data));
    signaling.onSelfId((id, ip) => {
      if(signalStart)measurePhase("pair.signaling",performance.now()-signalStart);
      signalStart=0;
      selfId = id; selfIP = ip; joinedRoom = true;
      // A welcome means the socket is (re)connected — clear any reconnect state.
      connState = "ready";
      reconnectAttempt = 0; // the next outage starts from the short delay again
      if (reconnectTimer) { clearTimeout(reconnectTimer); reconnectTimer = undefined; }
    });
    // A peer (re)appearing is our cue to (re)send our relay measurements to it.
    signaling.onPeers((p) => {
      peers = p;
      retainPeers(p.map((x) => x.id));
      // Same handler, same instant, and deliberately alongside the broadcast
      // below: this is where we announce to a peer, so it is where a peer that
      // speaks the protocol starts announcing back. Until one of the two lands,
      // that peer's pre-uploaded entries belong to neither lane.
      noteRosterPeers(p.map((x) => x.id));
      workspace.syncPeers();
      // Departures as well as arrivals — a roster that no longer names a peer is
      // the only report of one this page is guaranteed to get. See
      // `noteRelayPeers`; the mirrors follow because retiring a departed peer's
      // map can unmake the choice the debug panel is showing.
      noteRelayPeers(p.map((x) => x.id));
      syncRelayMirrors();
      broadcastRelayRtt();
      broadcastCaps();
    });
    signaling.onPeerLeft((peerId) => {
      workspace.peerLeft(peerId);
      // The gate stops waiting for a peer the server says has gone, and drops
      // the map it measured with: the next peer gets its own full grace rather
      // than an instant release on somebody else's numbers.
      relaySelection.peerGone(peerId);
      dropHeldRelayRtt(peerId); // …including one still waiting for a pool
      syncRelayMirrors();
    });
    signaling.onSignal(onPeerRelayRtt); // capture peers' relay-RTT maps (ignored by the WebRTC handlers)
    signaling.onClose((timedOut) => {
      // In a code room, a close before we ever joined means the code/link was
      // invalid/expired or the room was full — surface that, don't retry.
      if (roomCode && !joinedRoom && !timedOut) { linkDead = true; return; }
      // Otherwise the signalling socket dropped unexpectedly. Reflect the break in
      // the UI (no green "connected" dot, no zombie devices) and auto-reconnect.
      peers = [];
      selfId = "";
      selfIP = "";
      joinedRoom = false;
      connState = "reconnecting";
      scheduleReconnect();
    });
    workspace.start();
    socketRoomKey = roomCode;
    // The answer the join did not wait for. Everything above is registered
    // first, so no frame this room delivers during the fetch is dropped — and
    // nothing above builds a transport, because the gate `resetRelaySelection`
    // closed is still shut until this line opens it against a real pool.
    applyRoomIce(await pending);
  });

  // Reconnect the signalling socket to the current room after an unexpected drop.
  // A single pending timer at a time; onSelfId cancels it once the welcome lands.
  //
  // Exponential backoff with jitter, NOT a fixed interval: when the signalling
  // server restarts, every client in the world drops at the same instant, and a
  // fixed 2s retry turns them into a synchronised herd that re-DoSes the server
  // as it comes back up (and drains phone batteries while it's down). The jitter
  // is what breaks the synchronisation; the ceiling keeps a long outage cheap.
  const RECONNECT_BASE_MS = 2_000;
  const RECONNECT_MAX_MS = 30_000;
  let reconnectAttempt = 0;
  function scheduleReconnect(wake = false) {
    if (reconnectTimer) return;
    const backoff = Math.min(RECONNECT_BASE_MS * 2 ** reconnectAttempt, RECONNECT_MAX_MS);
    if (!wake) reconnectAttempt++;
    const delay = wake ? Math.round(250 * Math.random()) : Math.round(backoff * (0.75 + Math.random() * 0.5)); // ±25% jitter
    reconnectTimer = setTimeout(() => {
      reconnectTimer = undefined;
      if (!signaling) return;
      // reconnect() intentionally swaps the socket (won't re-fire onClose); if this
      // fresh socket also closes, onClose runs again and re-schedules.
      signalStart=performance.now();
      signaling.reconnect(wsURL(location, roomCode));
    }, delay);
  }

  function onPopState() {
    syncRouteFromLocation();
    initRoomFromLocation();
  }

  // Switch the signaling socket to a newly-entered room without reloading the page.
  // Only reached after the socket exists; reconnection happens pre-transfer, so there
  // is no in-flight WebRTC session to preserve — we reset room-scoped state and rebind.
  async function switchRoom() {
    // Tear down any in-flight transfer/connection before rebinding — switching
    // methods mid-transfer must not leak the old WebRTC session or leave the UI
    // wedged as "busy".
    const epoch = ++roomEpoch; // newer switch supersedes any slower in-flight one
    if (reconnectTimer) { clearTimeout(reconnectTimer); reconnectTimer = undefined; }
    reconnectAttempt = 0; // a deliberate room switch is not an outage — don't inherit its backoff
    workspace.resetRoom();
    peers = [];
    selfId = "";
    selfIP = "";
    joinedRoom = false;
    linkDead = false;
    relayStatus = "ok";
    // The room being left owns these, and the socket is about to be bound to a
    // different one. Cleared rather than carried, for the reason
    // `resetRelaySelection` gives about the pool: a TURN credential is minted
    // for ONE code, so leaving the previous code's servers readable while this
    // room's answer is in flight would let a connection built in that window
    // present one rendezvous's credentials in another's. Restored — with this
    // room's own expiry — by `applyRoomIce`.
    iceServers = [];
    relayPool = [];
    relayBound = null;
    connState = "connecting";
    resetRelaySelection(); // the new room has its own relay pool + measurements
    resetPeerCaps(); // the new room has its own peers; nothing carries over
    capsAnnouncer.roomChanged(); // …including who we still owe an announcement
    resetHandoffLanes(); // …including which of them had settled a pre-upload lane
    revokeHandoff(); // …and any Send confirmed against the room being left
    // **The join and the configuration are started together, not in order.**
    //
    // Joining a room needs a code and a socket; it does not need an ICE server,
    // a TURN credential or a relay pool. Awaiting the answer first spent a
    // serial round trip before the hub had even been told this page had entered
    // the code — so the roster, the capability hellos and the peer's own
    // announcement all started that much late, on the entering side of every
    // pairing.
    //
    // What the wait was really protecting is the CONFIGURATION a transport is
    // built from, and `resetRelaySelection` above already protects that: its
    // `suspend()` closes the gate `peer-link` holds its first legal `link/1`
    // frame behind, and arms the one bounded deadline that is about a
    // configuration rather than about a peer. Nothing that reads ICE runs any
    // earlier than it did; everything that does not, runs a round trip sooner.
    const pending = fetchIceConfig(roomCode);
    signalStart=performance.now();
      signaling.reconnect(wsURL(location, roomCode));
    const ice = await pending;
    // A rapid second switch may have started (and possibly finished) while this
    // fetch was in flight — discard the stale credentials rather than clobbering
    // the newer room's TURN config and socket.
    if (epoch !== roomEpoch) return;
    applyRoomIce(ice); // …and measure the new room's pool in the background
  }

  $effect(() => {
    const key = roomCode;
    if (!signaling) return; // socket not built yet (initial mount)
    if (key === socketRoomKey) return; // already bound to this room
    // A room is ending. Nothing it decided may be inherited by the next one, and
    // that is true of a re-mint (code→code) exactly as it is of the way out —
    // the new room has a new deadline, new ciphertext and, as far as either side
    // knows, a different peer. What differs between the two halves is only WHO
    // crosses that boundary.
    //
    // THE RECEIVER IS THIS EFFECT'S, on every change including code→code. It
    // holds the last room's keys, its prompt, and its record of which ids it has
    // already answered for; carried across, an id the new peer sends is silently
    // a no-op because the OLD room settled it, and the user is never offered a
    // file that was really sent. App is its only holder, so there is no second
    // owner to race with.
    //
    // THE SENDER'S HALF IS NOT, except on the way out. `CodePairing.send()`
    // already calls `resetPreupload()` synchronously, between the mint and
    // `enterRoom`, and `startPreupload` runs the same boundary itself when it is
    // handed a different code. Both happen at or before the moment `roomCode`
    // changes — so by the time this effect runs on a code→code re-mint there is
    // nothing left to release, and a reset here would be a SECOND one.
    //
    // That second reset is not merely redundant. This effect and CodePairing's
    // room effect are both woken by the one roomCode change, and if the child
    // runs first it has already started the NEW room's driver: the reset would
    // then abort that upload, release its refs and blank the active code, which
    // stops the driver at the top of its loop. Nothing re-arms it — the child
    // effect has run for this roomCode, and its incidental dependency on the
    // outbox's state array disappears as soon as a pass is already running. The
    // new room would sit there uploading nothing.
    //
    // On the way OUT (code→"") there is no new room and no new driver, so this
    // is the last owner standing and does both. The QUEUE goes only here for its
    // own reason: queued files belong to the pairing attempt that queued them,
    // so leaving the code room by ANY path (start over, tab switch, back button)
    // drops them rather than letting them surprise-send to an unrelated peer
    // later — but ""→code (files were just queued) and code→code (a timedOut
    // re-mint) are the same user still sending the same batch, and must keep it.
    if (socketRoomKey) {
      combined=undefined;
      storedReceiver.reset();
      if (!key) {
        clearOutbox();
        resetPreupload();
      }
    }
    socketRoomKey = key;
    void switchRoom();
  });

  // Tell the hub when this page becomes the one the user is looking at, so a
  // nearby device that picks this browser reaches THIS tab. Only fires on a real
  // transition (see watchCurrentPage) — every announcement spends a frame from
  // this connection's server-side budget. The join frame carries the initial
  // state, so nothing is sent at startup.
  //
  // The capability hello rides with it, for a reason that is the same defect one
  // layer up. `sendActivate` makes this page the one a peer is OFFERED; whether
  // that peer can act on the offer depends on it still holding this page's
  // announcement — and it may not. Peer caps are pruned per roster
  // (`retainPeers`), and two pages of one browser are one roster entry, so while
  // the sibling represented the device this page's hello was thrown away on the
  // other side. Nothing re-sends it: this page's own roster never changed, so
  // `CapsAnnouncer` still counts that peer greeted. The other device is then
  // handed a peer it has no announcement for and shows "this device is too old",
  // with no action to take — permanently. `refreshPresent` says it once more and
  // owes nothing afterwards: no retry budget spent, no timer armed, no greeted
  // state touched (see peer-caps.svelte.ts).
  onMount(() => watchCurrentPage(() => {
    if (!signaling) return;
    signaling.sendActivate();
    capsAnnouncer.refreshPresent(otherPeerIds());
  }));

  onMount(() => {
    // Guard tab/logo navigation and tab-close while a transfer is live: navigating
    // tears down the room (aborting the transfer), so confirm first; and warn on a
    // full page unload so an accidental close doesn't silently kill a transfer.
    // In-app dialog, not window.confirm(): the native one is unstyled, ignores
    // the page's language direction, and on some browsers is suppressed outright
    // when the click was not judged a user gesture — which would silently drop
    // the guard on the one navigation that must ask. Returning the promise keeps
    // the transfer alive until the reader actually answers.
    setNavGuard(() => (busy ? confirmDialog(storedReceiver.receiptsPending > 0 && !workspace.warnsOnLeave && storedReceiver.status === "idle"
        ? messages[lang()].storedRecv.leaveReceipts
        : messages[lang()].confirmLeave) : true));
    const onBeforeUnload = (e: BeforeUnloadEvent) => {
      if (!busy) return;
      e.preventDefault();
      e.returnValue = ""; // required for the native "leave site?" prompt in some browsers
    };
    window.addEventListener("beforeunload", onBeforeUnload);
    return () => {
      setNavGuard(null);
      window.removeEventListener("beforeunload", onBeforeUnload);
    };
  });

  onMount(() => {
    const onEnter = (e: DragEvent) => {
      if (!hasFiles(e.dataTransfer?.types)) return;
      dragDepth++;
      dragActive = true;
    };
    const onOver = (e: DragEvent) => {
      if (!hasFiles(e.dataTransfer?.types)) return;
      e.preventDefault(); // without this the browser opens the dropped file
      if (e.dataTransfer) e.dataTransfer.dropEffect = "copy";
    };
    const onLeave = () => {
      dragDepth = Math.max(0, dragDepth - 1);
      if (dragDepth === 0) dragActive = false;
    };
    const onWindowDrop = (e: DragEvent) => {
      if (!hasFiles(e.dataTransfer?.types)) return;
      // The overlay goes either way. It is this page's own state, not the
      // browser's drop, so resetting it is not consuming anything — and leaving
      // it up after a refused drop would be a highlight with nothing behind it.
      dragDepth = 0;
      dragActive = false;
      // The visible attachment target already handled it; still clear the
      // window overlay without submitting a second copy of the batch.
      if (e.defaultPrevented) return;

      if (surfaceShown && lanWorkspace) {
        receiveWorkspaceWindowDrop(e);
        return;
      }

      // **Every gate BEFORE `preventDefault`, because preventDefault IS the
      // consumption.**
      //
      // Suppressing the browser's default is what stops it opening or
      // downloading the file, so calling it and then returning is the worst of
      // both: the page takes the drop away from the OS and does nothing with
      // it. The file vanishes with no overlay, no error and no transfer.
      //
      // `routes` is re-asked here rather than trusted from `dropBusy`, which is
      // derived from the frame that drew the overlay: a roster tick can revoke a
      // capability while the file is in the air. A peer that cannot be reached
      // must leave the drop to the browser, exactly as an empty roster does.
      if (!surfaceShown) return;
      if (dropTarget(visiblePeers.length, dropBusy) !== "send") return;
      const transfer = e.dataTransfer;
      if (!transfer) return;
      const peer = visiblePeers[0]?.id;
      if (!peer || !workspace.routes(peer)) return;

      e.preventDefault();
      filesFromDataTransfer(transfer).then((picked) => { if (picked.length) workspace.sendFiles(peer, picked); });
    };
    // 粘贴文本 = 打开草稿框并预填，**不发送**。粘贴不是"同意发出去"，而且粘贴常常是
    // 手误——按下发送这一步必须留给用户。作用域和拖放覆盖层一样窄：只有传输界面真的
    // 在屏幕上、有一个明确的目标对端、那个对端**路由 link/1**、而且当前不忙的时候
    // 才接手。声明过 text/1 但没有 link/1 的对端不再是一个可以开会话的目标——这条
    // 道已经没有了，接下这次粘贴只会打开一个永远连不上的草稿框。
    const onPaste = (e: ClipboardEvent) => {
      if (!surfaceShown) return;
      const text = pastedText(e);
      if (text === null) return;
      const peer = effectiveSelected;
      if (!peer || workspace.blocksNewIntent(peer) || !workspace.routes(peer)) return;
      e.preventDefault();
      textCompose = text;
      void workspace.openText(peer);
    };

    window.addEventListener("dragenter", onEnter);
    window.addEventListener("dragover", onOver);
    window.addEventListener("dragleave", onLeave);
    window.addEventListener("drop", onWindowDrop);
    window.addEventListener("paste", onPaste);
    return () => {
      window.removeEventListener("dragenter", onEnter);
      window.removeEventListener("dragover", onOver);
      window.removeEventListener("dragleave", onLeave);
      window.removeEventListener("drop", onWindowDrop);
      window.removeEventListener("paste", onPaste);
    };
  });

  const DEVICE_NAME_KEY = "relayium_device_name";
  // A stable, readable device name. Persisted so a peer sees the same "iPhone-482"
  // across reloads instead of a fresh random platform string every visit.
  function deviceName(): string {
    try {
      const saved = localStorage.getItem(DEVICE_NAME_KEY);
      if (saved) return saved;
    } catch { /* storage blocked (private mode) — fall through to a fresh name */ }
    const name = `${deviceLabel()}-${Math.floor(Math.random() * 1000)}`;
    try { localStorage.setItem(DEVICE_NAME_KEY, name); } catch { /* ignore */ }
    return name;
  }
  // A short device class from the UA (best-effort; navigator.platform is deprecated
  // and unreadable). Never throws — an unknown UA just reads as "Device".
  function deviceLabel(): string {
    const ua = navigator.userAgent || "";
    if (/iPhone/.test(ua)) return "iPhone";
    if (/iPad/.test(ua)) return "iPad";
    if (/Android/.test(ua)) return /Mobile/.test(ua) ? "Android" : "Android-Tablet";
    if (/Macintosh|Mac OS X/.test(ua)) return "Mac";
    if (/Windows/.test(ua)) return "Windows";
    if (/Linux/.test(ua)) return "Linux";
    return "Device";
  }
  function nameOf(peerId: string): string {
    return peers.find((p) => p.id === peerId)?.name ?? peerId.slice(0, 6);
  }
  // User-initiated rename of this device: persist under the same key deviceName()
  // reads, then tell every visible peer so their roster picks up the new name too.
  // An empty (post-trim) name is a no-op — keeps whatever name was already set.
  function commitName(next: string) {
    const name = next.trim().slice(0, 64);
    if (!name) return;
    selfName = name;
    try { localStorage.setItem(DEVICE_NAME_KEY, name); } catch { /* ignore */ }
    for (const p of visiblePeers) signaling.sendSignal(p.id, { rename: name });
  }
  function flash(msg: string) {
    notice = msg;
    setTimeout(() => { if (notice === msg) notice = ""; }, 3500);
  }
  function clearHistoryPanel() {
    clearHistory();
    history = loadHistory();
  }
  // Turning recording off also wipes what's already there (see setHistoryEnabled),
  // so the panel has to be re-read either way.
  function toggleHistoryKeep(e: Event) {
    historyKeep = (e.currentTarget as HTMLInputElement).checked;
    historyPreferenceFailed = !setHistoryEnabled(historyKeep);
    historyKeep = historyEnabled();
    history = loadHistory();
  }
  function toggleVerify(e: Event) {
    setVerifyPeers((e.currentTarget as HTMLInputElement).checked);
  }
  function historyWhen(at: number): string {
    return new Date(at).toLocaleString();
  }

  const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

  // Held at 99 until the transfer is done (verified/acknowledged), so the card
  // and the tab title never read 100 % for something still being confirmed.
  function pct(x: Xfer): number {
    return progressPercent(x.sent, x.total, x.done);
  }
  // Resolve a status key against the active language at render time.
  function statusText(m: Messages, x: Xfer): string {
    if (x.status === "sendDone") return m.status.sendDone(x.files.length);
    if (x.status === "recvDone") return m.status.recvDone(x.files.length);
    return m.status[x.status] as string;
  }
  function pathLabel(m: Messages, p: ConnPath): string {
    return p === "lan" ? m.pathLan : p === "relay" ? m.pathRelay : m.pathP2p;
  }
  function formatSpeed(bps: number): string {
    return bps > 0 ? `${formatSize(bps)}/s` : "";
  }
  // Estimated time remaining from the live speed. Clock format (m:ss / Ns) so it
  // needs no per-language copy. "" when there's nothing meaningful to show yet.
  function formatEta(x: Xfer): string {
    if (x.done || x.speed <= 0 || x.total <= x.sent) return "";
    const secLeft = Math.ceil((x.total - x.sent) / x.speed);
    if (secLeft <= 0) return "";
    const m = Math.floor(secLeft / 60);
    const s = secLeft % 60;
    return m > 0 ? `~${m}:${String(s).padStart(2, "0")}` : `~${s}s`;
  }

  /**
   * The one explicit action a link-capable LAN peer offers.
   *
   * It replaces the old file / folder / message fork, because on a `link/1` peer
   * that fork asked the user to choose between three things that all live in the
   * same place: one authenticated connection with both lanes on it. Choosing
   * "message" there did not mean "and not files", it just decided which surface
   * happened to build the link first.
   *
   * A queued OS share is the single thing that outranks it. Those files were
   * handed to us by the system with their destination still missing, so picking
   * the peer completes THAT intent rather than throwing it away — and a typed
   * draft is never sent by this path, on either branch.
   *
   * Except where the sender-side verification stop applies. In a code room with
   * advanced verification ON, the peer that joined might be someone who guessed
   * a live code, and the whole remedy is "look at the verification code before
   * you send". Opening the workspace is how the code gets on screen — so it must
   * not also be what sends the files. The batch stays queued and the workspace
   * carries an explicit, persistent release action for it (releaseQueued below).
   */
  function openWorkspace(peerId: string) {
    if (workspace.blocksNewIntent(peerId)) return;
    if (liveLinkFor(peerId) && !needsSendConfirmation(verifyOn, roomCode)) {
      workspace.sendFiles(peerId, drainFor(peerId));
      return;
    }
    void workspace.openText(peerId);
  }
  /**
   * Put the queued batch back in front of the user, from inside the workspace.
   *
   * The confirmation bar is dismissible, and dismissing it must not be a way to
   * lose files: inside a unified workspace the peer chooser is gone, so Cancel
   * used to leave a queue with no control anywhere on screen that could still
   * reach it. This is that control, and it re-arms the SAME confirmation rather
   * than sending — the code comparison is the point of the stop, so the release
   * cannot be the thing that skips it.
   */
  function releaseQueued() {
    // The exact value the control's own branch renders on, so there is no state
    // in which it is clickable and does nothing. A LIVE link is part of that
    // answer: this control exists so the files can leave after their code is
    // compared, and a link that has ended has no code to compare. With none,
    // the way back is the terminal card's "start again", which returns the
    // chooser and its own queued-files UI.
    const peerId = releaseTarget;
    if (!peerId) return;
    dismissedPeerId = null; // asked for again explicitly; the earlier Cancel is spent
    // Built from the link, not looked up in the roster. The peer of a live link
    // is not always in the roster — losing a signalling socket removes it from
    // every page's roster and leaves the DataChannel untouched — and a lookup
    // that missed used to silently arm nothing at all. `nameOf` degrades to a
    // short id there, exactly as the workspace header already does.
    pendingPeer = { id: peerId, name: nameOf(peerId) };
  }
  /** MessagePanel's explicit restart, scoped to the peer this link belongs to.
   *  With no link there is nothing to restart — reopening would silently build a
   *  new one, and a new authentication step must be something a person asked for. */
  function restartText() {
    const peerId = workspace.linkPeerId;
    if (!peerId) return;
    void workspace.openText(peerId);
  }
  /** The workspace header's Disconnect. Local state first and all of it
   *  synchronous: the draft box and the once-per-link launcher belong to this
   *  component, and a Disconnect that tore both lanes down while leaving them set
   *  is exactly how a stale composer and a spent launcher survive into the next
   *  link. The lane teardown itself is the workspace's. */
  function disconnectWorkspace() {
    textCompose = "";
    textOpener.reset();
    // The link the user compared a code on is what they just ended. The context
    // comparison already fails closed on it (a torn-down link reports no
    // generation at all), but an authorization is the one piece of state whose
    // stale form is a disclosure rather than a glitch, so it is dropped here too.
    revokeHandoff();
    workspace.disconnect();
  }
  /** The action on a link that ended of something the user has to act on. Same
   *  local cleanup as Disconnect, but there is nothing left to tear down —
   *  answering the explanation is the whole job, and it returns the chooser so a
   *  new link (or, in a code room, a fresh pairing) can be started. */
  function restartWorkspace() {
    textCompose = "";
    textOpener.reset();
    workspace.dismissLinkEnd();
  }
  function pickFile(e: Event, peerId: string) {
    const input = e.currentTarget as HTMLInputElement;
    if (input.files?.length) workspace.sendFiles(peerId, pickedFromInput(input.files));
    input.value = ""; // allow re-picking the same files
  }
  function onDrop(e: DragEvent, peerId: string) {
    e.preventDefault();
    (e.currentTarget as HTMLElement).classList.remove("drag");
    if (!e.dataTransfer) return;
    // Kick off entry extraction now (it captures DataTransfer items synchronously
    // before its first await), then send once the folder tree is flattened.
    filesFromDataTransfer(e.dataTransfer).then((picked) => { if (picked.length) workspace.sendFiles(peerId, picked); });
  }
</script>

<main>
{#snippet peerCard(p: Peer, solo: boolean)}
  {@const intentBlocked = workspace.blocksNewIntent(p.id)}
  <!-- Whether this peer can be reached AT ALL: it announced exactly `link/1`.
       Every room qualifies now — LAN and pairing-code alike (see peer-caps'
       linkRoomActive) — so what decides this is the peer, not the room.

       This used to select between two WORKING cards, and it no longer does. The
       browser composes one transport, so a peer that does not announce exactly
       `link/1` — nothing at all, `text/1`, `LINK/1`, a later `link/2` — has no
       lane here for files OR for messages, and the router's `routes` gate ends
       every intent aimed at it. So the else branch is a STATEMENT, not a second
       set of controls: rendering the old pickers there would open a chooser,
       hand the router a batch it drops, and report nothing anywhere. The one
       state that is true gets said once, in the user's language. -->
  {@const unifiedPeer = workspace.routes(p.id)}
  <li
    class="peer"
    class:disabled={intentBlocked}
    class:unreachable={!unifiedPeer}
    ondragover={(e) => {
      e.preventDefault();
      // The drag affordance is withheld from a peer that will refuse the drop.
      // Highlighting a target and then rejecting what lands on it is an
      // invitation taken back after the user has already acted on it.
      if (!intentBlocked && unifiedPeer) (e.currentTarget as HTMLElement).classList.add("drag");
    }}
    ondragleave={(e) => (e.currentTarget as HTMLElement).classList.remove("drag")}
    ondrop={(e) => {
      e.stopPropagation();
      // Refused with a REASON in both cases, and refused HERE rather than at the
      // router. A drop the router silently drops is indistinguishable from one
      // the page never received — the file vanishes and nothing is said.
      if (intentBlocked) { e.preventDefault(); flash(messages[lang()].busy); return; }
      if (!unifiedPeer) { e.preventDefault(); flash(messages[lang()].peerUnsupported); return; }
      onDrop(e, p.id);
    }}
  >
    <!-- The whole card is a pointer/touch shortcut to the peer's one action —
         never a form label. It was once a wrapper around the per-peer file
         picker, which left that control owned by two labels at once (this card
         and the visible action beside it): axe flags form-field-multiple-labels
         and every assistive technology gets to pick a different name. That
         picker is not on this card any more — a routing peer's controls live in
         the workspace it opens, and a peer that does not route has none — so the
         rule is held by construction rather than by care.

         The handler is ATTACHED CONDITIONALLY, and that is the point. A peer
         that does not route has no action for this shortcut to reach, so a
         handler here would be a listener whose whole body is a guard that
         returns — and the card would still be, to every pointer and every
         inspector, a thing that handles clicks. `.peer.unreachable` withdraws
         the matching visual affordance (see the cursor and hover rules): a card
         that looks pressable and answers nothing is worse than a plain one,
         because the user reads the silence as a failure they caused.
         svelte-ignore: the keyboard path is deliberately not duplicated here.
         The visible button below is itself the tab stop for this action, so a
         key handler on the card would be a second control for the same thing. -->
    <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
    <div
      class="pcard"
      onclick={unifiedPeer ? (e) => {
        // A click that ends a selection drag over the peer name is not a tap.
        // The form label this replaces suppressed its activation in exactly that
        // case, and "I was selecting the name" is the one way opening a
        // workspace here can surprise someone. A stale selection cannot block
        // the shortcut: mousedown collapses it before this ever runs.
        const picked = getSelection();
        if (intentBlocked || (picked && !picked.isCollapsed && picked.containsNode(e.currentTarget as Node, true))) return;
        // One peer, one action. This used to fork — open the workspace, or focus
        // and click the hidden file input of the pre-link card. That input no
        // longer exists, and a pointer shortcut to a control that is not on the
        // card is how a tap becomes a no-op nobody can explain.
        openWorkspace(p.id);
      } : undefined}
    >
      <span class="pavatar">{p.name.slice(0, 1).toUpperCase()}</span>
      <span class="ptext">
        {#if unifiedPeer}
          <!-- Identity on the first line, description on the second. The two
               used to be swapped for a single peer: the name line carried the
               whole action sentence ("Open a shared workspace with X") and the
               card grew into a large centred callout around it, which read as a
               second, louder copy of the button beside it. The sentence is still
               here — it is what this row's one action DOES, which is a
               description — and the name is what the row IS. Both promise both
               lanes; neither says "files". -->
          <span class="pname" id={`peer-target-${p.id}`}>{p.name}</span>
          <span class="pick">{solo ? t.workspace.openWith(p.name) : t.workspace.openHint}</span>
        {:else}
          <!-- Deliberately just the name. "Click or drop files to send to X" and
               "Click to choose files · or drop them here" are promises this card
               cannot keep for this peer, and a lead that keeps making them is
               worse than a plain label: what follows is silence. What this peer's
               state IS gets said once, below, where an action would have been. -->
          <span class="pname" id={`peer-target-${p.id}`}>{p.name}</span>
        {/if}
      </span>
    </div>
    <!-- 一个动作，或者一句话。这里以前是三个并排动作（文件 / 文件夹 / 消息），
         其中两个是包着隐藏 file input 的表单标签；现在能被连上的对端只有"打开工作区"
         这一个按钮，连不上的对端一个控件都没有。按钮沿用全局 .btn 原语——本组件曾经
         自成一套 .act-btn：透明底 + --border 描边，在暗色下边框只有 1.36:1，等于
         看不见。 -->
    <div class="peer-actions">
      {#if unifiedPeer}
      <!-- ONE action. Files, folders and messages are all inside the workspace it
           opens, on one connection, so offering three entry points here made the
           user pick a lane before there was anything to pick between. Named
           `.open-workspace` on purpose: E2E and assistive tech both address it. -->
      <button type="button" class="btn btn-primary btn-sm open-workspace" disabled={intentBlocked}
        aria-describedby={`peer-target-${p.id}`}
        onclick={() => openWorkspace(p.id)}>
        <span class="pa-icon" aria-hidden="true"><Icon name="message" /></span><span class="pa-label">{t.workspace.open}</span>
      </button>
      {:else}
      <!-- No controls, and no DISABLED control either. A greyed-out Send says
           "not now"; the truth is "not this device", and those are different
           answers to "should I wait?". A `<p>`, not a button: there is nothing
           for the user to do to THIS peer here, so a focus stop leading nowhere
           would be a keyboard detour with no destination — and not
           `aria-disabled` either, because this is not a control in any state.
           The statement names the device in words, so it borrows no accessible
           name from the card. -->
      <p class="pa-unsupported">{t.peerUnsupported}</p>
      {/if}
    </div>
  </li>
{/snippet}

{#snippet transferSurface()}
  {@const solo = visiblePeers.length === 1}
  {@const revealFile = [send, recv].find((x) => x && !x.done && workspace.sasCode)}
  {@const mixed = workspace.usingMixed}
  {@const hasActivity = !!pendingPeer || !!incoming || !!send || !!recv || surfaceText.status !== "idle" || mixed
    || storedReceiver.status !== "idle"}
  <!-- This live node exists before an event occurs; mounting a live region and
       its message in the same update is not announced reliably. Protected text
       bodies never enter it. -->
  <div class="activity-announcement" role="status" aria-live="polite" aria-atomic="true">{activityAnnouncement}</div>

  <!-- One authenticated link, one trust header. Peer name, link state, the single
       path label, the single SAS and the explicit Disconnect live here and only
       here; every lane card below deliberately renders none of them again. The
       `!mixed` branches below are what a page shows before a workspace exists —
       they are no longer a second peer's second transport, because there is not
       one. See the residual note in the checkpoint: their reachability now
       depends only on link lifecycle, not on peer capability. -->
  {#if mixed}
    <WorkspaceHeader
      peerName={nameOf(workspace.linkPeerId)}
      status={workspace.linkStatus}
      sasCode={shownSas}
      path={workspace.linkPath}
      relayExpiring={workspace.relayExpiring}
      recoveryAvailable={workspace.recoveryAvailable}
      endReason={workspace.linkEndReason}
      onDisconnect={disconnectWorkspace}
      onRestart={restartWorkspace}
      bind:element={headEl}
    />
  {/if}

  <!-- Files the peer uploaded against the pairing code before this device
       joined, handed over as keys the moment it did. Above the live-link cards
       because it is the thing that is already finished waiting: the ciphertext
       exists, and no clock ends it — this device has joined, so the room has no
       deadline and no fallback expiry. Taking delivery is the only thing THIS
       device can do about it; the other end can release the room itself. -->
  {#if combined}
    <p role="status" class="ui-callout">{lang()==="zh"?"已完成写入":"Files written"} {combined.closed}/{combined.files} · {formatSize(combined.bytes)} / {formatSize(combined.total)}
      <button onclick={()=>combined=undefined}>{lang()==="zh"?"隐藏":"Hide"}</button>
    </p>
  {/if}
  <StoredIncoming receiver={storedReceiver} />

  {#if pendingPeer}
    <!-- Captured once: the handlers below are closures, and narrowing a $state
         binding does not survive into one. -->
    {@const pendingTarget = pendingPeer}
    <div class="activity-reveal-marker" bind:this={pendingReveal} aria-hidden="true"></div>
    <div class="ui-callout ui-callout-accent confirm-send">
      <!-- Two sentences, not one: who is asking, and what to do before saying
           yes. Gated on `shownSas` rather than on the preference, because that
           is exactly "a code is on screen right now" — in the workspace header
           above, or in the pending card below. Telling someone to compare a code
           they cannot see would be worse than saying nothing. Naming the
           comparison is the whole point of the stop; "a device wants to receive
           — [Send]" is a prompt with no stated way to answer it correctly. -->
      <span>{t.confirmRecv(nameOf(pendingPeer.id))}{#if shownSas} {t.confirmRecvCompare}{:else if !canRelease} {t.confirmRecvNeedsCode}{/if}</span>
      <!-- Send only exists once there IS a code to compare. A preselected batch
           arms this bar before any link does, so on a unified target the Send it
           used to render was a release with nothing behind it — see
           canReleaseConfirmedSend. It is REPLACED rather than disabled: the way
           forward is a different action, and a greyed Send says only "no". The
           workspace it opens builds the link and drains nothing. -->
      {#if canRelease}
        <button class="btn btn-primary confirm-send-btn" onclick={confirmSend}>{t.confirmRecvSend}</button>
      {:else}
        <button class="btn btn-primary confirm-send-open" onclick={() => openWorkspace(pendingTarget.id)}>{t.workspace.open}</button>
      {/if}
      <button class="btn" onclick={cancelSend}>{t.confirmRecvCancel}</button>
    </div>
  {/if}

  <!-- The queue's own way back, and the reason Cancel above is not a trap.
       Inside a unified workspace the peer chooser is gone, so without this a
       dismissed confirmation would leave files queued with no control anywhere
       on screen that could still reach them. It re-arms the confirmation rather
       than sending: the comparison is the stop, and the release must not be a
       way around it. -->
  {#if releaseTarget && !pendingPeer}
    <!-- Counted over exactly what releaseQueued will hand THIS peer, which is
         peer-specific: an entry still uploading is in nobody's batch, and an
         already-uploaded one is in this batch precisely when the peer cannot be
         handed its key, or its key has not been released yet — and none of them
         at all while that peer's lane is still undecided, because the control
         must not name files it is not yet allowed to release. Asking a
         different question here than the Send it re-arms will ask is how the
         sentence and the send come to disagree about which files they mean. -->
    {@const releasing = pendingFilesFor(releaseTarget, keysReleasedTo(releaseTarget))}
    <div class="ui-callout release-queued">
      <span>{t.workspace.queuedRelease(
        releasing.length,
        formatSize(releasing.reduce((total, item) => total + item.file.size, 0)),
      )}</span>
      <button class="btn btn-primary btn-sm release-queued-btn" onclick={releaseQueued}>
        {t.workspace.queuedReleaseBtn}
      </button>
    </div>
  {/if}

  {#if incoming}
    <!-- The unified workspace already shows this link's one SAS in its header, so
         the consent card carries no second code — only this anchor. It sits at the
         TOP of the card, not where the code used to be: the reveal aligns it just
         under the pinned header, and anchoring mid-card would instead scroll the
         filenames (what the user is consenting to) up behind that header. -->
    {#if mixed}
      <div class="activity-reveal-marker" bind:this={incomingReveal} aria-hidden="true"></div>
    {/if}
    <section class="ui-card request">
      <div class="req-head" id="request-head">{t.requestHead(nameOf(incoming.from), incoming.files.length, formatSize(incoming.total))}</div>
      <!-- A long manifest scrolls inside its own box. Without a tab stop, someone
           deciding whether to accept 40 files can only read the first few of them
           unless they have a mouse — on the one screen where knowing exactly what
           you are consenting to is the entire point. Named by the card's heading,
           which already says who is sending and how much. -->
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <ul class="filelist" tabindex="0" aria-labelledby="request-head">
        {#each incoming.files as f}
          <li><span class="fname">{f.name}</span><span class="fsize">{formatSize(f.size)}</span></li>
        {/each}
      </ul>
      <!-- Pre-workspace surface. The verification box is shown only when the preference
           is on, but the reveal anchor is NOT optional: without it a consent
           card arriving below the fold would never be scrolled into view. The
           anchor keeps the box's position either way. -->
      {#if !mixed}
        {#if shownSas}
          <div class="sas activity-reveal-target" bind:this={incomingReveal}>{t.codeLabel} <code>{shownSas}</code> — {t.codeCompare}</div>
        {:else}
          <div class="activity-reveal-marker" bind:this={incomingReveal} aria-hidden="true"></div>
        {/if}
      {/if}
      <!-- 收/拒按钮住在 ReceiveActions 里，因为大批次的内存提示必须拦在这一下
           点击之前：接受即用户手势，pickSaveTarget 在同一个手势里开选择器。 -->
      {#if joined}
        {#key joined}
        {@const snapshot=joined}
        <div class="ui-callout">
          <p>{lang()==="zh"?"包含上方已列出的预上传文件和本次实时传输。":"Includes the pre-uploaded files listed above and this live transfer."}</p>
          <button class="btn accept-displayed" disabled={choosingBoth} onclick={()=>acceptDisplayed(snapshot)}>
            {lang()==="zh"?"接收两组文件到同一文件夹":"Save both groups to one folder"} · {snapshot.live.files.length+snapshot.stored.length} · {formatSize(snapshot.total)}
          </button>
        </div>
        {/key}
      {/if}
      {#key incoming.files}
      {@const offer = incoming}
      <ReceiveActions
        files={incoming.files}
        total={incoming.total}
        retry={incoming.retry === true}
        onAccept={() => workspace.acceptFile()}
        onConflict={(conflict) => workspace.acceptFile(pickSaveTarget(offer.files, {conflict}))}
        onReject={() => workspace.rejectFile()}
      />
      {/key}
    </section>
  {/if}

  {#each [send, recv].filter(Boolean) as x (x!.dir)}
    {@const xf = x as Xfer}
    {#if revealFile?.dir === xf.dir}
      <div class="activity-reveal-marker" bind:this={fileReveal} aria-hidden="true"></div>
    {/if}
    <section class="ui-card xfer" class:ok={xf.done && xf.ok} class:bad={xf.done && !xf.ok} out:fade={{ duration: 300 }}>
      <div class="xfer-head">
        <span class="label" id={`xfer-label-${xf.dir}`}>{xf.dir === "send" ? t.sendTo(nameOf(xf.peer)) : t.recvFrom(nameOf(xf.peer))}</span>
        {#if xf.files.length}<span class="count">{xf.files.length > 1 ? t.fileCounter(xf.index + 1, xf.files.length) : xf.files[0].name}</span>{/if}
        {#if xf.done}
          <button class="btn btn-sm x" onclick={() => (xf.dir === "send" ? workspace.dismissSend(xf) : workspace.dismissRecv(xf))} aria-label={t.close}><Icon name="close" size={14} /></button>
        {:else}
          <button class="btn btn-sm x cancel" onclick={() => workspace.abortFile(xf.dir)}>{t.cancel}</button>
        {/if}
      </div>
      <div class="status" aria-live="polite">
        {statusText(t, xf)}
        <!-- A mixed link's code belongs to the link, not to this batch: the header
             above owns it. Repeating it per card is what the one-SAS rule forbids. -->
        {#if shownSas && !xf.done && !mixed} · {t.codeLabel} <code>{shownSas}</code>{/if}
      </div>
      <!-- A cross-network connection that never came up is almost never "the
           transfer failed" — it is "there was no relay to carry it". Say which,
           so the user knows whether to retry, verify their email, wait for the
           quota to reset, or reload. relayFailNote returns "" for a plain
           relay-was-available failure, which keeps the generic status line. -->
      {#if xf.done && !xf.ok && xf.status === "connectFail" && relayFailNote(t, relayStatus)}
        <p class="ui-callout quota-note">{relayFailNote(t, relayStatus)}</p>
      {:else if xf.done && xf.status === "saveFail"}
        <p class="ui-callout quota-note">{t.shell.saveHelp}</p>
      {:else if xf.done && ["recvFail", "sendFail", "connectFail"].includes(xf.status)}
        <p class="ui-callout quota-note">{t.shell.retryHelp}</p>
      {/if}
      <!-- Same rule for the path badge: one link, one path label, and it is in the
           header. The pre-workspace surface keeps its per-direction badge. -->
      {#if !xf.done}
        {@const path = mixed ? undefined : xf.dir === "send" ? workspace.sendPath : workspace.recvPath}
        <!-- Named by the card's own heading ("Sending to Alice"): a bare
             progressbar announces a percentage of nothing. One card per
             direction, so the id is unique. -->
        <div class="progress-bar" role="progressbar" aria-labelledby={`xfer-label-${xf.dir}`}
             aria-valuenow={pct(xf)} aria-valuemin="0" aria-valuemax="100"><div class="progress-fill" style:width="{pct(xf)}%"></div></div>
        <div class="meta">
          <span>{pct(xf)}% · {formatSize(xf.sent)} / {formatSize(xf.total)}</span>
          <span class="meta-right">
            {#if path}<span class="path path-{path}"><i class="dot"></i>{pathLabel(t, path)}</span>{/if}
            {#if xf.speed > 0}<span>{formatSpeed(xf.speed)}{#if formatEta(xf)} · {formatEta(xf)}{/if}</span>{/if}
          </span>
        </div>
      {/if}
      {#key xf.files}
        {@const route = mixed ? workspace.linkPath : xf.dir === "send" ? workspace.sendPath : workspace.recvPath}
        <TransferDetails zh={lang()==="zh"} transfer={xf} route={route ? pathLabel(t,route) : ""}/>
      {/key}
    </section>
  {/each}

  <!-- Picking more files during a transfer queues instead of disabling the file
       control, so that queue has to be visible and cancellable rather than an
       invisible backlog. Only a mixed link has one; there is nothing else that
       could hold a batch. -->
  {#if mixed && workspace.queuedBatches.length}
    <QueuedBatches
      batches={workspace.queuedBatches}
      onCancel={(id) => workspace.cancelQueuedBatch(id)}
    />
  {/if}

  <!-- 消息面板放在这个 snippet 里面，所以 LAN 那条路径和 CrossPage 都从这一处拿到它。
       On a unified link it is also the workspace's whole activity surface: there
       is no peer card left to hang the file and folder controls on, so they live
       in the panel (`unified`). It therefore renders for a mixed link even while
       the text lane is still idle — the link exists, so its composer and its
       attachment controls are what should be on the screen.
       Every prop below is opt-in on the panel side; a conversation that is not
       (yet) inside a workspace passes `unified={false}`. -->
  {#if mixed || surfaceText.status !== "idle"}
    <!-- Remounted once per torn-down link, so no draft crosses from one
         authenticated link into the next. See linkEpoch for why this is not the
         link identity: that advances at establishment, which is mid-compose. -->
    {#key linkEpoch}
    {#if mixed && workspace.linkStatus==="open" && (currentRoute()==="lan"?lanAttachments:unifiedAttachments)}
      {#key workspace.linkPeerId}
        <LiveRestart zh={lang()==="zh"} send={files=>workspace.sendFiles(workspace.linkPeerId,files)}/>
      {/key}
    {/if}
    <MessagePanel
      status={surfaceText.status}
      peerName={nameOf(workspace.linkPeerId || surfaceText.peerId)}
      sasCode={surfaceText.sasCode}
      showSas={!mixed && verifyOn}
      path={mixed ? undefined : workspace.textPath}
      history={surfaceText.history}
      errorKey={surfaceText.errorKey}
      prefill={textCompose}
      unified={mixed}
      attachmentsEnabled={currentRoute() === "lan" ? lanAttachments : unifiedAttachments}
      folderPickSupported={folderUploadSupported}
      bind:revealTarget={textReveal}
      onSend={sendSurfaceText}
      onAccept={acceptSurfaceText}
      onReject={rejectSurfaceText}
      onClear={clearSurfaceText}
      onEnd={endSurfaceText}
      onPrefillConsumed={() => (textCompose = "")}
      onPickFiles={(e) => pickFile(e, workspace.linkPeerId)}
      onPickFolder={(e) => pickFile(e, workspace.linkPeerId)}
      onDropFiles={currentRoute() === "lan" ? receiveWorkspaceDrop : undefined}
      onRestart={restartText}
    />
    {/key}
  {/if}

  <!-- While a unified workspace exists it owns the screen. The chooser, the old
       per-peer file/folder/message controls and the message-availability hint all
       describe a device you have NOT connected to yet — leaving them up next to a
       live workspace offers a second, contradictory way to start one. Disconnect
       brings this whole section straight back. A peer this page cannot reach at
       all never takes this branch. -->
  <!-- `showsPeerRoster` is the second half of the sibling boundary. LAN keeps
       its section unconditionally — the empty state IS its answer, and the
       scanning signal lives inside it. Cross-network keeps it only while the
       one participant the code let in is present, because "no other devices
       yet, open this page on another device on the same network" describes a
       network that destination does not use. -->
  {#if !mixed && showsPeerRoster(currentRoute(), visiblePeers.length)}
  <section class="peers" class:cross={currentRoute() === "cross"} class:after-activity={hasActivity} aria-labelledby={currentRoute() === "lan" ? "lan-peers-title" : undefined}>
    <!-- A pairing room currently has one remote target (the signalling room cap
         is two participants), and the roster on this route is that room — the
         socket is bound to the code, so “Connected peer” is its own title.
         LAN renders no heading here: its page <h1> IS “Nearby devices”, and the
         section points at it rather than printing the same words twice. -->
    {#if currentRoute() === "cross"}
      <h2>{t.crossPeersTitle}</h2>
    {/if}
    <QuotaNotice />
    {#if outbox().length && visiblePeers.length !== 1}
      <PendingFiles
        files={outbox()}
        summary={t.sharePending(
          outbox().length,
          formatSize(outbox().reduce((total, item) => total + item.file.size, 0)),
        )}
      />
      <!-- Only on LAN, and deliberately so. It is a standing owner promise that
           LAN staging is local and stays local — free LAN transfer is the whole
           point of not putting it on the server — and it is the one surface
           where the stronger claim is also true: these bytes go peer to peer,
           with no relay in the path. A code room must NOT reuse this string;
           its own note (pair.stageNote) stays silent about where the bytes are,
           because that is exactly what pre-upload changes. -->
      {#if currentRoute() === "lan"}
        <p class="ui-callout staged-local">{t.lanStagedNote}</p>
      {/if}
    {/if}
    {#if currentRoute() === "lan"}
      {#if chooser === "empty"}
        <!-- The scanning signal lives inside the empty state rather than above a
             second card repeating the same absence — and it is a signal only
             while it is TRUE. Discovery runs over the signalling socket, so with
             that socket down there is no search in progress: the sweep stops
             (it is not rendered at all), and the copy says the thing the
             animation used to imply the opposite of. "No other devices yet,
             open this page on another device" is the answer to a completed
             look; it is not the answer to a look that never started. -->
        {@const scanning = connState === "ready"}
        <div class="empty">
          <DeviceRadar peers={[]} {selfName} selectedId="" onSelect={selectFromRadar} compact {scanning} />
          <p class="empty-lead">{scanning ? t.emptyPeers : t.shell.notScanning}</p>
          {#if scanning}
            <p class="empty-scan">{t.shell.scanning} {t.shell.rosterMode}</p>
          {:else if offline}
            <p class="empty-scan" role="status">{t.shell.offlineRetry}</p>
          {/if}
          <!-- The instruction the old sentence buried — "open this page on another
               device" — is now the one thing a first visitor can DO here: the
               address to type, a copy control and a QR to scan. Drawn only while
               the search is running; with the socket down there is nothing for
               a second device to appear in. -->
          {#if scanning}<LanInvite />{/if}
          <!-- Demoted from the empty state's only button to a text link: the one
               control in an empty state should not lead away from the page. -->
          <a class="empty-cta" href={CROSS_PATH} onclick={(e) => { e.preventDefault(); navigate("cross"); }}>{t.emptyCrossCta}</a>
        </div>
      {:else if chooser === "radar"}
        <!-- The multi-peer selector. A single peer draws NO selector here: with
             one option there is nothing to select, `effectiveSelected` has
             already picked it, and the card below is the actionable
             representation. It used to draw a decorative `<PeerLink>` in that
             case — "this device ── that device" — directly above the path
             rail that states the same two names and the actual route label, so
             one peer produced two connection diagrams. One truthful
             representation is kept; `chooser` itself, and every selection,
             session and drop path, is unchanged. -->
        <DeviceRadar
          peers={visiblePeers}
          {selfName}
          selectedId={effectiveSelected}
          onSelect={selectFromRadar}
        />
      {/if}
      {#if selectedPeer}
        <!-- The route this send would take, stated only once there is a real
             recipient to state it about. Inside the same branch as the send
             card on purpose: `selectedPeer` is a live entry of the visible
             roster, so the empty and still-scanning states draw no rail at all.
             What it may and may not claim is documented in the component. -->
        <LanPathRail {selfName} peerName={selectedPeer.name} />
        <ul bind:this={peerCardList} class:solo class:dragging={dragActive && dropTarget(visiblePeers.length, dropBusy) === "pick"}>
          {@render peerCard(selectedPeer, solo)}
        </ul>
      {/if}
    {:else}
      <!-- No empty state here on purpose: `showsPeerRoster` has already decided
           this section only exists while the code's participant is present. -->
      <ul class:solo class:dragging={dragActive && dropTarget(visiblePeers.length, dropBusy) === "pick"}>
        {#each visiblePeers as p (p.id)}
          {@render peerCard(p, solo)}
        {/each}
      </ul>
    {/if}
    <!-- Sits with the message action it describes. Above the chooser it merely
         delayed the primary task; with no peer visible there is no such action,
         so it says nothing actionable at all. -->
    {#if visiblePeers.length > 0}
      <p class="ui-callout text-availability">
        <span class="text-availability-icon" aria-hidden="true"><Icon name="message" /></span>
        <span>{t.text.availabilityHint}</span>
      </p>
    {/if}
  </section>
  {/if}

  <!-- Deliberately inside transferSurface: LAN renders this snippet and so does
       CrossPage, so one placement makes the setting reachable from both kinds of
       session. Collapsed by default — it is an advanced option, and unfolding it
       is the moment to read what the comparison does and does not detect. -->
  <details class="ui-card verify-pref">
    <summary>{t.verify.title}</summary>
    <label class="verify-toggle">
      <input type="checkbox" checked={verifyOn} onchange={toggleVerify} />
      {t.verify.toggle}
    </label>
    <p class="verify-note">{t.verify.note}</p>
    <p class="verify-note">{t.verify.unaffected}</p>
  </details>
  <TransferSpeedPref />
{/snippet}

  {#if surfaceShown && dragActive && windowDropTarget !== "off"}
    <div class="dropzone" transition:fade={{ duration: 140 }}>
      <div class="dropzone-inner">
        {windowDropTarget === "send"
          ? t.dragSendOne(lanWorkspace ? nameOf(workspace.linkPeerId) : visiblePeers[0].name)
          : t.dragSendMany}
      </div>
    </div>
  {/if}

  <!-- The settings-style shell: a 216px sidebar (Nav, which becomes the rail on
       its own) and a 660px content track (1040px on the decision-width pages —
       `shellWide`). It wraps EVERY route — `shellRoute` — and is
       `display: contents` at every width below the breakpoint, so the narrow
       layout is unchanged.

       There is no toolbar row between them. It carried the destination's name
       and nothing else, which is what the selected sidebar row and the page's
       own <h1> each already carry — the note above `shellRoute`/`shellWide` in
       the script block records what it printed on each of the eleven routes.
       A status pill was never in it either: the connection state is
       the identity rail's first line and the account state is a control in the
       sidebar, so either one here would be the same fact said twice. -->
  <div class="appshell" class:shell={shellRoute} class:wide={shellWide}>
  <Nav />
  <!-- `inert` while the account dialog is open: the page behind a modal must not
       be reachable by pointer, keyboard or assistive technology. It is bound to
       the shared open state, so closing the dialog, Escape, the backdrop and a
       route change all clear it by the same path. Nav marks its own background
       halves; the account slot itself stays live so focus can return to it. -->
  <div class="appshell-main" inert={loginOpen() ? true : undefined}>
  <div class="appshell-col">

  {#if notice}
    <div class="toast" role="status" aria-live="polite">{notice}</div>
  {/if}

  {#if currentRoute() === "collect"}
    {#await routePage("collect") then { default: CollectionPage }}
      <CollectionPage />
    {/await}
  {:else if currentRoute() === "receive"}
    {#await routePage("receive") then { default: CollectionGuest }}
      <CollectionGuest />
    {/await}
  {:else if currentRoute() === "download"}
    {#await routePage("download") then { default: DownloadPage }}
      <DownloadPage id={downloadId(location.pathname)} />
    {/await}
  {:else if currentRoute() === "cross"}
    {#await routePage("cross") then { default: CrossPage }}
      <CrossPage
        beforeStartOver={storedReceiver.receiptsPending > 0
          ? () => confirmDialog(messages[lang()].storedRecv.leaveReceipts)
          : undefined}
        onDropInterrupted={() => flash(messages[lang()].workspace.dropChanged)} {roomCode} {linkDead} joining={!!roomCode && !joinedRoom} {showTransfer} {relayStatus} {transferSurface} />
    {/await}
  {:else if currentRoute() === "offline"}
    {#await routePage("offline") then { default: OfflinePage }}
      <OfflinePage />
    {/await}
  {:else if currentRoute() === "me"}
    {#await routePage("me") then { default: MePage }}
      <MePage />
    {/await}
  {:else if currentRoute() === "cli"}
    {#await routePage("cli") then { default: CliPage }}
      <CliPage />
    {/await}
  {:else if currentRoute() === "apps"}
    {#await routePage("apps") then { default: AppsPage }}
      <AppsPage />
    {/await}
  {:else if currentRoute() === "device-inbox"}
    {#await routePage("device-inbox") then { default: DeviceInboxPage }}
      <DeviceInboxPage />
    {/await}
  {:else if currentRoute() === "pricing"}
    {#await routePage("pricing") then { default: PricingPage }}
      <PricingPage />
    {/await}
  {:else if currentRoute() === "verify-email"}
    {#await routePage("verify-email") then { default: VerifyEmail }}
      <VerifyEmail />
    {/await}
  {:else if currentRoute() === "reset-password"}
    {#await routePage("reset-password") then { default: ResetPassword }}
      <ResetPassword />
    {/await}
  {:else if currentRoute() === "set-password"}
    {#await routePage("set-password") then { default: SetPassword }}
      <SetPassword />
    {/await}
  {:else if currentRoute() === "magic-link"}
    {#await routePage("magic-link") then { default: MagicLink }}
      <MagicLink />
    {/await}
  {:else if currentRoute() === "account-delete"}
    {#await routePage("account-delete") then { default: AccountDeleteConfirm }}
      <AccountDeleteConfirm />
    {/await}
  {:else if currentRoute() === "account-reactivate"}
    {#await routePage("account-reactivate") then { default: AccountReactivate }}
      <AccountReactivate />
    {/await}
  {:else}
    <!-- Wide LAN is an identity/task workspace. Keep the whole transferSurface in
         one task column: its chooser, requests, progress and message states are a
         single workflow, and Cross renders the same snippet with different chrome. -->
    <div class="lan-workspace" class:two-col={!unsupported}>
      <Hero {connState} {unsupported} {selfName} {selfIP} onRename={commitName} workspace={!unsupported} />

      <div class="lan-task">
        <!-- The LAN destination's one page heading, and the only <h1> on it.
             It sits here rather than inside the roster below because the roster
             is replaced whole by a unified workspace — a heading in there would
             leave the page with no h1 at all in exactly the state someone is
             using it hardest. It also survives the unsupported-browser branch,
             where the page still needs a title over its explanation.
             The roster section is named by this heading instead of repeating
             it: the page must say "Nearby devices" once. -->
        <h1 class="lan-title" id="lan-peers-title">{t.peersTitle}</h1>
        {#if unsupported}
          <div class="ui-callout ui-callout-danger banner">{t.unsupported}</div>
        {:else}
          {@render transferSurface()}

          <section class="ui-card history">
            <details>
              <summary id="history-title">{t.historyTitle}</summary>
              {#if history.length}
                <!-- Same scrollable box as the consent manifest, same reason. -->
                <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
                <ul class="filelist" tabindex="0" aria-labelledby="history-title">
                  {#each history as e (e.id)}
                    <li>
                      <span class="fname">{e.direction === "send" ? "↑" : "↓"} {e.name} · {e.peer}</span>
                      <span class="fsize">{formatSize(e.size)} · {historyWhen(e.at)}</span>
                    </li>
                  {/each}
                </ul>
                <button type="button" class="btn btn-ghost btn-sm history-clear" onclick={clearHistoryPanel}>{t.historyClear}</button>
              {:else}
                <p class="history-empty">{t.historyEmpty}</p>
              {/if}
              <label class="history-keep">
                <input type="checkbox" checked={historyKeep} onchange={toggleHistoryKeep} />
                {t.historyKeep}
              </label>
              {#if historyPreferenceFailed}
                <p role="alert">{lang()==="zh" ? "无法保存偏好。请检查浏览器存储权限和可用空间。" : "Could not save this preference. Check storage access and free space."}</p>
              {/if}
            </details>
          </section>
        {/if}
      </div>
    </div>

  {#if !unsupported}
    <!-- 折叠线以下的营销区块：懒加载，深链访客（/d/<id>、/me…）不必为首页长文案
         付下载成本。await 里不放占位骨架——它在首屏之外，加载期间什么都不显示比
         闪一块灰更安稳。 -->
    {#await routePage("home-sections") then { default: HomeSections }}
      <HomeSections maxFiles={MAX_FILES} />
    {/await}

    <footer>
      <nav class="legal" aria-label={t.nav.footerLegalLabel}>
        <a href={legalUrl("security", lang())}>{t.legal.security}</a>
        <a href={legalUrl("privacy", lang())}>{t.legal.privacy}</a>
        <a href={legalUrl("terms", lang())}>{t.legal.terms}</a>
        <a href="https://github.com/relayium/relayium" target="_blank" rel="noopener noreferrer">GitHub</a>
      </nav>
      <nav class="legal" aria-label={t.nav.footerGuidesLabel}>
        <a href={PRICING_PATH} onclick={(e) => { e.preventDefault(); navigate("pricing"); }}>{t.pricingPage.navLink}</a>
        <a href={pageUrl("guides", lang()) + "/"}>{t.learn.hub}</a>
        <a href={lang() === "zh" ? "/zh/transfer-modes/" : "/transfer-modes/"}>{lang() === "zh" ? "传输方式" : "Transfer modes"}</a>
        <a href={lang() === "zh" ? "/zh/about/" : "/about/"}>{lang() === "zh" ? "关于" : "About"}</a>
        <a href={legalUrl("support", lang())}>{t.legal.support}</a>
        <a href={pageUrl("releases", lang()) + "/"}>{t.legal.releases}</a>
      </nav>
      <span class="fineprint">{t.footer}</span>
    </footer>
  {/if}
  {/if}
  </div><!-- /.appshell-col -->
  </div><!-- /.appshell-main -->
  </div><!-- /.appshell -->
</main>

<!-- Global and route-independent on purpose: it sits outside <main>'s route
     branches, so a deploy that lands while the user is on /d/<id>, /me or the
     pricing page is just as visible as on the transfer page. It renders nothing
     until a genuinely newer service worker has installed (never on this
     device's first install). See app-update.svelte.ts for what it can and
     cannot reach — in particular, it cannot help a tab that is still executing
     an older build; it makes the NEXT deploy visible.

     `busy` is the workspace half of "a reload would destroy this": a live link,
     an in-flight transfer or an open message session. The notice folds in the
     queued outbox itself (a global store) and disables its refresh action for
     either. -->
<UpdateNotice {busy} />

<!-- Mounted here, not inside a route: the navigation guard can ask its question
     from any tab, and until this moved up it only rendered inside /me. A guard
     that opens a dialog nobody renders is worse than no guard — the promise
     never settles, so the navigation silently never happens. -->
<ConfirmModal />

{#if debugOn}
  <DebugPanel
    conn={workspace.conn}
    relayPool={relayPool}
    selectedRelayId={selectedRelayId}
    myRelayRtt={myRelayRtt}
    peerRelayRtt={peerRelayRtt}
    onclose={closeDebug}
  />
{/if}

<style>
  main {
    position: relative;
    width: 100%;
    max-width: 1280px;
    margin: 0 auto;
    padding: 0 20px 48px;
    box-sizing: border-box;
    text-align: start;
  }

  /* ── The shell ────────────────────────────────────────────────────────────
     Three wrappers that are `display: contents` until they are asked to be a
     layout. That is the whole compatibility story: below 1180px, and on the
     download route, the DOM renders with exactly the boxes it had before this
     batch — the wrappers generate none. */
  .appshell, .appshell-main, .appshell-col { display: contents; }

  /* Between a phone and the sidebar breakpoint there is no rail, but there is
     still more width than a line of text should use: at 1000px these four pages
     were setting 13px prose across ~960px. The column becomes a real box with a
     measure here, and takes the reference's 660px track only once the sidebar
     appears. Below 700px it stays `display: contents`, so the phone layout is
     exactly the one that shipped. */
  @media (min-width: 700px) {
    .appshell.shell .appshell-col {
      display: block;
      box-sizing: border-box;
      inline-size: 100%;
      max-inline-size: 760px;
      margin-inline: auto;
    }
    /* The decision-width pages keep the measure they were laid out for; the
       760px reading cap would fold four pricing tiers into a 2×2 at a width
       that fits them in a row. */
    .appshell.shell.wide .appshell-col { max-inline-size: calc(var(--shell-col-wide) + 44px); }
  }

  @media (min-width: 1180px) {
    .appshell.shell {
      display: grid;
      grid-template-columns: var(--shell-side-w) minmax(0, 1fr);
      align-items: start;
      /* Cancel <main>'s 20px gutter for the rail only, so the sidebar runs to
         the edge of the page frame the way a settings window's does. */
      margin-inline: -20px;
    }
    /* The content pane, and the box that finally carries --shell-content: the
       column wrapper inside it is `display: contents` and paints nothing, and
       `body` is the window frame at this width. */
    .appshell.shell .appshell-main {
      display: flex;
      flex-direction: column;
      min-inline-size: 0;
      min-block-size: 100svh;
      background: var(--shell-content);
    }
    /* The reading and operating track. The window may be any width; this is not
       — which is the single biggest difference between the reference and a page
       that merely stretches.

       The block-start padding is what the removed toolbar left behind. It was
       18px UNDER a 44px bar, so the <h1> started 62px below the top of the pane;
       left at 18px with no bar above it, the heading sits closer to the window's
       top edge than to the column's own side gutter, and that corner reads as a
       page that was cropped rather than one that starts. --space-5 (24px) is a
       hair over the 22px inline gutter, so the column is inset by about the same
       amount on both axes and the corner reads as ONE inset — which is the thing
       the bar's height used to supply, minus the band and minus the second copy
       of the page's name. Anything larger starts rebuilding the band as
       whitespace. */
    .appshell.shell .appshell-col {
      display: block;
      box-sizing: border-box;
      inline-size: 100%;
      max-inline-size: calc(var(--shell-col-w) + 44px);
      margin-inline: auto;
      padding: var(--space-5) 22px var(--space-8);
    }
    .appshell.shell.wide .appshell-col { max-inline-size: calc(var(--shell-col-wide) + 44px); }
  }

  /* The desktop LAN route is an application workspace once there is enough room
     for a proven-wide activity column. Cross also renders transferSurface, so every
     chooser override stays anchored below .lan-workspace to prevent style leakage. */
  @media (min-width: 1180px) {
    .lan-workspace {
      margin-block-start: var(--space-5);
    }
    .lan-workspace.two-col {
      display: grid;
      grid-template-columns: 340px minmax(0, 1fr);
      column-gap: var(--space-7);
      align-items: start;
    }
    .lan-task { min-width: 0; }
    /* The task column starts at the top of the grid, so its heading carries no
       separating margin here — the column gap already does that job. */
    .lan-workspace.two-col .lan-title { margin-block-start: 0; }
    .lan-workspace.two-col .peers { margin-top: 0; }
    .lan-workspace.two-col .empty {
      box-sizing: border-box;
      inline-size: 100%;
      max-inline-size: 640px;
    }
    /* Inside the shell the task column IS the 660px track, so the old 340px
       identity rail beside it would leave ~280px for the thing the page is for.
       The two-column workspace folds back into one: identity first, task under
       it, which is the order the reference uses and the order every narrower
       viewport already used. The class stays on the element — the unsupported
       branch still keys its single-column contract off its absence. */
    .appshell.shell .lan-workspace.two-col {
      display: block;
      margin-block-start: 0;
    }
    .appshell.shell .lan-workspace.two-col .lan-title { margin-block-start: var(--space-5); }
    .appshell.shell .lan-workspace.two-col .empty { max-inline-size: none; }
  }

  /* In-app section headings stay modest; marketing sections use the larger global --fs-h2. */
  h2 { font-size: var(--fs-h3); margin: 0 0 var(--space-3); }
  /* The LAN page title. Same size the roster heading it replaces had: the global
     h1 is the marketing display size, and an application workspace's title is a
     label for the column under it, not a masthead. It also carries the spacing
     the roster's own top margin used to provide, so the heading and the devices
     it names stay one block. */
  .lan-title {
    font-size: 20px; line-height: 1.15; letter-spacing: -0.4px;
    margin: var(--space-7) 0 var(--space-3);
  }

  /* Fixed overlay (not sticky-in-flow) so appearing/dismissing the toast doesn't
     shove the page content below it up and down. */
  .toast {
    position: fixed; top: 16px; left: 50%; transform: translateX(-50%); z-index: 30;
    margin: 0; padding: 10px 16px; max-width: calc(100vw - 32px);
    border-radius: 10px; font-size: 14px; text-align: center;
    color: var(--text-h); background: var(--accent-bg);
    border: 1px solid var(--accent-border); box-shadow: var(--shadow);
  }

  /* Sizing/placement only — the surface comes from .ui-callout.ui-callout-danger.
     It used to be accent-tinted, which made a hard "your browser can't do this"
     failure read like a promo strip. */
  .banner {
    margin-block-start: var(--space-5); padding: var(--space-4);
    border-radius: var(--radius-sm); text-align: center; font-size: var(--fs-sm);
  }

  /* The card surface, and its ok/bad state borders, are the shared .ui-card
     primitive now (app.css). What stays here is App-specific: the one-shot
     success pulse, and the accent treatment for a request that wants an answer. */
  .ui-card { margin-block-end: var(--space-4); }
  .ui-card.ok { animation: card-ok-pop .55s ease-out; }
  @keyframes card-ok-pop {
    0% { box-shadow: 0 0 0 0 rgba(46, 204, 113, .45); }
    100% { box-shadow: 0 0 0 7px rgba(46, 204, 113, 0); }
  }
  .ui-card.request { border-color: var(--accent-border); background: var(--accent-bg); }

  .req-head { font-size: 15px; margin-bottom: 10px; }
  .filelist { list-style: none; margin: 0 0 12px; padding: 0; max-height: 200px; overflow: auto; }
  .filelist li { display: flex; justify-content: space-between; gap: 12px; padding: 5px 0; border-bottom: 1px dashed var(--border); font-size: 14px; }
  .filelist li:last-child { border-bottom: none; }
  .fname { color: var(--text-h); word-break: break-all; }
  .fsize { color: var(--text); white-space: nowrap; }

  .history summary { cursor: pointer; font-weight: 600; color: var(--text-h); }
  .history .filelist { margin-top: 12px; }
  .history-empty { margin: 12px 0 0; font-size: 13.5px; color: var(--text); }
  .history-clear { margin-block-start: var(--space-1); }
  .history-keep {
    display: flex; align-items: center; gap: 8px;
    margin-block-start: 12px; font-size: 13px; color: var(--text); cursor: pointer;
  }
  .history-keep input { cursor: pointer; }

  /* Same visual weight as the history preference: both are per-device settings
     that live under the task column rather than competing with it. */
  .verify-pref { margin-block-start: var(--space-3); }
  .verify-pref summary { cursor: pointer; font-weight: 600; color: var(--text-h); }
  .verify-toggle {
    display: flex; align-items: center; gap: 8px;
    margin-block-start: 12px; font-size: 13px; color: var(--text); cursor: pointer;
  }
  .verify-toggle input { cursor: pointer; }
  .verify-note { margin: 8px 0 0; font-size: var(--fs-xs); line-height: 1.5; color: var(--text); }
  /* .sas itself is a shared primitive (app.css) — the verification box looks the
     same here and in the message panel. Only the stacking gap is local. */
  .sas { margin-block-end: 14px; }

  .xfer-head { display: flex; align-items: center; gap: 10px; }
  .xfer-head .label { color: var(--accent-fg); font-size: 14px; font-weight: 500; white-space: nowrap; }
  .xfer-head .count { color: var(--text); font-size: 13px; margin-inline-start: auto; word-break: break-all; text-align: end; }
  /* Close / Cancel share the .btn primitive; only their position and the
     cancel-specific hover colour are local. */
  .x { margin-inline-start: var(--space-2); flex: none; }
  .x.cancel:hover { color: var(--accent-fg); }
  .status { font-size: 13.5px; color: var(--text); margin-block: 8px 10px; }
  .xfer .quota-note { margin-block: var(--space-2) 0; }
  /* A translucent sheen sweeps across the filled portion so an in-flight transfer
     reads as actively moving, not stalled. The fill only renders while !done. */
  .meta { display: flex; justify-content: space-between; gap: 12px; margin-top: 6px; font-size: 12.5px; color: var(--text); }
  .meta-right { display: inline-flex; align-items: center; gap: 12px; }
  /* The connection-path badge (.path / .dot / .path-lan|p2p|relay) is shared with
     MessagePanel and lives in app.css — it used to exist only here, so the panel
     rendered the same markup with no dot at all. */
  @media (prefers-reduced-motion: reduce) {
    .ui-card.ok { animation: none; }
  }

  /* Exclude the old peer control from browser scroll anchoring: when an activity
     card is inserted above it, the explicit one-shot reveal below is the only
     source of scroll movement across Chrome/Firefox/Safari. */
  /* The heading above owns the separation from the identity rail now; what is
     left here is the gap that opens once activity cards sit between them. */
  .peers { margin-top: 0; overflow-anchor: none; }
  .peers.after-activity { margin-top: var(--space-4); }
  .activity-reveal-marker {
    block-size: 0;
    scroll-margin-block-start: calc(64px + var(--space-3));
    overflow-anchor: none;
  }
  /* A unified workspace deliberately gets NO extra rule here, and its markers
     carry no extra class. Its reveal does not go through scrollIntoView at all:
     scroll-margin is resolved from whatever the stylesheet says, and the trust
     header's height is not a constant a stylesheet can know — it depends on
     locale, on width, and on whether the link has produced its code yet. The
     reveal scrolls explicitly instead, measuring the header in the same block. */
  .activity-reveal-target {
    scroll-margin-block-start: calc(64px + var(--space-3));
    overflow-anchor: none;
  }
  .activity-announcement {
    position: absolute;
    inline-size: 1px;
    block-size: 1px;
    padding: 0;
    margin: -1px;
    overflow: hidden;
    clip: rect(0, 0, 0, 0);
    white-space: nowrap;
    border: 0;
  }
  /* 48px of separation is desktop rhythm; on a phone it is a third of the
     distance between the masthead and the send action. */
  @media (max-width: 700px) {
    .lan-title { margin-block-start: var(--space-5); }
  }
  /* Cross already lives in a .ui-stack; the homepage's Hero-to-task margin would
     otherwise add another 48px on top of that parent gap. */
  .peers.cross { margin-top: 0; }
  .peers h2 { font-size: 20px; }
  /* The send confirmation is accent because it wants a decision. The queued
     share now owns its file-detail layout inside PendingFiles. */
  .confirm-send {
    margin-block: 0 12px;
    display: flex; align-items: center; gap: 10px; flex-wrap: wrap;
  }
  .confirm-send span { flex: 1 1 auto; }
  /* Same shape as the confirmation it re-arms, one step quieter: it is a
     standing reminder that files are still waiting, not a decision being asked
     for right now. */
  .release-queued {
    margin-block: 0 12px;
    display: flex; align-items: center; gap: 10px; flex-wrap: wrap;
  }
  .release-queued span { flex: 1 1 auto; }
  .peers ul {
    list-style: none; padding: 0; margin: 0;
    display: grid; gap: 12px;
    grid-template-columns: minmax(0, 1fr);
    max-inline-size: 560px;
  }
  /* Cross is already constrained by its 720px page card and benefits from using
     the full 672px inner measure; LAN keeps the Batch-3 560px action measure. */
  .peers.cross ul { max-inline-size: none; }
  /* ONE ROW, not a callout. A single peer used to get a filled accent card with
     a centred 20px-padded identity block and the button on its own line under
     it — a second, louder copy of the action next to it, and the largest thing
     on the page for a list of one. It is now the reference's grouped row:
     identity and description at the start, the existing Open-workspace button
     at the end, wrapping onto its own line only when the row genuinely runs out
     of width. The accent fill is gone with it; `.solo` still exists and still
     drives nothing else. */
  .peer { display: flex; align-items: center; flex-wrap: wrap; gap: var(--space-2); }
  /* Border box on both halves: each takes `flex-basis: 100%` / `inline-size:
     100%` when the row wraps, and in the default content box that 100% excluded
     their own padding — the action half laid out 376px wide inside a 348px row
     and pushed the document to 397 at a 390px viewport. */
  .peer .pcard { flex: 1 1 200px; min-inline-size: 0; box-sizing: border-box; }
  .peers ul.solo .peer .pcard { justify-content: flex-start; }
  /* --control-border, not --border: the peer card is an interactive drop/pick
     target, so its dashed outline is a control boundary and has to clear 3:1. */
  .peer {
    position: relative;
    border: 1.5px dashed var(--control-border); border-radius: 14px;
    transition: border-color .15s, background .15s;
  }
  /* A peer this page cannot reach is painted as a STATEMENT, not as a target:
     the dashed rim is the drop affordance, and there is nothing to drop here.
     It keeps its own rim and no surface, so it can never be mistaken for the
     card beside it — the difference used to be an accent fill on the reachable
     one, which made a single peer the loudest thing on the page. */
  .peer.unreachable { border-style: solid; border-color: var(--border); background: none; }
  /* Hover-as-affordance, and therefore only for a card that HAS one. A terminal
     unsupported peer is excluded rather than merely unhandled: it used to light
     up on hover exactly like a reachable peer and carry `cursor: pointer`, so it
     advertised a click it could never answer. `.drag` needs no such exclusion —
     the dragover handler only sets it when the peer routes. */
  .peer:not(.disabled):not(.unreachable):hover, .peer:global(.drag) { border-color: var(--accent-border); background: var(--accent-bg); }
  .peer.disabled { opacity: .5; }
  .peer .pcard { display: flex; align-items: center; gap: 14px; padding: 14px 16px; cursor: pointer; }
  .peer.disabled .pcard { cursor: not-allowed; }
  /* `default`, not `not-allowed`. `not-allowed` is the cursor for a control that
     exists and is refusing; there is no control here at all, and the card is
     ordinary text plus a statement. It is listed after `.disabled` on purpose —
     a peer can be both unreachable and mid-intent, and "nothing to press" is the
     truer of the two answers. */
  .peer.unreachable .pcard { cursor: default; }
  .pavatar {
    flex: none; width: 40px; height: 40px; line-height: 40px; text-align: center;
    border-radius: 50%; color: #fff; font-weight: 600;
    background: var(--grad-action);
  }
  .ptext { display: flex; flex-direction: column; gap: 2px; min-width: 0; }
  .pname { color: var(--text-h); font-weight: 500; font-size: 15px; overflow-wrap: anywhere; }
  .pick { color: var(--text); font-size: 12px; line-height: 1.45; overflow-wrap: anywhere; }
  /* Files is the stable primary row. Capability-gated secondary actions share a
     row only when both have enough room for the longest localized labels; flex
     naturally fills the row when folder or text is absent. */
  /* The action sits at the END of the row. `flex: none` keeps it its own size
     until the row wraps, at which point the basis below gives it a full line —
     at 320px with a long localized label that is the honest layout, and it is
     reached by wrapping rather than by a width query. */
  .peer-actions {
    display: flex; flex-wrap: wrap; gap: 8px; flex: none;
    box-sizing: border-box;
    margin-block: 0; margin-inline: 0; padding-inline-end: 14px;
  }
  .peer-actions > .btn { min-block-size: 36px; }
  .peer-actions .btn { gap: 6px; }
  /* The terminal-unsupported statement. Full width and set in the body colour
     rather than an error red: this is a fact about the other device, not a
     failure the user caused or can retry. It is the card's whole remaining
     content, so it must read as information and never as a pressable thing. */
  .pa-unsupported {
    flex-basis: 100%; margin: 0; padding-inline-start: 14px; padding-block-end: 10px;
    font-size: 0.9375rem; line-height: 1.5; color: var(--text);
  }
  .pa-icon { flex: none; }
  .pa-label { min-inline-size: 0; overflow-wrap: anywhere; }
  /* The scoped desktop floor above is more specific than global .btn, so repeat
     the shared touch contract at the same local specificity. */
  @media (pointer: coarse) {
    .peer-actions > .btn { min-block-size: 44px; }
  }
  /* Below this the identity and its action stop fitting on one line together in
     the longer locale; the row wraps and the button takes a full-width line of
     its own rather than being squeezed under its own label. */
  @media (max-width: 480px) {
    .peer .pcard { flex-basis: 100%; }
    .peer-actions { inline-size: 100%; padding-inline: 14px 14px; padding-block-end: 12px; }
    .peer-actions > .btn { flex: 1 1 auto; }
  }

  .empty {
    display: flex; flex-direction: column; align-items: center; gap: var(--space-3);
    text-align: center;
    padding: 28px 20px; border: 1.5px dashed var(--border); border-radius: 14px;
    background: var(--surface-2);
  }
  .empty-lead { margin: 0; color: var(--text); font-size: 14px; max-width: 46ch; }
  /* The live half of the empty state: on screen only while a search is actually
     running, which is exactly when the sweep above it is drawn. */
  .empty-scan { margin: 0; color: var(--text); font-size: 12px; }
  .empty-cta {
    margin-top: var(--space-1);
    font-size: 12px; color: var(--accent-fg);
    text-decoration: underline 1px transparent; text-underline-offset: 3px;
  }
  .empty-cta:hover { text-decoration-color: currentColor; }
  /* Passive availability/privacy information → the neutral shared callout.
     The surface stays neutral because the sentence asks nothing of the user;
     only its small workflow glyph uses the accent. It now trails the peer card
     it describes, so its margin flipped sides. */
  .text-availability {
    display: flex; align-items: flex-start; gap: var(--space-2);
    margin-block: var(--space-3) 0;
  }
  .text-availability-icon { flex: none; color: var(--accent); margin-block-start: 1px; }

  /* Sits directly under the staged-file list it describes, so the promise and
     the files it is about are read together. */
  .staged-local { margin-block: 0 var(--space-3); font-size: var(--fs-xs); line-height: 1.5; }

  footer {
    margin-top: var(--space-6); padding-top: var(--space-5); border-top: 1px solid var(--border);
    display: flex; flex-direction: column; align-items: center; gap: 10px;
    font-size: 12.5px; color: var(--text); text-align: center;
  }
  footer .legal { display: flex; flex-wrap: wrap; gap: 16px; justify-content: center; }
  footer .legal a { color: var(--text-h); text-decoration: none; }
  footer .legal a:hover { color: var(--accent-fg); }
  footer .fineprint { max-width: 60ch; }

  .dropzone {
    position: fixed; inset: 0; z-index: 50;
    display: flex; align-items: center; justify-content: center;
    background: var(--accent-bg);
    pointer-events: none; /* never intercept device-card drops */
  }
  .dropzone-inner {
    padding: 22px 34px; border-radius: 16px;
    border: 2px dashed var(--accent); color: var(--text-h);
    background: var(--bg); box-shadow: var(--shadow);
    font-size: 18px; font-weight: 500;
    animation: dz-pop .28s cubic-bezier(.22, 1, .36, 1), dz-breathe 1.8s ease-in-out .28s infinite;
  }
  /* Pop in on grab, then a slow accent breathe so the target reads as "live". */
  @keyframes dz-pop {
    0% { opacity: 0; transform: scale(.9); }
    100% { opacity: 1; transform: scale(1); }
  }
  @keyframes dz-breathe {
    0%, 100% { box-shadow: var(--shadow), 0 0 0 0 color-mix(in srgb, var(--accent) 45%, transparent); }
    50% { box-shadow: var(--shadow), 0 0 0 6px color-mix(in srgb, var(--accent) 0%, transparent); }
  }
  @media (prefers-reduced-motion: reduce) { .dropzone-inner { animation: none; } }
  /* Every card lights up while a file is over the list — except one that will
     refuse the drop. The per-card `ondragover` already withholds `.drag` from an
     unreachable peer for exactly that reason ("an invitation taken back after
     the user has already acted on it"); this list-level rule re-granted the
     identical accent treatment to the same card, so the withholding above was
     invisible in the one state it was written for. */
  .peers ul.dragging .peer:not(.unreachable) { border-color: var(--accent-border); background: var(--accent-bg); }

  /* ── Shell presentation for the LAN destination ───────────────────────────
     Every rule below is anchored on `.appshell.shell`, so it reaches the four
     transfer destinations and nothing else. The compact type scale and the 11px
     radius arrive through the token overrides in app.css; what is left here is
     the shape the reference asks for and a stylesheet cannot infer: prose cards
     become grouped rows, and the two per-device preferences become disclosures
     that open in place instead of two headed panels stacked under the task. */

  /* The two per-device settings. Structurally they were already <details>; what
     changes is that the summary becomes a 40px settings row with a chevron, and
     the body reads as the row's expansion rather than as a second card. Their
     class attributes are untouched on purpose — workspace-orchestration.test.ts
     pins where in the template they sit, and where they sit has not moved. */
  .appshell.shell .verify-pref,
  .appshell.shell .history {
    padding: 0;
    overflow: clip;
    background: var(--surface);
  }
  .appshell.shell .verify-pref > summary,
  .appshell.shell .history summary {
    display: flex;
    align-items: center;
    gap: var(--space-2);
    min-block-size: var(--row-min-h);
    padding-block: var(--space-2);
    padding-inline: 14px;
    font-size: 13px;
    list-style: none;
    transition: background-color .12s ease;
  }
  .appshell.shell .verify-pref > summary::-webkit-details-marker,
  .appshell.shell .history summary::-webkit-details-marker { display: none; }
  .appshell.shell .verify-pref > summary::after,
  .appshell.shell .history summary::after {
    content: "";
    flex: none;
    margin-inline-start: auto;
    inline-size: 7px;
    block-size: 7px;
    /* Physical borders: a chevron that points down points down in every
       writing direction, and the logical pair would turn it sideways in RTL. */
    border-right: 2px solid var(--text);
    border-bottom: 2px solid var(--text);
    transform: rotate(45deg);
    transition: transform .15s ease;
  }
  .appshell.shell .verify-pref[open] > summary::after,
  .appshell.shell .history details[open] summary::after { transform: rotate(-135deg); }
  .appshell.shell .verify-pref > summary:hover,
  .appshell.shell .history summary:hover { background: var(--row-hover); }
  .appshell.shell .verify-pref > summary:focus-visible,
  .appshell.shell .history summary:focus-visible { outline-offset: -2px; }
  /* Everything after the summary is the expansion, so it carries the padding the
     card gave up — and a hairline, so an open disclosure reads as a row that
     grew rather than as an untitled block. */
  .appshell.shell .verify-pref > :not(summary),
  .appshell.shell .history details > :not(summary) {
    margin-inline: 14px;
  }
  .appshell.shell .verify-pref > summary + *,
  .appshell.shell .history details > summary + * {
    padding-block-start: var(--space-3);
    border-block-start: 1px solid var(--border);
  }
  .appshell.shell .verify-pref > :last-child,
  .appshell.shell .history details > :last-child { margin-block-end: var(--space-3); }
  @media (prefers-reduced-motion: reduce) {
    .appshell.shell .verify-pref > summary,
    .appshell.shell .history summary { transition: none; }
    .appshell.shell .verify-pref > summary::after,
    .appshell.shell .history summary::after { transition: none; }
  }

  /* The roster reads as one grouped surface. The dashed control boundary stays:
     it is the drop affordance, and it is on --control-border for the 3:1 floor a
     dashed rim still has to clear. What changes is that the card now has a
     surface under it, so a row of devices reads as a list rather than as cut-out
     outlines floating on the page background. */
  .appshell.shell .peer { background: var(--surface); }
  .appshell.shell .peer.unreachable { background: none; }
  .appshell.shell .peers ul { max-inline-size: none; }
  .appshell.shell .empty { background: var(--surface); border-radius: var(--radius-card); }
  /* The home page's own footer: quiet 11px metadata at the foot of the column,
     not a second section. */
  .appshell.shell footer { margin-top: var(--space-7); font-size: 11.5px; }

  /* ?debug=1 connection diagnostics — fixed, unobtrusive, monospace. */
</style>

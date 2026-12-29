// The bridge, and the entire attack surface between renderer and main.
//
// ## Why the channel names are literals here
//
// This file is the trust boundary, so it is written to be read: every capability
// the renderer gets is one line, and the list is short enough to audit at a
// glance. It deliberately does NOT import the shared contract — a sandboxed
// preload runs in a restricted CommonJS context, and more importantly a boundary
// that pulls its own definition from elsewhere is one where a change somewhere
// else silently widens what is exposed. `ipc.test.ts` asserts these
// literals match the contract, so drift is caught without the coupling.
//
// ## What is not here
//
// No `ipcRenderer`, no `require`, no `process`, no path, no filesystem, no
// generic `invoke(channel, ...)`. A generic forwarder would make every present
// and future channel reachable from any script the renderer runs, which is the
// whole property `contextIsolation` exists to give.

import { contextBridge, ipcRenderer } from "electron";

const invoke = (channel: string) => (payload?: unknown) => ipcRenderer.invoke(channel, payload);

/**
 * The one main-to-renderer event, subscribed by its literal name.
 *
 * ## Why this is a named subscription and not `on(channel, cb)`
 *
 * A generic forwarder would make every present and future main-to-renderer
 * message reachable from any script the renderer runs — the exact mirror of the
 * generic `invoke` this bridge already refuses, and it would arrive without
 * anybody reviewing what started being pushed. So the name is spelled here,
 * once, and `ipc.test.ts` asserts the set matches the contract.
 *
 * `ipcRenderer` and the Electron `event` object are both dropped: the callback
 * receives the payload and nothing else, so a renderer cannot reach `sender`
 * and turn a subscription into a channel of its own.
 *
 * Returns an unsubscribe. A room that closes must be able to stop listening —
 * without one, every reopened room would add a listener to the same emitter and
 * the old ones would keep receiving.
 */
const subscribe = (channel: string) => (cb: (payload: unknown) => void) => {
  const listener = (_event: unknown, payload: unknown) => cb(payload);
  ipcRenderer.on(channel, listener);
  return () => ipcRenderer.removeListener(channel, listener);
};

contextBridge.exposeInMainWorld("relayium", {
  appInfo: invoke("relayium:app-info"),
  /** Whether this build may still run. See `IPC_EVENTS.clientSupport`. */
  onClientSupport: subscribe("relayium:client-support-changed"),
  auth: {
    start: invoke("relayium:auth-start"),
    password: invoke("relayium:auth-password"),
    poll: invoke("relayium:auth-poll"),
    cancel: invoke("relayium:auth-cancel"),
    signOut: invoke("relayium:auth-sign-out"),
    state: invoke("relayium:auth-state"),
  },
  receive: {
    open: invoke("relayium:receive-open"),
    begin: invoke("relayium:receive-begin"),
    write: invoke("relayium:receive-write"),
    finish: invoke("relayium:receive-finish"),
    cancel: invoke("relayium:receive-cancel"),
    publish: invoke("relayium:receive-publish"),
    // Show the user where a finished receive saved to, named by the opaque
    // token that came with the receipt. No path crosses in either direction.
    reveal: invoke("relayium:receive-reveal"),
    onReceipt: subscribe("relayium:receive-receipt"),
  },
  // What the OS handed Relayium, and bounded reads of it. Main stages the
  // selection from `--send-files`; the page can only look at what is there and
  // put it down. No path crosses, in either direction.
  osEntry: {
    state: invoke("relayium:os-entry-state"),
    read: invoke("relayium:os-entry-read"),
    clear: invoke("relayium:os-entry-clear"),
    onState: subscribe("relayium:os-entry-state-changed"),
  },
  // The account authority moved. Carries no identity — a page learns THAT it
  // changed and re-reads what it may know.
  account: {
    onAuthority: subscribe("relayium:account-authority"),
  },
  // The pairing handoff. `copy` names an action and carries no text, so the
  // page cannot put a URL of its own on the clipboard through it.
  pairHandoff: {
    state: invoke("relayium:pair-handoff-state"),
    invalidate: invoke("relayium:pair-handoff-invalidate"),
    copy: invoke("relayium:pair-handoff-copy"),
    onState: subscribe("relayium:pair-handoff-state-changed"),
  },
  // A received file, dragged out or shown in Explorer. The page holds a token;
  // the path stays in main.
  receivedDrag: {
    act: invoke("relayium:received-act"),
    onItems: subscribe("relayium:received-items"),
  },
  signaling: {
    open: invoke("relayium:signaling-open"),
    send: invoke("relayium:signaling-send"),
    close: invoke("relayium:signaling-close"),
    subscribe: subscribe("relayium:signaling-event"),
  },
  ice: {
    config: invoke("relayium:ice-config"),
  },
  pair: {
    create: invoke("relayium:pair-create"),
  },
  prefs: {
    read: invoke("relayium:prefs-read"),
    write: invoke("relayium:prefs-write"),
  },
  // The resident surface: main can ask the page to navigate, pause Nearby, stop
  // for a quit, or take a pairing code, and the page answers the question it was
  // asked. Three names, spelled here like the rest.
  resident: {
    onCommand: subscribe("relayium:resident-command"),
    ack: invoke("relayium:resident-ack"),
    snapshot: invoke("relayium:resident-snapshot"),
    notify: invoke("relayium:resident-notify"),
  },
  // Stored receive. `start` carries the pasted link, which is the one payload
  // in this bridge that contains a key — see the contract's note on it.
  stored: {
    receive: invoke("relayium:stored-receive-start"),
    cancel: invoke("relayium:stored-receive-cancel"),
    result: invoke("relayium:stored-receive-result"),
    inventory: invoke("relayium:stored-inventory"),
    retryCleanup: invoke("relayium:stored-cleanup-retry"),
    onProgress: subscribe("relayium:stored-progress"),
    onOutcome: subscribe("relayium:stored-outcome"),
  },
  // Stored send. `start` answers with this job's content key — the one secret
  // that travels main→renderer, because the renderer is what encrypts. `feed`
  // carries ciphertext the other way; neither ever carries a path.
  send: {
    start: invoke("relayium:stored-send-start"),
    feed: invoke("relayium:stored-send-feed"),
    end: invoke("relayium:stored-send-end"),
    cancel: invoke("relayium:stored-send-cancel"),
    history: invoke("relayium:stored-send-history"),
    recovery: invoke("relayium:stored-send-recovery"),
    resume: invoke("relayium:stored-send-resume"),
    discardRecovery: invoke("relayium:stored-send-discard-recovery"),
    link: invoke("relayium:stored-send-link"),
    remove: invoke("relayium:stored-send-delete"),
    reconcile: invoke("relayium:stored-send-reconcile"),
    copyLink: invoke("relayium:stored-send-copy-link"),
    onProgress: subscribe("relayium:stored-send-progress"),
    onOutcome: subscribe("relayium:stored-send-outcome"),
    onAccount: subscribe("relayium:stored-send-account"),
  },
  loginItem: {
    read: invoke("relayium:login-item-read"),
    write: invoke("relayium:login-item-write"),
  },
  // The Device Inbox. Every name here takes an id or nothing at all: there is
  // no path, no token and no key on this surface, and `enable` opens a NATIVE
  // folder dialog in main rather than accepting a destination from here.
  inbox: {
    markRead: invoke("relayium:inbox-mark-read"),
    state: invoke("relayium:inbox-state"),
    enable: invoke("relayium:inbox-enable"),
    disable: invoke("relayium:inbox-disable"),
    chooseFolder: invoke("relayium:inbox-choose-folder"),
    pending: invoke("relayium:inbox-pending"),
    accept: invoke("relayium:inbox-accept"),
    reject: invoke("relayium:inbox-reject"),
    messages: invoke("relayium:inbox-messages"),
    open: invoke("relayium:inbox-open-message"),
    copy: invoke("relayium:inbox-copy-message"),
    remove: invoke("relayium:inbox-delete-message"),
    rename: invoke("relayium:inbox-rename"),
    wake: invoke("relayium:inbox-wake"),
    visible: invoke("relayium:inbox-visible"),
    release: invoke("relayium:inbox-release-retained"),
    setPolicy: invoke("relayium:inbox-set-policy"),
    reveal: invoke("relayium:inbox-reveal-folder"),
    receipts: invoke("relayium:inbox-receipts"),
    history: invoke("relayium:inbox-history"),
    forget: invoke("relayium:inbox-forget-delivery"),
    onState: subscribe("relayium:inbox-state-changed"),
  },
  // The account screen. Reads, two device mutations, and ONE outbound journey
  // named by a closed token — main owns the address, because a channel that
  // took a URL from a page would be script-triggered navigation carrying the
  // user's real session. No bearer, no origin, no IP and no key crosses here.
  accountSummary: {
    state: invoke("relayium:account-summary-state"),
    refresh: invoke("relayium:account-summary-refresh"),
    rename: invoke("relayium:account-device-rename"),
    revoke: invoke("relayium:account-device-revoke"),
    resendVerification: invoke("relayium:account-resend-verification"),
    manage: invoke("relayium:account-manage"),
    receive: invoke("relayium:collection-receive"),
    onState: subscribe("relayium:account-summary"),
  },
  help: {
    // A screen name, never an address. Main owns the slug table.
    openGuide: invoke("relayium:help-open-guide"),
  },
  // Updates. Four names, none of which carries an address, a key or a version
  // the page chose. `notes` names a DESTINATION with a closed token and main
  // resolves it from the signed manifest; a build with no pinned key answers
  // `disabled` to `state` and offers nothing, which is the truth about this
  // build rather than a placeholder.
  update: {
    state: invoke("relayium:update-state"),
    act: invoke("relayium:update-act"),
    residue: invoke("relayium:update-residue"),
    openExternal: invoke("relayium:update-notes"),
    onState: subscribe("relayium:update-summary"),
  },
  // Device Inbox SEND. `start` answers with this delivery's content key — the
  // one secret that travels main→renderer here, because the renderer is what
  // encrypts. `feed` carries ciphertext the other way. A target is named by
  // central's device id; no key, no name and no path crosses either way.
  inboxSend: {
    cancelDelivery: invoke("relayium:inbox-cancel-delivery"),
    discardRecovery: invoke("relayium:inbox-send-discard-recovery"),
    refreshTracked: invoke("relayium:inbox-send-refresh-tracked"),
    recovery: invoke("relayium:inbox-send-recovery"),
    resume: invoke("relayium:inbox-send-resume"),
    history: invoke("relayium:inbox-sent-history"),
    open: invoke("relayium:inbox-sent-open"),
    copy: invoke("relayium:inbox-sent-copy"),
    forget: invoke("relayium:inbox-sent-forget"),
    targets: invoke("relayium:inbox-send-targets"),
    start: invoke("relayium:inbox-send-start"),
    feed: invoke("relayium:inbox-send-feed"),
    end: invoke("relayium:inbox-send-end"),
    cancel: invoke("relayium:inbox-send-cancel"),
    converge: invoke("relayium:inbox-send-converge"),
    onProgress: subscribe("relayium:inbox-send-progress"),
    onOutcome: subscribe("relayium:inbox-send-outcome"),
  },
});

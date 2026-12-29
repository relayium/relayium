// Shared "files waiting for a peer" queue. Three producers fill it: the OS share
// sheet (share-target), the pick-files-then-pair flow, and staging inside a code
// room that is still waiting for the other device (CodePairing). App's auto-send
// effect drains it the moment exactly one peer is reachable, so the sender never
// has to re-pick after the connection comes up.

import { MAX_FILES } from "./manifest";
import type { PickedFile } from "./drag";

/**
 * Where one queued file's bytes are.
 *
 * `staged` — on this device only, to be sent over the live link when a peer
 * arrives. Every entry starts here, and this is the only state that existed
 * before pre-upload.
 * `uploading` — ciphertext is going up against the pairing code right now.
 * `uploaded` — the server holds the ciphertext; the receiver will fetch it and
 * be given the key over the end-to-end channel.
 *
 * There is deliberately no `failed`: a pre-upload that fails goes back to
 * `staged`, because the live link is the answer to "the upload did not work",
 * and an entry parked in a terminal failure state is a file the user watched
 * disappear from both transports.
 */
export type OutboxUploadState = "staged" | "uploading" | "uploaded";

/** What the receiver needs to fetch one pre-uploaded file: the stored object's
 *  id, and the key the server has never seen. Delivered over the peers' own
 *  encrypted channel (docs/protocol/relayium-pair-room-v1.md §4), never over
 *  signaling and never to the server. */
export interface StoredRef {
  id: string;
  /** base64url, no padding — the stored-wire key encoding. */
  key: string;
}

interface Entry {
  state: OutboxUploadState;
  /** Set exactly when state === "uploaded". */
  ref?: StoredRef;
  /** This entry's stable handle — see outboxToken. */
  token: string;
}

/** Source of entry handles. Monotonic for the life of the page and never reset,
 *  so a handle taken before a clear can never name an entry queued after it. */
let nextToken = 1;

let files = $state<PickedFile[]>([]);
/**
 * Per-entry upload state, index-aligned with `files`.
 *
 * A parallel array rather than a field on PickedFile: PickedFile is what the
 * drag/share/picker layers produce and what PendingFiles renders, and threading
 * a transport concern through all of them would put upload state in three more
 * places that can disagree. Every mutator below moves both arrays together, so
 * the alignment is a local invariant of this file.
 */
let states = $state<Entry[]>([]);

/** Reactive read of the queued files ([] when none). */
export function outbox(): PickedFile[] {
  return files;
}

/** This entry's transport state; `staged` for any index that has none. */
export function outboxState(index: number): OutboxUploadState {
  return states[index]?.state ?? "staged";
}

/**
 * Settled uploads in queue order. A later upload may finish first, but
 * handing it over before its predecessor would reverse their delivery.
 *
 * This is the input to the key-handoff message: the sender sends exactly these
 * on every (re)established link, and the receiver dedupes by id
 * (preupload-handoff.ts).
 */
export function uploadedRefs(): StoredRef[] {
  const out: StoredRef[] = [];
  for (const e of states) {
    if (e?.state === "uploading") break;
    if (e?.state === "uploaded" && e.ref) out.push(e.ref);
  }
  return out;
}

/**
 * A primitive that changes exactly when the handoff SET changes.
 *
 * `uploadedRefs()` allocates a fresh array every call, so a `$derived` over it
 * is never equal to its previous value and every reader re-runs on every
 * unrelated state transition — a file being picked, an upload starting, an entry
 * being removed. The reader here re-sends the WHOLE set, so that is O(N) frames
 * for an N-file batch and O(N²) over the batch, each one a seal and a
 * DataChannel send, to tell the peer things it already knows.
 *
 * A string of the ids compares by value, so a `$derived` over it settles and the
 * re-send happens once per genuinely new object. Ids only: the key never has to
 * be in a comparison value, and an id is already what the receiver dedupes on.
 * The separator cannot appear in an id (the wire rule is `[A-Za-z0-9_-]`), so
 * two different sets cannot collide on one fingerprint.
 */
export function uploadedFingerprint(): string {
  let fp = "";
  for (const ref of uploadedRefs()) fp += `${ref.id},`;
  return fp;
}

/**
 * How many entries are finished ciphertext on the server right now.
 *
 * The question "does this batch have anything a key handoff could carry?", asked
 * by the send gate before it knows WHO joined. A batch with none of these is a
 * batch pre-upload never touched — every LAN queue, and every code room before
 * the first finalize — and the gate must behave for it exactly as it did before
 * pre-upload existed. A batch with some of them is one whose lane cannot be
 * chosen until the joiner's capability is settled (handoff-lane.svelte.ts).
 *
 * Reads `states`, so it re-runs on the transition that creates one
 * (`markUploaded`) and on the ones that end it (`releaseUploaded`, a removal).
 */
export function uploadedCount(): number {
  let n = 0;
  for (const e of states) if (e?.state === "uploaded" && e.ref) n++;
  return n;
}

/**
 * How many entries the LIVE LINK is still responsible for.
 *
 * The number every "is there anything to send?" decision must read, and the
 * reason it exists rather than `outbox().length`:
 *
 *   - a queue whose only entry is uploading is NOT an empty queue, but it has
 *     nothing for the live link, and draining it would hand the peer a batch
 *     with no files in it;
 *   - `failUpload` and `markUploaded` change only `states`, never `files`, so a
 *     reader that touches `outbox()` alone never re-runs when an in-flight
 *     upload gives up. That is the difference between a released file and one
 *     stranded in neither lane — see releaseUploaded below for the other half.
 *
 * Reading both arrays is therefore deliberate: it is what makes this reactive to
 * a state change that leaves the file list untouched.
 */
export function stagedCount(): number {
  return liveLinkCount(true);
}

/** The entries `takeOutbox()` would return, without taking them. What a control
 *  that describes the batch it is about to release has to count and total, so
 *  the sentence and the send cannot disagree about which files they mean. */
export function stagedFiles(): PickedFile[] {
  return liveLinkFiles(true);
}

/**
 * What the live link owes ONE peer — the question every send gate must ask.
 *
 * `peerTakesKeys` is whether that peer announced `preupload/1`. It is the whole
 * difference, and getting it wrong in either direction loses files:
 *
 *  - **true** (a current Web peer): only `staged` counts. An `uploaded` entry is
 *    the handoff's job, and draining it here would send one transfer twice.
 *  - **false** (an older Web build, a native client, the CLI): `uploaded` counts
 *    too. Those objects can never be handed over — kind 12 is a hard error for a
 *    peer that does not know it — so if this lane does not take them, nothing
 *    ever will. `releaseUploaded()` is what actually moves them; this is what
 *    makes the gate in front of it OPEN.
 *
 * That last point is the bug this shape exists to prevent. Every send decision
 * used to read `stagedCount()`, which is 0 for a batch that finished uploading
 * before anyone joined — so the drain that performs the fallback was never
 * reached, and the whole batch reached an old peer as silence. The gate has to
 * be the peer-specific question, not the peer-independent one.
 *
 * `uploading` is in NEITHER answer, deliberately: its bytes are moving, the
 * protocol lets an upload that was in flight when the peer joined finish, and
 * counting it would open a gate onto a batch with no files in it.
 *
 * Reads both arrays, so it re-runs on a state transition that leaves the file
 * list untouched — see the note on takeOutbox and releaseUploaded.
 */
export function liveLinkCount(peerTakesKeys: boolean): number {
  let n = 0;
  for (let i = 0; i < files.length; i++) if (livesOnLink(i, peerTakesKeys)) n++;
  return n;
}

/** The files behind `liveLinkCount`, in queue order. What a control that
 *  describes the batch it is about to release has to count and total. */
export function liveLinkFiles(peerTakesKeys: boolean): PickedFile[] {
  return files.filter((_, i) => livesOnLink(i, peerTakesKeys));
}

function livesOnLink(index: number, peerTakesKeys: boolean): boolean {
  const state = outboxState(index);
  return state === "staged" || (!peerTakesKeys && state === "uploaded");
}

/**
 * Return every already-uploaded entry to the live-link lane.
 *
 * The answer to a peer that cannot be handed keys: an old Web build, a native
 * client or the CLI, none of which announce `preupload/1`. Pre-upload happens
 * BEFORE anyone joins, so the sender cannot know who will — and when the joiner
 * turns out not to speak the handoff, the objects it uploaded are unreachable
 * ciphertext. Left `uploaded` they would be drained by neither lane: the file
 * the user staged simply never arrives.
 *
 * The stored object is deliberately NOT deleted here: asking the server to drop
 * it would be a second failure path on the way out of the first. No clock
 * reclaims it either — the peer has JOINED, and a joined room has no deadline
 * and no fallback expiry — so an object no completion ever names is held until
 * the account releases that room by hand or the account is deleted. The bytes
 * are spent either way — the transfer is not.
 *
 * Returns how many entries moved, so a caller can tell "nothing to do" from
 * "the batch just changed lanes" without re-deriving it.
 */
export function releaseUploaded(): number {
  let moved = 0;
  const next = states.map((e) => {
    if (e?.state !== "uploaded") return e;
    moved++;
    return { state: "staged" as const, token: e.token };
  });
  // Only when something actually moved. An unconditional reassignment would
  // publish a new array on every call, and the caller is an effect that reads
  // this store — which is how an idempotent "nothing to do" becomes a loop.
  if (moved) states = next;
  return moved;
}

/** Mark the entry at `index` as being uploaded right now. Out of range, or an
 *  entry already past staging, changes nothing. */
export function markUploading(index: number): void {
  if (outboxState(index) !== "staged" || index >= files.length) return;
  // The handle rides through every transition: it is what the uploader resolves
  // against, so a state change that minted a new one would strand the upload.
  states = states.map((e, i) => (i === index ? { state: "uploading", token: e.token } : e));
}

/** Record that the entry at `index` is on the server under `ref`. Only an entry
 *  that is actually uploading can complete: a stale callback from a cancelled or
 *  removed upload must not resurrect one. */
export function markUploaded(index: number, ref: StoredRef): void {
  if (outboxState(index) !== "uploading") return;
  states = states.map((e, i) => (i === index ? { state: "uploaded", ref, token: e.token } : e));
}

/** Return a failed upload to the live-link path. Idempotent. */
export function failUpload(index: number): void {
  if (outboxState(index) !== "uploading") return;
  states = states.map((e, i) => (i === index ? { state: "staged", token: e.token } : e));
}

/**
 * A stable handle to the entry at `index`, or "" for an index that has none.
 *
 * An index answers "where is this file now", and that is not the question a
 * pre-upload asks. An upload runs for minutes while the user goes on adding and
 * removing files, so the index it started from can name a different file — or no
 * file — by the time it finishes. Marking a completion by that index files one
 * file's stored key under another file's row, or silently strands the entry that
 * moved. Take a handle before starting, resolve it again at every state change.
 */
export function outboxToken(index: number): string {
  if (index < 0 || index >= states.length) return "";
  return states[index].token;
}

/** Where the entry with this handle is now, or -1 if it is gone (removed,
 *  replaced or cleared). "Gone" is a real answer and the caller must act on it:
 *  the alternative — falling back to the original index — is exactly the
 *  wrong-row write this exists to prevent. */
export function outboxIndexOf(token: string): number {
  if (!token) return -1;
  return states.findIndex((e) => e.token === token);
}

/** A fresh `staged` entry per file. */
const stagedFor = (list: readonly unknown[]): Entry[] =>
  list.map(() => ({ state: "staged" as const, token: `e${nextToken++}` }));

/** Replace the queue (a fresh pick supersedes any stale leftovers).
 *
 *  Deliberately still a REPLACE, next to addToOutbox below. The two producers
 *  that call it — the share sheet and the files-first pick — each mean "this
 *  batch is what I am sending", so a leftover from an abandoned attempt must not
 *  ride along. Staging inside a room means the opposite and appends. */
export function setOutbox(next: PickedFile[]): void {
  files = next;
  states = stagedFor(next);
}

/** Identity of a picked file for dedupe purposes.
 *
 *  Reference equality is useless here: picking the same file twice hands us two
 *  distinct File objects. Relative path+size+lastModified is what the browser gives us
 *  without reading the bytes, and re-picking one file is the case worth
 *  catching — not two genuinely different files that collide on all three. */
const identity = (p: PickedFile): string =>
  `${p.path ?? p.file.name}:${p.file.size}:${p.file.lastModified}`;

/** Append to the queue, skipping anything already queued.
 *
 *  This is what staging in a waiting code room uses: each pick adds to the batch
 *  rather than discarding what is already there, so "drag in a few files, then a
 *  few more" behaves the way it looks. Dedupe covers both directions — against
 *  what is already queued, and within a single call. */
export function addToOutbox(next: PickedFile[]): boolean {
  const seen = new Set(files.map(identity));
  const fresh: PickedFile[] = [];
  for (const p of next) {
    const key = identity(p);
    if (seen.has(key)) continue;
    if (files.length + fresh.length >= MAX_FILES) return false;
    seen.add(key);
    fresh.push(p);
  }
  if (fresh.length) {
    files = [...files, ...fresh];
    states = [...states, ...stagedFor(fresh)];
  }
  return true;
}

/** Drop one staged file by position; an out-of-range index changes nothing.
 *
 *  Staging is only honest if it is reversible: a queue you can add to but not
 *  correct turns one misdrag into "start over and re-pick everything". */
export function removeFromOutbox(index: number): void {
  if (index < 0 || index >= files.length) return;
  files = [...files.slice(0, index), ...files.slice(index + 1)];
  states = [...states.slice(0, index), ...states.slice(index + 1)];
}

/**
 * Drain the entries the LIVE LINK is responsible for: returns the staged files
 * and removes exactly those, leaving anything uploading or uploaded in place.
 *
 * This is the seam between the two transports, and the whole reason per-entry
 * state exists. App's auto-send effect drains this the moment a peer is
 * reachable; if it drained everything, a file that was already pre-uploaded
 * would ALSO go over the link — one transfer sent twice and billed twice, with
 * the receiver writing the same file from two sources.
 *
 * Still atomic for its own population, so two racing consumers cannot both take
 * the same staged file. With nothing uploaded (every entry staged, which is
 * every queue until a pre-upload starts) this is exactly the drain-everything it
 * has always been.
 */
export function takeOutbox(): PickedFile[] {
  const drained: PickedFile[] = [];
  const keptFiles: PickedFile[] = [];
  const keptStates: Entry[] = [];
  files.forEach((p, i) => {
    if (outboxState(i) === "staged") {
      drained.push(p);
      return;
    }
    keptFiles.push(p);
    keptStates.push(states[i]);
  });
  files = keptFiles;
  states = keptStates;
  return drained;
}

export function clearOutbox(): void {
  files = [];
  states = [];
}

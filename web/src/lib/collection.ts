import { type PickedFile } from "./drag";
import type { SavedShare, CollectionSpool } from "./upload-recovery";
import { guestBindings, guestCheckpoint, tokenHash, vault } from "./collection-keys";
import { shareSelection } from "./share-selection";
import { sealContentKey } from "./device-seal";
import { INBOX_KEY_ALGORITHM } from "./device-inbox";
import { decodeKey, encodeKey, importStoreKey, decryptManifest, FRAME_OVERHEAD, STORE_CHUNK_SIZE, type StoredManifest } from "./store-crypto";
import { uploadCollection, UploadError, type UploadProgress } from "./stored-file";
import { pickSaveTarget, zipTarget, type FileSink, type SaveTarget } from "./filesink";
import { storedSaveSpecs, storedTotalBytes, writeStoredObject } from "./stored-download";
import {rememberContent} from "./collection-library";
import type { Recovery } from "./collection-cache";
import { blockSize, readSelected, readSmallRun } from "./collection-slice";
import { safeSegments } from "./zip";

export interface Policy {
  enabled: boolean; links: number; files: number; bytes: number; hours: number; submissions: number;
  createsDay: number; bytesDay: number; submissionsDay: number; concurrent: number;
}
export type Mark = "unread" | "read" | "saved" | "done";
export interface CollectionForm {start?:number; fields?:string[]; extensions?:string[]; thanks?:string}
export interface Link {
  accountManaged?: boolean;
  personal?: boolean;
  aliasEmail?: string;
  form?:CollectionForm;
  controls?: {recent?:number; opens:number; starts:number; finishes:number; failures:number; lastDenial:number; frozen:number; rate:number; changes:number};
  revision?: number; created?: number;
  copied?: boolean; invitationHash: string; pending: number;
  id: string; publicKey: string; title: string; description: string; fixed: boolean; protected: boolean;
  pinUntil: number; pinBox?: string; state: string; tier: string; expires: number;
  files: number; bytes: number; submissions: number; usedCount: number; usedFiles: number; usedBytes: number;
}
export interface Receipt {
  status?: Mark; reference?: string;
  link: string; sealed: string; files: number; plain: number; wire: number;
  committed: number; fileId: string; fileExpires: number;
}
export interface CollectionStyle { brand: string; welcome: string; theme: string }
export interface Profile extends CollectionStyle {
  syncId: string; copies: number; email: boolean; mailAvailable: boolean;
}
export interface Daily { day: number; batches: number; files: number; bytes: number }
export interface Dashboard {
  collectionAgreement?: string;
  collectionEnabled?: boolean;
  accountAccess?: boolean;
  mailbox?: import("./collection-mailbox").Mailbox;
  fixedCodeAvailable?: boolean;
  overview?:{pending:number;soon:number}; slices?:boolean;
  next?: string; total?: number; version?: number; profile?: Profile;
  day: { count: number; bytes: number; pending: number; next: number; creates: number; nextCreate: number };
  owner: string; tier: string; policy: Policy; links: Link[]; entries: Receipt[];
}
export interface Invite {
  accountManaged?: boolean;
  form?:CollectionForm; remainingCount?:number;
  style?: CollectionStyle;
  publicKey: string; title: string; description: string; files: number; remaining: number; maxWire?: number; expires: number;
}
export interface Review { slices?:boolean; receipt: Receipt; manifest: StoredManifest; key: CryptoKey }
export function size(n: number) {
  if (n < 1000) return n + " B";
  const unit = n >= 1e9 ? 1e9 : n >= 1e6 ? 1e6 : 1e3;
  return Number((n / unit).toFixed(2)) + (unit === 1e9 ? " GB" : unit === 1e6 ? " MB" : " KB");
}

const hex = (a: Uint8Array) => Array.from(a, b => b.toString(16).padStart(2, "0")).join("");
const random = () => hex(crypto.getRandomValues(new Uint8Array(32)));
async function sodium() {
  const { default: s } = await import("libsodium-wrappers");
  await s.ready;
  return s;
}

export class CollectionLimit extends UploadError {
  constructor(readonly reason: "busy" | "full" | "frozen" | "scheduled",readonly start?:number) { super(429); }
}

async function api<T>(path: string, method = "GET", body?: unknown, signal?: AbortSignal): Promise<T> {
  const guest = path.startsWith("/api/collect/");
  const r = await fetch(path, {
    method, signal, credentials: guest ? "omit" : "same-origin", cache: "no-store", redirect: "error",
    headers: body ? { "Content-Type": "application/json" } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  if (guest && r.status === 429) {
    const details=await r.json().catch(()=>null);
    const reason=details?.reason;
    if(reason==="scheduled")throw new CollectionLimit(reason, details.start);
    if (reason === "busy" || reason === "full" || reason === "frozen") throw new CollectionLimit(reason);
  }
  if (!r.ok) throw new UploadError(r.status);
  return r.status === 204 ? undefined as T : r.json();
}

function id(value: string) {
  if (!/^[a-f0-9]{32}$/.test(value)) throw new Error("Invalid identifier");
  return value;
}
export async function dashboard(tag = "", signal?: AbortSignal, query?: URLSearchParams) {
  const r = await fetch("/api/collections" + (query ? "?" + query : ""), {
    credentials: "same-origin", redirect: "error", cache: "no-store", signal,
    headers: tag ? { "If-None-Match": tag } : {},
  });
  if (tag && r.status === 304) return;
  if (!r.ok) throw new UploadError(r.status);
  const data = await r.json() as Dashboard;
  if (data.accountAccess) groupActiveLinks(data);
  return { data, tag: r.headers.get("ETag") ?? "" };
}
export const editLink = (link: Link, changes: {
    title:string; description:string; rate:number; password?:string; expires?:number; freezeMinutes?:number; form?:CollectionForm;
  }) => api<void>("/api/collections/"+id(link.id)+"/settings","PUT",{...changes,revision:link.revision});
export class PartialMarkError extends Error {
  constructor(readonly confirmed: number, readonly total: number, cause: unknown) {
    super("Some batches were already marked", { cause });
  }
}
export async function markReceipts(entries:Receipt[],status:Mark|"seen",signal?:AbortSignal) {
  for (let i=0;i<entries.length;i+=100) {
    try {
      await api<void>("/api/collections/marks","PUT",{files:entries.slice(i,i+100).map(e=>id(e.fileId)),status},signal);
    } catch (error) {
      if (!i || signal?.aborted) throw error;
      throw new PartialMarkError(i, entries.length, error);
    }
  }
}
export const collectionHistory = () => api<Daily[]>("/api/collections/history");
export const saveProfile = (owner: string, input: CollectionStyle | {email: boolean}) =>
  api<void>("/api/collections/profile", "PUT", { owner, ...input });
export const modify = (link: Link, action: "pause" | "resume" | "close" | "weekly" | "reset" | "upgrade") =>
  api<void>("/api/collections/" + id(link.id) + "/" + action, "POST");
export const updateLimits = (link: Link, files:number, submissions:number, bytes:number) =>
  api<void>("/api/collections/" + id(link.id) + "/limits","POST",{files,submissions,bytes});

export async function watchSubmissions(version: number, signal: AbortSignal) {
  const r = await fetch("/api/collections/changes?since="+version, {
    redirect:"error", credentials:"same-origin", cache:"no-store", signal:AbortSignal.any([signal,AbortSignal.timeout(55000)])
  });
  if (r.status !== 200 && r.status !== 204) throw new UploadError(r.status);
  return r.status === 200;
}

export const discard = (entry: Receipt) => api("/api/collections/files/" + id(entry.fileId), "DELETE");

export const accountNotice = "collection-account-v1";
export const localNotice = "collection-local-v1";
export function acceptCollectionAgreement(owner: string, notice: string) {
  if (notice !== accountNotice && notice !== localNotice) throw new Error("Unsupported agreement");
  return api<void>("/api/collections/agreement", "PUT", {owner, notice, accepted: true});
}
interface AccountKey { owner: string; notice: string; privateKey: string; token: string }

// Restrict a restored key to this account and this dashboard object. Do not
// persist it on the visitor's device or reuse it across a login or refresh.
const accountKeys = new WeakMap<Link, {owner: string; request: Promise<AccountKey>}>();
type KeySet = Record<string, AccountKey>;
const activeGroups = new WeakMap<Link, {owner: string; load: () => Promise<KeySet>}>();
const loadKeys = (owner: string, links: string[]) =>
  api<KeySet>("/api/collections/account-keys", "POST", {owner, links});

// Link cards render together. Avoid a session check and round trip per card.
// Leave closed and expired links alone until someone opens a receipt.
function groupActiveLinks(data: Dashboard) {
  const active = data.links.filter(l => l.accountManaged && (l.state === "open" || l.state === "paused"));
  const owner = data.owner;
  for (let i = 0; i < active.length; i += 64) {
    const group = active.slice(i, i + 64);
    if (group.length < 2) continue;
    const ids = group.map(l => id(l.id));
    let pending: Promise<KeySet> | undefined;
    const load = () => pending ??= loadKeys(owner, ids).catch(error => {
      pending = undefined;
      throw error;
    });
    for (const link of group) activeGroups.set(link, {owner, load});
  }
}

async function requestKey(owner: string, link: Link) {
  const group = activeGroups.get(link);
  const single = () => loadKeys(owner, [id(link.id)]);
  const keys = group?.owner === owner ? await group.load().catch(error => {
    // An address may expire between reading the dashboard and opening it.
    if (!(error instanceof UploadError) || error.status !== 404) throw error;
    activeGroups.delete(link);
    return single();
  }) : await single();
  const k = keys[link.id];
  if (!k || k.owner !== owner || k.notice !== accountNotice ||
      encodeKey((await sodium()).crypto_scalarmult_base(decodeKey(k.privateKey))) !== link.publicKey ||
      (link.fixed ? k.token !== "" : await tokenHash(k.token) !== link.invitationHash))
    throw new Error("Invalid receiving key");
  return k;
}
function receivingKey(owner: string, link: Link) {
  if (!link.accountManaged) return vault(owner, link.publicKey);
  const pending = accountKeys.get(link);
  if (pending?.owner === owner) return pending.request;
  const request = requestKey(owner, link).catch(e => {
    if (accountKeys.get(link)?.request === request) accountKeys.delete(link);
    throw e;
  });
  accountKeys.set(link, {owner, request});
  return request;
}

// Only called after the owner confirms this specific link and the change
// in privacy for files that have already arrived.
export async function enableAccountAccess(owner: string, link: Link) {
  if (link.accountManaged || !link.revision) throw new Error("Invalid migration");
  const local = await vault(owner, link.publicKey);
  if (!local) return false;
  await api<void>("/api/collections/" + id(link.id) + "/account-key", "PUT", {
    revision: link.revision,
    key: {owner, notice: accountNotice, privateKey: local.privateKey, token: link.fixed ? "" : local.token},
  });
  return true;
}

export async function createLink(owner: string, input: {
  form?:CollectionForm; personal?: boolean; aliasFor?: string; fixed: boolean; weekly?: boolean; title: string; description: string; password: string;
  files: number; submissions: number; bytes: number; hours: number;
}, accountAccess = false) {
  const s = await sodium();
  const pair = s.crypto_box_keypair();
  const publicKey = encodeKey(pair.publicKey), token = random();
  const privateKey = encodeKey(pair.privateKey);
  // Keep the original browser compatible with optional backup and device
  // sync, but account access works without IndexedDB, including private tabs.
  const stored = await vault(owner, publicKey, { token, privateKey }).catch(() => undefined);
  if (!accountAccess && stored?.token !== token) throw new Error("Key storage unavailable");
  const link = await api<Link>("/api/collections", "POST", {
    ...input, tokenHash: input.personal ? undefined : await tokenHash(token), publicKey,
    accountKey: accountAccess ? {owner, notice: accountNotice, privateKey, token: input.fixed ? "" : token} : undefined,
  });
  if (accountAccess && !link.accountManaged) throw new Error("Account access not confirmed");
  return link;
}
async function unseal(owner: string, link: Link, encoded: string) {
  const local = await receivingKey(owner, link);
  if (!local) throw new Error("Key unavailable");
  const s = await sodium();
  return s.crypto_box_seal_open(decodeKey(encoded), decodeKey(link.publicKey), decodeKey(local.privateKey));
}
export async function reveal(owner: string, link: Link) {
  if (link.personal) {
    if (!link.aliasEmail || !await receivingKey(owner, link)) throw new Error("Personal address unavailable");
    const pin = link.pinBox ? new TextDecoder().decode(await unseal(owner, link, link.pinBox)) : "";
    if (link.pinBox && !/^[0-9]{6}$/.test(pin)) throw new Error("Invalid code");
    return { url: namedAddress(link.aliasEmail), pin };
  }
  if (link.fixed) {
    const pin = new TextDecoder().decode(await unseal(owner, link, link.pinBox ?? ""));
    if (!/^\d{6}$/.test(pin)) throw new Error("Invalid PIN");
    return { url: location.origin + "/receive/" + id(link.id), pin };
  }
  const local = await receivingKey(owner, link);
  if (!local) throw new Error("Key unavailable");
  return { url: location.origin + "/receive#v1." + local.token + "." + link.publicKey, pin: "" };
}

export function namedAddress(email: string) {
  return location.origin + "/receive#" + encodeURIComponent(email).replace("%40", "@");
}

export function parseInvite(path: string, fragment: string) {
  if (path === "/receive" && fragment.startsWith("#") && fragment.includes("@")) {
    let email: string;
    try { email = decodeURIComponent(fragment.slice(1)); }
    catch { throw new UploadError(410); }
    if (new TextEncoder().encode(email).length > 254 || !/^[^\s@]+@[^\s@]+$/.test(email) ||
        encodeURIComponent(email).replace("%40", "@") !== fragment.slice(1)) throw new UploadError(410);
    return { token: "email:" + email, fixed: true, key: "" };
  }
  const fixed = /^\/receive\/([0-9a-f]{32})$/.exec(path);
  if (fixed) return { token: fixed[1], fixed: true, key: "" };
  const temp = /^#v1\.([0-9a-f]{64})\.([\w-]{43})$/.exec(fragment);
  if (path !== "/receive" || !temp) throw new UploadError(410);
  return { token: temp[1], fixed: false, key: temp[2] };
}
export async function openInvite(token: string, password: string, expectedKey: string) {
  const info = await api<Invite>("/api/collect/open", "POST", { token, password });
  if (expectedKey && info.publicKey !== expectedKey) throw new UploadError(410);
  return info;
}
export function selectionSize(picked: PickedFile[]) {
  const plain = picked.reduce((n, v) => n + v.file.size, 0);
  const wire = picked.reduce((n, v) => n + v.file.size + FRAME_OVERHEAD * Math.ceil(v.file.size / STORE_CHUNK_SIZE), 0);
  return { plain, wire };
}
export function accepts(name:string,extensions:string[]) {
  return !extensions.length || extensions.some(ext=>name.toLowerCase().endsWith("."+ext));
}
export function prepare(picked: PickedFile[], info: Invite) {
  const { plain, wire } = selectionSize(picked);
  if (info.form?.extensions?.length && picked.some(p=>!accepts(p.file.name,info.form!.extensions!))) throw new UploadError(415);
  if (!plain || picked.length > info.files || plain > info.remaining || (info.maxWire !== undefined && wire > info.maxWire))
    throw new UploadError(413);
  return { ...shareSelection(picked), plain };
}

export type SubmissionStage = "preparing" | "sending" | "reconnecting" | "finishing";
type GuestProgress = (p: UploadProgress) => void;
type GuestStage = (v: SubmissionStage) => void;
interface PendingUpload { files?:number; saved: SavedShare; session: string; updated: number }
export interface GuestOffer { files?:number; expired?:boolean; file: string; bytes: number; finishing: boolean }
const guestDirectory = (binding: string) => "relayium.collect." + binding;
const bindingFor = (token: string) => tokenHash("guest-v1/" + token);

async function pendingUpload(binding: string) {
  const item = await guestCheckpoint<PendingUpload>(binding);
  if (!item) return;
  const s = item.saved;
  if (s.owner !== binding || !/^[a-f0-9]{64}$/.test(item.session) || !/^[a-f0-9]{32}$/.test(s.uploadId) ||
      !/^relayium-[a-f0-9-]{36}$/.test(s.file) || !/^[A-Za-z0-9_-]{43}$/.test(s.key) ||
      !Number.isSafeInteger(s.sent) || !Number.isSafeInteger(s.size) || s.sent < 0 || s.sent > s.size ||
      !Number.isSafeInteger(s.plaintext) || s.plaintext < 1 || s.plaintext > s.size ||
      typeof s.finishing !== "boolean" || (s.finishing && s.sent !== s.size)) throw new Error("Invalid upload state");
  return item;
}

async function retire(binding: string) {
  await guestCheckpoint(binding,null);
  await navigator.storage.getDirectory().then(root =>
    root.removeEntry(guestDirectory(binding), {recursive:true})).catch(() => {});
}

export class RecoverySpace extends Error {}

export async function checkRecoverySpace(wire: number) {
  const storage = navigator.storage;
  if (!storage?.estimate) return;
  // Leave room for the manifest, checkpoint and filesystem accounting.
  const result = await storage.estimate().catch(() => undefined);
  if (result?.quota !== undefined && result.usage !== undefined &&
      result.quota - result.usage < wire + 1024 * 1024) throw new RecoverySpace();
}

// The server reaps inactive uploads after an hour. Keep a longer window
// for lost finalize replies. Sweep only guest-owned slots while exclusively
// holding the same lock used by the writer, including orphaned directories.
export async function sweepGuest(now = Date.now()) {
  if (typeof navigator === "undefined" || !navigator.locks || !navigator.storage?.getDirectory || typeof indexedDB === "undefined") return;
  const bindings = new Set(await guestBindings());
  const root = await navigator.storage.getDirectory();
  if ("keys" in root && typeof root.keys === "function") {
    for await (const name of root.keys()) {
      const m = /^relayium\.collect\.([a-f0-9]{64})$/.exec(name);
      if (m) bindings.add(m[1]);
    }
  }
  for (const binding of bindings) {
    await navigator.locks.request(guestDirectory(binding), {ifAvailable:true}, async lock => {
      if (!lock) return;
      const item = await guestCheckpoint<PendingUpload>(binding);
      if (!item || !Number.isSafeInteger(item.updated) || item.updated <= now - 86400000) await retire(binding);
    }).catch(() => {});
  }
}

export function checkedSender(value: unknown): StoredManifest["sender"] {
  if (!value || typeof value !== "object") return;
  const {name,contact,note} = value as Record<string,unknown>;
  if (typeof name !== "string" || name.length > 60 || typeof contact !== "string" || contact.length > 120 ||
      typeof note !== "string" || note.length > 500 || /[\p{Cc}\p{Cf}]/u.test(name + contact + note.replace(/\n/g,""))) return;
  const answers=(value as {answers?:unknown}).answers;
  if (Array.isArray(answers) && answers.length>0 && answers.length<=5 && answers.every(pair=>Array.isArray(pair)&&pair.length===2 &&
    pair.every((x,i)=>typeof x==="string"&&x.length<=(i?160:64)&&!/[\p{Cc}\p{Cf}]/u.test(x)))) return {name,contact,note,answers};
  if (name || contact || note) return {name,contact,note};
}

export async function guestOffer(token: string): Promise<GuestOffer | undefined> {
  const binding = await bindingFor(token);
  const item = await pendingUpload(binding);
  if (!item) return;
  const offer: GuestOffer = {files:item.files,file:item.saved.file,bytes:item.saved.plaintext,finishing:item.saved.finishing};
  if (!offer.finishing) {
    // A finalized upload also returns 404 for status. A finishing checkpoint
    // must replay finalize instead, even after a lost HTTP acknowledgement.
    await withUploadLock(binding,offer,async current => {
      if (!current || current.saved.finishing) return;
      const r = await fetch("/api/collect/uploads/"+id(current.saved.uploadId),{
        method:"GET",credentials:"omit",cache:"no-store",redirect:"error",
        headers:{"X-Collect-Session":current.session},signal:AbortSignal.timeout(5000),
      });
      if (r.status===404 || r.status===410) offer.expired=true;
    }).catch(()=>{}); // Offline, locked or service error: preserve recovery.
  }
  return offer;
}

async function cancelGuest(active: string, session: string) {
  await fetch("/api/collect/uploads/" + id(active), { method:"DELETE", credentials:"omit", redirect:"error",
    headers:{"X-Collect-Session":session},signal:AbortSignal.timeout(6000) }).catch(() => {});
}

async function withUploadLock<T>(binding: string, expected: GuestOffer | undefined, run: (item?: PendingUpload) => Promise<T>) {
  return navigator.locks.request(guestDirectory(binding), {ifAvailable:true}, async lock => {
    if (!lock) throw new Error("In use in another tab");
    const item = await pendingUpload(binding);
    if (item?.saved.file !== expected?.file || item?.saved.finishing !== expected?.finishing) throw new Error("Upload changed");
    return run(item);
  });
}

export async function discardGuest(token: string, expected: GuestOffer) {
  const binding = await bindingFor(token);
  await withUploadLock(binding,expected,async item => {
    if (item && !item.saved.finishing && !expected.expired) await cancelGuest(item.saved.uploadId,item.session);
    await retire(binding);
  });
}

export async function submit(token: string, password: string, info: Invite | undefined, chosen: PickedFile[], signal: AbortSignal,
  progress: GuestProgress, stage: GuestStage, recover = false, resume?: GuestOffer, sender?: StoredManifest["sender"]) {
  if (!recover && !resume) return sendBatch(token,password,info,chosen,signal,progress,stage,undefined,undefined,sender);
  const binding = await bindingFor(token);
  return withUploadLock(binding,resume,async previous => {
    if (!previous) await checkRecoverySpace(selectionSize(chosen).wire);
    const reference = await sendBatch(token,password,info,chosen,signal,progress,stage,binding,previous,sender);
    // An unavailable local store cannot turn a confirmed submission into
    // a failure. A remaining finishing checkpoint can only replay finalize.
    await retire(binding).catch(() => {});
    return reference;
  });
}

async function sendBatch(token: string, password: string, info: Invite | undefined, chosen: PickedFile[], signal: AbortSignal,
  progress: GuestProgress, stage: GuestStage, binding?: string, previous?: PendingUpload, sender?: StoredManifest["sender"]) {
  const { files, names, plain } = previous ? {files:[],names:[],plain:previous.saved.plaintext} : prepare(chosen,info!);
  const session = previous?.session ?? random();
  let active = previous?.saved.uploadId ?? "";
  let resumable = !!previous;
  const guest: CollectionSpool | undefined = binding ? {
    directory: guestDirectory(binding),
    checkpoint: async saved => {
      await guestCheckpoint(binding,{ saved,session,files:previous?.files??chosen.length,updated:Date.now() });
      resumable = true;
    },
  } : undefined;
  const transport: typeof fetch = (url, init) => {
    const base = "/api/uploads/" + id(active);
    if (url !== base && url !== base + "/finalize") throw new Error("Wrong upload");
    if (init?.method !== "DELETE") stage(url.endsWith("/finalize") ? "finishing" : init?.method === "PATCH" ? "sending" : "reconnecting");
    const headers = new Headers(init?.headers);
    headers.set("X-Collect-Session", session);
    return fetch(url.replace("/api/uploads/", "/api/collect/uploads/"), { ...init, credentials: "omit", headers, redirect: "error" });
  };
  try {
    const fileId = await uploadCollection(files, names, signal, progress, {
      sender: checkedSender(sender),
      async start(key, encrypted, wire) {
        if (!info || previous) throw new Error("Unexpected init");
        const sealed = await sealContentKey(key, INBOX_KEY_ALGORITHM, info.publicKey);
        const manifest = btoa(Array.from(encrypted, b => String.fromCharCode(b)).join(""));
        const body = { token, password, session, files: files.length, plain, wire, sealed, manifest,
          accountNotice: info.accountManaged ? accountNotice : undefined };
        const begin = () => api<{uploadId: string; chunkSize: number}>("/api/collect/uploads", "POST", body, signal);
        // A lost acknowledgement must reuse the original capability, sealed key
        // and ciphertext. Retrying the entire submission creates a new batch.
        const init = await begin().catch(e => {
          if (signal.aborted || (e instanceof UploadError && e.status < 500)) throw e;
          stage("reconnecting");
          return begin();
        });
        active = id(init.uploadId);
        return init;
      },
      request: transport,
    }, guest && binding ? {owner:binding,previous:previous?.saved ?? null,guest} : undefined);
    // The receipt is for comparison only. Never turn a confirmed upload
    // into a retry if this local presentation step fails.
    return (await tokenHash("receipt/"+fileId).catch(()=>"")).slice(0,12).toUpperCase();
  } catch (e) {
    if (active && !resumable) await cancelGuest(active,session);
    if(binding && !resumable)await retire(binding).catch(()=>{});
    throw e;
  }
}

export interface CollectionMeta {encManifest:string;size:number;slices?:boolean}
export function manifests(ids:string[],signal:AbortSignal){
  return api<Record<string,CollectionMeta>>("/api/collections/manifests","POST",{ids:ids.map(id)},signal);
}
export async function inspect(owner: string, link: Link, receipt: Receipt, signal?:AbortSignal, supplied?:CollectionMeta): Promise<Review> {
  const raw = await unseal(owner, link, receipt.sealed);
  const key = await importStoreKey(raw);
  const meta = supplied ?? await api<CollectionMeta>("/api/collections/files/" + id(receipt.fileId) + "/meta","GET",undefined,signal);
  const manifest = await decryptManifest(key, Uint8Array.from(atob(meta.encManifest), c => c.charCodeAt(0)));
  const wire = manifest.files.reduce((n, f) => n + f.size + FRAME_OVERHEAD * Math.ceil(f.size / STORE_CHUNK_SIZE), 0);
  if (manifest.files.length !== receipt.files || storedTotalBytes(manifest) !== receipt.plain ||
      wire !== receipt.wire || meta.size !== wire) throw new Error("Submission mismatch");
  const paths = new Set<string>(), parents = new Set<string>();
  for (const f of manifest.files) {
    if (safeSegments(f.name).join("/") !== f.name) throw new Error("Unsafe filename");
    const name = f.name.normalize("NFC").toLowerCase();
    if (paths.has(name) || parents.has(name)) throw new Error("Duplicate name");
    paths.add(name);
    const parts = name.split("/");
    for (let i = 1; i < parts.length; i++) {
      const parent = parts.slice(0, i).join("/");
      if (paths.has(parent)) throw new Error("Conflicting paths");
      parents.add(parent);
    }
  }
  return { slices:meta.slices, key, manifest: { ...manifest, sender: checkedSender(manifest.sender) }, receipt };
}

export function canZip(reviews:Review[]) {
  return !!reviews.length && reviews.reduce((n,r)=>n+r.receipt.plain,0)<=128*1024*1024 &&
    reviews.reduce((n,r)=>n+r.receipt.files,0)<=10000;
}

// Consume the complete authenticated stream in manifest order. Closing the
// real sink is deferred until verification of the other files also succeeds.
export async function saveOne(review:Review,index:number,signal:AbortSignal,progress:(n:number)=>void,recovery?:Recovery) {
  const {manifest,receipt,key}=review;
  const spec=storedSaveSpecs(manifest)[index];
  if (!spec) throw new Error("No such file");
  const destination=await pickSaveTarget([{name:spec.name,size:spec.size}],{boundedCollection:true,swStream:true});
  if(review.slices){
    const sink=await destination.file(spec.name,spec.size);
    const hash=spec.size<=8*1024*1024?new Uint8Array(spec.size):undefined;
    let offset=0;
    await readSelected(review,index,signal,progress,{...sink,async write(chunk){
      hash?.set(chunk,offset);offset+=chunk.length;await sink.write(chunk);
    }},recovery);
    if(hash)await rememberContent(review,index,hash.buffer).catch(()=>{});
    await destination.done?.();
    return destination.delivery==="localCommit";
  }
  let next=0, selected: FileSink|undefined;
  const target: SaveTarget={
    label:destination.label,
    async file(name,size) {
      if (next++!==index) return {async write(){},async close(){}};
      const sink=selected=await destination.file(name,size);
      return {write:chunk=>sink.write(chunk),async close(){}};
    },
  };
  await writeStoredObject({id:receipt.fileId,key,manifest,signal,collection:true,target,onProgress:progress});
  signal.throwIfAborted();
  if (!selected) throw new Error("File missing");
  await selected.close();
  await destination.done?.();
  return destination.delivery==="localCommit";
}

export async function saveReviewed(reviews: Review[], signal: AbortSignal, progress: (n: number) => void,
  onSaved: (entry: Receipt, local: boolean) => void, zip=false,
  completed=new Map<string,number>(), organize?:(review:Review,name:string,index:number)=>string,
  checkpoint?:(entry:Receipt,closed:number)=>void,recovery?:Recovery) {
  if (zip && !canZip(reviews)) throw new Error("Archive too large");
  const specs=reviews.map(review=>storedSaveSpecs(review.manifest).map((f,i)=>{
    const path=organize?.(review,f.path??f.name,i);
    if(path && safeSegments(path).join("/")!==path)throw new Error("Invalid archive path");
    const relative=path??f.path??f.name;
    return {...f,name:relative.split("/").pop()!,path:reviews.length>1&&(!organize||!relative.includes("/"))?id(review.receipt.fileId)+"/"+relative:relative.includes("/")?relative:undefined};
  }));
  const pending=specs.flatMap((files,i)=>files.slice(completed.get(reviews[i].receipt.fileId)??0));
  const target = zip ? zipTarget("relayium-collection") : await pickSaveTarget(pending,{boundedCollection:true,swStream:true});
  // A folder picker can fall back to ZIP. Closing a ZIP entry only
  // buffers it, so keep any recovery blocks until a separate local save.
  const fileRecovery = target.bundled ? undefined : recovery;
  let prior = 0;
  for (const [index,review] of reviews.entries()){
    const {key,manifest,receipt}=review;
    let closed=completed.get(receipt.fileId)??0;
    const record=()=>{ if(!target.bundled && target.delivery==="localCommit"){
      completed.set(receipt.fileId,++closed);
      if(closed < receipt.files) checkpoint?.(receipt,closed);
    } };
    if(review.slices && (closed || (fileRecovery && specs[index].some(f=>f.size>=blockSize)))){
      const files=specs[index];
      const open=(i:number)=>target.file(files[i].name,files[i].size,files[i].path);
      for(let i=closed;i<files.length;){
        signal.throwIfAborted();
        if(files[i].size>=blockSize){
          await readSelected(review,i,signal,n=>progress(prior+n),await open(i),fileRecovery);
          prior+=files[i++].size;
          record();
        }else{
          const first=i;
          while(i<files.length && files[i].size<blockSize)i++;
          await readSmallRun(review,first,i,signal,open,n=>progress(prior+=n),record);
        }
      }
      if(index===reviews.length-1) await target.done?.();
    }else{
      let current=0;
      const skip=closed;
      const dest=skip?{...target,file:async(name:string,size:number,path?:string)=>current++<skip?
        {async write(){},async close(){}}:target.file(name,size,path)}:target;
      let finished=0;
      await writeStoredObject({id:receipt.fileId,key,manifest,target:dest,collection:true,specs:specs[index],
        signal,onProgress:n=>progress(prior+n),onFileClosed:()=>{if(++finished>skip)record();},finalize:index===reviews.length-1});
      prior+=receipt.plain;
    }
    if (!target.bundled) onSaved(receipt, target.delivery === "localCommit");
  }
  if (target.bundled) for (const item of reviews) onSaved(item.receipt, target.delivery === "localCommit");
  return target.delivery === "localCommit";
}

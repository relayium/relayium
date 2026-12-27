import { type PickedFile } from "./drag";
import { tokenHash, vault } from "./collection-keys";
import { shareSelection } from "./share-selection";
import { sealContentKey } from "./device-seal";
import { INBOX_KEY_ALGORITHM } from "./device-inbox";
import { decodeKey, encodeKey, importStoreKey, decryptManifest, FRAME_OVERHEAD, STORE_CHUNK_SIZE, type StoredManifest } from "./store-crypto";
import { uploadCollection, UploadError, type UploadProgress } from "./stored-file";
import { pickSaveTarget } from "./filesink";
import { storedSaveSpecs, storedTotalBytes, writeStoredObject } from "./stored-download";
import { safeSegments } from "./zip";

export interface Policy {
  enabled: boolean; links: number; files: number; bytes: number; hours: number; submissions: number;
  createsDay: number; bytesDay: number; submissionsDay: number; concurrent: number;
}
export interface Link {
  invitationHash: string; pending: number;
  id: string; publicKey: string; title: string; description: string; fixed: boolean; protected: boolean;
  pinUntil: number; pinBox?: string; state: string; tier: string; expires: number;
  files: number; bytes: number; submissions: number; usedCount: number; usedFiles: number; usedBytes: number;
}
export interface Receipt {
  link: string; sealed: string; files: number; plain: number; wire: number;
  committed: number; fileId: string; fileExpires: number;
}
export interface Dashboard {
  day: { count: number; bytes: number; pending: number; next: number; creates: number; nextCreate: number };
  owner: string; tier: string; policy: Policy; links: Link[]; entries: Receipt[];
}
export interface Invite {
  publicKey: string; title: string; description: string; files: number; remaining: number; maxWire?: number; expires: number;
}
export interface Review { receipt: Receipt; manifest: StoredManifest; key: CryptoKey }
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
  constructor(readonly reason: "busy" | "full") { super(429); }
}

async function api<T>(path: string, method = "GET", body?: unknown, signal?: AbortSignal): Promise<T> {
  const guest = path.startsWith("/api/collect/");
  const r = await fetch(path, {
    method, signal, credentials: guest ? "omit" : "same-origin", cache: "no-store", redirect: "error",
    headers: body ? { "Content-Type": "application/json" } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  if (guest && r.status === 429) {
    const reason = (await r.json().catch(() => null))?.reason;
    if (reason === "busy" || reason === "full") throw new CollectionLimit(reason);
  }
  if (!r.ok) throw new UploadError(r.status);
  return r.status === 204 ? undefined as T : r.json();
}

function id(value: string) {
  if (!/^[a-f0-9]{32}$/.test(value)) throw new Error("Invalid identifier");
  return value;
}
export async function dashboard(tag = "", signal?: AbortSignal) {
  const r = await fetch("/api/collections", {
    credentials: "same-origin", redirect: "error", cache: "no-store", signal,
    headers: tag ? { "If-None-Match": tag } : {},
  });
  if (tag && r.status === 304) return;
  if (!r.ok) throw new UploadError(r.status);
  return { data: await r.json() as Dashboard, tag: r.headers.get("ETag") ?? "" };
}
export const modify = (link: Link, action: "pause" | "resume" | "close" | "weekly" | "reset" | "upgrade") =>
  api<void>("/api/collections/" + id(link.id) + "/" + action, "POST");
export const discard = (entry: Receipt) => api("/api/collections/files/" + id(entry.fileId), "DELETE");

export async function createLink(owner: string, input: {
  fixed: boolean; weekly: boolean; title: string; description: string; password: string;
  files: number; submissions: number; bytes: number; hours: number;
}) {
  const s = await sodium();
  const pair = s.crypto_box_keypair();
  const publicKey = encodeKey(pair.publicKey), token = random();
  const stored = await vault(owner, publicKey, { token, privateKey: encodeKey(pair.privateKey) });
  if (stored?.token !== token) throw new Error("Key storage unavailable");
  return api<Link>("/api/collections", "POST", { ...input, tokenHash: await tokenHash(token), publicKey });
}
async function unseal(owner: string, link: Link, encoded: string) {
  const local = await vault(owner, link.publicKey);
  if (!local) throw new Error("Key unavailable");
  const s = await sodium();
  return s.crypto_box_seal_open(decodeKey(encoded), decodeKey(link.publicKey), decodeKey(local.privateKey));
}
export async function reveal(owner: string, link: Link) {
  if (link.fixed) {
    const pin = new TextDecoder().decode(await unseal(owner, link, link.pinBox ?? ""));
    if (!/^\d{6}$/.test(pin)) throw new Error("Invalid PIN");
    return { url: location.origin + "/receive/" + id(link.id), pin };
  }
  const local = await vault(owner, link.publicKey);
  if (!local) throw new Error("Key unavailable");
  return { url: location.origin + "/receive#v1." + local.token + "." + link.publicKey, pin: "" };
}

export function parseInvite(path: string, fragment: string) {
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
export function prepare(picked: PickedFile[], info: Invite) {
  const { plain, wire } = selectionSize(picked);
  if (!plain || picked.length > info.files || plain > info.remaining || (info.maxWire !== undefined && wire > info.maxWire))
    throw new UploadError(413);
  return { ...shareSelection(picked), plain };
}

export type SubmissionStage = "preparing" | "sending" | "reconnecting" | "finishing";
export async function submit(token: string, password: string, info: Invite, chosen: PickedFile[], signal: AbortSignal,
  progress: (p: UploadProgress) => void, stage: (v: SubmissionStage) => void) {
  const { files, names, plain } = prepare(chosen, info);
  const session = random();
  let active = "";
  const transport: typeof fetch = (url, init) => {
    const base = "/api/uploads/" + id(active);
    if (url !== base && url !== base + "/finalize") throw new Error("Wrong upload");
    if (init?.method !== "DELETE") stage(url.endsWith("/finalize") ? "finishing" : init?.method === "PATCH" ? "sending" : "reconnecting");
    const headers = new Headers(init?.headers);
    headers.set("X-Collect-Session", session);
    return fetch(url.replace("/api/uploads/", "/api/collect/uploads/"), { ...init, credentials: "omit", headers, redirect: "error" });
  };
  try {
    await uploadCollection(files, names, signal, progress, {
      async start(key, encrypted, wire) {
        const sealed = await sealContentKey(key, INBOX_KEY_ALGORITHM, info.publicKey);
        const manifest = btoa(Array.from(encrypted, b => String.fromCharCode(b)).join(""));
        const body = { token, password, session, files: files.length, plain, wire, sealed, manifest };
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
    });
  } catch (e) {
    if (active) await transport("/api/uploads/" + active, { method: "DELETE", signal: AbortSignal.timeout(6000) }).catch(() => {});
    throw e;
  }
}

export async function inspect(owner: string, link: Link, receipt: Receipt): Promise<Review> {
  const raw = await unseal(owner, link, receipt.sealed);
  const key = await importStoreKey(raw);
  const meta = await api<{encManifest: string; size: number}>("/api/collections/files/" + id(receipt.fileId) + "/meta");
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
  return { key, manifest, receipt };
}

export async function saveReviewed(reviews: Review[], signal: AbortSignal, progress: (n: number) => void,
  onSaved: (entry: Receipt, local: boolean) => void) {
  const specs = reviews.map(({ manifest, receipt }) => storedSaveSpecs(manifest).map(f => reviews.length === 1
    ? f : { ...f, path: id(receipt.fileId) + "/" + (f.path ?? f.name) }));
  const target = await pickSaveTarget(specs.flat());
  let prior = 0;
  for (const [index, { key, manifest, receipt }] of reviews.entries()) {
    await writeStoredObject({ id: receipt.fileId, key, manifest, target, collection: true, specs: specs[index],
      signal, onProgress: n => progress(prior + n), finalize: index === reviews.length - 1 });
    if (!target.bundled) onSaved(receipt, target.delivery === "localCommit");
    prior += receipt.plain;
  }
  if (target.bundled) for (const item of reviews) onSaved(item.receipt, target.delivery === "localCommit");
  return target.delivery === "localCommit";
}

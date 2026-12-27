import { pickedFromInput } from "./drag";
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
  id: string; publicKey: string; title: string; description: string; fixed: boolean; protected: boolean;
  pinUntil: number; pinBox?: string; state: string; tier: string; expires: number;
  files: number; bytes: number; submissions: number; usedCount: number; usedFiles: number; usedBytes: number;
}
export interface Receipt {
  link: string; sealed: string; files: number; plain: number; wire: number;
  committed: number; fileId: string; fileExpires: number;
}
export interface Dashboard {
  owner: string; tier: string; policy: Policy; links: Link[]; entries: Receipt[];
}
export interface Invite {
  publicKey: string; title: string; description: string; files: number; remaining: number; expires: number;
}
export interface Review { receipt: Receipt; manifest: StoredManifest; key: CryptoKey }
export function size(n: number) {
  if (n < 1000) return n + " B";
  const unit = n >= 1e9 ? 1e9 : n >= 1e6 ? 1e6 : 1e3;
  return Number((n / unit).toFixed(2)) + (unit === 1e9 ? " GB" : unit === 1e6 ? " MB" : " KB");
}

const hex = (a: Uint8Array) => Array.from(a, b => b.toString(16).padStart(2, "0")).join("");
const random = () => hex(crypto.getRandomValues(new Uint8Array(32)));
const utf8 = new TextEncoder();
const hash = async (v: string) => hex(new Uint8Array(await crypto.subtle.digest("SHA-256", utf8.encode(v))));
async function sodium() {
  const { default: s } = await import("libsodium-wrappers");
  await s.ready;
  return s;
}

async function api<T>(path: string, method = "GET", body?: unknown, signal?: AbortSignal): Promise<T> {
  const guest = path.startsWith("/api/collect/");
  const r = await fetch(path, {
    method, signal, credentials: guest ? "omit" : "same-origin", cache: "no-store", redirect: "error",
    headers: body ? { "Content-Type": "application/json" } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!r.ok) throw new UploadError(r.status);
  return r.status === 204 ? undefined as T : r.json();
}

// Dedicated browser storage. A private key never goes into a URL, API payload,
// or the device inbox. Store the envelope before publishing the public key.
interface Secret { privateKey: string; token: string }
interface Envelope { key: CryptoKey; iv: Uint8Array<ArrayBuffer>; data: ArrayBuffer }
function request<T>(r: IDBRequest<T>) {
  return new Promise<T>((resolve, reject) => {
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}
async function vault(owner: string, publicKey: string, secret?: Secret): Promise<Secret | undefined> {
  const open = indexedDB.open("relayium-collection", 1);
  open.onupgradeneeded = () => open.result.createObjectStore("links");
  const db = await request(open);
  const id = [owner, publicKey];
  const additionalData = utf8.encode(JSON.stringify(id));
  try {
    if (secret) {
      const key = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const data = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData }, key, utf8.encode(JSON.stringify(secret)));
      const tx = db.transaction("links", "readwrite");
      await new Promise<void>((resolve, reject) => {
        tx.oncomplete = () => resolve();
        tx.onabort = tx.onerror = () => reject(tx.error);
        tx.objectStore("links").put({ key, iv, data }, id);
      });
    }
    const item: Envelope | undefined = await request(db.transaction("links").objectStore("links").get(id));
    if (!item) return;
    const raw = await crypto.subtle.decrypt({ name: "AES-GCM", iv: item.iv, additionalData }, item.key, item.data);
    return JSON.parse(new TextDecoder().decode(raw));
  } finally { db.close(); }
}

function id(value: string) {
  if (!/^[a-f0-9]{32}$/.test(value)) throw new Error("Invalid identifier");
  return value;
}
export const dashboard = () => api<Dashboard>("/api/collections");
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
  return api<Link>("/api/collections", "POST", { ...input, tokenHash: await hash(token), publicKey });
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
export function prepare(files: File[], info: Invite) {
  const plain = files.reduce((total, f) => total + f.size, 0);
  if (!plain || files.length > info.files || plain > info.remaining) throw new UploadError(413);
  return { ...shareSelection(pickedFromInput(files)), plain };
}
export async function submit(token: string, password: string, info: Invite, chosen: File[], signal: AbortSignal, progress: (p: UploadProgress) => void) {
  const { files, names, plain } = prepare(chosen, info);
  const session = random();
  let active = "";
  const transport: typeof fetch = (url, init) => {
    const base = "/api/uploads/" + id(active);
    if (url !== base && url !== base + "/finalize") throw new Error("Wrong upload");
    const headers = new Headers(init?.headers);
    headers.set("X-Collect-Session", session);
    return fetch(url.replace("/api/uploads/", "/api/collect/uploads/"), { ...init, credentials: "omit", headers, redirect: "error" });
  };
  try {
    await uploadCollection(files, names, signal, progress, {
      async start(key, encrypted, wire) {
        const sealed = await sealContentKey(key, INBOX_KEY_ALGORITHM, info.publicKey);
        const manifest = btoa(Array.from(encrypted, b => String.fromCharCode(b)).join(""));
        const init = await api<{uploadId: string; chunkSize: number}>("/api/collect/uploads", "POST",
          { token, password, session, files: files.length, plain, wire, sealed, manifest }, signal);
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

export async function saveReviewed(reviews: Review[], signal: AbortSignal, progress: (n: number) => void) {
  const specs = reviews.map(({ manifest, receipt }) => storedSaveSpecs(manifest).map(f => reviews.length === 1
    ? f : { ...f, path: id(receipt.fileId) + "/" + (f.path ?? f.name) }));
  const target = await pickSaveTarget(specs.flat());
  let prior = 0;
  for (const [index, { key, manifest, receipt }] of reviews.entries()) {
    await writeStoredObject({ id: receipt.fileId, key, manifest, target, collection: true, specs: specs[index],
      signal, onProgress: n => progress(prior + n), finalize: index === reviews.length - 1 });
    prior += receipt.plain;
  }
  return target.delivery === "localCommit";
}

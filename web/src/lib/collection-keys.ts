import { decodeKey, encodeKey } from "./store-crypto";
import type { Link } from "./collection";

interface Secret { privateKey: string; token: string }
interface Envelope { key: CryptoKey; iv: Uint8Array<ArrayBuffer>; data: ArrayBuffer }
const utf8 = new TextEncoder();

function request<T>(r: IDBRequest<T>) {
  return new Promise<T>((resolve, reject) => {
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}

async function openVault() {
  const open = indexedDB.open("relayium-collection", 1);
  open.onupgradeneeded = () => open.result.createObjectStore("links");
  return request(open);
}

async function wrap(owner: string, publicKey: string, secret: Secret): Promise<Envelope> {
  const key = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const additionalData = utf8.encode(JSON.stringify([owner, publicKey]));
  const data = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData }, key, utf8.encode(JSON.stringify(secret)));
  return { key, iv, data };
}

// Prepare every envelope before opening the transaction. An add conflict in a
// second tab aborts the transaction instead of overwriting a newer local copy.
async function insert(db: IDBDatabase, owner: string, keys: Map<string, Envelope>) {
  if (!keys.size) return;
  const tx = db.transaction("links", "readwrite");
  await new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onabort = () => reject(tx.error);
    try {
      const store = tx.objectStore("links");
      for (const [pub, item] of keys) store.add(item, [owner, pub]);
    } catch (e) {
      tx.abort();
      reject(e);
    }
  });
}

async function read(db: IDBDatabase, owner: string, publicKey: string): Promise<Secret | undefined> {
  const id = [owner, publicKey];
  const item: Envelope | undefined = await request(db.transaction("links").objectStore("links").get(id));
  if (!item) return;
  const additionalData = utf8.encode(JSON.stringify(id));
  const raw = await crypto.subtle.decrypt({ name: "AES-GCM", iv: item.iv, additionalData }, item.key, item.data);
  return JSON.parse(new TextDecoder().decode(raw));
}

export async function vault(owner: string, publicKey: string, secret?: Secret) {
  const db = await openVault();
  try {
    if (secret) await insert(db, owner, new Map([[publicKey, await wrap(owner, publicKey, secret)]]));
    return await read(db, owner, publicKey);
  } finally { db.close(); }
}

export async function tokenHash(token: string) {
  const bytes = await crypto.subtle.digest("SHA-256", utf8.encode(token));
  return Array.from(new Uint8Array(bytes), b => b.toString(16).padStart(2, "0")).join("");
}

const magic = "relayium-collection-keys-v1";
const prefix = utf8.encode(magic + "\n");
const maxBackup = 2 * 1024 * 1024;
type RecordV1 = Secret & { id: string };
const aad = (owner: string) => utf8.encode(JSON.stringify([magic, location.origin, owner]));

// The recovery code is a fresh random key, separate from the file, the
// six-digit receiving PIN, login credentials and the collection password.
export async function exportCollectionKeys(owner: string, links: Link[]) {
  const db = await openVault();
  const keys: RecordV1[] = [];
  try {
    for (const link of links) {
      const item = await read(db, owner, link.publicKey);
      if (item) keys.push({ id: link.id, token: link.fixed ? "" : item.token, privateKey: item.privateKey });
    }
  } finally { db.close(); }
  if (!keys.length) return;
  const bytes = utf8.encode(JSON.stringify(keys));
  if (bytes.length + prefix.length + 12 + 16 > maxBackup) throw new Error("Backup too large");
  const raw = crypto.getRandomValues(new Uint8Array(32));
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const data = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: aad(owner) }, key, bytes);
  return { file: new Blob([prefix, iv, data], { type: "application/octet-stream" }), code: encodeKey(raw), count: keys.length, total: links.length };
}

export async function importCollectionKeys(owner: string, links: Link[], file: Blob, code: string) {
  if (file.size < prefix.length + 28 || file.size > maxBackup || !/^[\w-]{43}$/.test(code))
    throw new Error("Invalid backup");
  const bytes = new Uint8Array(await file.arrayBuffer());
  if (!prefix.every((b, i) => bytes[i] === b)) throw new Error("Unknown format");
  const raw = decodeKey(code);
  if (encodeKey(raw) !== code) throw new Error("Invalid code");
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["decrypt"]);
  const iv = bytes.subarray(prefix.length, prefix.length + 12);
  const plaintext = await crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: aad(owner) }, key, bytes.subarray(prefix.length + 12));
  const records: RecordV1[] = JSON.parse(new TextDecoder().decode(plaintext));
  if (!Array.isArray(records) || records.length === 0) throw new Error("Empty backup");
  const known = new Map(links.map(l => [l.id, l]));
  const staged = new Map<string, Envelope>();
  const seen = new Set<string>();
  const { default: s } = await import("libsodium-wrappers");
  await s.ready;
  const db = await openVault();
  try {
    for (const record of records) {
      if (!record || typeof record.id !== "string" || seen.has(record.id)) throw new Error("Invalid key record");
      seen.add(record.id);
      const link = known.get(record.id);
      if (!link) continue; // No local key material for expired, removed or unrelated addresses.
      if (typeof record.privateKey !== "string" || !/^[\w-]{43}$/.test(record.privateKey) ||
          encodeKey(s.crypto_scalarmult_base(decodeKey(record.privateKey))) !== link.publicKey)
        throw new Error("Recipient mismatch");
      if (!link.fixed && (typeof record.token !== "string" || !/^[a-f0-9]{64}$/.test(record.token) ||
          await tokenHash(record.token) !== link.invitationHash)) throw new Error("Invalid invitation");
      if (await read(db, owner, link.publicKey)) continue;
      staged.set(link.publicKey, await wrap(owner, link.publicKey, {
        privateKey: record.privateKey, token: link.fixed ? "" : record.token,
      }));
    }
    await insert(db, owner, staged);
    return staged.size;
  } finally { db.close(); }
}

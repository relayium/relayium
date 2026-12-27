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

async function wrap(owner: string, publicKey: string, secret: unknown): Promise<Envelope> {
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

async function read<T = Secret>(db: IDBDatabase, owner: string, publicKey: string): Promise<T | undefined> {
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
  return restoreRecords(owner, links, records);
}

async function restoreRecords(owner: string, links: Link[], records: RecordV1[]) {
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

// A sync generation is independent from downloadable backups. Store its AES
// key as a non-extractable CryptoKey, scoped to the signed-in account.
const syncVersion = "relayium-collection-sync-v1";
const syncData = (owner: string, ...values: string[]) =>
  JSON.stringify([syncVersion, location.origin, owner, ...values]);

async function deviceKey(owner: string, generation: string, key?: CryptoKey | null) {
  const db = await openVault();
  try {
    const id = [syncVersion, owner];
    const tx = db.transaction("links", key === undefined ? "readonly" : "readwrite");
    const store = tx.objectStore("links");
    if (key === undefined) {
      const saved = await request(store.get(id));
      return saved?.generation === generation ? saved.key as CryptoKey : undefined;
    }
    await new Promise<void>((resolve, reject) => {
      tx.oncomplete = () => resolve();
      tx.onabort = () => reject(tx.error);
      if (key) store.put({ generation, key }, id);
      else store.delete(id);
    });
  } finally { db.close(); }
}

async function sendSync(owner: string, syncId: string, mode: "enable" | "disable" | "put", link?: string, ciphertext?: string) {
  const result = await fetch("/api/collections/sync", {
    method: "PUT", credentials: "same-origin", cache: "no-store", redirect: "error",
    headers: {"Content-Type": "application/json"},
    body: JSON.stringify({ owner, syncId, mode, link, ciphertext }),
  });
  if (result.status !== 204 && !(mode === "put" && result.status === 409)) throw new Error("Sync failed");
  return result.status;
}

export function newSyncCode() { return encodeKey(crypto.getRandomValues(new Uint8Array(32))); }

export async function connectSync(owner: string, current: string, code: string) {
  if (!/^[\w-]{43}$/.test(code) || encodeKey(decodeKey(code)) !== code) throw new Error("Invalid sync code");
  const generation = await tokenHash(syncData(owner,code));
  if (current && generation !== current) throw new Error("Wrong sync code");
  const key = await crypto.subtle.importKey("raw",decodeKey(code),"AES-GCM",false,["encrypt","decrypt"]);
  if (!current) await sendSync(owner,generation,"enable");
  await deviceKey(owner,generation,key);
}

export async function disableSync(owner: string, generation: string) {
  await sendSync(owner,generation,"disable");
  await deviceKey(owner,generation,null);
}

// The browser validates every matching public key and invitation before the
// atomic import. Concurrent tabs may add an existing copy but cannot replace it.
export async function syncAddresses(owner: string, generation: string, links: Link[], signal: AbortSignal) {
  const key = await deviceKey(owner,generation);
  if (!key) return;
  signal.throwIfAborted();
  const db = await openVault();
  let local: Set<string>;
  try {
    const range = IDBKeyRange.bound([owner,""],[owner,"\uffff"]);
    const keys = await request(db.transaction("links").objectStore("links").getAllKeys(range));
    local = new Set(keys.flatMap(k => Array.isArray(k) && typeof k[1] === "string" ? [k[1]] : []));
  } finally { db.close(); }
  const needed = links.filter(l => l.copied === undefined || (l.copied && !local.has(l.publicKey)));
  const copies: Record<string,string> = Object.create(null);
  for (let i=0; i<needed.length; i+=64) {
    const subset = needed.slice(i,i+64);
    const params = new URLSearchParams({generation});
    for (const l of subset) params.append("link", l.id);
    const response = await fetch("/api/collections/sync?" + params,
      {credentials:"same-origin",cache:"no-store",redirect:"error",signal});
    if (!response.ok) throw new Error("Sync unavailable");
    const remote = await response.json() as Record<string,string>;
    for (const l of subset) {
      if (Object.hasOwn(remote,l.id)) copies[l.id] = remote[l.id];
      else if (l.copied) throw new Error("Refresh sync state");
    }
  }
  const records: RecordV1[] = [];
  const aadFor = (link: Link) => utf8.encode(syncData(owner,generation,link.id,link.publicKey));
  for (const link of links) {
    if (!Object.hasOwn(copies,link.id)) continue;
    signal.throwIfAborted();
    const bytes = decodeKey(copies[link.id]);
    const plain = await crypto.subtle.decrypt({ name:"AES-GCM", iv:bytes.slice(0,12), additionalData:aadFor(link) },key,bytes.slice(12));
    const record = JSON.parse(new TextDecoder().decode(plain));
    if (record.id !== link.id) throw new Error("Address mismatch");
    records.push(record);
  }
  signal.throwIfAborted();
  const restored = records.length ? await restoreRecords(owner,links,records) : 0;
  let uploaded = 0;
  for (const link of links) {
    if (link.copied || Object.hasOwn(copies,link.id) || !local.has(link.publicKey)) continue;
    signal.throwIfAborted();
    const secret = await vault(owner,link.publicKey);
    if (!secret) continue;
    const plain = utf8.encode(JSON.stringify({ ...secret, id:link.id, token:link.fixed ? "" : secret.token }));
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const encrypted = await crypto.subtle.encrypt({ name:"AES-GCM", iv, additionalData:aadFor(link) },key,plain);
    const bytes = new Uint8Array(12 + encrypted.byteLength);
    bytes.set(iv); bytes.set(new Uint8Array(encrypted),12);
    signal.throwIfAborted();
    if (await sendSync(owner,generation,"put",link.id,encodeKey(bytes)) === 204) uploaded++;
  }
  return { restored, uploaded, available: links.filter(l => l.copied || Object.hasOwn(copies,l.id)).length + uploaded };
}

// Guest checkpoints never share the logged-in sender's recovery slot. The
// binding is a digest of the invitation, and includes no PIN or password.
export async function guestCheckpoint<T>(binding: string, value?: T | null): Promise<T | undefined> {
  return localItem<T>("guest-recovery-v1",binding,value);
}
export function privateCollectionItem<T>(owner:string,key:string,value?:T|null) {
  return localItem<T>("collection-tools-v1/"+owner,key,value);
}
async function localItem<T>(namespace:string,binding:string,value?:T|null):Promise<T|undefined>{
  const db = await openVault();
  try {
    if (value === undefined) return await read<T>(db, namespace, binding);
    const envelope = value === null ? null : await wrap(namespace,binding,value);
    const tx = db.transaction("links","readwrite");
    await new Promise<void>((resolve,reject) => {
      tx.oncomplete = () => resolve();
      tx.onabort = () => reject(tx.error);
      const store = tx.objectStore("links");
      if (envelope) store.put(envelope,[namespace,binding]);
      else store.delete([namespace,binding]);
    });
  } finally { db.close(); }
}

export async function guestBindings() {
  const db = await openVault();
  try {
    const range = IDBKeyRange.bound(["guest-recovery-v1",""],["guest-recovery-v1","\uffff"]);
    const keys = await request(db.transaction("links").objectStore("links").getAllKeys(range));
    return keys.flatMap(k => Array.isArray(k) && typeof k[1] === "string" && /^[a-f0-9]{64}$/.test(k[1]) ? [k[1]] : []);
  } finally { db.close(); }
}

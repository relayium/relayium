// A nonextractable key per account and an independent encrypted envelope per send.
// Transactions check the key generation so a delayed write cannot recreate erased history.
import type { DeviceHistoryRecord } from "./device-history.svelte";

interface KeyRecord { key: CryptoKey; generation: string }
interface Envelope { id: string; iv: Uint8Array<ArrayBuffer>; ciphertext: ArrayBuffer }
function request<T>(r: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => { r.onsuccess = () => resolve(r.result); r.onerror = () => reject(r.error); });
}
function finished(tx: IDBTransaction) {
  return new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onabort = tx.onerror = () => reject(tx.error ?? new Error("History storage unavailable"));
  });
}
async function connect() {
  const req = indexedDB.open("relayium-device-sent-history", 1);
  req.onupgradeneeded = () => {
    req.result.createObjectStore("keys");
    req.result.createObjectStore("records");
  };
  return request(req);
}
const range = (id: string) => IDBKeyRange.bound([id], [id, []]);
async function using<T>(work: (db: IDBDatabase) => Promise<T>): Promise<T> {
  const db = await connect();
  try { return await work(db); } finally { db.close(); }
}

export async function enableSavedHistory(account: string) {
  const key = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  await using(async db => {
    const tx = db.transaction("keys", "readwrite");
    const done = finished(tx);
    const store = tx.objectStore("keys");
    const lookup = store.get(account);
    lookup.onsuccess = () => { if (!lookup.result) store.put({ key, generation: crypto.randomUUID() }, account); };
    await done;
  });
}
export async function eraseSavedHistory(account: string) {
  await using(async db => {
    const tx = db.transaction(["records", "keys"], "readwrite");
    tx.objectStore("keys").delete(account);
    tx.objectStore("records").delete(range(account));
    await finished(tx);
  });
}
function associated(account: string, id: string) { return new TextEncoder().encode(JSON.stringify([account,id])); }
export async function persistRecord(account: string, record: DeviceHistoryRecord) {
  return using(async db => {
    const saved: KeyRecord | undefined = await request(db.transaction("keys").objectStore("keys").get(account));
    if (!saved) return false;
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ciphertext = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: associated(account, record.id) }, saved.key,
      new TextEncoder().encode(JSON.stringify(record)));
    const tx = db.transaction(["keys","records"], "readwrite");
    const done = finished(tx);
    const check = tx.objectStore("keys").get(account);
    let stored = false;
    check.onsuccess = () => {
      if (check.result?.generation !== saved.generation) return;
      tx.objectStore("records").put({ id: record.id, iv, ciphertext }, [account, record.id]);
      stored = true;
    };
    await done;
    return stored;
  });
}
export async function restoreSavedHistory(account: string) {
  return using(async db => {
    const restored: DeviceHistoryRecord[] = [];
    const pageSize = 128;
    let cursor: IDBValidKey | undefined;
    let generation: string | undefined;
    let read = 0;
    for (;;) {
      // Read the keys and values in one transaction. A later page must
      // still belong to the same opt-in, even across erase and re-enable.
      const tx = db.transaction(["keys", "records"]);
      const store = tx.objectStore("records");
      const bounds: IDBKeyRange = cursor === undefined ? range(account)
        : IDBKeyRange.bound(cursor, [account, []], true);
      const [key, records, keys]: [KeyRecord | undefined, Envelope[], IDBValidKey[]] = await Promise.all([
        request(tx.objectStore("keys").get(account)), request(store.getAll(bounds, pageSize)),
        request(store.getAllKeys(bounds, pageSize)),
      ]);
      if (!key) return { enabled: false, records: [], failed: records.length !== 0 };
      if (generation && generation !== key.generation) return { enabled: true, records: [], failed: true };
      generation = key.generation;
      read += records.length;
      for (const [index, row] of records.entries()) {
        // Each envelope is authenticated independently. Keep unreadable data on
        // disk until the owner explicitly erases this account's saved history.
        try {
          const id = keys[index];
          if (!Array.isArray(id) || id.length !== 2 || typeof row?.id !== "string" || !row.id || id[1] !== row.id) continue;
          const raw = await crypto.subtle.decrypt({ name: "AES-GCM", iv: row.iv, additionalData: associated(account, row.id) }, key.key, row.ciphertext);
          const record = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(raw)) as DeviceHistoryRecord;
          if (record.id !== row.id || typeof record.device !== "string" || typeof record.peer !== "string" ||
              !Array.isArray(record.fields) || !record.fields.every(f => typeof f === "string") || !Number.isFinite(record.at)) continue;
          restored.push(record);
        } catch {
          continue;
        }
      }
      if (records.length < pageSize) break;
      const last = keys.at(-1);
      if (last === undefined || (cursor !== undefined && indexedDB.cmp(last, cursor) <= 0)) {
        throw new Error("Invalid history page");
      }
      cursor = last;
    }
    return { enabled: true, records: restored, failed: restored.length !== read };
  });
}

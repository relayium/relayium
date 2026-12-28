import { StoreDecryptor } from "./store-crypto";

// One explicit, account-bound share per browser. OPFS contains only the exact
// ciphertext stream. Never reopen a mutable source file under an existing key.
export const recoverySlot = "relayium.share-recovery.v1";
const slot = recoverySlot;
async function directory(name = slot) {
  const root = await navigator.storage.getDirectory();
  return root.getDirectoryHandle(name, { create: true });
}
export interface SavedShare {
  owner: string;
  file: string;
  key: string;
  uploadId: string;
  size: number;
  plaintext: number;
  chunkSize: number;
  sent: number;
  finishing: boolean;
  burn: boolean;
  ttl: number;
}

export function recoveryAvailable(): boolean {
  try {
    return !!navigator.storage?.getDirectory && !!navigator.locks && !!crypto.randomUUID && !!localStorage;
  } catch { return false; }
}

export function pendingShare(owner: string): SavedShare | null {
  const raw = localStorage.getItem(slot);
  if (!raw) return null;
  const s: SavedShare = JSON.parse(raw);
  if (!owner || s.owner !== owner) return null;
  if (!/^relayium-[a-f0-9-]{36}$/.test(s.file) || !/^[A-Za-z0-9_-]{43}$/.test(s.key)
    || !Number.isSafeInteger(s.plaintext) || s.plaintext < 0 || s.plaintext > s.size
    || !Number.isSafeInteger(s.size) || s.size < 0 || !Number.isSafeInteger(s.sent)
    || s.sent < 0 || s.sent > s.size || typeof s.finishing !== "boolean"
    || (s.finishing && s.sent !== s.size) || !Number.isSafeInteger(s.chunkSize)
    || !Number.isSafeInteger(s.ttl) || typeof s.burn !== "boolean") throw new Error("Invalid upload checkpoint");
  return s;
}

export function forgetShare(expected?: string): void {
  const raw = localStorage.getItem(slot);
  if (!raw) return;
  if (!expected) localStorage.removeItem(slot); // logout also retires malformed records
  const file = JSON.parse(raw)?.file;
  if (expected && file !== expected) return;
  if (expected) localStorage.removeItem(slot);
  if (/^relayium-[a-f0-9-]{36}$/.test(file)) {
    void directory().then(dir => dir.removeEntry(file)).catch(() => {});
  }
}

export async function withShareLock<T>(run: () => Promise<T>): Promise<T> {
  return navigator.locks.request(slot, { ifAvailable: true }, async lock => {
    if (!lock) throw new Error("Another tab owns this upload");
    return run();
  });
}

export function checkpoint(s: SavedShare, sent: number, finishing = false) {
  if (pendingShare(s.owner)?.file !== s.file) throw new Error("Upload retired");
  s.sent = Math.max(sent, s.sent);
  s.finishing = finishing;
  localStorage.setItem(slot, JSON.stringify(s));
}

export interface CollectionSpool {
  directory: string;
  checkpoint: (s: SavedShare) => Promise<void>;
}

export async function spoolShare(s: SavedShare, frames: AsyncIterable<Uint8Array<ArrayBuffer>>,
  signal: AbortSignal, progress: (bytes: number) => void, guest?: CollectionSpool) {
  if (!guest && localStorage.getItem(slot)) throw new Error("Pending upload");
  const dir = await directory(guest?.directory);
  // A tab can die after closing the OPFS writer but before publishing
  // metadata. Under the exclusive lock no other staging file is live.
  for await (const name of dir.keys()) {
    if (/^relayium-[a-f0-9-]{36}$/.test(name)) await dir.removeEntry(name).catch(() => {});
  }
  const handle = await dir.getFileHandle(s.file, { create: true });
  try {
    const writer = await handle.createWritable();
    let size = 0;
    try {
      for await (const frame of frames) {
        signal.throwIfAborted();
        await writer.write(frame);
        progress(size += frame.byteLength);
      }
      if (size !== s.size) throw new Error("Invalid encrypted length");
      await writer.close();
    } catch (e) {
      await writer.abort().catch(() => {});
      throw e;
    }
    signal.throwIfAborted();
    if (!guest && localStorage.getItem(slot)) throw new Error("Pending upload");
    if (guest) await guest.checkpoint(s);
    else localStorage.setItem(slot, JSON.stringify(s));
  } catch (e) {
    await dir.removeEntry(s.file).catch(() => {});
    throw e;
  }
}

export async function* readShare(s: SavedShare, offset: number, step: number, signal?: AbortSignal, verify?: CryptoKey, guest?: CollectionSpool) {
  const dir = await directory(guest?.directory);
  const file = await (await dir.getFileHandle(s.file)).getFile();
  if (file.size !== s.size) throw new Error("Incomplete encrypted copy");
  if (verify) {
    // A same-size damaged spool must never be finalized. Verify the exact
    // snapshot we will replay, including a partially accepted frame.
    const decoder = new StoreDecryptor(verify);
    for (let i = 0; i < s.size; i += step) {
      signal?.throwIfAborted();
      const bytes = await file.slice(i, i + step).arrayBuffer();
      for await (const _ of decoder.push(new Uint8Array(bytes))) { /* verify only */ }
    }
    await decoder.end(s.plaintext).next();
  }
  for (let i = offset; i < s.size; i += step) {
    signal?.throwIfAborted();
    const bytes = await file.slice(i, i + step).arrayBuffer();
    if (bytes.byteLength !== Math.min(step, s.size - i)) throw new Error("Short local read");
    yield new Uint8Array(bytes);
  }
}

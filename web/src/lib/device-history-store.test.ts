// @vitest-environment node
import { afterEach, expect, it, vi } from "vitest";
import { restoreSavedHistory } from "./device-history-store";

afterEach(() => vi.unstubAllGlobals());

// Keep real WebCrypto. Only model the read-only IndexedDB transaction here.
function provideRows(key: CryptoKey | undefined, ids: string[], rows: unknown[]) {
  const request = (result: unknown) => {
    const r = { result, onsuccess: () => {} };
    queueMicrotask(() => r.onsuccess());
    return r;
  };
  const db = {
    close() {},
    transaction: () => ({
      objectStore: () => ({
        get: () => request(key ? { key, generation: "first" } : undefined),
        getAll: () => request(rows),
        getAllKeys: () => request(ids.map(id => ["alice", id])),
      }),
    }),
  };
  vi.stubGlobal("IDBKeyRange", { bound: () => null });
  vi.stubGlobal("indexedDB", { open: () => request(db) });
}

it("recovers good records alongside corrupt, misplaced and foreign envelopes", async () => {
  const key = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  const row = { id: "good", device: "laptop", peer: "other", at: 50, fields: ["draft"] };
  const seal = async (account: string, id: string) => {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const additionalData = new TextEncoder().encode(JSON.stringify([account, id]));
    const ciphertext = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData }, key,
      new TextEncoder().encode(JSON.stringify({ ...row, id })));
    return { id, iv, ciphertext };
  };
  const good = await seal("alice", row.id);
  provideRows(key, ["empty", "foreign", "good", "misplaced", "broken"],
    [null, await seal("bob", "foreign"), good, good, { ...good, id: "broken" }]);
  expect(await restoreSavedHistory("alice")).toEqual({ enabled: true, failed: true, records: [row] });
  provideRows(key, ["good"], [good]);
  expect(await restoreSavedHistory("alice")).toEqual({ enabled: true, failed: false, records: [row] });
});

it("distinguishes an orphaned encrypted record from an empty disabled account", async () => {
  provideRows(undefined, ["orphan"], [{}]);
  expect(await restoreSavedHistory("alice")).toEqual({ enabled: false, failed: true, records: [] });
  provideRows(undefined, [], []);
  expect(await restoreSavedHistory("alice")).toEqual({ enabled: false, failed: false, records: [] });
});

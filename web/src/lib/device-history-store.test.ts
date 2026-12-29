// @vitest-environment node
import { afterEach, expect, it, vi } from "vitest";
import { restoreSavedHistory } from "./device-history-store";

afterEach(() => vi.unstubAllGlobals());

// Keep real WebCrypto. Only model the read-only IndexedDB transaction here.
function provideRows(key: CryptoKey | undefined, ids: string[], rows: unknown[], replaceAfterFirstPage = false) {
  const request = (result: unknown) => {
    const r = { result, onsuccess: () => {} };
    queueMicrotask(() => r.onsuccess());
    return r;
  };
  let page = 0;
  const db = {
    close() {},
    transaction: () => ({
      objectStore: () => ({
        get: () => request(key ? { key, generation: replaceAfterFirstPage && page++ ? "next" : "first" } : undefined),
        getAll: (start: number, count: number) => request(rows.slice(start, start + count)),
        getAllKeys: (start: number, count: number) => request(ids.slice(start, start + count).map(id => ["alice", id])),
      }),
    }),
  };
  vi.stubGlobal("IDBKeyRange", {
    bound: (lower: string[], _upper: unknown, open: boolean) => open ? ids.indexOf(lower[1]) + 1 : 0,
  });
  vi.stubGlobal("indexedDB", {
    open: () => request(db),
    cmp: (a: string[], b: string[]) => ids.indexOf(a[1]) - ids.indexOf(b[1]),
  });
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

it("restores complete pages exactly once and discards pages from an earlier generation", async () => {
  const key = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  const ids = Array.from({ length: 257 }, (_, i) => String(i).padStart(3, "0"));
  const rows = await Promise.all(ids.map(async id => {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const additionalData = new TextEncoder().encode(JSON.stringify(["alice", id]));
    const data = { id, device: "desktop", peer: "peer", at: Number(id), fields: ["file"] };
    const ciphertext = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData }, key,
      new TextEncoder().encode(JSON.stringify(data)));
    return { id, iv, ciphertext };
  }));
  provideRows(key, ids, rows);
  const saved = await restoreSavedHistory("alice");
  expect(saved.failed).toBe(false);
  expect(saved.records.map(row => row.id)).toEqual(ids);
  provideRows(key, ids, rows, true);
  expect(await restoreSavedHistory("alice")).toEqual({ enabled: true, failed: true, records: [] });
});

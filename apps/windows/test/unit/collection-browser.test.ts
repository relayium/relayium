import { mkdtemp, rm, readdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { expect, it, vi } from "vitest";
import { receiveCollection } from "../../src/main/features/collection-receive.js";
import { StoredReceiveService } from "../../src/main/features/stored-receive.js";
import { inboxRuntime } from "../../src/main/inbox/runtime.js";
import { storedRuntime } from "../../src/main/stored/runtime.js";

// Optional loopback fixture shared with the Android and Swift browser-submission tests.
// Only native file handles are simulated. The service, keys, range reads and disk cache are real.
const fixture = vi.hoisted(() => ({ directory: "", byte: 93 }));
const size = 64 * 1024 * 1024;
vi.mock("../../src/main/storage.js", () => ({
  currentDataRoot: () => ({ ok: true, path: fixture.directory }),
}));
vi.mock("../../src/main/io/native-source.js", () => ({
  createNativeSourceProvider: () => ({
    async open() {
      return {
        size,
        async read(at: number, n: number) {
          return { bytes: new Uint8Array(n).fill(fixture.byte), eof: at + n === size };
        },
        async close() { return "closed"; },
      };
    },
    async dispose() {},
  }),
}));

const origin = "http://127.0.0.1:19193";
it.skipIf(process.env.RELAYIUM_COLLECTION_FIXTURE !== origin)(
  "resumes a browser submission after reopening the Windows client and only marks a completed save",
  async () => {
    await inboxRuntime(() => import(new URL("../../dist/main/inbox-runtime.js", import.meta.url).href));
    await storedRuntime(() => import(new URL("../../dist/main/stored-runtime.js", import.meta.url).href));
    fixture.directory = await mkdtemp(join(tmpdir(), "collection-test-"));
    let marks = 0;
    const ranges: (string | null)[] = [];
    const original = globalThis.fetch;
    vi.stubGlobal("fetch", (input: string, init: RequestInit) => {
      const url = new URL(input);
      if (url.origin !== origin) throw Error("Loopback only");
      if (url.pathname.endsWith("/blob")) ranges.push(new Headers(init.headers).get("range"));
      if (url.pathname.endsWith("/marks")) marks++;
      return original(url, init);
    });
    let received = 0;
    let published = 0;
    const attempt = (interrupt: boolean) => ({
      origin, document: interrupt ? 1 : 2, current: () => true,
      code: process.env.COLLECTION_TEST_CODE ?? "", bearer: process.env.COLLECTION_TEST_SESSION ?? "",
      reference: process.env.COLLECTION_TEST_REF ?? "", signal: new AbortController().signal,
      service: new StoredReceiveService({
        pickDestination: async () => ({rootPath: fixture.directory, authorityId: "fixture"}),
        destination: async () => ({
          fileCount: 1, assertAuthority() {}, async begin() {}, async finish() {}, async cancel() {},
          async write(_index, chunk) {
            if (!chunk.every(b => b === 93)) throw Error("Unexpected test data");
            received += chunk.length;
            if (interrupt && received >= 2 * 1024 * 1024) throw Error("Interrupted write");
          },
          async publish() {
            published++;
            return {status: "complete", publishedCount: 1, total: 1};
          },
        }),
      }),
    });
    try {
      expect(await receiveCollection(attempt(true))).toBe("failed");
      expect(received).toBeGreaterThanOrEqual(2 * 1024 * 1024);
      expect(marks).toBe(0);
      expect(published).toBe(0);
      received = 0;
      expect(await receiveCollection(attempt(false))).toBe("saved");
      expect(ranges).toEqual([null, expect.stringMatching(/^bytes=[1-9][0-9]+-/)]);
      expect(received).toBe(size);
      expect(published).toBe(1);
      const compare = async () => fixture.directory;
      expect(await receiveCollection({...attempt(false), compare})).toBe("match");
      fixture.byte = 94;
      expect(await receiveCollection({...attempt(false), compare})).toBe("mismatch");
      expect(marks).toBe(1);
      expect(published).toBe(1);
      const paths = await readdir(fixture.directory, { recursive: true });
      expect(paths.filter(p => p.endsWith(".cipherpart"))).toEqual([]);
    } finally {
      vi.unstubAllGlobals();
      await rm(fixture.directory, {recursive:true, force:true});
    }
  }, 60000,
);

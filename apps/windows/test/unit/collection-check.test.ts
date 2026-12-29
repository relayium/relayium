import { expect, it, vi } from "vitest";
import { compareCollection } from "../../src/main/features/collection-check.js";
import type { NativeSourceProvider } from "../../src/main/io/native-source.js";

const plan = { totalBytes: 3, cipherBytes: 43, manifest: [
  {name: "empty", size: 0}, {name: "dir/a", size: 2}, {name: "b", size: 1},
] };
const root = "C:\\fixture";

it("authenticates the entire download before checking a moved folder and closes every handle", async () => {
  let authenticated = false;
  async function* stream() {
    yield new Uint8Array([1]);
    yield new Uint8Array([2, 3]);
    authenticated = true;
  }
  const close = vi.fn(async () => "closed" as const);
  let last = 3;
  const provider: NativeSourceProvider = {
    openCount: 0,
    async open(path) {
      expect(authenticated).toBe(true);
      const bytes = path === root + "\\empty" ? [] : path === root + "\\dir\\a" ? [1, 2] : [last];
      return {
        size: bytes.length, identity: { volumeSerial: "a".repeat(16), fileId: "b".repeat(32) },
        async read(at, n) { return { bytes: new Uint8Array(bytes.slice(at, at + n)), eof: true }; },
        close,
      };
    },
    async dispose() { return { leftover: 0, exitCode: 0 }; },
  };
  expect(await compareCollection(root, plan, stream(), provider, () => {})).toBe(true);
  last = 4;
  expect(await compareCollection(root, plan, stream(), provider, () => {})).toBe(false);
  expect(close).toHaveBeenCalledTimes(6);
  async function* broken() { yield new Uint8Array([1, 2, 3]); throw Error("bad tail"); }
  await expect(compareCollection(root, plan, broken(), provider, () => {})).rejects.toThrow("bad tail");
  expect(close).toHaveBeenCalledTimes(6);
});

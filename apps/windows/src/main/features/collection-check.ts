import { createHash } from "node:crypto";
import { win32 } from "node:path";
import type { NativeSourceProvider } from "../io/native-source.js";
import { MAX_SOURCE_READ_BYTES } from "../io/native-source-client.js";
import type { StoredWritePlan } from "../stored/manifest.js";

// Only call with a validated Windows write plan and a main-process folder grant.
// Complete the authenticated download before comparing any local data.
export async function compareCollection(
  root: string, plan: StoredWritePlan, plain: AsyncIterable<Uint8Array>,
  source: NativeSourceProvider, check: () => void,
): Promise<boolean> {
  const expected: string[] = [];
  let offset = 0, hash = createHash("sha256");
  function finishFiles() {
    while (plan.manifest[expected.length]?.size === offset) {
      expected.push(hash.digest("hex"));
      offset = 0;
      hash = createHash("sha256");
    }
  }
  finishFiles();
  for await (const chunk of plain) {
    check();
    for (let i = 0; i < chunk.length;) {
      const file = plan.manifest[expected.length];
      if (!file) throw Error("Excess collection bytes");
      const n = Math.min(chunk.length - i, file.size - offset);
      hash.update(chunk.subarray(i, i + n));
      offset += n;
      i += n;
      finishFiles();
    }
  }
  if (expected.length !== plan.manifest.length) throw Error("Short collection");
  for (const [index, file] of plan.manifest.entries()) {
    check();
    const handle = await source.open(win32.join(root, file.name));
    try {
      if (handle.size !== file.size) return false;
      const local = createHash("sha256");
      for (let at = 0; at < handle.size;) {
        check();
        const { bytes } = await handle.read(at, Math.min(MAX_SOURCE_READ_BYTES, handle.size - at));
        if (!bytes.length || bytes.length > handle.size - at) return false;
        local.update(bytes);
        at += bytes.length;
      }
      if (local.digest("hex") !== expected[index]) return false;
    } finally {
      if (await handle.close() !== "closed") throw Error("Failed to close collection source");
    }
  }
  check();
  return true;
}

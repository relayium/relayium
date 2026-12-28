import { createHash } from "node:crypto";
import { lstat, readdir, statfs } from "node:fs/promises";
import type { InboxFiles } from "./files.js";

type Files = Pick<InboxFiles, "readFile" | "writeAtomic" | "remove">;
const BLOCK = 1 << 20;

// Atomic ciphertext blocks in the same private account store as the journal.
// Always leave a tail for the current claim. The receiver authenticates every
// replayed frame before it can reach staging, including frames spanning blocks.
export class CipherPrefix {
  private offset = 0;
  private used = 0;
  private readonly buffer = new Uint8Array(BLOCK);
  private writable = true;

  constructor(private files: Files, private base: string, private size: number,
              private cacheBudget = size) {}

  static async prune(files: Files, directory: string) {
    const cutoff = Date.now() - 86400000;
    for (const name of await readdir(directory).catch(() => [])) {
      if (!/^[a-f0-9]{64}\.\d{1,10}\.cipherpart$/.test(name)) continue;
      const path = directory + "/" + name;
      const info = await lstat(path).catch(() => null);
      if (info?.isFile() && info.mtimeMs < cutoff) await files.remove(path).catch(() => {});
    }
  }

  static async open(files: Files, directory: string, id: string, size: number, availableBytes?: number) {
    if (size <= BLOCK || size > 4 * 2 ** 30) return;
    const free = availableBytes ?? await statfs(directory)
      .then(disk => disk.bavail * disk.bsize).catch(() => 0);
    const cacheBudget = free - size - (32 << 20);
    if (cacheBudget < 0) return;
    const tag = createHash("sha256").update(JSON.stringify([id, size])).digest("hex");
    const base = directory + "/" + tag;
    return new CipherPrefix({
      readFile: async path => {
        const info = await lstat(path);
        if (!info.isFile() || info.size !== BLOCK || info.nlink !== 1) throw new Error("Invalid cache block");
        return files.readFile(path);
      },
      writeAtomic: (path, data) => files.writeAtomic(path, data),
      remove: path => files.remove(path),
    }, base, size, cacheBudget);
  }

  private path(at: number) { return this.base + "." + at + ".cipherpart"; }

  async *replay() {
    while (this.offset + BLOCK < this.size) {
      const data = await this.files.readFile(this.path(this.offset)).catch(() => null);
      if (data?.length !== BLOCK) return;
      this.offset += BLOCK;
      yield data;
    }
  }

  async append(data: Uint8Array) {
    // Only count contiguous blocks actually replayed. A missing block
    // must not give us credit for later files still on disk.
    if (this.size - this.offset > this.cacheBudget) this.writable = false;
    for (let i = 0; this.writable && i < data.length && this.offset + BLOCK < this.size;) {
      const n = Math.min(BLOCK - this.used, data.length - i);
      this.buffer.set(data.subarray(i, i + n), this.used);
      this.used += n;
      i += n;
      if (this.used === BLOCK) {
        try { await this.files.writeAtomic(this.path(this.offset), this.buffer); }
        catch { this.writable = false; return; }
        this.offset += BLOCK;
        this.used = 0;
      }
    }
  }

  async discard() {
    for (let at = 0; at < this.offset; at += BLOCK) {
      await this.files.remove(this.path(at)).catch(() => {});
    }
  }
}

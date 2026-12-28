import { describe, it, expect, vi, afterEach } from "vitest";
import { settleWithFakeTimers } from "./settle-fake-timers";
import v8 from "node:v8";
import vm from "node:vm";
import {
  uploadFile,
  uploadRecoverableShare,
  uploadFileResumable,
  fetchMeta,
  buildDownloadLink,
  parseDownloadKey,
  downloadBlob,
  keyFromFragment,
  uploadBufferPeak,
  UploadError,
  UploadIncompleteError,
  InvalidUploadIdError,
  InvalidStoredObjectIdError,
  StoredDownloadHttpError,
  DownloadNetworkError,
} from "./stored-file";
import {
  decryptManifest,
  generateStoreKey,
  encryptFiles,
  encryptManifest,
  cipherSizeFor,
  StoreDecryptor,
  STORE_CHUNK_SIZE,
} from "./store-crypto";

// Concatenate Uint8Array parts into a single buffer.
function concat(parts: Uint8Array[]): Uint8Array {
  const total = parts.reduce((n, p) => n + p.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const p of parts) {
    out.set(p, off);
    off += p.length;
  }
  return out;
}

function bytesToBase64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

afterEach(() => vi.unstubAllGlobals());

// A forced full GC, so a memory measurement reads live bytes instead of whatever
// V8 has not swept yet. Vitest runs without --expose-gc, so unlock it in-process.
function exposeGc(): (() => void) | undefined {
  try {
    v8.setFlagsFromString("--expose-gc");
    return vm.runInNewContext("gc") as () => void;
  } catch {
    return undefined;
  }
}

// A minimal XMLHttpRequest double for the upload path — uploadFile POSTs via XHR
// (not fetch) so it can report real upload progress. Captures the sent body and
// open() args, and settles onload/onerror on a microtask from the given config.
interface XHRConfig { status: number; response: string; network: boolean }
function installFakeXHR(cfg: XHRConfig) {
  const captured = { body: null as Blob | null, url: "", method: "", withCredentials: false, headers: new Headers() };
  class FakeXHR {
    withCredentials = false;
    status = 0;
    responseText = "";
    upload = { onprogress: null as ((e: { lengthComputable: boolean; loaded: number; total: number }) => void) | null };
    onload: (() => void) | null = null;
    onerror: (() => void) | null = null;
    onabort: (() => void) | null = null;
    setRequestHeader(k: string, v: string) { captured.headers.set(k, v); }
    open(method: string, url: string) { captured.method = method; captured.url = url; }
    send(body: Blob) {
      captured.body = body;
      captured.withCredentials = this.withCredentials;
      queueMicrotask(() => {
        if (cfg.network) { this.onerror?.(); return; }
        this.upload.onprogress?.({ lengthComputable: true, loaded: body.size, total: body.size });
        this.status = cfg.status;
        this.responseText = cfg.response;
        this.onload?.();
      });
    }
    abort() { this.onabort?.(); }
  }
  vi.stubGlobal("XMLHttpRequest", FakeXHR);
  return captured;
}

describe("buildDownloadLink", () => {
  it("puts id in the path and key in the fragment", () => {
    expect(buildDownloadLink("https://relayium.app", "abc", "KEY")).toBe(
      "https://relayium.app/d/abc#k=KEY",
    );
  });
});

describe("parseDownloadKey", () => {
  it("extracts a base64url key from #k=", () => {
    expect(parseDownloadKey("#k=AbC-_123")).toBe("AbC-_123");
  });
  it("returns empty for missing or malformed fragments", () => {
    expect(parseDownloadKey("")).toBe("");
    expect(parseDownloadKey("#t=abc")).toBe("");
    expect(parseDownloadKey("#k=")).toBe("");
  });
});

describe("uploadFile", () => {
  it.each([0, 1, 3, -1, 0.5, "0", null, Number.MAX_SAFE_INTEGER + 1])("only accepts a safe download limit (%s)", async (maxDownloads) => {
    const response = JSON.stringify({ id: "file42", expiresAt: 999, ttlSeconds: 3600, maxDownloads });
    const cap = installFakeXHR({ status: 200, response, network: false });
    const out = await uploadFile([new File(["a"], "test.txt")], { burnAfterRead: false, ttl: 86400 });
    expect(cap.headers.get("X-Relayium-Upload-Policy")).toBe("1");
    expect(out.maxDownloads).toBe([0, 1, 3].includes(maxDownloads as number) ? maxDownloads : undefined);
    expect(out.ttlSeconds).toBe(3600);
  });

  it("POSTs to /api/files with query + credentials and returns id/expiresAt/key", async () => {
    const cap = installFakeXHR({ status: 200, response: JSON.stringify({ id: "file42", expiresAt: 999 }), network: false });
    const file = new File([new Uint8Array([1, 2, 3])], "secret.txt");
    const out = await uploadFile([file], { burnAfterRead: true, ttl: 3600 });
    expect(out.id).toBe("file42");
    expect(out.expiresAt).toBe(999);
    expect(out.key.length).toBeGreaterThan(0);
    expect(cap.method).toBe("POST");
    expect(cap.url).toBe("/api/files?burnAfterRead=1&ttl=3600");
    expect(cap.withCredentials).toBe(true);
    expect(cap.body).toBeInstanceOf(Blob);
  });

  it("throws UploadError with the HTTP status on failure", async () => {
    installFakeXHR({ status: 413, response: "", network: false });
    const file = new File([new Uint8Array([1])], "x");
    await expect(uploadFile([file], { burnAfterRead: false, ttl: 0 })).rejects.toMatchObject({
      status: 413,
    });
    await expect(uploadFile([file], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(UploadError);
  });

  it("throws UploadError(0) on a network error", async () => {
    installFakeXHR({ status: 0, response: "", network: true });
    const file = new File([new Uint8Array([1])], "x");
    await expect(uploadFile([file], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(UploadError);
  });

  it("reports the encrypting phase then the uploading phase", async () => {
    installFakeXHR({ status: 200, response: JSON.stringify({ id: "x", expiresAt: 0 }), network: false });
    const file = new File([new Uint8Array(100)], "data.bin");
    const phases: string[] = [];
    await uploadFile([file], { burnAfterRead: false, ttl: 0 }, (p) => {
      if (phases[phases.length - 1] !== p.phase) phases.push(p.phase);
    });
    expect(phases).toEqual(["encrypting", "uploading"]);
  });
});

async function toBytes(body: unknown): Promise<Uint8Array> {
  if (body instanceof Uint8Array) return body;
  return new Uint8Array(await (body as Blob).arrayBuffer());
}

// A fetch double for the resumable upload endpoints. init hands back a chunkSize,
// PATCH appends by offset (409 on a gap, idempotent ack on an overshoot — this
// mirrors uploads_resumable.go), GET reports the offset, finalize returns
// id/expiresAt. It keeps every committed byte so a test can decrypt the assembled
// ciphertext and prove the stream was reassembled correctly.
//   failPatches:    the first N PATCH fetches reject (network error), nothing committed.
//   partialPatches: the first N PATCH fetches commit *half* the body and then reject
//                   — the real server does exactly this (`sess.received = newSize`
//                   even on error), leaving the committed offset inside the chunk.
//   roomExpiry:     the pre-upload deadline the append/probe responses carry
//                   (`expiresAt`), as a pair-room server does. Absent by
//                   default, which is both an ordinary upload and any server too
//                   old to answer it.
//   failOffsets:    the first N resume probes (GET) reject, so a lost append
//                   answer stays lost.
//   initStatus:     answer init with this status instead of opening a session.
function installFakeUploadFetch(opts?: {
  chunkSize?: number;
  failPatches?: number;
  partialPatches?: number;
  roomExpiry?: number;
  failOffsets?: number;
  initStatus?: number;
}) {
  // patchBytes = 实际发出的 PATCH body 字节总数；staleBytes = 其中落在服务端**已经
  // 确认过**的偏移上、被幂等 ack 掉一个字节都没写进去的部分。两者一起是「重放缓冲
  // 有没有退化成整块重发」的直接度量：正确实现续传时先 GET 到真实偏移、只补那一截，
  // staleBytes 恒为 0；退化成从块起点整块重发就会把已确认的半个块再发一遍。
  const state = { received: 0, patches: 0, patchBytes: 0, staleBytes: 0, emptyPatches: 0, offsetProbes: 0, finalized: false, committed: [] as Uint8Array[] };
  const chunkSize = opts?.chunkSize ?? 8;
  let failsLeft = opts?.failPatches ?? 0;
  let partialsLeft = opts?.partialPatches ?? 0;
  let offsetFailsLeft = opts?.failOffsets ?? 0;
  // Spread over every body that reports one, so a test cannot pass by reading it
  // from a single lucky response shape.
  const withExpiry = (body: Record<string, unknown>) =>
    opts?.roomExpiry === undefined ? body : { ...body, expiresAt: opts.roomExpiry };
  const json = (body: unknown, status = 200) => ({
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
  });
  const fetchMock = vi.fn(async (url: string, init?: RequestInit) => {
    const method = init?.method ?? "GET";
    if (method === "POST" && url.startsWith("/api/uploads?")) {
      if (opts?.initStatus) return json({}, opts.initStatus);
      return json({ uploadId: "u1", chunkSize });
    }
    if (method === "POST" && url.endsWith("/finalize")) {
      state.finalized = true;
      return json({ id: "id1", expiresAt: 123 });
    }
    if (method === "GET" && url === "/api/uploads/u1") {
      state.offsetProbes++;
      if (offsetFailsLeft > 0) {
        offsetFailsLeft--;
        throw new TypeError("network");
      }
      return json(withExpiry({ received: state.received }));
    }
    if (method === "PATCH" && url === "/api/uploads/u1") {
      if (failsLeft > 0) {
        failsLeft--;
        throw new TypeError("network");
      }
      state.patches++;
      const cr = (init!.headers as Record<string, string>)["Content-Range"];
      const start = Number(/bytes (\d+)-/.exec(cr)![1]);
      const buf = await toBytes(init!.body);
      state.patchBytes += buf.length; // 计在分支之前：被幂等 ack 掉的重发同样耗带宽
      // 空 PATCH 是客户端 bug（没有字节可发却还在发），真实服务端也不接受。记下来
      // 并当成致命错误，免得对端一路 ack 0 字节把客户端拖进死循环。
      if (buf.length === 0) {
        state.emptyPatches++;
        return json({}, 500);
      }
      if (start > state.received) return json(withExpiry({ received: state.received }), 409);
      if (start < state.received) {
        // stale start: ack, write nothing. 已确认的字节又被发了一遍 = 纯浪费带宽。
        state.staleBytes += Math.min(buf.length, state.received - start);
        return json(withExpiry({ received: state.received }));
      }
      if (partialsLeft > 0 && buf.length > 1) {
        partialsLeft--;
        const half = Math.floor(buf.length / 2);
        state.committed.push(buf.slice(0, half));
        state.received += half;
        throw new TypeError("network"); // connection reset after a partial write
      }
      state.committed.push(buf.slice());
      state.received += buf.length;
      return json(withExpiry({ received: state.received }));
    }
    throw new Error(`unexpected ${method} ${url}`);
  });
  vi.stubGlobal("fetch", fetchMock);
  return state;
}

// Decrypt everything the fake server committed and return the plaintext.
async function decryptCommitted(state: { committed: Uint8Array[] }, key: string): Promise<Uint8Array> {
  const dec = new StoreDecryptor(await keyFromFragment(key));
  const out: Uint8Array[] = [];
  for await (const pt of dec.push(concat(state.committed))) out.push(pt);
  for await (const pt of dec.end()) out.push(pt);
  return concat(out);
}

// A plaintext fixture that spans several 192 KiB store chunks, so the ciphertext
// is several frames and really has to be packed into more than one upload chunk.
// 客户端在同一个绝对偏移上必须永远发出同一个字节。任何冲突都说明它把缓冲区里
// 错误位置的字节当成了流的这一段。返回第一个冲突的偏移，没有冲突返回 -1。
function firstInconsistentOffset(sent: { start: number; bytes: Uint8Array }[]): number {
  const seen = new Map<number, number>();
  for (const s of sent) {
    for (let i = 0; i < s.bytes.length; i++) {
      const off = s.start + i;
      const prev = seen.get(off);
      if (prev === undefined) seen.set(off, s.bytes[i]);
      else if (prev !== s.bytes[i]) return off;
    }
  }
  return -1;
}

function multiChunkFixture(chunks = 3): { file: File; bytes: Uint8Array } {
  const bytes = new Uint8Array(STORE_CHUNK_SIZE * (chunks - 1) + 1234);
  for (let i = 0; i < bytes.length; i++) bytes[i] = i & 0xff;
  return { file: new File([bytes], "f.bin"), bytes };
}

describe("encrypted relative paths", () => {
  const names = ["projects/private-a/x.txt", "projects/private-b/x.txt"];
  const files = () => names.map((_, i) => new File([String(i)], "x.txt"));
  const options = { burnAfterRead: false, ttl: 3600, shareNames: names };
  async function check(body: unknown, key: string) {
    const bytes = await toBytes(body);
    expect(new TextDecoder().decode(bytes)).not.toContain("projects/");
    const size = new DataView(bytes.buffer, bytes.byteOffset).getUint32(0);
    const manifest = await decryptManifest(await keyFromFragment(key), bytes.slice(4, 4 + size));
    expect(manifest.files.map(f => f.name)).toEqual(names);
  }
  it("keeps directories inside the encrypted single-request body", async () => {
    const cap = installFakeXHR({ status: 200, response: JSON.stringify({ id: "id1", expiresAt: 123 }), network: false });
    const out = await uploadFile(files(), options);
    expect(cap.url).not.toContain("projects");
    await check(cap.body, out.key);
  });
  it("resumes a sealed directory from the checkpoint without reopening or leaking either path", async () => {
    const { pendingShare, recoverySlot } = await import("./upload-recovery");
    const chunks: Uint8Array[] = [];
    const dir = {
      async *keys() {},
      async getFileHandle() {
        return {
          async createWritable() {
            return { async write(b: Uint8Array) { chunks.push(b.slice()); }, async close() {}, async abort() {} };
          },
          async getFile() { return new Blob([concat(chunks) as BlobPart]); },
        };
      },
    };
    vi.stubGlobal("navigator", {
      locks: { request: (_id: string, _opts: unknown, fn: (l: object) => unknown) => fn({}) },
      storage: { getDirectory: async () => ({ getDirectoryHandle: async () => dir }) },
    });
    try {
      const controller = new AbortController();
      const server = installFakeUploadFetch({ chunkSize: 100 * 1024 });
      const real = fetch;
      const requests = vi.fn(async (url: string, init?: RequestInit) => {
        if (init?.method === "PATCH" && !controller.signal.aborted) {
          controller.abort();
          throw controller.signal.reason;
        }
        return real(url, init);
      });
      vi.stubGlobal("fetch", requests);
      await expect(uploadRecoverableShare(files(), options, () => {}, controller.signal, "owner")).rejects.toBeDefined();
      const saved = pendingShare("owner")!;
      expect(saved).toBeTruthy();
      expect(pendingShare("other")).toBeNull();
      expect(localStorage.getItem(recoverySlot)).not.toContain("projects");
      const result = await uploadRecoverableShare([], { burnAfterRead: false, ttl: 3600 },
        () => {}, new AbortController().signal, "owner", saved.file);
      expect(server.finalized).toBe(true);
      expect(result.key).toBe(saved.key);
      const starts = requests.mock.calls.filter(([url]) => url.startsWith("/api/uploads?"));
      expect(starts).toHaveLength(1);
      expect(requests.mock.calls.every(([url]) => !url.includes("projects"))).toBe(true);
      await check(starts[0][1]?.body, result.key);
    } finally {
      localStorage.removeItem(recoverySlot);
    }
  });
});

describe("uploadFileResumable", () => {
  it("uploads in chunks (init → PATCH×N → finalize) and returns id/key", async () => {
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024 });
    const { file, bytes } = multiChunkFixture(3);
    const out = await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 });
    expect(out.id).toBe("id1");
    expect(out.expiresAt).toBe(123);
    expect(out.key).toBeTruthy();
    expect(state.finalized).toBe(true);
    expect(state.patches).toBeGreaterThan(1); // ciphertext split across several chunks
    // The declared ?size= must match what actually arrived, and the assembled
    // ciphertext must decrypt back to the original bytes.
    expect(state.received).toBe(cipherSizeFor([file]));
    expect(await decryptCommitted(state, out.key)).toEqual(bytes);
  });

  it("declares the exact ciphertext size to init", async () => {
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024 });
    const { file } = multiChunkFixture(2);
    await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 });
    const initCall = (fetch as unknown as { mock: { calls: any[][] } }).mock.calls.find((c) =>
      String(c[0]).startsWith("/api/uploads?"),
    )!;
    expect(String(initCall[0])).toContain(`size=${cipherSizeFor([file])}`);
    expect(state.received).toBe(cipherSizeFor([file]));
  });

  it("resumes after a mid-upload network error", async () => {
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024, failPatches: 1 });
    const { file, bytes } = multiChunkFixture(3);
    const out = await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 });
    expect(out.id).toBe("id1");
    expect(state.finalized).toBe(true);
    expect(state.received).toBe(cipherSizeFor([file]));
    expect(await decryptCommitted(state, out.key)).toEqual(bytes);
  });

  it("resumes when the server's committed offset falls inside the chunk", async () => {
    // The server commits whatever landed before the reset, so the offset it
    // reports can be mid-chunk. Streaming means those bytes are no longer
    // re-sliceable from a Blob — the replay buffer has to serve them.
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024, partialPatches: 2 });
    const { file, bytes } = multiChunkFixture(3);
    const out = await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 });
    expect(state.finalized).toBe(true);
    // 直接断言（放在最前面，别让下面那条间接启发式先炸掉把它遮住）：重放只补服务端
    // 确认之后的那一截。退化成「从块起点整块重发」时 received/解密两条断言照样通过
    // （服务端对 start < received 是幂等 ack，只是白费带宽），所以必须单独盯住实际
    // 发出的字节。
    expect(state.staleBytes).toBe(0); // 已确认的字节一个都不该重发
    // 总量上界：1.0× 是密文本身，多出来的是两次模拟重置时在途丢掉的半个块（真实网络
    // 里也一样收不回来）。整块重发会再多出两个半块，把比值顶到 1.8× 以上。
    expect(state.patchBytes).toBeLessThan(cipherSizeFor([file]) * 1.5);
    // A partial commit really happened at an offset that is not a chunk boundary.
    expect(state.committed.length).toBeGreaterThan(state.patches - 2);
    expect(state.received).toBe(cipherSizeFor([file]));
    expect(await decryptCommitted(state, out.key)).toEqual(bytes);
  });

  it("keeps a single uploading phase — encryption is interleaved, not a phase", async () => {
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024 });
    const { file } = multiChunkFixture(3);
    const phases: string[] = [];
    const sent: number[] = [];
    const out = await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 }, (p) => {
      if (phases[phases.length - 1] !== p.phase) phases.push(p.phase);
      sent.push(p.sent);
      expect(p.total).toBe(cipherSizeFor([file]));
    });
    expect(out.id).toBe("id1");
    expect(phases).toEqual(["uploading"]);
    // Progress counts server-confirmed bytes: monotonic, ending at the full size.
    expect(sent).toEqual([...sent].sort((a, b) => a - b));
    expect(sent[sent.length - 1]).toBe(state.received);
  });

  // ── what a pre-upload's caller has to be able to learn from the wire ──────
  //
  // A pair-room upload MOVES the pairing code's deadline with every byte the
  // server commits, and until the append and the resume probe reported where it
  // landed, the only client that ever heard was one whose upload ran all the way
  // to finalize. These three cases carry that answer — and the one fact that
  // makes an unanswered failure interpretable — out to `onProgress`.
  it("carries the deadline an append answered with out to onProgress", async () => {
    installFakeUploadFetch({ chunkSize: 100 * 1024, roomExpiry: 4242 });
    const { file } = multiChunkFixture(3);
    const seen: number[] = [];
    await uploadFileResumable([file], { purpose: "pair_room", code: "483920" }, (p) => {
      if (p.expiresAt !== undefined) seen.push(p.expiresAt);
    });
    expect(seen.length, "every committed append's deadline is reported, not just the last").toBeGreaterThan(1);
    expect(new Set(seen)).toEqual(new Set([4242]));
  });

  it("recovers the deadline from the resume probe when an append's answer is lost", async () => {
    // The exact shape of the ambiguity: bytes went up, the response did not come
    // back. The probe the client sends to re-sync its offset is also where the
    // deadline those bytes bought is waiting.
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024, failPatches: 1, roomExpiry: 777 });
    const { file } = multiChunkFixture(3);
    const seen: number[] = [];
    await uploadFileResumable([file], { purpose: "pair_room", code: "483920" }, (p) => {
      if (p.expiresAt !== undefined) seen.push(p.expiresAt);
    });
    expect(state.offsetProbes, "the recovery path really ran").toBeGreaterThan(0);
    expect(seen).toContain(777);
  });

  it("says when bytes have gone on the wire, and does not say it before they have", async () => {
    // The one bit that makes a FAILED pre-upload interpretable: a failure after
    // this point may have committed bytes and moved the room's deadline, so the
    // caller may no longer speak with certainty about the old one. Before it,
    // nothing was sent and the old deadline is still the whole truth.
    //
    // Both halves in one case on purpose — the flag is only worth anything if it
    // is false somewhere, and an implementation that simply always sets it would
    // pass either half alone.
    installFakeUploadFetch({ chunkSize: 100 * 1024, failPatches: 9, failOffsets: 9, roomExpiry: 4242 });
    const { file } = multiChunkFixture(3);
    const afterBytes: boolean[] = [];
    await expect(
      uploadFileResumable([file], { purpose: "pair_room", code: "483920" }, (p) => afterBytes.push(!!p.onWire)),
    ).rejects.toThrow(UploadError);
    expect(afterBytes.some(Boolean), "an upload whose appends all failed still put bytes on the wire").toBe(true);

    installFakeUploadFetch({ chunkSize: 100 * 1024, initStatus: 503 });
    const beforeBytes: boolean[] = [];
    await expect(
      uploadFileResumable([file], { purpose: "pair_room", code: "483920" }, (p) => beforeBytes.push(!!p.onWire)),
    ).rejects.toThrow(UploadError);
    expect(beforeBytes.some(Boolean), "an upload refused at init never reached the wire").toBe(false);
  });

  it("keeps the packing buffer bounded regardless of file size", async () => {
    // 本任务的核心交付：旧实现把全部密文攒进数组再 new Blob，峰值 ≈ 2× 密文。
    // 现在驻留的只有「已加密未确认」的那一段，上界是 chunkSize + 一帧。
    const chunkSize = 256 * 1024;
    const state = installFakeUploadFetch({ chunkSize });
    const bytes = new Uint8Array(STORE_CHUNK_SIZE * 40); // 7.5 MiB，远大于 chunkSize
    const file = new File([bytes], "big.bin");
    await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 });
    expect(state.received).toBe(cipherSizeFor([file]));
    expect(uploadBufferPeak()).toBeLessThanOrEqual(chunkSize + STORE_CHUNK_SIZE + 20);
    expect(uploadBufferPeak()).toBeLessThan(state.received / 4); // 与文件大小无关
  });

  it("falls back to the single POST when /api/uploads is unavailable", async () => {
    // An old server 404s the init endpoint...
    vi.stubGlobal("fetch", vi.fn(async () => ({ ok: false, status: 404, json: async () => ({}) })));
    // ...so the flow falls back to the single-shot XHR POST /api/files.
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const file = new File([new Uint8Array(40)], "f.bin");
    const out = await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 });
    expect(out.id).toBe("fid");
    expect(captured.url).toContain("/api/files");
  });

  it("never re-uploads through the single POST once a PATCH has gone out (B1)", async () => {
    // Before L1 R4 a 500 on the second PATCH fell back to the single-shot XHR and
    // re-sent the whole file while the first chunk was already committed and
    // metered: a second object and a second debit. A 5xx is now retried against
    // the SAME session and, if it never makes progress, reported as an
    // UploadIncompleteError carrying the confirmed offset.
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    let received = 0;
    let patches = 0;
    let finalized = false;
    const json = (body: unknown, status = 200) => ({
      ok: status >= 200 && status < 300,
      status,
      json: async () => body,
    });
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init?: RequestInit) => {
        const method = init?.method ?? "GET";
        if (method === "POST" && url.startsWith("/api/uploads?")) return json({ uploadId: "u1", chunkSize: 100 * 1024 });
        if (method === "POST" && url.endsWith("/finalize")) {
          finalized = true;
          return json({ id: "id1", expiresAt: 1 });
        }
        if (method === "GET") return json({ received });
        patches++;
        if (patches > 1) return json({}, 500); // every later PATCH fails, nothing committed
        received += (await toBytes(init!.body)).length;
        return json({ received });
      }),
    );
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const { file } = multiChunkFixture(3);

    const out = await settleWithFakeTimers(uploadFileResumable([file], { burnAfterRead: false, ttl: 0 }));
    vi.useRealTimers();
    expect(captured.url, "no single-shot re-upload").toBe("");
    expect(out).toBeInstanceOf(UploadIncompleteError);
    expect((out as UploadIncompleteError).status).toBe(500);
    expect((out as UploadIncompleteError).committedBytes).toBe(received);
    expect(patches).toBe(1 + 5); // bounded: five consecutive attempts without progress
    expect(finalized).toBe(false);
    expect(captured.url).toBe(""); // no single-shot re-upload
    expect(captured.body).toBeNull();
  });

  for (const status of [404, 405]) {
    it(`still falls back when init answers ${status} (nothing was sent), without a single PATCH`, async () => {
      const calls: string[] = [];
      vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
        calls.push(`${init?.method ?? "GET"} ${url}`);
        return { ok: false, status, json: async () => ({}) };
      }));
      const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
      const out = await uploadFileResumable([new File([new Uint8Array(4096)], "f.bin")], { burnAfterRead: false, ttl: 0 });
      expect(out.id).toBe("fid");
      expect(captured.url).toContain("/api/files");
      expect(calls.filter((c) => c.startsWith("PATCH"))).toEqual([]);
    });
  }

  it("refuses to fall back to the single POST for a large file", async () => {
    // 单发路径把整份密文攒起来再 new Blob 复制一遍，峰值约 2× 密文。1 GiB 文件回落
    // ≈ 2 GiB 峰值 = 手机标签页直接崩，用户连重试按钮都点不到。所以密文超过阈值时
    // 必须把原始错误抛出去，而不是"好心"回落。
    vi.stubGlobal("fetch", vi.fn(async () => ({ ok: false, status: 404, json: async () => ({}) })));
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    // 只伪造 size：cipherSizeFor 只读它，于是不用真的分配几百 MiB 就能走到阈值判断。
    const big = new File([new Uint8Array(40)], "big.bin");
    Object.defineProperty(big, "size", { value: 512 << 20 });

    await expect(uploadFileResumable([big], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(
      UploadError,
    );
    // 关键断言：单发请求根本没发出去。回落发生的话这里会是 "/api/files?..."。
    expect(captured.url).toBe("");
    expect(captured.body).toBeNull();
  });

  it("still falls back for a small file (the size gate must not kill the safety net)", async () => {
    // 上一条的对照组：同样的失败信号，小文件必须继续走既有的回落退路。
    vi.stubGlobal("fetch", vi.fn(async () => ({ ok: false, status: 404, json: async () => ({}) })));
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const small = new File([new Uint8Array(4096)], "small.bin");

    const out = await uploadFileResumable([small], { burnAfterRead: false, ttl: 0 });
    expect(out.id).toBe("fid");
    expect(captured.url).toContain("/api/files");
  });

  it("gives up instead of replaying from an offset behind the buffered bytes", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    // 网络错误后服务端把已确认偏移退到我们保留的字节之前（会话丢失/被重建）。那些
    // 字节已经不在重放缓冲里了：硬发只会把缓冲区里错误位置的字节当成流的这一段发
    // 出去（chunk.subarray(负数) 是从**尾部**取），静默写出一份错位的密文。
    const sent: { start: number; bytes: Uint8Array }[] = [];
    let received = 0;
    let finalized = false;
    let rewound = false;
    const json = (body: unknown, status = 200) => ({
      ok: status >= 200 && status < 300,
      status,
      json: async () => body,
    });
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init?: RequestInit) => {
        const method = init?.method ?? "GET";
        if (method === "POST" && url.startsWith("/api/uploads?")) return json({ uploadId: "u1", chunkSize: 100 * 1024 });
        if (method === "POST" && url.endsWith("/finalize")) {
          finalized = true;
          return json({ id: "id1", expiresAt: 1 });
        }
        if (method === "GET") return json({ received });
        const cr = (init!.headers as Record<string, string>)["Content-Range"];
        const start = Number(/bytes (\d+)-/.exec(cr)![1]);
        const buf = await toBytes(init!.body);
        sent.push({ start, bytes: buf.slice() });
        if (!rewound && start > 0) {
          rewound = true;
          received = 0; // 连接重置，会话连同已收字节一起没了
          throw new TypeError("network");
        }
        received = start + buf.length;
        return json({ received });
      }),
    );
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const { file } = multiChunkFixture(3);

    const out = await settleWithFakeTimers(uploadFileResumable([file], { burnAfterRead: false, ttl: 0 }));
    vi.useRealTimers();
    // 直接断言：同一个绝对偏移上，客户端从头到尾只发出过同一个字节。
    expect(firstInconsistentOffset(sent)).toBe(-1);
    // 不硬着头皮 finalize 一份错位的密文；也不再整份单发重传（B1：已发出的前缀
    // 可能已被提交计费）。如实报错。
    expect(out).toBeInstanceOf(UploadError);
    expect(captured.url).toBe("");
    expect(finalized).toBe(false);
  });

  it("aborts instead of PATCHing nothing when the declared size overshoots", async () => {
    // 一个 .size 撒谎（大于真实内容）的 File —— 文件在上传途中被截断就是这样。
    // cipherSizeFor 按 size 算，实际产出却更少，于是生成器耗尽时 offset 还没到
    // cipherSize。没有守卫的话循环会一直 PATCH 空 body、服务端一直 ack 同一个偏移，
    // 谁也不前进。
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024 });
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const file = new File([new Uint8Array(1234)], "shrunk.bin");
    Object.defineProperty(file, "size", { value: STORE_CHUNK_SIZE * 3 });

    await expect(uploadFileResumable([file], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(UploadError);
    expect(state.finalized).toBe(false);
    expect(state.emptyPatches).toBe(0); // 一个空 PATCH 都不该发出去
    expect(captured.url).toBe(""); // PATCH 已发出：不整份单发重传（B1）
  });

  it("refuses to finalize when the declared size undershoots the ciphertext", async () => {
    // 反过来：.size 小于真实内容，于是 cipherSizeFor **少报**。主循环靠
    // offset >= cipherSize 收尾，会在生成器还压着后面文件的帧时提前退出 ——
    // 那就 finalize 了一份被截断、永远解不开的密文，而 UI 显示上传成功。
    // 这是唯一一条会**静默损坏数据**的失败模式，必须在 finalize 之前挡住。
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024 });
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const liar = new File([new Uint8Array(STORE_CHUNK_SIZE)], "liar.bin");
    Object.defineProperty(liar, "size", { value: 1 }); // 声明 1 字节，实际吐出一整帧
    const tail = new File([new Uint8Array(1234)], "tail.bin"); // 它的帧会被落下

    await expect(uploadFileResumable([liar, tail], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(UploadError);
    expect(state.finalized).toBe(false); // ← 守卫没了的话这里是 true，且密文解不开
    expect(captured.url).toBe(""); // PATCH 已发出：不整份单发重传（B1）
  });

  it("never finalizes or sends a single POST when a file read fails mid-upload", async () => {
    // encryptFiles reads one slice ahead, so the failing read below is started
    // while an earlier frame is still being packed and PATCHed. It must still
    // end the upload as that read's own error, at the slice that needed it:
    // no finalize, and the legacy single-shot fallback re-reads, hits the same
    // failure and never sends its POST.
    const state = installFakeUploadFetch({ chunkSize: 100 * 1024 });
    const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const { file: real } = multiChunkFixture(4);
    const err = new DOMException("read failed", "NotReadableError");
    const failing = {
      name: real.name,
      size: real.size,
      slice: (a: number, b: number) =>
        a >= 2 * STORE_CHUNK_SIZE ? { arrayBuffer: () => Promise.reject(err) } : real.slice(a, b),
    } as unknown as File;

    await expect(uploadFileResumable([failing], { burnAfterRead: false, ttl: 0 })).rejects.toBe(err);
    expect(state.patches).toBeGreaterThan(0); // the failure really was mid-upload
    expect(state.received).toBeLessThan(cipherSizeFor([real]));
    expect(state.finalized).toBe(false);
    expect(captured.url).toBe("");
    expect(captured.body).toBeNull();
  });

  it("does not retain the ciphertext — resident bytes stay far below the file size", async () => {
    // 上一条测的是我们自己记的计数器；这条测的是**真实驻留**。旧实现（把每一帧都
    // push 进数组再 new Blob）在这里的 delta 会随文件线性增长，计数器却看不见。
    // 实测（128 MiB 输入，Node 25 / jsdom）：流式 ≈ 31 MiB，攒全部密文 ≈ 149 MiB；
    // 64 MiB 输入时流式仍是 ≈ 31 MiB（与文件大小无关），攒密文降到 ≈ 81 MiB。
    const forceGc = exposeGc();
    expect(forceGc, "需要 gc() 才能读出真实驻留（v8.setFlagsFromString 失败了）").toBeTypeOf("function");
    const arrayBufferBytes = () => {
      forceGc!(); // twice: V8 releases external (ArrayBuffer) memory a sweep late
      forceGc!();
      return process.memoryUsage().arrayBuffers;
    };

    const chunkSize = 8 << 20;
    let peak = 0;
    let received = 0;
    const json = (body: unknown) => ({ ok: true, status: 200, json: async () => body });
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init?: RequestInit) => {
        const method = init?.method ?? "GET";
        if (method === "POST" && url.startsWith("/api/uploads?")) return json({ uploadId: "u1", chunkSize });
        if (method === "POST" && url.endsWith("/finalize")) return json({ id: "id1", expiresAt: 1 });
        if (method === "PATCH") {
          received += (init!.body as Uint8Array).length;
          peak = Math.max(peak, arrayBufferBytes()); // 密文在途时采样
          return json({ received });
        }
        return json({ received });
      }),
    );

    // 明文必须一直被引用着：如果只让 File 持有它，它在基线之后才被回收，那 128 MiB
    // 的释放会正好抵消掉「攒全部密文」的 128 MiB 增长，测试就永远发现不了回归。
    const plaintext = new Uint8Array(128 << 20);
    const file = new File([plaintext], "big.bin");
    const base = arrayBufferBytes(); // 基线已包含明文与 File 自身持有的副本
    await uploadFileResumable([file], { burnAfterRead: false, ttl: 0 });
    expect(received).toBe(cipherSizeFor([file]));
    expect(plaintext.length).toBe(128 << 20); // 别让它在采样之前变成垃圾
    const residentMiB = (peak - base) / (1 << 20);
    expect(residentMiB, `peak resident ${residentMiB.toFixed(1)} MiB over baseline`).toBeLessThan(64);
  }, 120_000);

  it("throws UploadError on a fatal chunk status (e.g. 413)", async () => {
    const fetchMock = vi.fn(async (url: string, init?: RequestInit) => {
      const method = init?.method ?? "GET";
      if (method === "POST" && url.startsWith("/api/uploads?"))
        return { ok: true, status: 200, json: async () => ({ uploadId: "u1", chunkSize: 8 }) };
      if (method === "PATCH") return { ok: false, status: 413, json: async () => ({}) };
      throw new Error("unexpected");
    });
    vi.stubGlobal("fetch", fetchMock);
    // Several frames' worth, so an un-terminated generator would keep encrypting.
    const { file } = multiChunkFixture(4);
    let slices = 0;
    const realSlice = file.slice.bind(file);
    file.slice = ((...a: Parameters<Blob["slice"]>) => {
      slices++;
      return realSlice(...a);
    }) as Blob["slice"];

    await expect(uploadFileResumable([file], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(
      UploadError,
    );
    // 注意这条断言证明不了「生成器被 gen.return() 关掉了」：async generator 是拉取式
    // 的，没人调 .next() 它本来就不会继续,所以有没有 gen.return() 这里的结果恒等
    // （删掉整个 finally 全部测试照过）。它只证明抛错路径上没有人在背后继续拉帧。
    const after = slices;
    for (let i = 0; i < 5; i++) await new Promise((r) => setTimeout(r, 0));
    expect(slices).toBe(after);
  });
});

// Ids this client must never be talked into acting on, whoever produced them —
// a server answering an upload, or the sender of a `/d/<id>#k=<key>` link. Not
// an abstract charset sweep: each one changes the MEANING of the string it is
// composed into rather than its value. `../other`, `..`, `.`, `a/b` and
// `/api/me` add or rewrite path segments of a PATCH/offset/finalize or
// `/api/files/<id>/…` URL; `a?b` and `a#b` truncate a URL at a delimiter and, in
// a `/d/<id>#k=<key>` link, would move or orphan the key fragment; `a%2fb` is the
// escaped form that a server or proxy may resolve back into a separator; `a.b`
// is the dot a path normaliser may act on; whitespace, newline and NUL break the
// token wherever it is stored; `ключ` is outside the ASCII all these composed
// forms are defined over. `a\n` is the trailing newline specifically: in Perl and
// Python `$` matches *before* it, and this rule is the one place that assumption
// would let a two-line id through. Empty and 129 characters are the two length
// bounds. The trailing non-strings are what JSON.parse can hand back for a field
// nothing types for us — and what a JavaScript caller of the public download API
// can pass despite the `string` annotation.
const hostileStoredObjectIds: unknown[] = [
  "",
  "a".repeat(129),
  "../other",
  "..",
  ".",
  "a/b",
  "/api/me",
  "a?b",
  "a#b",
  "a%2fb",
  "a.b",
  " ",
  "a b",
  "a\nb",
  "a\n",
  "\n",
  "a\0b",
  "ключ",
  null,
  42,
  { id: "ok" },
  ["ok"],
];

// The shapes a real server issues, plus both length bounds. `authx.NewID()` is
// 32 hex characters — the first entry — so the rest is headroom, not fiction.
const validStoredObjectIds = [
  "0123456789abcdef0123456789abcdef",
  "AZaz09_-",
  "a",
  "a".repeat(128),
];

const label = (id: unknown) => JSON.stringify(id);

// A fetch double for the resumable endpoints whose two server-chosen ids are
// injectable — init's `uploadId` and finalize's `id` are two separate answers
// and two separate trust boundaries. It counts every call by kind so a test can
// prove one did NOT happen, and never throws on an unexpected URL: a PATCH aimed
// at `/api/uploads/../me` must be *recorded*, not masked by a thrown mock.
function installIdentifierFetch(opts: { initId?: unknown; finalizeId?: unknown; initStatus?: number }) {
  const state = { inits: 0, patches: 0, offsets: 0, finalizes: 0, received: 0, urls: [] as string[] };
  const json = (body: unknown, status = 200) => ({
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
  });
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      const method = init?.method ?? "GET";
      state.urls.push(`${method} ${url}`);
      if (method === "POST" && url.startsWith("/api/uploads?")) {
        state.inits++;
        if (opts.initStatus && opts.initStatus >= 300) return json({}, opts.initStatus);
        return json({ uploadId: opts.initId, chunkSize: 100 * 1024 });
      }
      if (method === "POST" && url.endsWith("/finalize")) {
        state.finalizes++;
        return json({ id: opts.finalizeId, expiresAt: 123 });
      }
      if (method === "PATCH") {
        state.patches++;
        state.received += (await toBytes(init!.body)).length;
        return json({ received: state.received });
      }
      state.offsets++;
      return json({ received: state.received });
    }),
  );
  return state;
}

// Small enough that the size gate cannot be what blocks a fallback: if the
// terminal clause were missing, this file WOULD be re-uploaded single-shot.
function smallFixture(): File {
  return new File([new Uint8Array(4096)], "small.bin");
}

describe("server-supplied identifier trust", () => {
  describe("resumable init uploadId", () => {
    for (const id of hostileStoredObjectIds) {
      it(`refuses ${label(id)} before touching the upload`, async () => {
        const state = installIdentifierFetch({ initId: id, finalizeId: "fid" });
        // A single-shot path that would succeed, so "no fallback happened" is a
        // real observation and not just an endpoint that was broken anyway.
        const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
        const file = smallFixture();
        let slices = 0;
        const realSlice = file.slice.bind(file);
        file.slice = ((...a: Parameters<Blob["slice"]>) => {
          slices++;
          return realSlice(...a);
        }) as Blob["slice"];

        await expect(uploadFileResumable([file], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(
          InvalidUploadIdError,
        );
        // Exactly the init request, nothing else: the id was refused before it
        // could be interpolated into any URL.
        expect(state.urls).toHaveLength(1);
        expect(state.urls[0]).toMatch(/^POST \/api\/uploads\?/);
        expect([state.patches, state.offsets, state.finalizes]).toEqual([0, 0, 0]);
        // Terminal, not a fallback signal: the single POST was never sent.
        expect(captured.url).toBe("");
        expect(captured.body).toBeNull();
        // And no file byte was ever encrypted for an upload already refused.
        expect(slices).toBe(0);
      });
    }

    for (const id of validStoredObjectIds) {
      it(`accepts ${label(id)} and completes the chunked upload`, async () => {
        const state = installIdentifierFetch({ initId: id, finalizeId: "fid" });
        const out = await uploadFileResumable([smallFixture()], { burnAfterRead: false, ttl: 0 });
        expect(out.id).toBe("fid");
        expect(state.patches).toBeGreaterThan(0);
        expect(state.finalizes).toBe(1);
        // The accepted id is used verbatim — never escaped or rewritten.
        expect(state.urls).toContain(`PATCH /api/uploads/${id}`);
        expect(state.urls).toContain(`POST /api/uploads/${id}/finalize`);
      });
    }
  });

  describe("finalize response id", () => {
    for (const id of hostileStoredObjectIds) {
      it(`refuses ${label(id)} with no UploadResult escaping`, async () => {
        const state = installIdentifierFetch({ initId: "u1", finalizeId: id });
        const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });

        await expect(uploadFileResumable([smallFixture()], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(
          InvalidUploadIdError,
        );
        // Chunks may well have been uploaded and the upload finalized — that is
        // unavoidable, the id only arrives with finalize's answer. What must not
        // happen is a result carrying it, or a second full upload chasing it.
        expect(state.finalizes).toBe(1);
        expect(captured.url).toBe("");
        expect(captured.body).toBeNull();
      });
    }

    for (const id of validStoredObjectIds) {
      it(`accepts ${label(id)} as the returned id`, async () => {
        installIdentifierFetch({ initId: "u1", finalizeId: id });
        const out = await uploadFileResumable([smallFixture()], { burnAfterRead: false, ttl: 0 });
        expect(out.id).toBe(id);
        expect(out.expiresAt).toBe(123);
        expect(out.key.length).toBeGreaterThan(0);
      });
    }
  });

  describe("single-shot /api/files id", () => {
    for (const id of hostileStoredObjectIds) {
      it(`refuses ${label(id)} on a direct upload`, async () => {
        installFakeXHR({ status: 200, response: JSON.stringify({ id, expiresAt: 9 }), network: false });
        await expect(uploadFile([smallFixture()], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(
          InvalidUploadIdError,
        );
      });

      it(`refuses ${label(id)} reached as the compatibility fallback`, async () => {
        // An old server 404s init — the one thing that legitimately reaches the
        // single-shot path — and then answers with a hostile id.
        const state = installIdentifierFetch({ initStatus: 404 });
        const captured = installFakeXHR({ status: 200, response: JSON.stringify({ id, expiresAt: 9 }), network: false });

        await expect(uploadFileResumable([smallFixture()], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(
          InvalidUploadIdError,
        );
        expect(captured.url).toContain("/api/files"); // the fallback really ran
        expect([state.patches, state.offsets, state.finalizes]).toEqual([0, 0, 0]);
      });
    }

    for (const id of validStoredObjectIds) {
      it(`accepts ${label(id)} on a direct upload`, async () => {
        installFakeXHR({ status: 200, response: JSON.stringify({ id, expiresAt: 9 }), network: false });
        const out = await uploadFile([smallFixture()], { burnAfterRead: false, ttl: 0 });
        expect(out.id).toBe(id);
        expect(out.expiresAt).toBe(9);
        expect(out.key.length).toBeGreaterThan(0);
      });
    }

    it("refuses a 2xx body with no id field at all", async () => {
      installFakeXHR({ status: 200, response: JSON.stringify({ expiresAt: 9 }), network: false });
      await expect(uploadFile([smallFixture()], { burnAfterRead: false, ttl: 0 })).rejects.toBeInstanceOf(
        InvalidUploadIdError,
      );
    });
  });

  it("never echoes the refused value", async () => {
    installIdentifierFetch({ initId: "../other?x=1#k=stolen" });
    installFakeXHR({ status: 200, response: JSON.stringify({ id: "fid", expiresAt: 9 }), network: false });
    const err = await uploadFileResumable([smallFixture()], { burnAfterRead: false, ttl: 0 }).catch((e) => e);
    expect(err).toBeInstanceOf(InvalidUploadIdError);
    // The refused string is the one thing that must not reach a log or UI copy.
    for (const s of [err.message, String(err), err.stack ?? ""]) {
      expect(s).not.toContain("../other");
      expect(s).not.toContain("stolen");
    }
  });
});

// A fetch double for the two download endpoints, answering with REAL ciphertext:
// `/meta` returns the encrypted manifest, `/blob` the frame stream for it. It
// records every URL, so a test can assert both which path was asked for and —
// for a refused id — that nothing was asked for at all.
async function installDownloadFetch() {
  const sk = await generateStoreKey();
  const plaintext = new Uint8Array(200);
  for (let i = 0; i < plaintext.length; i++) plaintext[i] = i & 0xff;
  const frames: Uint8Array[] = [];
  for await (const fr of encryptFiles([new File([plaintext], "d.bin")], sk.key)) frames.push(fr);
  const body = concat(frames);
  const encManifest = await encryptManifest(sk.key, { files: [{ name: "d.bin", size: plaintext.length }] });

  const urls: string[] = [];
  const fetchMock = vi.fn(async (url: string) => {
    urls.push(url);
    if (url.endsWith("/meta")) {
      return {
        ok: true,
        json: async () => ({
          encManifest: bytesToBase64(encManifest),
          size: body.length,
          burnAfterRead: false,
          expiresAt: 0,
        }),
      };
    }
    return {
      ok: true,
      status: 200,
      body: new ReadableStream<Uint8Array>({
        start(c) {
          c.enqueue(body);
          c.close();
        },
      }),
    };
  });
  vi.stubGlobal("fetch", fetchMock);
  return { urls, fetchMock, key: sk.key, plaintext };
}

// The other population reaching the same rule, and the only one that is a real
// defence rather than a tripwire: an id that arrived in a `/d/<id>#k=<key>` link
// — from a sender, a chat message, an OS handoff — or in a direct call to these
// two public functions, which take a plain `string` and are reachable from any
// caller. Nothing guarantees it is the 32 hex the server issues, and nothing
// guarantees it came through the router at all. So the refusal has to sit at the
// boundary that builds the request, before a single byte moves.
describe("recipient-supplied identifier trust", () => {
  describe("fetchMeta", () => {
    for (const id of hostileStoredObjectIds) {
      it(`refuses ${label(id)} without issuing a request`, async () => {
        const fetchMock = vi.fn();
        vi.stubGlobal("fetch", fetchMock);
        await expect(fetchMeta(id as string)).rejects.toBeInstanceOf(InvalidStoredObjectIdError);
        // The whole point: an id Relayium can never have issued costs the network
        // nothing, and tells the server nothing about what was tried.
        expect(fetchMock).not.toHaveBeenCalled();
      });
    }

    for (const id of validStoredObjectIds) {
      it(`accepts ${label(id)} and asks for the documented path verbatim`, async () => {
        const fetchMock = vi.fn().mockResolvedValue({
          ok: true,
          json: async () => ({ encManifest: "AAAA", size: 10, burnAfterRead: false, expiresAt: 5 }),
        });
        vi.stubGlobal("fetch", fetchMock);
        expect((await fetchMeta(id)).size).toBe(10);
        expect(fetchMock).toHaveBeenCalledTimes(1);
        // The URL argument specifically: this case is about the path being
        // composed verbatim, not about the request init that carries the
        // (here absent) AbortSignal.
        expect(fetchMock.mock.calls[0][0]).toBe(`/api/files/${id}/meta`);
      });
    }
  });

  describe("downloadBlob", () => {
    for (const id of hostileStoredObjectIds) {
      it(`refuses ${label(id)} before meta, blob, chunk or progress`, async () => {
        const fetchMock = vi.fn();
        vi.stubGlobal("fetch", fetchMock);
        const sk = await generateStoreKey();
        const chunks: Uint8Array[] = [];
        const progress: number[] = [];
        await expect(
          downloadBlob(
            id as string,
            sk.key,
            async (pt) => {
              chunks.push(pt);
            },
            (n) => progress.push(n),
          ),
        ).rejects.toBeInstanceOf(InvalidStoredObjectIdError);
        // No expectedBytes, so the unchecked path would have gone looking for the
        // manifest first — this asserts the refusal precedes even that.
        expect(fetchMock).not.toHaveBeenCalled();
        expect(chunks).toEqual([]);
        expect(progress).toEqual([]);
      });

      it(`refuses ${label(id)} with expectedBytes supplied, which skips the manifest`, async () => {
        // downloadBlob's own boundary, isolated: with expectedBytes there is no
        // metadata lookup at all, so nothing but this check can refuse the id.
        const fetchMock = vi.fn();
        vi.stubGlobal("fetch", fetchMock);
        const sk = await generateStoreKey();
        const chunks: Uint8Array[] = [];
        const progress: number[] = [];
        await expect(
          downloadBlob(
            id as string,
            sk.key,
            async (pt) => {
              chunks.push(pt);
            },
            (n) => progress.push(n),
            0,
          ),
        ).rejects.toBeInstanceOf(InvalidStoredObjectIdError);
        expect(fetchMock).not.toHaveBeenCalled();
        expect(chunks).toEqual([]);
        expect(progress).toEqual([]);
      });
    }

    for (const id of validStoredObjectIds) {
      it(`accepts ${label(id)} and decrypts through both documented paths`, async () => {
        const d = await installDownloadFetch();
        const chunks: Uint8Array[] = [];
        await downloadBlob(id, d.key, async (pt) => {
          chunks.push(pt);
        });
        expect(concat(chunks)).toEqual(d.plaintext);
        // One checked value drives BOTH requests — a check that only guarded the
        // blob URL would leave the metadata lookup speaking for an unchecked id.
        expect(d.urls).toEqual([`/api/files/${id}/meta`, `/api/files/${id}/blob`]);
      });
    }

    it("never echoes a refused recipient-supplied value", async () => {
      // Worse here than on the upload side: this string came from whoever wrote
      // the link, so echoing it into page copy or a log is the injection.
      vi.stubGlobal("fetch", vi.fn());
      const sk = await generateStoreKey();
      const err = await downloadBlob("../other?x=1#k=stolen", sk.key, async () => {}, undefined, 0).catch(
        (e) => e,
      );
      expect(err).toBeInstanceOf(InvalidStoredObjectIdError);
      for (const s of [err.message, String(err), err.stack ?? ""]) {
        expect(s).not.toContain("../other");
        expect(s).not.toContain("stolen");
      }
    });

    it("keeps InvalidUploadIdError catching the same refusal", async () => {
      // The rule is one rule now, so the two names must be one class: an existing
      // `catch (e instanceof InvalidUploadIdError)` cannot start missing refusals
      // because the id came from a download instead of an upload.
      expect(InvalidUploadIdError).toBe(InvalidStoredObjectIdError);
      vi.stubGlobal("fetch", vi.fn());
      await expect(fetchMeta("a/b")).rejects.toBeInstanceOf(InvalidUploadIdError);
    });
  });
});

describe("fetchMeta", () => {
  it("GETs /api/files/<id>/meta and parses the body", async () => {
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ encManifest: "AAAA", size: 10, burnAfterRead: false, expiresAt: 5 }),
    });
    vi.stubGlobal("fetch", fetchMock);
    const meta = await fetchMeta("abc");
    expect(meta.size).toBe(10);
    expect(fetchMock.mock.calls[0][0]).toBe("/api/files/abc/meta");
  });
  it("retries once when a storage node rejects an already-spent download token", async () => {
    // Direct-download tokens are one-shot, so a request the browser replayed on
    // its own comes back 403. Nothing has streamed yet, so downloadBlob asks
    // central again and gets a fresh token.
    const sk = await generateStoreKey();
    const original = new Uint8Array(64);
    for (let i = 0; i < original.length; i++) original[i] = i & 0xff;
    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles([new File([original], "d.bin")], sk.key))
      frames.push(fr);
    const body = concat(frames);
    const okRes = {
      ok: true,
      status: 200,
      body: new ReadableStream<Uint8Array>({
        start(c) {
          c.enqueue(body);
          c.close();
        },
      }),
    };
    const f = vi
      .fn()
      .mockResolvedValueOnce({ ok: false, status: 403 })
      .mockResolvedValueOnce(okRes);
    vi.stubGlobal("fetch", f);

    const chunks: Uint8Array[] = [];
    await downloadBlob(
      "test-id",
      sk.key,
      async (pt) => {
        chunks.push(pt);
      },
      undefined,
      original.length,
    );
    expect(concat(chunks)).toEqual(original);
    expect(f).toHaveBeenCalledTimes(2);
  });

  it("gives up on a second 403 rather than retrying forever", async () => {
    const sk = await generateStoreKey();
    const f = vi.fn().mockResolvedValue({ ok: false, status: 403 });
    vi.stubGlobal("fetch", f);
    await expect(
      downloadBlob("gone", sk.key, async () => {}, undefined, 0),
    ).rejects.toThrow("403");
    expect(f).toHaveBeenCalledTimes(2);
  });

  it("throws on a non-ok response", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ ok: false, status: 404 }));
    await expect(fetchMeta("gone")).rejects.toThrow("404");
  });
});

describe("downloadBlob", () => {
  it("streams ciphertext, decrypts it, and yields original bytes to onChunk", async () => {
    // Build real ciphertext via store-crypto.
    const sk = await generateStoreKey();
    const original = new Uint8Array(200);
    for (let i = 0; i < original.length; i++) original[i] = i & 0xff;
    const file = new File([original], "data.bin");

    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles([file], sk.key)) frames.push(fr);
    const body = concat(frames);

    // Deliver the body split at an arbitrary boundary to exercise frame reassembly.
    const split = Math.floor(body.length / 3);
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(body.slice(0, split));
        controller.enqueue(body.slice(split));
        controller.close();
      },
    });

    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue({ ok: true, body: stream }),
    );

    const chunks: Uint8Array[] = [];
    const progressValues: number[] = [];
    await downloadBlob(
      "test-id",
      sk.key,
      async (pt) => {
        chunks.push(pt);
      },
      (received) => {
        progressValues.push(received);
      },
      original.length, // expected plaintext length (skips the manifest fetch)
    );

    expect(concat(chunks)).toEqual(original);
    // onProgress must have been called at least once with the total plaintext length.
    expect(progressValues.length).toBeGreaterThan(0);
    expect(progressValues[progressValues.length - 1]).toBe(original.length);
  });

  it("throws on a non-ok response", async () => {
    const sk = await generateStoreKey();
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ ok: false, status: 403 }));
    await expect(
      downloadBlob("gone", sk.key, async () => {}, undefined, 0),
    ).rejects.toThrow("403");
  });

  it("throws when the ciphertext stream is truncated on a frame boundary", async () => {
    // Two full chunks; dropping the second frame entirely leaves a stream that
    // ends cleanly on a frame boundary yet is short of the expected length.
    const sk = await generateStoreKey();
    const original = new Uint8Array(400 * 1024); // 3 chunks at 192 KiB
    for (let i = 0; i < original.length; i++) original[i] = i & 0xff;
    const file = new File([original], "data.bin");

    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles([file], sk.key)) frames.push(fr);
    const truncated = concat(frames.slice(0, frames.length - 1)); // drop last frame

    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(truncated);
        controller.close();
      },
    });
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ ok: true, body: stream }));

    await expect(
      downloadBlob("test-id", sk.key, async () => {}, undefined, original.length),
    ).rejects.toThrow(/truncated|mismatch/);
  });

  it("derives the expected length from the manifest when none is passed", async () => {
    const sk = await generateStoreKey();
    const original = new Uint8Array(200);
    for (let i = 0; i < original.length; i++) original[i] = i & 0xff;
    const file = new File([original], "data.bin");

    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles([file], sk.key)) frames.push(fr);
    const body = concat(frames);
    const encManifest = await encryptManifest(sk.key, {
      files: [{ name: "data.bin", size: original.length }],
    });

    // Route by URL: /meta returns the encrypted manifest, /blob the frame stream.
    vi.stubGlobal(
      "fetch",
      vi.fn().mockImplementation(async (url: string) => {
        if (url.endsWith("/meta")) {
          return { ok: true, json: async () => ({ encManifest: bytesToBase64(encManifest), size: body.length, burnAfterRead: false, expiresAt: 0 }) };
        }
        const stream = new ReadableStream<Uint8Array>({
          start(controller) { controller.enqueue(body); controller.close(); },
        });
        return { ok: true, body: stream };
      }),
    );

    const chunks: Uint8Array[] = [];
    await downloadBlob("test-id", sk.key, async (pt) => { chunks.push(pt); });
    expect(concat(chunks)).toEqual(original);
  });
});

// 取消是 downloadBlob 自己的边界。上层（配对房间的接收端）在用户离开房间时必须能
// 真正掐断一条**正在流**的下载 —— 光有上层的世代校验拦不住它：世代只在 await 落地
// 之后才被检查，而响应体一旦开始流，后面每一块的解密与落盘都发生在这个函数内部的
// 循环里，外面根本没有插话的机会。
describe("downloadBlob 的取消", () => {
  async function until(check: () => boolean, timeout = 4_000) {
    const deadline = Date.now() + timeout;
    while (!check()) {
      if (Date.now() > deadline) throw new Error("condition timed out");
      await new Promise((r) => setTimeout(r, 5));
    }
  }

  /** 一帧一读的密文体，每次 read 之前先过 `gate`，这样取消可以精确落在两块之间。 */
  function framedBody(frames: Uint8Array[], gate?: (i: number) => Promise<void> | undefined) {
    const cancels: string[] = [];
    let next = 0;
    const body = {
      getReader() {
        return {
          async read() {
            const i = next++;
            await gate?.(i);
            if (i >= frames.length) return { done: true, value: undefined };
            return { done: false, value: frames[i] };
          },
          async cancel() { cancels.push("cancelled"); },
        };
      },
    };
    return { body, cancels };
  }

  it("已经取消的 signal 一个请求都不发", async () => {
    const sk = await generateStoreKey();
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    const ac = new AbortController();
    ac.abort();
    const err = await downloadBlob("test-id", sk.key, async () => {}, undefined, 0, ac.signal).catch((e) => e);
    expect(err).toBeInstanceOf(DOMException);
    expect((err as DOMException).name).toBe("AbortError");
    expect(fetchMock, "取消了还去问服务端").not.toHaveBeenCalled();
  });

  it("把 signal 传给 blob 请求本身", async () => {
    const sk = await generateStoreKey();
    const ac = new AbortController();
    const fetchMock = vi.fn(async (_url: string, init?: RequestInit) => {
      ac.abort();
      expect(init?.signal?.aborted).toBe(true);
      throw new DOMException("aborted", "AbortError");
    });
    vi.stubGlobal("fetch", fetchMock);
    const err = await downloadBlob("test-id", sk.key, async () => {}, undefined, 0, ac.signal).catch((e) => e);
    // fetch 因取消而 reject 时不能被当成「网络故障」—— 那会让上层看到一个可重试的
    // 失败，而实际上是我们自己掐的。
    expect(err).not.toBeInstanceOf(DownloadNetworkError);
    expect((err as DOMException).name).toBe("AbortError");
  });

  it("流到一半取消：不再交付任何一块明文，并把流关掉", async () => {
    const sk = await generateStoreKey();
    // 三个文件 = 三帧，一帧一读。
    const files = [new File(["one"], "a.txt"), new File(["two"], "b.txt"), new File(["three"], "c.txt")];
    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles(files, sk.key)) frames.push(fr);

    const ac = new AbortController();
    let release!: () => void;
    const held = new Promise<void>((r) => { release = r; });
    let atSecond = false;
    const { body, cancels } = framedBody(frames, (i) => {
      if (i !== 1) return undefined;
      atSecond = true;
      return held;
    });
    vi.stubGlobal("fetch", vi.fn(async () => ({ ok: true, status: 200, body })));

    const got: string[] = [];
    const run = downloadBlob(
      "test-id",
      sk.key,
      async (pt) => { got.push(new TextDecoder().decode(pt)); },
      undefined,
      9,
      ac.signal,
    );
    await until(() => atSecond && got.length === 1);

    ac.abort();
    release();
    const err = await run.catch((e) => e);
    expect((err as DOMException).name).toBe("AbortError");
    // 第二帧在取消之后才送达，一个字节都不该再交出去。
    expect(got, "取消之后仍然交付了明文").toEqual(["one"]);
    expect(cancels, "取消之后流还开着").toEqual(["cancelled"]);
  });

  it("取消落在 onChunk 里：这一块的进度不再上报", async () => {
    // 取消可以正好落在**调用方的落盘 await** 里，而不是两次读之间。等这一块写完
    // 回来的时候房间已经没了，这时候再报一次进度，就是给一个已经归零的界面推一个
    // 更大的数字 —— 上层看到的是"传输还在走"。
    const sk = await generateStoreKey();
    const files = [new File(["one"], "a.txt"), new File(["two"], "b.txt")];
    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles(files, sk.key)) frames.push(fr);
    const { body } = framedBody(frames);
    vi.stubGlobal("fetch", vi.fn(async () => ({ ok: true, status: 200, body })));

    const ac = new AbortController();
    let release!: () => void;
    const held = new Promise<void>((r) => { release = r; });
    let inChunk = false;
    const progress: number[] = [];
    const run = downloadBlob(
      "test-id",
      sk.key,
      async () => { if (inChunk) return; inChunk = true; await held; },
      (n) => progress.push(n),
      6,
      ac.signal,
    );
    await until(() => inChunk);

    ac.abort();
    release();
    const err = await run.catch((e) => e);
    expect((err as DOMException).name).toBe("AbortError");
    expect(progress, "取消之后还报了进度").toEqual([]);
  });

  it("reject 落地之前，流是真的已经关掉了", async () => {
    // cancel() 本身是异步的。发出去就不管（fire-and-forget），调用方拿到 AbortError
    // 的那一刻流可能还没关，"离开房间"和"连接真的断了"之间就留了一段谁也说不清多长
    // 的窗口。等它 —— 但只吞掉它自己的错误，绝不能拿 cancel 的失败去替换 AbortError。
    const sk = await generateStoreKey();
    const files = [new File(["one"], "a.txt"), new File(["two"], "b.txt")];
    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles(files, sk.key)) frames.push(fr);
    const cancels: string[] = [];
    let next = 0;
    let release!: () => void;
    const held = new Promise<void>((r) => { release = r; });
    let atSecond = false;
    const body = {
      getReader() {
        return {
          async read() {
            const i = next++;
            if (i === 1) { atSecond = true; await held; }
            if (i >= frames.length) return { done: true, value: undefined };
            return { done: false, value: frames[i] };
          },
          // 一个"真的要花点时间才关得掉"的流，这正是 fire-and-forget 看不出区别的地方。
          async cancel() { await new Promise((r) => setTimeout(r, 0)); cancels.push("cancelled"); },
        };
      },
    };
    vi.stubGlobal("fetch", vi.fn(async () => ({ ok: true, status: 200, body })));

    const ac = new AbortController();
    const run = downloadBlob("test-id", sk.key, async () => {}, undefined, 6, ac.signal);
    await until(() => atSecond);
    ac.abort();
    release();

    const err = await run.catch((e) => e);
    expect((err as DOMException).name, "cancel 的结果替换了 AbortError").toBe("AbortError");
    expect(cancels, "reject 落地时流还开着").toEqual(["cancelled"]);
  });

  it("不给 signal 时行为一字不变", async () => {
    const sk = await generateStoreKey();
    const files = [new File(["one"], "a.txt"), new File(["two"], "b.txt")];
    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles(files, sk.key)) frames.push(fr);
    const { body, cancels } = framedBody(frames);
    vi.stubGlobal("fetch", vi.fn(async () => ({ ok: true, status: 200, body })));
    const got: string[] = [];
    await downloadBlob("test-id", sk.key, async (pt) => { got.push(new TextDecoder().decode(pt)); }, undefined, 6);
    expect(got).toEqual(["one", "two"]);
    expect(cancels, "读完的流不该被取消").toEqual([]);
  });
});

// 服务端说「没有了」必须和「密钥不对 / 文件坏了」分得开。存储对象会过期、会被别的
// 接收方 burn 掉、也会在读完 meta 到取字节之间被 GC —— 三种都以 404 出现，三种都与
// 用户的密钥和这份文件的完整性无关。状态码以前只以文本形式活在 Error.message 里，
// 调用方只能拿正则去猜；这里钉住它是结构化字段，并且带上「哪一次请求」。
describe("stored-download response failures", () => {
  it("fetchMeta 的非 ok 响应抛出带确切状态码与 metadata 阶段的类型化错误", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ ok: false, status: 404 }));
    const err = await fetchMeta("gone").catch((e) => e);
    // 结构化字段先断言：正则匹配 message 的老做法在这两条上就会红。
    expect(err.status).toBe(404);
    expect(err.phase).toBe("metadata");
    expect(err).toBeInstanceOf(StoredDownloadHttpError);
  });

  it("非 404 的响应失败一样类型化，状态码原样保留 —— 它们不是「链接指不向任何东西」", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ ok: false, status: 429 }));
    const err = await fetchMeta("busy").catch((e) => e);
    expect(err.status).toBe(429);
    expect(err.phase).toBe("metadata");
    expect(err).toBeInstanceOf(StoredDownloadHttpError);
  });

  it("blob 的 404 带 blob 阶段，且一个字节、一次进度都不交付", async () => {
    const sk = await generateStoreKey();
    const f = vi.fn().mockResolvedValue({
      ok: false,
      status: 404,
      // 真给一条可读的流：404 的响应体绝不该被当成密文读进来。
      body: new ReadableStream<Uint8Array>({
        start(c) { c.enqueue(new Uint8Array(64)); c.close(); },
      }),
    });
    vi.stubGlobal("fetch", f);
    const chunks: Uint8Array[] = [];
    const progress: number[] = [];
    const err = await downloadBlob(
      "gone",
      sk.key,
      async (pt) => { chunks.push(pt); },
      (n) => progress.push(n),
      0,
    ).catch((e) => e);
    expect(err.status).toBe(404);
    expect(err.phase).toBe("blob");
    expect(err).toBeInstanceOf(StoredDownloadHttpError);
    expect(chunks).toEqual([]);
    expect(progress).toEqual([]);
    // 404 不是 403：一次性重放重试是给已花掉的直连令牌准备的，对「没有了」毫无意义。
    expect(f).toHaveBeenCalledTimes(1);
  });

  it("downloadBlob 自己查清单时的 404 归到 metadata 阶段", async () => {
    // 不给 expectedBytes，于是 downloadBlob 先查 /meta —— 那一次请求的失败属于
    // metadata，哪怕调用方进的是 downloadBlob。
    const sk = await generateStoreKey();
    const f = vi.fn().mockResolvedValue({ ok: false, status: 404 });
    vi.stubGlobal("fetch", f);
    const err = await downloadBlob("gone", sk.key, async () => {}).catch((e) => e);
    expect(err.status).toBe(404);
    expect(err.phase).toBe("metadata");
    expect(f).toHaveBeenCalledTimes(1);
    expect(f.mock.calls[0][0]).toBe("/api/files/gone/meta");
  });

  it("第二次 403 仍在正好两次请求后停下，并暴露 blob 阶段的 403", async () => {
    // 既有的一次性重试边界不能因为类型化而变松或变紧。
    const sk = await generateStoreKey();
    const f = vi.fn().mockResolvedValue({ ok: false, status: 403 });
    vi.stubGlobal("fetch", f);
    const err = await downloadBlob("gone", sk.key, async () => {}, undefined, 0).catch((e) => e);
    expect(f).toHaveBeenCalledTimes(2);
    expect(err.status).toBe(403);
    expect(err.phase).toBe("blob");
    expect(err).toBeInstanceOf(StoredDownloadHttpError);
  });

  // 取字节那一段早就把 fetch 的 reject 归成 DownloadNetworkError 了；查清单这一段
  // 没有，于是「离线 / DNS 挂了 / 连接被拒」会以一个裸的 TypeError 逃出去，下载页
  // 把它归进 else 分支 —— 一次断网被说成「密钥错误或文件损坏」。那句话在指控用户的
  // 密钥和这份文件，而真相是一个字节都没取到、密钥一次都没用上，重试完全可能成功。
  it("fetchMeta 的 fetch 本身 reject 归成 DownloadNetworkError，而不是裸错误", async () => {
    const boom = new TypeError("Failed to fetch");
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(boom));
    const err = await fetchMeta("abc").catch((e) => e);
    expect(err).toBeInstanceOf(DownloadNetworkError);
    expect(err).not.toBeInstanceOf(StoredDownloadHttpError);
    // 原因留着：诊断时要能看到到底是什么网络故障。
    expect(err.cause).toBe(boom);
  });

  it("downloadBlob 自己查清单时的网络故障同样是 DownloadNetworkError，且不发第二个请求", async () => {
    const sk = await generateStoreKey();
    const f = vi.fn().mockRejectedValue(new TypeError("Failed to fetch"));
    vi.stubGlobal("fetch", f);
    const err = await downloadBlob("abc", sk.key, async () => {}).catch((e) => e);
    expect(err).toBeInstanceOf(DownloadNetworkError);
    // 清单都没读到，blob 那一次请求根本不该发出去。
    expect(f).toHaveBeenCalledTimes(1);
    expect(f.mock.calls[0][0]).toBe("/api/files/abc/meta");
  });

  it("被拒的 id 仍然先于任何网络归因 —— 不能被包成「可重试的网络故障」", async () => {
    // 顺序守卫：把 fetch 包进 try 时最容易顺手把整段都包进去，于是发请求之前的
    // 拒绝也变成了 DownloadNetworkError，页面就会给一个点了也没用的重试按钮。
    const f = vi.fn().mockRejectedValue(new TypeError("Failed to fetch"));
    vi.stubGlobal("fetch", f);
    await expect(fetchMeta("a/b")).rejects.toBeInstanceOf(InvalidStoredObjectIdError);
    expect(f).not.toHaveBeenCalled();
  });
});

// A fetch double for the pair-room upload endpoints, with per-phase status
// injection so a test can reproduce the four refusals the room lifecycle has:
// 403 (no live owned code), 409 (the peer already joined), 410 (the room's
// deadline passed) and 503 (pre-upload not offered by this deployment).
function installPairRoomFetch(opts?: {
  chunkSize?: number;
  initStatus?: number;
  patchStatus?: number;
  patchAfter?: number;
  finalizeStatus?: number;
}) {
  const state = { init: 0, patches: 0, finalized: false, bodies: [] as number[], initUrls: [] as string[] };
  const chunkSize = opts?.chunkSize ?? 1 << 20;
  const json = (body: unknown, status = 200) => ({
    ok: status >= 200 && status < 300,
    status,
    json: async () => body,
  });
  let received = 0;
  const fetchMock = vi.fn(async (url: string, init?: RequestInit) => {
    const method = init?.method ?? "GET";
    if (method === "POST" && url.startsWith("/api/uploads?")) {
      state.init++;
      state.initUrls.push(url);
      if (opts?.initStatus) return json({}, opts.initStatus);
      return json({ uploadId: "u1", chunkSize });
    }
    if (method === "POST" && url.endsWith("/finalize")) {
      if (opts?.finalizeStatus) return json({}, opts.finalizeStatus);
      state.finalized = true;
      return json({ id: "id1", expiresAt: 123 });
    }
    if (method === "GET" && url === "/api/uploads/u1") return json({ received });
    if (method === "PATCH" && url === "/api/uploads/u1") {
      state.patches++;
      if (opts?.patchStatus && state.patches > (opts.patchAfter ?? 0)) return json({}, opts.patchStatus);
      const buf = await toBytes(init!.body);
      state.bodies.push(buf.length);
      received += buf.length;
      return json({ received });
    }
    throw new Error(`unexpected ${method} ${url}`);
  });
  vi.stubGlobal("fetch", fetchMock);
  return state;
}

describe("a pair-room pre-upload", () => {
  it("binds the upload to the pairing code and asks for no retention at all", async () => {
    // Retention here is the ROOM's, and the server refuses a burn flag, a
    // download limit or a TTL rather than overriding it (taskobject.go's
    // resolveUploadRetention) — so a query that carries `ttl=` is a 400, not a
    // harmless extra parameter.
    const state = installPairRoomFetch();
    await uploadFileResumable([new File(["hello"], "a.txt")], { purpose: "pair_room", code: "483920" });
    expect(state.initUrls).toHaveLength(1);
    const url = state.initUrls[0];
    expect(url).toContain("purpose=pair_room");
    expect(url).toContain("code=483920");
    expect(url).toMatch(/[?&]size=\d+/);
    expect(url).not.toContain("ttl=");
    expect(url).not.toContain("burnAfterRead");
    expect(url).not.toContain("maxDownloads");
  });

  it("uploads at the chunk size the server asked for, not the share default", async () => {
    // 1 MiB, not 8: a pair room's deadline only moves when a chunk COMMITS, so a
    // single chunk that takes longer than the join window to arrive would let the
    // room expire underneath its own upload. A client that hardcoded 8 MiB would
    // send this fixture in ONE PATCH.
    const oneMiB = 1 << 20;
    const state = installPairRoomFetch({ chunkSize: oneMiB });
    const bytes = new Uint8Array(3 * oneMiB);
    for (let i = 0; i < bytes.length; i++) bytes[i] = i & 0xff;
    await uploadFileResumable([new File([bytes], "big.bin")], { purpose: "pair_room", code: "483920" });
    expect(state.patches).toBeGreaterThanOrEqual(3);
    // Greedy packing may overshoot by at most one store frame; nothing near 8 MiB.
    for (const n of state.bodies) expect(n).toBeLessThanOrEqual(oneMiB + STORE_CHUNK_SIZE + 64);
  });

  it("never falls back to the single-shot route, whatever the refusal", async () => {
    // POST /api/files refuses purpose=pair_room with 400 on purpose, so a
    // fallback would re-encrypt and re-send every byte to earn a worse error —
    // and would hide the room status (409/410) the caller has to act on.
    for (const status of [403, 409, 410, 503]) {
      const state = installPairRoomFetch({ initStatus: status });
      await expect(
        uploadFileResumable([new File(["hello"], "a.txt")], { purpose: "pair_room", code: "483920" }),
      ).rejects.toMatchObject({ status });
      expect(state.init).toBe(1);
      expect(fetch).not.toHaveBeenCalledWith(expect.stringContaining("/api/files"), expect.anything());
    }
  });

  it("surfaces a 410 that arrives on a PATCH instead of retrying it away", async () => {
    // The room can end while a chunk is in flight. That is terminal for this
    // file — the ciphertext is gone — so the status must reach the caller, which
    // returns the file to the live-link lane.
    const state = installPairRoomFetch({ chunkSize: 1 << 20, patchStatus: 410, patchAfter: 1 });
    const bytes = new Uint8Array(3 << 20);
    await expect(
      uploadFileResumable([new File([bytes], "big.bin")], { purpose: "pair_room", code: "483920" }),
    ).rejects.toMatchObject({ status: 410 });
    expect(state.finalized).toBe(false);
  });

  it("surfaces a 410 that arrives on finalize", async () => {
    installPairRoomFetch({ finalizeStatus: 410 });
    await expect(
      uploadFileResumable([new File(["hello"], "a.txt")], { purpose: "pair_room", code: "483920" }),
    ).rejects.toMatchObject({ status: 410 });
  });

  it("surfaces the terminal 404 of an upload the room's void already reclaimed", async () => {
    installPairRoomFetch({ chunkSize: 1 << 20, patchStatus: 404, patchAfter: 1 });
    await expect(
      uploadFileResumable([new File([new Uint8Array(3 << 20)], "big.bin")], { purpose: "pair_room", code: "483920" }),
    ).rejects.toMatchObject({ status: 404 });
  });

  it("refuses to send a pair-room upload with no code, before any request", async () => {
    // The type union makes this unreachable from TypeScript; the guard is for the
    // JavaScript caller and for a code that went empty between render and send.
    // A request with no code is a guaranteed 403 that tells the server a pairing
    // code was tried.
    const state = installPairRoomFetch();
    await expect(
      uploadFileResumable([new File(["hello"], "a.txt")], { purpose: "pair_room", code: "" } as never),
    ).rejects.toBeInstanceOf(Error);
    expect(state.init).toBe(0);
  });

  it("refuses the single-shot route outright, without sending the ciphertext", async () => {
    const cap = installFakeXHR({ status: 200, response: JSON.stringify({ id: "x", expiresAt: 0 }), network: false });
    await expect(
      uploadFile([new File(["hello"], "a.txt")], { purpose: "pair_room", code: "483920" } as never),
    ).rejects.toBeInstanceOf(Error);
    expect(cap.body).toBeNull();
  });
});

describe("uploadFile — body wire format", () => {
  it("prefixes the blob with uint32BE(encManifest length) then the manifest ciphertext then the frame stream", async () => {
    const cap = installFakeXHR({ status: 200, response: JSON.stringify({ id: "x", expiresAt: 0 }), network: false });

    const fileBytes = new Uint8Array([10, 20, 30, 40, 50]); // 5 bytes
    const file = new File([fileBytes], "data.bin");
    await uploadFile([file], { burnAfterRead: false, ttl: 0 });

    expect(cap.body).toBeInstanceOf(Blob);
    const buf = await cap.body!.arrayBuffer();
    const view = new DataView(buf);

    // First 4 bytes: uint32BE of the encrypted-manifest ciphertext length.
    const manifestLen = view.getUint32(0);
    // The manifest is AES-256-GCM encrypted JSON; minimum size is 16-byte GCM tag.
    expect(manifestLen).toBeGreaterThan(16);

    // Immediately after the manifest comes the frame stream.
    // Each frame: uint32BE(ct_len) || ct, where ct_len = plaintext + 16 (GCM tag).
    const frameStart = 4 + manifestLen;
    const frameCipherLen = view.getUint32(frameStart);
    expect(frameCipherLen).toBe(fileBytes.length + 16); // 5 plaintext bytes + 16-byte tag

    // Total blob size must be exactly: 4 + manifestLen + 4 + frameCipherLen.
    expect(buf.byteLength).toBe(4 + manifestLen + 4 + frameCipherLen);
  });
});

// ── 断线自动续传 ──────────────────────────────────────────────────────────────
//
// 真实事故：256 MB 的分享链接经由代理下到 ~118 MB 就断，重试永远从 0 开始，于是这条
// 链接根本下不完。这一组全部用**真密文**（store-crypto 出的帧）和**真 ReadableStream**
// 跑：续传的正确性是"拼出来的字节是不是原文"，而不是"有没有再发一个请求"。
//
// 这里的每一条都盯着同一件事的不同侧面：续传只在**可验证**的时候发生，而且续上去的
// 那一段必须正好是缺的那一段 —— 多一个字节、少一个字节、来自别处的一个字节，都要在
// 它进 sink 之前被挡住。
describe("downloadBlob 断线续传", () => {
  /** 一个文件的真密文 + 它的明文。frames 之和就是服务端 blob 的字节。 */
  async function fixture(sizes: number[]): Promise<{
    key: CryptoKey;
    cipher: Uint8Array;
    plain: Uint8Array;
    frames: Uint8Array[];
  }> {
    const sk = await generateStoreKey();
    const files = sizes.map((n, i) => {
      const bytes = new Uint8Array(n);
      for (let j = 0; j < n; j++) bytes[j] = (i * 7 + j) & 0xff;
      return new File([bytes], `f${i}.bin`);
    });
    const frames: Uint8Array[] = [];
    for await (const fr of encryptFiles(files, sk.key)) frames.push(fr);
    const plain = concat(await Promise.all(files.map(async (f) => new Uint8Array(await f.arrayBuffer()))));
    return { key: sk.key, cipher: concat(frames), plain, frames };
  }

  /** 这一次响应该怎么答。默认：从请求的 start 开始，把剩下的全给完，干净结束。 */
  interface Turn {
    /** fetch 本身 reject（离线 / DNS / 连接被拒），根本没有响应。 */
    reject?: boolean;
    status?: number;
    /** 覆盖/删除某个响应头。值为 null 表示删掉它。 */
    headers?: Record<string, string | null>;
    /** 这一次只给多少字节（默认全给）。 */
    deliver?: number;
    /** 给完之后怎么收场：cut = 流在中途 error（连接被掐），eof = 干净关闭。 */
    end?: "cut" | "eof" | "stall";
    /** 在声明的长度之外多塞的字节数 —— 服务端/中间人说谎的形状。 */
    overrun?: number;
    /** 每次 enqueue 的大小，用来把一帧拆到多次 read 里。 */
    piece?: number;
  }

  interface Served {
    /** 每一次请求的 Range 头，没带就是 null —— 断言"续传正好从哪里接上"。 */
    ranges: (string | null)[];
    fetchMock: ReturnType<typeof vi.fn>;
  }

  /** 一个会说 HTTP 的假服务端：认 `bytes=N-`，答 206 + Content-Range，不认就答 200。
   *  turns 逐次消费，用完之后一律"从 start 全给完并干净结束"。 */
  function serve(cipher: Uint8Array, turns: Turn[] = []): Served {
    const ranges: (string | null)[] = [];
    let i = 0;
    const fetchMock = vi.fn(async (_url: string, init?: RequestInit) => {
      const raw = (init?.headers as Record<string, string> | undefined)?.Range ?? null;
      ranges.push(raw);
      const t: Turn = turns[i++] ?? {};
      if (t.reject) throw new TypeError("Failed to fetch");
      const m = /^bytes=(\d+)-$/.exec(raw ?? "");
      const start = m ? Number(m[1]) : 0;
      const partial = start > 0;
      const h: Record<string, string> = partial
        ? {
            "Content-Range": `bytes ${start}-${cipher.length - 1}/${cipher.length}`,
            "Content-Length": String(cipher.length - start),
          }
        : { "Accept-Ranges": "bytes", "Content-Length": String(cipher.length) };
      for (const [k, v] of Object.entries(t.headers ?? {})) {
        if (v === null) delete h[k];
        else h[k] = v;
      }
      const status = t.status ?? (partial ? 206 : 200);
      const tail = cipher.subarray(start);
      const give = t.deliver ?? tail.length;
      const piece = t.piece ?? 64 * 1024;
      // pull 而不是 start：controller.error() 会**清空队列**，一次性 enqueue 完再
      // error 的流，消费方一个字节都读不到 —— 那考的就不是"流到一半被掐断"了。
      let off = 0;
      let extra = 0;
      return {
        ok: status >= 200 && status < 300,
        status,
        headers: new Headers(h),
        body: new ReadableStream<Uint8Array>({
          pull(c) {
            if (off < give) {
              c.enqueue(tail.slice(off, Math.min(off + piece, give)));
              off += piece;
              return;
            }
            if(t.end==="stall")return;
            // 声明之外的字节：帧本身完全合法，只有长度是假的 —— 认证解密挡不住它。
            const over = t.overrun ?? 0;
            if (extra < over) {
              const n = Math.min(piece, over - extra);
              c.enqueue(cipher.slice(0, n));
              extra += n;
              return;
            }
            if (t.end === "cut") c.error(new TypeError("network error"));
            else c.close();
          },
        }),
      };
    });
    vi.stubGlobal("fetch", fetchMock);
    return { ranges, fetchMock };
  }

  /** 收下所有明文，顺便记下每一次交付 —— 重复的那一段会在这里露出来。 */
  function collector() {
    const parts: Uint8Array[] = [];
    return { parts, onChunk: async (pt: Uint8Array) => { parts.push(pt); } };
  }

  /** 让所有退避一次走完：按真实进度推假时钟，直到那个 promise 落定。
   *  旧版固定推 40 次就停手，真解密慢一点（托管 CI）退避定时器就再没人推，用例挂到
   *  5 秒超时（9fff9258 的 web 失败）—— 原因与修正见 settle-fake-timers.ts。 */
  const settle = settleWithFakeTimers;

  afterEach(() => {
    vi.useRealTimers();
  });

  it("reopens an encrypted prefix only after an exact range response", async () => {
    const {DownloadPrefix} = await import("./download-prefix");
    const {key,plain,cipher} = await fixture([(1<<20)+200000]);
    const data = new Map<number,Uint8Array>();
    const reopen = () => new DownloadPrefix(cipher.length,{
      offsets:new Set(data.keys()), read:async at=>data.get(at),
      write:async (at,bytes)=>{data.set(at,bytes.slice());},
      clear:async ()=>{data.clear();}, close:()=>{}
    });
    const first = reopen();
    const controller = new AbortController();
    serve(cipher);
    await expect(downloadBlob("test-id",key,async()=>{},()=>{
      if(first.offset) controller.abort();
    },plain.length,controller.signal,{prefix:first})).rejects.toThrow();
    expect(reopen().offset).toBe(1<<20);
    serve(cipher);
    await expect(downloadBlob("test-id",key,async()=>{throw Error("Disk removed");},
      undefined,plain.length,undefined,{prefix:reopen()})).rejects.toThrow("Disk removed");
    expect(reopen().offset).toBe(1<<20);
    const {ranges} = serve(cipher);
    const sink = collector();
    await downloadBlob("test-id",key,sink.onChunk,undefined,plain.length,undefined,{prefix:reopen()});
    expect(ranges).toEqual(["bytes=1048576-"]);
    expect(Buffer.compare(concat(sink.parts),plain)).toBe(0);
    serve(cipher,[{status:200}]);
    const rejected = collector();
    await expect(downloadBlob("test-id",key,rejected.onChunk,undefined,plain.length,undefined,{prefix:reopen()})).rejects.toThrow();
    expect(rejected.parts).toHaveLength(0);
    expect(data.size).toBe(0);
  });

  it("abandons a silent resumable body and requests only its missing tail",async()=>{
    const {key,plain,cipher}=await fixture([17,19,23]);
    const {ranges}=serve(cipher,[{deliver:9,end:"stall"}]);
    const sink=collector();
    vi.useFakeTimers();
    const task=downloadBlob("test-id",key,sink.onChunk,undefined,plain.length);
    await vi.advanceTimersByTimeAsync(29_999);
    expect(ranges).toEqual([null]);
    await vi.advanceTimersByTimeAsync(502);
    await task;
    expect(ranges).toEqual([null,"bytes=9-"]);
    expect(concat(sink.parts)).toEqual(plain);
  });

  it("keeps one read pending across sink latency without delivering out of order", async () => {
    const { key, frames, plain, cipher } = await fixture([17, 19, 23]);
    let reads = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(c) {
        if (reads === frames.length) c.close();
        else c.enqueue(frames[reads++]);
      },
    }, { highWaterMark: 0 });
    vi.stubGlobal("fetch", async () => ({ ok: true, status: 200, body,
      headers: new Headers({ "Accept-Ranges": "bytes", "Content-Length": String(cipher.length) }) }));
    const sink = collector();
    await downloadBlob("test-id", key, async bytes => {
      if (!sink.parts.length) expect(reads).toBe(2);
      await sink.onChunk(bytes);
    }, undefined, plain.length);
    expect(concat(sink.parts)).toEqual(plain);
  });

  it("keeps its retry budget offline and wakes on the next network", async () => {
    const { key, cipher, plain } = await fixture([137]);
    const { ranges } = serve(cipher, [{ deliver: 7, end: "cut" }]);
    vi.spyOn(navigator, "onLine", "get").mockReturnValue(false);
    const sink = collector();
    let waiting = false;
    try {
      const done = downloadBlob("test-id", key, sink.onChunk, undefined, plain.length, undefined, {
        onRecovery: r => { if (r.phase === "waiting") waiting = true; },
      });
      await vi.waitFor(() => expect(waiting).toBe(true));
      expect(ranges).toHaveLength(1);
      window.dispatchEvent(new Event("online"));
      await done;
      expect(ranges).toEqual([null, "bytes=7-"]);
      expect(concat(sink.parts)).toEqual(plain);
    } finally { vi.restoreAllMocks(); }
  });

  it("帧中间被掐断：从确切的密文偏移接上，拼出来的字节和原文逐字节相同", async () => {
    const { key, cipher, plain, frames } = await fixture([300 * 1024]); // 2 帧
    // 第一帧之后再走一点点 —— 断点落在第二帧中间，解密器手里正攥着半帧。
    const cut = frames[0].length + 1000;
    const { ranges } = serve(cipher, [{ deliver: cut, end: "cut", piece: 4096 }]);
    vi.useFakeTimers();
    const c = collector();
    const phases: string[] = [];
    const out = await settle(
      downloadBlob("test-id", key, c.onChunk, undefined, plain.length, undefined, {
        onRecovery: (r) => phases.push(r.phase),
      }),
    );
    expect(out, String(out)).toBeUndefined();
    expect(concat(c.parts), "续传拼出来的明文和原文不一致").toEqual(plain);
    // 续传的起点是**已经喂进解密器并落过盘**的密文偏移 —— 也就是第一次真正收下的
    // 那些字节，不是"最后一个完整帧"，更不是断点本身。
    expect(ranges[0]).toBeNull();
    expect(ranges[1]).toBe(`bytes=${cut}-`);
    expect(ranges).toHaveLength(2);
    expect(phases).toEqual(["waiting", "resuming", "streaming"]);
  });

  it("多文件 + 空文件：续传之后每个文件的边界仍然对得上", async () => {
    // 空文件在密文里没有任何帧，边界完全由明文长度决定；续传把明文流接起来之后
    // 这些边界必须一个不差。
    const { key, cipher, plain } = await fixture([200 * 1024, 0, 50, 0, 120 * 1024]);
    const { ranges } = serve(cipher, [
      { deliver: 100 * 1024, end: "cut", piece: 8192 },
      { deliver: 90 * 1024, end: "cut", piece: 8192 },
    ]);
    vi.useFakeTimers();
    const c = collector();
    const out = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(out, String(out)).toBeUndefined();
    expect(concat(c.parts)).toEqual(plain);
    expect(ranges).toHaveLength(3);
  });

  it("干净但短的 EOF 也算中断：接上去下完，不当成完成", async () => {
    // 连接没有报错，流就是提前关了。没有长度可以核对的时候这只能靠最后的认证长度
    // 检查抓出来（那是一次失败）；这里 Content-Length 在，所以它是可以续的中断。
    const { key, cipher, plain } = await fixture([400 * 1024]);
    const { ranges } = serve(cipher, [{ deliver: 150 * 1024, end: "eof" }]);
    vi.useFakeTimers();
    const c = collector();
    const out = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(out, String(out)).toBeUndefined();
    expect(concat(c.parts)).toEqual(plain);
    expect(ranges[1]).toBe(`bytes=${150 * 1024}-`);
  });

  it("服务端不认 Range（答 200）：一个字节都不追加，报网络失败", async () => {
    // 这是最危险的一种"成功"：整份文件又来了一遍。接上去的话前半段会被写第二次。
    const { key, cipher, plain } = await fixture([300 * 1024]);
    const { ranges } = serve(cipher, [
      { deliver: 100 * 1024, end: "cut" },
      { status: 200, headers: { "Content-Range": null } },
    ]);
    vi.useFakeTimers();
    const c = collector();
    const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(err).toBeInstanceOf(DownloadNetworkError);
    // 拿到的明文是断点之前那一段，一次不多 —— 没有任何重复交付。
    const got = concat(c.parts);
    expect(got.length).toBeLessThan(plain.length);
    expect(got).toEqual(plain.subarray(0, got.length));
    expect(ranges).toHaveLength(2);
  });

  it("206 的起点不对 / 总长变了 / Content-Range 畸形：一律拒绝", async () => {
    for (const bad of [
      { "Content-Range": "bytes 0-999999/999999" },
      { "Content-Range": "bytes 4096-999998/999999" },
      { "Content-Range": "bytes garbage" },
      { "Content-Range": null },
      { "Content-Length": "nonsense" },
      { "Content-Encoding": "gzip" },
    ] as Record<string, string | null>[]) {
      const { key, cipher, plain } = await fixture([300 * 1024]);
      const { ranges } = serve(cipher, [
        { deliver: 4096, end: "cut" },
        { headers: bad },
      ]);
      vi.useFakeTimers();
      const c = collector();
      const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
      expect(err, `坏头 ${JSON.stringify(bad)} 被接受了`).toBeInstanceOf(DownloadNetworkError);
      expect(ranges).toHaveLength(2);
      vi.useRealTimers();
    }
  });

  it("身子比声明的长：在喂给解密器之前就挡掉，不靠认证解密去兜底", async () => {
    // 多出来的那一段是**合法的密文帧**（同一份 blob 的开头），所以 AEAD 一个字节都
    // 挑不出毛病。能识破它的只有"长度对不上"这一条。
    const { key, cipher, plain } = await fixture([200 * 1024]);
    const { fetchMock } = serve(cipher, [{ overrun: 4096 }]);
    vi.useFakeTimers();
    const c = collector();
    const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(err, "超长的身子被当成了一次成功").toBeInstanceOf(DownloadNetworkError);
    expect(fetchMock).toHaveBeenCalledTimes(1); // 不是可续的中断，不该重连
  });

  it("没有 Accept-Ranges（受限 / burn 文件）：绝不第二次 GET", async () => {
    // 受限文件的每一次 GET 都**消耗一次下载**，而且它压根不支持 Range。自动重连
    // 在这里等于替用户烧掉一次下载机会。
    const { key, cipher, plain } = await fixture([300 * 1024]);
    const { fetchMock } = serve(cipher, [
      { headers: { "Accept-Ranges": null }, deliver: 100 * 1024, end: "cut" },
    ]);
    vi.useFakeTimers();
    const c = collector();
    const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(err).toBeInstanceOf(DownloadNetworkError);
    expect(fetchMock, "受限文件被自动重下了一次").toHaveBeenCalledTimes(1);
  });

  it("续传请求本身 reject：花掉一次预算继续等，下一次 206 成功", async () => {
    // 断线之后网络往往还要几百毫秒才回来 —— 第一次重连 fetch 直接 reject 是常态，
    // 它是同一次中断的延续，不该当场结束一次还剩三次机会的下载。
    const { key, cipher, plain } = await fixture([400 * 1024]);
    const { ranges } = serve(cipher, [
      { deliver: 120 * 1024, end: "cut" },
      { reject: true },
      { reject: true },
      {},
    ]);
    vi.useFakeTimers();
    const c = collector();
    const out = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(out, String(out)).toBeUndefined();
    expect(concat(c.parts)).toEqual(plain);
    expect(ranges).toHaveLength(4);
    // 没产出身子的那两次不推进偏移：三次续传问的是同一个位置。
    expect(ranges[1]).toBe(`bytes=${120 * 1024}-`);
    expect(ranges[2]).toBe(ranges[1]);
    expect(ranges[3]).toBe(ranges[1]);
  });

  it("预算是全局的：一直有进展也只有 1 + 4 次请求", async () => {
    // "每次都往前走了一点"正是代理掐流的样子。按中断次数发预算的话，一个大文件可以
    // 无限重连下去。
    const { key, cipher, plain } = await fixture([2 * 1024 * 1024]);
    const cuts: Turn[] = Array.from({ length: 9 }, () => ({ deliver: 64 * 1024, end: "cut" as const }));
    const { fetchMock } = serve(cipher, cuts);
    vi.useFakeTimers();
    const c = collector();
    const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(err, "预算被进展刷新了").toBeInstanceOf(DownloadNetworkError);
    expect(fetchMock).toHaveBeenCalledTimes(5);
    // 报出去的还是原本那次传输故障，不是"重试用完了"。
    expect((err as DownloadNetworkError).cause).toBeDefined();
  });

  it("全程连不上：1 + 4 次请求之后以网络失败收场", async () => {
    const { key, cipher, plain } = await fixture([300 * 1024]);
    const { fetchMock } = serve(cipher, [
      { deliver: 8192, end: "cut" },
      { reject: true },
      { reject: true },
      { reject: true },
      { reject: true },
      { reject: true },
    ]);
    vi.useFakeTimers();
    const c = collector();
    const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(err).toBeInstanceOf(DownloadNetworkError);
    expect(fetchMock).toHaveBeenCalledTimes(5);
  });

  it("续传时服务端说 404：原样报出来，不再重连", async () => {
    // 对象在中途没了（TTL / 被 burn / GC）。把它说成"下载中断了，再试一次"会把用户
    // 送去重试一条已经不存在的链接。
    const { key, cipher, plain } = await fixture([300 * 1024]);
    const { fetchMock } = serve(cipher, [
      { deliver: 8192, end: "cut" },
      { status: 404 },
    ]);
    vi.useFakeTimers();
    const c = collector();
    const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    expect(err).toBeInstanceOf(StoredDownloadHttpError);
    expect((err as StoredDownloadHttpError).status).toBe(404);
    expect((err as StoredDownloadHttpError).phase).toBe("blob");
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it("密文被篡改：当场失败，一次都不重连，并且把流关掉", async () => {
    const { key, cipher, plain } = await fixture([200 * 1024]);
    const tampered = cipher.slice();
    tampered[tampered.length - 5] ^= 0xff; // 动 tag
    const { fetchMock } = serve(tampered);
    vi.useFakeTimers();
    const c = collector();
    const err = await settle(downloadBlob("test-id", key, c.onChunk, undefined, plain.length));
    // 认证失败必须仍然是认证失败：既不能被说成网络问题，也不能被自动重试掩盖。
    expect(err).toBeInstanceOf(Error);
    expect(err).not.toBeInstanceOf(DownloadNetworkError);
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it("落盘失败：不重连，且这条还开着的流会被关掉", async () => {
    const { key, cipher, plain } = await fixture([300 * 1024]);
    let cancelled = 0;
    const fetchMock = vi.fn(async () => ({
      ok: true,
      status: 200,
      headers: new Headers({ "Accept-Ranges": "bytes", "Content-Length": String(cipher.length) }),
      body: new ReadableStream<Uint8Array>({
        start(c) {
          for (let off = 0; off < cipher.length; off += 4096) c.enqueue(cipher.slice(off, off + 4096));
          c.close();
        },
        cancel() { cancelled++; },
      }),
    }));
    vi.stubGlobal("fetch", fetchMock);
    vi.useFakeTimers();
    const err = await settle(
      downloadBlob("test-id", key, async () => { throw new Error("disk full"); }, undefined, plain.length),
    );
    expect((err as Error).message).toBe("disk full");
    expect(fetchMock, "落盘失败被当成可重试的中断").toHaveBeenCalledTimes(1);
    // 还在流的身子必须被放掉：否则浏览器会继续往一个没人要的下载里灌字节。
    expect(cancelled, "失败之后流还开着").toBe(1);
  });

  it("退避等待里取消：立刻结束，不再发请求", async () => {
    const { key, cipher, plain } = await fixture([300 * 1024]);
    const { fetchMock } = serve(cipher, [{ deliver: 8192, end: "cut" }]);
    vi.useFakeTimers();
    const ac = new AbortController();
    const phases: string[] = [];
    const c = collector();
    const run = downloadBlob("test-id", key, c.onChunk, undefined, plain.length, ac.signal, {
      onRecovery: (r) => phases.push(r.phase),
    });
    const settled = run.then(() => null).catch((e: Error) => e);
    // 推进到"正在等退避"，但不到下一次请求。
    await vi.advanceTimersByTimeAsync(100);
    expect(phases).toEqual(["waiting"]);
    ac.abort();
    const err = await settled;
    expect((err as DOMException).name).toBe("AbortError");
    expect(fetchMock, "取消之后还去发了续传请求").toHaveBeenCalledTimes(1);
    // 取消之后不该再往界面上写"正在重连"。
    expect(phases).toEqual(["waiting"]);
  });
});

it.each(["headers","first byte"])("limits a stalled %s wait without replaying a one-shot download", async where => {
  const {key} = await generateStoreKey();
  const request = vi.fn(async (_url:string, init:RequestInit) => {
    if (where === "headers") return new Promise<Response>((_,reject)=>{
      init.signal?.addEventListener("abort",()=>reject(new DOMException("timeout","AbortError")));
    });
    return new Response(new ReadableStream<Uint8Array>({}));
  });
  vi.stubGlobal("fetch", request);
  vi.useFakeTimers();
  try {
    const task = downloadBlob("test-id",key,async()=>{},undefined,12).catch(e=>e);
    await vi.advanceTimersByTimeAsync(30_001);
    expect(await task).toBeInstanceOf(DownloadNetworkError);
    expect(request).toHaveBeenCalledOnce();
  } finally { vi.useRealTimers(); vi.unstubAllGlobals(); }
});

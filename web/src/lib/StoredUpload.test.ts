// 上传端的一句提醒。发送方是唯一决定文件多大的人，但吃下后果的是接收方：
// 手机浏览器和 Firefox/Safari 必须把整份文件读进内存才能交付。这里只提示，
// 不阻止上传 —— 1 GiB 的上限本身是合理的（CLI 在这个尺寸上真能跑）。
import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { mount, unmount, flushSync } from "svelte";

const uploadFileResumable = vi.fn();
const recover = vi.fn();
const recovery = vi.hoisted(() => ({ enabled: false }));
vi.mock("./upload-recovery", () => ({
  recoveryAvailable: () => recovery.enabled,
  pendingShare: () => recovery.enabled ? { owner: "owner", file: "slot", ttl: 3600, size: 400, burn: true } : null,
}));
vi.mock("./auth.svelte", () => ({ session: () => ({user: recovery.enabled ? {id:"owner"} : null}) }));
vi.mock("./stored-file", () => ({
  uploadRecoverableShare: (...args: unknown[]) => recover(...args),
  uploadFileResumable: (...a: unknown[]) => uploadFileResumable(...a),
  buildDownloadLink: () => "https://relayium.com/d/abc#k=zzz",
  UploadError: class UploadError extends Error { status = 0; },
  UploadFinalizeError: class UploadFinalizeError extends Error {
    constructor(public outcome: string) { super(outcome); }
  },
}));
vi.mock("./upload-keys", () => ({ saveShareKey: vi.fn(() => false) }));

import StoredUpload from "./StoredUpload.svelte";
import { loadLang } from "./i18n.svelte";
import { LARGE_DOWNLOAD_WARN_BYTES } from "./filesink";
import { refreshHolds, resetAppUpdate } from "./app-update.svelte";

let target: HTMLDivElement;
let app: unknown;

async function mountUpload() {
  await loadLang("en");
  target = document.createElement("div");
  document.body.appendChild(target);
  app = mount(StoredUpload, { target });
  await new Promise((r) => setTimeout(r, 0));
  flushSync();
}

/** 走真实的 <input type=file> onchange 路径，而不是直接调内部函数。 */
async function pick(sizes: number[]) {
  const input = target.querySelector('input[type="file"]') as HTMLInputElement;
  const files = sizes.map((size, i) => ({ name: `f${i}.bin`, size }));
  Object.defineProperty(input, "files", { value: files, configurable: true });
  // Svelte 5 把 change 做事件委托，挂在挂载根上 —— 不冒泡的事件到不了处理器。
  input.dispatchEvent(new Event("change", { bubbles: true }));
  flushSync();
  await new Promise((r) => setTimeout(r, 0));
  flushSync();
}

it("retires the previous link even if the next selection fails validation", async () => {
  await mountUpload();
  await pick([1024]);
  expect(target.querySelector(".receipt")).toBeTruthy();
  await pick(Array(1001).fill(1));
  expect(uploadFileResumable).toHaveBeenCalledTimes(1);
  expect(target.querySelector(".receipt")).toBeNull();
  expect(target.textContent).not.toContain("zzz");
});

beforeEach(() => {
  uploadFileResumable.mockReset();
  uploadFileResumable.mockResolvedValue({ id: "abc", key: "zzz", expiresAt: 0 });
  vi.stubGlobal("fetch", vi.fn(async () => ({ json: async () => ({ maxFileSize: 0 }) })) as unknown as typeof fetch);
});

afterEach(() => {
  if (app) unmount(app as never);
  app = null;
  recovery.enabled = false;
  target?.remove();
  vi.unstubAllGlobals();
  resetAppUpdate(); // 别把一个没释放的闸门漏给别的用例
});

describe("StoredUpload 大文件提醒", () => {
  it("总量越过阈值时提醒发送方，且上传照常进行", async () => {
    await mountUpload();
    await pick([LARGE_DOWNLOAD_WARN_BYTES + 1]);

    const note = target.querySelector(".bignote");
    expect(note, "应提醒发送方接收方可能下载不了").not.toBeNull();
    expect(note!.textContent!.trim().length).toBeGreaterThan(0);
    // 只是提示：上传不受影响。
    expect(uploadFileResumable).toHaveBeenCalledTimes(1);
  });

  it("小文件不提醒", async () => {
    await mountUpload();
    await pick([1024 * 1024]);

    expect(target.querySelector(".bignote")).toBeNull();
    expect(uploadFileResumable).toHaveBeenCalledTimes(1);
  });

  it("按总量算：多个各自不大的文件加起来越线也提醒", async () => {
    await mountUpload();
    await pick([70 * 1024 * 1024, 70 * 1024 * 1024, 70 * 1024 * 1024, 70 * 1024 * 1024]);

    expect(target.querySelector(".bignote")).not.toBeNull();
  });

  it("换成一批小文件后提醒消失，不残留上一次的状态", async () => {
    await mountUpload();
    await pick([LARGE_DOWNLOAD_WARN_BYTES + 1]);
    expect(target.querySelector(".bignote")).not.toBeNull();

    await pick([1024]);
    expect(target.querySelector(".bignote")).toBeNull();
  });
});

describe("StoredUpload 上传成功后的终端取回入口", () => {
  it.each([
    [0, "Unlimited downloads", "Burn after reading is off"],
    [1, "1 download", "verification download"],
    [3, "3 downloads", "Burn after reading is off"],
    [undefined, "not reported", "verification download"],
  ])("shows the finished share's policy (%s) independently of the next form", async (maxDownloads, count, hint) => {
    uploadFileResumable.mockResolvedValue({ id: "abc", key: "zzz", expiresAt: 1_900_000_000, maxDownloads, ttlSeconds: 3600 });
    await mountUpload();
    await pick([1024]);
    const summary = () => target.querySelector(".receipt")?.textContent ?? "";
    expect(summary()).toContain(count);
    expect(summary()).toContain(hint);
    expect(summary()).toContain("1 hour");
    expect(summary()).toContain("expires on");
    const before = summary();
    target.querySelector<HTMLInputElement>(".opt input[type=checkbox]")!.click();
    flushSync();
    expect(summary()).toBe(before);
  });

  it.each([0, -1, 1.5, "1900000000", 253_402_300_800, Number.MAX_SAFE_INTEGER])(
    "keeps the copyable link and warning without an invalid deadline (%s)",
    async (expiresAt) => {
      uploadFileResumable.mockResolvedValue({ id: "abc", key: "zzz", expiresAt, maxDownloads: 1, ttlSeconds: 3600 });
      await mountUpload();
      await pick([1024]);
      const summary = target.querySelector(".receipt")?.textContent;
      expect(summary).toContain("verification download");
      expect(summary).not.toContain("expires on");
      expect(target.querySelector<HTMLInputElement>(".row input[readonly]")?.value).toContain("/d/abc");
    },
  );

  it("keeps the single-use warning on older servers when burn was requested", async () => {
    uploadFileResumable.mockResolvedValue({ id: "abc", key: "zzz", expiresAt: 1_900_000_000 });
    await mountUpload();
    target.querySelector<HTMLInputElement>(".opt input[type=checkbox]")!.click();
    flushSync();
    await pick([1024]);
    expect(target.querySelector(".receipt")?.textContent).toContain("1 download only");
  });

  it("同时展示已安装 CLI 和无需持久安装两条路", async () => {
    await mountUpload();
    await pick([1024]);

    expect(target.textContent).toContain("If the Relayium CLI is already installed");
    const temporary = target.querySelector("details.temp-cli") as HTMLDetailsElement | null;
    expect(temporary, "发送结果里没有无需安装入口").not.toBeNull();
    expect(temporary!.querySelector("summary")?.textContent).toContain("No persistent install");
    expect(temporary!.textContent).toContain("Plain curl can only save the ciphertext");
  });

  it("临时脚本带完整密钥链接、校验步骤和自动清理，Windows 也有独立脚本", async () => {
    await mountUpload();
    await pick([1024]);

    const blocks = [...target.querySelectorAll("pre")].map((node) => node.textContent ?? "");
    expect(blocks.some((code) => code.includes("relayium down 'https://relayium.com/d/abc#k=zzz'"))).toBe(true);
    expect(blocks.some((code) => code.includes("openssl dgst") && code.includes("trap 'rm -rf"))).toBe(true);
    expect(blocks.some((code) => code.includes("relayium.exe") && code.includes("Remove-Item"))).toBe(true);
  });
});

// 刷新会把这次上传整个丢掉，连带那把只存在于本机内存里的零知识密钥（要等上传成功
// 才 rememberUploadKey）。这条路完全在 workspace 之外，warnsOnLeave 看不见它，所以
// 全站更新提示条只能靠这个显式闸门知道「现在不能刷」。
describe("StoredUpload × 更新刷新闸门", () => {
  it("上传全程占住闸门，成功后释放", async () => {
    let finish!: (v: unknown) => void;
    uploadFileResumable.mockImplementation(() => new Promise((r) => (finish = r)));
    await mountUpload();
    expect(refreshHolds(), "还没开始上传就不该占").toBe(0);

    await pick([1024]);
    expect(refreshHolds(), "上传在途必须占住").toBe(1);

    finish({ id: "abc", key: "zzz", expiresAt: 0 });
    await new Promise((r) => setTimeout(r, 0));
    flushSync();
    expect(refreshHolds()).toBe(0);
  });

  it("上传失败也释放闸门", async () => {
    uploadFileResumable.mockRejectedValue(new Error("network"));
    await mountUpload();
    await pick([1024]);

    expect(target.querySelector(".err, .error"), "确实是失败那条路").not.toBeNull();
    expect(refreshHolds(), "错误路径漏放会让按钮永远是灰的").toBe(0);
  });

  it("finalize 结果无法确认时，如实说明且不暗示直接重传", async () => {
    const { UploadFinalizeError } = await import("./stored-file");
    uploadFileResumable.mockRejectedValue(new UploadFinalizeError("unconfirmed"));
    await mountUpload();
    await pick([1024]);

    const err = target.querySelector(".error")?.textContent ?? "";
    expect(err).toContain("couldn't confirm that the upload finished");
    expect(err).toContain("My files");
    // Deleting frees storage only; it never reads as a refund, and a retry is new usage.
    expect(err).toContain("deleting it won't give that back");
    expect(err).toContain("uploading again counts again");
    expect(target.querySelector("input[readonly]"), "no link may be shown for an unconfirmed upload").toBeNull();
    expect(uploadFileResumable).toHaveBeenCalledTimes(1);
    expect(refreshHolds()).toBe(0);
  });

  it("finalize 明确失败（failed/expired/removed）走普通失败文案", async () => {
    const { UploadFinalizeError } = await import("./stored-file");
    for (const outcome of ["failed", "expired", "removed"] as const) {
      uploadFileResumable.mockReset();
      uploadFileResumable.mockRejectedValue(new UploadFinalizeError(outcome));
      await mountUpload();
      await pick([1024]);
      expect(target.querySelector(".error")?.textContent, outcome).toBe("Upload failed, please try again.");
      unmount(app as never);
      app = null;
  recovery.enabled = false;
      target.remove();
    }
  });

  it("用户取消也释放闸门", async () => {
    let reject!: (e: unknown) => void;
    uploadFileResumable.mockImplementation(() => new Promise((_, rj) => (reject = rj)));
    await mountUpload();
    await pick([1024]);
    expect(refreshHolds()).toBe(1);

    (target.querySelector(".cancel, .btn-ghost") as HTMLButtonElement | null)?.click();
    reject(new Error("aborted"));
    await new Promise((r) => setTimeout(r, 0));
    flushSync();

    expect(refreshHolds()).toBe(0);
  });

  it("空选择直接早退，不占闸门", async () => {
    await mountUpload();
    await pick([]);
    expect(refreshHolds()).toBe(0);
  });
});

// Audit W3 (2026-09-28): the bar read "Uploading… 100%" the moment the last
// byte left, while the finalize/complete call — which can still fail or come
// back unconfirmed — was still outstanding.
describe("StoredUpload progress before server confirmation", () => {
  it("holds below 100 % and says it is confirming until the upload resolves", async () => {
    let report!: (p: { phase: string; sent: number; total: number }) => void;
    let finish!: (v: unknown) => void;
    uploadFileResumable.mockImplementation((_f: unknown, _o: unknown, onProgress: typeof report) => {
      report = onProgress;
      return new Promise((r) => (finish = r));
    });
    await mountUpload();
    await pick([1024]);

    report({ phase: "uploading", sent: 512, total: 1024 });
    flushSync();
    expect(target.querySelector(".phase")?.textContent).toBe("Uploading… 50%");

    report({ phase: "uploading", sent: 1024, total: 1024 });
    flushSync();
    const bar = target.querySelector('[role="progressbar"]')!;
    expect(bar.getAttribute("aria-valuenow"), "no 100 % before the server confirms").toBe("99");
    expect(target.querySelector(".phase")?.textContent).toBe("Confirming upload…");
    expect(target.textContent).not.toContain("100%");

    finish({ id: "abc", key: "zzz", expiresAt: 0 });
    await new Promise((r) => setTimeout(r, 0));
    flushSync();
    expect(target.querySelector('[role="progressbar"]'), "bar leaves once confirmed").toBeNull();
    expect(target.querySelector("input[readonly]"), "link appears only after confirmation").not.toBeNull();
  });
});

// L1: the rate/ETA line appears only when the upload reports CONFIRMED rate,
// and the speed preference is reachable from the share page.
describe("StoredUpload confirmed rate and remaining time", () => {
  it("shows nothing until a confirmed rate exists, then rate and ETA; hides it while confirming", async () => {
    let report!: (p: { phase: string; sent: number; total: number; rate?: number; etaMs?: number }) => void;
    uploadFileResumable.mockImplementation((_f: unknown, _o: unknown, onProgress: typeof report) => {
      report = onProgress;
      return new Promise(() => {});
    });
    await mountUpload();
    await pick([4 << 20]);
    report({ phase: "uploading", sent: 1 << 20, total: 4 << 20 });
    flushSync();
    expect(target.querySelector(".rate")).toBeNull();
    report({ phase: "uploading", sent: 2 << 20, total: 4 << 20, rate: 512 * 1024, etaMs: 4_000 });
    flushSync();
    expect(target.querySelector(".rate")?.textContent).toBe("512 KB/s confirmed · less than a minute left");
    report({ phase: "uploading", sent: 3 << 20, total: 4 << 20, rate: 1 << 20, etaMs: 125_000 });
    flushSync();
    expect(target.querySelector(".rate")?.textContent).toBe("1.0 MB/s confirmed · about 2 min left");
    report({ phase: "uploading", sent: 4 << 20, total: 4 << 20, rate: 1 << 20, etaMs: 0 });
    flushSync();
    expect(target.querySelector(".rate"), "no rate line while the server confirms").toBeNull();
  });

  it("offers the upload speed setting on the share page", async () => {
    await mountUpload();
    expect(target.querySelector("details.speed-pref summary")?.textContent).toBe("Upload speed");
  });
});

it("offers the previous upload and waits for an explicit resume", async () => {
  recovery.enabled = true;
  recover.mockResolvedValue({ id: "abc", key: "zzz", expiresAt: 0 });
  await mountUpload();
  expect(recover).not.toHaveBeenCalled();
  expect(target.querySelector<HTMLInputElement>('input[type="file"]')?.disabled).toBe(true);
  const resume = Array.from(target.querySelectorAll("button")).find(b => b.textContent === "Resume upload");
  expect(resume).toBeDefined();
  resume!.click();
  await vi.waitFor(() => expect(recover).toHaveBeenCalledTimes(1));
  expect(recover.mock.calls[0].slice(-2)).toEqual(["owner", "slot"]);
  expect(uploadFileResumable).not.toHaveBeenCalled();
});

it("shows backup risk and the applicable terms before selecting any files", async () => {
  await mountUpload();
  const note = target.querySelector(".backup-note")!;
  expect(note.textContent).toContain("backup");
  expect(note.textContent).toContain("file loss");
  expect(note.querySelector("a")?.getAttribute("href")).toContain("/terms");
  expect(note.compareDocumentPosition(target.querySelector("input[type=file]")!)).toBe(Node.DOCUMENT_POSITION_FOLLOWING);
});

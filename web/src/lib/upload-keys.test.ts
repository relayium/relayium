import { beforeEach, afterEach, describe, expect, it, vi } from "vitest";
import { saveShareKey, shareKey, removeShareKey, forgetAllUploadKeys } from "./upload-keys";

const old = "relayium.uploadKeys.v1";
const now = 1_800_000_000;
describe("upload-keys", () => {
  beforeEach(() => {
    localStorage.clear();
    vi.useFakeTimers();
    vi.setSystemTime(now * 1000);
  });
  afterEach(() => {
    vi.restoreAllMocks();
    vi.useRealTimers();
    forgetAllUploadKeys();
  });

  it("keeps new links in memory by default, isolated by owner", () => {
    expect(saveShareKey("A", "1", "secret", now+2, false)).toBe(false);
    expect(localStorage.length).toBe(0);
    expect(shareKey("A", "1")).toBe("secret");
    expect(shareKey("B", "1")).toBeUndefined();
    vi.advanceTimersByTime(2000);
    expect(shareKey("A", "1")).toBeUndefined();
  });

  it("ignores empty id, owner or key", () => {
    expect(saveShareKey("A", "", "x", 0, true)).toBe(false);
    expect(saveShareKey("", "1", "x", 0, true)).toBe(false);
    expect(saveShareKey("A", "1", "", 0, true)).toBe(false);
    expect(localStorage.length).toBe(0);
  });

  it("enforces the earlier of expiry or seven days and never resurrects removed keys", () => {
    expect(saveShareKey("A", "1", "first", now+1, true)).toBe(true);
    expect(saveShareKey("B", "1", "second", now+8*86400, true)).toBe(true);
    expect(localStorage.length).toBe(2);
    vi.advanceTimersByTime(1000);
    expect(shareKey("A", "1")).toBeUndefined();
    expect(shareKey("B", "1")).toBe("second");
    vi.setSystemTime((now + 7*86400) * 1000);
    expect(shareKey("B", "1")).toBeUndefined();
    expect(localStorage.length).toBe(0);
    saveShareKey("A", "1", "third", 0, true);
    localStorage.clear();
    expect(shareKey("A", "1")).toBeUndefined();
  });

  it("falls back to this tab when saving is blocked", () => {
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => { throw new Error("quota"); });
    expect(saveShareKey("A", "1", "first", 0, true)).toBe(false);
    expect(shareKey("A", "1")).toBe("first");
  });

  it("keeps other entries, including damaged legacy values, on explicit deletion", () => {
    localStorage.setItem(old, JSON.stringify({ old1: "key1", old2: "key2", damaged: 42 }));
    expect(shareKey("A", "old1")).toBe("key1");
    expect(shareKey("A", "damaged")).toBeUndefined();
    expect(shareKey("A", "toString")).toBeUndefined();
    removeShareKey("A", "old1");
    expect(JSON.parse(localStorage.getItem(old)!)).toEqual({ old2: "key2", damaged: 42 });
  });

  it("never overwrites an unreadable legacy map or its earlier backup", () => {
    localStorage.setItem(old, "broken");
    localStorage.setItem(old + ".corrupt", "prior");
    saveShareKey("A", "new", "secret", 0, true);
    expect(shareKey("A", "old")).toBeUndefined();
    removeShareKey("A", "old");
    expect(localStorage.getItem(old)).toBe("broken");
    expect(localStorage.getItem(old + ".corrupt")).toBe("prior");
  });

  it("clears memory, legacy backup, partial checkpoint and persisted keys on logout", () => {
    localStorage.setItem(old, "broken");
    localStorage.setItem(old + ".corrupt", "prior");
    localStorage.setItem("relayium.share-recovery.v1", "bad");
    saveShareKey("A", "new", "secret", 0, true);
    saveShareKey("A", "mem", "secret", 0, false);
    forgetAllUploadKeys();
    expect(shareKey("A", "mem")).toBeUndefined();
    expect(localStorage.length).toBe(0);
  });
});

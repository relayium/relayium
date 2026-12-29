import { describe, expect, it, vi } from "vitest";
import * as persisted from "./device-history-store";
import { historyStorage, deviceRecords, matchRecord, recordDeviceSend, setHistoryAccount } from "./device-history.svelte";

describe("Device Inbox sent history", () => {
  it("retains the target and record identity for a matching name or folded body", () => {
    setHistoryAccount("alice");
    const text = { id: "first", peer: "laptop", device: "办公室", at: 12, fields: ["text ".repeat(90) + "项目结论"] };
    const file = { ...text, id: "second", peer: "phone", fields: ["Vacation/Photo.JPG"] };
    for (const record of [text, file, file]) recordDeviceSend("alice", record);
    expect(deviceRecords("alice").map(item => item.id)).toEqual(["second", "first"]);
    expect(matchRecord(text, "项目结论", "Laptop")).toContain("项目结论");
    expect(matchRecord(file, "photo.jpg", "Phone")).toContain("Photo.JPG");
    expect(matchRecord(text, "办公室", "Renamed")).not.toBeNull();
    setHistoryAccount("bob");
    recordDeviceSend("alice", file);
    expect(deviceRecords("bob")).toEqual([]);
    expect(deviceRecords("alice")).toEqual([]);
  });
});

it("refreshes storage status when another tab opted out during a send", async () => {
  const restore = vi.spyOn(persisted, "restoreSavedHistory")
    .mockResolvedValueOnce({ enabled: true, failed: false, records: [] })
    .mockResolvedValue({ enabled: false, failed: false, records: [] });
  vi.spyOn(persisted, "persistRecord").mockResolvedValue(false);
  try {
    setHistoryAccount("two-tabs");
    await vi.waitFor(() => expect(historyStorage().enabled).toBe(true));
    recordDeviceSend("two-tabs", { id: "a", device: "desktop", peer: "other", at: 3, fields: ["new"] });
    await vi.waitFor(() => expect(historyStorage()).toMatchObject({ enabled: false, busy: false }));
    expect(restore).toHaveBeenCalledTimes(2);
    expect(deviceRecords("two-tabs").map(row => row.id)).toEqual(["a"]);
  } finally {
    setHistoryAccount("");
    vi.restoreAllMocks();
  }
});

import { describe, expect, it } from "vitest";
import { deviceRecords, matchRecord, recordDeviceSend, setHistoryAccount } from "./device-history.svelte";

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

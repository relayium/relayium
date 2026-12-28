import {it, expect, vi} from "vitest";
import {saveReviewed, type Review} from "./collection";
import * as sinks from "./filesink";
import * as stored from "./stored-download";
import * as slices from "./collection-slice";

it("keeps existing recovery blocks when a directory picker falls back to ZIP", async () => {
  const item = {
    slices:true, receipt:{fileId:"a".repeat(32),files:2},
    manifest:{files:[{name:"dir/a",size:slices.blockSize},{name:"dir/b",size:1}]},
  } as Review;
  const done = vi.fn(async () => { throw new Error("ZIP failed"); });
  const target = {...sinks.zipTarget(),done};
  vi.spyOn(sinks,"pickSaveTarget").mockResolvedValue(target);
  const selected = vi.spyOn(slices,"readSelected").mockResolvedValue();
  vi.spyOn(slices,"readSmallRun").mockResolvedValue();
  vi.spyOn(stored,"writeStoredObject").mockImplementation(async ({target}) => { await target.done?.(); });
  const saved = vi.fn();
  try {
    await expect(saveReviewed([item],new AbortController().signal,vi.fn(),saved,false,
      new Map(),undefined,undefined,{owner:"account",unavailable:vi.fn()})).rejects.toThrow("ZIP failed");
    expect(selected).not.toHaveBeenCalled();
    expect(saved).not.toHaveBeenCalled();
  } finally { vi.restoreAllMocks(); }
});

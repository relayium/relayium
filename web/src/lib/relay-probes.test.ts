import { it, expect, vi } from "vitest";
import { relayProbes } from "./relay-probes";
it("coalesces only the same live allocation and forgets settled results", async () => {
  const measure = vi.fn(async () => 45);
  const probes = relayProbes(measure);
  const entry = { id: "r", iceServers: [{urls:"turn:r.invalid",credential:"a"}] };
  const first = probes.run(entry);
  expect(probes.run(structuredClone(entry))).toBe(first);
  expect(probes.run({...entry,iceServers:[{urls:"turn:r.invalid",credential:"b"}]})).not.toBe(first);
  probes.reset();
  const next = probes.run(entry);
  expect(await first).toBeNull();
  expect(await next).toBe(45);
  await probes.run(entry);
  expect(measure).toHaveBeenCalledTimes(4);
});
it("does not poison the next allocation on a failed probe", async () => {
  const probes = relayProbes(vi.fn().mockRejectedValueOnce(new Error()).mockResolvedValue(12));
  const entry = {id:"r",iceServers:[]};
  expect(await probes.run(entry)).toBeNull();
  expect(await probes.run(entry)).toBe(12);
});

it("shares a short successful timing only until expiry or network change",async()=>{
  vi.useFakeTimers();
  try {
    const measure=vi.fn(async()=>35);
    const p=relayProbes(measure,5000);
    const item={id:"r",iceServers:[]};
    await p.run(item); await p.run(item);
    expect(measure).toHaveBeenCalledTimes(1);
    p.reset(); await p.run(item);
    expect(measure).toHaveBeenCalledTimes(2);
    await vi.advanceTimersByTimeAsync(5001); await p.run(item);
    expect(measure).toHaveBeenCalledTimes(3);
  }finally{vi.useRealTimers();}
});

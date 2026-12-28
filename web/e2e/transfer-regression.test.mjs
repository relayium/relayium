import { it, expect } from "vitest";
import { compareTransferRuns } from "./transfer-regression.mjs";
function fixture(ms) {
  return {status:"PASS",configuration:{samples:20,cases:["small"]},provenance:{browser:{product:"local"}},
    samples:["A→B","B→A"].flatMap(direction=>Array.from({length:20},()=>({
      direction,kind:"small",verified:true,durations:{verifiedReadyMs:ms}
    })))};
}
it("rejects unmatched and incomplete transfer runs",()=>{
  const sample=fixture(100);
  sample.samples.pop();
  expect(()=>compareTransferRuns(fixture(100),sample)).toThrow();
  sample.provenance.browser.product="other";
  expect(()=>compareTransferRuns(fixture(100),sample)).toThrow(/differ/);
});
it("checks both tails and medians without flagging clock noise",()=>{
  expect(compareTransferRuns(fixture(1),fixture(4))).toEqual([]);
  const slower=fixture(131);
  expect(compareTransferRuns(fixture(100),slower)).toHaveLength(2);
  slower.samples[0].durations.verifiedReadyMs=200;
  slower.samples[1].durations.verifiedReadyMs=200;
  expect(compareTransferRuns(fixture(100),slower)).toContain("small/A→B/p95Ms");
});

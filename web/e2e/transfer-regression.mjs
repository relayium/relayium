// Compare like-for-like verified runs only. A small absolute allowance
// keeps sub-millisecond text samples from failing on normal clock jitter.
import { isDeepStrictEqual } from "node:util";
import { distribution } from "./transfer-performance-core.mjs";

export function compareTransferRuns(before, after) {
  function settings(run) {
    const { out, ...config } = run.configuration;
    const { cpu, logicalCpus, os, node, browser } = run.provenance;
    if (run.status !== "PASS" || config.control || config.samples < 20 ||
        !config.cases.length || !run.samples.every(s=>s.verified===true))
      throw Error("Expected a verified benchmark with at least 20 samples");
    return {schema:run.schema,cpu,logicalCpus,os,node,browser:browser.product,config};
  }
  if (!isDeepStrictEqual(settings(before),settings(after))) throw Error("Benchmark configurations differ");
  const failures=[];
  for(const kind of before.configuration.cases) for(const direction of ["A→B","B→A"]){
    const times = run => {
      const samples = run.samples.filter(s=>!s.warmup && s.kind===kind && s.direction===direction)
        .map(s=>s.durations.verifiedReadyMs);
      if (samples.length!==run.configuration.samples) throw Error("Missing benchmark samples");
      return distribution(samples);
    };
    const a=times(before), b=times(after);
    for (const [key,factor] of [["medianMs",1.25],["p95Ms",1.5]]) {
      if (b[key]>a[key]*factor+5) failures.push([kind,direction,key].join("/"));
    }
  }
  return failures;
}

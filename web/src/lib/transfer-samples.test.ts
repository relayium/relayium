import {it,expect} from "vitest";
import {TransferSamples} from "./transfer-samples";

it("counts stalls, excludes replayed bytes and keeps bounded history",()=>{
  const sampler = new TransferSamples(0);
  sampler.sample(500,100);
  sampler.sample(1000,80);
  const state = sampler.sample(1500,120);
  expect(state.rates).toEqual([200,0,40]);
  expect(state.average).toBe(80);
  for(let i=4;i<100;i++) sampler.sample(i*500,120);
  const final = sampler.sample(50000,120);
  expect(final.rates.length).toBe(60);
  expect(final.peak).toBe(200);
});

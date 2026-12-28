import {it,expect,afterEach,vi} from "vitest";
import {beginReceipt,enableReceipt,forgetReceipt,lastReceipt,remainingFiles} from "./live-restart";
import {chainHash} from "./transfer";

afterEach(()=>{enableReceipt(false);forgetReceipt();vi.restoreAllMocks();});
it("requires opt-in and verifies completed files after both sides restart",async()=>{
  const batch=[new File(["one"],"a"),new File(["two"],"b"),new File(["three"],"c")];
  const files=batch.map(file=>({file}));
  expect(beginReceipt(batch)).toBeUndefined();
  enableReceipt(true);
  const save=beginReceipt(batch)!;
  for(let i=0;i<2;i++)await save(i,await chainHash(new Uint8Array(32),new Uint8Array(await batch[i].arrayBuffer())));
  enableReceipt(false);
  const code=lastReceipt();
  expect(code).toMatch(/^R1-2-/);
  const signal=new AbortController().signal;
  expect(await remainingFiles(code,files,signal)).toEqual(files.slice(2));
  await expect(remainingFiles(code,[{file:new File(["bad"],"a")},...files.slice(1)],signal)).rejects.toThrow();
  await expect(remainingFiles(code,[...files].reverse(),signal)).rejects.toThrow();
  vi.spyOn(Date,"now").mockReturnValue(Date.now()+86400001);
  expect(lastReceipt()).toBe("");
});
it("clears progress after the last verified close",async()=>{
  enableReceipt(true);
  const save=beginReceipt([{name:"x",size:0},{name:"y",size:0}])!;
  await save(0,new Uint8Array(32));
  expect(lastReceipt()).not.toBe("");
  await save(1,new Uint8Array(32));
  expect(lastReceipt()).toBe("");
});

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

import {splitFile,joinParts,partSize} from "./live-parts";
import {CHUNK_SIZE} from "./transfer";

it("reselects a single source across two restarts and verifies before committing",async()=>{
  const signal=new AbortController().signal;
  const file=new File([new Uint8Array(partSize*2), "end"],"video");
  const batch=await splitFile(file,signal);
  const parts=batch.map(p=>p.file);
  expect(parts[0].name.startsWith("video.")).toBe(true);
  let chain=new Uint8Array(32);
  for(let i=0;i<partSize;i+=CHUNK_SIZE){
    chain=await chainHash(chain,new Uint8Array(Math.min(partSize-i,CHUNK_SIZE)));
  }
  enableReceipt(true);
  await beginReceipt(parts)!(0,chain);
  const tail=await remainingFiles(lastReceipt(),await splitFile(file,signal),signal);
  expect(tail.length).toBe(2);
  await beginReceipt(tail.map(p=>p.file))!(0,chain);
  expect((await remainingFiles(lastReceipt(),batch,signal))[0].file.name).toBe(parts[2].name);
  const changed=new File([file.slice(0,-3),"bad"],"video");
  await expect(remainingFiles(lastReceipt(),await splitFile(changed,signal),signal)).rejects.toThrow();
  const write=vi.fn(async (_:Uint8Array)=>{}), close=vi.fn(async()=>{}), abort=vi.fn(async()=>{});
  const open=vi.fn(async()=>({write,close,abort}));
  await expect(joinParts(parts.slice(1),signal,open)).rejects.toThrow();
  expect(open).not.toHaveBeenCalled();
  await expect(joinParts([...parts.slice(0,2),new File(["bad"],parts[2].name)],signal,open)).rejects.toThrow();
  expect(abort).toHaveBeenCalledOnce();
  expect(close).not.toHaveBeenCalled();
  write.mockClear();
  await joinParts(parts.reverse(),signal,open);
  expect(close).toHaveBeenCalledOnce();
  expect(write.mock.calls.map(([b])=>b.length)).toEqual([partSize,partSize,3]);
  expect(new TextDecoder().decode(write.mock.calls[2][0])).toBe("end");
});

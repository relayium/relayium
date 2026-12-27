import { afterEach, expect, it, vi } from "vitest";
import { checkedSender, checkRecoverySpace, RecoverySpace, sweepGuest, type Receipt } from "./collection";
import { savedHere, remember } from "./collection-history";
import { guestBindings, guestCheckpoint } from "./collection-keys";
import { forward, forwardLimit } from "./collection-forward";
import { writeStoredObject } from "./stored-download";
import { newIdempotencyKey, sendFilesToDevice } from "./device-send";
import { CAP_RECEIVE_V3, INBOX_KEY_ALGORITHM } from "./device-inbox";

vi.mock("./collection-keys",()=>({guestBindings:vi.fn(), guestCheckpoint:vi.fn()}));
vi.mock("./stored-download",()=>({writeStoredObject:vi.fn()}));
vi.mock("./device-send",()=>({newIdempotencyKey:vi.fn(),sendFilesToDevice:vi.fn()}));
afterEach(()=>{vi.unstubAllGlobals();vi.resetAllMocks();});

it("keeps download evidence local, expires it and separates account and handoff",()=>{
  const m = new Map<string,string>();
  vi.stubGlobal("localStorage",{getItem:(k:string)=>m.get(k),setItem:(k:string,v:string)=>m.set(k,v)});
  const id = "a".repeat(32);
  const receipt = {fileId:id,fileExpires:Math.floor(Date.now()/1000)+200,sealed:"not retained"} as Receipt;
  remember("a",receipt,"browser");
  expect(savedHere("a")[id]).toBe("browser");
  expect(savedHere("b")).toEqual({});
  expect([...m.values()].join()).not.toContain("retained");
  remember("a",receipt,"local");
  expect(savedHere("a")[id]).toBe("local");
  remember("a",{...receipt,fileExpires:1},"local");
  expect(savedHere("a")).toEqual({});
});

it("validates optional encrypted notes",()=>{
  const sender={name:"Mary",contact:"contact@example.test",note:"line\nline"};
  expect(checkedSender(sender)).toEqual(sender);
  for (const note of ["\u202ehidden",1234,"x".repeat(501),{},null]) expect(checkedSender({...sender,note})).toBeUndefined();
  expect(checkedSender(null)).toBeUndefined();
});

it("budgets space before guest admission and tolerates an unavailable estimate",async()=>{
  const estimate=vi.fn().mockResolvedValueOnce({quota:2e6,usage:1e6}).mockRejectedValueOnce(new Error("no estimate"));
  vi.stubGlobal("navigator",{storage:{estimate}});
  await expect(checkRecoverySpace(100000)).rejects.toBeInstanceOf(RecoverySpace);
  await checkRecoverySpace(100000);
});

it("sweeps expired and orphan guest slots, never another tab or another feature",async()=>{
  const [stale,active,fresh,orphan]=["a","b","c","d"].map(c=>c.repeat(64));
  const dir=(binding:string)=>"relayium.collect."+binding;
  const removeEntry=vi.fn().mockResolvedValue(undefined);
  const root={removeEntry,async *keys(){yield dir(orphan);yield dir(active);yield "relayium.collect.bad";yield "other";}};
  const now=Date.now();
  vi.mocked(guestBindings).mockResolvedValue([stale,active,fresh]);
  vi.mocked(guestCheckpoint).mockImplementation(async (b:string) => (b===orphan ? undefined : {updated:b===fresh?now:now-86400000}));
  vi.stubGlobal("navigator",{
    storage:{getDirectory:async()=>root},
    locks:{request:(k:string,_:unknown,run:(lock:unknown)=>Promise<void>)=>run(k===dir(active)?null:{})},
  });
  vi.stubGlobal("indexedDB",{});
  await sweepGuest(now);
  expect(removeEntry.mock.calls.map(x=>x[0])).toEqual([dir(stale),dir(orphan)]);
});

it("forwards verified bytes only to an eligible device, with no sender fields or collection key",async()=>{
  const device={ID:"a".repeat(32),Name:"Desktop",CreatedAt:1,LastSeenAt:2,Kind:"cli", Inbox:{
    Presence:"online",LastHeartbeatAt:1,PresenceExpiresAt:91,HeartbeatIntervalSeconds:30,ProtocolVersion:1,
    Capabilities:[CAP_RECEIVE_V3],ReceiveCapability:CAP_RECEIVE_V3,AutoAccept:"auto",ReceiveDirReady:true,
    Platform:"linux",AppVersion:"0.16.0",Revoked:false,CanReceive:true,RegisteredAt:1,
    Key:{ID:"k1",Algorithm:INBOX_KEY_ALGORITHM,PublicKey:"A".repeat(43),Generation:1,CreatedAt:1,SupersededAt:0,RevokedAt:0}
  }};
  const review={receipt:{plain:3,files:1,fileId:"f".repeat(32)} as Receipt,manifest:{files:[{name:"dir/a",size:3}]},key:{} as CryptoKey};
  const signal = new AbortController().signal;
  vi.mocked(newIdempotencyKey).mockReturnValue("web-fake");
  vi.mocked(writeStoredObject).mockImplementation(async ({target})=>{
    const sink=await target.file("a",3,"dir/a");
    await sink.write(new Uint8Array([1,2,3]));
    await sink.close();
  });
  await forward(review,device,signal,()=>{});
  expect(sendFilesToDevice).toHaveBeenCalledOnce();
  const [to,files,opts]=vi.mocked(sendFilesToDevice).mock.calls[0];
  expect(to.deviceID).toBe(device.ID);
  expect(files[0].path).toBe("dir/a");
  expect(files[0].file.size).toBe(3);
  expect(opts.idempotencyKey).toBe("web-fake");
  await expect(forward({...review,receipt:{...review.receipt,plain:forwardLimit+1}},device,signal,()=>{})).rejects.toThrow();
  await expect(forward(review,{...device,Inbox:null},signal,()=>{})).rejects.toThrow();
  vi.mocked(writeStoredObject).mockRejectedValue(new Error("incomplete"));
  await expect(forward(review,device,signal,()=>{})).rejects.toThrow();
  expect(sendFilesToDevice).toHaveBeenCalledOnce();
});

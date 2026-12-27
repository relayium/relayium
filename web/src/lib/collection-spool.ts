import type {SaveTarget} from "./filesink";
import type {StoreSource} from "./store-crypto";
import type {OutgoingFile} from "./device-send";

const prefix="relayium.forward.";
const own=/^relayium\.forward\.[0-9a-f-]{36}$/;
export class ForwardStorageError extends Error {}

export async function sweepForward() {
  if (!navigator.locks || !navigator.storage?.getDirectory) return;
  const root=await navigator.storage.getDirectory();
  for await (const name of root.keys()) {
    if (!own.test(name)) continue;
    await navigator.locks.request(name,{ifAvailable:true},async lock=>{
      if (lock) await root.removeEntry(name).catch(()=>{});
    });
  }
}

interface Block {
  start:number;
  bytes:number;
  offset:number;
  iv:Uint8Array<ArrayBuffer>;
}

// The only persistent bytes are authenticated ciphertext. The random key
// and index never leave this job. Device Inbox creates its own independent
// key, manifest and ciphertext after the original has been verified.
export async function withForwardSpool<T>(bytes:number, signal:AbortSignal,
    verify:(target:SaveTarget)=>Promise<void>, send:(files:OutgoingFile[])=>Promise<T>) {
  if (!navigator.storage?.getDirectory || !navigator.locks) throw new ForwardStorageError();
  const {usage,quota}=await navigator.storage.estimate();
  if (usage!==undefined && quota!==undefined && quota-usage < bytes*1.01+1024*1024) throw new ForwardStorageError();
  const root=await navigator.storage.getDirectory();
  const name=prefix+crypto.randomUUID();
  return navigator.locks.request(name, {signal}, async ()=>{
    const key=await crypto.subtle.generateKey({name:"AES-GCM",length:256},false,["encrypt","decrypt"]);
    const handle=await root.getFileHandle(name,{create:true});
    let writer:FileSystemWritableFileStream|undefined;
    const files:OutgoingFile[]=[];
    let offset=0, total=0;
    let blob:File;
    try {
      writer=await handle.createWritable();
      await verify({
        label:"Device Inbox",
        async file(name,size,path) {
          let count=0;
          const blocks:Block[]=[];
          const file:StoreSource={name,size,slice(start,end) {
            return {async arrayBuffer(){
              signal.throwIfAborted();
              const until=Math.min(size,end);
              const result=new Uint8Array(until-start);
              let lo=0, hi=blocks.length;
              while (lo<hi) {
                const mid=(lo+hi)>>>1, block=blocks[mid];
                if (block.start+block.bytes<=start) lo=mid+1; else hi=mid;
              }
              let copied=0;
              for (let i=lo;i<blocks.length && blocks[i].start<until;i++) {
                const b=blocks[i];
                const ct=await blob.slice(b.offset,b.offset+b.bytes+16).arrayBuffer();
                const plain=new Uint8Array(await crypto.subtle.decrypt({name:"AES-GCM",iv:b.iv},key,ct));
                const part=plain.subarray(Math.max(0,start-b.start),until-b.start);
                result.set(part,copied);
                copied+=part.length;
              }
              if (copied!==result.length) throw new Error("Incomplete encrypted spool");
              return result.buffer;
            }};
          }};
          return {
            async write(chunk) {
              signal.throwIfAborted();
              if (count+chunk.length>size || total+chunk.length>bytes) throw new Error("Size exceeded");
              const iv=crypto.getRandomValues(new Uint8Array(12));
              const encrypted=await crypto.subtle.encrypt({name:"AES-GCM",iv},key,chunk.slice());
              await writer!.write(encrypted);
              blocks.push({start:count,bytes:chunk.length,offset,iv});
              count+=chunk.length; total+=chunk.length; offset+=encrypted.byteLength;
            },
            async close() {
              if (count!==size) throw new Error("Incomplete file");
              files.push({file,path});
            }
          };
        }
      });
      signal.throwIfAborted();
      if (total!==bytes) throw new Error("Incomplete batch");
      await writer.close(); writer=undefined;
      blob=await handle.getFile();
      if (offset!==blob.size) throw new ForwardStorageError();
      return await send(files);
    } finally {
      await writer?.abort().catch(()=>{});
      await root.removeEntry(name).catch(()=>{});
    }
  });
}

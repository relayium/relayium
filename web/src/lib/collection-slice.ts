import { openBlocks, type Blocks, type Recovery } from "./collection-cache";
import { FRAME_OVERHEAD, STORE_CHUNK_SIZE, StoreDecryptor } from "./store-crypto";
import type { Review } from "./collection";
import type { FileSink } from "./filesink";

// A verified manifest is immutable. Build prefix sums lazily, once per
// unlocked list, so repeated individual reads and late retries stay linear.
const offsets = new WeakMap<Review["manifest"], {start:number; sequence:number}[]>();
export function fileRange({manifest,receipt}:Review,index:number) {
  const files=manifest.files;
  if (!Number.isSafeInteger(index) || !files[index]) throw new Error("Invalid file");
  const table = offsets.get(manifest) ?? [{start:0, sequence:1}];
  offsets.set(manifest,table);
  while (table.length <= index) {
    const prev = table[table.length - 1];
    const bytes = files[table.length - 1].size;
    const frames = Math.ceil(bytes / STORE_CHUNK_SIZE);
    table.push({start:prev.start + bytes + frames * FRAME_OVERHEAD, sequence:prev.sequence + frames});
  }
  const {start,sequence}=table[index];
  const size=files[index].size;
  const end=start+size+Math.ceil(size/STORE_CHUNK_SIZE)*FRAME_OVERHEAD;
  if(!Number.isSafeInteger(end)||end>receipt.wire||!/^[a-f0-9]{32}$/.test(receipt.fileId)) throw new Error("Bad offsets");
  return {start,end,size,sequence};
}

// Only network interruptions may retry. The consumer owns the partially
// filled frame so retries never rewind the local sink.
async function* range(receipt:Review["receipt"],at:number,end:number,signal:AbortSignal){
    let attempts=0,lastProgress=at;
    while(at<end){
      signal.throwIfAborted();
      const controller=new AbortController();
      // Bound only network waits. A slow disk or an open permission dialog
      // must never interrupt an otherwise healthy download.
      const watchdog = () => setTimeout(() => controller.abort(), 30_000);
      let timer = watchdog();
      let reader:ReadableStreamDefaultReader<Uint8Array>|undefined;
      try{
        const response=await fetch("/api/collections/files/"+receipt.fileId+"/blob",{
          credentials:"same-origin",redirect:"error",cache:"no-store",
          signal:AbortSignal.any([signal,controller.signal]),headers:{Range:"bytes="+at+"-"+(end-1)}
        }).catch(()=>undefined);
        clearTimeout(timer);
        if(response && ![408,500,502,503,504].includes(response.status)){
          const h=response.headers;
          if(response.status!==206||!response.body||h.get("Content-Range")!=="bytes "+at+"-"+(end-1)+"/"+receipt.wire||
            h.get("Content-Length")!==String(end-at)||(h.get("Content-Encoding")??"identity")!=="identity")
            throw new Error("Invalid file range");
          reader=response.body.getReader();
          while(at<end){
            timer = watchdog();
            const part=await reader.read().catch(()=>undefined);
            clearTimeout(timer);
            if(!part||part.done)break;
            if(part.value.byteLength>end-at)throw new Error("Range overrun");
            if(!part.value.byteLength)break;
            yield part.value;
            at+=part.value.byteLength;
          }
        }
      } finally {
        clearTimeout(timer);
        controller.abort();
        await reader?.cancel().catch(()=>{});
      }
      if(at<end){
        signal.throwIfAborted();
        if(at-lastProgress>=STORE_CHUNK_SIZE){
          attempts=0;
          lastProgress=at;
        }
        if(++attempts>3)throw new Error("Incomplete download");
        await new Promise<void>(resolve=>{
          const finish=()=>{
            clearTimeout(timer);
            signal.removeEventListener("abort",finish);
            resolve();
          };
          const timer=setTimeout(finish,250*2**(attempts-1));
          signal.addEventListener("abort",finish,{once:true});
        });
      }
    }
}

// Bound disk transactions to eight authenticated frames. Never commit any
// plaintext from a damaged group before falling back to its network range.
const frames=8;
export const blockSize=frames*STORE_CHUNK_SIZE;
const wireBlock=blockSize+frames*FRAME_OVERHEAD;

async function decode(key:CryptoKey,sequence:number,data:Uint8Array,size:number){
  const stream=new StoreDecryptor(key,sequence);
  const chunks:Uint8Array[]=[];
  for await(const chunk of stream.push(data)){
    if(chunk.length!==Math.min(STORE_CHUNK_SIZE,size-chunks.length*STORE_CHUNK_SIZE))
      throw new Error("Invalid chunk");
    chunks.push(chunk);
  }
  for await(const _ of stream.end(size))throw new Error("Unexpected frame");
  return chunks;
}

async function* recovered(review:Review,index:number,signal:AbortSignal,cache:Blocks){
  const {start,end,size,sequence}=fileRange(review,index);
  const {key,receipt}=review;
  if(cache.offsets.size){
    // Even a complete local copy requires a live access check on retry.
    const response=await fetch("/api/collections/files/"+receipt.fileId+"/meta",{
      signal:AbortSignal.any([signal,AbortSignal.timeout(30000)]),
      credentials:"same-origin",redirect:"error",cache:"no-store"
    });
    if(!response.ok||(await response.json()).size!==receipt.wire)throw new Error("Download unavailable");
  }
  const unpack=(at:number,data:Uint8Array)=>{
    const group=(at-start)/wireBlock;
    return decode(key,sequence+group*frames,data,Math.min(blockSize,size-group*blockSize));
  };
  let at=start;
  while(at<end){
    signal.throwIfAborted();
    if(cache.offsets.has(at)){
      const data=await cache.read(at).catch(()=>undefined);
      if(data?.length===Math.min(wireBlock,end-at)){
        const chunks=await unpack(at,data).catch(()=>undefined);
        if(chunks){
          yield* chunks;
          at+=data.length;
          continue;
        }
      }
    }
    let stop=at+wireBlock;
    while(stop<end&&!cache.offsets.has(stop))stop+=wireBlock;
    stop=Math.min(stop,end);
    let pending=new Uint8Array(Math.min(stop-at,wireBlock)),used=0;
    for await(const packet of range(receipt,at,stop,signal)){
      for(let p=0;p<packet.length;){
        const n=Math.min(pending.length-used,packet.length-p);
        pending.set(packet.subarray(p,p+n),used);
        p+=n;
        used+=n;
        if(used===pending.length){
          const chunks=await unpack(at,pending);
          signal.throwIfAborted();
          await cache.write(at,pending);
          yield* chunks;
          at+=used;
          used=0;
          pending=new Uint8Array(Math.min(stop-at,wireBlock));
        }
      }
    }
    if(at!==stop)throw new Error("Incomplete block");
  }
}

async function* direct(review:Review,index:number,signal:AbortSignal){
  const {start,end,size,sequence}=fileRange(review,index);
  const stream=new StoreDecryptor(review.key,sequence);
  for await(const packet of range(review.receipt,start,end,signal))yield* stream.push(packet);
  yield* stream.end(size);
}

export async function readSelected(review:Review,index:number,signal:AbortSignal,
  progress:(n:number)=>void,sink:FileSink,recovery?:Recovery){
  let cache:Blocks|undefined;
  try{
    const {size}=fileRange(review,index);
    if(recovery&&size>=blockSize){
      cache=await openBlocks(recovery,review.receipt,index).catch(()=>{recovery.unavailable();return undefined;});
    }
    const stream=cache?recovered(review,index,signal,cache):direct(review,index,signal);
    let written=0;
    for await(const bytes of stream){
      signal.throwIfAborted();
      if(bytes.length!==Math.min(STORE_CHUNK_SIZE,size-written))throw new Error("Invalid chunk");
      await sink.write(bytes);
      written+=bytes.length;
      progress(written);
    }
    signal.throwIfAborted();
    if(written!==size)throw new Error("Incomplete file");
    await sink.close();
    await cache?.clear().catch(()=>recovery?.unavailable());
  }catch(e){await sink.abort?.().catch(()=>{});throw e;}
  finally{cache?.close();}
}

// Adjacent small files share one HTTP request. Close each sink only after
// verifying its entire frame sequence. Empty files consume no sequence.
export async function readSmallRun(review:Review,first:number,stop:number,signal:AbortSignal,
  open:(i:number)=>Promise<FileSink>,advance:(bytes:number)=>void,record:()=>void){
  const {start,sequence}=fileRange(review,first);
  const {end}=fileRange(review,stop-1);
  const stream=new StoreDecryptor(review.key,sequence);
  let i=first,written=0,total=0;
  let sink:FileSink|undefined;
  async function finish(){
    signal.throwIfAborted();
    sink??=await open(i);
    signal.throwIfAborted();
    await sink.close();
    sink=undefined;
    written=0;
    i++;
    record();
  }
  try{
    for await(const packet of range(review.receipt,start,end,signal)){
      for await(const chunk of stream.push(packet)){
        while(i<stop&&!review.manifest.files[i].size)await finish();
        signal.throwIfAborted();
        if(i>=stop)throw new Error("Unexpected frame");
        const size=review.manifest.files[i].size;
        if(chunk.length!==Math.min(STORE_CHUNK_SIZE,size-written))throw new Error("Invalid chunk");
        sink??=await open(i);
        signal.throwIfAborted();
        await sink.write(chunk);
        written+=chunk.length;
        total+=chunk.length;
        advance(chunk.length);
        if(written===size)await finish();
      }
    }
    for await(const _ of stream.end(total))throw new Error("Unexpected frame");
    while(i<stop&&!review.manifest.files[i].size)await finish();
    if(i!==stop)throw new Error("Missing file");
  }catch(e){await sink?.abort?.().catch(()=>{});throw e;}
}

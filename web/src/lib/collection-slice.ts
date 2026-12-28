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

// Only network interruptions may resume. Preserve the authenticated frame
// sequence and partial frame buffer across requests. Never retry a sink error.
export async function readSelected(review:Review,index:number,signal:AbortSignal,progress:(n:number)=>void,sink:FileSink){
  const {start,end,size,sequence}=fileRange(review,index);
  const {receipt}=review;
  const decryptor=new StoreDecryptor(review.key,sequence);
  let at=start,written=0,attempts=0;
  try {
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
        if(response){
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
            for await(const bytes of decryptor.push(part.value)){
              signal.throwIfAborted();
              if(bytes.length!==Math.min(STORE_CHUNK_SIZE,size-written))throw new Error("Invalid chunk");
              await sink.write(bytes);
              written+=bytes.length;
              progress(written);
            }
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
        if(++attempts>3)throw new Error("Incomplete download");
        await new Promise(resolve=>setTimeout(resolve,250*attempts));
      }
    }
    for await(const _ of decryptor.end(size))throw new Error("Unexpected frame");
    signal.throwIfAborted();
    await sink.close();
  }catch(e){await sink.abort?.().catch(()=>{});throw e;}
}

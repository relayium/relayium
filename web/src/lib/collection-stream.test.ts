// @vitest-environment node
// Opt-in synthetic source and sink. Exercise real framing, authentication,
// retries and offsets beyond 32 bits without allocating a disk-sized fixture.
import {it,vi,expect} from "vitest";
import {cipherSizeFor,encryptFiles,generateStoreKey,STORE_CHUNK_SIZE} from "./store-crypto";
import {readSelected} from "./collection-slice";
import type {Review} from "./collection";

const gib=Number(process.env.RELAYIUM_STREAM_GIB);
it.skipIf(!gib)("streams a generated object with repeated interruptions",async()=>{
  if(![1,5,10,50,100].includes(gib))throw new Error("Unsupported size");
  const size=gib*2**30+7;
  const {key}=await generateStoreKey();
  const source={size,name:"synthetic",slice(start:number,end:number){
    return {async arrayBuffer(){
      return new Uint8Array(Math.min(size,end)-start).fill((start/STORE_CHUNK_SIZE)%251).buffer;
    }};
  }};
  const wire=cipherSizeFor([source]);
  const item={key,manifest:{files:[{name:source.name,size}]},receipt:{fileId:"1".repeat(32),wire}} as Review;
  const frames=encryptFiles([source],key);
  let sent=0,written=0,requests=0,closed=false;
  const checkpoints=[.01,.05,.1,.5,.9];
  const peak=()=>process.resourceUsage().maxRSS;
  const start=performance.now();
  vi.stubGlobal("fetch",async(_:string,opts:{headers:{Range:string}})=>{
    expect(opts.headers.Range).toEqual("bytes="+sent+"-"+(wire-1));
    requests++;
    const at=sent;
    const stop=wire*(checkpoints.shift()??1);
    const body=new ReadableStream<Uint8Array>({
      async pull(controller){
        if(sent>=stop){controller.close();return;}
        const frame=await frames.next();
        if(frame.done)throw new Error("Early end");
        sent+=frame.value.length;
        controller.enqueue(frame.value);
      }
    });
    return new Response(body,{status:206,headers:{
      "Content-Range":"bytes "+at+"-"+(wire-1)+"/"+wire,
      "Content-Length":String(wire-at)
    }});
  });
  try{
    await readSelected(item,0,new AbortController().signal,()=>{},{
      async write(chunk){
        const value=(written/STORE_CHUNK_SIZE)%251;
        if(chunk[0]!==value||chunk[chunk.length-1]!==value)throw new Error("Reordered frame");
        written+=chunk.length;
      },
      async close(){closed=true;}
    });
    expect([written,requests,closed]).toEqual([size,6,true]);
    console.log({gib,requests,ms:Math.round(performance.now()-start),maxRSSKiB:peak()});
  }finally{vi.unstubAllGlobals();}
},3600000);

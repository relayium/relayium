import {partStart} from "./live-parts";
import {chainHash,CHUNK_SIZE,type FileMeta} from "./transfer";
import type {PickedFile} from "./drag";
import {sanitizeNames} from "./filename";

const storageKey="relayium.live.receipt.1";
const lifetime=24*3600_000;
const hex=(b:Uint8Array)=>Array.from(b,n=>n.toString(16).padStart(2,"0")).join("");
const digest=async (text:string)=>hex(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(text))));
const start=(salt:string,files:FileMeta[])=>digest(JSON.stringify([salt,files.map(f=>[f.name,f.path??"",f.size])]));
const next=(prev:string,chain:Uint8Array)=>digest(prev+hex(chain));
let enabled=false;
export function enableReceipt(value:boolean){enabled=value;}

// A receipt is a comparison aid only. Neither the previous session's
// credentials nor the sender's local file handles survive a restart.
export function lastReceipt(){
  try{
    const value=JSON.parse(localStorage.getItem(storageKey)??"null");
    if(value?.expires>Date.now()&&typeof value.code==="string"&&parse(value.code.replace(/^P1-[1-9]\d{0,2}-/,"")))return value.code as string;
    localStorage.removeItem(storageKey);
  }catch{/* Storage disabled. */}
  return "";
}
export function forgetReceipt(){
  try{localStorage.removeItem(storageKey);}catch{/* unavailable */}
}
function parse(code:string){
  return /^R1-([1-9]\d{0,2})-([0-9a-f]{24})-([0-9a-f]{64})$/.exec(code.trim());
}
export function beginReceipt(files:FileMeta[]){
  if(!enabled||files.length<2)return;
  const salt=hex(crypto.getRandomValues(new Uint8Array(12)));
  let previous=start(salt,files);
  void previous.catch(()=>{});
  let written=0;
  let own="";
  return async(index:number,chain:Uint8Array)=>{
    if(!enabled||index!==written)return;
    try{
      const hash=await (previous=previous.then(prev=>next(prev,chain)));
      if(!enabled)return;
      if(++written===files.length){
        if(own&&lastReceipt()===own)forgetReceipt();
        return;
      }
      own=["R1",written,salt,hash].join("-");
      const offset=partStart(files[0].name);
      if(offset>0 && offset<1000)own="P1-"+offset+"-"+own;
      localStorage.setItem(storageKey,JSON.stringify({code:own,expires:Date.now()+lifetime}));
    }catch{/* Optional local receipts cannot stop a live transfer. */}
  };
}

// Re-read the selected originals. A changed prefix, wrong order or different
// folder layout must never silently skip an item. No network activity here.
export async function remainingFiles(code:string,picked:PickedFile[],signal:AbortSignal){
  const suffix=/^P1-([1-9]\d{0,2})-(R1-.*)$/.exec(code.trim());
  if(suffix){
    const offset=Number(suffix[1]);
    if(!picked[offset] || partStart(picked[offset].file.name)!==offset)throw Error("Different parts");
    picked=picked.slice(offset);
    code=suffix[2];
  }
  const parts=parse(code);
  if(!parts||Number(parts[1])>=picked.length||picked.length>1000)throw new Error("Invalid receipt");
  const count=Number(parts[1]);
  let hash=await start(parts[2],sanitizeNames(picked.map(({file,path})=>({name:file.name,size:file.size,path}))));
  for(const {file} of picked.slice(0,count)){
    let chain=new Uint8Array(32);
    for(let at=0;at<file.size;at+=CHUNK_SIZE){
      signal.throwIfAborted();
      const data=await file.slice(at,at+CHUNK_SIZE).arrayBuffer();
      if(data.byteLength!==Math.min(CHUNK_SIZE,file.size-at))throw new Error("Incomplete read");
      chain=await chainHash(chain,new Uint8Array(data));
    }
    hash=await next(hash,chain);
  }
  signal.throwIfAborted();
  if(hash!==parts[3])throw new Error("Different files");
  return picked.slice(count);
}

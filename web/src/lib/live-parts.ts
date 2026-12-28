import {safeDisplayName} from "./filename";
import {MAX_FILES} from "./manifest";
import type {FileSink} from "./filesink";
import type {PickedFile} from "./drag";

export const partSize = 16 * 1024 * 1024;
const pattern = /^(?:.+\.)?([a-f0-9]{64})\.(\d{4})\.(\d{4})\.relaypart$/;
export function partStart(name:string) {
  const match = pattern.exec(name);
  return match ? Number(match[2])-1 : -1;
}

// Bind every filename to the entire ordered source, including the unsent tail.
// Only one part needs to be in memory at a time.
async function fingerprint(parts:Blob[], signal:AbortSignal, sink?:FileSink) {
  const hashes = new Uint8Array(parts.length*32);
  for(const [index,part] of parts.entries()){
    signal.throwIfAborted();
    const bytes = await part.arrayBuffer();
    if(bytes.byteLength!==part.size) throw Error("Incomplete read");
    hashes.set(new Uint8Array(await crypto.subtle.digest("SHA-256",bytes)),index*32);
    signal.throwIfAborted();
    if(sink) await sink.write(new Uint8Array(bytes));
  }
  signal.throwIfAborted();
  return Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",hashes)),
    b=>b.toString(16).padStart(2,"0")).join("");
}
const number = (i:number)=>String(i).padStart(4,"0");
export async function splitFile(file:File,signal:AbortSignal):Promise<PickedFile[]> {
  const count = Math.ceil(file.size/partSize);
  if(count<2 || count>MAX_FILES) throw Error("Invalid part count");
  const slices = Array.from({length:count},(_,i)=>file.slice(i*partSize,(i+1)*partSize));
  const root = await fingerprint(slices,signal);
  signal.throwIfAborted();
  // Keep a readable hint for the recipient, with room for 1000 entries
  // in a 200 KiB manifest. Never derive the join destination from it.
  const hint=safeDisplayName(file.name).normalize("NFC").replace(/[\\/:*?"<>|]/g,"_").trim();
  const label=hint && new TextEncoder().encode(hint).length<=56 ? hint+"." : "";
  return slices.map((slice,i)=>({file:new File([slice],label+root+"."+number(i+1)+"."+number(count)+".relaypart")}));
}

export async function joinParts(files:File[],signal:AbortSignal,open:()=>Promise<FileSink>) {
  if(files.length<2 || files.length>MAX_FILES) throw Error("Invalid part count");
  const parts = files.slice().sort((a,b)=>partStart(a.name)-partStart(b.name));
  const root = pattern.exec(parts[0].name)?.[1];
  const prefix=parts[0].name.slice(0,-"0001.0002.relaypart".length);
  if(!root || parts.some((f,i)=>f.name!==prefix+number(i+1)+"."+number(parts.length)+".relaypart"
    || f.size<1 || f.size>partSize || (i<parts.length-1 && f.size!==partSize))) throw Error("Invalid parts");
  signal.throwIfAborted();
  const sink = await open();
  try {
    if(await fingerprint(parts,signal,sink)!==root) throw Error("Changed parts");
    signal.throwIfAborted();
    await sink.close();
  } catch(error) {
    await sink.abort?.().catch(()=>{});
    throw error;
  }
}

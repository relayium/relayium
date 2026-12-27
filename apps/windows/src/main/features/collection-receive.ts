import { createDecipheriv, createHash } from "node:crypto";
import { inboxRuntime } from "../inbox/runtime.js";
import { storedRuntime } from "../stored/runtime.js";
import type { StoredObjectMeta, StoredObjectSource } from "../stored/transport.js";
import type { StoredReceiveService } from "./stored-receive.js";

interface Entry { reference:string; link:string; fileId:string; sealed:string; plain:number; wire:number; files:number }
interface Address { id:string; copied:boolean; publicKey:string }
interface Page { owner:string; profile:{syncId:string}; entries:Entry[]; links:Address[]; next:string }
const id = /^[a-f0-9]{32}$/;
function decode(value:string, size?:number) {
  const bytes=Buffer.from(value,"base64url");
  if (bytes.toString("base64url")!==value || (size!==undefined && bytes.length!==size)) throw Error("Invalid key material");
  return bytes;
}

// No sync code or private key is used in a URL, persisted or returned over IPC.
export function openCollectionCopy(encoded:string, code:string, origin:string, owner:string, generation:string, address:Address) {
  const prefix=["relayium-collection-sync-v1",origin,owner];
  if (createHash("sha256").update(JSON.stringify([...prefix,code])).digest("hex")!==generation ||
      !id.test(address.id) || encoded.length>4096) throw Error("Unavailable copy");
  const ciphertext=decode(encoded);
  const key=decode(code,32);
  try {
    const aes=createDecipheriv("aes-256-gcm",key,ciphertext.subarray(0,12));
    aes.setAuthTag(ciphertext.subarray(-16));
    aes.setAAD(Buffer.from(JSON.stringify([...prefix,generation,address.id,address.publicKey])));
    const plain=Buffer.concat([aes.update(ciphertext.subarray(12,-16)),aes.final()]);
    try {
      const copy=JSON.parse(plain.toString("utf8")) as {id:string; privateKey:string};
      if (copy.id!==address.id) throw Error("Wrong address");
      return decode(copy.privateKey,32);
    } finally { plain.fill(0); }
  } finally { key.fill(0); }
}

export async function receiveCollection(opts:{
  service:StoredReceiveService; origin:string; bearer:string; document:number;
  reference:string; code:string; signal:AbortSignal; current:()=>boolean;
}):Promise<"saved"|"local"|"failed"> {
  const {origin,reference,code,signal}=opts;
  if (!/^[A-F0-9]{12}$/.test(reference) || !/^[\w-]{43}$/.test(code)) return "failed";
  const send=async (path:string,controller:AbortSignal=signal,body?:string)=>{
    if (!opts.current()) throw Error("Session changed");
    const response=await fetch(origin+"/api/collections"+path,{
      method:body?"PUT":"GET",redirect:"error",cache:"no-store",
      signal:AbortSignal.any([controller,signal,AbortSignal.timeout(path.endsWith("/blob")?3600000:20000)]),
      headers:{Authorization:"Bearer "+opts.bearer,...(body?{"Content-Type":"application/json"}:{})},
      ...(body?{body}:{}),
    });
    if (!response.ok || !opts.current()) throw Error("Unavailable");
    return response;
  };
  let cursor="", page:Page, entry:Entry|undefined, account="";
  for (let i=0; i<500; i++) {
    page=await (await send("?limit=100&cursor="+encodeURIComponent(cursor))).json() as Page;
    if (!id.test(page.owner) || (account && account!==page.owner)) return "failed";
    account=page.owner;
    entry=page.entries.find(e=>e.reference===reference);
    if (entry || !page.next) break;
    cursor=page.next;
  }
  if (!entry || !id.test(entry.fileId)) return "failed";
  const address=page!.links.find(a=>a.id===entry!.link && a.copied);
  const generation=page!.profile.syncId;
  if (!address || !id.test(address.id) || !/^[a-f0-9]{64}$/.test(generation)) return "failed";
  const records=await (await send("/sync?generation="+generation+"&link="+address.id)).json() as Record<string,string>;
  const secret=openCollectionCopy(records[address.id]??"",code,origin,account,generation,address);
  let key:Uint8Array;
  try { key=await (await inboxRuntime()).openSealedContentKey(decode(entry.sealed,80),secret); }
  finally { secret.fill(0); }
  const target=entry.fileId;
  const base="/files/"+target;
  const encoded=Buffer.from(key).toString("base64url");
  key.fill(0);
  const meta=await (await send(base+"/meta")).json() as StoredObjectMeta;
  const runtime=await storedRuntime();
  const manifest=await runtime.decryptManifest(await runtime.importKeyFromFragment(encoded),Buffer.from(meta.encManifest,"base64"));
  const {frameOverhead,storeChunkSize}=runtime.constants;
  const wire=manifest.files.reduce((n,f)=>n+f.size+Math.ceil(f.size/storeChunkSize)*frameOverhead,0);
  if (meta.size!==wire || entry.wire!==wire || manifest.files.length!==entry.files ||
      runtime.totalBytes(manifest)!==entry.plain || !opts.current() || signal.aborted) return "failed";
  const transport:StoredObjectSource={
    async meta(file) {
      if (file!==target) throw Error("Wrong object");
      return meta;
    },
    async blob(file,max,abort) {
      if (file!==target || max!==wire) throw Error("Wrong object");
      const r=await send(base+"/blob",abort);
      if (r.status!==200 || !r.body) throw Error("Missing body");
      const reader=r.body.getReader();
      return {
        async read() {
          const chunk=await reader.read();
          return chunk.done?null:chunk.value;
        },
        async close(){await reader.cancel().catch(()=>{});}
      };
    }
  };
  // The local parser consumes the key and inert id. Only this authenticated
  // source can supply the manifest/blob. The native chooser grants each save.
  const job=opts.service.start({authority:{document:opts.document},link:"relayium://d/"+target+"#k="+encoded},transport);
  if ("refusal" in job) return "failed";
  const cancel=()=>opts.service.cancel(job.jobId);
  signal.addEventListener("abort",cancel,{once:true});
  try {
    const result=await job.outcome;
    if (!result.ok || result.report.status!=="saved") return "failed";
    try {await send("/marks",signal,JSON.stringify({files:[target],status:"saved"}));return "saved";}
    catch {return "local";}
  } finally {signal.removeEventListener("abort",cancel);}
}

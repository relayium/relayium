import { createNativeSourceProvider } from "../io/native-source.js";
import { planStoredManifest } from "../stored/manifest.js";
import { compareCollection } from "./collection-check.js";
import { mkdir } from "node:fs/promises";
import { currentDataRoot } from "../storage.js";
import { captureAccount } from "../inbox/account.js";
import { InboxFiles } from "../inbox/files.js";
import { CipherPrefix } from "../inbox/cipher-prefix.js";
import { createDecipheriv, createHash } from "node:crypto";
import { inboxRuntime } from "../inbox/runtime.js";
import { storedRuntime } from "../stored/runtime.js";
import type { StoredObjectMeta, StoredObjectSource } from "../stored/transport.js";
import type { StoredReceiveService } from "./stored-receive.js";

interface Entry { fileExpires?:number; status?:string; reference:string; link:string; fileId:string; sealed:string; plain:number; wire:number; files:number }
interface Address { title?:string; id:string; copied:boolean; publicKey:string }
interface Page { overview?:{pending:number;soon:number}; version:number; owner:string; profile:{syncId:string}; entries:Entry[]; links:Address[]; next:string }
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

export function collectionSlot(origin:string,owner:string){
  if(!id.test(owner))throw Error("Missing owner");
  return "collect-"+createHash("sha256").update(JSON.stringify([origin,owner])).digest("hex");
}
export async function collectionRows(origin:string,bearer:string,cursor:string,signal:AbortSignal,
                                     versionOnly=false, filter:"all"|"pending"|"soon"="all"){
  if(cursor&&!/^\d{1,12}\.[a-f0-9]{32}$/.test(cursor))throw Error("Invalid cursor");
  const status = filter === "pending" ? "&status=pending" : filter === "soon" ? "&status=soon&order=expiry" : "";
  const query = versionOnly ? "limit=1&versionOnly=1" : "limit=20&cursor="+encodeURIComponent(cursor)+status;
  const res=await fetch(origin+"/api/collections?"+query,{
    headers:{Authorization:"Bearer "+bearer},redirect:"error",cache:"no-store",signal:AbortSignal.any([signal,AbortSignal.timeout(20000)])
  });
  if(!res.ok)throw Error("Unavailable");
  const page=await res.json() as Page;
  if(!id.test(page.owner)||page.entries.length>20)throw Error("Invalid collection page");
  const count = (n?:number) => n !== undefined && Number.isSafeInteger(n) && n >= 0 ? n : undefined;
  return {version:page.version,owner:page.owner,next:page.next,
    pending:count(page.overview?.pending),soon:count(page.overview?.soon),rows:page.entries.map(e=>{
    if(!/^[A-F0-9]{12}$/.test(e.reference)||!Number.isSafeInteger(e.files))throw Error("Invalid entry");
    return {reference:e.reference,files:e.files,expires:count(e.fileExpires),title:(page.links.find(a=>a.id===e.link)?.title??"").slice(0,160),saved:e.status==="saved"||e.status==="done"};
  })};
}

export async function receiveCollection(opts:{
  stored?:(key:string)=>Promise<string>; remember?:(key:string,code:string)=>Promise<void>;
  review?:(files:string[])=>void;
  compare?:()=>Promise<string|null>;
  service:StoredReceiveService; origin:string; bearer:string; document:number;
  reference:string; code:string; signal:AbortSignal; current:()=>boolean;
}):Promise<"saved"|"local"|"failed"|"insufficient-space"|"reviewed"|"match"|"mismatch"|"cancelled"|"compare-unavailable"> {
  const {origin,reference,signal}=opts;
  let code=opts.code;
  if (!/^[A-F0-9]{12}$/.test(reference) || (code!==""&&!/^[\w-]{43}$/.test(code))) return "failed";
  const send=async (path:string,controller:AbortSignal=signal,body?:string,range?:string)=>{
    if (!opts.current()) throw Error("Session changed");
    const response=await fetch(origin+"/api/collections"+path,{
      method:body?"PUT":"GET",redirect:"error",cache:"no-store",
      signal:AbortSignal.any([controller,signal,AbortSignal.timeout(path.endsWith("/blob")?3600000:20000)]),
      headers:{Authorization:"Bearer "+opts.bearer,...(range?{Range:range}:{}),...(body?{"Content-Type":"application/json"}:{})},
      ...(body?{body}:{}),
    });
    // Let the range reader invalidate a stale prefix on 416. Other server
    // failures (e.g. a temporary 503) should keep resumable data intact.
    if ((!response.ok && !(range && response.status === 416)) || !opts.current()) throw Error("Unavailable");
    return response;
  };
  let cursor="", page:Page, entry:Entry|undefined, account="";
  for (let i=0; i<500; i++) {
    page=await (await send("?reference="+reference+"&limit=100&cursor="+encodeURIComponent(cursor))).json() as Page;
    if (!id.test(page.owner) || (account && account!==page.owner)) return "failed";
    account=page.owner;
    const matches=page.entries.filter(e=>e.reference===reference);
    if(matches.length>1)return "failed";
    entry=matches[0];
    if (entry || !page.next) break;
    cursor=page.next;
  }
  if (!entry || !id.test(entry.fileId)) return "failed";
  const address=page!.links.find(a=>a.id===entry!.link && a.copied);
  const generation=page!.profile.syncId;
  if (!address || !id.test(address.id) || !/^[a-f0-9]{64}$/.test(generation)) return "failed";
  const slot=collectionSlot(origin,account);
  if(!code)code=await opts.stored?.(slot)??"";
  if(!/^[\w-]{43}$/.test(code)||!opts.current())return "failed";
  const records=await (await send("/sync?generation="+generation+"&link="+address.id)).json() as Record<string,string>;
  const secret=openCollectionCopy(records[address.id]??"",code,origin,account,generation,address);
  let key:Uint8Array;
  try { key=await (await inboxRuntime()).openSealedContentKey(decode(entry.sealed,80),secret); }
  finally { secret.fill(0); }
  const target=entry.fileId;
  const base="/files/"+target;
  const encoded=Buffer.from(key).toString("base64url");
  key.fill(0);
  const meta=await (await send(base+"/meta")).json() as StoredObjectMeta & {slices?:boolean};
  const runtime=await storedRuntime();
  const manifest=await runtime.decryptManifest(await runtime.importKeyFromFragment(encoded),Buffer.from(meta.encManifest,"base64"));
  const {frameOverhead,storeChunkSize}=runtime.constants;
  const wire=manifest.files.reduce((n,f)=>n+f.size+Math.ceil(f.size/storeChunkSize)*frameOverhead,0);
  if (meta.size!==wire || entry.wire!==wire || manifest.files.length!==entry.files ||
      runtime.totalBytes(manifest)!==entry.plain || !opts.current() || signal.aborted) return "failed";
  if(opts.remember)await opts.remember(slot,code);
  if(!opts.current()||signal.aborted)return "failed";
  if(opts.review){opts.review(manifest.files.map(f=>f.name));return "reviewed";}
  let prefix: CipherPrefix | undefined;
  const transport:StoredObjectSource={
    async meta(file) {
      if (file!==target) throw Error("Wrong object");
      return meta;
    },
    async blob(file,max,abort) {
      if (file!==target || max!==wire) throw Error("Wrong object");
      const resumable = meta.slices === true && !meta.burnAfterRead;
      const root = currentDataRoot();
      if (resumable && root.ok && wire > 1 << 20) {
        const context = captureAccount({
          accountID: slot, deviceID: "collection", epoch: opts.document,
          inboxRoot: root.path + "/collection-cache",
        });
        const files = new InboxFiles(context);
        try {
          await mkdir(context.directory, { recursive: true, mode: 0o700 });
          await CipherPrefix.prune(files, context.directory);
          const identity = JSON.stringify([slot, generation, target, meta.encManifest]);
          prefix = await CipherPrefix.open(files, context.directory, identity, wire);
        } catch { /* Cache availability cannot gate an authorized save. */ }
      }
      return collectionBody(wire, resumable,
        abort ? AbortSignal.any([abort, signal]) : signal, opts.current,
        range => send(base+"/blob",abort,undefined,range), prefix);
    }
  };
  if (opts.compare) {
    const planned = planStoredManifest(manifest, runtime.constants);
    if (!planned.ok) return "failed";
    if (meta.burnAfterRead || meta.slices !== true) return "compare-unavailable";
    const { plan } = planned;
    const root = await opts.compare();
    if (signal.aborted || !opts.current()) return "failed";
    if (!root) return "cancelled";
    const source = createNativeSourceProvider();
    if (!source) return "failed";
    const check = () => {
      signal.throwIfAborted();
      if (!opts.current()) throw Error("Changed collection session");
    };
    try {
      const decryptor = runtime.createDecryptor(await runtime.importKeyFromFragment(encoded));
      const body = await transport.blob(target, wire, signal);
      async function* plain() {
        try {
          for (;;) {
            check();
            const chunk = await body.read();
            if (!chunk) break;
            yield* decryptor.push(chunk);
          }
          yield* decryptor.end(plan.totalBytes);
        } finally { await body.close(); }
      }
      const matches = await compareCollection(root, plan, plain(), source, check);
      return matches ? "match" : "mismatch";
    } finally {
      await source.dispose();
      await prefix?.discard();
    }
  }
  // The local parser consumes the key and inert id. Only this authenticated
  // source can supply the manifest/blob. The native chooser grants each save.
  const job=opts.service.start({authority:{document:opts.document},link:"relayium://d/"+target+"#k="+encoded},transport);
  if ("refusal" in job) return "failed";
  const cancel=()=>opts.service.cancel(job.jobId);
  signal.addEventListener("abort",cancel,{once:true});
  try {
    const result=await job.outcome;
    if (!result.ok) return "failed";
    if (result.report.status === "saved" ||
        (result.report.status === "failed" && result.report.failure.code === "integrity")) {
      await prefix?.discard();
    }
    if (result.report.status === "failed" && result.report.failure.code === "insufficient-space") {
      return "insufficient-space";
    }
    if (result.report.status !== "saved") return "failed";
    try {await send("/marks",signal,JSON.stringify({files:[target],status:"saved"}));return "saved";}
    catch {return "local";}
  } finally {signal.removeEventListener("abort",cancel);}
}

// Keep one consumer and decryptor. Only interruptions while reading the
// body may resume. A write failure must never be mistaken for a short body.
export async function collectionBody(wire:number, slices:boolean, signal:AbortSignal,
  current:()=>boolean, request:(range?:string)=>Promise<Response>, prefix?: CipherPrefix) {
  let offset=0, retries=0, closed=false;
  const check=()=>{
    signal.throwIfAborted();
    if(closed || !current()) throw Error("Collection session ended");
  };
  async function open(){
    check();
    const r=await request(offset ? "bytes="+offset+"-"+(wire-1) : undefined);
    try {
      check();
      if (!r.body || r.status !== (offset ? 206 : 200) ||
          (r.headers.get("content-encoding") ?? "identity") !== "identity" ||
          (offset && (r.headers.get("content-range") !== "bytes "+offset+"-"+(wire-1)+"/"+wire ||
                      r.headers.get("content-length") !== String(wire-offset)))) {
        // An ignored or inconsistent continuation cannot follow bytes already
        // fed to the decryptor. The next attempt must start from byte zero.
        if (offset) await cache?.discard();
        throw Error("Invalid collection response");
      }
      return r.body.getReader();
    } catch(error) {
      await r.body?.cancel().catch(()=>{});
      throw error;
    }
  }
  // The original decryptor authenticates replayed bytes before publication.
  const cache = slices ? prefix : undefined;
  const blocks = cache?.replay();
  let reader: ReadableStreamDefaultReader<Uint8Array> | undefined;
  return {
    async read():Promise<Uint8Array|null> {
      for (;;) {
        check();
        if (!reader) {
          const block = await blocks?.next();
          check();
          if (block && !block.done) {
            offset += block.value.length;
            return block.value;
          }
          reader = await open();
        }
        const active=reader;
        let timedOut=false;
        const timer=setTimeout(()=>{ timedOut=true; void active.cancel().catch(()=>{}); },30000);
        let chunk;
        try { chunk=await active.read(); }
        catch(error) { if(offset===wire)throw error; }
        finally {clearTimeout(timer);}
        check();
        if(chunk && !chunk.done){
          if(chunk.value.length>wire-offset) throw Error("Oversized collection response");
          await cache?.append(chunk.value);
          check();
          offset+=chunk.value.length;
          return chunk.value;
        }
        if(offset===wire && chunk?.done && !timedOut) return null;
        if(offset===wire) throw Error("Missing end of collection response");
        if(!slices || !offset || ++retries>3) throw Error("Interrupted collection download");
        await active.cancel().catch(()=>{});
        await new Promise(resolve=>setTimeout(resolve,retries*250));
        reader=await open();
      }
    },
    async close(){
      closed=true;
      await reader?.cancel().catch(()=>{});
    }
  };
}

import { pickSaveTarget, SaveCancelledError, type FileMetaLite, type SaveTarget } from "./filesink";

// Process-local source identity, deliberately absent from wire data, records,
// filenames and URLs. A retry or replacement connection cannot inherit it.
const origins=new WeakMap<object,object>();
export function identifyOffer(offer:object,source:object){origins.set(offer,source);}
export function groupOffers(files:object,items:object[]){
  const origin=origins.get(items[0]);
  if(origin && items.every(item=>origins.get(item)===origin))identifyOffer(files,origin);
}
export function sameOfferSource(live:object,stored:object){
  return origins.has(live)&&origins.get(live)===origins.get(stored);
}

// One picker, two independent writers. Serialize path allocation only so a
// name cannot be claimed twice while the native existence probe is pending.
export async function mixedDestination(files:FileMetaLite[],current:()=>boolean,closed:(bytes:number)=>void):Promise<SaveTarget>{
  const target=await pickSaveTarget(files,{directoryOnly:true});
  if(!current()||target.delivery!=="localCommit"||target.bundled)throw new SaveCancelledError("Shared folder unavailable");
  let tail=Promise.resolve();
  return {...target,file:(name,size,path)=>{
    const op=tail.then(async()=>{
      const sink=await target.file(name,size,path);
      let counted=false;
      return {...sink,close:async()=>{
        await sink.close();
        if(!counted){counted=true;closed(size);}
      }};
    });
    tail=op.then(()=>{},()=>{});
    return op;
  }};
}

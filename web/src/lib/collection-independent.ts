import type { Review } from "./collection";
import type { Recovery } from "./collection-cache";
import { readSelected } from "./collection-slice";
import { storedSaveSpecs } from "./stored-download";
import { pickSaveTarget, type SaveTarget } from "./filesink";

// Only confirmed individual closes count. A shared archive or browser handoff
// cannot prove this. Never carry directory permissions across attempts.
export async function saveIndependently(item:Review, prior:readonly number[], signal:AbortSignal,
  update:(done:number[],failed:number[])=>void, recovery?:Recovery,
  pick:typeof pickSaveTarget=pickSaveTarget){
  if(!item.slices)throw new Error("Independent downloads unavailable");
  const specs=storedSaveSpecs(item.manifest);
  const saved=new Set(prior);
  if(prior.some(i=>!Number.isSafeInteger(i)||!specs[i]))throw new Error("Invalid selection");
  const pending=specs.filter((_,i)=>!saved.has(i));
  if(!pending.length)return;
  signal.throwIfAborted();
  const target:SaveTarget=await pick(pending,{directoryOnly:true,boundedCollection:true});
  if(target.delivery!=="localCommit"||target.bundled)throw new Error("Local destination required");
  const failed:number[]=[];
  for(const [i,f] of specs.entries()){
    if(saved.has(i))continue;
    signal.throwIfAborted();
    try{
      const sink=await target.file(f.name,f.size,f.path);
      await readSelected(item,i,signal,()=>{},sink,recovery);
      saved.add(i);
    }catch(e){
      signal.throwIfAborted();
      failed.push(i);
      // Stop on lost access, a disconnected volume, exhaustion or a shared
      // network failure. These affect the next file as well.
      if(e instanceof DOMException&&["NotFoundError","NotAllowedError","QuotaExceededError","AbortError","NotReadableError"].includes(e.name)
          || navigator.onLine===false || failed.length>=3&&failed.slice(-3)[0]===i-2){
        update([...saved],failed.slice());
        throw e;
      }
    }
    update([...saved],failed.slice());
  }
  await target.done?.();
}

export type SaveRetry = {ids:string[]; zip:boolean; single?:number};

// Saving a whole submission independently supersedes its earlier batch
// checkpoint. Other submissions in the failed batch still need their retry.
export function finishIndependentSave(id:string, partial:Map<string,number>, retry?:SaveRetry) {
  partial.delete(id);
  if (!retry) return;
  const ids = retry.ids.filter(key => key !== id);
  return ids.length ? {...retry, ids} : undefined;
}

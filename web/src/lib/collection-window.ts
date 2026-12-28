import {dashboard, inspect, manifests, type Dashboard, type Review, type Receipt} from "./collection";

export function compatibleWindow(a:Dashboard,b:Dashboard) {
  return a.owner===b.owner && a.version===b.version && a.total===b.total &&
    a.links.length===b.links.length && a.links.every((l,i)=>l.id===b.links[i].id &&
      l.controls?.changes===b.links[i].controls?.changes);
}

/** A single-page ETag only covers this query. Rebuild the loaded prefix
 * using keyset cursors, without trusting stale offsets across a new arrival. */
export async function loadWindow(owner:string, query:URLSearchParams, signal:AbortSignal, tag:string,
    previous?:Dashboard, all=false, progress?:(n:number,total:number)=>void) {
  for (let attempt=0;attempt<2;attempt++) {
    const q=new URLSearchParams(query);
    const result=await dashboard(attempt?"":tag,signal,q);
    if (!result) return;
    const d=result.data;
    if (d.owner!==owner) throw new Error("Account changed");
    if (previous && (!all||!previous.next) && compatibleWindow(d,previous) && previous.entries.length>d.entries.length &&
        d.entries.every((e,i)=>previous.entries[i]?.fileId===e.fileId)) {
      // Access counters and profile edits do not invalidate immutable
      // submissions or marks. Avoid rereading every cursor on those updates.
      d.entries=previous.entries;
      d.next=previous.next;
      return result;
    }
    // In the unfiltered newest-first view, equal growth in the monotonic
    // submission counter and row count proves that no old row disappeared.
    // All overlapping IDs, order and mark versions must also match.
    const added=(d.total??0)-(previous?.total??0);
    if(previous && added>0 && d.version!==undefined && previous.version!==undefined &&
        d.version-previous.version===added && d.entries.length>added &&
        !["link","status","from","until","cursor"].some(k=>q.has(k)) && q.get("order")==="recent" &&
        previous.entries.length>=d.entries.length && previous.next!==undefined &&
        (!all||!previous.next) && d.links.length===previous.links.length &&
        d.links.every((l,i)=>l.id===previous.links[i].id && l.controls?.changes===previous.links[i].controls?.changes) &&
        d.entries.slice(added).every((e,i)=>e.fileId===previous.entries[i].fileId) &&
        !d.entries.slice(0,added).some(e=>previous.entries.some(old=>old.fileId===e.fileId))){
      d.entries=[...d.entries.slice(0,added),...previous.entries];d.next=previous.next;
      return result;
    }
    const loaded=previous?.entries.length??0;
    const keep=all ? Infinity : loaded+(loaded ? Math.max(0,(d.total??0)-(previous?.total??0)) : 0);
    const seen=new Set(d.entries.map(e=>e.fileId));
    let changed=false;
    progress?.(seen.size,d.total??0);
    while (d.next && seen.size<keep) {
      q.set("cursor",d.next);
      q.set("limit",String(Math.min(100,keep-seen.size)));
      const page=await dashboard("",signal,q);
      if (!page || !compatibleWindow(d,page.data) || page.data.next===d.next) {changed=true;break;}
      for (const entry of page.data.entries) {
        if (seen.has(entry.fileId)) {changed=true;break;}
        seen.add(entry.fileId);
        d.entries.push(entry);
      }
      if (changed) break;
      d.next=page.data.next;
      progress?.(seen.size,d.total??0);
    }
    if (!changed) return result;
  }
  throw new Error("List changed during refresh");
}

export async function unlockLists(d:Dashboard, jobs:Receipt[], signal:AbortSignal,
    progress:(item:Review|undefined,entry:Receipt)=>void) {
  const links=new Map(d.links.map(link=>[link.id,link]));
  let next=0;
  async function worker() {
    while (next<jobs.length && !signal.aborted) {
      const offset=next;
      next+=d.slices?16:1;
      const chunk=jobs.slice(offset,next);
      const group=d.slices?await manifests(chunk.map(e=>e.fileId),signal).catch(()=>null):undefined;
      for(const entry of chunk){
      if(signal.aborted)return;
      const link=links.get(entry.link);
      const item=link && (!d.slices || group?.[entry.fileId]) ? await inspect(d.owner,link,entry,signal,group?.[entry.fileId]).catch(()=>undefined) : undefined;
      if (!signal.aborted) progress(item,entry);
      }
    }
  }
  await Promise.all(Array.from({length:Math.min(3,jobs.length)},worker));
}

export function possibleDuplicates(items:Review[]) {
  const prior=new Map<string,string>(), possible=new Set<string>();
  for (const {manifest,receipt} of items) {
    const spec=JSON.stringify(manifest.files.map(f=>JSON.stringify([f.name.normalize("NFC").toLowerCase(),f.size])).sort());
    const other=prior.get(spec);
    if (other) {possible.add(other);possible.add(receipt.fileId);}
    else prior.set(spec,receipt.fileId);
  }
  return possible;
}

export function scrollAnchor() {
  const row=Array.from(document.querySelectorAll<HTMLElement>(".collection .receipt"))
    .find(el=>el.getBoundingClientRect().bottom>0 && el.getBoundingClientRect().top<innerHeight);
  const top=row?.getBoundingClientRect().top;
  return () => {
    if (row?.isConnected && top!==undefined) window.scrollBy(0,row.getBoundingClientRect().top-top);
  };
}

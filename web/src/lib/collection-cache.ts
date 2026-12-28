// Only original encrypted wire bytes reach disk. No folder handle, filename,
// bearer credential or decryption key is needed to discard a partial download.
import type { Receipt } from "./collection";

export interface Recovery {
  owner:string;
  unavailable:()=>void;
}
export interface Blocks {
  offsets:Set<number>;
  read:(offset:number)=>Promise<Uint8Array|undefined>;
  write:(offset:number,data:Uint8Array)=>Promise<void>;
  clear:()=>Promise<void>;
  close:()=>void;
}

async function database(){
  const db=await new Promise<IDBDatabase>((resolve,reject)=>{
    const req=indexedDB.open("collection-download-v1",1);
    req.onupgradeneeded=()=>req.result.createObjectStore("blocks").createIndex("expiry","until");
    req.onsuccess=()=>resolve(req.result);
    req.onerror=()=>reject(req.error);
  });
  db.onversionchange=()=>db.close();
  return db;
}

function run<T>(db:IDBDatabase,mode:IDBTransactionMode,action:(store:IDBObjectStore)=>IDBRequest<T>){
  return new Promise<T>((resolve,reject)=>{
    const tx=db.transaction("blocks",mode);
    const request=action(tx.objectStore("blocks"));
    tx.oncomplete=()=>resolve(request.result);
    tx.onabort=()=>reject(tx.error);
  });
}
function prefix(path:IDBValidKey[]){
  return IDBKeyRange.bound(path,[...path,[]]);
}

export async function hasDownloads(owner:string){
  const db=await database();
  try{return (await run(db,"readonly",s=>s.count(prefix([owner]))))>0;}
  finally{db.close();}
}

export async function clearDownloads(owner:string,fileId?:string){
  const db=await database();
  try{await run(db,"readwrite",s=>s.delete(prefix(fileId?[owner,fileId]:[owner])));}
  finally{db.close();}
}

export async function expireDownloads(){
  const db=await database();
  try{
    await run(db,"readwrite",store=>{
      const req=store.index("expiry").openKeyCursor(IDBKeyRange.upperBound(Date.now()));
      req.onsuccess=()=>{
        const cursor=req.result;
        if(cursor){store.delete(cursor.primaryKey);cursor.continue();}
      };
      return req;
    });
  }finally{db.close();}
}

export async function openBlocks(recovery:Recovery,receipt:Pick<Receipt,"fileId"|"committed"|"wire"|"fileExpires">,index:number):Promise<Blocks>{
  const path=[recovery.owner,receipt.fileId,receipt.committed,receipt.wire,index];
  const until=Math.min(Date.now()+86400000,receipt.fileExpires*1000);
  if(!Number.isFinite(until)||until<=Date.now())throw new Error("Expired download");
  const db=await database();
  try{
    const keys=await run(db,"readonly",s=>s.getAllKeys(prefix(path)));
    // Quota estimates cover browser storage only. A separate destination
    // (including an external drive) can still fail during write or close.
    const quota=await navigator.storage?.estimate?.().catch(()=>undefined);
    const budget=quota?.quota===undefined?Infinity:
      Math.max(0,quota.quota-(quota.usage??0)-32*1024*1024);
    let added=0;
    let writable=true;
    const offsets=new Set(keys.map(k=>Number((k as IDBValidKey[])[path.length])));
    return {
      offsets,
      async read(at){
        const row=await run(db,"readonly",s=>s.get([...path,at]));
        if(row?.until>Date.now()&&row.data instanceof Uint8Array)return row.data;
      },
      async write(at,data){
        if(!writable||Date.now()>=until)return;
        if(!offsets.has(at))added+=data.length;
        if(added>budget){writable=false;recovery.unavailable();return;}
        try{await run(db,"readwrite",s=>s.put({data,until},[...path,at]));}
        catch{writable=false;recovery.unavailable();}
      },
      async clear(){await run(db,"readwrite",s=>s.delete(prefix(path)));},
      close(){db.close();}
    };
  }catch(e){db.close();throw e;}
}

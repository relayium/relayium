import type {Review, CollectionForm} from "./collection";
import {readSelected} from "./collection-slice";
import {privateCollectionItem} from "./collection-keys";

export interface CollectionTemplate{
  title:string; description:string; files:number; count:number; mb:number; hours:number; rules:CollectionForm;
}
export interface Memo{note:string;tag:string}
export const library=<T>(owner:string,key:string,value?:T|null)=>privateCollectionItem<T>(owner,key,value);
export function labelPart(text:string){
  const result=Array.from(text.normalize("NFC").replace(/[^\p{L}\p{N} _-]/gu,"_").trim()).slice(0,40).join("");
  return result&&!/^(aux|con|prn|nul|com\d|lpt\d)$/i.test(result)?result:"_";
}
export function archiveName(review:Review,original:string,index:number,mode:string,rename:boolean,title:string){
  const {receipt,manifest}=review;
  const d=new Date(receipt.committed*1000);
  const day=[d.getFullYear(),String(d.getMonth()+1).padStart(2,"0"),String(d.getDate()).padStart(2,"0")].join("-");
  const sender=labelPart(manifest.sender?.name||receipt.reference||receipt.fileId.slice(0,12));
  const group=mode==="date"?day:mode==="link"?labelPart(title):mode==="sender"?sender:"";
  const parts=original.split("/");
  if(rename){
    const name=parts.pop()!;
    parts.push(sender+"-"+day+"-"+String(index+1).padStart(3,"0")+(/\.[a-z0-9]{1,12}$/i.exec(name)?.[0]??""));
  }
  if(group)parts.unshift(group,receipt.reference||receipt.fileId);
  return parts.join("/");
}

const formats:Record<string,string>={jpg:"image/jpeg",jpeg:"image/jpeg",png:"image/png",webp:"image/webp",
  gif:"image/gif",pdf:"application/pdf",mp4:"video/mp4",webm:"video/webm",ogg:"audio/ogg",wav:"audio/wav",mp3:"audio/mpeg"};
export function previewType(item:Review,index:number){
  const f=item.manifest.files[index];
  if(!item.slices||!f?.size||f.size>16*1024*1024)return;
  const ext=f.name.split(".").pop()!.toLowerCase();
  return Object.hasOwn(formats,ext)?formats[ext]:undefined;
}
export async function previewFile(item:Review,index:number,signal:AbortSignal){
  const type=previewType(item,index);
  if(!type)throw new Error("Unsupported preview");
  const chunks:Uint8Array<ArrayBuffer>[]=[];
  await readSelected(item,index,signal,()=>{},{
    async write(b){chunks.push(b.slice());},async close(){}
  });
  signal.throwIfAborted();
  if(type==="application/pdf"&&new TextDecoder().decode(chunks[0].slice(0,5))!=="%PDF-")throw new Error("Invalid PDF");
  const blob=new Blob(chunks,{type});
  await rememberContent(item,index,await blob.arrayBuffer());
  signal.throwIfAborted();
  return {type,url:URL.createObjectURL(blob),name:item.manifest.files[index].name};
}

// Cache normalized strings for unlocked items only. Weak keys let account
// changes and expiry evict decrypted content with the original review.
const words=new WeakMap<Review,string>();
export function indexedText(item:Review){
  const cached=words.get(item);if(cached!==undefined)return cached;
  const {sender,files}=item.manifest;
  const value=[sender?.name,sender?.contact,sender?.note,...sender?.answers?.flat()??[],...files.map(f=>f.name)].join("\n").normalize("NFC").toLowerCase();
  words.set(item,value);
  return value;
}

// Only compare content after both objects have actually been read locally.
// The cache retains no file bytes or network-visible fingerprints.
const fingerprints=new WeakMap<Review,Map<number,string>>();
export async function rememberContent(item:Review,index:number,bytes:ArrayBuffer){
  const digest=new Uint8Array(await crypto.subtle.digest("SHA-256",bytes));
  const hashes=fingerprints.get(item)??new Map<number,string>();
  hashes.set(index,Array.from(digest).join("."));
  fingerprints.set(item,hashes);
}
export function matchIndex(items: Review[]) {
  const counts = new Map<string,number>();
  for (const item of items) {
    for (const key of new Set(fingerprints.get(item)?.values())) {
      counts.set(key,(counts.get(key) ?? 0)+1);
    }
  }
  return (item:Review,index:number) => {
    const key = fingerprints.get(item)?.get(index);
    return key !== undefined && (counts.get(key) ?? 0)>1;
  };
}

export function verifiedMatch(item:Review,index:number,items:Review[]){
  return matchIndex(items)(item,index);
}

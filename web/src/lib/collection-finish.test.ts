import { it,expect,vi,afterEach } from "vitest";
import { generateStoreKey,encryptFiles,STORE_CHUNK_SIZE } from "./store-crypto";
import { readSelected,fileRange,readSmallRun } from "./collection-slice";
import { accepts,checkedSender,type Review,type Dashboard } from "./collection";
import { library,archiveName,indexedText,previewType,verifiedMatch,rememberContent } from "./collection-library";
import { groupOffers,identifyOffer,sameOfferSource } from "./mixed-consent";
import { loadWindow } from "./collection-window";
import { reminders } from "./collection-reminders";
import {pickSaveTarget,SaveUnavailableError} from "./filesink";

afterEach(()=>vi.unstubAllGlobals());

async function fixture(){
  const {key}=await generateStoreKey();
  const content=new Uint8Array([11,22,33,44]);
  const input=[new File([new Uint8Array(STORE_CHUNK_SIZE+1)],"photo.png"),
    new File([],"blank.txt"),new File([content],"nested.txt"),new File([content],"tail.txt")];
  const pieces:Uint8Array[]=[];
  for await(const frame of encryptFiles(input,key))pieces.push(frame);
  const wire=pieces.reduce((n,a)=>n+a.length,0);
  const item={key,slices:true,manifest:{files:input.map(f=>({size:f.size,name:f.name}))},
    receipt:{fileId:"f".repeat(32),wire,committed:1234567890,reference:"B01234567890"}} as Review;
  const range=fileRange(item,2);
  const headers={"Content-Range":"bytes "+range.start+"-"+(range.end-1)+"/"+wire,"Content-Length":"24"};
  const slice=pieces[2].slice();
  const sink={write:vi.fn(),close:vi.fn(),abort:vi.fn(async()=>{})};
  const run=(i=2)=>readSelected(item,i,new AbortController().signal,vi.fn(),sink);
  return {item,content,range,headers,slice,sink,run};
}

it("receives only the selected authenticated frames and commits an empty file without fetching",async()=>{
  const {headers,range,slice,sink,content,run}=await fixture();
  const fetch=vi.fn(async()=>new Response(slice,{status:206,headers}));
  vi.stubGlobal("fetch",fetch);
  await run();
  expect(range.sequence).toBe(3);
  expect(fetch).toHaveBeenCalledWith(expect.stringMatching(/\/blob$/),expect.objectContaining({
    redirect:"error",credentials:"same-origin",headers:{Range:"bytes="+range.start+"-"+(range.end-1)}
  }));
  expect(sink.write).toHaveBeenCalledWith(content);
  await run(1);
  expect(fetch).toHaveBeenCalledTimes(1);
  expect(sink.close).toHaveBeenCalledTimes(2);
});
it("retries a stalled connection without reopening the local sink",async()=>{
  const {headers,slice,sink,run,content}=await fixture();
  const fetch=vi.fn().mockImplementationOnce((_:string, opts:RequestInit)=>new Promise((_,reject)=>{
    opts.signal!.addEventListener("abort",()=>reject(new Error("timed out")));
  })).mockResolvedValueOnce(new Response(slice,{status:206,headers}));
  vi.useFakeTimers();
  try {
    vi.stubGlobal("fetch",fetch);
    const task=run();
    await vi.advanceTimersByTimeAsync(30_251);
    await task;
    expect(fetch).toHaveBeenCalledTimes(2);
    expect(sink.write).toHaveBeenCalledWith(content);
    expect(sink.close).toHaveBeenCalledOnce();
  } finally { vi.useRealTimers(); }
});
it("recovers an interrupted frame with exact remaining offsets",async()=>{
  const {item,range,slice,sink,run,headers,content}=await fixture();
  const span="bytes "+(range.start+7)+"-"+(range.end-1)+"/"+item.receipt.wire;
  const fetch=vi.fn().mockResolvedValueOnce(new Response(slice.slice(0,7),{status:206,headers}))
    .mockResolvedValueOnce(new Response(slice.slice(7),{status:206,headers:{"Content-Length":"17","Content-Range":span}}));
  vi.stubGlobal("fetch",fetch);
  await run();
  expect(fetch.mock.calls[1][1].headers.Range).toBe("bytes="+(range.start+7)+"-"+(range.end-1));
  expect(sink.write).toHaveBeenCalledWith(content);
  expect(sink.close).toHaveBeenCalledOnce();
});
it.each(["whole","wrong-range","corrupt","wrong-length","overrun","write"])("does not commit an invalid range or failed sink (%s)",async failure=>{
  const {headers,slice,sink,run}=await fixture();
  if(failure==="corrupt")slice[6]^=1;
  if(failure==="wrong-length")headers["Content-Length"]="25";
  if(failure==="wrong-range")headers["Content-Range"]="bytes 0-23/24";
  if(failure==="write")sink.write.mockRejectedValue(new Error("disk full"));
  vi.stubGlobal("fetch",vi.fn(async()=>new Response(failure==="overrun"?new Uint8Array(25):slice,
    {headers,status:failure==="whole"?200:206})));
  await expect(run()).rejects.toThrow();
  expect(sink.close).not.toHaveBeenCalled();
  expect(sink.abort).toHaveBeenCalledOnce();
});
it("blocks a large automatic folder archive before attempting a transfer",async()=>{
  vi.stubGlobal("showDirectoryPicker",undefined);
  await expect(pickSaveTarget([{name:"x",size:129*1024*1024,path:"dir/x"}],{boundedCollection:true})).rejects.toBeInstanceOf(SaveUnavailableError);
});
it("binds only currently displayed items from the very same connection",()=>{
  const a={}, b={}, prompt={}, first={},second={};
  identifyOffer(first,a); identifyOffer(second,b);identifyOffer(prompt,a);
  const mixed={},one={};groupOffers(mixed,[first,second]);groupOffers(one,[first]);
  expect(sameOfferSource(prompt,mixed)).toBe(false);
  expect(sameOfferSource(prompt,one)).toBe(true);
  expect(sameOfferSource({...prompt},one)).toBe(false);
  expect(sameOfferSource({},{})).toBe(false);
});
it("recognizes duplicate content only after verification on both reviews",async()=>{
  const {item}=await fixture(), other={...item};
  await rememberContent(item,1,new Uint8Array([1]).buffer);
  expect(verifiedMatch(item,1,[item,other])).toBe(false);
  await rememberContent(other,2,new Uint8Array([2]).buffer);
  expect(verifiedMatch(item,1,[item,other])).toBe(false);
  await rememberContent(other,3,new Uint8Array([1]).buffer);
  expect(verifiedMatch(item,1,[item,other])).toBe(true);
});
it("groups without turning sender labels into directory traversal, keeps form answers local",async()=>{
  const {item}=await fixture();
  item.manifest.sender=checkedSender({name:"../",note:"",contact:"",answers:[["Student","Allison"]]});
  expect(archiveName(item,"dir/name.txt",1,"sender",true,"")).not.toContain("..");
  expect(indexedText(item)).toContain("allison");
  expect(accepts("pic.JPG",["jpg"])).toBe(true);
  expect(accepts("pic.jpg.exe",["jpg"])).toBe(false);
  expect(previewType(item,0)).toBe("image/png");
  expect(previewType(item,2)).toBeUndefined();
  expect(typeof library).toBe("function");
});
it("uses all-pages expiry and rolling failure counts",()=>{
  const d={owner:"o",entries:[],overview:{pending:2,soon:1},links:[{state:"open",controls:{recent:1,failures:100,lastDenial:100}}]} as unknown as Dashboard;
  expect(reminders(d,110,false)).toEqual(["Pending files expire within an hour."]);
  d.links[0].controls!.recent=3;
  expect(reminders(d,110,false).join(" ")).toContain("Repeated password failures");
});
it("prepends a new batch without requesting the loaded tail, but continues explicit full searches",async()=>{
  const rows=["a","b","c"].map(fileId=>({fileId}));
  const prior={owner:"o",version:3,entries:rows,total:3,links:[],next:"end"} as unknown as Dashboard;
  const next={...prior,version:4,total:4,entries:[{fileId:"new"},...rows.slice(0,1)]};
  const fetch=vi.fn(async()=>Response.json(next));vi.stubGlobal("fetch",fetch);
  const added=await loadWindow("o",new URLSearchParams("order=recent"),new AbortController().signal,"",prior);
  expect(added?.data.entries.map(e=>e.fileId)).toEqual(["new","a","b","c"]);
  expect(fetch).toHaveBeenCalledOnce();
});

it("opens a single range for a run with empty and nonempty files after a checkpoint",async()=>{
  const {item,slice,content}=await fixture();
  const from=fileRange(item,1).start,to=item.receipt.wire;
  const body=new Uint8Array(to-from);body.set(slice);
  const fetch=vi.fn(async()=>new Response(body,{status:206,headers:{
    "Content-Length":String(to-from),"Content-Range":"bytes "+from+"-"+(to-1)+"/"+to
  }}));
  vi.stubGlobal("fetch",fetch);
  const open=vi.fn(async()=>({write:vi.fn(),close:vi.fn()}));
  const record=vi.fn(),progress=vi.fn();
  await expect(readSmallRun(item,1,4,new AbortController().signal,open,progress,record)).rejects.toThrow();
  expect(open).toHaveBeenCalledTimes(2);
  expect(record).toHaveBeenCalledTimes(2);
  expect(progress).toHaveBeenCalledWith(content.length);
  expect(fetch).toHaveBeenCalledTimes(1);
});

it("retries a temporary server outage without exposing partial plaintext",async()=>{
  const {headers,slice,run,sink}=await fixture();
  const fetch=vi.fn().mockResolvedValueOnce(new Response(null,{status:503}))
    .mockResolvedValueOnce(new Response(slice,{status:206,headers}));
  vi.stubGlobal("fetch",fetch);
  await run();
  expect(fetch).toHaveBeenCalledTimes(2);
  expect(sink.write).toHaveBeenCalledOnce();
});

it("does not retry a revoked download",async()=>{
  const {run,sink}=await fixture();
  const fetch=vi.fn(async()=>new Response(null,{status:403}));
  vi.stubGlobal("fetch",fetch);
  await expect(run()).rejects.toThrow();
  expect(fetch).toHaveBeenCalledTimes(1);
  expect(sink.write).not.toHaveBeenCalled();
  expect(sink.abort).toHaveBeenCalledOnce();
});

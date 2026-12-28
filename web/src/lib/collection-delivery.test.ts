import {afterEach,expect,it,vi} from "vitest";
import {guestCheckpoint} from "./collection-keys";
import {guestOffer,canZip,type Dashboard,type Review} from "./collection";
import {loadWindow,possibleDuplicates} from "./collection-window";
import {reminders} from "./collection-reminders";

vi.mock("./collection-keys",()=>({guestCheckpoint:vi.fn(),tokenHash:async()=>"a".repeat(64)}));
afterEach(()=>{vi.unstubAllGlobals();vi.resetAllMocks();});
const file="relayium-"+"d".repeat(36);
function fixture(finishing=false) {
  vi.mocked(guestCheckpoint).mockResolvedValue({saved:{file,finishing,owner:"a".repeat(64),uploadId:"c".repeat(32),
    sent:finishing?24:4,size:24,plaintext:4,key:"z".repeat(43)},session:"e".repeat(64)});
  vi.stubGlobal("navigator",{locks:{request:(_name:string,_options:unknown,run:(lock:object)=>unknown)=>run({})}});
}
it.each([404,410,403,429,503,200])("checks stale recovery without dropping the checkpoint, status %i",async status=>{
  fixture();
  const request=vi.fn().mockResolvedValue(new Response(null,{status}));
  vi.stubGlobal("fetch",request);
  const offer=await guestOffer("local invitation");
  expect(!!offer?.expired).toBe([404,410].includes(status));
  expect(request).toHaveBeenCalledWith("/api/collect/uploads/"+"c".repeat(32),
    expect.objectContaining({credentials:"omit",cache:"no-store",method:"GET",redirect:"error"}));
  expect(vi.mocked(guestCheckpoint).mock.calls.every(c=>c.length===1)).toBe(true);
});
it("preserves a lost finalize response without probing a closed upload",async()=>{
  fixture(true);
  const fetch=vi.fn();
  vi.stubGlobal("fetch",fetch);
  expect((await guestOffer("local"))?.finishing).toBe(true);
  expect(fetch).not.toHaveBeenCalled();
});
it("keeps offline or locked uploads",async()=>{
  fixture();
  vi.stubGlobal("fetch",vi.fn().mockRejectedValue(new Error("offline")));
  expect((await guestOffer("local"))?.file).toBe(file);
  vi.stubGlobal("navigator",{locks:{request:()=>Promise.reject(Error("in use"))}});
  expect((await guestOffer("local"))?.expired).toBeUndefined();
});
it("restarts a changing cursor once and never merges snapshots",async()=>{
  const page=(version:number,fileId:string,next:string)=>new Response(JSON.stringify({
    owner:"a",entries:[{fileId}],links:[],version,total:2,next}));
  const fetch=vi.fn().mockResolvedValueOnce(page(1,"before","1")).mockResolvedValueOnce(page(2,"stale",""))
    .mockResolvedValueOnce(page(2,"first","2")).mockResolvedValueOnce(page(2,"second",""));
  vi.stubGlobal("fetch",fetch);
  const result=await loadWindow("a",new URLSearchParams("limit=20&status=read"),new AbortController().signal,"",undefined,true);
  expect(result?.data.entries.map(e=>e.fileId)).toEqual(["first","second"]);
  expect(fetch.mock.calls.every(c=>c[0].includes("status=read"))).toBe(true);
});
it("normalizes names for hints and bounds explicit archives",()=>{
  const review=(fileId:string,name:string,size:number)=>({manifest:{files:[{name,size}]},
    receipt:{fileId,plain:size,files:1}} as Review);
  const a=review("a","Á",2),b=review("b","a\u0301",2),c=review("c","Á",3);
  expect([...possibleDuplicates([a,b,c])].sort()).toEqual(["a","b"]);
  expect(canZip([a,review("d","other",128*1024*1024)])).toBe(false);
  expect(canZip([a,b])).toBe(true);
});
it("separates PIN deadlines by account and never includes a name or PIN",()=>{
  const cache=new Map<string,string>();
  vi.stubGlobal("localStorage",{setItem:(k:string,v:string)=>cache.set(k,v),getItem:(k:string)=>cache.get(k)});
  const d={owner:"first",links:[{fixed:true,state:"open",id:"link",pinUntil:130,title:"private"}],entries:[]} as unknown as Dashboard;
  expect(reminders(d,100,false)).toHaveLength(1);
  d.links[0].pinUntil=604930;
  expect(reminders({...d,owner:"second"},131,false)).toEqual([]);
  expect(reminders(d,131,false).join("")).toContain("rotated");
  expect([...cache.values()].join("")).not.toContain("private");
});

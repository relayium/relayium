import {createCipheriv, createHash} from "node:crypto";
import {expect,it,vi} from "vitest";
import {collectionBody,collectionRows,collectionSlot,openCollectionCopy} from "../../src/main/features/collection-receive.js";

it("opens the browser envelope only for its owner, origin, generation and address",()=>{
  const raw = Buffer.alloc(32,41), code=raw.toString("base64url");
  const prefix=["relayium-collection-sync-v1","https://example.test","demo"];
  const gen=createHash("sha256").update(JSON.stringify([...prefix,code])).digest("hex");
  const row={id:"a".repeat(32),publicKey:Buffer.alloc(32,8).toString("base64url"),copied:true};
  const iv=Buffer.alloc(12,7);
  const aes=createCipheriv("aes-256-gcm",raw,iv);
  aes.setAAD(Buffer.from(JSON.stringify([...prefix,gen,row.id,row.publicKey])));
  const fixture=Buffer.alloc(32,17);
  const text=JSON.stringify({id:row.id,privateKey:fixture.toString("base64url")});
  const encrypted=Buffer.concat([iv,aes.update(text),aes.final(),aes.getAuthTag()]).toString("base64url");
  const open=(host:string,user:string,address=row)=>openCollectionCopy(encrypted,code,host,user,gen,address);
  expect(open("https://example.test","demo")).toEqual(fixture);
  expect(()=>open("https://other.test","demo")).toThrow();
  expect(()=>open("https://example.test","other")).toThrow();
  expect(()=>open("https://example.test","demo",{...row,id:"c".repeat(32)})).toThrow();
  expect(()=>open("https://example.test","demo",{...row,publicKey:"other"})).toThrow();
});

it("lists only display fields, checks pagination and isolates the secure-store slot",async()=>{
  const owner="a".repeat(32), origin="https://example.test";
  const request=vi.fn(async()=>Response.json({owner,version:3,next:"",entries:[{link:"1",files:2,
    reference:"AABBCC112233",sealed:"private",status:"saved"}],links:[{id:"1",title:"Homework"}]}));
  vi.stubGlobal("fetch",request);
  try{
    const page=await collectionRows(origin,"fixture","",new AbortController().signal);
    expect(page.rows).toEqual([{reference:"AABBCC112233",title:"Homework",files:2,saved:true}]);
    expect(collectionSlot(origin,owner)).not.toBe(collectionSlot(origin,"b".repeat(32)));
    await expect(collectionRows(origin,"fixture","../bad",new AbortController().signal)).rejects.toThrow();
    expect(request).toHaveBeenCalledOnce();
  }finally{vi.unstubAllGlobals();}
});

it.each([206,200,416])("resumes a short collection stream only at the exact offset (%i)",async status=>{
  const requests:(string|undefined)[]=[];
  const body=await collectionBody(4,true,new AbortController().signal,()=>true,async range=>{
    requests.push(range);
    return range?new Response(new Uint8Array([3,4]),{status,headers:{
      "Content-Range":"bytes 2-3/4","Content-Length":"2"
    }}):new Response(new Uint8Array([1,2]));
  });
  expect(await body.read()).toEqual(new Uint8Array([1,2]));
  if(status===206){
    expect(await body.read()).toEqual(new Uint8Array([3,4]));
    expect(await body.read()).toBeNull();
  }else await expect(body.read()).rejects.toThrow();
  expect(requests).toEqual([undefined,"bytes=2-3"]);
  await body.close();
});

it("uses the collection overview for pending and expiring results", async () => {
  const page = {owner:"a".repeat(32), version:7, next:"", overview:{pending:3, soon:1}, day:{pending:88},
    links:[], entries:[{reference:"AABBCC112233", files:2, fileExpires:12345, status:"unread"}]};
  const request = vi.fn(async (_url:string) => Response.json(page));
  vi.stubGlobal("fetch", request);
  try {
    const signal = new AbortController().signal;
    const rows = await collectionRows("https://example.test", "fixture", "", signal, false, "soon");
    expect(request.mock.calls[0]?.[0]).toContain("status=soon&order=expiry");
    expect(rows).toMatchObject({pending:3, soon:1, rows:[{expires:12345, saved:false}]});
    await collectionRows("https://example.test", "fixture", "", signal, false, "pending");
    expect(request.mock.calls[1]?.[0]).toContain("status=pending");
  } finally { vi.unstubAllGlobals(); }
});

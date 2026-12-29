import {createCipheriv, createHash} from "node:crypto";
import {expect,it,vi} from "vitest";
import {inboxRuntime} from "../../src/main/inbox/runtime.js";
import {storedRuntime} from "../../src/main/stored/runtime.js";
import {StoredReceiveService} from "../../src/main/features/stored-receive.js";
import {generateStoreKey, encryptManifest} from "../../../../web/src/lib/store-crypto";
import {receiveCollection,collectionBody,collectionRows,collectionSlot,openCollectionCopy} from "../../src/main/features/collection-receive.js";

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

vi.mock("node:fs/promises", async (original) => ({
  ...await original<typeof import("node:fs/promises")>(),
  statfs: async () => ({ bavail: 0n, bsize: 4096n }),
}));

it("reports a full collection drive without fetching the body or marking it saved", async () => {
  const inbox = await inboxRuntime(() => import(new URL("../../dist/main/inbox-runtime.js", import.meta.url).href));
  const store = await storedRuntime(() => import(new URL("../../dist/main/stored-runtime.js", import.meta.url).href));
  const pair = await inbox.generateKeyPair();
  const file = await generateStoreKey();
  const publicKey = inbox.encodeKey(pair.publicKey);
  const sealed = await inbox.sealContentKey(file.raw, inbox.constants.keyAlgorithm, publicKey);
  const manifest = await encryptManifest(file.key, { files: [{ name: "a.txt", size: 1 }] });
  const wire = 1 + store.constants.frameOverhead;
  const origin = "https://example.test", owner = "a".repeat(32), link = "b".repeat(32);
  const reference = "AABBCC112233", fileId = "c".repeat(32);
  const raw = Buffer.alloc(32, 41), code = raw.toString("base64url");
  const prefix = ["relayium-collection-sync-v1", origin, owner];
  const syncId = createHash("sha256").update(JSON.stringify([...prefix, code])).digest("hex");
  const iv = Buffer.alloc(12, 7);
  const aes = createCipheriv("aes-256-gcm", raw, iv);
  aes.setAAD(Buffer.from(JSON.stringify([...prefix, syncId, link, publicKey])));
  const copy = JSON.stringify({ id: link, privateKey: Buffer.from(pair.privateKey).toString("base64url") });
  const encrypted = Buffer.concat([iv, aes.update(copy), aes.final(), aes.getAuthTag()]).toString("base64url");
  const request = vi.fn()
    .mockResolvedValueOnce(Response.json({
      owner, profile: { syncId }, links: [{ id: link, publicKey, copied: true }],
      entries: [{ reference, fileId, link, files: 1, plain: 1, wire, sealed }],
    }))
    .mockResolvedValueOnce(Response.json({ [link]: encrypted }))
    .mockResolvedValueOnce(Response.json({ size: wire, encManifest: Buffer.from(manifest).toString("base64") }));
  vi.stubGlobal("fetch", request);
  try {
    const service = new StoredReceiveService({
      pickDestination: async () => ({ rootPath: "fixture", authorityId: "test" }),
      destination: async () => { throw Error("unexpected helper"); },
    });
    expect(await receiveCollection({
      service, origin, bearer: "fixture", document: 1, reference, code,
      signal: new AbortController().signal, current: () => true,
    })).toBe("insufficient-space");
    expect(request).toHaveBeenCalledTimes(3);
  } finally {
    vi.unstubAllGlobals();
  }
});

it("reopens a collection from disk and requests only the uncached tail", async () => {
  const { mkdtemp, rm } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const { CipherPrefix } = await import("../../src/main/inbox/cipher-prefix.js");
  const { captureAccount } = await import("../../src/main/inbox/account.js");
  const { InboxFiles } = await import("../../src/main/inbox/files.js");
  const root = await mkdtemp(join(tmpdir(), "collection-restart-"));
  const context = captureAccount({ accountID: "fixture", deviceID: "test", epoch: 1, inboxRoot: root });
  const block = 1 << 20, size = block + 3;
  const open = (tag = "a") => CipherPrefix.open(new InboxFiles(context), context.directory, tag, size, 1 << 28);
  try {
    const signal = new AbortController().signal;
    const first = await collectionBody(size, true, signal, () => true,
      async () => new Response(new Uint8Array(block + 1).fill(9)), await open());
    await first.read();
    await first.close();
    expect((await (await open("b"))!.replay().next()).done).toBe(true);
    const request = vi.fn(async () => new Response(new Uint8Array([1,2,3]), { status: 206,
      headers: { "Content-Length": "3", "Content-Range": "bytes 1048576-1048578/1048579" } }));
    const second = await collectionBody(size, true, signal, () => true, request, await open());
    expect((await second.read())?.length).toBe(block);
    expect(request).not.toHaveBeenCalled();
    expect(await second.read()).toEqual(new Uint8Array([1,2,3]));
    expect(request).toHaveBeenCalledWith("bytes=1048576-1048578");
    expect(await second.read()).toBeNull();
    await second.close();
  } finally { await rm(root, { recursive: true, force: true }); }
});

it("drops a persisted prefix if the server ignores its range, without splicing in a full response", async () => {
  const { CipherPrefix } = await import("../../src/main/inbox/cipher-prefix.js");
  const discard = vi.fn(async () => {});
  const cache = {
    async *replay() { yield new Uint8Array([1, 2]); },
    discard, append: vi.fn(),
  } as unknown as InstanceType<typeof CipherPrefix>;
  const request = vi.fn(async () => new Response(new Uint8Array([1, 2, 3])));
  const body = await collectionBody(3, true, new AbortController().signal, () => true, request, cache);
  await body.read();
  await expect(body.read()).rejects.toThrow();
  expect(request).toHaveBeenCalledWith("bytes=2-2");
  expect(discard).toHaveBeenCalledOnce();
  await body.close();
});

it("never replays a cache on a one-shot collection", async () => {
  const { CipherPrefix } = await import("../../src/main/inbox/cipher-prefix.js");
  const cache = { replay: vi.fn(), append: vi.fn() } as unknown as InstanceType<typeof CipherPrefix>;
  const request = vi.fn(async () => new Response(new Uint8Array([4])));
  const body = await collectionBody(1, false, new AbortController().signal, () => true, request, cache);
  expect(await body.read()).toEqual(new Uint8Array([4]));
  expect(await body.read()).toBeNull();
  expect(cache.replay).not.toHaveBeenCalled();
  expect(cache.append).not.toHaveBeenCalled();
  expect(request).toHaveBeenCalledTimes(1);
  await body.close();
});

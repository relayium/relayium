import {createCipheriv, createHash} from "node:crypto";
import {expect,it} from "vitest";
import {openCollectionCopy} from "../../src/main/features/collection-receive.js";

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

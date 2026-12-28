// Real IndexedDB across document replacement. Only synthetic wire bytes.
import {readFileSync} from "node:fs";
import assert from "node:assert/strict";
import {createServer} from "vite";
import {launchBrowser,newTab} from "./harness.mjs";
const server=await createServer({configFile:false,appType:"custom",optimizeDeps:{noDiscovery:true},server:{host:"127.0.0.1",port:4198,strictPort:true}});
server.middlewares.use("/fixture",(_,res)=>{
  res.setHeader("Content-Type","text/html");
  res.end("<!doctype html><title>Prefix</title>");
});
let launched;
try {
  const crypto=await server.ssrLoadModule("/src/lib/store-crypto.ts");
  const {key,raw}=await crypto.generateStoreKey();
  const file=new File([new Uint8Array(2*1048576).fill(73)],"sample.bin");
  const encoded=await crypto.encryptManifest(key,{files:[{name:file.name,size:file.size}]});
  const frames=[];
  for await(const bytes of crypto.encryptFiles([file],key))frames.push(bytes);
  const wire=Buffer.concat(frames);
  const id="a".repeat(32);
  const requests=[];
  const until=Math.ceil(Date.now()/1000)+3600;
  server.middlewares.use("/d/"+id,(_,res)=>{
    res.setHeader("Content-Type","text/html");
    res.end(readFileSync("dist/d.html"));
  });
  server.middlewares.use("/assets",(req,res,next)=>{
    if(!/^\/[A-Za-z0-9_.-]+\.(js|css)$/.test(req.url))return next();
    res.setHeader("Content-Type",req.url.endsWith(".js")?"text/javascript":"text/css");
    res.end(readFileSync("dist/assets"+req.url));
  });
  server.middlewares.use("/api/files/"+id+"/meta",(_,res)=>{
    res.setHeader("X-Relayium-Resume","bytes");
    res.end(JSON.stringify({size:wire.length,encManifest:Buffer.from(encoded).toString("base64"),
      burnAfterRead:false,expiresAt:until}));
  });
  server.middlewares.use("/api/files/"+id+"/blob",(req,res)=>{
    requests.push(req.headers.range);
    if(!req.headers.range){
      res.writeHead(200,{"Accept-Ranges":"bytes","Content-Length":wire.length});
      res.write(wire.subarray(0,1500000));
    }else{
      const start=1048576;
      res.writeHead(206,{"Content-Range":"bytes "+start+"-"+(wire.length-1)+"/"+wire.length,
        "Content-Length":wire.length-start});
      res.end(wire.subarray(start));
    }
  });
  await server.listen();
  launched=await launchBrowser({debugPort:9488});
  const browser=launched.browser, url="http://127.0.0.1:4198/fixture";
  const expires=Math.ceil(Date.now()/1000)+3600;
  const setup=`
    const {DownloadPrefix}=await import("/src/lib/download-prefix.ts");
    const cache=await DownloadPrefix.open("test-id",3*1048576,${expires},()=>{throw Error("quota")});
  `;
  const first=await newTab(browser,url,"");
  assert.equal(await first.evaluate(`(async()=>{${setup}
    await cache.append(new Uint8Array(500000).fill(1));
    await cache.append(new Uint8Array(2500000).fill(2));
    cache.close();
    return cache.offset;
  })()`),2097152);
  await browser.send("Target.closeTarget",{targetId:first.targetId});
  const second=await newTab(browser,url,"");
  assert.deepEqual(await second.evaluate(`(async()=>{${setup}
    const result=[cache.offset];
    for await(const bytes of cache.replay())result.push(bytes[0],bytes[499999],bytes[500000]);
    await cache.clear();
    cache.close();
    return result;
  })()`),[2097152,1,1,2,2,2,2]);
  assert.equal(await second.evaluate(`(async()=>{${setup}cache.close();return cache.offset;})()`),0);
  const boot=`
    localStorage.setItem("relayium-lang","en");
    window.written=0;
    window.finished=false;
    window.showSaveFilePicker=async()=>({createWritable:async()=>({
      async write(b){if(b.some(x=>x!==73))throw Error("Wrong bytes");written+=b.length},
      async close(){finished=true},async abort(){}
    })});
  `;
  for(const restart of [false,true]){
    const tab=await newTab(browser,server.resolvedUrls.local[0]+"d/"+id+"#k="+crypto.encodeKey(raw),boot);
    await tab.waitFor('!!document.querySelector(".dl input[type=checkbox]")',"download opt-in");
    await tab.evaluate('document.querySelector(".dl input[type=checkbox]").click()');
    await tab.evaluate('document.querySelector(".dl .btn-primary").click()');
    await tab.waitFor(restart?"finished":"written>1250000","download checkpoint");
    if(restart)assert.equal(await tab.evaluate("written"),file.size);
    await browser.send("Target.closeTarget",{targetId:tab.targetId});
  }
  assert.deepEqual(requests,[undefined,"bytes=1048576-"]);
  console.log("PASS encrypted block persistence, replay and deletion across tabs");
}finally{await launched?.close();await server.close();}

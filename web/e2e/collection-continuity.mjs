// Fresh synthetic Plus account, two isolated profiles and a loopback-only server.
// Only sanitized outcomes are logged. The notification and disk sinks are fakes.
import { launchBrowser, newTab, SAVE_STUB, setWideViewport } from "./harness.mjs";
import assert from "node:assert/strict";

const base = process.env.COLLECTION_TEST_URL || "http://127.0.0.1:19193";
const token = process.env.COLLECTION_TEST_SESSION;
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(base) || !token) throw new Error("Local fixture required");
const boot = 'localStorage.setItem("relayium-lang","en");' + SAVE_STUB;
const login = (browser, value) => browser.send("Storage.setCookies", {cookies:[
  {name:"relayium_session",value,url:base,path:"/",httpOnly:true},
]});
const wait = (t, selector) => t.waitFor("!!document.querySelector(" + JSON.stringify(selector) + ")",selector,10000);
const click = async (t,label) => {
  const b = '[...document.querySelectorAll(".collection button")].find(b=>b.innerText.trim().startsWith('+ JSON.stringify(label)+')&&!b.disabled)';
  await t.waitFor('!!'+b,label,12000);
  await t.evaluate(b+'.click()');
};
const fill = async (t,selector,value) => {
  await wait(t,selector);
  try {
    await t.evaluate('(()=>{const x=document.querySelector('+JSON.stringify(selector)+');x.value='+JSON.stringify(value)+';x.dispatchEvent(new Event("input",{bubbles:true}))})()');
  } catch {throw new Error("Could not fill "+selector);}
};
const options = async t => {
  await wait(t,".collection-options");
  await t.evaluate('document.querySelector(".collection-options").open=true');
  await wait(t,".collection-options .box");
};
const shape = async t => {
  if (process.env.COLLECTION_TEST_SLOW !== "1") return;
  await t.send("Network.enable");
  await t.send("Network.emulateNetworkConditions", {
    offline:false,latency:180,downloadThroughput:6*1024*1024,uploadThroughput:3*1024*1024,
  });
};
const owner = await launchBrowser({debugPort:19065});
let guest;
try {
  guest = await launchBrowser({debugPort:19066});
  await login(owner.browser, token);
  const tab = await newTab(owner.browser,base+"/collect",boot);
  await options(tab);
  await fill(tab,".collection-options input","Studio");
  await fill(tab,".collection-options textarea","Welcome to the summer project");
  await click(tab,"Ocean");
  await click(tab,"Save appearance");
  await wait(tab,".collection-options [role=status]");
  await click(tab,"Key sync");
  await click(tab,"Generate sync code");
  const code = await tab.evaluate('document.querySelector(".sync-code").value');
  assert.equal(code.length,43);
  await tab.evaluate('document.querySelector(".collection-options input[type=checkbox]").click()');
  await click(tab,"Enable automatic sync");
  await tab.waitFor('document.body.innerText.includes("Synced addresses")',"connected",8000);
  // Emulate an older client creating a random permanent address. Preserve
  // coverage of existing PIN links and their key sync after the UI redesign.
  await tab.evaluate(`(() => {
    const original = window.fetch;
    window.fetch = function(url, init) {
      if (url === "/api/collections" && init?.method === "POST") {
        window.fetch = original;
        init = {...init,body:JSON.stringify({...JSON.parse(init.body),fixed:true,weekly:true})};
      }
      return original.call(window,url,init);
    };
  })()`);
  await click(tab,"Create password-free link");
  await fill(tab,".collection form input:not([type])","Legacy address");
  await wait(tab,".create-link .create-submit");
  await tab.evaluate('document.querySelector(".create-link .create-submit").click()');
  await wait(tab,".link-history summary");
  assert.ok(await tab.evaluate('!document.querySelector(".link-history").open && !document.querySelector(".random-area article,.random-area .list-toggle") && document.querySelector(".link-capacity").innerText.includes("0/")'));
  await tab.evaluate('document.querySelector(".link-history summary").click()');
  await wait(tab,".previous-links article input[readonly]");
  await tab.waitFor('document.querySelector(".collection-options strong")?.innerText.includes("1/1")',"sync upload",8000);
  await click(tab,"Show PIN");
  const url = await tab.evaluate('document.querySelector("article input[readonly]").value');
  const pin = await tab.evaluate('document.querySelector(".collection code").textContent.slice(-6)');
  await click(tab,"Alerts");
  await tab.evaluate(`(() => {
    window.notices=[];
    window.Notification=class { static permission="granted";static async requestPermission(){return "granted"} constructor(t,o){window.notices.push(o.body)} };
    Object.defineProperty(navigator,"serviceWorker",{value:undefined});
  })()`);
  await click(tab,"Enable browser alerts");
  await tab.waitFor('document.body.innerText.includes("Turn off browser alerts")',"alerts",5000);
  const size = 64*1024*1024;
  const first = await newTab(guest.browser,url,boot);
  await setWideViewport(first,390,830);
  await fill(first,'input[type=password]',pin);
  // Completing a valid six-digit PIN opens the guest form automatically.
  await wait(first,".collection-brand");
  assert.equal(await first.evaluate('document.querySelector(".collection-brand").dataset.theme'),"ocean");
  assert.equal(await first.evaluate('document.querySelector(".collection-brand strong").innerText'),"Studio");
  await first.evaluate(`(() => {
    const real = window.fetch.bind(window);
    window.fetch = async (url, init) => {
      const r = await real(url,init);
      if (init?.method==="PATCH" && r.ok) {
        window.firstSent=init.body.size ?? init.body.length;
        window.patched=true;
        await new Promise(()=>{});
      }
      return r;
    };
    const batch=new DataTransfer();
    batch.items.add(new File([new Uint8Array(64*1024*1024).fill(93)],"sample.bin"));
    const input=document.querySelector(".collection input[type=file]");
    input.files=batch.files;
    input.dispatchEvent(new Event("change",{bubbles:true}));
  })()`);
  await wait(first,".resume-choice");
  await first.evaluate('document.querySelector(".resume-choice").click()');
  await shape(first);
  const started = Date.now();
  await click(first,"Encrypt and submit");
  await first.waitFor("!!window.patched","first confirmed chunk",30000);
  const firstSent=await first.evaluate("window.firstSent");
  await guest.browser.send("Target.closeTarget",{targetId:first.targetId});
  console.log("Closed guest tab after first successful PATCH", firstSent);
  const resumed = await newTab(guest.browser,url,boot + `
    window.starts=0;window.offset=-1;
    const originalFetch=window.fetch.bind(window);
    window.fetch=async (u,i)=>{
      if(u==="/api/collect/uploads")window.starts++;
      if(i?.method==="PATCH"&&window.offset===-1)window.offset=Number(new Headers(i.headers).get("Content-Range").match(/bytes (\\d+)/)[1]);
      return originalFetch(u,i);
    };
  `);
  await wait(resumed,".resume");
  await shape(resumed);
  await resumed.evaluate(`(() => {
    const fetch=window.fetch;
    window.dropOnce=true;
    window.fetch = async (url,init) => {
      const response=await fetch(url,init);
      if(window.dropOnce && init?.method==="PATCH" && response.ok) {
        window.dropOnce=false;
        throw new TypeError("Lost acknowledgement during resume");
      }
      return response;
    };
  })()`);
  await tab.evaluate('Object.defineProperty(document,"visibilityState",{value:"hidden",configurable:true});Object.defineProperty(document,"hidden",{value:true,configurable:true});document.dispatchEvent(new Event("visibilitychange"))');
  await click(resumed,"Resume upload");
  await resumed.waitFor('document.body.innerText.includes("Files submitted")',"resume complete",100000);
  assert.equal(await resumed.evaluate("window.starts"),0);
  assert.equal(await resumed.evaluate("window.dropOnce"),false);
  console.log("Upload incl. close, restart and one further lost response (ms)",Date.now()-started);
  const offset = await resumed.evaluate("window.offset");
  assert.ok(offset>0&&offset<size);
  if(firstSent)assert.equal(offset,firstSent);
  console.log("64 MiB, original session, confirmed resume offset",offset);
  await tab.waitFor("window.notices.length===1","one private notification",8000);
  assert.deepEqual(await tab.evaluate("window.notices"),["You have new file submissions."]);
  await tab.evaluate('delete document.hidden;delete document.visibilityState;document.dispatchEvent(new Event("visibilitychange"))');
  await click(tab,"History");
  await wait(tab,".collection-options li");
  assert.ok(await tab.evaluate('document.querySelector(".collection-options li").innerText.includes("1 batch")'));
  const nextSession = process.env.COLLECTION_TEST_NEW_SESSION;
  assert.ok(nextSession && nextSession !== token, "Expected a separate login for the second browser");
  await login(guest.browser, nextSession);
  let connected=await newTab(guest.browser,base+"/collect",boot);
  await wait(connected,".link-history summary");
  await connected.evaluate('document.querySelector(".link-history summary").click()');
  await wait(connected,".previous-links .missing-keys");
  await options(connected);
  await click(connected,"Key sync");
  await fill(connected,".sync-code","A".repeat(43));
  await click(connected,"Connect this browser");
  await wait(connected,".collection-options [role=alert]");
  assert.equal(await connected.evaluate('!!document.querySelector("article input[readonly]")'),false);
  await connected.evaluate(`(()=>{
    window.copySizes=[];
    const real=window.fetch;
    window.fetch=async(u,i)=>{
      const r=await real(u,i);
      if(String(u).startsWith("/api/collections/sync?")) {
        window.copySizes.push([new URL(u,location.origin).searchParams.getAll("link").length,Object.keys(await r.clone().json()).length]);
      }
      return r;
    };
  })()`);
  await fill(connected,".sync-code",code);
  await click(connected,"Connect this browser");
  await wait(connected,"article input[readonly]");
  await click(connected,"Review files");
  await wait(connected,".receipt bdi");
  await shape(connected);
  if(process.env.COLLECTION_RECOVERY){
    const cut=Number(process.env.COLLECTION_RECOVERY);
    assert.ok([10,50,90].includes(cut));
    const sizes=await connected.evaluate("window.copySizes");
    await connected.evaluate(`(()=>{
      const pick=window.showSaveFilePicker;
      window.showSaveFilePicker=async opts=>{
        const handle=await pick(opts),create=handle.createWritable;
        handle.createWritable=async()=>{
          const sink=await create(),write=sink.write;
          sink.write=async chunk=>{
            await write(chunk);
            if(window.__e2e.bytes>=${Math.floor(size*cut/100)})await new Promise(()=>{});
          };
          return sink;
        };
        return handle;
      };
      document.querySelector(".recover-download").click();
    })()`);
    await click(connected,"Save files");
    await connected.waitFor("window.__e2e.bytes>="+Math.floor(size*cut/100),"partial encrypted blocks",40000);
    await guest.browser.send("Target.closeTarget",{targetId:connected.targetId});
    connected=await newTab(guest.browser,base+"/collect",boot);
    await options(connected);
    await click(connected,"Review files");
    await wait(connected,".receipt bdi");
    await connected.waitFor('document.body.innerText.includes("Unfinished downloads on this browser")',"rediscovered cache",5000);
    const block=8*(192*1024+20);
    const count=await connected.evaluate(`(async()=>{
      const db=await new Promise(resolve=>{
        const req=indexedDB.open("collection-download-v1");
        req.onsuccess=()=>resolve(req.result);
      });
      const tx=db.transaction("blocks","readwrite");
      const store=tx.objectStore("blocks");
      const keys=await new Promise(resolve=>{
        const req=store.getAllKeys();
        req.onsuccess=()=>{
          const key=req.result[1],get=store.get(key);
          get.onsuccess=()=>{
            const row=get.result;
            row.data[row.data.length-1]^=1;
            store.put(row,key);
          };
          resolve(req.result);
        };
      });
      await new Promise(resolve=>tx.oncomplete=resolve);
      db.close();
      return keys.length;
    })()`);
    assert.equal(count,Math.ceil(size*cut/100/(8*192*1024)));
    await connected.evaluate(`(()=>{
      window.copySizes=${JSON.stringify(sizes)};
      window.ranges=[];
      window.refuse=true;
      const real=window.fetch;
      window.fetch=async(u,i)=>{
        if(window.refuse&&String(u).endsWith("/meta"))return new Response(null,{status:403});
        if(String(u).endsWith("/blob"))window.ranges.push(i.headers.Range);
        const r=await real(u,i);
        if(String(u).startsWith("/api/collections/sync?"))
          window.copySizes.push([new URL(u,location.origin).searchParams.getAll("link").length,Object.keys(await r.clone().json()).length]);
        return r;
      };
      document.querySelector(".recover-download").click();
    })()`);
    await click(connected,"Save files");
    await connected.waitFor('document.body.innerText.includes("Retry unfinished downloads")',"refused cached data",8000);
    assert.deepEqual(await connected.evaluate("[window.__e2e.bytes,window.__e2e.closed,window.ranges.length]"),[0,false,0]);
    await connected.evaluate("window.refuse=false");
    await click(connected,"Retry unfinished downloads");
    await connected.waitFor("window.__e2e.closed","repair and resume",40000);
    assert.deepEqual(await connected.evaluate("window.ranges"),[
      "bytes="+block+"-"+(2*block-1),"bytes="+count*block+"-"+(size+Math.ceil(size/(192*1024))*20-1)
    ]);
    console.log("Interrupted at",cut,"percent, repaired one block, reused",count-1);
  }
  const downloadStart = Date.now();
  if(!process.env.COLLECTION_RECOVERY)await click(connected,"Save files");
  await connected.waitFor("window.__e2e.closed","restored download",40000);
  if(!process.env.COLLECTION_RECOVERY)console.log("Download (ms)",Date.now()-downloadStart);
  else await connected.waitFor(`(async()=>{
    const db=await new Promise(resolve=>{
      const req=indexedDB.open("collection-download-v1");
      req.onsuccess=()=>resolve(req.result);
    });
    const req=db.transaction("blocks").objectStore("blocks").count();
    db.close();
    return new Promise(resolve=>req.onsuccess=()=>resolve(req.result===0));
  })()`,"completed cache removed",5000);
  assert.equal(await connected.evaluate("window.__e2e.bytes"),size);
  assert.equal(await connected.evaluate("window.__e2e.chunks.every(c=>c.every(b=>b===93))"),true);
  await click(tab,"Create password-free link");
  await fill(tab,".collection form input:not([type])","Second");
  await tab.evaluate('document.querySelector(".create-link .create-submit").click()');
  await tab.waitFor('document.querySelectorAll("article input[readonly]").length===2',"created second link",8000);
  await tab.waitFor('(async()=> (await (await fetch("/api/collections")).json()).profile.copies === 2)()',"second copy",8000);
  await click(connected,"Refresh");
  await connected.waitFor('document.querySelectorAll("article input[readonly]").length===2',"auto-import",8000);
  assert.equal(await connected.evaluate("window.__e2e.bytes"),size);
  assert.deepEqual(await connected.evaluate("window.copySizes"),[[1,1],[1,1]]);
  console.log("Incremental sync fetched only the missing address each time");
  if(process.env.COLLECTION_RECOVERY)await click(connected,"Key sync");
  await click(connected,"Disable and delete synced copies");
  await wait(connected,".modal .btn-primary");
  await connected.evaluate('document.querySelector(".modal .btn-primary").click()');
  await connected.waitFor('document.body.innerText.includes("Generate sync code")',"disabled",8000);
  assert.equal(await connected.evaluate('document.querySelectorAll("article input[readonly]").length'),2);
  const nextUrl = await tab.evaluate('document.querySelectorAll("article input[readonly]")[1].value');
  const last = await newTab(guest.browser,nextUrl,boot);
  await wait(last,".collection input[type=file]");
  await last.evaluate(`(() => {
    const real = window.fetch.bind(window);
    window.fetch = async (url,init) => {
      const r = await real(url,init);
      if (typeof url === "string" && url.endsWith("/finalize") && r.ok) {
        window.accepted=true;
        await new Promise(()=>{});
      }
      return r;
    };
    const dt=new DataTransfer();
    dt.items.add(new File(["example"],"second.txt"));
    const input=document.querySelector(".collection input[type=file]");
    input.files=dt.files;
    input.dispatchEvent(new Event("change",{bubbles:true}));
  })()`);
  await wait(last,".resume-choice");
  await last.evaluate('document.querySelector(".resume-choice").click()');
  await click(last,"Encrypt and submit");
  await last.waitFor("!!window.accepted","committed before close",10000);
  await guest.browser.send("Target.closeTarget",{targetId:last.targetId});
  const lastRetry = await newTab(guest.browser,nextUrl,boot);
  await click(lastRetry,"Check previous result");
  await lastRetry.waitFor('document.body.innerText.includes("Files submitted")',"confirmed previous upload",10000);
  const totals = await tab.evaluate(`(async()=>{
    const d=await (await fetch("/api/collections")).json();
    const days=await (await fetch("/api/collections/history")).json();
    return [d.entries.length,d.profile.copies,days.reduce((n,d)=>n+d.batches,0)];
  })()`);
  assert.deepEqual(totals,[2,0,2]);
  assert.equal(await lastRetry.evaluate(`(async()=>{
    const dir=await navigator.storage.getDirectory();
    for await (const name of dir.keys()) if (name.startsWith("relayium.collect.")) return false;
    return true;
  })()`),true);
  console.log("Closing after commit recovered exactly one additional batch. No private spool or remote key copies left.");
  for (const t of [tab,connected,resumed,lastRetry]) assert.deepEqual(t.errors,[]);
  console.log("Personalization, history, background alert, sync rejection, second address sync, full byte check, disable passed");
} finally {
  await guest?.close();
  await owner.close();
}

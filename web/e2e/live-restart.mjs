// Paired browser documents, real RTC and authenticated frames, simulated drive.
import assert from "node:assert/strict";
import {fileURLToPath} from "node:url";
import { launchBrowser, newTab, startPreview, VERIFY_ON } from "./harness.mjs";
import { apiFixtureScript } from "./a11y-fixtures.mjs";
import { CODE_ROOM_ROUTES, codeRoomSignalingScript } from "./code-room-fixture.mjs";
import {createServer} from "node:net";

const large=process.argv.includes("--large");
const cwd=fileURLToPath(new URL("../",import.meta.url));
for(const port of [9487,4197])await new Promise((resolve,reject)=>{
  const server=createServer().once("error",reject);
  server.listen(port,"127.0.0.1",()=>server.close(resolve));
});
const preview=await startPreview({port:4197,cwd});
let launched;
try{
  launched=await launchBrowser({debugPort:9487});
  const browser=launched.browser;
  const common=VERIFY_ON+apiFixtureScript(CODE_ROOM_ROUTES)+`
    localStorage.setItem("relayium-lang","en");
    window.saved=[];
    const handle=name=>({createWritable:async()=>({
      write:async bytes=>saved.push([name,${large?"bytes.length":"new TextDecoder().decode(bytes)"}]),
      close:async()=>{},abort:async()=>{}
    })});
    window.showSaveFilePicker=async o=>handle(o.suggestedName);
    window.showDirectoryPicker=async()=>({async getFileHandle(name,opts){
      if(!opts.create||name==="b.txt"||name.endsWith(".0002.0002.relaypart"))throw new DOMException("Drive gone","NotFoundError");
      return handle(name);
    }});
  `;
  const room=preview.base+"/cross-network#c=927461";
  const pick=selector=>`(()=>{
    const dt=new DataTransfer();
    for(const name of ["a.txt","b.txt"])dt.items.add(new File([name],name));
    const input=document.querySelector('${selector}');
    input.files=dt.files;input.dispatchEvent(new Event("change",{bubbles:true}));
  })()`;
  const panel='[...document.querySelectorAll("details")].find(d=>d.querySelector("input[placeholder]")&&d.innerText.includes("Continue a batch"))';
  const button=label=>'[...document.querySelectorAll("button")].find(b=>b.textContent.includes('+JSON.stringify(label)+'))';
  for(const restart of [false,true]){
    const a=await newTab(browser,room,common+codeRoomSignalingScript({selfId:"aaaa1111",name:"A"}));
    const b=await newTab(browser,room,common+codeRoomSignalingScript({selfId:"bbbb2222",name:"B"}));
    await a.waitFor("!!document.querySelector('.open-workspace')","peer");
    await a.evaluate("document.querySelector('.open-workspace').click()");
    for(const t of [a,b]){
      await t.waitFor("!!document.querySelector('.workspace-head .sas code')","link");
      await t.evaluate("if(document.querySelector('.msgpanel .req'))document.querySelector('.msgpanel .act button.btn-primary').click()");
      await t.waitFor("!!document.querySelector('.msgpanel textarea')","message consent");
      await t.waitFor("!!("+panel+")","recovery panel");
      await t.evaluate("("+panel+").open=true");
    }
    const sas=await Promise.all([a,b].map(t=>t.evaluate("document.querySelector('.workspace-head .sas code').textContent")));
    assert.equal(sas[0],sas[1]);
    if(large){
      if(!restart)await b.evaluate("("+panel+").querySelector('input[type=checkbox]').click()");
      else{
        await b.evaluate(button("Show last receipt")+".click()");
        const receipt=await b.evaluate("("+panel+").querySelector('input[readonly]').value");
        assert.ok(receipt.startsWith("R1-1-"));
        await a.evaluate("(()=>{const el=("+panel+").querySelector('input[placeholder]');el.value="+JSON.stringify(receipt)+";el.dispatchEvent(new Event('input',{bubbles:true}));})()");
      }
      await a.evaluate(`(()=>{
        const dt=new DataTransfer();
        dt.items.add(new File([new Uint8Array(16*1024*1024),"end"],"sample.bin"));
        const input=document.querySelector('input[aria-label="Split to send"]');
        input.files=dt.files;input.dispatchEvent(new Event("change",{bubbles:true}));
      })()`);
      await a.waitFor("!!"+button("Send parts"),"verified parts");
      await a.evaluate(button("Send parts")+".click()");
    }else if(!restart){
      await b.evaluate("("+panel+").querySelector('input[type=checkbox]').click()");
      await a.evaluate(pick(".msgpanel .attach-file"));
    }else{
      await b.evaluate(button("Show last receipt")+".click()");
      const receipt=await b.evaluate("("+panel+").querySelector('input[readonly]').value");
      assert.ok(receipt.startsWith("R1-1-"));
      await a.evaluate("(()=>{const el=("+panel+").querySelector('input[placeholder]');el.value="+JSON.stringify(receipt)+";el.dispatchEvent(new Event('input',{bubbles:true}));})()");
      await a.evaluate(pick("details.ui-callout input[type=file]:not([webkitdirectory])"));
      await a.waitFor("!!"+button("Send remaining files"),"verified original selection");
      await a.evaluate(button("Send remaining files")+".click()");
    }
    await b.waitFor("!!document.querySelector('.request .btn-primary')","file consent");
    assert.equal(await b.evaluate("saved.length"),0);
    await b.evaluate("document.querySelector('.request .btn-primary').click()");
    if(!large)await b.waitFor("saved.length===1","written");
    if(large&&restart)await b.waitFor("saved.length===1","tail only");
    if(!restart)await b.waitFor('!!localStorage.getItem("relayium.live.receipt.1")',"verified first close");
    const expected=restart?"b.txt":"a.txt";
    if(large){
      assert.equal(await b.evaluate("saved.reduce((n,p)=>n+p[1],0)"),restart?3:16*1024*1024);
      assert.ok(await b.evaluate("saved.every(p=>p[0].endsWith('"+(restart?".0002":".0001")+".0002.relaypart'))"));
    }else assert.deepEqual(await b.evaluate("saved"),[[expected,expected]]);
    for(const t of [a,b])await browser.send("Target.closeTarget",{targetId:t.targetId});
  }
  console.log("PASS new peers, fresh consent, one verified saved file skipped, only remaining file written");
}finally{await launched?.close();await preview.stop();}

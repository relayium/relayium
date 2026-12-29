// Use a new synthetic Plus account. No invitations or credentials are logged.
import {launchBrowser,newTab,SAVE_STUB,activateTab} from "./harness.mjs";
import assert from "node:assert/strict";
const base=process.env.COLLECTION_TEST_URL??"http://127.0.0.1:19193";
const token=process.env.COLLECTION_TEST_SESSION;
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(base)||!token) throw Error("Loopback fixture required");
const a=await launchBrowser({debugPort:19471});
let b;
const boot='localStorage.setItem("relayium-lang","en");';
const wait=(tab,condition,what)=>tab.waitFor(condition,what,20000);
const has=(tab,selector)=>wait(tab,"!!document.querySelector("+JSON.stringify(selector)+")",selector);
async function click(tab,label) {
  const q='[...document.querySelectorAll(".collection button")].find(b=>!b.disabled&&b.innerText.trim().startsWith('+JSON.stringify(label)+'))';
  // A reload may retire the document between separate wait and click calls.
  await wait(tab,'(()=>{const button='+q+'; if(!button)return false;button.click();return true;})()',label);
}
async function field(tab,selector,value) {
  await has(tab,selector);
  await tab.evaluate('(()=>{const e=document.querySelector('+JSON.stringify(selector)+');e.value='+JSON.stringify(value)+';e.dispatchEvent(new Event("input",{bubbles:true}));return true})()');
}
try {
  b=await launchBrowser({debugPort:19472});
  await a.browser.send("Storage.setCookies",{cookies:[{name:"relayium_session",value:token,url:base,path:"/",httpOnly:true}]});
  const owner=await newTab(a.browser,base+"/collect",boot+SAVE_STUB);
  await click(owner,"Create password-free link");
  await field(owner,".collection form input:not([type])","Initial");
  await owner.evaluate('document.querySelectorAll("form .collect-rules").forEach(el=>el.open=true)');
  await owner.evaluate('(()=>{const rules=document.querySelector(".collect-rules"),edit=(x,v)=>{x.value=v;x.dispatchEvent(new Event("change",{bubbles:true}));x.dispatchEvent(new Event("input",{bubbles:true}))};edit(rules.querySelector("input[type=text]"),"txt, png");edit(rules.querySelector("textarea"),"Student");edit(rules.querySelectorAll("textarea")[1],"Received safely")})()');
  await click(owner,"Save current settings");
  await owner.evaluate('document.querySelector(".collection form button.primary").click()');
  await has(owner,"article input[readonly]");
  const address=await owner.evaluate('document.querySelector("article input[readonly]").value');
  const guest=await newTab(b.browser,address,boot);
  await has(guest,"input[type=file]");
  await field(guest,".fields input","Student A");
  await guest.evaluate('(()=>{const x=document.querySelector("input[type=file]");window.addFiles=(files)=>{const d=new DataTransfer();for(const f of files)d.items.add(f);x.files=d.files;x.dispatchEvent(new Event("change",{bubbles:true}))};addFiles([new File(["test"],"invalid.exe")])})()');
  await wait(guest,'document.body.innerText.includes("Allowed extensions")',"type gate");
  await guest.evaluate('addFiles([new File([new Uint8Array(3*1024*1024)],"large.txt"),new File(["selected"],"small.txt")])');
  await click(guest,"Encrypt and submit");
  await wait(guest,'document.body.innerText.includes("Received safely")',"custom response");
  await has(guest,"a[download]");
  await activateTab(a.browser,owner);
  await click(owner,"Refresh");
  await click(owner,"Review files");
  await wait(owner,'document.body.innerText.includes("Student A")',"encrypted answer");
  const watchTransfers=async()=>{
    await owner.evaluate('(()=>{const old=window.fetch;window.transfers=[];window.fetch=async (u,o)=>{const r=await old(u,o);if(String(u).endsWith("/blob"))window.transfers.push([r.status,r.headers.get("content-length")]);return r}})()');
  };
  await watchTransfers();
  await owner.evaluate('[...document.querySelectorAll(".receipt li button")].filter(x=>x.textContent.includes("Save this file"))[1].click()');
  await wait(owner,'window.__e2e.closed',"selected file");
  assert.equal(await owner.evaluate("new TextDecoder().decode(window.__e2e.chunks[0])"),"selected");
  assert.deepEqual(await owner.evaluate("window.transfers"),[[206,"28"]]);
  console.log("Form, extension filter, encrypted answer and thank-you receipt passed. 8 selected bytes in 28 encrypted bytes from 3 MiB batch.");
  // The second close fails after the first file is durable. A retry must
  // request only the second encrypted range, even with a new picker.
  await owner.evaluate(`(() => {
    window.folderWrites=[];
    window.showDirectoryPicker=async()=>({
      async getFileHandle(name,opts){
        if(!opts.create)throw new DOMException("Missing","NotFoundError");
        return {createWritable: async()=>({
          async write(){},
          async close(){
            window.folderWrites.push(name);
            if(name==="small.txt")throw new Error("test disk full");
          },
          async abort(){}
        })};
      }
    });
    window.__e2e.closed=false;
    window.__e2e.chunks=[];
  })()`);
  const independent=process.env.COLLECTION_INDEPENDENT==="1";
  if(independent){
    await owner.evaluate('[...document.querySelectorAll(".receipt details")].find(x=>x.textContent.includes("Choose location and save each file")).open=true');
    await click(owner,"Choose location and save each file");
  }else await click(owner,"Save files");
  if(process.env.COLLECTION_RELOAD_RETRY==="1"){
    if(independent)await wait(owner,'[...document.querySelectorAll(".receipt button")].some(b=>!b.disabled&&b.textContent.includes("Confirm saved files"))',"independent retry");
    else await wait(owner,'document.body.innerText.includes("Retry unfinished downloads")',"interrupted");
    assert.deepEqual(await owner.evaluate("window.folderWrites"),["large.txt","small.txt"]);
    await owner.evaluate('window.beforeRetry=true');
    await owner.send("Page.reload",{});
    await wait(owner,'!window.beforeRetry && !!document.querySelector(".receipt")',"fresh owner page");
    await click(owner,"Review files");
    await watchTransfers();
    const confirm=independent?"Confirm saved files":"Confirm these files";
    const panel='[...document.querySelectorAll(".receipt details")].find(x=>x.textContent.includes('+JSON.stringify(confirm)+'))';
    await wait(owner,"!!"+panel,"restored progress");
    await owner.evaluate(panel+".open=true");
    if(independent) {
      // Even one remaining file must use the newly authorized folder.
      await owner.evaluate(`(()=>{
        const handle = window.showSaveFilePicker;
        window.showSaveFilePicker = async()=>{ throw Error("Unexpected save-as"); };
        window.showDirectoryPicker = async()=>({
          async getFileHandle(name,opts) {
            if(!opts.create) throw new DOMException("Missing","NotFoundError");
            return handle({suggestedName:name});
          }
        });
      })()`);
    }
    await click(owner,confirm);
    console.log("Recovered confirmed files after a full page reload.");
  } else await click(owner,"Retry unfinished downloads");
  await wait(owner,'window.__e2e.closed',"only the unfinished file");
  if(process.env.COLLECTION_RELOAD_RETRY!=="1")assert.deepEqual(await owner.evaluate("window.folderWrites"),["large.txt","small.txt"]);
  assert.equal(await owner.evaluate("window.__e2e.name"),"small.txt");
  assert.equal(await owner.evaluate("new TextDecoder().decode(window.__e2e.chunks[0])"),"selected");
  assert.deepEqual(await owner.evaluate("window.transfers.at(-1)"),[206,"28"]);
  console.log("Retried only the failed second close without rewriting the first file.");
  await owner.evaluate('document.querySelector(".receipt .collect-rules").open=true');
  await owner.evaluate('(()=>{const x=document.querySelector(".receipt .collect-rules input");x.value="Urgent";x.dispatchEvent(new Event("change",{bubbles:true}))})()');
  await field(owner,'.collection input[type=search]',"Urgent");
  assert.equal(await owner.evaluate('document.querySelectorAll(".receipt").length'),1);
  await owner.evaluate('window.testPage=true');
  await owner.send("Page.reload",{});
  await wait(owner,'!window.testPage && !!document.querySelector(".receipt")',"refresh");
  await click(owner,"Review files");
  await wait(owner,'document.querySelector(".receipt summary")?.innerText.includes("Urgent")',"encrypted local tag");
  await click(owner,"Create password-free link");
  await owner.evaluate('document.querySelectorAll("form .collect-rules").forEach(el=>el.open=true)');
  await click(owner,"Initial");
  assert.equal(await owner.evaluate('document.querySelector(".collection form input:not([type])").value'),"Initial");
  assert.deepEqual(guest.errors,[]);
  assert.deepEqual(owner.errors,[]);
  console.log("Reused a local template and restored a local tag after reload");
}finally{await b?.close();await a.close();}

// Use a new synthetic Plus account. No invitations or credentials are logged.
import {launchBrowser,newTab,SAVE_STUB,activateTab} from "./harness.mjs";
import assert from "node:assert/strict";
const base=process.env.COLLECTION_TEST_URL??"http://127.0.0.1:19193";
const token=process.env.COLLECTION_TEST_SESSION;
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(base)||!token) throw Error("Loopback fixture required");
const a=await launchBrowser({debugPort:19071});
let b;
const boot='localStorage.setItem("relayium-lang","en");';
const wait=(tab,condition,what)=>tab.waitFor(condition,what,20000);
const has=(tab,selector)=>wait(tab,"!!document.querySelector("+JSON.stringify(selector)+")",selector);
async function reload(tab) {
  // Do not let the next click land in the document being torn down.
  const previous = await tab.evaluate("performance.timeOrigin");
  await tab.send("Page.reload", {});
  await wait(tab, "performance.timeOrigin !== " + previous + " && document.readyState !== 'loading'", "new document");
}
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
  b=await launchBrowser({debugPort:19072});
  await a.browser.send("Storage.setCookies",{cookies:[{name:"relayium_session",value:token,url:base,path:"/",httpOnly:true}]});
  const owner=await newTab(a.browser,base+"/collect",boot+SAVE_STUB);
  await click(owner,"Create password-free link");
  await field(owner,".collection form input:not([type])","Initial");
  await owner.evaluate('document.querySelector(".create-link .create-submit").click()');
  await has(owner,"article input[readonly]");
  await click(owner,"Edit settings");
  await field(owner,".edit-collection input:not([type])","Assignment");
  await click(owner,"Save settings");
  await has(owner,".modal .btn-primary");
  await owner.evaluate('document.querySelector(".modal .btn-primary").click()');
  await wait(owner,'document.body.innerText.includes("Receiving settings updated")',"edit");
  await click(owner,"Pin to top");
  await click(owner,"Collapse");
  await reload(owner);
  await click(owner,"Expand");
  await wait(owner,'document.body.innerText.includes("Unpin")',"pin survives reload");
  await has(owner,"article input[readonly]");
  const address=await owner.evaluate('document.querySelector("article input[readonly]").value');
  const guest=await newTab(b.browser,address,boot);
  async function submit(i) {
    if(i) {
      await reload(guest);
    }
    await has(guest,'input[type=file]');
    await guest.evaluate('(()=>{const x=document.querySelector("input[type=file]"),d=new DataTransfer();for(const name of ["report.txt","details.txt"]) d.items.add(new File([name],name));x.files=d.files;x.dispatchEvent(new Event("change",{bubbles:true}));return true})()');
    await click(guest,"Encrypt and submit");
    await has(guest,".collection [role=status] code");
    const ref=await guest.evaluate('document.querySelector(".collection [role=status] code").innerText');
    assert.match(ref,/^[A-F0-9]{12}$/);
    return ref;
  }
  const oldest=await submit(0);
  // The server orders equal-second receipts by ID. Give the reference batch
  // its own second so it is always last, even on fast loopback runs.
  await new Promise(resolve=>setTimeout(resolve,1100));
  for (let i=1;i<21;i++) await submit(i);
  await activateTab(a.browser,owner);
  await reload(owner);
  await click(owner,"Show more");
  await wait(owner,'document.querySelectorAll(".receipt").length===21',"page 2");
  await owner.evaluate('[...document.querySelectorAll(".receipt")[20].querySelectorAll("button")].find(b=>b.innerText.trim()==="Review files").click()');
  await has(owner,".receipt bdi");
  await owner.evaluate('document.querySelector(".receipt input[type=checkbox]").click()');
  await submit(21);
  await click(owner,"Refresh");
  await wait(owner,'document.querySelectorAll(".receipt").length===22&&!!document.querySelector(".receipt input:checked")',"kept selection after new arrival");
  assert.ok(await owner.evaluate('document.querySelectorAll(".receipt")[21].innerText.includes('+JSON.stringify(oldest)+')'));
  console.log("Edited link, pin/fold preferences and anonymous receipt, loaded window and selection preserved");
  assert.equal(await owner.evaluate("window.__e2e.opens"), 0);
  assert.ok(await owner.evaluate('!performance.getEntriesByType("resource").some(r=>r.name.endsWith("/blob"))'),
    "Review, selection and new arrivals must not fetch file contents");
  await click(owner,"Save this file");
  await wait(owner,"window.__e2e.closed","isolated file");
  assert.equal(await owner.evaluate("new TextDecoder().decode(window.__e2e.chunks[0])"),"report.txt");
  assert.ok(await owner.evaluate('!!document.querySelector(".receipt input:checked")'));
  await owner.evaluate('(()=>{const create=URL.createObjectURL.bind(URL);URL.createObjectURL=f=>{if(f.type==="application/zip")window.archive=f;return create(f)};return true})()');
  await click(owner,"Download ZIP");
  await wait(owner,'!!window.archive',"zip");
  assert.equal(await owner.evaluate('window.archive.slice(0,2).text()'),"PK");
  await reload(owner);
  await click(owner,"Search all matching");
  await wait(owner,'document.querySelectorAll(".receipt bdi").length===44',"cross-page unlock");
  await wait(owner,'document.body.innerText.includes("Possible duplicate")',"duplicate hint");
  await field(owner,'input[type=search]',oldest);
  await wait(owner,'document.querySelectorAll(".receipt").length===1',"reference filter");
  assert.ok(await owner.evaluate('document.querySelector(".receipt").innerText.includes('+JSON.stringify(oldest)+')'));
  console.log("Single-file save, ZIP, cross-page unlock, duplicate hint and local receipt search verified");
} finally {await b?.close();await a.close();}

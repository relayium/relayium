// Run against an isolated, loopback-only build with a new synthetic Free session.
import { launchBrowser, newTab, setWideViewport, SAVE_STUB } from "./harness.mjs";
import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";

const base = process.env.COLLECTION_TEST_URL || "http://127.0.0.1:19193";
const token = process.env.COLLECTION_TEST_SESSION;
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(base) || !token) throw new Error("Use a local fixture");
const owner = await launchBrowser({ debugPort: 19061 });
let other, tab, guest;
const boot = 'if (!localStorage.getItem("relayium-lang")) localStorage.setItem("relayium-lang","en");';
async function click(t, label) {
  const b = '[...document.querySelectorAll("button")].find(x=>x.textContent.trim().startsWith(' + JSON.stringify(label) + ')&&!x.disabled)';
  await t.waitFor('!!' + b, label, 8000);
  await t.evaluate(b + '.click()');
}
const wait = (t, selector) => t.waitFor("!!document.querySelector(" + JSON.stringify(selector) + ")", selector, 8000);
async function shot(t, name) {
  if (!process.env.COLLECTION_SCREENSHOTS) return;
  const png = await t.send("Page.captureScreenshot", { format: "png", captureBeyondViewport: true });
  await writeFile(process.env.COLLECTION_SCREENSHOTS + "/" + name + ".png", Buffer.from(png.data, "base64"));
}
async function field(t, selector, value) {
  await wait(t, selector);
  await t.evaluate('(()=>{let x=document.querySelector(' + JSON.stringify(selector) + ');x.value=' + JSON.stringify(value) + ';x.dispatchEvent(new Event("input",{bubbles:true}))})()');
}
async function submit(t, text) {
  await wait(t, "input[type=file]");
  await t.evaluate('(()=>{const x=document.querySelector("input[type=file]"), d=new DataTransfer();d.items.add(new File([' +
    JSON.stringify(text) + '],"test.txt"));x.files=d.files;x.dispatchEvent(new Event("change",{bubbles:true}))})()');
  await click(t, "Encrypt and submit");
  await t.waitFor('document.body.innerText.includes("Files submitted")', "submitted", 10000);
}
const fits = async (t, label) => {
  await t.waitFor("document.documentElement.scrollWidth <= document.documentElement.clientWidth",
    label + " fits viewport", 3000);
};
async function pressVisible(t, selector) {
  const button = "document.querySelector(" + JSON.stringify(selector) + ")";
  await t.waitFor(button + "?.getClientRects().length && !" + button + ".disabled", selector, 6000);
  await t.evaluate(button + ".click()");
}
try {
  const welcome = await newTab(owner.browser, base + "/collect", boot);
  await setWideViewport(welcome, 320, 720);
  await wait(welcome, ".collection .welcome");
  await fits(welcome, "Login screen");
  await pressVisible(welcome, ".welcome button.primary");
  await welcome.waitFor('!!document.querySelector("dialog[open], [role=dialog]")', "login opens", 5000);
  await owner.browser.send("Storage.setCookies",{cookies:[{name:"relayium_session",value:token,url:base,path:"/",httpOnly:true}]});
  tab = await newTab(owner.browser, base + "/collect", boot + SAVE_STUB);
  await setWideViewport(tab, 1230, 840);
  await wait(tab, ".collection .choices");
  assert.ok(await tab.evaluate('document.querySelector(".collection-account").innerText.includes("@example.invalid")'));
  await tab.evaluate('Object.defineProperty(navigator,"clipboard",{value:{writeText:async text=>{window.copied=text;}}})');
  await tab.evaluate('Object.defineProperty(navigator,"share",{value:async data=>{window.shared=data.text;}})');
  await shot(tab,"start");
  await tab.evaluate(`(() => {
    const fetch = window.fetch.bind(window);
    window.refreshResponse = 0;
    window.fetch = async (url, init) => {
      if (url !== "/api/collections?limit=20&order=recent" || !init?.headers?.["If-None-Match"]) return fetch(url,init);
      if (!window.refreshResponse) {
        window.refreshResponse = 503;
        return new Response(null, {status:503});
      }
      const result = await fetch(url,init);
      window.refreshResponse = result.status;
      return result;
    };
  })()`);
  await click(tab,"Refresh");
  await wait(tab,".collection [role=alert]");
  await click(tab,"Refresh");
  await tab.waitFor('window.refreshResponse===304 && !document.querySelector(".collection [role=alert]")', "refresh recovered", 6000);
  await setWideViewport(tab, 320, 720);
  await fits(tab, "Empty inbox");
  assert.ok(await tab.evaluate('document.querySelector(".personal-area h2").innerText.includes("email")'));
  assert.ok(await tab.evaluate('document.querySelector(".email-preview")?.innerText.includes("/receive#")'));
  assert.ok(await tab.evaluate('document.querySelector(".personal-area .code-value")?.getClientRects().length'));
  assert.ok(await tab.evaluate('!document.querySelector(".personal-area .copy-both")'));
  await pressVisible(tab, ".collect-head .actions button:last-child");
  await tab.waitFor('document.activeElement.matches(".collect-settings h2")', "settings focus", 3000);
  await pressVisible(tab, ".choices button:first-child");
  await tab.waitFor('document.activeElement.matches(".create-link input[type=password]")', "password focus", 3000);
  await field(tab, ".create-link input:not([type])", "Keep draft");
  await field(tab, ".create-link textarea", "A description");
  await field(tab, ".create-limits input", "2");
  await pressVisible(tab, ".create-link .generate-code");
  assert.match(await tab.evaluate('document.querySelector(".create-link .password-field input").value'),/^[0-9]{6}$/);
  await pressVisible(tab, ".create-link .once-only");
  assert.equal(await tab.evaluate('document.querySelector(".create-limits input").value'),"2");
  assert.equal(await tab.evaluate('document.querySelector(".create-limits label:nth-child(2) input").value'),"1");
  await pressVisible(tab, ".once-only");
  await field(tab, ".create-limits label:nth-child(2) input", "3");
  await pressVisible(tab, ".once-only");
  await pressVisible(tab, ".once-only");
  assert.equal(await tab.evaluate('document.querySelector(".create-limits label:nth-child(2) input").value'), "3");
  await field(tab, ".create-link .password-field input", "sample-pass");
  await fits(tab, "Request form");
  await pressVisible(tab, ".choices button:last-child");
  await tab.waitFor('document.activeElement.matches(".create-link .request-title")', "title focus without password", 3000);
  assert.ok(await tab.evaluate('!document.querySelector(".create-link input[type=password]") && !document.querySelector(".create-submit").disabled'));
  await pressVisible(tab, ".choices button:first-child");
  assert.deepEqual(await tab.evaluate('["input:not([type])","textarea",".create-limits input","input[type=password]"].map(s=>document.querySelector(".create-link "+s).value)'),
    ["Keep draft", "A description", "2", ""]);
  assert.ok(await tab.evaluate('document.querySelector(".create-submit").disabled'));
  await pressVisible(tab, ".dismiss-form");
  await tab.waitFor('!document.querySelector(".create-link") && document.activeElement.matches(".choices button:first-child")', "cancel restores focus", 3000);
  await setWideViewport(tab, 1230, 840);
  console.log("Signed-out login, 320px layout, settings jump, draft protection and cancel focus verified");
  const personalPassword = "013587";
  async function activate(t) {
    await pressVisible(t,".personal-area .generate-code");
    await wait(t,".code-value");
    const initial = await t.evaluate('document.querySelector(".code-value").value');
    assert.match(initial,/^[0-9]{6}$/);
    await click(t,"Generate");
    assert.ok(await t.evaluate('document.querySelector(".code-value").value')!==initial);
    await field(t,".code-value","12x456");
    assert.ok(await t.evaluate('document.querySelector(".code-editor button.primary").disabled'));
    await field(t,".code-value",personalPassword);
    await click(t,"Activate link");
    await wait(t,".personal-area :is(input,textarea)[readonly]");
  }
  await activate(tab);
  await tab.waitFor('document.activeElement.matches(".personal-area .new-address")', "focus new fixed link", 3000);
  const named = await tab.evaluate('document.querySelector(":is(input,textarea)[readonly]").value');
  assert.ok(named.startsWith(base+"/receive#") && named.endsWith("@example.invalid"));
  assert.ok(await tab.evaluate('!document.querySelector(".personal-area").innerText.includes("013587")'));
  await pressVisible(tab, ".personal-area .show-code");
  assert.equal(await tab.evaluate('document.querySelector(".personal-area .show-code code").innerText'),personalPassword);
  await pressVisible(tab, ".personal-area .show-code");
  await click(tab,"Copy link and password");
  assert.ok(await tab.evaluate('window.copied.endsWith("Password: 013587") && window.copied.includes(document.querySelector(".personal-area :is(input,textarea)[readonly]").value)'));
  await click(tab,"Copy password");
  assert.ok(await tab.evaluate('window.copied==="013587"'));
  await click(tab,"Copy link");
  assert.equal(await tab.evaluate('window.copied'),named);
  await click(tab,"QR code");
  await wait(tab,".collection img");
  await click(tab,"QR code");
  other = await launchBrowser({debugPort:19062});
  guest=await newTab(other.browser,named,boot);
  await setWideViewport(guest,320,800);
  await field(guest,".personal-password","123456");
  assert.equal(await guest.evaluate('document.querySelector(".personal-password").value'),"123456");
  await field(guest,".personal-password",personalPassword);
  await click(guest,"Continue");
  await wait(guest,"input[type=file]");
  await shot(guest,"send");
  assert.equal(await guest.evaluate('document.documentElement.scrollWidth<=innerWidth'),true);
  await guest.evaluate(`(() => {
    const send = names => {
      const dataTransfer = new DataTransfer();
      for (const name of names) dataTransfer.items.add(new File(["a"],name));
      window.dispatchEvent(new DragEvent("drop",{dataTransfer, cancelable:true}));
    };
    send(["untouched.txt"]);
    window.addMore = () => send(["a","b","c","d","e"]);
  })()`);
  await wait(guest, ".collection bdi");
  await guest.evaluate("window.addMore()");
  await guest.waitFor('document.querySelector(".collection [role=alert]")?.innerText.includes("by 1")', "over limit", 6000);
  assert.equal(await guest.evaluate('document.querySelector(".collection bdi").innerText'),"untouched.txt");
  await guest.evaluate(`(() => {
    Object.defineProperty(navigator.storage,"estimate",{value:async()=>({quota:100,usage:99}),configurable:true});
    document.querySelector(".resume-choice").click();
    const real = window.fetch.bind(window);
    window.admissions = 0;
    window.fetch = (u,i) => {
      if (u === "/api/collect/uploads") {
        window.admissions++;
        if (String(i?.body).includes("local-only-note")) throw new Error("Note leaked");
      }
      return real(u,i);
    };
  })()`);
  await click(guest,"Encrypt and submit");
  await guest.waitFor('document.body.innerText.includes("Insufficient local storage")',"preflight",4000);
  assert.equal(await guest.evaluate("window.admissions"),0);
  await guest.evaluate('delete navigator.storage.estimate;document.querySelector(".resume-choice").click();document.querySelector(".sender-note").open=true');
  await field(guest,".sender-note textarea","local-only-note");
  await click(guest,"Clear");
  await submit(guest,"hello relayium");
  await click(tab,"Refresh");
  await wait(tab,".receipt");
  const fixedReceipt = await tab.evaluate('document.querySelector(".receipt").dataset.file');
  assert.ok(fixedReceipt);
  await pressVisible(tab, ".collect-shortcuts button:first-child");
  await tab.waitFor('document.activeElement.matches(".inbox-heading h2")', "inbox focus", 3000);
  await tab.evaluate(`(() => {
    const request = window.fetch;
    window.failExpiring = true;
    window.fetch = (url, init) => {
      if (window.failExpiring && typeof url === "string" && url.startsWith("/api/collections?") && url.includes("status=soon")) {
        return Promise.resolve(new Response(null, {status:503}));
      }
      return request(url, init);
    };
  })()`);
  await pressVisible(tab, ".collect-shortcuts button:nth-child(3)");
  await wait(tab, ".collection [role=alert]");
  assert.ok(await tab.evaluate('!document.querySelector(".receipt")'), "No stale rows under the new filter");
  await tab.evaluate("window.failExpiring = false");
  await pressVisible(tab, ".retry-filter");
  await tab.waitFor('!document.querySelector(".collection [role=alert]") && document.body.innerText.includes("No matching submissions.")', "retry expiry filter", 5000);
  await pressVisible(tab, ".collect-shortcuts button:nth-child(2)");
  await tab.waitFor('document.querySelector(".filter-feedback")?.innerText.includes("Pending") && !!document.querySelector(".receipt")', "pending queue", 5000);
  await field(tab, ".search-tools input", "missing-receipt.example.invalid");
  await tab.waitFor('!document.querySelector(".receipt") && document.body.innerText.includes("No matching submissions.")', "no matching rows", 3000);
  await pressVisible(tab, ".filter-feedback button");
  await tab.waitFor('!document.querySelector(".filter-feedback") && !!document.querySelector(".receipt")', "clear filters", 5000);
  await click(tab,"Review files");
  await wait(tab,".submission-note");
  assert.equal(await guest.evaluate("window.admissions"),1);
  assert.equal(await tab.evaluate('document.querySelector(".submission-note").innerText.includes("local-only-note")'),true);
  assert.equal(await tab.evaluate("window.__e2e.opens"),0);
  await click(tab,"Save files");
  await tab.waitFor("window.__e2e.closed","saved",8000);
  assert.equal(await tab.evaluate("new TextDecoder().decode(window.__e2e.chunks[0])"),"hello relayium");
  console.log("Personal address, separate guest browser, review before save, verified bytes");
  await click(tab,"Create password link");
  await field(tab,".collection form input:not([type])","For the team");
  await field(tab,".collection form.box input[type=password]","Only-this-link");
  await tab.evaluate('document.querySelector(".create-link .create-submit").click()');
  await tab.waitFor('document.querySelectorAll(":is(input,textarea)[readonly]").length===2',"two addresses",8000);
  await tab.waitFor('document.activeElement.matches(".random-area .new-address")', "focus new random link", 3000);
  const url2=await tab.evaluate('document.querySelectorAll(":is(input,textarea)[readonly]")[1].value');
  assert.match(url2,/\/receive#v1\./);
  assert.ok(await tab.evaluate('!document.querySelector(".random-area").innerText.includes("Only-this-link")'));
  await pressVisible(tab,".random-area .show-code");
  assert.equal(await tab.evaluate('document.querySelector(".random-area .show-code code").textContent'),"Only-this-link");
  await pressVisible(tab,".random-area .show-code");
  await pressVisible(tab,".random-area .copy-password");
  assert.equal(await tab.evaluate("window.copied"),"Only-this-link");
  await pressVisible(tab,".random-area .copy-both");
  assert.ok(await tab.evaluate('window.copied.endsWith("Password: Only-this-link") && window.copied.includes('+JSON.stringify(url2)+')'));
  await tab.evaluate('document.querySelectorAll(".invite-toggle")[1].click()');
  await wait(tab,".invite .preview");
  assert.ok(await tab.evaluate('!document.querySelector(".invite .preview").textContent.includes("Only-this-link")'));
  await tab.evaluate('document.querySelector(".invite input[type=checkbox]").click()');
  await click(tab,"Copy invitation");
  assert.ok(await tab.evaluate('window.copied.endsWith("Password: Only-this-link") && window.copied.includes(document.querySelectorAll(":is(input,textarea)[readonly]")[1].value)'));
  await field(tab,".invite textarea","Please send your photos");
  await click(tab,"Copy invitation");
  assert.ok(await tab.evaluate('window.copied.startsWith("Please send your photos") && !window.copied.includes("@example.invalid")'));
  await click(tab,"Share invitation");
  assert.ok(await tab.evaluate('window.shared===window.copied'));
  await click(tab,"Restore default");
  await click(tab,"Copy invitation");
  assert.ok(await tab.evaluate('window.copied.startsWith("Please open")'));
  await click(tab,"Hide invitation");
  await tab.evaluate('document.querySelectorAll(".invite-toggle")[1].click()');
  await tab.evaluate('document.querySelector(".invite input[type=checkbox]").click()');
  await wait(tab,".invite input[type=password]");
  assert.ok(await tab.evaluate('!document.querySelector(".invite input[type=password]").value && document.querySelector(".invite .composer .primary").disabled'));
  await click(tab,"Hide invitation");
  guest=await newTab(other.browser,url2,boot);
  await field(guest,"input[type=password]","Only-this-link");
  await click(guest,"Continue");
  await wait(guest,"input[type=file]");
  await guest.evaluate(`(() => {
    // Lose one admission response, one chunk acknowledgement and the
    // final receipt. Every retry belongs to the original guest session.
    const real = window.fetch;
    window.lost = 0;
    window.fetch = async (url, init) => {
      const r = await real(url, init);
      if (r.ok && url === "/api/collect/uploads" && !window.lost) {
        window.lost++;
        await new Promise(resolve => { window.releaseInit = resolve; });
        throw new TypeError("Lost init response");
      }
      if (r.ok && url.startsWith("/api/collect/uploads/") &&
          ((init?.method === "PATCH" && window.lost === 1) || (url.endsWith("/finalize") && window.lost === 2))) {
        window.lost++;
        throw new TypeError("Simulated connection loss");
      }
      return r;
    };
    const input = document.querySelector("input[webkitdirectory]");
    const batch = new DataTransfer();
    for (const name of ["one.txt", "two.txt"]) {
      const f = new File([new Uint8Array(300000).fill(88)], name);
      Object.defineProperty(f, "webkitRelativePath", {value:"items/" + name});
      batch.items.add(f);
    }
    input.files = batch.files;
    input.dispatchEvent(new Event("change",{bubbles:true}));
  })()`);
  await click(guest,"Encrypt and submit");
  await guest.waitFor("!!window.releaseInit", "first init", 5000);
  await guest.evaluate('document.querySelector("[data-nav=lan]").click()');
  await wait(guest, "#confirm-modal-msg");
  await guest.evaluate('document.querySelector(".modal .btn-ghost").click()');
  assert.equal(await guest.evaluate("location.pathname"),"/receive");
  await guest.evaluate("window.releaseInit()");
  await guest.waitFor('document.body.innerText.includes("Files submitted")', "recovery", 15000);
  assert.equal(await guest.evaluate("window.lost"),3);
  await tab.evaluate("window.beforeReload = true");
  await tab.send("Page.reload");
  await tab.waitFor("!window.beforeReload && document.readyState==='complete'", "new document", 8000);
  await tab.waitFor('document.querySelectorAll(":is(input,textarea)[readonly]").length===2',"keys restored",8000);
  await pressVisible(tab, ".random-area .change-code");
  await wait(tab,".random-area .password-field input");
  assert.ok(await tab.evaluate('!document.querySelector(".random-area .show-code, .random-area .copy-password")'));
  await pressVisible(tab, ".random-area .cancel-password");
  assert.ok(await tab.evaluate('!document.querySelector(".password-change")'));
  await setWideViewport(tab,375,840);
  await new Promise(r => setTimeout(r, 500));
  await shot(tab,"owner");
  await tab.waitFor('document.body.innerText.includes("Previously saved here")',"saved across reload",5000);
  assert.equal(await tab.evaluate("document.documentElement.scrollWidth<=innerWidth"),true);
  await click(tab,"Review files");
  await wait(tab,".receipt bdi");
  await click(tab,"Review files");
  await tab.waitFor('document.querySelectorAll(".receipt bdi").length === 3', "two batches", 8000);
  await field(tab,"input[type=search]","local-only-note");
  await tab.waitFor('document.querySelectorAll(".receipt").length===1',"local search",4000);
  await field(tab,"input[type=search]","");
  await tab.waitFor('document.querySelectorAll(".receipt").length===2',"search cleared",4000);
  await tab.evaluate(`(() => {
    window.saved = {};
    const folder = path => ({
      getDirectoryHandle: async name => folder(path + name + "/"),
      getFileHandle: async (name, opts) => {
        if (!opts.create) throw new DOMException("Missing", "NotFoundError");
        return { createWritable: async () => {
          let bytes = 0;
          return {write: async data => {bytes += data.length;}, close: async () => { window.saved[path + name] = bytes; }};
        } };
      }
    });
    window.showDirectoryPicker = async () => folder("");
    for (const x of document.querySelectorAll(".collection article input[type=checkbox]")) x.click();
  })()`);
  await click(tab,"Save selected");
  await tab.waitFor("Object.keys(window.saved).length===3", "batch saved", 8000);
  assert.deepEqual(await tab.evaluate("Object.values(window.saved).sort((a,b)=>a-b)"),[14,300000,300000]);
  assert.equal(await tab.evaluate('Object.keys(window.saved).filter(p=>p.includes("/items/")).length'),2);
  console.log("Lost init, PATCH and finalize, navigation protection, folder tree and batch save");
  await tab.waitFor('document.querySelectorAll(".receipt input:checked").length===0 && document.body.innerText.includes("Saved locally this visit")', "saved selection cleared", 6000);
  assert.equal(await tab.evaluate('document.querySelector(":is(input,textarea)[readonly]").value'), named);
  await tab.evaluate(`(() => {
    const url = URL.createObjectURL;
    URL.createObjectURL = file => {window.backupBlob=file; return url.call(URL,file)};
    document.querySelector(".key-panel").open = true;
  })()`);
  await click(tab,"Create encrypted backup");
  await wait(tab,".backup-file");
  const copy = await tab.evaluate(`(async () => {
    const data = new Uint8Array(await window.backupBlob.arrayBuffer());
    const code = document.querySelector(".recovery-code").value;
    const invitation = document.querySelectorAll("article :is(input,textarea)[readonly]")[1].value.split("#v1.")[1].split(".")[0];
    if (invitation.length !== 64 || new TextDecoder().decode(data).includes(invitation)) throw new Error("Unsealed invitation");
    return { bytes: Array.from(data), code };
  })()`);
  await click(tab,"Done and clear");
  const stats = await tab.evaluate(`(async()=>{
    const get = headers => fetch('/api/collections', {cache:"no-store",headers});
    const first = await get({});
    const tag = first.headers.get("etag");
    const bytes = await first.arrayBuffer();
    const d = JSON.parse(new TextDecoder().decode(bytes));
    const next = await get({"If-None-Match":tag});
    return [d.links.length,d.entries.length,first.status,bytes.byteLength,next.status,(await next.arrayBuffer()).byteLength];
  })()`);
  assert.deepEqual(stats.slice(0,3), [2,2,200]);
  assert.ok(stats[3] > 0);
  assert.deepEqual(stats.slice(4), [304,0]);
  console.log("Unchanged dashboard body reduced from", stats[3], "to 0 bytes");
  const signIn = value => other.browser.send("Storage.setCookies", {
    cookies:[{name:"relayium_session",value,url:base,path:"/",httpOnly:true}],
  });
  const inputs = async (fresh, blob, recovery) => {
    await fresh.evaluate('(()=>{const x=document.querySelector(".restore input[type=file]"), d=new DataTransfer();d.items.add(new File([Uint8Array.from('+
      JSON.stringify(blob)+')],"backup.rkeys"));x.files=d.files;x.dispatchEvent(new Event("change",{bubbles:true}));})()');
    await field(fresh,".restore input[type=password]",recovery);
    await click(fresh,"Restore in this browser");
  };
  // A second synthetic account exercises account binding even when both
  // the recovery code and the encrypted file are correct.
  {
    assert.ok(process.env.COLLECTION_TEST_OTHER_SESSION, "Expected a separate account");
    await signIn(process.env.COLLECTION_TEST_OTHER_SESSION);
    const unrelated = await newTab(other.browser, base + "/collect", boot + SAVE_STUB);
    await wait(unrelated, ".collection .choices");
    assert.ok(await unrelated.evaluate('!document.querySelector(".receipt, .fixed-url, .random-area article")'));
    await activate(unrelated);
    await unrelated.evaluate('document.querySelector(".key-panel").open=true');
    await inputs(unrelated,copy.bytes,copy.code);
    await wait(unrelated,".restore + [role=alert]");
    assert.equal(await unrelated.evaluate('document.querySelectorAll("article :is(input,textarea)[readonly]").length'),1);
    await other.browser.send("Target.closeTarget", { targetId: unrelated.targetId });
    console.log("Valid backup and matching code rejected on a different account");
  }
  const nextSession = process.env.COLLECTION_TEST_NEW_SESSION;
  assert.ok(nextSession && nextSession !== token, "Expected a separate login for the second browser");
  await signIn(nextSession);
  const fresh = await newTab(other.browser, base + "/collect", boot + SAVE_STUB);
  await fresh.waitFor('document.body?.innerText.includes("Restore a backup")', "missing key", 6000);
  // An email URL is already known to its owner. A random URL and both
  // passwords must stay unavailable until the receiving key is restored.
  const checkLocked = async () => {
    assert.equal(await fresh.evaluate('document.querySelector(".personal-area .fixed-url").value'), named);
    assert.ok(await fresh.evaluate('!document.querySelector(".random-area input[readonly], article .show-code, article .copy-password, article .copy-both, article .change-code")'));
  };
  await checkLocked();
  await pressVisible(fresh, ".personal-area .restore-keys");
  await fresh.waitFor('document.querySelector(".key-panel").open && document.querySelector(".restore").getClientRects().length', "restore is visible", 3000);
  await inputs(fresh,copy.bytes,"A".repeat(43));
  await wait(fresh,".restore + [role=alert]");
  await inputs(fresh,copy.bytes.slice(0,-1),copy.code);
  await wait(fresh,".restore + [role=alert]");
  await checkLocked();
  await inputs(fresh,copy.bytes,copy.code);
  await fresh.waitFor('document.querySelectorAll("article :is(input,textarea)[readonly]").length===2', "both keys restored",8000);
  assert.ok(await fresh.evaluate('document.querySelectorAll("article :is(input,textarea)[readonly]")[1].value') === url2);
  await pressVisible(fresh, ".personal-area .show-code");
  assert.equal(await fresh.evaluate('document.querySelector(".personal-area .show-code code").textContent'),personalPassword);
  await pressVisible(fresh, ".personal-area .show-code");
  // Locate the original single-file batch even when a later folder upload sorts first.
  const fixedCard = '.receipt[data-file="' + fixedReceipt + '"]';
  const onReceipt = async label => {
    const button = '[...document.querySelectorAll(' + JSON.stringify(fixedCard + ' button') +
      ')].find(b=>b.getClientRects().length && !b.disabled && b.textContent.trim()===' + JSON.stringify(label) + ')';
    await fresh.waitFor('!!'+button, label, 8000);
    await fresh.evaluate(button+'.click()');
  };
  await onReceipt("Review files");
  await wait(fresh,fixedCard+" bdi");
  await onReceipt("Save files");
  await fresh.waitFor("window.__e2e.closed","restored download",8000);
  assert.equal(await fresh.evaluate("new TextDecoder().decode(window.__e2e.chunks[0])"),"hello relayium");
  console.log("Independent login and legacy backup restored fixed address bytes");
  await inputs(fresh,copy.bytes,copy.code);
  await fresh.waitFor('document.querySelector(".key-panel [role=status]")?.innerText.includes("No missing keys")',"repeat import",6000);
  assert.ok(await fresh.evaluate('!document.querySelector(".filter-address").getClientRects().length'));
  await pressVisible(fresh, ".search-tools button");
  await fresh.waitFor('document.querySelector(".filter-address").getClientRects().length > 0', "address control visible", 3000);
  await fresh.evaluate(`(() => {
    const x=document.querySelector(".collection select.filter-address");
    x.selectedIndex=1; x.dispatchEvent(new Event("change",{bubbles:true}));
  })()`);
  await fresh.waitFor('document.querySelectorAll(".collection .receipt").length===1',"address filter",6000);
  await fresh.evaluate('document.querySelector(".key-panel").open=false');
  await fresh.evaluate("window.beforeReload = true");
  await fresh.send("Page.reload");
  await fresh.waitFor("!window.beforeReload && document.readyState==='complete'", "new document", 8000);
  await fresh.waitFor('document.querySelectorAll("article :is(input,textarea)[readonly]").length===2',"keys after reload",8000);
  assert.deepEqual(fresh.errors,[]);
  console.log("Drag limit preserved selection, backup integrity, fresh browser recovery, idempotent import, address filter");
  await tab.send("Page.bringToFront");
  await tab.evaluate('document.querySelector(".box.manage-links").open=true;document.querySelector(".box.manage-links").scrollIntoView()');
  await wait(tab,".manage-links input[type=checkbox]:enabled");
  for (const action of ["Pause selected","Resume selected"]) {
    await tab.evaluate('document.querySelectorAll(".manage-links input[type=checkbox]").forEach(x=>{if(!x.checked)x.click()})');
    await click(tab,action);
    await wait(tab,".modal .btn-primary");
    await tab.evaluate('document.querySelector(".modal .btn-primary").click()');
    const state=action.startsWith("Pause")?"Paused":"Open";
    await tab.waitFor('Array.from(document.querySelectorAll(".manage-links label.check")).filter(x=>x.textContent.includes("'+state+'")).length===2',"bulk "+state,8000);
  }
  console.log("Space preflight, encrypted notes, persisted save status, local search and bulk updates verified");
  await tab.evaluate('Object.defineProperty(navigator,"clipboard",{value:{writeText:async text=>{window.copied=text;}}})');
  await click(tab,"Change password");
  await wait(tab,".code-editor input");
  await field(tab,".code-editor input",personalPassword);
  assert.ok(await tab.evaluate('document.querySelector(".code-editor .primary").disabled'));
  await field(tab,".code-editor input","007026");
  await click(tab,"Save new password");
  await tab.waitFor('!document.querySelector(".code-editor") && !!document.querySelector(".copy-both:enabled")',"upload password changed",8000);
  assert.equal(await tab.evaluate('document.querySelector(".personal-area :is(input,textarea)[readonly]").value'),named);
  await click(tab,"Copy link and password");
  assert.ok(await tab.evaluate('window.copied.endsWith("Password: 007026") && !window.copied.includes("013587")'));
  const personalGuest = await newTab(other.browser,named,boot);
  await field(personalGuest,".personal-password",personalPassword);
  await click(personalGuest,"Continue");
  await wait(personalGuest,".collection [role=alert]");
  assert.ok(await personalGuest.evaluate('!document.querySelector("input[type=file]")'));
  await field(personalGuest,".personal-password","007026");
  await click(personalGuest,"Continue");
  await wait(personalGuest,"input[type=file]");
  console.log("Independent personal address, custom invitations and link-only copy verified");
  await tab.evaluate('localStorage.setItem("relayium-lang","zh")');
  await tab.send("Page.reload");
  await tab.waitFor('document.querySelector(".collection h1")?.innerText==="文件收集"',"Chinese owner",8000);
  await tab.waitFor('document.querySelectorAll(":is(input,textarea)[readonly]").length===2',"Chinese dashboard",8000);
  await setWideViewport(tab,360,812);
  await new Promise(r=>setTimeout(r,400));
  await fits(tab, "Chinese inbox with links and submissions");
  assert.ok(await tab.evaluate('document.querySelector(".personal-area h2").innerText.includes("邮箱") && document.querySelector(".personal-area").innerText.includes("收件密码")'));
  assert.ok(await tab.evaluate('document.querySelector(".random-area .change-code")?.getClientRects().length'));
  await shot(tab,"mobile");
  await click(tab,"邀请语");
  await wait(tab,".invite .preview");
  assert.ok(await tab.evaluate('document.querySelector(".invite .preview").innerText.includes("密码")'));
  if (process.env.COLLECTION_INVITATION_PREVIEW) {
    const clip = await tab.evaluate('(()=>{const r=document.querySelector(".invite .preview").closest("article").getBoundingClientRect();return {x:r.x+scrollX,y:r.y+scrollY,width:r.width,height:r.height,scale:2}})()');
    const png = await tab.send("Page.captureScreenshot", {format:"png",clip,captureBeyondViewport:true});
    await writeFile(process.env.COLLECTION_INVITATION_PREVIEW,Buffer.from(png.data,"base64"));
  }
  await shot(tab,"zh");
  assert.equal(await tab.evaluate("document.documentElement.scrollWidth<=innerWidth"),true);
  assert.deepEqual(tab.errors,[]);
  assert.deepEqual(guest.errors,[]);
  console.log("Password link, key persistence, mobile widths and personal password change");
  await click(tab,"在本机解密已加载的清单");
  await tab.waitFor('document.querySelectorAll(".receipt input[type=checkbox]").length===2',"review all before deleting",8000);
  await tab.evaluate('document.querySelectorAll(".receipt input[type=checkbox]").forEach(x=>x.click())');
  await click(tab,"删除所选");
  await wait(tab,".modal .btn-ghost");
  await tab.evaluate('document.querySelector(".modal .btn-ghost").click()');
  assert.equal(await tab.evaluate('document.querySelectorAll(".receipt").length'),2);
  await click(tab,"删除所选");
  await wait(tab,".modal .btn-primary");
  await tab.evaluate('document.querySelector(".modal .btn-primary").click()');
  await tab.waitFor('document.querySelectorAll(".receipt").length===0 && document.body.innerText.includes("已删除 2 批")',"explicit bulk delete",9000);
  const after = await tab.evaluate('(async()=>{const d=await(await fetch("/api/collections")).json();return [d.entries.length,d.day.count]})()');
  assert.deepEqual(after,[0,2]);
  console.log("Cancel kept both batches, explicit delete kept usage");
  await tab.evaluate('localStorage.setItem("relayium-lang","en")');
  await tab.send("Page.reload");
  await wait(tab,"article .close-link");
  await tab.waitFor('document.querySelectorAll("article .close-link").length===2',"two open links",8000);
  await tab.evaluate('document.querySelectorAll("article .close-link")[1].click()');
  await wait(tab,".modal .btn-primary");
  await tab.evaluate('document.querySelector(".modal .btn-primary").click()');
  await click(tab,"Create password-free link");
  await field(tab,".create-link input:not([type])","Open submissions");
  await pressVisible(tab, ".once-only");
  assert.ok(await tab.evaluate('!document.querySelector(".collection form.box input[type=password]")'));
  await tab.evaluate('document.querySelector(".create-link .create-submit").click()');
  await tab.waitFor('document.querySelectorAll(":is(input,textarea)[readonly]").length===2',"replacement link",8000);
  const openURL=await tab.evaluate('Array.from(document.querySelectorAll("article")).find(x=>x.innerText.includes("Open submissions")).querySelector(":is(input,textarea)[readonly]").value');
  assert.match(openURL,/\/receive#v1\./);
  const openGuest=await newTab(other.browser,openURL,boot);
  await wait(openGuest,"input[type=file]");
  assert.ok(await openGuest.evaluate('!document.querySelector("input[type=password]")'));
  console.log("Personal address is independent of the free random link slot. Open link needs no password");
  const rotateRandom = async value => {
    await pressVisible(tab, ".random-area .change-code");
    assert.ok(await tab.evaluate('document.querySelector(".password-change .primary").disabled'));
    await field(tab, ".password-change input", value);
    await pressVisible(tab, ".password-change .primary");
    await tab.waitFor('!document.querySelector(".password-change") && document.querySelector(".random-area .copy-password:not(:disabled)")', "new random password", 8000);
    assert.equal(await tab.evaluate('document.querySelector(".random-area article input[readonly]").value'), openURL);
    await pressVisible(tab, ".random-area .show-code");
    assert.equal(await tab.evaluate('document.querySelector(".random-area .show-code code").textContent'), value);
    await pressVisible(tab, ".random-area .show-code");
  };
  await rotateRandom("127430");
  await rotateRandom("team-code");
  const protectedGuest = await newTab(other.browser, openURL, boot);
  await field(protectedGuest, "input[type=password]", "127430");
  await click(protectedGuest, "Continue");
  await wait(protectedGuest, ".collection [role=alert]");
  assert.ok(await protectedGuest.evaluate('!document.querySelector("input[type=file]")'));
  await field(protectedGuest, "input[type=password]", "team-code");
  await click(protectedGuest, "Continue");
  await wait(protectedGuest, "input[type=file]");
  assert.ok(await protectedGuest.evaluate('document.body.innerText.includes("Submissions remaining 1")'));
  await submit(protectedGuest, "single submission");
  const again = await newTab(other.browser, openURL, boot);
  await field(again, "input[type=password]", "team-code");
  await click(again, "Continue");
  await again.waitFor('document.querySelector(".collection [role=alert]")?.innerText.includes("at its limit")', "second submission refused", 8000);
  assert.ok(await again.evaluate('!document.querySelector("input[type=file]")'));
  assert.equal(await tab.evaluate('document.querySelector(".personal-area .fixed-url").value'), named);
  assert.deepEqual(tab.errors, []);
  console.log("One submission enforced, password added and changed, old password refused on same random URL");
} catch (e) {
  for (const t of [tab,guest]) if (t) console.error(t.errors);
  throw e;
} finally {
  await other?.close();
  await owner.close();
}

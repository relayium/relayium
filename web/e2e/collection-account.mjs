import {launchBrowser, newTab, setWideViewport, SAVE_STUB} from "./harness.mjs";
import assert from "node:assert/strict";
const boot = 'if (!localStorage.getItem("relayium-lang")) localStorage.setItem("relayium-lang","en");';
async function click(t, label) {
  const b = '[...document.querySelectorAll("button")].find(x=>x.textContent.trim().startsWith(' + JSON.stringify(label) + ')&&!x.disabled)';
  await t.waitFor('!!' + b, label, 8000);
  await t.evaluate(b + '.click()');
}
const wait = (t, selector) => t.waitFor("!!document.querySelector(" + JSON.stringify(selector) + ")", selector, 8000);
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
// A collapsed panel still exposes its controls and contents. Nothing behind
// the agreement should mount, even for a returning owner with existing files.
async function assertAgreementOnly(page) {
  assert.ok(await page.evaluate('!!document.querySelector(".agreement")'));
  const privateUI = [
    ".collect-head .actions", ".link-history", ".previous-links", ".collection-tools",
    ".personal-area", ".random-area", ".address-card", ".collect-shortcuts",
    ".inbox-heading", ".receipt", ".collect-settings", ".key-panel", ".collect-viewer",
    ".show-code", ".fixed-url", ".review-previous", ".migrate-account", ".mailbox",
  ];
  assert.ok(await page.evaluate('!document.querySelector(' + JSON.stringify(privateUI.join(",")) + ')'),
    "Unactivated account must not mount collection controls or history");
  assert.ok(await page.evaluate('!document.body.textContent.includes("Legacy submission")'));
}
async function enable(page) {
  await wait(page, ".agreement .agree-collection");
  await assertAgreementOnly(page);
  assert.ok(await page.evaluate('!document.querySelector(".agree-collection").checked && document.querySelector(".enable-collection").disabled && !document.querySelector(".choices,.code-editor")'));
  await pressVisible(page, ".agree-collection");
  await assertAgreementOnly(page);
  await pressVisible(page, ".defer-collection");
  await wait(page, ".review-agreement");
  await assertAgreementOnly(page);
  assert.ok(await page.evaluate('!document.querySelector(".choices,.code-editor,.enable-collection")'));
  assert.ok(await page.evaluate('fetch("/api/collections").then(r=>r.json()).then(d=>d.collectionEnabled===false)'));
  await pressVisible(page, ".review-agreement");
  assert.ok(await page.evaluate('!document.querySelector(".agree-collection").checked && document.querySelector(".enable-collection").disabled'));
  await pressVisible(page, ".agree-collection");
  await pressVisible(page, ".enable-collection");
  await wait(page, ".choices");
}

async function save(page, receipt, content) {
  const selector = ".receipt[data-file=" + JSON.stringify(receipt) + "] button";
  async function onReceipt(label) {
    const button = '[...document.querySelectorAll(' + JSON.stringify(selector) +
      ')].find(b=>b.getClientRects().length && !b.disabled && b.textContent.trim()===' + JSON.stringify(label) + ')';
    await page.waitFor("!!" + button, label, 8000);
    await page.evaluate(button + ".click()");
  }
  await page.evaluate("window.__e2e.closed=false; window.__e2e.chunks=[]");
  const opens = await page.evaluate("window.__e2e.opens");
  await onReceipt("Download");
  await page.waitFor("window.__e2e.closed", "download", 8000);
  assert.equal(await page.evaluate("window.__e2e.opens"), opens + 1);
  assert.equal(await page.evaluate("new TextDecoder().decode(window.__e2e.chunks[0])"), content);
}

export async function checkLogin(base, email, password, upgrade) {
  assert.match(base,/^http:\/\/127\.0\.0\.1:\d+$/);
  let one = await launchBrowser({debugPort:19073}), two, sender;
  async function login(browser) {
    const page = await newTab(browser, base + "/collect", boot);
    await wait(page, ".collection .welcome");
    const body = JSON.stringify({email, password});
    const result = await page.evaluate('fetch("/api/auth/password/login",{method:"POST",headers:{"Content-Type":"application/json"},body:'+JSON.stringify(body)+'}).then(r=>r.status)');
    assert.equal(result, 200);
    await browser.send("Target.closeTarget", {targetId: page.targetId});
    return newTab(browser, base + "/collect", boot + SAVE_STUB + `
      const request = window.fetch;
      window.blobs = 0;
      window.fetch = (url, init) => {
        if (String(url).endsWith("/blob")) window.blobs++;
        if (String(url).endsWith("/meta")) {
          if (window.failList) return Promise.resolve(new Response(null, {status: 503}));
          if (window.holdList) return new Promise((_, reject) => {
            window.waiting = true;
            init.signal.addEventListener("abort", () => reject(init.signal.reason), {once:true});
          });
        }
        return request(url, init);
      };
    `);
  }
  try {
    const original = await login(one.browser);
    await enable(original);
    await field(original, ".personal-area .code-value", "025034");
    await pressVisible(original, ".personal-area .code-editor button.primary");
    await wait(original, ".personal-area .copy-password");
    await pressVisible(original, ".choices button:last-child");
    await field(original, ".create-link .request-title", "Legacy submission");
    await pressVisible(original, ".create-link .create-submit");
    await wait(original, ".random-area article input[readonly]");
    const previous = await original.evaluate('document.querySelector(".random-area article input[readonly]").value');
    sender = await launchBrowser({debugPort:19075});
    const old = await newTab(sender.browser, previous, boot);
    await wait(old, ".local-notice");
    await submit(old, "Before migration");
    await wait(original, ".receipt");
    const priorFile = await original.evaluate('document.querySelector(".receipt").dataset.file');
    await one.browser.send("Target.closeTarget", {targetId:original.targetId});
    await upgrade();
    const zhPage = await newTab(one.browser, base + "/collect", 'localStorage.setItem("relayium-lang","zh")');
    await wait(zhPage, ".agreement");
    await setWideViewport(zhPage, 320, 800);
    await fits(zhPage, "Chinese agreement");
    assert.ok(await zhPage.evaluate('document.querySelector(".agreement").innerText.includes("服务器会保管收件密钥") && !document.querySelector(".migrate-account,.choices")'));
    await assertAgreementOnly(zhPage);
    await pressVisible(zhPage, ".defer-collection");
    await wait(zhPage, ".review-agreement");
    await assertAgreementOnly(zhPage);
    await zhPage.send("Page.reload", {ignoreCache:true});
    await wait(zhPage, ".agree-collection");
    await assertAgreementOnly(zhPage);
    assert.ok(await zhPage.evaluate('!document.querySelector(".agree-collection").checked && document.querySelector(".enable-collection").disabled'));
    async function accountSettings(activated) {
      const tab = await newTab(one.browser, base + "/me", boot);
      await pressVisible(tab, ".account-settings summary");
      assert.ok(await tab.evaluate('!document.querySelector(".account-settings .mailbox,.bind-email,.remove-email")'),
        "Account settings must not expose the collection email before checking consent");
      await pressVisible(tab, ".account-settings .collection-entry");
      if (activated) {
        await wait(tab, ".account-settings .mailbox bdi");
        assert.equal(await tab.evaluate('document.querySelector(".account-settings .mailbox bdi").textContent'), email);
        await wait(tab, ".account-settings .bind-email");
      } else {
        await wait(tab, ".agreement");
        await assertAgreementOnly(tab);
      }
      await one.browser.send("Target.closeTarget", {targetId:tab.targetId});
    }
    await accountSettings(false);
    await one.browser.send("Target.closeTarget", {targetId:zhPage.targetId});
    const page = await newTab(one.browser, base + "/collect", 'localStorage.setItem("relayium-lang","en")');
    await wait(page, ".agreement");
    await setWideViewport(page, 390, 844);
    await fits(page, "English agreement");
    assert.ok(await page.evaluate('document.querySelector(".agreement").innerText.includes("server can decrypt")'));
    await assertAgreementOnly(page);
    assert.ok(await page.evaluate('!document.querySelector(".key-details").open'));
    await pressVisible(page, ".key-details summary");
    assert.ok(await page.evaluate('document.querySelector(".key-details").innerText.includes("AES-256-GCM")'));
    await assertAgreementOnly(page);

    // A rejected activation must leave both the old and new inbox locked.
    await page.evaluate(`(() => {
      const send = window.fetch.bind(window);
      window.fetch = (url, init) => {
        if (url === "/api/collections/agreement" && init?.method === "PUT") {
          window.fetch = send;
          return new Promise(resolve => {
            window.rejectActivation = () => resolve(new Response(null, { status: 503 }));
          });
        }
        return send(url, init);
      };
    })()`);
    await pressVisible(page, ".agree-collection");
    await pressVisible(page, ".enable-collection");
    await page.waitFor('!!window.rejectActivation && document.querySelector(".enable-collection").disabled', "activation pending", 3000);
    await assertAgreementOnly(page);
    await page.evaluate("window.rejectActivation(); delete window.rejectActivation");
    await wait(page, ".collect-owner [role=alert]");
    await assertAgreementOnly(page);
    await pressVisible(page, ".defer-collection");
    await pressVisible(page, ".review-agreement");
    await enable(page);
    await accountSettings(true);
    async function expectFreshInbox(t) {
      await wait(t, ".personal-area .code-value");
      assert.ok(await t.evaluate('!document.querySelector(".link-history,.review-previous,.previous-links,.replace-email,.restore-keys,.key-panel,.migrate-account,.receipt,.random-area article")'));
      assert.ok(await t.evaluate('!document.body.textContent.includes("Legacy submission") && document.querySelector(".link-capacity").innerText.includes("0/")'));
      assert.ok(await t.evaluate('fetch("/api/collections?limit=1").then(r=>r.json()).then(d=>d.collectionEnabled && d.accountAccess && !d.links.length && !d.entries.length && !d.total && !d.next && !d.overview.pending && !d.day.creates)'));
      assert.ok(await t.evaluate('document.querySelector(".email-preview").innerText.includes(' + JSON.stringify(email) + ')'));
      await fits(t, "Direct email setup");
    }
    await expectFreshInbox(page);
    two = await launchBrowser({debugPort:19074});
    const lost = await login(two.browser);
    await setWideViewport(lost, 320, 820);
    await expectFreshInbox(lost);
    await field(lost, ".personal-area .code-value", "12a345");
    assert.ok(await lost.evaluate('document.querySelector(".personal-area .code-editor .primary").disabled'));
    await lost.evaluate('localStorage.setItem("relayium-lang","zh")');
    const chinese = await newTab(two.browser, base + "/collect", boot);
    await setWideViewport(chinese, 390, 844);
    await expectFreshInbox(chinese);
    assert.ok(await chinese.evaluate('document.querySelector(".personal-area").innerText.includes("设置密码并启用") && !/历史收件|旧链接|迁移|管理旧邮箱/.test(document.body.textContent)'));
    await two.close();
    two = undefined;
    console.log("Both logins start with direct email setup. Retired addresses, receipts and random slots are absent.");
    await field(page, ".personal-area .code-value", "032134");
    await pressVisible(page, ".personal-area .code-editor button.primary");
    await wait(page, ".personal-area .copy-password");
    const emailURL = await page.evaluate('document.querySelector(".personal-area .fixed-url").value');
    await pressVisible(page, ".choices button:first-child");
    await field(page, ".create-link .request-title", "School trip");
    await field(page, ".create-link .password-field input", "guest-phrase");
    await pressVisible(page, ".create-link .create-submit");
    await wait(page, ".random-area article.new-address input[readonly]");
    const randomURL = await page.evaluate('document.querySelector(".random-area article.new-address input[readonly]").value');
    const guest = await newTab(sender.browser, emailURL, boot);
    await field(guest, ".personal-password", "025034");
    assert.ok(await guest.evaluate('!document.querySelector(".previous-password")'));
    await click(guest, "Continue");
    await wait(guest, ".collection [role=alert]");
    await field(guest, ".personal-password", "032134");
    await click(guest, "Continue");
    await wait(guest, ".guest-notice");
    assert.ok(await guest.evaluate('document.querySelector(".guest-notice").innerText.includes("server can decrypt")'));
    await submit(guest, "Account submission");
    const temp = await newTab(sender.browser, randomURL, boot);
    await field(temp, "input[type=password]", "guest-phrase");
    await click(temp, "Continue");
    await wait(temp, ".guest-notice");
    await submit(temp, "Password link");
    await one.close();
    one = undefined;
    two = await launchBrowser({debugPort:19074});
    const fresh = await login(two.browser);
    await setWideViewport(fresh, 390, 844);
    await wait(fresh, ".personal-area .copy-password");
    await fresh.waitFor('document.querySelectorAll(".random-area article input[readonly]").length === 1 && document.querySelectorAll(".receipt").length === 2', "new login", 9000);
    await fits(fresh, "Signed-in browser");
    assert.ok(await fresh.evaluate('!document.querySelector(".agreement,.restore-keys,.migrate-account")'));
    assert.ok(await fresh.evaluate('document.querySelector(".fixed-url").value') === emailURL);
    const urls = await fresh.evaluate('[...document.querySelectorAll(".random-area article input[readonly]")].map(el=>el.value)');
    assert.ok(urls.includes(randomURL) && !urls.includes(previous));
    await pressVisible(fresh, ".personal-area .show-code");
    assert.ok(await fresh.evaluate('document.querySelector(".personal-area .show-code code").textContent==="032134"'));
    await pressVisible(fresh, ".personal-area .change-code");
    await field(fresh, ".code-editor input", "007026");
    await click(fresh, "Save new password");
    await fresh.waitFor('!document.querySelector(".code-editor") && !!document.querySelector(".copy-both:enabled")', "rotated", 8000);
    assert.ok(await fresh.evaluate('document.querySelector(".fixed-url").value') === emailURL);
    const verify = await newTab(sender.browser, emailURL, 'localStorage.setItem("relayium-lang","zh")');
    await field(verify, ".personal-password", "032134");
    await click(verify, "继续");
    await wait(verify, ".collection [role=alert]");
    await field(verify, ".personal-password", "007026");
    await click(verify, "继续");
    await wait(verify, ".guest-notice");
    assert.ok(await verify.evaluate('document.querySelector(".guest-notice").innerText.includes("能解密")'));
    const rows = await fresh.evaluate('[...document.querySelectorAll(".receipt")].map(el=>({id:el.dataset.file,trip:el.innerText.includes("School trip")}))');
    assert.ok(!rows.some(row => row.id === priorFile));
    assert.ok(await fresh.evaluate(`[...document.querySelectorAll(".receipt")].every(card =>
      [...card.querySelectorAll("button")].some(b => b.innerText.trim() === "Download" && b.getClientRects().length && !b.disabled)
      && !card.querySelector("li"))`), "Every receipt offers Download before review");
    await fresh.evaluate(`(() => {
      const mark = document.querySelector(".receipt select");
      mark.value = "read";
      mark.dispatchEvent(new Event("change", {bubbles:true}));
    })()`);
    await fresh.waitFor('document.querySelector(".receipt select:enabled")?.value === "read"', "marked read", 8000);
    await click(fresh, "Refresh");
    await fresh.evaluate('window.failList = true');
    await click(fresh, "Download");
    await fresh.waitFor('document.body.innerText.includes("Could not verify the file list")', "invalid list refused", 8000);
    assert.deepEqual(await fresh.evaluate("[window.__e2e.opens, window.blobs]"), [0, 0]);
    await fresh.evaluate('window.failList = false; window.holdList = true');
    await click(fresh, "Download");
    await fresh.waitFor("window.waiting", "list pending", 8000);
    await click(fresh, "Stop verifying");
    await wait(fresh, ".receipt select:enabled");
    assert.deepEqual(await fresh.evaluate("[window.__e2e.opens, window.blobs]"), [0, 0]);
    await fresh.evaluate('window.holdList = false');
    await save(fresh, rows.find(row => row.trip)?.id, "Password link");
    await save(fresh, rows.find(row => !row.trip && row.id !== priorFile)?.id, "Account submission");
    const previousDocument = await fresh.evaluate("performance.timeOrigin");
    await fresh.send("Page.reload");
    await fresh.waitFor('performance.timeOrigin !== ' + previousDocument + ' && document.querySelectorAll(".receipt").length === 2', "receipts after reload", 8000);
    assert.deepEqual(await fresh.evaluate("[window.__e2e.opens, window.blobs]"), [0, 0]);
    await fresh.evaluate('Object.defineProperty(navigator, "userActivation", {configurable:true, value:{isActive:false}}); true');
    await click(fresh, "Download");
    await fresh.waitFor('document.querySelector(".receipt [role=status]")?.textContent.includes("Click Download again")', "expired gesture", 8000);
    assert.deepEqual(await fresh.evaluate("[window.__e2e.opens, window.blobs]"), [0, 0]);
    await fresh.evaluate('delete navigator.userActivation');
    console.log("Independent sign-in restored only current links and files. Fixed code rotation and guest disclosure verified.");
    // Changing an upload password is an owner operation. It does not need
    // to reveal the current password or download the receiving key first.
    const offlineKey = await newTab(two.browser, base + "/collect", boot + `
      const realFetch = window.fetch.bind(window);
      window.fetch = (url, init) => url === "/api/collections/account-keys"
        ? Promise.resolve(new Response(null, {status:503})) : realFetch(url, init);
    `);
    await wait(offlineKey, ".personal-area .missing-keys .change-code");
    assert.ok(await offlineKey.evaluate('!document.querySelector(".personal-area .show-code,.personal-area .copy-password,.personal-area .restore-keys")'));
    await pressVisible(offlineKey, ".personal-area .change-code");
    await field(offlineKey, ".personal-area .code-value", "009041");
    await pressVisible(offlineKey, ".personal-area .code-editor .primary");
    await wait(offlineKey, ".personal-area .missing-keys .change-code");
    await offlineKey.waitFor('document.body.innerText.includes("Upload password changed")', "password saved", 6000);
    const confirmed = await newTab(two.browser, base + "/collect", boot);
    await wait(confirmed, ".personal-area .show-code");
    assert.ok(await confirmed.evaluate('document.querySelector(".personal-area .show-code").getAttribute("aria-pressed")==="false"'));
    await pressVisible(confirmed, ".personal-area .show-code");
    assert.ok(await confirmed.evaluate('document.querySelector(".personal-area .show-code code").textContent==="009041"'));
    assert.equal(await confirmed.evaluate('document.querySelector(".personal-area .fixed-url").value'), emailURL);
    console.log("Password reset kept the verified URL even with the key service unavailable in that browser.");
    await fresh.evaluate('fetch("/api/auth/logout", {method:"POST"}).then(r=>r.ok)');
    const after = await newTab(two.browser,base+"/collect",boot);
    await wait(after, ".welcome");
    assert.ok(await after.evaluate('!document.querySelector(".fixed-url,.receipt,.copy-password")'));
  } finally {
    await Promise.all([one?.close(), two?.close(), sender?.close()]);
  }
}

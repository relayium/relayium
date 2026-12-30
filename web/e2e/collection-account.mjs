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
  await onReceipt("Review files");
  await onReceipt("Save files");
  await page.waitFor("window.__e2e.closed", "download", 8000);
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
    return newTab(browser, base + "/collect", boot + SAVE_STUB);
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
    await wait(page, ".review-previous");
    assert.ok(await page.evaluate('!document.querySelector(".link-history").open && !document.querySelector(".random-area article") && document.querySelector(".link-capacity").innerText.includes("1/")'));
    await pressVisible(page, ".link-history summary");
    await wait(page, ".previous-links .fixed-url");
    assert.ok(await page.evaluate('document.querySelectorAll(".previous-links article").length===2'));
    await pressVisible(page, ".previous-links .restore-keys");
    await page.waitFor('document.activeElement?.tagName === "SUMMARY"', "restore panel", 3000);
    await pressVisible(page, ".link-history summary");
    console.log("No owner tools before consent, after deferral, on reopening or after failure. Legacy links available after approval.");
    two = await launchBrowser({debugPort:19074});
    const lost = await login(two.browser);
    await setWideViewport(lost, 320, 820);
    await pressVisible(lost, ".review-previous");
    await wait(lost, ".replace-email");
    await fits(lost, "Previous links without keys");
    assert.ok(await lost.evaluate('document.querySelectorAll(".previous-links .restore-keys").length===1 && !document.querySelector(".migrate-account,.copy-password")'));
    await pressVisible(lost, ".replace-email summary");
    await pressVisible(lost, ".replace-email button");
    await wait(lost, "#confirm-modal-msg");
    assert.ok(await lost.evaluate('document.querySelector("#confirm-modal-msg").innerText.includes("cannot be undone")'));
    await pressVisible(lost, ".modal .btn-ghost");
    assert.ok(await lost.evaluate('fetch("/api/collections").then(r=>r.json()).then(d=>d.links.some(l=>l.personal && l.state==="open" && !l.accountManaged))'));
    await pressVisible(lost, ".replace-email button");
    await pressVisible(lost, ".modal .btn-primary");
    await wait(lost, ".personal-area .code-value");
    await lost.waitFor('document.activeElement?.matches(".personal-area .code-value")', "new password focus", 3000);
    await two.close();
    two = undefined;
    await click(page, "Refresh");
    await wait(page, ".personal-area .code-value");
    await pressVisible(page, ".link-history summary");
    await wait(page, ".previous-links article input[readonly]");
    const migrateRandom = ".previous-links article:has(input[readonly]) .migrate-account";
    await wait(page, migrateRandom);
    await pressVisible(page, migrateRandom);
    await wait(page, "#confirm-modal-msg");
    assert.ok(await page.evaluate('document.querySelector("#confirm-modal-msg").innerText.includes("past and future")'));
    await pressVisible(page, ".modal .btn-ghost");
    await wait(page, ".migrate-account");
    assert.ok(await page.evaluate('!document.querySelector("article .access-mode")'));
    await pressVisible(page, migrateRandom);
    await pressVisible(page, ".modal .btn-primary");
    await wait(page, ".random-area article .access-mode");
    console.log("Local agreement does not authorize custody. Both languages, explicit migration and cancellation verified.");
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
    await fresh.waitFor('document.querySelectorAll(".random-area article input[readonly]").length === 2 && document.querySelectorAll(".receipt").length === 3', "new login", 9000);
    await fits(fresh, "Signed-in browser");
    assert.ok(await fresh.evaluate('!document.querySelector(".agreement,.restore-keys,.migrate-account")'));
    assert.ok(await fresh.evaluate('document.querySelector(".fixed-url").value') === emailURL);
    const urls = await fresh.evaluate('[...document.querySelectorAll(".random-area article input[readonly]")].map(el=>el.value)');
    assert.ok(urls.includes(randomURL) && urls.includes(previous));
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
    await save(fresh, priorFile, "Before migration");
    await save(fresh, rows.find(row => row.trip)?.id, "Password link");
    await save(fresh, rows.find(row => !row.trip && row.id !== priorFile)?.id, "Account submission");
    console.log("Independent sign-in restored all three links and original files. Fixed code rotation and guest disclosure verified.");
    await fresh.evaluate('fetch("/api/auth/logout", {method:"POST"}).then(r=>r.ok)');
    const after = await newTab(two.browser,base+"/collect",boot);
    await wait(after, ".welcome");
    assert.ok(await after.evaluate('!document.querySelector(".fixed-url,.receipt,.copy-password")'));
  } finally {
    await Promise.all([one?.close(), two?.close(), sender?.close()]);
  }
}

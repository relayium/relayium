// Real Chrome profile, OPFS, Web Locks, encryption and tab teardown. The
// synthetic endpoint commits only a partial PATCH and loses its reply.
import assert from "node:assert/strict";
import { createServer } from "vite";
import { launchBrowser, newTab } from "./harness.mjs";

const server = await createServer({ server: { host: "127.0.0.1", port: 0 }, appType: "custom" });
server.middlewares.use((req, res) => {
  res.setHeader("Content-Type", "text/html");
  res.end("<title>recovery</title>");
});
await server.listen();
let chrome;
try {
  chrome = await launchBrowser({ debugPort: 19428 });
  const { browser } = chrome;
  const open = async () => {
    const tab = await newTab(browser, server.resolvedUrls.local[0], "");
    await tab.waitFor("document.title === 'recovery'");
    return tab;
  };
  const first = await open();
  await first.evaluate(`(async () => {
    const {uploadRecoverableShare} = await import('/src/lib/stored-file.ts');
    window.fetch = async (url, req) => {
      if (req.method === 'POST') return Response.json({uploadId:'fixture',chunkSize:262144});
      localStorage.setItem('prefix', JSON.stringify([...req.body.slice(37, 137)]));
      return new Promise(() => {});
    };
    void uploadRecoverableShare([new File([new Uint8Array(700000)], 'a')],
      {burnAfterRead:false, ttl:3600}, () => {}, new AbortController().signal, 'a');
  })()`);
  await first.waitFor("!!localStorage.getItem('prefix')");
  await browser.send("Target.closeTarget", {targetId:first.targetId});
  const second = await open();
  assert.equal(await second.evaluate(`(async () => {
    const {uploadRecoverableShare} = await import('/src/lib/stored-file.ts');
    const {pendingShare,forgetShare} = await import('/src/lib/upload-recovery.ts');
    const saved = pendingShare('a');
    if (pendingShare('b')) return false;
    let received=37, final=0, valid=true, overshoot=true;
    window.fetch = async (url, req) => {
      if (url.endsWith('/fixture/finalize')) {
        final++;
        return Response.json({id:'finished',expiresAt:1234});
      }
      if (url !== '/api/uploads/fixture') throw Error('unexpected init');
      if (!req.method) return Response.json({received:overshoot ? saved.size : received});
      if (overshoot || !req.headers['Content-Range'].startsWith('bytes '+received+'-')) valid=false;
      if (received===37 && JSON.stringify([...req.body.slice(0,100)])!==localStorage.getItem('prefix')) valid=false;
      received+=req.body.length;
      return Response.json({received});
    };
    const run = () => uploadRecoverableShare([], {burnAfterRead:false,ttl:3600},
      () => {}, new AbortController().signal,'a',saved.file);
    if (await run().then(()=>true,()=>false)) return false;
    overshoot=false;
    const dir=await (await navigator.storage.getDirectory()).getDirectoryHandle('relayium.share-recovery.v1');
    const handle=await dir.getFileHandle(saved.file);
    const original=new Uint8Array(await (await handle.getFile()).arrayBuffer());
    const flip=async () => {
      original[original.length-1]^=1;
      const writer=await handle.createWritable();
      await writer.write(original);
      await writer.close();
    };
    await flip();
    if (await run().then(()=>true,()=>false) || received!==37 || final) return false;
    await flip();
    const out=await run();
    forgetShare(saved.file);
    return valid && out.key===saved.key && out.id==='finished' && final===1 &&
      received===saved.size && !pendingShare('a');
  })()`), true);
  console.log("Chrome close/reopen, account isolation, offset bound, damaged copy refusal, exact ciphertext and finalization passed");
} finally {
  await chrome?.close();
  await server.close();
}

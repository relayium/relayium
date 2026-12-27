<script lang="ts">
  import { onMount, onDestroy } from "svelte";
  import { lang } from "./i18n.svelte";
  import { recoveryAvailable } from "./upload-recovery";
  import { checkedSender, sweepGuest, RecoverySpace, guestOffer, discardGuest, type GuestOffer, CollectionLimit, openInvite, parseInvite, prepare, selectionSize, size, submit,
    type Invite, type SubmissionStage } from "./collection";
  import { holdCollection } from "./collection-activity.svelte";
  import { filesFromDataTransfer, hasFiles, pickedFromInput, type PickedFile } from "./drag";
  import { folderUploadSupported } from "./platform";
  import { UploadError, type UploadProgress } from "./stored-file";
  import "./collection.css";

  const zh = $derived(lang() === "zh");
  let password = $state("");
  let name = $state(""), contact = $state(""), note = $state("");
  let address = $state<ReturnType<typeof parseInvite>>();
  let info = $state<Invite>();
  let files = $state.raw<PickedFile[]>([]);
  let error = $state(""), challenge = $state(false);
  let busy = $state(false), scanning = $state(false), dragging = $state(false);
  let progress = $state.raw<UploadProgress>();
  let stage = $state<SubmissionStage>("preparing");
  let recover = $state(false), pending = $state<GuestOffer>();
  const supported = recoveryAvailable() && typeof indexedDB !== "undefined";
  let reference = $state("");
  let done = $state(false);
  let filePicker = $state<HTMLInputElement>();
  let directoryPicker = $state<HTMLInputElement>();
  let upload = $state<AbortController>();
  const total = $derived(selectionSize(files).plain);
  const percent = $derived(progress?.total ? Math.min(99, Math.floor(progress.sent * 100 / progress.total)) : 0);
  const caption = $derived(stage === "finishing" ? (zh ? "正在确认提交" : "Confirming submission")
    : stage === "reconnecting" ? (zh ? "正在恢复传输" : "Reconnecting")
    : stage === "preparing" ? (zh ? "正在加密" : "Encrypting") : (zh ? "正在上传" : "Uploading"));

  function message(e: unknown) {
    if (e instanceof RecoverySpace || (e instanceof DOMException && e.name === "QuotaExceededError"))
      return zh ? "本机可用空间不足。请释放空间，或取消勾选暂存后重新提交。" : "Insufficient local storage. Free space or turn off recovery and submit again.";
    if (e instanceof CollectionLimit)
      return e.reason === "frozen" ? (zh ? "收件人已暂时冻结此地址，请稍后再试。" : "This address is temporarily frozen. Try again later.")
        : e.reason === "busy" ? (zh ? "收件人正在接收其他文件，请稍后重试。" : "The recipient has other uploads in progress. Try again shortly.")
        : (zh ? "此地址暂时没有剩余额度，请联系收件人。" : "This address is at its limit. Contact the recipient.");
    if (e instanceof UploadError) {
      if (e.status === 410 || e.status === 404) return zh ? "收件地址已失效或暂停。请联系收件人。" : "This address is inactive. Contact the recipient.";
      if (e.status === 401) return zh ? "密码不正确或已更换。请向收件人确认。" : "Check the current code with the recipient.";
      if (e.status === 429) return zh ? "当前额度已满或尝试次数过多，请稍后再试。" : "Limit reached or too many attempts. Try again later.";
      if (e.status === 413) return zh ? "可用额度不足，请减少文件后再试。" : "The available limit is too low. Try fewer files.";
    }
    return zh ? "连接中断，请检查网络后重试。" : "Check your connection and try again.";
  }
  async function unlock(silent = false) {
    if (!address || busy) return;
    busy = true; error = "";
    try { info = await openInvite(address.token, password, address.key); }
    catch (e) {
      const denied = e instanceof UploadError && e.status === 401;
      if (denied) challenge = true;
      if (!silent || !denied) error = message(e);
    } finally { busy = false; }
  }
  onMount(() => { void enter(); });
  async function enter() {
    try {
      address = parseInvite(location.pathname, location.hash);
      challenge = address.fixed;
      if (supported) {
        busy = true;
        await sweepGuest().catch(() => {});
        pending = await guestOffer(address.token).catch(() => undefined);
        busy = false;
      }
      if (!pending && !address.fixed) void unlock(true);
    } catch (e) { error = message(e); }
  }
  onDestroy(() => upload?.abort());

  function append(picked: PickedFile[]) {
    if (!info) return;
    const list = [...files, ...picked];
    const { plain, wire } = selectionSize(list);
    error = "";
    if (!picked.length || !plain) error = zh ? "请至少选择一个有内容的文件。" : "Choose at least one nonempty file.";
    else if (list.length > info.files) {
      const over = list.length - info.files;
      error = zh ? "超出 " + over + " 个文件，文件夹内的文件会逐个计数。" : "Over the limit by " + over + " file(s). Each file in a folder counts.";
    } else if (plain > info.remaining) {
      const extra = size(plain - info.remaining);
      error = zh ? "超出可提交大小 " + extra + "，请减少文件。" : "Over the available size by " + extra + ". Choose fewer files.";
    } else if (info.maxWire !== undefined && wire > info.maxWire) {
      error = zh ? "加密后超出传输上限，请减少文件。" : "The encrypted batch is too large. Choose fewer files.";
    } else {
      try { prepare(list, info); files = list; }
      catch { error = zh ? "文件名重复、无效或清单过长。" : "Duplicate or invalid name, or the file list is too long."; }
    }
  }
  function choose(input: HTMLInputElement) {
    if (!info || busy || !input.files?.length) return;
    append(pickedFromInput(input.files));
    input.value = "";
  }
  async function drop(e: DragEvent) {
    dragging = false;
    if (!e.dataTransfer || !hasFiles(e.dataTransfer.types)) return;
    e.preventDefault();
    if (!info || busy || done) return;
    busy = scanning = true;
    try { append(await filesFromDataTransfer(e.dataTransfer)); }
    catch { error = zh ? "读取文件夹失败，请重新选择。" : "Could not read that folder. Choose it again."; }
    finally { busy = scanning = false; }
  }

  async function send() {
    if (done || !address || busy || (!pending && (!info || !total))) return;
    error = ""; busy = true; progress = undefined; stage = "preparing";
    upload = new AbortController();
    const release = holdCollection();
    try {
      const sender = { name:name.trim(), contact:contact.trim(), note:note.trim() };
      if (!pending && (sender.name || sender.contact || sender.note) && !checkedSender(sender)) {
        error = zh ? "请移除留言中的特殊控制字符。" : "Remove control characters from your message.";
        return;
      }
      reference = await submit(address.token, password, info, files, upload.signal, p => progress = p, phase => stage = phase, recover, pending, sender);
      done = true; password = ""; name = contact = note = ""; files = []; pending = undefined;
    } catch (e) {
      if (recover || pending) pending = await guestOffer(address.token).catch(() => pending);
      if (pending) {
        files = []; password = ""; info = undefined;
        error = upload.signal.aborted ? (zh ? "传输已暂停。" : "Upload paused.") :
          (zh ? "未完成。请检查网络、地址有效期及其他标签页后继续。" : "Check the network, address expiry and other tabs before continuing.");
        return;
      }
      error = upload.signal.aborted ? (zh ? "已取消" : "Cancelled") :
        (stage as SubmissionStage) === "finishing" && !(e instanceof UploadError)
          ? (zh ? "提交结果未确认，请先向收件人核对。" : "Delivery unconfirmed. Check with the recipient before retrying.") : message(e);
      if (e instanceof UploadError && [401, 410].includes(e.status)) {
        info = undefined; password = ""; challenge = e.status === 401 || address.fixed;
      }
    } finally { release(); busy = false; upload = undefined; }
  }
</script>

<svelte:window ondrop={drop}
  ondragover={e => { if (hasFiles(e.dataTransfer?.types)) { e.preventDefault(); dragging = !busy; } }}
  ondragleave={e => { if (!e.relatedTarget) dragging = false; }} />

<section class="collection page-enter">
  <header class="ui-page-head">
    <h1>{zh ? "提交文件" : "Send files"}</h1>
    <p class="tagline">{zh ? "无需登录。文件在本机加密，只有收件人能打开。" : "No account needed. Files are encrypted here for the recipient."}</p>
  </header>
  {#if error}<p role="alert">{error}</p>{/if}
  {#if done}
    <div class="box" role="status">
      <h2>{zh ? "提交成功" : "Files submitted"}</h2>
      {#if reference}
        <p>{zh ? "回执编号" : "Reference"} <code>{reference}</code></p>
        <small>{zh?"可把编号告诉收件人，方便核对。凭编号无法下载文件。":"Share this reference with the recipient to identify the batch. It cannot download files."}</small>
      {/if}
      <p>{zh ? "收件人现在可以查看这批文件。你可以关闭当前页面。" : "The recipient can now review your files. You can close this page."}</p>
    </div>
  {:else if pending}
    {@const item = pending}
    <div class="box resume">
      {#if item.expired}
        <h2>{zh ? "上次上传已失效" : "Upload expired"}</h2>
        <p>{zh ? "请清除本机暂存，重新选择文件。已完成的提交不受影响。" : "Clear the temporary copy to choose files again. Completed submissions are unaffected."}</p>
        <button class="primary" disabled={busy} onclick={async () => {
          if (!address || busy) return;
          busy=true;
          try {
            await discardGuest(address.token,item);
            pending=undefined; info=undefined; files=[]; password=""; error=""; busy=false;
            await enter();
          } catch { error=zh?"请先关闭其他传输页面。":"Close other upload tabs first."; }
          finally {busy=false;}
        }}>{zh?"清除并重新选文件":"Clear and choose files again"}</button>
      {:else}
      <h2>{zh ? "继续上次的提交" : "Resume your submission"} · {size(item.bytes)}</h2>
      <p>{zh ? "密文已保存在此浏览器。空闲约一小时、地址关闭或 PIN 更换后，传输可能失效。" : "An encrypted copy is stored in this browser. The upload can expire after an idle hour, address closure or PIN rotation."}</p>
      {#if upload}
        <progress value={percent} max="100" aria-label={caption}></progress>
        <span role="status">{caption} · {percent}%</span>
        <button disabled={stage === "finishing"} onclick={() => upload?.abort()}>{zh ? "暂停" : "Pause"}</button>
      {:else}
        <div class="actions">
          <button class="primary" disabled={busy} onclick={send}>{item.finishing ? (zh ? "确认上次结果" : "Check previous result") : (zh ? "继续上传" : "Resume upload")}</button>
          <button disabled={busy} onclick={async () => {
            if (!address || !confirm(zh ? "清除后无法继续上传。已完成的提交不会被撤回。确定清除？" : "You cannot resume after clearing. Completed submissions cannot be recalled. Clear this task?")) return;
            busy = true;
            try {
              await discardGuest(address.token,item);
              pending = undefined; error = ""; busy = false; await enter();
            } catch { error = zh ? "请先关闭其他传输页面。" : "Close other upload tabs first."; }
            finally { busy = false; }
          }}>{zh ? "清除本机任务" : "Discard local task"}</button>
        </div>
      {/if}
      {/if}
    </div>
  {:else if info}
    <div class="box">
      {#if info.style && (info.style.brand || info.style.welcome)}
        <div class="collection-brand" data-theme={info.style.theme}>
          {#if info.style.brand}<strong><bdi>{info.style.brand}</bdi></strong>{/if}
          {#if info.style.welcome}<p class="note"><bdi>{info.style.welcome}</bdi></p>{/if}
        </div>
      {/if}
      <h2>{info.title}</h2>
      {#if info.description}<p class="note">{info.description}</p>{/if}
      {#if !address?.fixed}<small>{zh ? "截止时间 " : "Closes "}{new Date(info.expires * 1000).toLocaleString()}</small>{/if}
      <div class="drop-area" class:dragging>
        <strong>{files.length}/{info.files}{zh ? " 个文件" : " files"} · {size(total)} / {size(info.remaining)}</strong>
        <div class="actions">
          <input hidden type="file" multiple bind:this={filePicker} onchange={e => choose(e.currentTarget)} />
          <input hidden type="file" multiple webkitdirectory bind:this={directoryPicker} onchange={e => choose(e.currentTarget)} />
          <button disabled={busy} onclick={() => filePicker?.click()}>{zh ? "选择文件" : "Choose files"}</button>
          {#if folderUploadSupported}<button disabled={busy} onclick={() => directoryPicker?.click()}>{zh ? "选择文件夹" : "Choose folder"}</button>{/if}
        </div>
        {#if scanning}<small role="status">{zh ? "正在读取文件夹…" : "Reading folder…"}</small>
        {:else}<small class="drag-note">{zh ? "也可将文件或文件夹拖到这里" : "Or drop files or folders here"}</small>{/if}
      </div>
      {#if files.length}
        <details class="sender-note">
          <summary>{zh ? "给收件人留言（选填）" : "Message to recipient (optional)"}</summary>
          <small>{zh ? "仅随文件清单一起加密。请勿填写密码或 PIN。" : "Encrypted with the file list. Do not include passwords or PINs."}</small>
          <div class="fields">
            <label>{zh ? "称呼" : "Name"}<input disabled={busy} maxlength="60" autocomplete="off" bind:value={name} /></label>
            <label>{zh ? "联系方式" : "Contact"}<input disabled={busy} maxlength="120" autocomplete="off" bind:value={contact} /></label>
          </div>
          <label>{zh ? "留言" : "Message"}<textarea disabled={busy} maxlength="500" rows="2" bind:value={note}></textarea></label>
        </details>
        {#if supported}
          <label class="check"><input type="checkbox" class="resume-choice" bind:checked={recover} disabled={busy} />
            {zh ? "允许在本机暂存密文，上传时关页后可用原链接继续" : "Keep an encrypted copy for recovery from this link after closing the tab"}
          </label>
          {#if recover}<small>{zh ? "需额外空间。加密完成后方可续传，请勿在公用设备开启。完成或手动清除后删除。再次访问时清理超过 24 小时的暂存，服务端空闲约 1 小时后可能失效。" : "Requires free space. Resume is available after encryption. Avoid shared devices. Cleared on success, discard or next visit after 24 hours. Server sessions may expire after an hour idle."}</small>{/if}
        {/if}
        <ul>{#each files as item,i}
          <li class="line"><bdi>{item.path ?? item.file.name}</bdi>
            <small>{size(item.file.size)}</small>
            <button disabled={busy} onclick={() => {files = files.filter((_, j) => i !== j); error = "";}}>{zh ? "移除" : "Remove"}</button>
          </li>
        {/each}</ul>
        {#if upload}
          <progress value={percent} max="100" aria-label={caption}></progress>
          <div class="line">
            <span role="status">{caption} · {percent}%
              {#if stage === "sending" && progress?.rate}
                · {size(Math.round(progress.rate))}/s
                {#if progress.etaMs && progress.etaMs >= 1000}
                  · {zh ? "预计剩余 " : "About "}{Math.ceil(progress.etaMs/1000)}{zh ? " 秒" : " s left"}
                {/if}
              {/if}
            </span>
            <button disabled={stage === "finishing"} onclick={() => upload?.abort()}>{recover && stage !== "preparing" ? (zh ? "暂停" : "Pause") : (zh ? "取消" : "Cancel")}</button>
          </div>
        {:else}
          <div class="actions">
            <button class="primary" disabled={!total || busy} onclick={send}>{zh ? "加密并提交" : "Encrypt and submit"} · {size(total)}</button>
            <button disabled={busy} onclick={() => {files = []; error = "";}}>{zh ? "清空" : "Clear"}</button>
          </div>
        {/if}
      {/if}
      <small>{zh ? "请确认这是你认识的收件人。提交后无法查看或撤回文件。" : "Check that you trust the recipient. You cannot view or recall files after sending."}</small>
    </div>
  {:else if address && challenge}
    <form class="box" onsubmit={e => {e.preventDefault(); void unlock();}}>
      {#if address.fixed}
        <label>{zh ? "收件人提供的 6 位 PIN" : "6-digit PIN from the recipient"}
          <input type="password" inputmode="numeric" pattern={"[0-9]{6}"} maxlength="6" autocomplete="one-time-code" bind:value={password} required />
        </label>
      {:else}
        <label>{zh ? "收集密码" : "Collection password"}<input type="password" maxlength="72" autocomplete="off" required bind:value={password} /></label>
      {/if}
      <button class="primary" disabled={busy}>{zh ? "继续" : "Continue"}</button>
    </form>
  {:else if busy}
    <p role="status">{zh ? "正在检查收件地址…" : "Checking address…"}</p>
  {:else if address}
    <button onclick={() => unlock()}>{zh ? "重试" : "Retry"}</button>
  {/if}
</section>

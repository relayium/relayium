<script lang="ts">
  import { onMount, onDestroy } from "svelte";
  import { lang } from "./i18n.svelte";
  import { CollectionLimit, openInvite, parseInvite, prepare, selectionSize, size, submit,
    type Invite, type SubmissionStage } from "./collection";
  import { holdCollection } from "./collection-activity.svelte";
  import { filesFromDataTransfer, hasFiles, pickedFromInput, type PickedFile } from "./drag";
  import { folderUploadSupported } from "./platform";
  import { UploadError, type UploadProgress } from "./stored-file";
  import "./collection.css";

  const zh = $derived(lang() === "zh");
  let password = $state("");
  let address = $state<ReturnType<typeof parseInvite>>();
  let info = $state<Invite>();
  let files = $state.raw<PickedFile[]>([]);
  let error = $state(""), challenge = $state(false);
  let busy = $state(false), scanning = $state(false), dragging = $state(false);
  let progress = $state.raw<UploadProgress>();
  let stage = $state<SubmissionStage>("preparing");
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
    if (e instanceof CollectionLimit)
      return e.reason === "busy" ? (zh ? "收件人正在接收其他文件，请稍后重试。" : "The recipient has other uploads in progress. Try again shortly.")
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
  onMount(() => {
    try {
      address = parseInvite(location.pathname, location.hash);
      challenge = address.fixed;
      if (!address.fixed) void unlock(true);
    } catch (e) { error = message(e); }
  });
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
    if (!info || !address || busy || !total) return;
    error = ""; busy = true; progress = undefined; stage = "preparing";
    upload = new AbortController();
    const release = holdCollection();
    try {
      await submit(address.token, password, info, files, upload.signal, p => progress = p, phase => stage = phase);
      done = true; password = ""; files = [];
    } catch (e) {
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
      <p>{zh ? "收件人现在可以查看这批文件。你可以关闭当前页面。" : "The recipient can now review your files. You can close this page."}</p>
    </div>
  {:else if info}
    <div class="box">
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
            <button disabled={stage === "finishing"} onclick={() => upload?.abort()}>{zh ? "取消" : "Cancel"}</button>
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

<script lang="ts">
  import { onMount, onDestroy } from "svelte";
  import { lang } from "./i18n.svelte";
  import { openInvite, parseInvite, prepare, size, submit, type Invite } from "./collection";
  import { folderUploadSupported } from "./platform";
  import { UploadError } from "./stored-file";
  import "./collection.css";

  const zh = $derived(lang() === "zh");
  let password = $state("");
  let address = $state<ReturnType<typeof parseInvite>>();
  let info = $state<Invite>();
  let files = $state.raw<File[]>([]);
  let error = $state("");
  let busy = $state(false);
  let progress = $state(0);
  let done = $state(false);
  let filePicker = $state<HTMLInputElement>();
  let directoryPicker = $state<HTMLInputElement>();
  let upload = $state<AbortController>();
  const total = $derived(files.reduce((n, f) => n + f.size, 0));

  function message(e: unknown) {
    if (e instanceof UploadError) {
      if (e.status === 410 || e.status === 404) return zh ? "收件地址已失效或暂停。请联系收件人。" : "This address is inactive. Contact the recipient.";
      if (e.status === 401) return zh ? "密码不正确或已更换。请向收件人确认。" : "Check the current code with the recipient.";
      if (e.status === 429) return zh ? "当前额度已满或尝试次数过多，请稍后再试。" : "Limit reached or too many attempts. Try again later.";
      if (e.status === 413) return zh ? "文件数量或大小超限。请减少文件后再试。" : "Too many files or too much data. Choose fewer files.";
    }
    return zh ? "未能确认提交结果，请先向收件人确认再重试。" : "Delivery unconfirmed. Check with the recipient before retrying.";
  }
  async function unlock(silent = false) {
    if (!address || busy) return;
    busy = true; error = "";
    try { info = await openInvite(address.token, password, address.key); }
    catch (e) {
      if (!silent || !(e instanceof UploadError && e.status === 401)) error = message(e);
    } finally { busy = false; }
  }
  onMount(() => {
    try {
      address = parseInvite(location.pathname, location.hash);
      if (!address.fixed) void unlock(true);
    } catch (e) { error = message(e); }
  });
  onDestroy(() => upload?.abort());

  function choose(input: HTMLInputElement) {
    if (!info || !input.files?.length) return;
    const picked = [...files, ...Array.from(input.files)];
    input.value = ""; error = "";
    try { prepare(picked, info); files = picked; }
    catch (e) {
      error = e instanceof UploadError ? message(e) : (zh ? "文件名重复、无效或清单过长。" : "Duplicate or invalid name, or the file list is too long.");
    }
  }
  async function send() {
    if (!info || !address || busy) return;
    error = ""; busy = true; progress = 0;
    upload = new AbortController();
    try {
      await submit(address.token, password, info, files, upload.signal, p => progress = Math.min(99, Math.round(100 * p.sent / p.total)));
      progress = 100; done = true; password = ""; files = [];
    } catch (e) {
      error = upload.signal.aborted ? (zh ? "已取消" : "Cancelled") : message(e);
      if (e instanceof UploadError && [401, 410].includes(e.status)) { info = undefined; password = ""; }
    } finally { busy = false; upload = undefined; }
  }
</script>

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
      <p>{zh ? "每次最多 " + info.files + " 个文件，本次可提交 " + size(info.remaining) : "Up to " + info.files + " files · " + size(info.remaining) + " available"}</p>
      <div class="actions">
        <input hidden type="file" multiple bind:this={filePicker} onchange={e => choose(e.currentTarget)} />
        <input hidden type="file" multiple webkitdirectory bind:this={directoryPicker} onchange={e => choose(e.currentTarget)} />
        <button disabled={busy} onclick={() => filePicker?.click()}>{zh ? "选择文件" : "Choose files"}</button>
        {#if folderUploadSupported}<button disabled={busy} onclick={() => directoryPicker?.click()}>{zh ? "选择文件夹" : "Choose folder"}</button>{/if}
      </div>
      {#if files.length}
        <ul>{#each files as file,i}
          <li class="line"><bdi>{file.webkitRelativePath || file.name}</bdi>
            <small>{size(file.size)}</small>
            <button disabled={busy} onclick={() => files = files.filter((_, j) => i !== j)}>{zh ? "移除" : "Remove"}</button>
          </li>
        {/each}</ul>
        {#if upload}
          <progress value={progress} max="100" aria-label={zh ? "正在上传" : "Uploading"}></progress>
          <div class="line"><span role="status">{progress}%</span><button onclick={() => upload?.abort()}>{zh ? "取消" : "Cancel"}</button></div>
        {:else}
          <button class="primary" disabled={!total} onclick={send}>{zh ? "加密并提交" : "Encrypt and submit"} · {files.length} · {size(total)}</button>
        {/if}
      {/if}
      <small>{zh ? "请确认这是你认识的收件人。提交后无法查看或撤回文件。" : "Check that you trust the recipient. You cannot view or recall files after sending."}</small>
    </div>
  {:else if address}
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
  {/if}
</section>

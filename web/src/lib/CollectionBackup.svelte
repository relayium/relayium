<script lang="ts">
  import { onDestroy } from "svelte";
  import { lang } from "./i18n.svelte";
  import { exportCollectionKeys, importCollectionKeys } from "./collection-keys";
  import type { Link } from "./collection";

  let { owner, links, restored, panel = $bindable() }: { panel?: HTMLDetailsElement; owner: string; links: Link[]; restored: () => void } = $props();
  const zh = $derived(lang() === "zh");
  let busy = $state(false), file = $state<File>(), code = $state(""), notice = $state(""), error = $state("");
  let backup = $state.raw<Awaited<ReturnType<typeof exportCollectionKeys>>>();
  let show = $state(false), url = $state("");
  let run = 0;
  let picker = $state<HTMLInputElement>();
  function clear() {
    run++;
    busy = false; show = false; code = ""; file = undefined; backup = undefined;
    notice = ""; error = "";
    if (picker) picker.value = "";
    if (url) URL.revokeObjectURL(url);
    url = "";
  }
  onDestroy(clear);

  async function create() {
    clear();
    const n = run;
    busy = true;
    try {
      const result = await exportCollectionKeys(owner, links);
      if (run !== n) return;
      if (!result) {
        error = zh ? "这个浏览器没有可备份的收件密钥。" : "No collection keys found in this browser.";
        return;
      }
      backup = result;
      url = URL.createObjectURL(result.file);
    } catch {
      if (n === run) error = zh ? "无法备份，请检查浏览器存储权限。" : "Check your browser storage permissions.";
    } finally { if (n === run) busy = false; }
  }

  async function restore() {
    if (busy || !file) return;
    const n = run;
    busy = true; notice = ""; error = "";
    try {
      const count = await importCollectionKeys(owner, links, file, code.trim());
      if (count) restored();
      if (n !== run) return;
      clear();
      notice = count ? (zh ? "已在本机恢复 " + count + " 个地址。" : "Addresses restored here: " + count)
        : (zh ? "没有需要补充的密钥。请检查备份是否包含当前地址。" : "No missing keys in this backup for current addresses.");
    } catch {
      if (n === run) error = zh ? "恢复失败。请确认网站、账号、备份文件及恢复码都匹配。" : "Check the site, account, backup file and recovery code.";
    } finally { if (n === run) busy = false; }
  }
</script>

<details bind:this={panel} class="key-panel" ontoggle={e => { if (!e.currentTarget.open) clear(); }}>
  <summary>{zh ? "备份或恢复收件密钥" : "Back up or restore collection keys"}</summary>
  {#if links.some(link => link.accountManaged)}
    <small>{zh ? "账号收件无需手动恢复。这里只备份此浏览器本地保存的密钥。" : "Account access needs no manual restore. Backups here include only keys stored in this browser."}</small>
  {/if}
  <div class="box">
    <small>{zh ? "换设备或清除站点数据前，请备份本机密钥。备份包含当前地址的密钥和临时链接凭据，不含收到的文件或密码。新增地址后需重新备份。"
      : "Back up keys before switching browsers or clearing site data. Backups include address keys and temporary invitations. They contain no submitted files or passwords. Back up again after creating another address."}</small>
    {#if backup}
      <strong>{zh ? "已包含 " + backup.count + "/" + backup.total + " 个地址的密钥" : "Keys included for " + backup.count + "/" + backup.total + " addresses"}</strong>
      <small>{zh ? "请先单独保存恢复码再收起此处。持有备份和恢复码的人可以还原临时链接和密钥。恢复码丢失后无法找回。" : "Save the code separately before closing. Anyone with both can recover your invitations and keys. Lost codes cannot be retrieved."}</small>
      <label>{zh ? "本次备份的恢复码" : "Recovery code for this backup"}
        <input class="recovery-code" readonly type={show ? "text" : "password"} autocomplete="off" value={backup.code} onfocus={e => e.currentTarget.select()} />
      </label>
      <div class="actions">
        <button onclick={() => show = !show}>{show ? (zh ? "隐藏" : "Hide") : (zh ? "显示恢复码" : "Show code")}</button>
        <button onclick={async () => {
          const n = run;
          try {
            await navigator.clipboard.writeText(backup?.code ?? "");
            if (n === run) notice = zh ? "恢复码已复制，请单独保存。" : "Code copied. Save it separately.";
          } catch { if (n === run) notice = zh ? "请手动复制。" : "Copy the code manually."; }
        }}>{zh ? "复制恢复码" : "Copy recovery code"}</button>
        <a class="backup-file" href={url} download={"relayium-keys-" + new Date().toISOString().slice(0,10) + ".rkeys"}>{zh ? "下载加密备份" : "Download encrypted backup"}</a>
        <button onclick={clear}>{zh ? "完成并清除显示" : "Done and clear"}</button>
      </div>
    {:else}
      <button disabled={busy || !links.length} onclick={create}>{zh ? "生成加密备份" : "Create encrypted backup"}</button>
      <form class="restore" onsubmit={e => {e.preventDefault(); void restore();}}>
        <div class="restore-file">
          <small>{zh ? "请在同一网站登录原账号，选择之前下载的 .rkeys 文件。" : "Sign in on the same site and account. Select your saved .rkeys file."}</small>
          <input type="file" hidden accept=".rkeys" bind:this={picker} disabled={busy}
            onchange={e => {file = e.currentTarget.files?.[0]; error = ""; notice = "";}} />
          <div class="actions">
            <button type="button" disabled={busy} onclick={() => picker?.click()}>{zh ? "选择备份文件" : "Choose backup file"}</button>
            {#if file}<bdi>{file.name}</bdi>{/if}
          </div>
        </div>
        <label>{zh ? "与备份配套的恢复码（非收件 PIN）" : "Recovery code saved with the backup"}
          <input type="password" autocomplete="off" maxlength="64" required bind:value={code} disabled={busy} />
        </label>
        <button class="primary" disabled={busy || !file || !code.trim()}>{zh ? "在这个浏览器恢复" : "Restore in this browser"}</button>
      </form>
    {/if}
    {#if error}<small role="alert">{error}</small>{/if}
    {#if notice}<small role="status">{notice}</small>{/if}
  </div>
</details>

<style>
  summary { color: var(--accent-fg); cursor: pointer; font-weight: 550; font-size: 14px; padding-block: 8px; }
  .restore { display: grid; gap: 12px; width: 100%; border-top: 1px solid var(--border); padding-top: 12px; }
  .restore-file { display: grid; gap: 8px; min-width: 0; }
  .restore input { min-width: 0; max-width: 100%; }
  .backup-file { font-size: 14px; text-decoration: underline; color: var(--accent-fg); padding: 8px; }
</style>

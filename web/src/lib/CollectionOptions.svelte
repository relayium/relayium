<script lang="ts">
  import CollectionPush from "./CollectionPush.svelte";
  import { untrack } from "svelte";
  import { lang } from "./i18n.svelte";
  import { confirmDialog } from "./confirm-dialog.svelte";
  import { collectionHistory, saveProfile, size, type Daily, type Link, type Profile } from "./collection";
  import { connectSync, disableSync, newSyncCode, syncAddresses } from "./collection-keys";

  let { owner, profile, links, browserAlerts = $bindable(), pushAlerts=$bindable(), keyVersion, restored, refresh }: {
    owner: string; profile: Profile; links: Link[]; browserAlerts: boolean; pushAlerts:boolean; keyVersion: number;
    restored: () => void; refresh: () => Promise<void>;
  } = $props();
  const zh = $derived(lang() === "zh");
  let open = $state(false), panel = $state("style"), busy = $state(false);
  let brand = $state(""), welcome = $state(""), theme = $state(""), email = $state(false);
  let code = $state(""), status = $state(""), error = $state(""), saved = $state(false);
  let historyReady = $state(false);
  let days = $state.raw<Daily[]>([]);
  let connected = $state(false), available = $state(0), retry = $state(0), syncError = $state(false);
  const total = $derived(days.reduce((s,d) => ({batches:s.batches+d.batches,files:s.files+d.files,bytes:s.bytes+d.bytes}),
    {batches:0,files:0,bytes:0}));
  const bars = $derived.by(() => {
    const today = Math.floor(Date.now()/86400000);
    const peak = Math.max(1,...days.map(d => d.batches));
    return Array.from({length:30},(_,i) => {
      const day = today-29+i;
      const count = days.find(d => d.day === day)?.batches ?? 0;
      return {date:new Date(day*86400000).toISOString().slice(0,10), count, height:count / peak * 100};
    });
  });
  const signature = $derived(JSON.stringify([profile.syncId,profile.copies,links.map(l => [l.id,l.publicKey,l.copied]),keyVersion,retry]));

  $effect(() => {
    void signature;
    const id = owner, generation = profile.syncId;
    const c = new AbortController();
    syncError = false;
    if (!generation) { connected = false; available = 0; return; }
    untrack(() => {
      syncAddresses(id,generation,links,c.signal).then(result => {
        if (c.signal.aborted) return;
        connected = !!result;
        available = result?.available ?? 0;
        if (result?.restored) restored();
        if (result?.uploaded) void refresh();
      }).catch(() => { if (!c.signal.aborted) syncError = true; });
    });
    return () => c.abort();
  });

  function choose(next: string) {
    panel = next; code = ""; saved = false; status = ""; error = "";
    brand = profile.brand; welcome = profile.welcome; theme = profile.theme; email = profile.email;
    if (next === "history") {
      historyReady = false;
      void run(async () => { days = await collectionHistory(); historyReady = true; });
    }
  }
  async function run(fn: () => Promise<void>) {
    if (busy) return;
    busy = true; error = ""; status = "";
    try { await fn(); }
    catch { error = zh ? "操作失败，请检查连接、同步码和浏览器存储权限。" : "Check your connection, sync code and browser storage."; }
    finally { busy = false; }
  }
  async function notifications() {
    await run(async () => {
      if (!browserAlerts && (typeof Notification === "undefined" || await Notification.requestPermission() !== "granted")) {
        error = zh ? "浏览器未授权通知，可在网站设置中开启。" : "Allow notifications in your browser’s site settings.";
        return;
      }
      localStorage.setItem("collect-notify:"+owner,browserAlerts ? "off" : "on");
      browserAlerts = !browserAlerts;
    });
  }
  function save() {
    void run(async () => {
      await saveProfile(owner,panel === "notice" ? {email} : { brand,welcome,theme });
      await refresh();
      status = zh ? "收件设置已保存。" : "Collection preferences saved.";
    });
  }
  async function stop() {
    if (await confirmDialog(zh ? "关闭同步并删除服务器上的加密副本？已连接设备上的本地密钥会保留。"
      : "Turn off sync and delete encrypted copies on the server? Local keys remain on connected devices.")) {
      void run(async () => { await disableSync(owner,profile.syncId); code=""; await refresh(); });
    }
  }
  const tabs = $derived([["style",zh?"收件页":"Appearance"],["notice",zh?"通知":"Alerts"],["keys",zh?"密钥同步":"Key sync"],["history",zh?"收件统计":"History"]]);
</script>

<details class="collection-options" bind:open ontoggle={e => {
  if (!e.currentTarget.open) { code = ""; saved = false; }
  else choose(panel);
}}>
  <summary>{zh ? "收件设置与统计" : "Preferences and history"}{syncError ? " · !" : ""}</summary>
  {#if open}
    <div class="box">
      <div class="actions">
        {#each tabs as item}
          <button disabled={busy} aria-pressed={panel===item[0]} onclick={() => choose(item[0])}>{item[1]}</button>
        {/each}
      </div>
      {#if panel === "style"}
        <label>{zh ? "显示名称（选填）" : "Display name (optional)"}<input maxlength="40" bind:value={brand} /></label>
        <label>{zh ? "欢迎语（选填）" : "Welcome message (optional)"}<textarea maxlength="240" bind:value={welcome}></textarea></label>
        <div class="actions">
          {#each [["",zh?"紫色":"Violet"],["ocean",zh?"蓝色":"Ocean"],["forest",zh?"绿色":"Forest"],["sunset",zh?"橙色":"Sunset"]] as item}
            <button aria-pressed={theme===item[0]} onclick={() => theme=item[0]}>{item[1]}</button>
          {/each}
        </div>
        <div class="collection-brand" data-theme={theme}>
          <strong>{brand || (zh ? "预览" : "Preview")}</strong>
          <p class="note">{welcome}</p>
        </div>
        <small>{zh ? "适用于所有地址。访客通过验证后可见，请勿填写敏感信息。" : "Shown after access checks on all addresses. Keep private details out."}</small>
        <button disabled={busy} onclick={save} class="primary">{zh ? "保存样式" : "Save appearance"}</button>
      {:else if panel === "notice"}
        {#key owner}<CollectionPush {owner} bind:connected={pushAlerts}/>{/key}
        <button onclick={notifications} disabled={busy}>{browserAlerts ? (zh ? "关闭浏览器通知" : "Turn off browser alerts") : (zh ? "开启浏览器通知" : "Enable browser alerts")}</button>
        <small>{zh ? "请保持收件页打开。切到其他标签页时提醒，后台休眠时可能延迟。" : "Keep this page open. Alerts appear in the background and may be delayed during sleep."}</small>
        {#if profile.mailAvailable || profile.email}
          <label class="check"><input type="checkbox" disabled={busy || (!profile.mailAvailable && !email)} bind:checked={email} />{zh ? "有新文件时发送邮件" : "Email me about new submissions"}</label>
          <small>{zh ? "每 15 分钟最多一封，仅包含收件页入口，不含文件名、PIN 或邀请凭据。" : "At most once per 15 minutes. No filenames, PINs or invitations."}</small>
          <button disabled={busy} onclick={save}>{zh ? "保存邮件偏好" : "Save email preference"}</button>
        {:else}
          <small>{zh ? "邮件提醒需要已验证的邮箱和已配置邮件服务的服务器。" : "Email alerts require a verified address and a configured mail server."}</small>
        {/if}
      {:else if panel === "keys"}
        {#if links.some(link => link.accountManaged)}
          <small>{zh ? "账号收件无需同步码。关闭密钥同步不会删除账号托管的密钥。" : "Account access needs no sync code. Turning off sync does not remove account-managed keys."}</small>
        {/if}
        <small>{zh ? "同步只传加密的地址密钥和临时邀请凭据。新设备需在同一网站登录并输入同步码。同步码和备份恢复码各自独立。" : "Only encrypted address keys and invitations sync. Sign in on this site and enter the sync code once per new browser. Backup codes are separate."}</small>
        {#if !profile.syncId}
          {#if !code}
            <button disabled={busy} onclick={() => code = newSyncCode()}>{zh ? "生成同步码" : "Generate sync code"}</button>
          {:else}
            <label>{zh ? "请单独保存，关闭后无法找回" : "Store securely before closing. This code cannot be recovered."}
              <input readonly autocomplete="off" class="sync-code" value={code} onfocus={e => e.currentTarget.select()} />
            </label>
            <label class="check"><input type="checkbox" bind:checked={saved} />{zh ? "已保存同步码" : "I saved my sync code"}</label>
            <button class="primary" disabled={busy || !saved} onclick={() => run(async () => {
              await connectSync(owner,"",code); code = ""; saved = false; await refresh();
            })}>{zh ? "开启自动同步" : "Enable automatic sync"}</button>
          {/if}
        {:else}
          {#if !connected}
            <label>{zh ? "输入同步码" : "Sync code"}<input class="sync-code" type="password" autocomplete="off" maxlength="64" bind:value={code} /></label>
            <button class="primary" disabled={busy || !code.trim()} onclick={() => run(async () => {
              await connectSync(owner,profile.syncId,code.trim()); code=""; retry++;
            })}>{zh ? "连接此浏览器" : "Connect this browser"}</button>
          {:else}
            <strong>{zh ? "已同步地址" : "Synced addresses"} · {available}/{links.length}</strong>
          {/if}
          {#if syncError}<small role="alert">{zh ? "同步未完成，请检查网络和密钥。" : "Sync incomplete. Check your connection and keys."}</small>{/if}
          <div class="actions">
            <button disabled={busy} onclick={() => retry++}>{zh ? "立即同步" : "Sync now"}</button>
            <button disabled={busy} onclick={stop}>{zh ? "关闭并删除同步副本" : "Disable and delete synced copies"}</button>
          </div>
        {/if}
      {:else}
        <strong>{zh ? "最近 30 天 · 按 UTC 日期" : "Last 30 days · UTC"}</strong>
        {#if !historyReady}
          <span role="status">{busy ? (zh ? "正在读取统计…" : "Loading statistics…") : (zh ? "统计暂不可用" : "Statistics unavailable")}</span>
          {#if !busy}<button onclick={() => choose("history")}>{zh ? "重试" : "Retry"}</button>{/if}
        {:else}
        <span>{total.batches}{zh ? " 批" : total.batches === 1 ? " batch" : " batches"} · {total.files}{zh ? " 个文件" : total.files === 1 ? " file" : " files"} · {size(total.bytes)}</span>
        <small>{zh ? "仅统计已完成的提交，包括之后删除和过期的文件。未保存文件名。": "Completed submissions include deleted and expired files. No filenames are retained here."}</small>
        {#if total.batches}
          <div class="trend" role="img" aria-label={zh ? "最近 30 天每日提交批次，详细数值见下表" : "Daily submissions for 30 days, details below"}>
            {#each bars as bar}
              <span class:empty={!bar.count} style:height={Math.max(3,bar.height)+"%"} title={bar.date+" · "+bar.count}></span>
            {/each}
          </div>
          <small class="line"><span>{bars[0].date}</span><span>{bars[29].date}</span></small>
        {/if}
        <ul>{#each days as day}
          <li class="line"><time>{new Date(day.day*86400000).toISOString().slice(0,10)}</time>
            <span>{day.batches}{zh ? " 批" : day.batches === 1 ? " batch" : " batches"} · {day.files}{zh ? " 个文件" : day.files === 1 ? " file" : " files"} · {size(day.bytes)}</span></li>
        {/each}</ul>
        {/if}
      {/if}
      {#if error}<small role="alert">{error}</small>{/if}
      {#if status}<small role="status">{status}</small>{/if}
    </div>
  {/if}
</details>

<style>
  .trend {display:flex;align-items:end;gap:3px;height:88px;width:100%}
  .trend span {flex:1;background:var(--accent-fg);border-radius:3px 3px 0 0}
  .trend .empty {background:var(--border)}
  summary {cursor:pointer; color:var(--accent-fg); font-size:14px; font-weight:550; padding-block:6px}
  .actions button[aria-pressed="true"] {background:var(--accent-bg);border-color:var(--accent-fg);color:var(--accent-fg)}
</style>

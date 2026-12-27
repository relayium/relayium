<script lang="ts">
  import { lang } from "./i18n.svelte";
  import { reveal, size, type Link, type Policy, type modify } from "./collection";
  let { link, owner, busy, manage, tier, policy, sharedFull }: {
    link: Link; sharedFull: boolean; owner: string; busy: boolean; tier: string; policy: Policy;
    manage: (l: Link, action: Parameters<typeof modify>[1]) => Promise<void>;
  } = $props();
  const zh = $derived(lang() === "zh");
  const full = $derived(sharedFull || link.usedCount >= Math.min(link.submissions, policy.submissions) || link.usedBytes >= Math.min(link.bytes, policy.bytes));
  const open = $derived(link.state === "open");
  const live = $derived(open || link.state === "paused");
  let box = $state<string>();
  let qr = $state(""), result = $state(""), shown = $state(false);
  let access = $state<{url: string; pin: string}>();
  let missing = $state(false);
  const copy = async (value: string) => {
    try { await navigator.clipboard.writeText(value); result = zh ? "已复制" : "Copied"; }
    catch { result = zh ? "请手动复制" : "Copy manually"; }
  };
  $effect(() => {
    if (!live) return;
    let current = true;
    reveal(owner, link).then(v => { if (current) { access = v; box = link.pinBox; missing = false; } })
      .catch(() => { if (current) { missing = true; access = undefined; } });
    return () => { current = false; };
  });
  $effect(() => {
    // Clear any visible PIN immediately on rotation.
    if (link.pinBox) { shown = false; result = ""; }
  });
  async function toggleQR(url: string) {
    if (qr) { qr = ""; return; }
    try { qr = await (await import("qrcode")).toDataURL(url, { margin: 4, width: 208 }); }
    catch { result = zh ? "请复制地址" : "Copy the address instead"; }
  }
</script>

<article class="box">
  <div class="line">
    <small>{link.fixed ? (zh ? "固定收件地址" : "Permanent address") : (zh ? "临时链接" : "Temporary link")}
      {#if !link.fixed && link.protected} · {zh ? "已设密码" : "Password protected"}{/if}
    </small>
    <strong>{!policy.enabled && live ? (zh ? "已停用" : "Disabled") : open && full ? (zh ? "额度已满" : "At limit") : open ? (zh ? "接收中" : "Open") : live ? (zh ? "已暂停" : "Paused") :
      link.state === "expired" ? (zh ? "已到期" : "Expired") : (zh ? "已关闭" : "Closed")}</strong>
  </div>
  <div class="line"><h2>{link.title}</h2><small>#{link.id.slice(-6)}</small></div>
  <small>
    {link.fixed ? (zh ? "最近 24 小时" : "Last 24 hours") : (zh ? "到期 " : "Expires ") + new Date(link.expires * 1000).toLocaleString()}
    · {Math.min(policy.files,link.files)}{zh ? " 个文件/次" : " files per submission"}
    · {link.usedCount}/{Math.min(policy.submissions, link.submissions)}{zh ? " 次" : " submissions"}
    · {link.usedFiles}{zh ? " 个文件" : " files"}
    · {size(link.usedBytes)} / {size(Math.min(policy.bytes, link.bytes))}
  </small>
  {#if live}
    {#if missing}
      <p>{zh ? "请在上方恢复密钥，或使用创建地址时的浏览器。" : "Restore a backup above or use the original browser."}</p>
    {:else if access && open && policy.enabled && box === link.pinBox}
      {@const a = access}
      <input readonly value={a.url} onfocus={e => e.currentTarget.select()} aria-label={zh ? "收件网址" : "Receiving URL"} />
      <div class="actions">
        <button class="primary" onclick={() => copy(a.url)}>{zh ? "复制地址" : "Copy address"}</button>
        <button onclick={() => toggleQR(a.url)} aria-expanded={!!qr}>{zh ? "二维码" : "QR code"}</button>
        <span role="status">{result}</span>
      </div>
      {#if qr}<img src={qr} alt={zh ? "仅包含地址的二维码" : "Address only"} width="208" height="208" />{/if}
      {#if link.fixed}
        <div class="actions">
          <code>PIN {shown ? a.pin : "••••••"}</code>
          <button disabled={busy} onclick={() => shown = !shown}>{shown ? (zh ? "隐藏" : "Hide") : (zh ? "显示 PIN" : "Show PIN")}</button>
          <button disabled={busy} onclick={() => copy(a.pin)}>{zh ? "复制 PIN" : "Copy PIN"}</button>
        </div>
        <small>{zh ? "请单独发送 PIN。" : "Share the PIN separately."}
          {link.pinUntil ? (zh ? "下次更换 " : "Next rotation ") + new Date(link.pinUntil * 1000).toLocaleString() : (zh ? "仅手动更换" : "Manual rotation")}
        </small>
      {/if}
    {/if}
    <div class="actions">
      {#if link.fixed && !missing}
        <button disabled={busy} onclick={() => manage(link,"reset")}>{zh ? "重置 PIN" : "Reset PIN"}</button>
        <button disabled={busy} onclick={() => manage(link,"weekly")}>{link.pinUntil ? (zh ? "关闭每周轮换" : "Stop weekly rotation") : (zh ? "开启每周轮换" : "Rotate weekly")}</button>
      {:else if !link.fixed && tier !== link.tier && policy.bytes > link.bytes}
        <button disabled={busy} onclick={() => manage(link,"upgrade")}>{zh ? "提升至当前套餐" : "Apply higher limits"}</button>
      {/if}
      <button disabled={busy} onclick={() => manage(link,open ? "pause" : "resume")}>{open ? (zh ? "暂停" : "Pause") : (zh ? "恢复" : "Resume")}</button>
      <button disabled={busy} onclick={() => manage(link,"close")}>{zh ? "永久关闭" : "Close permanently"}</button>
    </div>
  {/if}
</article>

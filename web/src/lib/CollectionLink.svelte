<script lang="ts">
  import CollectionCode from "./CollectionCode.svelte";
  import CollectionInvitation from "./CollectionInvitation.svelte";
  import CollectionEditor from "./CollectionEditor.svelte";
  import { lang } from "./i18n.svelte";
  import { editLink, reveal, size, type Link, type Policy, type modify } from "./collection";
  let { fresh = false, link, owner, busy, codeAvailable, recent, forget, manage, tier, policy, sharedFull, pinned, folded, toggle, change, time }: {
    fresh?: boolean; codeAvailable: boolean; recent: string; forget: () => void;
    pinned:boolean;folded:boolean;time:number;toggle:(key:"folded"|"pinned")=>void;
    change:(action:()=>Promise<unknown>,note?:string)=>Promise<void>;
    link: Link; sharedFull: boolean; owner: string; busy: boolean; tier: string; policy: Policy;
    manage: (l: Link, action: Parameters<typeof modify>[1]) => Promise<void>;
  } = $props();
  const zh = $derived(lang() === "zh");
  const full = $derived(sharedFull || link.usedCount >= Math.min(link.submissions, policy.submissions) || link.usedBytes >= Math.min(link.bytes, policy.bytes));
  const open = $derived(link.state === "open");
  const live = $derived(open || link.state === "paused");
  let editing=$state(false);
  let changing = $state(false);
  let savedRevision = $state<number>();
  async function changePassword(password: string) {
    const previous = link;
    await change(async () => {
      await editLink(previous, { title: previous.title, description: previous.description,
        rate: previous.controls?.rate ?? 0, password });
      savedRevision = previous.revision;
      changing = shown = false;
      result = "";
    }, zh ? "收件密码已更换，链接不变。" : "Upload password changed. The link stays the same.");
  }
  let qrURL = $state("");
  const frozen=$derived((link.controls?.frozen??0)>time);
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
    void link.revision; shown = changing = false; result = "";
  });
  async function shareCard(url:string){
    try{
      const canvas=document.createElement("canvas");
      canvas.width=900;canvas.height=1110;
      const context=canvas.getContext("2d")!;
      context.fillStyle="#fff";context.fillRect(0,0,900,1110);
      context.textAlign="center";context.fillStyle="#225bd6";context.font="600 36px system-ui";
      context.fillText("Relayium",450,85);
      context.fillStyle="#172340";context.font="bold 44px system-ui";
      context.fillText(link.title,450,172,805);
      const image=new Image();
      image.src=await (await import("qrcode")).toDataURL(url,{margin:4,width:736});
      await image.decode();context.drawImage(image,82,208,736,736);
      context.font="32px system-ui";
      context.fillText(zh?"扫码提交文件":"Scan to submit files",450,991);
      context.font="25px system-ui";
      context.fillText(link.personal?(zh?"请向收件人索取收件密码":"Ask the recipient for the upload password"):link.fixed?(zh?"请向收件人单独索取 PIN":"Ask the recipient for the PIN separately"):
        (zh?"截止时间 ":"Closes ")+new Date(link.expires*1000).toLocaleString(),450,1054,810);
      const a=document.createElement("a");a.href=canvas.toDataURL();a.download="Relayium.png";a.click();
    }catch{result=zh?"无法生成分享卡片，请复制地址。":"Card unavailable. Copy the address instead.";}
  }
  async function toggleQR(url: string) {
    if (qr && qrURL === url) { qr = ""; return; }
    qr = ""; qrURL = url;
    try {
      const next = await (await import("qrcode")).toDataURL(url, { margin: 4, width: 208 });
      if (qrURL === url) qr = next;
    }
    catch { result = zh ? "请复制地址" : "Copy the address instead"; }
  }
</script>

<article class="box address-card" class:new-address={fresh} tabindex="-1">
  {#if fresh && open}
    <span class="ready-note" role="status">{zh ? "已创建收件链接" : "Ready to share."}</span>
  {/if}
  <div class="line">
    <small>{link.personal ? (zh ? "链接中会显示你的邮箱" : "This link shows your email") :
      link.fixed ? (zh ? "旧版固定地址 · PIN" : "Legacy address · PIN") :
      link.protected ? (zh ? "带密码链接" : "Password link") : (zh ? "免密码链接" : "Password-free link")}
    </small>
    <strong>{!policy.enabled && live ? (zh ? "已停用" : "Disabled") : open && frozen ? (zh?"冻结中":"Frozen") : open && full ? (zh ? "额度已满" : "At limit") : open ? (zh ? "接收中" : "Open") : live ? (zh ? "已暂停" : "Paused") :
      link.state === "expired" ? (zh ? "已到期" : "Expired") : (zh ? "已关闭" : "Closed")}</strong>
  </div>
  {#if !link.personal}
  <div class="line"><h2>{link.title}</h2><small>#{link.id.slice(-6)}</small></div>
  <div class="actions display-controls">
    <button aria-pressed={pinned} onclick={()=>toggle("pinned")}>{pinned?(zh?"取消置顶":"Unpin"):(zh?"置顶":"Pin to top")}</button>
    <button aria-expanded={!folded} onclick={()=>{editing=false;shown=false;qr="";toggle("folded");}}>{folded?(zh?"展开":"Expand"):(zh?"收起":"Collapse")}</button>
    {#if !folded && live && link.revision}
      <button disabled={busy} onclick={()=>editing=!editing}>{editing?(zh?"取消编辑":"Cancel editing"):(zh?"编辑设置":"Edit settings")}</button>
    {/if}
  </div>
  {/if}
  {#snippet information()}
  {#if editing && live}<CollectionEditor {link} {change} {busy} close={()=>editing=false}/>{/if}
  {#if link.form?.start && link.form.start>time}<strong>{zh?"开放时间 ":"Opens "}{new Date(link.form.start*1000).toLocaleString()}</strong>{/if}
  {#if link.form?.extensions?.length}<small>{link.form.extensions.join(" · ")}</small>{/if}
  {#if link.description}<p dir="auto">{link.description}</p>{/if}
  {#if link.controls}
    {@const c=link.controls}
    {#if frozen}<strong>{zh?"冻结至 ":"Frozen until "}{new Date(c.frozen*1000).toLocaleString()}</strong>{/if}
    {#if c.rate}<small>{zh?"每分钟新提交上限":"Starts per minute"} · {c.rate}</small>{/if}
    <details class="manage-links">
      <summary>{zh?"访问和提交统计":"Access and submissions"} · {c.finishes}/{c.starts}</summary>
      <small>{zh?"成功打开":"Opens"} {c.opens} · {zh?"开始":"Started"} {c.starts} · {zh?"完成":"Completed"} {c.finishes}
      · {zh?"完成率":"Completion"} {c.starts?Math.round(100*c.finishes/c.starts)+"%":"—"}</small>
      <small>{zh?"密码错误":"Password failures"} {c.failures}{c.lastDenial?" · "+new Date(c.lastDenial*1000).toLocaleString():""}</small>
    </details>
  {/if}
  <small>
    {link.fixed ? (zh ? "最近 24 小时" : "Last 24 hours") : (zh ? "到期 " : "Expires ") + new Date(link.expires * 1000).toLocaleString()}
    · {Math.min(policy.files,link.files)}{zh ? " 个文件/次" : " files per submission"}
    · {link.usedCount}/{Math.min(policy.submissions, link.submissions)}{zh ? " 次" : " submissions"}
    · {link.usedFiles}{zh ? " 个文件" : " files"}
    · {size(link.usedBytes)} / {size(Math.min(policy.bytes, link.bytes))}
  </small>
  {/snippet}
  {#if link.personal || !folded}
  {#if !link.personal}{@render information()}{/if}
  {#if live}
    {#if missing}
      <p>{zh ? "请从备份恢复密钥，或使用创建地址时的浏览器。" : "Restore a backup or use the original browser."}</p>
    {:else if link.personal && savedRevision === link.revision}
      <small>{zh ? "请刷新以查看新密码。" : "Refresh to see the new password."}</small>
    {:else if access && box === link.pinBox && (link.personal || (open && !frozen && policy.enabled))}
      {@const a = access}
      {@const address = a.url}
      {#if link.personal}
        <textarea class="fixed-url" readonly rows="2" value={address} onfocus={e => e.currentTarget.select()} aria-label={zh ? "收件网址" : "Receiving URL"}></textarea>
      {:else}
        <input readonly value={address} onfocus={e => e.currentTarget.select()} aria-label={zh ? "收件网址" : "Receiving URL"} />
      {/if}
      {#snippet tools()}
        <button class="primary" onclick={() => copy(address)}>{zh ? "复制链接" : "Copy link"}</button>
        <button onclick={() => toggleQR(address)} aria-expanded={!!qr && qrURL === address}>{zh ? "二维码" : "QR code"}</button>
      {/snippet}
      {#if link.personal}
        <div class="actions code-actions">
          <span>{zh ? "收件密码" : "Upload password"}</span>
          {#if a.pin}
            <button class="show-code" aria-pressed={shown} disabled={busy} onclick={() => shown = !shown}>
              <code>{shown ? a.pin : "••••••"}</code>
              {shown ? (zh ? "隐藏" : "Hide") : (zh ? "查看" : "Show")}
            </button>
            <button disabled={busy} onclick={() => copy(a.pin)}>{zh ? "复制密码" : "Copy password"}</button>
          {:else}
            <small>{zh ? "旧密码仍可使用，换成 6 位数字后可直接复制。" : "Your existing password still works. Set a 6-digit code to enable copying."}</small>
          {/if}
          {#if !changing && codeAvailable}
            <button class="change-code" disabled={busy} onclick={() => {changing=true;shown=editing=false;result="";}}>{zh ? "换密码" : "Change password"}</button>
          {/if}
        </div>
        {#if changing}
          <CollectionCode current={a.pin} {busy} save={changePassword} cancel={()=>changing=false}/>
        {/if}
      {/if}
      {#if !changing && open && !frozen && policy.enabled}
        {#key [owner,link.id,link.revision,box,zh].join("/")}
          <CollectionInvitation {zh} url={address} pin={link.personal ? "" : a.pin} protectedLink={link.protected}
            recent={link.personal ? a.pin : recent} fixedCode={!!link.personal && !!a.pin} {forget} {busy} {tools} />
        {/key}
      {/if}
      {#if result}<span role="status">{result}</span>{/if}
      {#if !changing && open && !frozen && policy.enabled && qr && qrURL === address}<img src={qr} alt={zh ? "仅包含地址的二维码" : "Address only"} width="208" height="208" /><button onclick={()=>shareCard(address)}>{zh?"保存分享卡片":"Save share card"}</button>{/if}
      {#if link.fixed && !link.personal}
        <div class="actions pin-actions">
          <code>PIN {shown ? a.pin : "••••••"}</code>
          <button disabled={busy} onclick={() => shown = !shown}>{shown ? (zh ? "隐藏" : "Hide") : (zh ? "显示 PIN" : "Show PIN")}</button>
          <button disabled={busy} onclick={() => copy(a.pin)}>{zh ? "复制 PIN" : "Copy PIN"}</button>
        </div>
        <small>{zh ? "固定地址始终需要 PIN。建议单独发送。" : "A PIN is always required. We recommend sending it separately."}
          {link.pinUntil ? (zh ? "下次更换 " : "Next rotation ") + new Date(link.pinUntil * 1000).toLocaleString() : (zh ? "仅手动更换" : "Manual rotation")}
        </small>
      {/if}
    {/if}
    {#snippet management()}
    <div class="actions link-management">
      {#if link.fixed && !link.personal && !missing}
        <button disabled={busy} onclick={() => manage(link,"reset")}>{zh ? "重置 PIN" : "Reset PIN"}</button>
        <button disabled={busy} onclick={() => manage(link,"weekly")}>{link.pinUntil ? (zh ? "关闭每周轮换" : "Stop weekly rotation") : (zh ? "开启每周轮换" : "Rotate weekly")}</button>
      {:else if !link.fixed && tier !== link.tier && policy.bytes > link.bytes}
        <button disabled={busy} onclick={() => manage(link,"upgrade")}>{zh ? "提升至当前套餐" : "Apply higher limits"}</button>
      {/if}
      <button disabled={busy} onclick={() => manage(link,open ? "pause" : "resume")}>{open ? (zh ? "暂停" : "Pause") : (zh ? "恢复" : "Resume")}</button>
      <button class="close-link" disabled={busy} onclick={() => manage(link,"close")}>{zh ? "永久关闭" : "Close permanently"}</button>
    </div>
    {/snippet}
    {#if link.personal}
      <details class="fixed-settings">
        <summary>{zh ? "更多设置和统计" : "Settings and activity"}</summary>
        <button disabled={busy || changing} onclick={()=>editing=!editing}>{editing?(zh?"取消编辑":"Cancel editing"):(zh?"编辑设置":"Edit settings")}</button>
        {@render information()}
        {@render management()}
      </details>
    {:else}
      {@render management()}
    {/if}
  {/if}
  {/if}
</article>

<style>
  .code-actions code { font-size: 16px; letter-spacing: .14em; background: transparent; }
  .code-actions .show-code { display: inline-flex; align-items: center; gap: 6px; }
  .fixed-url { width: 100%; resize: none; overflow-wrap: anywhere; field-sizing: content; }

  .fixed-settings { width: 100%; }
  .fixed-settings > * + * { margin-top: 12px; }
</style>

<script lang="ts">
  import { untrack } from "svelte";
  import CollectionPassword from "./CollectionPassword.svelte";
  import { validCollectionPassword } from "./collection-invitation";
  import CollectionCode from "./CollectionCode.svelte";
  import CollectionInvitation from "./CollectionInvitation.svelte";
  import CollectionEditor from "./CollectionEditor.svelte";
  import { lang } from "./i18n.svelte";
  import { editLink, namedAddress, reveal, size, type Link, type Policy, type modify } from "./collection";
  let { fresh = false, historical = false, replaceEmail, migrate, restoreKeys, rememberPassword, link, owner, busy, codeAvailable, recent, forget, manage, tier, policy, sharedFull, pinned, folded, toggle, change, time }: {
    historical?: boolean;
    replaceEmail?: (link: Link) => Promise<void>;
    migrate?: (link: Link) => Promise<void>;
    restoreKeys: () => void;
    rememberPassword: (account: string, link: Link, password: string, revision: number) => void;
    fresh?: boolean; codeAvailable: boolean; recent: string; forget: () => void;
    pinned:boolean;folded:boolean;time:number;toggle:(key:"folded"|"pinned")=>void;
    change:(action:()=>Promise<unknown>,note?:string)=>Promise<void>;
    link: Link; sharedFull: boolean; owner: string; busy: boolean; tier: string; policy: Policy;
    manage: (l: Link, action: Parameters<typeof modify>[1]) => Promise<void>;
  } = $props();
  const cardOwner = untrack(() => owner);
  const zh = $derived(lang() === "zh");
  const full = $derived(sharedFull || link.usedCount >= Math.min(link.submissions, policy.submissions) || link.usedBytes >= Math.min(link.bytes, policy.bytes));
  const open = $derived(link.state === "open");
  const live = $derived(open || link.state === "paused");
  // A verified, active alias already identifies the URL, even on a device
  // without keys. Never infer it from the sign-in address or a new binding.
  const emailURL = $derived(link.personal && link.aliasEmail ? namedAddress(link.aliasEmail) : "");
  let editing=$state(false);
  let changing = $state(false);
  let savedRevision = $state<number>();
  let replacement = $state("");
  function cancelPassword() {
    changing = shown = false;
    replacement = "";
  }
  function passwordSaved(previous: Link, password: string) {
    if (owner !== cardOwner || link.id !== previous.id) return;
    // The server increments the revision once in the successful settings update.
    // Never use the password with another revision, even if a later edit wins the refresh.
    savedRevision = previous.revision;
    if (password && !previous.fixed && previous.revision) rememberPassword(cardOwner, previous, password, previous.revision + 1);
    else forget();
    cancelPassword();
    result = "";
  }
  async function changePassword(password: string) {
    const previous = link;
    if (!previous.personal && !validCollectionPassword(password)) return;
    await change(async () => {
      await editLink(previous, { title: previous.title, description: previous.description,
        rate: previous.controls?.rate ?? 0, password });
      passwordSaved(previous, password);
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
    void link.revision; cancelPassword(); result = "";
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
    <small>{link.personal && !live ? (zh ? "历史邮箱链接" : "Previous email link") + " · #" + link.id.slice(-6) :
      link.personal && historical ? (zh ? "旧邮箱链接 · 网址包含邮箱" : "Previous email link · Email visible in URL") :
      link.personal ? (zh ? "链接中会显示你的邮箱" : "This link shows your email") :
      link.fixed ? (zh ? "旧版固定地址 · PIN" : "Legacy address · PIN") :
      link.protected ? (zh ? "带密码链接" : "Password link") : (zh ? "免密码链接" : "Password-free link")}
    </small>
    <strong>{!policy.enabled && live ? (zh ? "已停用" : "Disabled") : open && frozen ? (zh?"冻结中":"Frozen") : open && full ? (zh ? "额度已满" : "At limit") : open ? (zh ? "接收中" : "Open") : live ? (zh ? "已暂停" : "Paused") :
      link.state === "expired" ? (zh ? "已到期" : "Expired") : (zh ? "已关闭" : "Closed")}</strong>
  </div>
  {#if link.accountManaged}
    <small class="access-mode">{zh ? "账号收件 · 登录即可下载" : "Account access · Sign in to download"}</small>
  {:else if migrate && (!missing || link.pending)}
    <div class="line legacy-access">
      <small>{zh ? "旧链接 · 仍使用原收件密钥" : "Older link · Original key required"}</small>
      {#if link.pending}
        <small>{zh ? "请等上传完成后再启用账号收件。" : "Finish pending uploads before enabling account access."}</small>
      {:else if !live || (access && !missing)}
        <button class="migrate-account" disabled={busy} onclick={() => migrate?.(link)}>{zh ? "迁移到账号收件" : "Enable account access"}</button>
      {/if}
    </div>
  {/if}
  {#if !link.personal}
  <div class="line"><h2>{link.title}</h2><small>#{link.id.slice(-6)}</small></div>
  <div class="actions display-controls">
    <button aria-pressed={pinned} onclick={()=>toggle("pinned")}>{pinned?(zh?"取消置顶":"Unpin"):(zh?"置顶":"Pin to top")}</button>
    <button aria-expanded={!folded} onclick={()=>{editing=false;cancelPassword();qr="";toggle("folded");}}>{folded?(zh?"展开":"Expand"):(zh?"收起":"Collapse")}</button>
    {#if !folded && live && link.revision}
      <button disabled={busy || changing} onclick={()=>editing=!editing}>{editing?(zh?"取消编辑":"Cancel editing"):(zh?"编辑设置":"Edit settings")}</button>
    {/if}
  </div>
  {/if}
  {#snippet information()}
  {#if editing && live}<CollectionEditor {link} {change} {busy} {passwordSaved} close={()=>editing=false}/>{/if}
  {#if link.form?.start && link.form.start>time}<strong>{zh?"开放时间 ":"Opens "}{new Date(link.form.start*1000).toLocaleString()}</strong>{/if}
  {#if link.form?.extensions?.length}<small>{link.form.extensions.join(" · ")}</small>{/if}
  {#if link.description}<p dir="auto">{link.description}</p>{/if}
  {#if link.controls}
    {@const c=link.controls}
    {#if frozen}<strong>{zh?"冻结至 ":"Frozen until "}{new Date(c.frozen*1000).toLocaleString()}</strong>{/if}
    {#if c.rate}<small>{zh?"每分钟新提交上限":"Starts per minute"} · {c.rate}</small>{/if}
    <details class="manage-links">
      <summary>{zh?"访问和提交统计":"Access and submissions"} · {zh ? "已完成 " : "Completed "}{c.finishes}</summary>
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
    {#if emailURL}
      <textarea class="fixed-url" readonly rows="2" dir="ltr" value={emailURL} onfocus={e => e.currentTarget.select()}
        aria-label={zh ? "邮箱收件网址" : "Email upload URL"}></textarea>
    {/if}
    {#if link.personal && !emailURL}
      <p role="alert">{zh ? "无法确认此链接绑定的邮箱。请刷新页面，核对收件邮箱。" : "Could not verify the email for this link. Reload and check your receiving email."}</p>
    {:else if missing && link.accountManaged}
      <div class="missing-keys" role="alert">
        {zh ? "暂时无法从账号读取这条链接，请刷新或重新登录后重试。" : "Could not load this link from your account. Refresh or sign in again."}
      </div>
    {:else if missing}
      <div class="missing-keys">
        {#if historical}
          <strong>{zh ? "此浏览器没有原收件密钥" : "Original receiving key unavailable here"}</strong>
          {#if link.personal && replaceEmail}
            <p>{zh
              ? "要保留旧密码和查收原文件，请先恢复密钥。若密钥已丢失，可重新设置邮箱收取新文件，无法借此找回旧文件。"
              : "Restore the key to keep the password and read earlier files. If the key is lost, you can set up this email again for future uploads only."}</p>
            <details class="replace-email">
              <summary>{zh ? "重新设置收件邮箱" : "Set up this email again"}</summary>
              <p>{zh
                ? "这会永久关闭旧链接并停用原密码。关闭后需另设新密码。请先确认不再需要用此链接收件。"
                : "This permanently closes the old link and disables its password. You will need to set a new password before accepting uploads."}</p>
              {#if link.pending}<small>{zh ? "请等上传完成。" : "Wait for current uploads to finish."}</small>{/if}
              <button disabled={busy || !!link.pending} onclick={() => replaceEmail?.(link)}>
                {zh ? "永久关闭旧链接并继续…" : "Close old link permanently and continue…"}
              </button>
            </details>
          {/if}
        {:else}
        <strong>{link.personal ? (zh ? "收件密码 · 此浏览器无法读取" : "Upload password unavailable in this browser")
          : (zh ? "此浏览器无法读取收件链接" : "Link unavailable in this browser")}</strong>
        <p>{zh ? (link.personal
          ? "请使用原浏览器，或恢复收件密钥来查看、修改密码和下载文件。已开启同步的，可在「收件设置与统计」中连接。"
          : "请使用原浏览器，或恢复收件密钥来查看链接和下载文件。") : "Restore a backup or use the original browser to access this link and its files. If you enabled key sync, connect this browser in Settings."}</p>
        {/if}
        <div class="actions">
          {#if !historical}<button class="restore-keys" onclick={restoreKeys}>{zh ? "恢复收件密钥" : "Restore receiving keys"}</button>{/if}
          {#if emailURL && open && !frozen && policy.enabled}
            <button onclick={() => copy(emailURL)}>{zh ? "仅复制邮箱链接" : "Copy email link only"}</button>
          {/if}
        </div>
        {#if result}<span role="status">{result}</span>{/if}
      </div>
    {:else if savedRevision !== undefined && savedRevision === link.revision}
      <small>{zh ? "请刷新以查看新密码。" : "Refresh to see the new password."}</small>
    {:else if access && box === link.pinBox && (link.personal ? access.url === emailURL : (open && !frozen && policy.enabled))}
      {@const a = access}
      {@const address = a.url}
      {#if !link.personal}
        <input readonly value={address} onfocus={e => e.currentTarget.select()} aria-label={zh ? "收件网址" : "Receiving URL"} />
      {/if}
      {#snippet tools()}
        <button class="primary" onclick={() => copy(address)}>{zh ? "复制链接" : "Copy link"}</button>
        <button onclick={() => toggleQR(address)} aria-expanded={!!qr && qrURL === address}>{zh ? "二维码" : "QR code"}</button>
      {/snippet}
      {#if link.personal || !link.fixed}
        {@const secret = link.personal ? a.pin : recent}
        <div class="actions code-actions">
          <span>{link.personal ? (zh ? "收件密码" : "Upload password") : link.protected
            ? (zh ? "访问密码" : "Password") : (zh ? "无需密码" : "No password required")}</span>
          {#if secret}
            <button class="show-code" aria-pressed={shown} disabled={busy} onclick={() => shown = !shown}>
              <code dir="auto">{shown ? secret : "••••••"}</code>
              {shown ? (zh ? "隐藏" : "Hide") : (zh ? "查看" : "Show")}
            </button>
            <button class="copy-password" disabled={busy} onclick={() => copy(secret)}>{zh ? "复制密码" : "Copy password"}</button>
          {:else if link.personal}
            <small>{zh ? "旧密码仍可使用，换成 6 位数字后可直接复制。" : "Your existing password still works. Set a 6-digit code to enable copying."}</small>
          {:else if link.protected}
            <strong>{zh ? "已设置" : "Password set"}</strong>
          {/if}
          {#if !changing && (link.personal ? codeAvailable : link.revision)}
            <button class="change-code" disabled={busy || editing} onclick={() => {changing=true;shown=false;result="";}}>
              {link.personal || link.protected ? (zh ? "换密码" : "Change password") : (zh ? "设置密码" : "Set password")}
            </button>
          {/if}
        </div>
        {#if changing && link.personal}
          <CollectionCode current={a.pin} {busy} save={changePassword} cancel={cancelPassword}/>
        {:else if changing}
          <form class="password-change" onsubmit={e => { e.preventDefault(); void changePassword(replacement); }}>
            <CollectionPassword bind:password={replacement} {busy}/>
            <small>{zh ? "保存后链接不变，正在进行的上传将中断。" : "Saving keeps the link and stops uploads in progress."}</small>
            <div class="actions">
              <button class="primary" disabled={busy || !validCollectionPassword(replacement)}>{zh ? "保存新密码" : "Save new password"}</button>
              <button class="cancel-password" disabled={busy} type="button" onclick={cancelPassword}>{zh ? "取消" : "Cancel"}</button>
            </div>
          </form>
        {:else if !link.fixed && link.protected}
          <small>{recent
            ? (zh ? "请及时复制。密码最多显示 2 分钟，离开页面或收起邀请语后不再显示。" : "Copy now. The password is available for up to 2 minutes, until you leave or close the invitation.")
            : (zh ? "原密码仍有效。忘记密码可直接更换，链接不变。" : "The password still works. If you forgot it, change it without changing the link.")}</small>
        {/if}
      {/if}
      {#if !changing && open && !frozen && policy.enabled}
        {#key [owner,link.id,link.revision,box,zh].join("/")}
          <CollectionInvitation {zh} url={address} pin={link.personal ? "" : a.pin} protectedLink={link.protected}
            recent={link.personal ? a.pin : recent} canCopyBoth={link.personal ? !!a.pin : !link.fixed && !!recent} {forget} {busy} {tools} />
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
    {:else if link.personal}
      <small role="status">{zh ? "正在读取收件密码…" : "Reading upload password…"}</small>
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
  .password-change, .missing-keys { display: grid; width: 100%; gap: 10px; min-width: 0; }
  .missing-keys { padding: 14px; border-radius: 12px; background: var(--surface-2); }
  .code-actions { width: 100%; }
  .code-actions code { font-size: 16px; background: transparent; min-width: 0; white-space: pre-wrap; }
  .code-actions .show-code { max-width: 100%; display: inline-flex; align-items: center; gap: 6px; }
  .fixed-url { width: 100%; resize: none; overflow-wrap: anywhere; field-sizing: content; }

  .replace-email summary, .fixed-settings summary { cursor: pointer; color: var(--accent-fg); padding-block: 6px; }
  .replace-email p { margin: 6px 0 12px; }
  .fixed-settings { width: 100%; }
  .fixed-settings > * + * { margin-top: 12px; }
</style>

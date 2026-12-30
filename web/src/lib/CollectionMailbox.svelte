<script lang="ts">
  import { onDestroy, untrack } from "svelte";
  import { lang } from "./i18n.svelte";
  import { collectionMailbox, type Mailbox } from "./collection-mailbox";

  let {owner, loginEmail = "", initial, reviewAgreement}: {
    owner: string; loginEmail?: string; initial?: Mailbox; reviewAgreement?: () => void;
  } = $props();
  let disposed = false;
  onDestroy(() => { disposed = true; });
  const zh = $derived(lang() === "zh");
  let box = $state(untrack(() => initial));
  let mode = $state<"view" | "edit" | "remove">("view");
  let email = $state(""), request = $state(""), code = $state("");
  let busy = $state(false), error = $state(""), saved = $state(false);
  const warning = $derived(zh
    ? "换绑或解绑会关闭固定链接并中断向它上传的文件。已收文件和随机链接不受影响。"
    : "Changing or removing this email closes your fixed link and stops its current uploads. Received files and random links are unaffected.");
  function reset(next: typeof mode) {
    mode = next;
    email = box?.email ? "" : loginEmail;
    request = code = error = "";
    saved = false;
  }
  async function run(action: "load" | "start" | "verify" | "remove") {
    if (busy) return;
    busy = true;
    error = "";
    try {
      const result = await collectionMailbox(owner, action === "load" ? undefined
        : action === "verify" ? {mode: action, email, request, code}
        : {mode: action, email: action === "remove" ? box!.email : email.trim()});
      if (result === null) {
        if (!disposed) reviewAgreement?.();
        return;
      }
      if (typeof result === "string") {
        request = result;
        email = email.trim();
        code = "";
      } else {
        box = result;
        reset("view");
        if (action !== "load") {
          saved = action === "verify";
          window.dispatchEvent(new CustomEvent("collection-mailbox-changed", {detail: owner}));
        }
      }
    } catch (e) {
      error = e === 429 ? (zh ? "发送次数过多，请 15 分钟后再试。" : "Too many requests. Try again in 15 minutes.")
        : e === 409 ? (zh ? "邮箱已被占用或账户已变更，请刷新后再试。" : "Email already in use or account changed. Refresh and try again.")
        : e === 400 && action === "verify" ? (zh ? "验证码有误或已过期，请重试或重新发送。" : "Incorrect or expired code. Retry or request a new code.")
        : e === 400 ? (zh ? "请检查邮箱地址。" : "Check your email address.")
        : (zh ? "暂时无法处理，请稍后重试。" : "Unavailable right now. Please try again later.");
    } finally {
      busy = false;
    }
  }
</script>

{#if !box}
  <button type="button" class="btn btn-ghost collection-entry" disabled={busy} onclick={() => run("load")}>
    {zh ? "文件收集" : "Collect files"}
  </button>
{:else}
  <div class="mailbox" data-testid="collection-mailbox">
    <div class="row">
      <div class="label">
        <strong>{zh ? "收件链接邮箱" : "Collection email"}</strong>
        {#if box.email}<bdi>{box.email}</bdi>{/if}
      </div>
      {#if mode === "view"}
        {#if box.canSend}
          <button type="button" class="bind-email" onclick={() => reset("edit")}>
            {box.relay ? (zh ? "绑定常用邮箱" : "Use another email")
              : box.email ? (zh ? "更换邮箱" : "Change email")
              : loginEmail ? (zh ? "验证邮箱" : "Verify email") : (zh ? "绑定邮箱" : "Add email")}
          </button>
        {/if}
        {#if box.bound}
          <button type="button" class="remove-email" onclick={() => reset("remove")}>{zh ? "解绑" : "Remove"}</button>
        {/if}
      {/if}
    </div>
    {#if mode === "view"}
      <small>{box.relay ? (zh ? "启用邮箱链接会显示这个 Apple 隐私转发地址。" : "Your email link will show this Apple private relay address.")
        : box.email ? (zh ? "已验证。分享固定链接时，对方会看到此邮箱。" : "Verified. People you share the fixed link with will see this email.")
        : (zh ? "验证邮箱后可用它生成固定收件链接。也可以直接使用随机链接。" : "Verify an email to use it in a permanent link. You can use a random link now.")}</small>
      {#if !box.canSend}<small>{zh ? "暂时无法发送验证码。" : "Verification emails are temporarily unavailable."}</small>{/if}
      {#if saved}<small role="status">{zh ? "已保存。现在可以启用固定链接了。" : "Saved. You can now activate your fixed link."}</small>{/if}
    {:else if mode === "remove"}
      <small>{warning}</small>
      <div class="row">
        <button type="button" disabled={busy} onclick={() => run("remove")}>{zh ? "确认解绑" : "Confirm removal"}</button>
        <button type="button" disabled={busy} onclick={() => reset("view")}>{zh ? "取消" : "Cancel"}</button>
      </div>
    {:else}
      <small>{zh ? "仅用于生成收件链接，不会更改登录邮箱或找回密码的方式。" : "Used only for collection links. Sign-in and password recovery stay unchanged."}</small>
      {#if box.email}<small>{warning}</small>{/if}
      <form onsubmit={e => { e.preventDefault(); void run(request ? "verify" : "start"); }}>
        {#if request}
          <small role="status">{zh ? "验证码已发送至" : "Code sent to"} <bdi>{email}</bdi> · {zh ? "10 分钟内有效" : "Valid for 10 minutes"}</small>
          <input type="text" inputmode="numeric" autocomplete="one-time-code" required pattern={"[0-9]{8}"} maxlength="8"
            aria-label={zh ? "邮箱验证码" : "Email code"} placeholder={zh ? "8 位验证码" : "8-digit code"} bind:value={code} disabled={busy}/>
        {:else}
          <input type="email" autocomplete="email" required maxlength="254" aria-label={zh ? "邮箱" : "Email"} placeholder="name@example.com" bind:value={email} disabled={busy}/>
        {/if}
        <div class="row">
          <button class="primary" type="submit" disabled={busy || (request ? code.length !== 8 : !email.trim() || email.trim().toLowerCase() === box.email)}>
            {busy ? (zh ? "处理中…" : "Working…") : request ? (zh ? "验证并绑定" : "Verify and bind") : (zh ? "发送验证码" : "Send code")}
          </button>
          {#if request}
            <button type="button" disabled={busy} onclick={() => run("start")}>{zh ? "重新发送" : "Resend"}</button>
            <button type="button" disabled={busy} onclick={() => { request = code = error = ""; }}>{zh ? "修改邮箱" : "Edit email"}</button>
          {/if}
          <button type="button" disabled={busy} onclick={() => reset("view")}>{zh ? "取消" : "Cancel"}</button>
        </div>
      </form>
    {/if}
  </div>
{/if}
{#if error}<small role="alert">{error}</small>{/if}

<style>
  .mailbox, .mailbox form { display:grid; gap:9px; min-width:0; text-align:start; overflow-wrap:anywhere; }
  .mailbox { border:1px solid var(--border); border-radius:14px; padding:14px 16px; }
  .row, .label { display:flex; align-items:center; gap:8px; flex-wrap:wrap; }
  .label { flex:1 1 210px; min-width:0; color:var(--text-h); font-size:14px; }
  bdi { color:var(--accent-fg); }
  @media (max-width:520px) { .label { flex-basis:100%; } .label bdi { width:100%; } }
  small { color:var(--text); line-height:1.45; font-size:13px; }
  .mailbox button, .mailbox input { font:inherit; font-size:14px; color:var(--text-h); background:var(--bg); border:1px solid var(--border); border-radius:9px; padding:8px 12px; }
  .mailbox input { box-sizing:border-box; width:100%; min-width:0; }
  .mailbox button { cursor:pointer; }
  .mailbox button:hover { border-color:var(--accent-border); }
  .mailbox button:disabled { opacity:.6; cursor:default; }
  .mailbox button.primary { background:var(--accent-action); color:white; }
  .mailbox button.bind-email { color:var(--accent-fg); background:var(--accent-bg); border-color:transparent; }
  [role=alert] { color:var(--danger, #b91c1c); }
</style>

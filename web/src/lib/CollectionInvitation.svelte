<script lang="ts">
  import type { Snippet } from "svelte";
  import { invitationIntro, invitationText } from "./collection-invitation";

  let { tools, zh, url, pin, protectedLink, canCopyBoth = false, recent, forget, busy }: {
    tools: Snippet; canCopyBoth?: boolean; zh: boolean; url: string; pin: string; protectedLink: boolean;
    recent: string; forget: () => void; busy: boolean;
  } = $props();
  let open = $state(false);
  let custom = $state<string>();
  let include = $state(false);
  let password = $state("");
  let result = $state("");
  const intro = $derived(custom ?? invitationIntro(zh));
  const kind = $derived(pin ? "pin" : protectedLink ? "password" : "none");
  const message = $derived(invitationText(intro, url, zh, kind, include, pin || recent || password));

  function clear() {
    include = false;
    password = result = "";
  }
  // Keep the introduction when switching between two URLs for the same
  // address. Including a credential is always a fresh decision.
  $effect(() => { void url; clear(); });
  function toggle() {
    if (open) { clear(); forget(); }
    open = !open;
  }
  async function share() {
    if (!message || busy) return;
    try { await navigator.share({ text: message }); }
    catch (error) {
      if (error instanceof DOMException && error.name === "AbortError") return;
      result = zh ? "请复制邀请语后发送。" : "Copy the invitation to share it instead.";
    }
  }
  async function copy(withPassword = false) {
    const text = withPassword ? invitationText(intro, url, zh, "password", true, recent) : message;
    if (!text || busy) return;
    try {
      await navigator.clipboard.writeText(text);
      result = zh ? "已复制邀请语" : "Invitation copied";
    } catch {
      result = zh ? "请选中预览文字手动复制。" : "Select the preview and copy it manually.";
    }
  }
</script>

<div class="invite">
  <div class="actions share-actions">
    {@render tools()}
    {#if canCopyBoth && !open}
      <button type="button" class="copy-both" disabled={busy} onclick={()=>copy(true)}>{zh ? "复制链接和密码" : "Copy link and password"}</button>
    {/if}
    <button type="button" class="invite-toggle" aria-expanded={open} onclick={toggle}>
      {open ? (zh ? "收起邀请语" : "Hide invitation") : (zh ? "邀请语" : "Invitation")}
    </button>
  </div>
  {#if !open && result}<small role="status">{result}</small>{/if}
  {#if open}
    <div class="composer">
      <label>{zh ? "邀请语" : "Invitation message"}
        <textarea rows="3" maxlength="1000" value={intro} autocomplete="off"
          oninput={e => { custom = e.currentTarget.value; result = ""; }}></textarea>
      </label>
      {#if kind !== "none"}
        <label class="check"><input type="checkbox" checked={include} onchange={e => {
          clear(); include = e.currentTarget.checked;
        }}/>
          {pin ? (zh ? "在邀请语中附上 PIN" : "Include PIN in invitation")
               : (zh ? "在邀请语中附上密码" : "Include password in invitation")}
        </label>
        {#if include && !pin && !recent}
          <label>{zh ? "请重新输入此链接的密码" : "Re-enter this link’s password"}
            <input type="password" maxlength="72" autocomplete="off" bind:value={password} oninput={() => result = ""}/>
          </label>
          <small>{zh ? "密码不会保存或自动核对，请确认输入正确。" : "This password won’t be saved or verified. Check it before copying."}</small>
        {/if}
        {#if include}
          <small>{zh ? "收到这段文字的人都能提交文件，请只发给可信任的人。" : "Anyone with this message can submit files. Share only with people you trust."}</small>
        {/if}
      {/if}
      {#if message}
        <div class="preview" dir="auto">{message}</div>
      {/if}
      <div class="actions">
        <button type="button" class="primary" disabled={busy || !message} onclick={() => copy()}>{zh ? "复制邀请语" : "Copy invitation"}</button>
        {#if typeof navigator.share === "function"}
          <button type="button" disabled={busy || !message} onclick={share}>{zh ? "分享邀请语" : "Share invitation"}</button>
        {/if}
        <button type="button" onclick={() => { custom = undefined; clear(); }}>{zh ? "恢复默认文案" : "Restore default"}</button>
        <span role="status">{result}</span>
      </div>
    </div>
  {/if}
</div>

<style>
  .invite { width: 100%; min-width: 0; }
  .composer { display: grid; grid-template-columns: minmax(0, 1fr); gap: 12px; margin-top: 12px; }
  .preview { border-inline-start: 3px solid var(--accent-fg); background: color-mix(in srgb, var(--accent-fg) 5%, transparent);
    border-radius: 0 10px 10px 0; padding: 12px 16px; font-size: 14px; line-height: 1.6;
    white-space: pre-wrap; user-select: text; overflow-wrap: anywhere; }
</style>

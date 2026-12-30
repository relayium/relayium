<script lang="ts">
  import { generateCollectionCode, validCollectionPassword } from "./collection-invitation";
  import { lang } from "./i18n.svelte";

  let { password = $bindable(), busy }: { password: string; busy: boolean } = $props();
  const zh = $derived(lang() === "zh");
  let visible = $state(false);
  const inputID = $props.id();
</script>

<div class="password-field">
  <label for={inputID}>{zh ? "访问密码（必填）" : "Upload password (required)"}</label>
  <div class="actions">
    <input id={inputID} type={visible ? "text" : "password"} required bind:value={password}
      disabled={busy} maxlength="72" autocomplete="new-password" spellcheck="false" autocapitalize="off"
      placeholder={zh ? "输入 6 至 72 字节的密码" : "Enter 6–72 bytes"} />
    <button type="button" disabled={busy} aria-pressed={visible} aria-controls={inputID}
      onclick={() => visible = !visible}>{visible ? (zh ? "隐藏" : "Hide") : (zh ? "查看" : "Show")}</button>
    <button type="button" class="generate-code" disabled={busy} onclick={() => {
      password = generateCollectionCode("", password);
      visible = true;
    }}>{zh ? "随机生成" : "Generate"}</button>
  </div>
  {#if password && !validCollectionPassword(password)}
    <small role="status">{zh ? "密码长度须为 6 至 72 字节，一个汉字通常占 3 字节。" : "Use 6–72 bytes. Some characters take more than one byte."}</small>
  {:else}
    <small>{zh ? "请保存好密码。离开页面后无法查看原密码，但可以更换。" : "Save this password. After leaving this page you can replace it, but you can’t look it up."}</small>
  {/if}
</div>

<style>
  .password-field { display: grid; gap: 7px; min-width: 0; width: 100%; }
  .password-field input { flex: 1 1 155px; }
  @media (max-width: 530px) {
    .password-field input { flex-basis: 100%; }
    .password-field button { flex: 1; }
  }
</style>

<script lang="ts">
  import { generateCollectionCode, validPersonalPassword } from "./collection-invitation";
  import { lang } from "./i18n.svelte";

  let { current = "", setup = false, busy, save, cancel }: {
    current?: string; setup?: boolean; busy: boolean;
    save: (value: string) => Promise<void>; cancel: () => void;
  } = $props();
  const zh = $derived(lang() === "zh");
  let value = $state("");
  function generate() {
    value = generateCollectionCode(current, value);
  }
  generate();
</script>

<form class="code-editor" onsubmit={e => {
  e.preventDefault();
  if (!busy && validPersonalPassword(value) && value !== current) void save(value);
}}>
  <label>
    {zh ? "6 位数字密码" : "6-digit upload password"}
    <span class="actions">
      <input class="code-value" type="text" inputmode="numeric" autocomplete="off" spellcheck="false"
        pattern={"[0-9]{6}"} maxlength="6" required bind:value disabled={busy}
        onfocus={e => e.currentTarget.select()} />
      <button type="button" disabled={busy} onclick={generate}>{zh ? "随机生成" : "Generate"}</button>
    </span>
  </label>
  {#if value && value === current}
    <small role="alert">{zh ? "请换一个不同的密码。" : "Choose a different password."}</small>
  {:else if value && !/^[0-9]{1,6}$/.test(value)}
    <small role="alert">{zh ? "只能输入 6 位数字。" : "Enter six digits only."}</small>
  {:else}
    <small>{setup
      ? (zh ? "可以直接使用，也可以自己填写。启用后请备份本浏览器中的收件密钥。" : "Use this code or type your own. Back up your receiving keys after setup.")
      : (zh ? "链接不变。保存后旧密码立即失效，进行中的上传将中断。" : "The link stays the same. Saving revokes the old password and stops uploads in progress.")}</small>
  {/if}
  <div class="actions">
    <button class="primary" disabled={busy || !validPersonalPassword(value) || value === current}>
      {setup ? (zh ? "确认启用" : "Activate link") : (zh ? "保存新密码" : "Save new password")}
    </button>
    <button type="button" disabled={busy} onclick={cancel}>{zh ? "取消" : "Cancel"}</button>
  </div>
</form>

<style>
  .code-editor { display: grid; gap: 10px; width: 100%; min-width: 0; }
  .code-editor .code-value { width: 9em; font-variant-numeric: tabular-nums; letter-spacing: .2em; font-weight: 600; }
</style>

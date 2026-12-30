<script lang="ts">
  import { generateCollectionCode, validPersonalPassword } from "./collection-invitation";
  import { lang } from "./i18n.svelte";

  let { current = "", setup = false, managed = false, busy, save, cancel }: {
    current?: string; setup?: boolean; managed?: boolean; busy: boolean;
    save: (value: string) => Promise<void>; cancel?: () => void;
  } = $props();
  const zh = $derived(lang() === "zh");
  let value = $state("");
  const valid = $derived(validPersonalPassword(value) && value !== current);
</script>

<form class="code-editor" onsubmit={e => {
  e.preventDefault();
  if (!busy && valid) void save(value);
}}>
  <div class="code-row">
    <label>
      {setup ? (zh ? "收件密码" : "Upload password") : (zh ? "新收件密码" : "New upload password")}
      <input class="code-value" type="text" inputmode="numeric" autocomplete="off" spellcheck="false"
        placeholder={zh ? "6 位数字" : "6 digits"} pattern={"[0-9]{6}"} maxlength="6" required bind:value disabled={busy}
        onfocus={e => e.currentTarget.select()} />
    </label>
    <button class="generate-code" type="button" disabled={busy}
      onclick={() => value = generateCollectionCode(current, value)}>{zh ? "随机生成" : "Generate"}</button>
    <button class="primary" disabled={busy || !valid}>
      {setup ? (zh ? "启用邮箱链接" : "Activate link") : (zh ? "保存新密码" : "Save new password")}
    </button>
    {#if cancel}<button type="button" disabled={busy} onclick={cancel}>{zh ? "取消" : "Cancel"}</button>{/if}
  </div>
  {#if value && value === current}
    <small role="alert">{zh ? "请换一个不同的密码。" : "Choose a different password."}</small>
  {:else if value && !/^[0-9]{1,6}$/.test(value)}
    <small role="alert">{zh ? "只能输入 6 位数字。" : "Enter six digits only."}</small>
  {:else}
    <small>{setup
      ? managed ? (zh ? "密码只用于上传。使用账号收件，登录即可下载，服务器可以解密文件。" : "The code controls uploads. Sign in to download. The server can decrypt files with account access.")
      : (zh ? "启用后请备份收件密钥，方便在手机或其他设备上取件。" : "Back up your receiving keys after setup to collect files on another device.")
      : (zh ? "链接不变。保存后旧密码立即失效，进行中的上传将中断。" : "The link stays the same. Saving revokes the old password and stops uploads in progress.")}</small>
  {/if}
</form>

<style>
  .code-editor { display: grid; gap: 8px; width: 100%; min-width: 0; }
  .code-row { display: flex; align-items: end; gap: 8px; flex-wrap: wrap; }
  .code-row label { flex: 1 1 132px; min-width: 0; }
  .code-row .code-value { font-size: 16px; font-variant-numeric: tabular-nums; letter-spacing: .14em; font-weight: 600; }
  .code-row .code-value::placeholder { font-size: 14px; font-weight: 400; letter-spacing: normal; }
  @media (max-width: 560px) {
    .code-row .primary { flex: 1 0 65%; }
  }
</style>

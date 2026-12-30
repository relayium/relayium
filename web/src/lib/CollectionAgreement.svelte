<script lang="ts">
  import { accountNotice, localNotice } from "./collection";
  import { lang } from "./i18n.svelte";
  import Icon from "./Icon.svelte";

  let { notice, busy, allowed, hasLinks, enable }: {
    notice?: string; busy: boolean; allowed: boolean; hasLinks: boolean;
    enable: (version: string) => Promise<void>;
  } = $props();
  const zh = $derived(lang() === "zh");
  const managed = $derived(notice === accountNotice);
  let checked = $state(false);
  let deferred = $state(false);
  let heading = $state<HTMLHeadingElement>();
  function defer(value: boolean) {
    deferred = value;
    checked = false;
    heading?.focus();
  }
</script>

<section class="box agreement" aria-labelledby="collect-agreement-title">
  <div class="heading">
    <Icon name="lock" size={22} />
    <h2 id="collect-agreement-title" tabindex="-1" bind:this={heading}>{zh ? "文件收集开通协议" : "File collection agreement"}</h2>
    <small>{zh ? "未开通" : "Off"}</small>
  </div>
  {#if deferred}
    <p>{zh ? "未开通文件收集，原有链接和文件保持不变。" : "Collection is off. Existing links and files are unchanged."}</p>
    <button class="review-agreement" onclick={() => defer(false)}>{zh ? "查看协议并开通" : "Review agreement"}</button>
  {:else}
  <p>{zh
    ? "开通后，你可以创建固定邮箱链接或随机链接，让对方无需登录就能上传文件。收件密码只控制上传。"
    : "Create a fixed email link or a random link so others can upload without signing in. Upload passwords only control submission."}</p>
  {#if managed}
    <div class="boundary">
      <strong>{zh ? "登录同一账号，换浏览器也能下载" : "Sign in to download in any browser"}</strong>
      <p>{zh
        ? "Relayium 服务器会保管收件密钥，能解密文件、文件名和留言。这种收件方式不提供端到端加密。"
        : "Relayium holds the receiving key, so the server can decrypt files, names and messages. Account-based file collection does not provide end-to-end encryption."}</p>
    </div>
    <ol>
      <li><strong>{zh ? "上传前" : "Before upload"}</strong>{zh
        ? "提交者的浏览器为每批文件生成随机密钥，加密文件和清单，再用链接的公钥加密这把密钥。"
        : "The sender’s browser encrypts each batch and file list with a new random key. It encrypts that key with the link’s public key."}</li>
      <li><strong>{zh ? "服务器保存时" : "On the server"}</strong>{zh
        ? "文件以密文存放。每条链接的收件私钥和随机链接凭据由服务器用 AES-256-GCM 加密后写入数据库。用于保护它们的主密钥单独保管。"
        : "Files stay encrypted. The server encrypts each receiving private key and random invitation with AES-256-GCM before writing them to the database. It keeps the master key separately."}</li>
      <li><strong>{zh ? "下载时" : "At download"}</strong>{zh
        ? "服务器核对登录账号和链接归属，把收件密钥发回浏览器，由浏览器解密。任何能登录你账号的人都能查看链接、管理密码和下载未到期的文件。"
        : "After verifying your signed-in account owns the link, the server returns its key for decryption in your browser. Anyone signed in to your account can see links, manage passwords and download unexpired files."}</li>
    </ol>
    <p>{zh
      ? "链接标题、说明、文件数量、大小和到期时间等信息对服务器可见。创建链接的浏览器也可保留加密的密钥副本，供备份和同步。此协议只适用于文件收集。"
      : "The server sees link titles, descriptions, counts, sizes and expiry dates. The creating browser may keep an encrypted key copy for backup and sync. This agreement applies only to file collection."}</p>
  {:else if notice === localNotice}
    <div class="boundary">
      <strong>{zh ? "此站点仅支持本机密钥" : "This server uses local keys only"}</strong>
      <p>{zh
        ? "提交者的浏览器先加密文件和清单。服务器保存密文、标题、说明、大小和期限，解密所需的收件密钥由你的浏览器保管。换浏览器后需要恢复备份或连接密钥同步。丢失全部密钥后，旧文件无法找回。"
        : "The sender’s browser encrypts files and lists. The server stores ciphertext, titles, descriptions, sizes and expiry dates. Your browser holds the receiving keys. Restore a backup or connect key sync on another browser. Losing all copies means losing access to prior files."}</p>
    </div>
  {/if}
  {#if hasLinks}
    <p>{zh ? "开通不会自动迁移旧链接。你仍可在下方管理原链接和查收文件。" : "Activation leaves existing links unchanged. You can still manage them and access prior files below."}</p>
  {/if}
  {#if notice !== localNotice && !managed}
    <p role="alert">{zh ? "暂时无法加载当前协议，请稍后刷新。" : "The current agreement is unavailable. Reload shortly."}</p>
  {:else if !allowed}
    <p>{zh ? "当前套餐暂时无法开通文件收集。" : "Collection is currently unavailable on this plan."}</p>
  {:else}
    <small>{zh ? "开通后，我们会按账号记录协议版本和同意时间。" : "Activation records this agreement version and acceptance time for your account."}
      <a href={zh ? "/zh/privacy/" : "/privacy/"} target="_blank" rel="noopener noreferrer">{zh ? "隐私政策" : "Privacy policy"}</a>
    </small>
    <label class="check">
      <input class="agree-collection" type="checkbox" bind:checked disabled={busy} />
      <span>{managed ? (zh ? "我已阅读并同意，了解服务器可解密收件内容。" : "I agree and understand that the server can decrypt submissions.")
        : (zh ? "我同意使用本机密钥，并自行保管备份。" : "I agree to use local keys and keep my own backups.")}</span>
    </label>
    <div class="actions">
      <button class="primary enable-collection" disabled={!checked || busy}
        onclick={() => checked && notice && enable(notice)}>{zh ? "同意并开通文件收集" : "Agree and enable file collection"}</button>
      <button class="defer-collection" disabled={busy} onclick={() => defer(true)}>{zh ? "暂不开通" : "Not now"}</button>
    </div>
  {/if}
  {/if}
</section>

<style>
  .agreement { display: grid; gap: 16px; padding: clamp(18px, 4vw, 30px); line-height: 1.65; font-size: 14px; }
  .heading { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; color: var(--accent-fg); }
  .heading h2 { font-size: 20px; color: var(--text-h); margin: 0; }
  .heading small { margin-inline-start: auto; }
  .boundary { border-inline-start: 3px solid var(--accent-fg); background: var(--surface-2); padding: 12px 16px; border-radius: 4px 12px 12px 4px; }
  .agreement p, .agreement ol { margin: 0; color: var(--text); }
  .agreement .actions { display: flex; flex-wrap: wrap; gap: 10px; }
  .agreement a { color: var(--accent-fg); text-decoration: underline; }
  .agreement ol { padding-inline-start: 1.5em; }
  li + li { margin-block-start: 10px; }
  li strong { margin-inline-end: .6em; }
  .agreement .check { align-items: flex-start; cursor: pointer; }
  .agreement .check input { margin-top: .3em; flex: none; }
  .agreement button { justify-self: start; min-height: 44px; white-space: normal; }
  @media (max-width: 575px) { .agreement button { width: 100%; } }
</style>

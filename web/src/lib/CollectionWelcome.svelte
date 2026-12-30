<script lang="ts">
  import Icon from "./Icon.svelte";
  import { setLoginOpen } from "./login.svelte";
  import { lang } from "./i18n.svelte";

  const zh = $derived(lang() === "zh");
</script>

<div class="box welcome">
  <div class="intro">
    <div class="copy">
      <h2>{zh ? "分享链接，接收文件" : "Share a link to receive files"}</h2>
      <p>{zh ? "对方无需注册就能上传。首次使用请登录并阅读开通协议。账号收件支持在任意浏览器登录下载，服务器保管密钥并可解密文件。" : "Senders can upload without an account. Sign in to review the agreement before enabling collection. With account access you can download in any browser. The server holds the key and can decrypt files."}</p>
      <button class="primary" onclick={() => setLoginOpen(true)}>
        {zh ? "登录后收集文件" : "Sign in to collect files"}
        <svg width="16" height="16" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
          <path d="M3 10h13m-5-5 5 5-5 5"/>
        </svg>
      </button>
    </div>
    <svg class="art" viewBox="0 0 210 180" fill="none" aria-hidden="true">
      <defs>
        <linearGradient id="collect-tray" x2=".8" y2="1">
          <stop stop-color="#9d88ff"/><stop offset="1" stop-color="#6341da"/>
        </linearGradient>
        <linearGradient id="collect-paper" x2=".4" y2="1">
          <stop stop-color="white"/><stop offset="1" stop-color="#e3e0ff"/>
        </linearGradient>
      </defs>
      <ellipse cx="106" cy="158" rx="75" ry="8" fill="#7554ec" opacity=".13"/>
      <path d="M7 69c30-42 64 35 105 0s56-52 92-24" stroke="currentColor" stroke-dasharray="3 6" stroke-width="2" opacity=".42"/>
      <path d="M31 112 48 73q3-7 11-7h92q8 0 11 7l17 39v31H31Z" fill="#5130bd"/>
      <g transform="rotate(-20 77 89)">
        <rect x="44" y="40" width="63" height="76" rx="8" fill="#baaaff" stroke="#977bff"/>
        <rect x="51" y="48" width="49" height="39" rx="4" fill="#8064de"/>
        <circle cx="87" cy="59" r="5" fill="#ffdf90"/>
        <path d="m51 79 14-16 13 15 7-6 15 11v4H51Z" fill="#ebe5ff"/>
      </g>
      <g transform="rotate(15 133 79)">
        <rect x="107" y="37" width="62" height="82" rx="8" fill="#b6e3fb" stroke="#88badc"/>
        <path d="M126 62v-8l16-3v20" stroke="#317baf" stroke-width="4" stroke-linejoin="round"/>
        <path d="M126 58v16" stroke="#317baf" stroke-width="4"/>
      </g>
      <g transform="rotate(-3 102 77)">
        <path d="M79 17h37l20 20v76H70V26q0-9 9-9Z" fill="url(#collect-paper)" stroke="#b0a0fb" stroke-width="1.6"/>
        <path d="M116 17v14q0 6 6 6h14" fill="#c2b5ff"/>
        <path d="M83 45h21m-21 9h39m-39 9h31" stroke="#b09bf8" stroke-width="4" stroke-linecap="round"/>
        <path d="M103 77v20m-9-9 9 9 9-9" stroke="#734bdc" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>
      </g>
      <path d="M31 109h43q5 0 7 6l2 4q2 5 8 5h28q6 0 8-5l2-4q2-6 7-6h43v31q0 13-13 13H44q-13 0-13-13Z" fill="url(#collect-tray)"/>
      <path d="M33 110h41q5 0 7 5l2 4q2 5 8 5h28q6 0 8-5l2-4q2-5 7-5h41" stroke="#bbaaFF" stroke-width="2"/>
      <path d="M93 137h24" stroke="#e8e2ff" stroke-width="4" stroke-linecap="round"/>
      <path d="M40 15v14m-7-7h14m131 48v12m-6-6h12" stroke="currentColor" stroke-width="3" stroke-linecap="round"/>
    </svg>
  </div>
  <div class="modes">
    <div>
      <Icon name="link" size={20} />
      <h3>{zh ? "固定邮箱链接" : "Fixed email link"}</h3>
      <p>{zh ? "链接中会显示收件邮箱。每次上传都需要 6 位密码，换密码不换链接。" : "Senders see your receiving email and need a 6-digit password. Change the password and keep the link."}</p>
    </div>
    <div>
      <Icon name="clock" size={20} />
      <h3>{zh ? "随机收件链接" : "Random upload links"}</h3>
      <p>{zh ? "可选带密码或免密码，支持只收一次。链接不显示邮箱。" : "Choose a password or allow uploads without one. Limit submissions to one if needed. Your email stays private."}</p>
    </div>
  </div>
</div>

<style>
  :global(.collect-owner) .welcome { padding: 0; gap: 0; overflow: hidden; }
  .intro { display: flex; align-items: center; gap: 20px; width: 100%; padding: clamp(22px, 4vw, 34px);
    background: color-mix(in srgb, var(--accent-fg) 4%, var(--surface)); }
  .intro .copy { display: grid; gap: 14px; justify-items: start; }
  .intro .copy h2 { font-size: clamp(20px, 3.5vw, 25px); line-height: 1.3; letter-spacing: -.025em; }
  .intro .copy p { font-size: 14px; line-height: 1.7; }
  .intro .copy button { margin-top: 4px; display: inline-flex; gap: 12px; align-items: center; min-height: 44px; padding-inline: 18px; }
  .art { color: var(--accent-fg); width: 34%; max-width: 206px; flex: none; }
  .modes { display: grid; width: 100%; grid-template-columns: repeat(2, minmax(0, 1fr));
    padding: clamp(22px, 4vw, 30px); gap: 26px; border-top: 1px solid var(--border); }
  .modes > div { display: grid; grid-template-columns: auto 1fr; gap: 8px 10px; align-content: start; color: var(--accent-fg); }
  .modes h3 { margin: 0; font-weight: 600; font-size: 15px; color: var(--text-h); }
  .modes p { grid-column: 2; }
  @media (max-width: 575px) {
    .intro { flex-direction: column-reverse; gap: 12px; }
    .intro .copy { text-align: center; justify-items: center; gap: 10px; }
    .art { width: 116px; }
    .intro .copy button { width: 100%; justify-content: center; }
    .modes { grid-template-columns: 1fr; gap: 20px; }
  }
</style>

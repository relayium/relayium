<script lang="ts">
  import { copyFeedback } from "./clipboard.svelte";
  import { onMount } from "svelte";
  import { pendingShare, recoverySlot, recoveryAvailable, forgetShare, withShareLock, type SavedShare } from "./upload-recovery";
  import { uploadRecoverableShare, type UploadProgress, uploadFileResumable, buildDownloadLink, UploadError, UploadFinalizeError } from "./stored-file";
  import { canShare, share } from "./share";
  import { lang, legalUrl, messages, type Messages } from "./i18n.svelte";
  import { maxSizeHint } from "./max-size";
  import { hasFiles, filesFromDataTransfer, pickedFromInput, type PickedFile } from "./drag";
  import { folderUploadSupported } from "./platform";
  import { shareSelection, ShareListTooLong } from "./share-selection";
  import { MAX_FILES } from "./manifest";
  import { saveShareKey } from "./upload-keys";
  import { progressPercent } from "./progress-percent";
  import { formatSize } from "./format";
  import TransferSpeedPref from "./TransferSpeedPref.svelte";
  import { LARGE_DOWNLOAD_WARN_BYTES } from "./filesink";
  import { holdRefresh } from "./app-update.svelte";
  import { session } from "./auth.svelte";
  import { fetchUsage } from "./usage.svelte";
  import { allowedTtls, clampTtl } from "./ttl-options";
  import CommandBlock from "./CommandBlock.svelte";
  import { downCommand, tempDownloaderScript, windowsTempDownloaderScript } from "./temp-downloader";

  const t = $derived<Messages>(messages[lang()]);

  let cfg = $state<{ maxFileSize?: number }>({});
  const hint = $derived(maxSizeHint(cfg.maxFileSize ?? 0));

  onMount(() => {
    fetch("/api/config")
      .then((r) => r.json())
      .then((c) => { cfg = c; })
      .catch(() => { /* size hint is optional — upload still works without it */ });
  });

  let burn = $state(false);
  let ttl = $state(86400); // default 1 day

  // 档位的留存上限。0 = 未知（未登录、老服务端、请求失败）或无限档，两种情况都
  // 提供全部四挡：服务端仍然会兜底截断，宁可多给选项也不要因为取不到用量就把
  // 能用的有效期藏起来。
  let retentionCap = $state(0);
  const ttlChoices = $derived(allowedTtls(retentionCap));

  // 与 QuotaMeters/QuotaNotice 共用 fetchUsage 的缓存，同页不会重复请求。
  $effect(() => {
    const uid = session().user?.id ?? null;
    if (!uid) { retentionCap = 0; return; }
    fetchUsage(uid).then((u) => {
      // 陈旧响应守卫，同 QuotaNotice：请求兑现时会话可能已登出或换了账号。
      if (session().user?.id !== uid) return;
      retentionCap = u?.plan?.retentionSecs ?? 0;
    });
  });

  // 选项收窄后把已选值拉回合法范围。少了这一步，默认的 1 天（或用户先手选的
  // 7 天）会停在一个不再渲染的 <option> 上：下拉框空白，提交的仍是会被截断的值。
  $effect(() => {
    const next = clampTtl(ttl, ttlChoices);
    if (next !== ttl) ttl = next;
  });

  const ttlLabels: Record<number, string> = $derived({
    3600: t.stored.ttl1h,
    86400: t.stored.ttl1d,
    259200: t.stored.ttl3d,
    604800: t.stored.ttl7d,
    1209600: t.stored.ttl14d,
  });
  let busy = $state(false);
  import TransferDetails from "./TransferDetails.svelte";
  let uploaded = $state(0);
  let uploadSize = $state(0);
  let progress = $state(0); // 0..100 — progress of whichever phase the API reports
  // Server-confirmed rate and remaining time (chunked uploads only); empty until
  // the upload has enough confirmed progress to say anything honest.
  let rateText = $state("");
  // The chunked path encrypts and uploads at the same time, so it reports a single
  // "uploading" phase that runs 0→100 once. Only the single-shot fallback still has
  // two phases (encrypt, then POST); the label says which one is live.
  let phase = $state<"encrypting" | "uploading">("encrypting");
  // Every byte is on the server but the finalize/complete response has not come
  // back yet. The bar stays at 99 % and the label says it is confirming: until
  // that response there is no link, and it may still fail (audit W3).
  let finishing = $state(false);
  let link = $state("");
  let expiresAt = $state(0); // unix seconds of the generated link, 0 until ready
  let maxDownloads = $state<number>();
  let ttlHours = $state<number>();
  let err = $state("");
  const linkCopy = copyFeedback();
  let dest = $state("."); // download destination for the `relayium down` command builder
  let qrDataUrl = $state("");

  // Keep the sender result and recipient download page on the same quoting and
  // verified temporary-run implementation. The capability link remains text in
  // a command block; it is never put in href/src where its key could leak.
  const downCmd = $derived(link ? downCommand(link, dest) : "");
  const tempScript = $derived(link ? tempDownloaderScript({ link, dest }) : "");
  const windowsScript = $derived(link ? windowsTempDownloaderScript(link, dest) : "");
  let controller: AbortController | null = null; // in-flight upload, so it can be cancelled

  $effect(() => {
    if (!link) { qrDataUrl = ""; return; }
    let cancelled = false;
    const target = link;
    import("qrcode")
      .then((m) => m.toDataURL(target, { margin: 1, width: 192 }))
      .then((u) => { if (!cancelled) qrDataUrl = u; })
      .catch(() => { /* QR optional — the link is shown/copyable */ });
    return () => { cancelled = true; };
  });

  let dragOver = $state(false); // window/card drag hover, for the drop-zone highlight
  // 这一批的总量大到接收方的手机浏览器可能下载不了 —— 提醒发送方，不阻止上传。
  let bigBatch = $state(false);

  function clearPreviousShare() {
    link = "";
    expiresAt = 0;
    qrDataUrl = "";
    savedKey = false;
    bigBatch = false;
    err = "";
  }

  async function onPick(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const files = input.files ? Array.from(input.files) : [];
    input.value = "";
    if (files.length) await submitSelection(pickedFromInput(files));
  }

  async function onDrop(e: DragEvent) {
    e.preventDefault();
    dragOver = false;
    if (busy || pending || !e.dataTransfer) return;
    clearPreviousShare();
    // Recurse into dropped folders (Chromium/Firefox); otherwise a flat file list.
    const owner = session().user?.id;
    const token = ++selection;
    try {
      const picked = await filesFromDataTransfer(e.dataTransfer);
      if (token === selection && session().user?.id === owner) await submitSelection(picked);
    } catch {
      if (token === selection) err = t.stored.errFolder;
    }
  }

  let selection = 0;
  async function submitSelection(picked: PickedFile[]) {
    if (busy || pending) return;
    selection++;
    clearPreviousShare();
    if (picked.length > MAX_FILES) { err = t.tooManyFiles(MAX_FILES); return; }
    let batch;
    try { batch = shareSelection(picked); }
    catch (e) { err = e instanceof ShareListTooLong ? t.stored.errShareList : t.stored.errFolder; return; }
    await startUpload(batch.files, undefined, batch.names);
  }

  function onDragOver(e: DragEvent) {
    if (busy || !hasFiles(e.dataTransfer?.types)) return;
    e.preventDefault(); // required so the drop event fires
    dragOver = true;
  }

  function onDragLeave() {
    dragOver = false;
  }

  const canRecover = recoveryAvailable();
  let durable = $state(false);
  let rememberKey = $state(false);
  let savedKey = $state(false);
  const accountID = $derived(session().user?.id);
  $effect(() => {
    const owner = accountID;
    return () => {
      selection++;
      if (owner) {
        controller?.abort();
        link = "";
        rememberKey = false;
        durable = false;
      }
    };
  });
  let pending = $state<SavedShare | null>(null);
  let activeOwner: string | undefined;
  function refreshPending() {
    try {
      const saved = pendingShare(session().user?.id ?? "");
      pending = saved;
      if (saved) { burn = saved.burn; ttl = saved.ttl; }
    }
    catch { pending = null; }
  }
  $effect(() => {
    const owner = accountID;
    if (!canRecover) return;
    refreshPending();
    const changed = (event: StorageEvent) => {
      if (event.key !== null && event.key !== recoverySlot) return;
      refreshPending();
      if (activeOwner && !pending) controller?.abort();
    };
    window.addEventListener("storage", changed);
    return () => {
      window.removeEventListener("storage", changed);
      if (owner && owner === activeOwner) controller?.abort();
    };
  });

  async function discard() {
    const file = pending?.file;
    if (!file || busy) return;
    try { await withShareLock(async () => forgetShare(file)); refreshPending(); }
    catch { err = t.stored.errUpload; }
  }

  async function startUpload(files: File[], resume?: SavedShare, shareNames?: string[]) {
    // Re-entrancy guard: onDrop checks `busy` before awaiting the folder-walk, so
    // a second drop landing during that async gap would otherwise reach here too
    // and start a concurrent upload — overwriting `controller` and orphaning the
    // first upload (cancel would only abort the last one). Bail if one is live.
    if (busy) return;
    if (!resume && (!files.length || pending)) return;
    const owner = session().user?.id;
    const recover = !!resume || durable;
    if (recover && (!owner || (resume && resume.owner !== owner))) return;
    activeOwner = recover ? owner : undefined;
    // 发送方是唯一决定文件多大的人，代价却落在接收方身上：没有流式落盘能力的
    // 浏览器（Firefox/Safari/所有手机）必须把整份文件读进内存。只提醒，不拦上传
    // ——1 GiB 的服务端上限本身是合理的，CLI 在这个尺寸上真能跑。
    bigBatch = (resume?.size ?? files.reduce((n, f) => n + f.size, 0)) > LARGE_DOWNLOAD_WARN_BYTES;
    err = "";
    link = "";
    expiresAt = 0;
    busy = true;
    uploaded = uploadSize = 0;
    progress = 0;
    rateText = "";
    phase = "encrypting";
    finishing = false;
    controller = new AbortController();
    // Even an opted-in share cannot resume until local staging commits.
    const releaseRefresh = holdRefresh();
    try {
      const progressTick = (p: UploadProgress) => {
        // The bar tracks whichever phase is live.
        phase = p.phase;
        uploaded = p.sent;
        uploadSize = p.total;
        // Capped below 100 until uploadFileResumable resolves, i.e. until the
        // server has confirmed the upload.
        progress = progressPercent(p.sent, p.total, false);
        finishing = p.phase === "uploading" && p.total > 0 && p.sent >= p.total;
        rateText = p.rate !== undefined && !finishing
          ? [t.speed.rateLine(formatSize(Math.round(p.rate))), p.etaMs !== undefined ? t.speed.etaLine(Math.round(p.etaMs / 1000)) : ""].filter(Boolean).join(" · ")
          : "";
      };
      const opts = { burnAfterRead: resume?.burn ?? burn, ttl: resume?.ttl ?? ttl, shareNames };
      const out = recover
        ? await uploadRecoverableShare(files, opts, progressTick, controller.signal, owner!, resume?.file)
        : await uploadFileResumable(files, opts, progressTick, controller.signal);
      if (controller.signal.aborted || session().user?.id !== owner) return;
      link = buildDownloadLink(location.origin, out.id, out.key);
      // Match the download page's range for a four-digit UTC year.
      expiresAt = Number.isSafeInteger(out.expiresAt) && out.expiresAt > 0 && out.expiresAt <= 253_402_300_799
        ? out.expiresAt : 0;
      // Only the immutable upload request can supply the one-shot warning
      // on older servers. Never promote a missing count to unlimited.
      maxDownloads = out.maxDownloads ?? (opts.burnAfterRead ? 1 : undefined);
      ttlHours = out.ttlSeconds && out.ttlSeconds % 3600 === 0 ? out.ttlSeconds / 3600 : undefined;
      savedKey = !!owner && saveShareKey(owner, out.id, out.key, out.expiresAt, rememberKey);
      if (recover) {
        const saved = pendingShare(owner!);
        if (saved?.key === out.key) forgetShare(saved.file);
      }
    } catch (e2) {
      // User-initiated cancel: return to idle silently, not as an error.
      if (controller?.signal.aborted) { /* cancelled */ }
      else if (e2 instanceof UploadError && e2.status === 413) err = t.stored.errTooLarge;
      else if (e2 instanceof UploadError && e2.status === 429) err = t.stored.errQuota;
      // The share may exist without the key this tab held: say so, and never
      // invite a plain retry that would store and debit it a second time.
      else if (e2 instanceof UploadFinalizeError && e2.outcome === "unconfirmed") err = t.stored.errUnconfirmed;
      else err = t.stored.errUpload;
    } finally {
      releaseRefresh();
      finishing = false;
      busy = false;
      controller = null;
      activeOwner = undefined;
      if (canRecover) refreshPending();
    }
  }

  function cancel() {
    controller?.abort();
  }

  const copy = () => linkCopy.copy(link);
</script>

<section class="stored">
  <!-- The two link options are settings, so they are settings ROWS: label at the
       start, control at the end, hairline between. They were a wrapped strip of
       inline labels where the checkbox came before its own words and the select
       floated wherever the line broke. The <label>-wraps-its-input structure is
       unchanged — that is what gives each control its name — and so are `burn`
       and `ttl`. -->
  {#if pending && !busy}
    <p>{t.stored.resumeShare} · {formatSize(pending.size)}</p>
    <button class="btn" onclick={() => startUpload([], pending!)}>{t.stored.resumeShare}</button>
    <button class="btn btn-ghost" onclick={discard}>{t.stored.forgetShare}</button>
    <p class="notbackup">{t.stored.forgetHint}</p>
  {/if}
  <div class="opts">
    {#if canRecover && !pending}
      <label class="opt"><span class="opt-label">{t.stored.recoverable}</span><input type="checkbox" disabled={busy} bind:checked={durable} /></label>
    {/if}
    {#if session().user}
      <label class="opt"><span class="opt-label">{t.stored.rememberKey}</span><input type="checkbox" disabled={busy} bind:checked={rememberKey} /></label>
    {/if}
    <label class="opt"><span class="opt-label">{t.stored.burnLabel}</span><input type="checkbox" disabled={busy || !!pending} bind:checked={burn} /></label>
    <label class="opt"><span class="opt-label">{t.stored.ttlLabel}</span>
      <select disabled={busy || !!pending} bind:value={ttl}>
        {#each ttlChoices as secs (secs)}
          <option value={secs}>{ttlLabels[secs]}</option>
        {/each}
      </select>
    </label>
  </div>
  <!-- A standing limit, not an explanation: it stays in the open. -->
  <aside class="backup-note">
    <strong>{t.stored.backupTitle}</strong>
    <p>{t.stored.notBackup} <a href={legalUrl("terms", lang())} target="_blank" rel="noopener noreferrer">{t.legal.terms} ↗</a></p>
  </aside>

  <label
    class="pick"
    class:disabled={busy || !!pending}
    class:dragover={dragOver}
    ondragover={onDragOver}
    ondragleave={onDragLeave}
    ondrop={onDrop}
  >
    <input class="file-pick-input" type="file" multiple disabled={busy || !!pending} onchange={onPick} />
    <span>{busy ? t.stored.uploading : t.stored.pick}</span>
    <span class="drophint">{t.stored.dropHint}</span>
  </label>
  {#if hint}<span class="max-hint">{t.maxSize(hint)}</span>{/if}
  {#if folderUploadSupported}
    <label class="btn btn-ghost">
      <input class="file-pick-input" type="file" multiple webkitdirectory disabled={busy || !!pending} onchange={onPick} />
      {t.pair.stageAddFolder}
    </label>
  {/if}

  {#if bigBatch}<p class="bignote">{t.stored.bigNote}</p>{/if}

  {#if busy}
    <div class="progress-bar" role="progressbar" aria-label={finishing ? t.stored.finishing : phase === "uploading" ? t.stored.uploadingNow : t.stored.encrypting} aria-valuenow={progress} aria-valuemin="0" aria-valuemax="100"><div class="progress-fill" style:width="{progress}%"></div></div>
    <!-- 同 DownloadPage：百分比不进 live region，理由见那里的注释。 -->
    {#if phase === "uploading" && uploadSize > 0}
      <TransferDetails zh={lang()==="zh"} transfer={{sent:uploaded,total:uploadSize,status:finishing?"finishing":"sending",done:false}}/>
    {/if}
    <p class="phase">{finishing ? t.stored.finishing : phase === "uploading" ? `${t.stored.uploadingNow} ${progress}%` : `${t.stored.encrypting} ${progress}%`}</p>
    {#if rateText}<p class="phase rate">{rateText}</p>{/if}
    <button type="button" class="btn btn-ghost cancel" onclick={cancel}>{t.cancel}</button>
  {/if}

  {#if err}<p class="error">{err}</p>{/if}

  <TransferSpeedPref />

  {#if link}
    <p class="ready">{t.stored.linkReady}</p>
    <div class="receipt" role="status">
      {#if expiresAt > 0}
        <p>{#if ttlHours}{t.stored.retentionHours(ttlHours) + " · "}{/if}{t.stored.expiresOn(new Date(expiresAt * 1000).toLocaleString(lang()))}</p>
      {/if}
      <p class:caution={maxDownloads === 1 || maxDownloads === undefined}>
        {#if maxDownloads === undefined}{t.stored.limitUnknown}
        {:else if maxDownloads === 1}{t.stored.singleDownload}
        {:else if maxDownloads === 0}{t.stored.unlimitedDownloads}
        {:else}{t.stored.limitedDownloads(maxDownloads)}{/if}
      </p>
    </div>
    <p class="notbackup">{savedKey ? t.stored.keySaved : t.stored.saveLink}</p>
    <div class="row">
      <input readonly value={link} />
      <button class="btn btn-ghost" onclick={copy}>{linkCopy.value ? t.stored.copied : t.stored.copy}</button>
      {#if canShare()}<button class="btn btn-ghost" onclick={() => share({ title: "Relayium", url: link })}>{t.share}</button>{/if}
    </div>
    {#if qrDataUrl}<img class="qr" src={qrDataUrl} alt="QR" width="192" height="192" />{/if}

    <div class="cli">
      <p class="cli-h">{t.download.cli.heading}</p>
      <label class="cli-dest">
        <span>{t.stored.cliDestLabel}</span>
        <input bind:value={dest} placeholder="." spellcheck="false" autocapitalize="off" autocorrect="off" autocomplete="off" />
      </label>
      <p class="cli-hint">{t.stored.cliDestHint}</p>

      <h4>{t.download.cli.installedTitle}</h4>
      <p class="cli-intro">{t.download.cli.installedIntro}</p>
      <CommandBlock
        code={downCmd}
        title="relayium down"
        copyLabel={t.stored.cliCopy}
        copiedLabel={t.stored.copied}
        copyAria="{t.stored.cliCopy}: relayium down"
      />

      <details class="temp-cli">
        <summary>{t.download.cli.tempTitle}</summary>
        <p class="cli-intro">{t.download.cli.tempMeans}</p>
        <p class="curlnote">{t.download.cli.tempCurlNote}</p>
        <ol class="steps">
          {#each t.download.cli.steps as step, i (i)}
            <li>{step}</li>
          {/each}
        </ol>
        <CommandBlock
          code={tempScript}
          title="temporary · verified"
          copyLabel={t.stored.cliCopy}
          copiedLabel={t.stored.copied}
          copyAria="{t.stored.cliCopy}: {t.download.cli.tempTitle}"
        />
        <p class="attest">{t.download.cli.verified}</p>
        <p class="attest">{t.download.cli.keyStaysLocal}</p>
        <h4>{t.download.cli.windowsTitle}</h4>
        <p class="cli-intro">{t.download.cli.windowsNote}</p>
        <CommandBlock
          code={windowsScript}
          title="powershell · pinned SHA-256"
          copyLabel={t.stored.cliCopy}
          copiedLabel={t.stored.copied}
          copyAria="{t.stored.cliCopy}: {t.download.cli.windowsTitle}"
        />
      </details>
    </div>
  {/if}
</section>

<style>
  .stored { display: flex; flex-direction: column; }

  /* One grouped card, two rows. `--shell-*` with a fallback: inside the four
     transfer destinations these are the reference's neutral card and hairline;
     anywhere else they fall back to the site's own tokens, so this component
     still renders correctly if it is ever used outside the shell. */
  .opts {
    margin-block-end: var(--space-3);
    border: 1px solid var(--shell-card-border, var(--border));
    border-radius: var(--radius-card, var(--radius));
    background: var(--shell-card, var(--surface));
    overflow: clip;
  }
  .opt {
    display: flex; align-items: center; gap: var(--space-3);
    min-block-size: var(--row-min-h, 40px);
    padding-block: var(--space-2); padding-inline: 14px;
    border-block-end: 1px solid var(--shell-sep, var(--border));
    font-size: var(--fs-xs); cursor: pointer;
  }
  .opt:last-child { border-block-end: 0; }
  .opt:hover { background: var(--shell-row-hover, transparent); }
  .opt-label { color: var(--text); }
  /* The control is the row's value: it goes to the end, whichever it is. */
  .opt input, .opt select { margin-inline-start: auto; flex: none; }
  .opt input[type="checkbox"] { inline-size: 16px; block-size: 16px; }
  @media (pointer: coarse) { .opt { min-block-size: 44px; } }

  /* The picker is the reference's inset drop target: 1.5px dashed, its own
     radius, lead line and hint stacked, and a real dragover state. */
  .pick {
    display: flex; flex-direction: column; align-items: center; justify-content: center;
    gap: 6px; text-align: center;
    padding: var(--space-5) var(--space-4);
    border: 1.5px dashed var(--control-border); border-radius: 10px;
    background: var(--shell-card, transparent);
    font-size: var(--fs-sm); font-weight: 500; color: var(--text-h);
    cursor: pointer;
    transition: border-color .15s ease, background-color .15s ease, transform .15s ease;
  }
  .pick:hover { border-color: var(--accent-border); }
  .pick.dragover { border-color: var(--accent); background: var(--accent-bg); transform: scale(1.01); }
  .pick.disabled { opacity: .6; cursor: not-allowed; }
  .pick .drophint { inline-size: auto; font-size: var(--fs-xs); font-weight: 400; line-height: 1.5; color: var(--text); }
  @media (prefers-reduced-motion: reduce) {
    .pick { transition: none; }
    .pick.dragover { transform: none; }
  }
  .max-hint { display: block; margin-top: var(--space-2); font-size: var(--fs-xs); color: var(--text); }
  .backup-note { margin: var(--space-3) 0; padding: var(--space-3) var(--space-4); border-inline-start: 3px solid var(--accent-action); background: var(--surface); color: var(--text-h); font-size: var(--fs-sm); line-height: 1.55; }
  .backup-note p { margin: .25em 0 0; color: var(--text); }
  .backup-note a { color: var(--accent-fg); text-decoration: underline; text-underline-offset: 2px; white-space: nowrap; }
  .notbackup { margin: var(--space-2) 0 0; font-size: var(--fs-xs); color: var(--text); }
  .bignote {
    margin: var(--space-3) 0 0; padding: var(--space-3) var(--space-4);
    border-radius: var(--radius-sm); background: var(--code-bg); border: 1px solid var(--accent-border);
    font-size: var(--fs-xs); line-height: 1.55; color: var(--text-h);
  }
  /* 其余进度条样式在 app.css 的 .progress-bar/.progress-fill；这里只留本页的间距。 */
  .progress-bar { margin-top: var(--space-3); }
  .phase { margin: var(--space-2) 0 0; font-size: var(--fs-xs); color: var(--text); }
  .cancel { align-self: flex-start; margin-top: var(--space-3); }
  .ready { color: var(--text-h); font-size: var(--fs-sm); margin: var(--space-3) 0 var(--space-2); }
  .receipt { color: var(--text); font-size: var(--fs-sm); line-height: 1.5; }
  .receipt p { margin: 0; }
  .receipt .caution { color: var(--text-h); font-weight: 600; }
  .row { display: flex; gap: var(--space-2); }
  .row input {
    flex: 1; min-width: 0; font: inherit; font-size: var(--fs-xs); padding: var(--space-2) var(--space-3);
    border-radius: var(--radius-sm); border: 1px solid var(--border); background: var(--bg); color: var(--text-h);
  }
  .row .btn { padding: var(--space-2) var(--space-4); white-space: nowrap; }
  .qr { margin-top: var(--space-3); }
  .error { color: var(--danger); font-size: var(--fs-xs); margin-top: var(--space-3); }

  .cli { margin-top: var(--space-4); padding-top: var(--space-4); border-top: 1px solid var(--border); }
  .cli-h { margin: 0; font-size: var(--fs-sm); color: var(--text-h); font-weight: 600; }
  .cli h4 { margin: var(--space-4) 0 0; font-size: var(--fs-xs); color: var(--text-h); }
  .cli-intro { margin: var(--space-2) 0 0; font-size: var(--fs-xs); color: var(--text); line-height: 1.5; }
  .cli-dest { display: flex; align-items: center; gap: var(--space-2); margin-top: var(--space-3); font-size: var(--fs-xs); color: var(--text); }
  .cli-dest span { flex: none; }
  .cli-dest input {
    flex: 1; min-width: 0; font: inherit; font-size: var(--fs-xs); padding: var(--space-2) var(--space-3);
    border-radius: var(--radius-sm); border: 1px solid var(--border); background: var(--bg); color: var(--text-h);
  }
  .cli-hint { margin: var(--space-2) 0 0; font-size: var(--fs-xs); color: var(--text); line-height: 1.5; }
  .cli :global(.term) { margin-top: var(--space-3); }
  .temp-cli { margin-top: var(--space-4); border-top: 1px solid var(--border); padding-top: var(--space-4); }
  .temp-cli summary { cursor: pointer; color: var(--text-h); font-size: var(--fs-xs); font-weight: 600; }
  .curlnote, .attest, .steps { font-size: var(--fs-xs); line-height: 1.55; color: var(--text); }
  .curlnote { padding: var(--space-3); border: 1px solid var(--border); border-radius: var(--radius-sm); background: var(--code-bg); }
  .steps { padding-inline-start: var(--space-5); }

</style>

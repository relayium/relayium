<script lang="ts">
  import { onMount, onDestroy } from "svelte";
  import { lang } from "./i18n.svelte";
  import { recoveryAvailable } from "./upload-recovery";
  import { tokenHash } from "./collection-keys";
  import { accepts, checkedSender, sweepGuest, RecoverySpace, guestOffer, discardGuest, type GuestOffer, CollectionLimit, openInvite, parseInvite, prepare, selectionSize, size, submit,
    type Invite, type SubmissionStage } from "./collection";
  import { holdCollection } from "./collection-activity.svelte";
  import { filesFromDataTransfer, hasFiles, pickedFromInput, type PickedFile } from "./drag";
  import { folderUploadSupported } from "./platform";
  import { UploadError, type UploadProgress } from "./stored-file";
  import "./collection.css";

  const zh = $derived(lang() === "zh");
  let password = $state("");
  let previousFormat = $state(false);
  let name = $state(""), contact = $state(""), note = $state("");
  let address = $state<ReturnType<typeof parseInvite>>();
  let info = $state<Invite>();
  let files = $state.raw<PickedFile[]>([]);
  let error = $state(""), challenge = $state(false);
  let busy = $state(false), scanning = $state(false), dragging = $state(false);
  let progress = $state.raw<UploadProgress>();
  let stage = $state<SubmissionStage>("preparing");
  let recover = $state(false), pending = $state<GuestOffer>();
  const supported = recoveryAvailable() && typeof indexedDB !== "undefined";
  let reference = $state(""), proof=$state(""), copied=$state(false);
  let answers=$state<string[]>([]);
  let duplicate=$state(false), confirmed=$state(false);
  let offline=$state(false), resumeWhenOnline=false;
  let stamp="";
  let checkingRepeat = $state(false);
  let submittedNames=$state.raw<string[]>([]);
  let opens=$state(0), remaining=$state(0);
  $effect(()=>{
    if(!opens)return;
    const tick=()=>{
      remaining=Math.max(0,opens-Math.floor(Date.now()/1000));
      if(!remaining && !busy && !offline){
        opens=0;
        void unlock(true);
      }
    };
    const timer=setInterval(tick,1000);
    return ()=>clearInterval(timer);
  });
  function checkRepeat(list:PickedFile[]){
    duplicate=confirmed=checkingRepeat=false;
    stamp="";
    if(!address||!list.length)return;
    const token=address.token;
    checkingRepeat=true;
    void tokenHash(JSON.stringify([token,list.map(p=>[p.file.name,p.file.size,p.file.lastModified]).sort()])).then(hash=>{
      if(files!==list)return;
      stamp=hash;
      duplicate=Number(sessionStorage.getItem("collect-confirmed/"+hash))>Date.now()-86400000;
    }).catch(()=>{}).finally(()=>{ if(files===list) checkingRepeat=false; });
  }
  function connection(){
    offline=!navigator.onLine;
    if(!offline&&resumeWhenOnline&&pending&&!pending.expired&&!busy){
      resumeWhenOnline=false;
      void send();
    }
  }
  onMount(()=>{
    connection();
    window.addEventListener("online",connection);window.addEventListener("offline",connection);
    return ()=>{window.removeEventListener("online",connection);window.removeEventListener("offline",connection);};
  });
  async function copyProof(){
    try{await navigator.clipboard.writeText(proof);copied=true;}
    catch{error=zh?"请手动复制凭证。":"Copy the receipt manually.";}
  }
  let done = $state(false);
  let filePicker = $state<HTMLInputElement>();
  let directoryPicker = $state<HTMLInputElement>();
  let upload = $state<AbortController>();
  const total = $derived(selectionSize(files).plain);
  const percent = $derived(progress?.total ? Math.min(99, Math.floor(progress.sent * 100 / progress.total)) : 0);
  const caption = $derived(stage === "finishing" ? (zh ? "正在确认提交" : "Confirming submission")
    : stage === "reconnecting" ? (zh ? "正在恢复传输" : "Reconnecting")
    : stage === "preparing" ? (zh ? "正在加密" : "Encrypting") : (zh ? "正在上传" : "Uploading"));

  function message(e: unknown) {
    if (e instanceof RecoverySpace || (e instanceof DOMException && e.name === "QuotaExceededError"))
      return zh ? "本机可用空间不足。请释放空间，或取消勾选暂存后重新提交。" : "Insufficient local storage. Free space or turn off recovery and submit again.";
    if(e instanceof CollectionLimit && e.reason==="scheduled")return (zh?"开放时间为 ":"Opens ")+new Date((e.start??0)*1000).toLocaleString();
    if (e instanceof CollectionLimit)
      return e.reason === "frozen" ? (zh ? "收件人已暂时冻结此地址，请稍后再试。" : "This address is temporarily frozen. Try again later.")
        : e.reason === "busy" ? (zh ? "收件人正在接收其他文件，请稍后重试。" : "The recipient has other uploads in progress. Try again shortly.")
        : (zh ? "此地址暂时没有剩余额度，请联系收件人。" : "This address is at its limit. Contact the recipient.");
    if (e instanceof UploadError) {
      if (e.status === 409) return zh ? "收件设置已变更，请重新打开链接，查看当前加密说明后再提交。" : "Collection settings changed. Reopen the link and review the encryption notice before submitting.";
      if (e.status === 410 || e.status === 404) return zh ? "收件地址已失效或暂停。请联系收件人。" : "This address is inactive. Contact the recipient.";
      if (e.status === 401) return zh ? "密码不正确或已更换。请向收件人确认。" : "Check the current code with the recipient.";
      if (e.status === 429) return zh ? "当前额度已满或尝试次数过多，请稍后再试。" : "Limit reached or too many attempts. Try again later.";
      if (e.status === 413) return zh ? "可用额度不足，请减少文件后再试。" : "The available limit is too low. Try fewer files.";
    }
    return zh ? "连接中断，请检查网络后重试。" : "Check your connection and try again.";
  }
  async function unlock(silent = false) {
    if (!address || busy) return;
    opens=0;
    busy = true; error = "";
    try { info = await openInvite(address.token, password, address.key); }
    catch (e) {
      if(e instanceof CollectionLimit && e.reason==="scheduled" && e.start){
        // If this device's clock is fast, do not hammer an unopened link.
        remaining=Math.max(15,e.start-Math.floor(Date.now()/1000));
        opens=Math.floor(Date.now()/1000)+remaining;
      }
      const denied = e instanceof UploadError && e.status === 401;
      if (denied) challenge = true;
      if (!silent || !denied) error = message(e);
    } finally { busy = false; }
  }
  onMount(() => { void enter(); });
  async function enter() {
    try {
      address = parseInvite(location.pathname, location.hash);
      if (supported) {
        busy = true;
        await sweepGuest().catch(() => {});
        pending = await guestOffer(address.token).catch(() => undefined);
        busy = false;
      }
      // A browser can autofill the PIN as soon as the input mounts. Wait
      // until the recovery check no longer holds the busy flag.
      challenge = address.fixed;
      if (!pending && !address.fixed) void unlock(true);
    } catch (e) { error = message(e); }
  }
  onDestroy(() => upload?.abort());

  function append(picked: PickedFile[]) {
    if (!info) return;
    const list = [...files, ...picked];
    const { plain, wire } = selectionSize(list);
    error = "";
    if (!picked.length || !plain) error = zh ? "请至少选择一个有内容的文件。" : "Choose at least one nonempty file.";
    else if(list.some(p=>!accepts(p.file.name,info?.form?.extensions??[])))error=(zh?"只接受以下扩展名 ":"Allowed extensions ")+info.form?.extensions?.join(", ");
    else if (list.length > info.files) {
      const over = list.length - info.files;
      error = zh ? "超出 " + over + " 个文件，文件夹内的文件会逐个计数。" : "Over the limit by " + over + " file(s). Each file in a folder counts.";
    } else if (plain > info.remaining) {
      const extra = size(plain - info.remaining);
      error = zh ? "超出可提交大小 " + extra + "，请减少文件。" : "Over the available size by " + extra + ". Choose fewer files.";
    } else if (info.maxWire !== undefined && wire > info.maxWire) {
      error = zh ? "加密后超出传输上限，请减少文件。" : "The encrypted batch is too large. Choose fewer files.";
    } else {
      try { prepare(list, info); files = list; checkRepeat(list); }
      catch { error = zh ? "文件名重复、无效或清单过长。" : "Duplicate or invalid name, or the file list is too long."; }
    }
  }
  function choose(input: HTMLInputElement) {
    if (!info || busy || !input.files?.length) return;
    append(pickedFromInput(input.files));
    input.value = "";
  }
  async function drop(e: DragEvent) {
    dragging = false;
    if (!e.dataTransfer || !hasFiles(e.dataTransfer.types)) return;
    e.preventDefault();
    if (!info || busy || done) return;
    busy = scanning = true;
    try { append(await filesFromDataTransfer(e.dataTransfer)); }
    catch { error = zh ? "读取文件夹失败，请重新选择。" : "Could not read that folder. Choose it again."; }
    finally { busy = scanning = false; }
  }

  async function send() {
    if (done || !address || busy || checkingRepeat || (!pending && (!info || !total))) return;
    error = ""; busy = true; progress = undefined; stage = "preparing";
    upload = new AbortController();
    const release = holdCollection();
    try {
      const values=info?.form?.fields?.map((field,i):[string,string]=>[field,answers[i]?.trim()??""]);
      if(!pending && values?.some(([,v])=>!v)){error=zh?"请填写收件人要求的字段。":"Complete the required fields.";return;}
      if(!pending&&duplicate&&!confirmed){error=zh?"请确认要再次提交相同文件。":"Confirm the duplicate submission.";return;}
      const sender = { name:name.trim(), contact:contact.trim(), note:note.trim(),answers:values };
      if (!pending && (sender.name || sender.contact || sender.note || values?.length) && (!checkedSender(sender) || (values?.length && !checkedSender(sender)?.answers))) {
        error = zh ? "请移除留言中的特殊控制字符。" : "Remove control characters from your message.";
        return;
      }
      reference = await submit(address.token, password, info, files, upload.signal, p => progress = p, phase => stage = phase, recover, pending, sender);
      proof=[reference,new Date().toLocaleString(),(pending?.files??files.length)+(zh?" 个文件":" files"),size(pending?.bytes??total)].join(" · ");
      if(stamp)try{sessionStorage.setItem("collect-confirmed/"+stamp,String(Date.now()));}catch{/* optional */}
      submittedNames=files.map(item=>item.path??item.file.name);
      done = true; answers=[]; password = ""; name = contact = note = ""; files = []; pending = undefined;
    } catch (e) {
      if (recover || pending) pending = await guestOffer(address.token).catch(() => pending);
      if (pending) {
        resumeWhenOnline=!navigator.onLine&&!upload.signal.aborted;
        files = []; password = ""; info = undefined;
        error = upload.signal.aborted ? (zh ? "传输已暂停。" : "Upload paused.") :
          (zh ? "未完成。请检查网络、地址有效期及其他标签页后继续。" : "Check the network, address expiry and other tabs before continuing.");
        return;
      }
      error = upload.signal.aborted ? (zh ? "已取消" : "Cancelled") :
        (stage as SubmissionStage) === "finishing" && !(e instanceof UploadError)
          ? (zh ? "提交结果未确认，请先向收件人核对。" : "Delivery unconfirmed. Check with the recipient before retrying.") : message(e);
      if (e instanceof UploadError && [401, 410].includes(e.status)) {
        info = undefined; password = ""; challenge = e.status === 401 || address.fixed;
      }
    } finally { release(); busy = false; upload = undefined; }
  }
</script>

<svelte:window ondrop={drop}
  ondragover={e => { if (hasFiles(e.dataTransfer?.types)) { e.preventDefault(); dragging = !busy; } }}
  ondragleave={e => { if (!e.relatedTarget) dragging = false; }} />

<section class="collection page-enter">
  <header class="ui-page-head">
    <h1>{zh ? "提交文件" : "Send files"}</h1>
    <p class="tagline">{zh ? "无需登录。上传前，浏览器会在本机加密文件。" : "No account needed. Your browser encrypts files before upload."}</p>
  </header>
  {#if error}<p role="alert">{error}</p>{/if}
  {#if opens}
    <p>{zh?"自动重新检查倒计时":"Checking again in"} {Math.floor(remaining/60)}:{String(remaining%60).padStart(2,"0")}</p>
  {/if}
  {#if done}
    <div class="box" role="status">
      {#if info?.form?.thanks}<p class="note"><bdi>{info.form.thanks}</bdi></p>{/if}
      <h2>{zh ? "提交成功" : "Files submitted"}</h2>
      {#if submittedNames.length}
        <details><summary>{zh?"本次提交的文件":"Submitted files"} · {submittedNames.length}</summary>
          <ul>{#each submittedNames as file}<li><bdi>{file}</bdi></li>{/each}</ul>
        </details>
      {/if}
      {#if reference}
        <p>{zh ? "回执编号" : "Reference"} <code>{reference}</code></p>
        <small>{proof}</small>
        <div class="actions"><button onclick={copyProof}>{copied?(zh?"已复制":"Copied"):(zh?"复制凭证":"Copy receipt")}</button>
          <a download="Relayium-receipt.txt" href={"data:text/plain;charset=utf-8,"+encodeURIComponent(proof)}>{zh?"保存凭证":"Save receipt"}</a>
        </div>
        <small>{zh?"可把编号告诉收件人，方便核对。凭编号无法下载文件。":"Share this reference with the recipient to identify the batch. It cannot download files."}</small>
      {/if}
      <p>{zh ? "收件人现在可以查看这批文件。你可以关闭当前页面。" : "The recipient can now review your files. You can close this page."}</p>
    </div>
  {:else if pending}
    {@const item = pending}
    <div class="box resume">
      <p>{zh ? "续传沿用开始上传时的收件方式。使用账号收件时，服务器保管密钥，能解密文件和留言。" : "Resume uses the original collection settings. With account access, the server holds the key and can decrypt files and messages."}</p>
      {#if item.expired}
        <h2>{zh ? "上次上传已失效" : "Upload expired"}</h2>
        <p>{zh ? "请清除本机暂存，重新选择文件。已完成的提交不受影响。" : "Clear the temporary copy to choose files again. Completed submissions are unaffected."}</p>
        <button class="primary" disabled={busy} onclick={async () => {
          if (!address || busy) return;
          busy=true;
          try {
            await discardGuest(address.token,item);
            pending=undefined; info=undefined; files=[]; password=""; error=""; busy=false;
            await enter();
          } catch { error=zh?"请先关闭其他传输页面。":"Close other upload tabs first."; }
          finally {busy=false;}
        }}>{zh?"清除并重新选文件":"Clear and choose files again"}</button>
      {:else}
      <h2>{zh ? "继续上次的提交" : "Resume your submission"} · {size(item.bytes)}</h2>
      <p>{zh ? "密文已保存在此浏览器。空闲约一小时、地址关闭或密码更换后，传输可能失效。" : "An encrypted copy is stored in this browser. The upload can expire after an idle hour, address closure or a password change."}</p>
      {#if upload}
        <progress value={percent} max="100" aria-label={caption}></progress>
        <span role="status">{caption} · {percent}%</span>
        <button disabled={stage === "finishing"} onclick={() => upload?.abort()}>{zh ? "暂停" : "Pause"}</button>
      {:else}
        <div class="actions">
          <button class="primary" disabled={busy} onclick={send}>{item.finishing ? (zh ? "确认上次结果" : "Check previous result") : (zh ? "继续上传" : "Resume upload")}</button>
          <button disabled={busy} onclick={async () => {
            if (!address || !confirm(zh ? "清除后无法继续上传。已完成的提交不会被撤回。确定清除？" : "You cannot resume after clearing. Completed submissions cannot be recalled. Clear this task?")) return;
            busy = true;
            try {
              await discardGuest(address.token,item);
              pending = undefined; error = ""; busy = false; await enter();
            } catch { error = zh ? "请先关闭其他传输页面。" : "Close other upload tabs first."; }
            finally { busy = false; }
          }}>{zh ? "清除本机任务" : "Discard local task"}</button>
        </div>
      {/if}
      {/if}
    </div>
  {:else if info}
    <div class="box">
      {#if info.accountManaged}
        <div class="guest-notice">
          <strong>{zh ? "此链接使用账号收件" : "This link uses account access"}</strong>
          <p>{zh
            ? "收件人可在任意浏览器登录下载。Relayium 服务器加密保存收件密钥，能解密你的文件、文件名和留言。此方式不提供端到端加密。收件密码只控制上传。"
            : "The recipient can sign in to download in any browser. Relayium stores the receiving key encrypted. The server can decrypt your files, names and messages. This is not end-to-end encrypted. Upload passwords only control submission."}</p>
        </div>
      {:else}
        <small class="local-notice">{zh
          ? "收件人目前自行保管密钥。如果以后启用账号收件，服务器也能解密本次提交的文件、文件名和留言。"
          : "The recipient currently holds the key. If they later enable account access for this link, the server will also be able to decrypt these files, names and messages."}</small>
      {/if}
      {#if info.style && (info.style.brand || info.style.welcome)}
        <div class="collection-brand" data-theme={info.style.theme}>
          {#if info.style.brand}<strong><bdi>{info.style.brand}</bdi></strong>{/if}
          {#if info.style.welcome}<p class="note"><bdi>{info.style.welcome}</bdi></p>{/if}
        </div>
      {/if}
      <h2>{info.title}</h2>
      {#if info.remainingCount!==undefined}<small>{zh?"剩余可提交次数 ":"Submissions remaining "}{info.remainingCount}</small>{/if}
      {#if info.form?.extensions?.length}<small>{zh?"支持 ":"Accepted "}{info.form.extensions.join(", ")}</small>{/if}
      {#if info.form?.fields?.length}
        <div class="fields">{#each info.form.fields as field,i}<label><bdi>{field} *</bdi><input required disabled={busy} maxlength="160" autocomplete="off" bind:value={answers[i]}/></label>{/each}</div>
        <small>{zh?"回答将加密交给收件人，请勿提供密码、PIN 或验证码。":"Answers are encrypted for the recipient. Never enter passwords, PINs or verification codes."}</small>
      {/if}
      {#if info.description}<p class="note">{info.description}</p>{/if}
      {#if !address?.fixed}<small>{zh ? "截止时间 " : "Closes "}{new Date(info.expires * 1000).toLocaleString()}</small>{/if}
      <div class="drop-area" class:dragging>
        <strong>{files.length}/{info.files}{zh ? " 个文件" : " files"} · {size(total)} / {size(info.remaining)}</strong>
        <div class="actions">
          <input hidden type="file" multiple accept={info.form?.extensions?.map(x=>"."+x).join(",")} bind:this={filePicker} onchange={e => choose(e.currentTarget)} />
          <input hidden type="file" multiple webkitdirectory bind:this={directoryPicker} onchange={e => choose(e.currentTarget)} />
          <button disabled={busy} onclick={() => filePicker?.click()}>{zh ? "选择文件" : "Choose files"}</button>
          {#if folderUploadSupported}<button disabled={busy} onclick={() => directoryPicker?.click()}>{zh ? "选择文件夹" : "Choose folder"}</button>{/if}
        </div>
        {#if scanning}<small role="status">{zh ? "正在读取文件夹…" : "Reading folder…"}</small>
        {:else}<small class="drag-note">{zh ? "也可将文件或文件夹拖到这里" : "Or drop files or folders here"}</small>{/if}
      </div>
      {#if files.length}
        {#if duplicate}<label class="check"><input type="checkbox" bind:checked={confirmed}/>{zh?"此页面曾提交同名、同大小和修改时间的文件，确认再次提交":"A similar selection was sent from this tab. Submit again"}</label>{/if}
        {#if supported&&!recover&&total>=32*1024*1024}<small>{zh?"文件较大，建议在私人设备开启续传。":"Large upload. Consider recovery on a private device."}</small>{/if}
        {#if offline}<small role="status">{zh?"网络已断开，正在等待恢复。":"Offline. Waiting for a connection."}</small>{/if}
        <details class="sender-note">
          <summary>{zh ? "给收件人留言（选填）" : "Message to recipient (optional)"}</summary>
          <small>{zh ? "仅随文件清单一起加密。请勿填写密码或 PIN。" : "Encrypted with the file list. Do not include passwords or PINs."}</small>
          <div class="fields">
            <label>{zh ? "称呼" : "Name"}<input disabled={busy} maxlength="60" autocomplete="off" bind:value={name} /></label>
            <label>{zh ? "联系方式" : "Contact"}<input disabled={busy} maxlength="120" autocomplete="off" bind:value={contact} /></label>
          </div>
          <label>{zh ? "留言" : "Message"}<textarea disabled={busy} maxlength="500" rows="2" bind:value={note}></textarea></label>
        </details>
        {#if supported}
          <label class="check"><input type="checkbox" class="resume-choice" bind:checked={recover} disabled={busy} />
            {zh ? "允许在本机暂存密文，上传时关页后可用原链接继续" : "Keep an encrypted copy for recovery from this link after closing the tab"}
          </label>
          {#if recover}<small>{zh ? "需额外空间。加密完成后方可续传，请勿在公用设备开启。完成或手动清除后删除。再次访问时清理超过 24 小时的暂存，服务端空闲约 1 小时后可能失效。" : "Requires free space. Resume is available after encryption. Avoid shared devices. Cleared on success, discard or next visit after 24 hours. Server sessions may expire after an hour idle."}</small>{/if}
        {/if}
        <ul>{#each files as item,i}
          <li class="line"><bdi>{item.path ?? item.file.name}</bdi>
            <small>{size(item.file.size)}</small>
            <button disabled={busy} aria-label={(zh ? "移除" : "Remove") + " " + (i + 1) + " · " + (item.path ?? item.file.name)}
              onclick={() => { files = files.filter((_, j) => i !== j); checkRepeat(files); error = ""; }}>{zh ? "移除" : "Remove"}</button>
          </li>
        {/each}</ul>
        {#if upload}
          <progress value={percent} max="100" aria-label={caption}></progress>
          <div class="line">
            <span role="status">{caption} · {percent}%
              {#if stage === "sending" && progress?.rate}
                · {size(Math.round(progress.rate))}/s
                {#if progress.etaMs && progress.etaMs >= 1000}
                  · {zh ? "预计剩余 " : "About "}{Math.ceil(progress.etaMs/1000)}{zh ? " 秒" : " s left"}
                {/if}
              {/if}
            </span>
            <button disabled={stage === "finishing"} onclick={() => upload?.abort()}>{recover && stage !== "preparing" ? (zh ? "暂停" : "Pause") : (zh ? "取消" : "Cancel")}</button>
          </div>
        {:else}
          <div class="actions">
            <button class="primary" disabled={!total || busy || checkingRepeat || offline || (duplicate&&!confirmed)} onclick={send}>{zh ? "加密并提交" : "Encrypt and submit"} · {size(total)}</button>
            <button disabled={busy} onclick={() => {files = []; error = "";}}>{zh ? "清空" : "Clear"}</button>
          </div>
        {/if}
      {/if}
      <small>{zh ? "请确认这是你认识的收件人。提交后无法查看或撤回文件。" : "Check that you trust the recipient. You cannot view or recall files after sending."}</small>
    </div>
  {:else if opens}
    <small>{zh?"保持本页打开即可自动重试。":"Keep this page open to retry automatically."}</small>
  {:else if address && challenge}
    <form class="box" onsubmit={e => {e.preventDefault(); void unlock();}}>
      {#if address.token.startsWith("email:")}
        <label>{previousFormat ? (zh ? "旧版收件密码" : "Previous upload password") : (zh ? "6 位数字收件密码" : "6-digit upload password")}
          <input class="personal-password" type="password" autocomplete="off" disabled={busy} required
            inputmode={previousFormat ? "text" : "numeric"} maxlength={previousFormat ? 72 : 6}
            pattern={previousFormat ? undefined : "[0-9]{6}"} bind:value={password} />
        </label>
        <small>{zh ? "请输入收件人给你的密码。无需注册或登录。" : "Enter the password from the recipient. No sign-in required."}</small>
      {:else if address.fixed}
        <label>{zh ? "收件人提供的 6 位 PIN" : "6-digit PIN from the recipient"}
          <input type="password" class="collection-pin" disabled={busy} inputmode="numeric" oninput={e=>{
            password=e.currentTarget.value.replace(/\D/g,"").slice(0,6);e.currentTarget.value=password;
            if(password.length===6&&!busy)void unlock();
          }} onpaste={e=>{
            const digits=e.clipboardData?.getData("text").replace(/[\s-]/g,"");
            if(digits&&/^\d{6}$/.test(digits)){e.preventDefault();password=digits;void unlock();}
          }} pattern={"[0-9]{6}"} maxlength="6" autocomplete="one-time-code" bind:value={password} required />
        </label>
      {:else}
        <label>{zh ? "收集密码" : "Collection password"}<input type="password" maxlength="72" autocomplete="off" required bind:value={password} /></label>
      {/if}
      <button class="primary" disabled={busy}>{zh ? "继续" : "Continue"}</button>
      {#if address.token.startsWith("email:")}
        <button type="button" class="previous-password" disabled={busy} onclick={()=>{previousFormat=!previousFormat;password=error="";}}>
          {previousFormat ? (zh ? "使用 6 位数字" : "Use 6 digits") : (zh ? "使用旧版密码" : "Use previous password format")}
        </button>
      {/if}
    </form>
  {:else if busy}
    <p role="status">{zh ? "正在检查收件地址…" : "Checking address…"}</p>
  {:else if address}
    <button onclick={() => unlock()}>{zh ? "重试" : "Retry"}</button>
  {/if}
</section>

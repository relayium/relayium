<script lang="ts">
  import { onDestroy, untrack } from "svelte";
  import { session } from "./auth.svelte";
  import { setLoginOpen } from "./login.svelte";
  import { confirmDialog } from "./confirm-dialog.svelte";
  import { lang } from "./i18n.svelte";
  import { UploadError } from "./stored-file";
  import type { DeviceRow } from "./device-list";
  import { destinations, forward, forwardLimit } from "./collection-forward";
  import { updateLimits } from "./collection";
  import { savedHere, remember } from "./collection-history";
  import { sweepGuest, watchSubmissions, dashboard, createLink, modify, inspect, discard, size, saveReviewed,
    type Dashboard, type Link, type Review, type Receipt } from "./collection";
  import CollectionOptions from "./CollectionOptions.svelte";
  import { notifyTransfer } from "./notify";
  import CollectionBackup from "./CollectionBackup.svelte";
  import { holdCollection } from "./collection-activity.svelte";
  import CollectionLink from "./CollectionLink.svelte";
  import "./collection.css";

  const zh = $derived(lang() === "zh");
  const owner = $derived(session().user?.id);
  let data = $state.raw<Dashboard>();
  let refreshError = $state("");
  let busy = $state(false), error = $state(""), status = $state("");
  let form = $state<"fixed" | "link" | "">("");
  let title = $state(""), description = $state(""), password = $state("");
  let files = $state(1), count = $state(1), mb = $state(1), hours = $state(1), weekly = $state(true);
  let inspected = $state.raw<Review[]>([]);
  let chosen = $state<string[]>([]);
  let saving = $state<AbortController>();
  let latest = 0, tag = "";
  let refresh: AbortController | undefined;
  let filterLink = $state(""), sort = $state("recent"), dateFilter = $state(""), search = $state("");
  let moreBusy = $state(false);
  let targets = $state.raw<DeviceRow[]>([]);
  let forDevice = $state(""), linkChoices = $state<string[]>([]);
  let batchFiles = $state(1), batchCount = $state(1), batchMB = $state(1);
  let thisVisit = $state<Record<string,boolean>>({});
  const countShown = $derived(data?.total ?? data?.entries.length ?? 0);
  let saved = $state<Record<string, "local" | "browser">>({});
  let time = $state(Date.now() / 1000);
  let browserAlerts = $state(false);
  let keyVersion = $state(0);
  const linksById = $derived(new Map(data?.links.map(l => [l.id,l])));
  const reviewById = $derived(new Map(inspected.map(v => [v.receipt.fileId, v])));
  const visible = $derived.by(() => {
    const query = search.trim().normalize("NFC").toLowerCase();
    return (data?.entries ?? []).filter(e => {
      if ((filterLink && e.link !== filterLink) || (sort === "pending" && saved[e.fileId] === "local")) return false;
      if (!query) return true;
      const manifest = reviewById.get(e.fileId)?.manifest;
      return [linksById.get(e.link)?.title,manifest?.sender?.name,manifest?.sender?.contact,manifest?.sender?.note,
        ...manifest?.files.map(f => f.name) ?? []].some(field => field?.normalize("NFC").toLowerCase().includes(query));
    });
  });
  let received = $state<HTMLHeadingElement>();
  const active = $derived(data?.links.filter(l => l.state === "open" || l.state === "paused") ?? []);
  const pickedLinks = $derived(active.filter(l => linkChoices.includes(l.id)));
  const fixed = $derived(active.find(l => l.fixed));
  const temporary = $derived(active.filter(l => !l.fixed).length);
  const selected = $derived(visible.flatMap(e => {
    const review = reviewById.get(e.fileId);
    return review && chosen.includes(e.fileId) ? [review] : [];
  }));
  function problem(e: unknown) {
    if (e instanceof UploadError && e.status === 429) return zh ? "已达到当前额度，请稍后重试。" : "Limit reached. Try again later.";
    if (e instanceof UploadError && e.status === 400) return zh ? "请检查填写的上限和密码长度。" : "Check the limits and password length.";
    return zh ? "操作未完成。请检查网络、登录状态和浏览器存储权限。" : "Check your connection, sign-in and browser storage access.";
  }

  function page(cursor = "") {
    const query = new URLSearchParams({limit:"20",order:sort === "expiry" ? "expiry" : "recent"});
    if (filterLink) query.set("link",filterLink);
    if (cursor) query.set("cursor",cursor);
    if (dateFilter) {
      const day = new Date(dateFilter+"T00:00:00");
      if (day.getTime()>0) {
        query.set("from",String(day.getTime()/1000));
        day.setDate(day.getDate()+1);
        query.set("until",String(day.getTime()/1000));
      }
    }
    return query;
  }
  function filtersChanged() {
    chosen = [];
    queueMicrotask(() => { if (owner) void sync(owner,true); });
  }
  async function more() {
    if (!owner || !data?.next || busy || moreBusy) return;
    const id = owner, snapshot = data;
    moreBusy = true;
    try {
      const result = await dashboard("",undefined,page(snapshot.next));
      if (!result || owner!==id || data!==snapshot || result.data.owner!==id) return;
      if (result.data.version !== snapshot.version || result.data.total !== snapshot.total) {
        await sync(id,true); return;
      }
      const seen = new Set(snapshot.entries.map(e => e.fileId));
      data = {...snapshot,next:result.data.next,entries:[...snapshot.entries,...result.data.entries.filter(e => !seen.has(e.fileId))]};
    } catch (e) { if (id===owner) refreshError=problem(e); }
    finally { moreBusy=false; }
  }

  async function sync(id: string, force = false) {
    if (refresh && !force) return;
    refresh?.abort();
    const controller = new AbortController();
    refresh = controller;
    const turn = ++latest;
    try {
      const result = await dashboard(force ? "" : tag, controller.signal, page());
      if (turn !== latest || id !== owner) return;
      if (result && result.data.owner !== id) throw new UploadError(401);
      refreshError = "";
      if (!result) return;
      const d = result.data;
      if (data && (d.version ?? 0) > (data.version ?? 0)) {
        status = zh ? "收到新文件，请查看下方提交记录。" : "New files received. Review the submissions below.";
        if (browserAlerts) void notifyTransfer(zh ? "有新文件待查收。" : "You have new file submissions.");
      }
      const live = new Set(d.entries.map(e => e.fileId));
      inspected = inspected.filter(v => live.has(v.receipt.fileId));
      chosen = chosen.filter(k => live.has(k));
      if (filterLink && !d.links.some(l => l.id === filterLink)) {
        filterLink = ""; filtersChanged(); return;
      }
      tag = result.tag;
      data = d;
    } catch (e) {
      if (turn !== latest || id !== owner || controller.signal.aborted) return;
      if (e instanceof UploadError && e.status === 401) {
        tag = ""; data = undefined; inspected = []; chosen = []; saved = {}; password = ""; form = ""; saving?.abort();
      }
      refreshError = problem(e);
    } finally { if (refresh === controller) refresh = undefined; }
  }
  $effect(() => {
    const id = owner;
    tag = ""; data = undefined; inspected = []; chosen = []; saved = {}; filterLink = "";
    linkChoices = []; targets = []; forDevice = "";
    refreshError = ""; thisVisit = {}; dateFilter = ""; search = ""; sort = "recent"; form = ""; status = ""; error = ""; password = "";
    if (!id) return;
    try { browserAlerts = localStorage.getItem("collect-notify:"+id) === "on"; }
    catch { browserAlerts = false; }
    saved = savedHere(id);
    void sweepGuest().catch(() => {});
    untrack(() => void sync(id, true));
    const poll = () => {
      time = Date.now() / 1000;
      if ((!document.hidden || browserAlerts) && !busy) void sync(id);
    };
    const visibility = () => { hidden = document.hidden; poll(); };
    const timer = setInterval(poll, 60000);
    document.addEventListener("visibilitychange", visibility);
    return () => {
      clearInterval(timer); document.removeEventListener("visibilitychange", visibility);
      latest++; refresh?.abort(); refresh = undefined; saving?.abort();
    };
  });
  let hidden = $state(document.hidden);
  // Keep exactly one wait across snapshot refreshes, filter changes and
  // visible/hidden transitions with alerts enabled. An aborted browser
  // request may still occupy the server's bounded slot until its deadline.
  const watchVersion = $derived(data?.version);
  const shouldWatch = $derived(!hidden || browserAlerts);
  $effect(() => {
    const id = owner, version = watchVersion;
    if (!id || version === undefined || !shouldWatch) return;
    const controller = new AbortController();
    let timer: ReturnType<typeof setTimeout>;
    async function wait(id:string, version:number) {
      let delay = 250, fallback = false;
      try {
        const changed = await watchSubmissions(version,controller.signal);
        if (changed && !controller.signal.aborted && !busy) await sync(id);
        if (changed) delay = 1800;
      } catch (e) {
        if (controller.signal.aborted) return;
        if (e instanceof UploadError && e.status === 401) await sync(id,true);
        fallback = true;
        delay = 20000;
      }
      if (!controller.signal.aborted) timer=setTimeout(() => {
        if (fallback && !busy) void sync(id);
        void wait(id,version);
      },delay);
    }
    void wait(id,version);
    return () => {clearTimeout(timer); controller.abort();};
  });
  onDestroy(() => saving?.abort());

  function mark(entry:Receipt, mode?: "local"|"browser") {
    if (!owner) return;
    if (mode) saved[entry.fileId] = mode;
    else delete saved[entry.fileId];
    thisVisit[entry.fileId] = true;
    remember(owner,entry,mode);
  }
  async function reviewPage() {
    if (busy || !data || !owner) return;
    const id = owner;
    let failed = 0;
    busy = true; error = "";
    try {
      for (const e of data.entries) {
        const link = linksById.get(e.link);
        if (!link || reviewById.has(e.fileId)) continue;
        try {
          const result = await inspect(id,link,e);
          if (id !== owner) return;
          inspected = [...inspected,result];
        } catch { failed++; }
        if (id !== owner) return;
      }
      if (failed) error = zh ? failed+" 批清单未能验证，请恢复密钥或稍后重试。" : "Could not verify "+failed+" lists. Restore keys or retry later.";
    } finally { busy=false; }
  }

  async function change(action: () => Promise<unknown>, note = "") {
    if (!owner || busy) return;
    const id = owner;
    busy = true; error = ""; status = "";
    try {
      await action();
      if (owner === id) { status = note; await sync(id, true); }
    } catch (e) { if (id === owner) error = problem(e); }
    finally { busy = false; }
  }
  function begin(mode: "fixed" | "link") {
    if (!data) return;
    const p = data.policy;
    form = mode; title = mode === "fixed" ? (zh ? "提交给我" : "Send me files") : "";
    description = ""; password = ""; files = p.files; count = p.submissions;
    mb = p.bytes / 1e6; hours = p.hours; weekly = true;
    error = ""; status = "";
  }
  async function create() {
    if (!owner || !title.trim()) return;
    const id = owner;
    await change(async () => {
      await createLink(id, { fixed: form === "fixed", weekly, title, description, password, files,
        submissions: count, bytes: Math.floor(mb * 1e6), hours });
      form = ""; password = "";
    }, zh ? "已创建，可以复制地址了。" : "Ready to share.");
  }
  async function manage(link: Link, action: Parameters<typeof modify>[1]) {
    const msg = action === "close" ? (zh ? "永久关闭此地址？已收到的文件保留到各自到期。" : "Close this address permanently? Received files keep their expiry dates.")
      : action === "upgrade" ? (zh ? "按当前套餐提高此链接的全部上限和有效期？已用额度保留。" : "Raise all limits and lifetime to this plan? Existing usage still counts.")
      : action === "weekly" || action === "reset" ? (zh ? "立即更换 PIN？旧 PIN 和进行中的提交都会失效。" : "Change PIN now? The old PIN and active uploads will stop working.")
      : action === "pause" ? (zh ? "暂停会中断正在进行的提交。继续吗？" : "Pausing interrupts active submissions. Continue?") : "";
    const id = owner;
    if (msg && !(await confirmDialog(msg))) return;
    if (owner === id) await change(() => modify(link, action));
  }
  async function manageSelected(action:"pause"|"resume"|"close"|"limits") {
    const id = owner;
    const links = pickedLinks.filter(l => action==="pause" ? l.state==="open" : action==="resume" ? l.state==="paused" : true);
    if (!id || !links.length || busy) return;
    const message = action === "close" ? (zh ? "永久关闭选中地址？已收文件保留到期。" : "Permanently close selected addresses? Received files keep their expiry.")
      : action === "limits" ? (zh ? "应用新上限？已用额度保留，正在上传的提交会中断。" : "Apply new limits? Existing usage counts. Active uploads will stop.")
      : action === "pause" ? (zh ? "暂停选中地址？正在上传的提交会中断。" : "Pause selected addresses? Active uploads will stop.")
      : (zh ? "恢复接收？" : "Resume receiving?");
    if (!await confirmDialog(links.length+" · "+message) || id !== owner || busy) return;
    busy = true; error = ""; status = "";
    const failed: string[] = [];
    try {
      for (const link of links) {
        if (owner !== id) return;
        try {
          if (action==="limits") await updateLimits(link,batchFiles,batchCount,Math.round(batchMB*1e6));
          else await modify(link,action);
        } catch { failed.push(link.id); }
      }
      if (owner!==id) return;
      linkChoices = failed;
      if (failed.length) error = zh ? failed.length+" 个地址未更新，请检查后重试。" : failed.length+" updates failed. Review and retry.";
      else status = zh ? "已更新 "+links.length+" 个地址。" : "Updated addresses · "+links.length;
      await sync(id,true);
    } finally { busy=false; }
  }
  async function chooseDevice(entry:Receipt) {
    const id = owner;
    if (!id || busy) return;
    if (forDevice === entry.fileId) {forDevice="";return;}
    saving = new AbortController(); busy = true; error = ""; forDevice = "";
    try {
      const rows = await destinations(saving.signal);
      if (owner!==id) return;
      targets = rows;
      forDevice = entry.fileId;
    } catch { if (owner===id) error = zh ? "无法读取设备列表。" : "Could not load devices."; }
    finally {busy=false;saving=undefined;}
  }
  async function sendDevice(item:Review, d:DeviceRow) {
    const id = owner;
    if (!id || busy || !await confirmDialog((zh ? "将本批文件重新加密并发送到自己的设备？会额外占用流量和存储。仅转发可信文件。" :
      "Re-encrypt and send this batch to your device? Uses additional transfer and storage. Only forward files you trust.")+"\n"+d.Name+" · "+size(item.receipt.plain))
      || owner !== id || busy) return;
    const release = holdCollection();
    saving = new AbortController(); busy=true; error=""; status="";
    try {
      await forward(item,d,saving.signal,(sending,n) => {
        if (owner===id) status = (sending ? (zh?"正在发送 ":"Sending ") : (zh?"正在验证 ":"Verifying "))+size(n);
      });
      if (owner===id) {forDevice="";status = zh ? "已加入设备收件箱，请在目标设备确认保存。" : "Queued for Device Inbox. Check the destination for delivery.";}
    } catch {
      if (id===owner) {status=""; error=zh?"转交未确认。请先检查设备收件箱再重试。":"Transfer unconfirmed. Check Device Inbox before retrying.";}
    } finally {release(); busy=false; saving=undefined;}
  }
  async function review(link: Link, entry: Receipt) {
    if (!owner || busy) return;
    const id = owner;
    busy = true; error = "";
    try {
      const v = await inspect(id, link, entry);
      if (id === owner) inspected = [...inspected, v];
    } catch {
      error = zh ? "清单无法验证。请先恢复密钥或使用原浏览器。" : "Cannot verify the file list. Restore your keys or use the original browser.";
    } finally { busy = false; }
  }
  async function reject(entries: Receipt[]) {
    const id = owner;
    const n = entries.length;
    if (!id || busy || !n) return;
    const message = zh ? "永久删除选中的 "+n+" 批文件？无法撤销，已用额度不会退回。" :
      "Permanently delete "+n+" selected submission(s)? This cannot be undone and does not refund usage.";
    if (!await confirmDialog(message) || id !== owner || busy) return;
    busy = true; error = ""; status = "";
    let failed = 0;
    try {
      for (const entry of entries) {
        if (owner !== id) return;
        try {
          await discard(entry);
          if (owner !== id) return;
          mark(entry);
          chosen = chosen.filter(k => k !== entry.fileId);
        } catch { failed++; }
      }
      if (owner!==id) return;
      if (failed) error = zh ? failed+" 批未确认删除，请刷新核对。" : "Unconfirmed deletions · "+failed+". Refresh to check.";
      else status = zh ? "已删除 "+n+" 批文件。" : "Deleted submissions · "+n;
      await sync(id,true);
    } finally { busy=false; }
  }
  async function save(batch: Review[]) {
    if (!batch.length || busy) return;
    const id = owner;
    const release = holdCollection();
    saving = new AbortController(); busy = true; error = ""; status = "";
    try {
      const committed = await saveReviewed(batch, saving.signal, n => {
        if (owner === id) status = (zh ? "正在下载 " : "Downloading ") + size(n);
      }, (entry, local) => {
        if (owner !== id) return;
        mark(entry,local ? "local" : "browser");
        chosen = chosen.filter(k => k !== entry.fileId);
      });
      if (id === owner) status = committed ? (zh ? "文件已保存。" : "Files saved.") :
        (zh ? "已交给浏览器下载，请检查下载记录。" : "Download handed to the browser. Check your downloads.");
    } catch {
      status = "";
      if (id === owner) error = zh ? "保存中止，部分文件可能已经写入。" : "Save interrupted. Some files may already be on disk.";
    } finally { release(); saving = undefined; busy = false; }
  }
</script>

<section class="collection page-enter">
  <header class="ui-page-head">
    <h1>{zh ? "文件收集" : "Collect files"}</h1>
    <p class="tagline">{zh ? "让别人直接交文件给你。对方无需注册，也看不到其他人的提交。" : "Receive files from anyone. Senders need no account and cannot see other submissions."}</p>
  </header>
  {#if error || refreshError}<p role="alert">{error || refreshError}</p>{/if}
  {#if status}<p role="status">{status}</p>{/if}
  {#if !owner}
    <div class="box">
      <p>{zh ? "登录后可启用固定地址，或为不同用途创建临时链接。Free 两种都能用。" : "Sign in for a permanent address and temporary links. Both are available on Free."}</p>
      <button class="primary" onclick={() => setLoginOpen(true)}>{zh ? "登录" : "Sign in"}</button>
    </div>
  {:else if data && owner === data.owner}
    {@const p = data.policy}
    {@const d = data.day}
    {@const createFull = p.createsDay > 0 && d.creates >= p.createsDay}
    {@const sharedFull = (p.submissionsDay > 0 && d.count >= p.submissionsDay) || (p.bytesDay > 0 && d.bytes >= p.bytesDay)}
    <div class="line">
      <strong>{data.tier.toUpperCase()} · {zh ? "临时链接" : "Temporary links"} {temporary}/{p.links}</strong>
      <div class="actions">
        {#if data.entries.length}
          <button onclick={() => {received?.focus(); received?.scrollIntoView({block:"start"});}}>{zh ? "查看提交" : "Submissions"} ({countShown})</button>
        {/if}
        <button disabled={busy} onclick={() => owner && sync(owner)}>{zh ? "刷新" : "Refresh"}</button>
      </div>
    </div>
    {#if !p.enabled}
      <p>{zh ? "当前套餐的文件收集暂时停用。" : "Collection is paused for this plan."}</p>
    {:else}
      {#if !fixed || temporary < p.links}
      <div class="choices">
        {#if !fixed}
          <div class="box">
            <h2>{zh ? "固定收件地址" : "Permanent address"}</h2>
            <p>{zh ? "网址保持不变，6 位 PIN 可重置或按周更新。" : "One address. Reset the 6-digit PIN anytime or rotate weekly."}</p>
            <button class="primary" disabled={busy} onclick={() => begin("fixed")}>{zh ? "启用固定地址" : "Set up address"}</button>
          </div>
        {/if}
        {#if temporary < p.links}
        <div class="box">
          <h2>{zh ? "临时收集链接" : "Temporary link"}</h2>
          <p>{zh ? "适合一次活动或项目。可设密码、截止时间和用量上限。" : "For a project or event. Set a password, expiry and limits."}</p>
          <button class="primary" disabled={busy || createFull || temporary >= p.links} onclick={() => begin("link")}>{zh ? "创建收集链接" : "Create link"}</button>
        </div>
        {/if}
      </div>
      {/if}
      <div class="usage">
        <small>{zh ? "每次最多 " + p.files + " 个文件。临时链接按整个有效期计算，固定地址按最近 24 小时计算。上限均为 " + p.submissions + " 次、" + size(p.bytes) + "。"
          : p.files + " files per batch. Up to " + p.submissions + " submissions and " + size(p.bytes) + " over a temporary link’s lifetime or in 24 hours for a permanent address."}</small>
        {#if p.submissionsDay || p.bytesDay || p.createsDay}
          <strong>{zh ? "所有地址共用额度 · 最近 24 小时" : "Shared across addresses · Last 24 hours"}</strong>
          <div class="actions">
            {#if p.submissionsDay}<span>{zh ? "合计提交" : "Submissions"} {d.count}/{p.submissionsDay}</span>{/if}
            {#if p.bytesDay}<span>{size(d.bytes)} / {size(p.bytesDay)}</span>{/if}
            {#if p.createsDay}<span>{zh ? "新建链接" : "New links"} {d.creates}/{p.createsDay}</span>{/if}
          </div>
          {#if sharedFull || createFull}
            <small>
              {#if sharedFull}{zh ? "共享提交额度已用完。" : "Shared allowance reached. "}
                {#if d.next}{zh ? "下次释放 " : "Next release "}{new Date(d.next*1000).toLocaleString()}{/if}
              {/if}
              {#if createFull}{zh ? " 可再次创建链接的时间 " : " Create another link after "}{new Date(d.nextCreate*1000).toLocaleString()}{/if}
            </small>
          {/if}
        {/if}
        {#if d.pending}<small>{zh ? d.pending + " 批传输进行中，已预留额度。" : "Reserved for " + d.pending + " uploads in progress."}</small>{/if}
      </div>
    {/if}
    {#if form && p.enabled}
      <form class="box" onsubmit={e => {e.preventDefault(); void create();}}>
        <h2>{form === "fixed" ? (zh ? "设置固定地址" : "Set up address") : (zh ? "新建收集链接" : "New collection link")}</h2>
        <label>{zh ? "给提交者看的标题" : "Title for senders"}<input required maxlength="80" bind:value={title} /></label>
        <label>{zh ? "说明（选填）" : "Instructions (optional)"}<textarea maxlength="500" rows="2" bind:value={description}></textarea></label>
        {#if form === "fixed"}
          <label class="check"><input type="checkbox" bind:checked={weekly} />{zh ? "每 7 天自动更换 PIN" : "Rotate the PIN every 7 days"}</label>
        {:else}
          <label>{zh ? "访问密码（选填，至少 6 位）" : "Password (optional, at least 6 characters)"}<input type="password" minlength="6" maxlength="72" autocomplete="new-password" bind:value={password} /></label>
          <div class="fields">
            <label>{zh ? "单次文件数" : "Files per submission"}<input type="number" required min="1" max={p.files} bind:value={files} /></label>
            <label>{zh ? "累计提交次数" : "Submissions"}<input type="number" required min="1" max={p.submissions} bind:value={count} /></label>
            <label>{zh ? "累计大小（MB）" : "Total MB"}<input type="number" required min="0.000001" step="0.000001" max={p.bytes / 1e6} bind:value={mb} /></label>
            <label>{zh ? "有效小时数" : "Hours"}<input type="number" required min="1" max={p.hours} bind:value={hours} /></label>
          </div>
        {/if}
        <small>{zh ? "密钥保存在这个浏览器。创建后请备份，以免换设备或清除站点数据时丢失。接收文件会使用你的存储和传输额度。" : "Back up your keys before changing browsers or clearing site data. Your storage and transfer limits apply."}</small>
        <div class="actions">
          <button class="primary" disabled={busy || !title.trim()}>{zh ? "确认创建" : "Create"}</button>
          <button type="button" disabled={busy} onclick={() => { form = ""; password = ""; }}>{zh ? "取消" : "Cancel"}</button>
        </div>
      </form>
    {/if}
    {#if data.profile}
      {#key owner}
        <CollectionOptions {owner} profile={data.profile} links={data.links} bind:browserAlerts {keyVersion}
          restored={() => keyVersion++} refresh={async () => { if (owner) await sync(owner,true); }} />
      {/key}
    {/if}
    {#if data.links.length}
      {#key owner}
        <CollectionBackup {owner} links={data.links} restored={() => keyVersion++} />
      {/key}
    {/if}
    {#if active.length}
      <details class="box manage-links">
        <summary>{zh ? "批量管理与调整上限" : "Manage addresses and limits"}</summary>
        {#each active as l}
          <label class="check"><input type="checkbox" disabled={busy} value={l.id} bind:group={linkChoices}/>
            {l.title} · {l.id.slice(-6)} · {l.state==="open" ? (zh?"接收中":"Open") : (zh?"已暂停":"Paused")}
          </label>
        {/each}
        {#if pickedLinks.length}
          <div class="actions">
            <button disabled={busy || !pickedLinks.some(l=>l.state==="open")} onclick={()=>manageSelected("pause")}>{zh?"暂停所选":"Pause selected"}</button>
            <button disabled={busy || !pickedLinks.some(l=>l.state==="paused")} onclick={()=>manageSelected("resume")}>{zh?"恢复所选":"Resume selected"}</button>
            <button disabled={busy} onclick={()=>manageSelected("close")}>{zh?"永久关闭所选":"Close selected"}</button>
          </div>
          {#if p.enabled && pickedLinks.every(l=>!l.fixed && l.tier===data?.tier)}
            <details ontoggle={e=>{if(e.currentTarget.open && pickedLinks[0]){
              batchFiles=pickedLinks[0].files;batchCount=pickedLinks[0].submissions;batchMB=pickedLinks[0].bytes/1e6;
            }}}>
              <summary>{zh?"统一调整临时链接上限":"Set temporary link limits"}</summary>
              <form onsubmit={e=>{e.preventDefault();void manageSelected("limits");}}>
                <div class="fields">
                  <label>{zh?"单次文件数":"Files per submission"}<input type="number" disabled={busy} required min="1" max={p.files} bind:value={batchFiles}/></label>
                  <label>{zh?"累计提交次数":"Total submissions"}<input type="number" disabled={busy} required min="1" max={p.submissions} bind:value={batchCount}/></label>
                  <label>{zh?"累计大小（MB）":"Total MB"}<input type="number" disabled={busy} required min="0.000001" step="0.000001" max={p.bytes/1e6} bind:value={batchMB}/></label>
                </div>
                <small>{zh?"低于已用额度时停止接收，不会删除已收文件。":"Limits below current usage stop new submissions. Existing files remain."}</small>
                <button disabled={busy}>{zh?"更新所选上限":"Apply to selected"}</button>
              </form>
            </details>
          {/if}
        {/if}
      </details>
    {/if}
    {#each data.links as link (link.id + "/" + keyVersion)}
      <CollectionLink {link} {owner} {busy} {manage} policy={p} tier={data.tier} {sharedFull} />
    {/each}
    <div class="line">
      <h2 bind:this={received} tabindex="-1">{zh ? "收到的文件" : "Submissions"} · {countShown}</h2>
      {#if saving}
        <button onclick={() => saving?.abort()}>{zh ? "取消传输" : "Cancel transfer"}</button>
      {:else if selected.length}
        <div class="actions">
          <button disabled={busy} onclick={() => save(selected)}>{zh ? "保存所选" : "Save selected"} ({selected.length})</button>
          <button disabled={busy} onclick={() => reject(selected.map(v => v.receipt))}>{zh ? "删除所选" : "Delete selected"} ({selected.length})</button>
        </div>
      {/if}
    </div>
    <small>{zh ? "请先检查文件清单，只保存信任的文件。不会自动下载。" : "Review each list and save only files you trust. Nothing downloads automatically."}</small>
    {#if data.entries.length || filterLink || dateFilter || search}
      <div class="fields">
        <label>{zh ? "收件地址" : "Receiving address"}
          <select bind:value={filterLink} onchange={filtersChanged} disabled={busy}>
            <option value="">{zh ? "全部地址" : "All addresses"}</option>
            {#each data.links as l}
              <option value={l.id}>{l.title} · {l.id.slice(-6)}</option>
            {/each}
          </select>
        </label>
        <label>{zh ? "显示方式" : "View"}
          <select bind:value={sort} onchange={filtersChanged} disabled={busy}>
            <option value="recent">{zh ? "最新提交" : "Newest first"}</option>
            <option value="expiry">{zh ? "最早到期" : "Expiring first"}</option>
            <option value="pending">{zh ? "本机尚未确认保存" : "Not confirmed saved here"}</option>
          </select>
        </label>
        <label>{zh ? "提交日期（本地）" : "Submitted on (local time)"}
          <input type="date" disabled={busy} bind:value={dateFilter} onchange={filtersChanged}/>
        </label>
        <label>{zh ? "在已加载的记录中搜索" : "Search loaded results"}
          <input type="search" bind:value={search} placeholder={zh ? "标题、已解密的文件名和留言" : "Title, unlocked names and notes"}/>
        </label>
      </div>
      {#if data.entries.some(e => !reviewById.has(e.fileId))}
        <div class="actions">
          <button disabled={busy} onclick={reviewPage}>{zh ? "在本机解密已加载的清单" : "Unlock loaded lists locally"}</button>
          <small>{zh ? "仅解密清单，搜索内容不会上传。" : "Lists only. Search terms stay here."}</small>
        </div>
      {/if}
      {#if !visible.length}<small>{zh ? "没有符合条件的提交。" : "No matching submissions."}</small>{/if}
    {/if}
    {#each visible as entry (entry.fileId)}
      {@const link = linksById.get(entry.link)}
      {@const item = reviewById.get(entry.fileId)}
      {#if link}
        <article class="box receipt">
          {#if entry.fileExpires - time <= 3600}
            <strong class="expiring">{zh ? "一小时内到期，请尽快保存" : "Expires within an hour"}</strong>
          {/if}
          {#if saved[entry.fileId]}
            <small>{!thisVisit[entry.fileId] ? (saved[entry.fileId] === "local" ? (zh ? "本机曾确认保存" : "Previously saved here") :
              (zh ? "曾交给浏览器，待确认" : "Previously handed to browser. Check downloads.")) : saved[entry.fileId] === "local" ? (zh ? "本次已保存到本机" : "Saved locally this visit") :
              (zh ? "本次已交给浏览器，请检查下载记录" : "Handed to browser this visit. Check downloads.")}</small>
          {/if}
          <strong>{link.title} · {entry.files}{zh ? " 个文件" : entry.files === 1 ? " file" : " files"} · {size(entry.plain)}</strong>
          <small>{new Date(entry.committed * 1000).toLocaleString()} · {zh ? "到期 " : "Expires "}{new Date(entry.fileExpires * 1000).toLocaleString()}</small>
          {#if saved[entry.fileId]}
            <button disabled={busy} onclick={() => mark(entry,saved[entry.fileId] === "browser" ? "local" : undefined)}>
              {saved[entry.fileId] === "browser" ? (zh ? "我已确认保存" : "Confirm saved") : (zh ? "标记为待保存" : "Mark unsaved")}
            </button>
          {/if}
          {#if item}
            {#if item.manifest.sender}
              {@const sender = item.manifest.sender}
              <div class="submission-note">
                <small>{zh ? "提交者自填，身份未经核实" : "Sender-provided, unverified"}</small>
                <p dir="auto">{[sender.name,sender.contact].filter(Boolean).join(" · ")}</p>
                <p dir="auto">{sender.note}</p>
              </div>
            {/if}
            <ul>{#each item.manifest.files as file}<li class="line"><bdi>{file.name}</bdi><small>{size(file.size)}</small></li>{/each}</ul>
            <label class="check"><input type="checkbox" disabled={busy} value={entry.fileId} bind:group={chosen} />{zh ? "选择此批" : "Select submission"}</label>
          {/if}
          <div class="actions">
            {#if item}<button class="primary" disabled={busy} onclick={() => save([item])}>{zh ? "保存文件" : "Save files"}</button>
            {:else}<button disabled={busy} onclick={() => review(link, entry)}>{zh ? "查看清单" : "Review files"}</button>{/if}
            {#if item && entry.plain<=forwardLimit}
              <button disabled={busy} onclick={()=>chooseDevice(entry)}>{zh?"发送到我的设备":"Send to my device"}</button>
            {/if}
            <button disabled={busy} onclick={() => reject([entry])}>{zh ? "拒收并删除" : "Reject and delete"}</button>
          </div>
          {#if item && forDevice===entry.fileId}
            <small>{zh?"仅转交文件。每批最多 32 MiB，使用额外流量和存储。":"Files only, up to 32 MiB per batch. Uses additional transfer and storage."}</small>
            <div class="actions device-targets">
              {#each targets as device}
                <button disabled={busy} onclick={()=>sendDevice(item,device)}>{device.Name} · {device.ID.slice(-6)}</button>
              {:else}
                <small>{zh?"未找到已启用收件箱的设备。":"No eligible Device Inbox destinations."}</small>
              {/each}
            </div>
          {/if}
        </article>
      {/if}
    {/each}
    {#if data.next}
      <button disabled={busy || moreBusy} onclick={more}>{zh ? "查看更多" : "Show more"} · {data.entries.length}/{countShown}</button>
    {/if}
  {:else if refreshError}
    <button onclick={() => owner && sync(owner)}>{zh ? "重试" : "Retry"}</button>
  {:else}
    <p role="status">{zh ? "正在加载…" : "Loading…"}</p>
  {/if}
</section>

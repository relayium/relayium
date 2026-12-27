<script lang="ts">
  import { onDestroy } from "svelte";
  import { session } from "./auth.svelte";
  import { setLoginOpen } from "./login.svelte";
  import { confirmDialog } from "./confirm-dialog.svelte";
  import { lang } from "./i18n.svelte";
  import { UploadError } from "./stored-file";
  import { dashboard, createLink, modify, inspect, discard, size, saveReviewed,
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
  let filterLink = $state(""), sort = $state("recent"), limit = $state(20);
  let saved = $state<Record<string, "local" | "browser">>({});
  let time = $state(Date.now() / 1000);
  let browserAlerts = $state(false);
  let keyVersion = $state(0);
  const linksById = $derived(new Map(data?.links.map(l => [l.id,l])));
  const reviewById = $derived(new Map(inspected.map(v => [v.receipt.fileId, v])));
  const matches = $derived.by(() => {
    let list = (data?.entries ?? []).filter(e => !filterLink || e.link === filterLink);
    if (sort === "expiry") list.sort((a,b) => a.fileExpires - b.fileExpires);
    if (sort === "pending") list = list.filter(e => !saved[e.fileId]);
    return list;
  });
  const visible = $derived(matches.slice(0,limit));
  let received = $state<HTMLHeadingElement>();
  const active = $derived(data?.links.filter(l => l.state === "open" || l.state === "paused") ?? []);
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

  async function sync(id: string, force = false) {
    if (refresh && !force) return;
    refresh?.abort();
    const controller = new AbortController();
    refresh = controller;
    const turn = ++latest;
    try {
      const result = await dashboard(force ? "" : tag, controller.signal);
      if (turn !== latest || id !== owner) return;
      if (result && result.data.owner !== id) throw new UploadError(401);
      refreshError = "";
      if (!result) return;
      const d = result.data;
      const old = new Set(data?.entries.map(e => e.fileId));
      if (data && d.entries.some(e => !old.has(e.fileId))) {
        status = zh ? "收到新文件，请查看下方提交记录。" : "New files received. Review the submissions below.";
        if (browserAlerts) void notifyTransfer(zh ? "有新文件待查收。" : "You have new file submissions.");
      }
      const live = new Set(d.entries.map(e => e.fileId));
      inspected = inspected.filter(v => live.has(v.receipt.fileId));
      chosen = chosen.filter(k => live.has(k));
      if (!d.links.some(l => l.id === filterLink)) filterLink = "";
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
    refreshError = ""; limit = 20; sort = "recent"; form = ""; status = ""; error = ""; password = "";
    if (!id) return;
    try { browserAlerts = localStorage.getItem("collect-notify:"+id) === "on"; }
    catch { browserAlerts = false; }
    void sync(id, true);
    const poll = () => {
      time = Date.now() / 1000;
      if ((!document.hidden || browserAlerts) && !busy) void sync(id);
    };
    const timer = setInterval(poll, 20000);
    document.addEventListener("visibilitychange", poll);
    return () => {
      clearInterval(timer); document.removeEventListener("visibilitychange", poll);
      latest++; refresh?.abort(); refresh = undefined; saving?.abort();
    };
  });
  onDestroy(() => saving?.abort());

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
  async function reject(entry: Receipt) {
    const id = owner;
    if (await confirmDialog(zh ? "删除整批文件？已用额度不会退回。" : "Remove this submission? This does not refund usage.") && owner === id)
      await change(() => discard(entry));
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
        saved[entry.fileId] = local ? "local" : "browser";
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
          <button onclick={() => {received?.focus(); received?.scrollIntoView({block:"start"});}}>{zh ? "查看提交" : "Submissions"} ({data.entries.length})</button>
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
    {#each data.links as link (link.id + "/" + keyVersion)}
      <CollectionLink {link} {owner} {busy} {manage} policy={p} tier={data.tier} {sharedFull} />
    {/each}
    <div class="line">
      <h2 bind:this={received} tabindex="-1">{zh ? "收到的文件" : "Submissions"} · {data.entries.length}</h2>
      {#if saving}
        <button onclick={() => saving?.abort()}>{zh ? "取消下载" : "Cancel download"}</button>
      {:else if selected.length}
        <button disabled={busy} onclick={() => save(selected)}>{zh ? "保存所选" : "Save selected"} ({selected.length})</button>
      {/if}
    </div>
    <small>{zh ? "请先检查文件清单，只保存信任的文件。不会自动下载。" : "Review each list and save only files you trust. Nothing downloads automatically."}</small>
    {#if data.entries.length}
      <div class="fields">
        <label>{zh ? "收件地址" : "Receiving address"}
          <select bind:value={filterLink} onchange={() => { limit = 20; chosen = []; }} disabled={busy}>
            <option value="">{zh ? "全部地址" : "All addresses"}</option>
            {#each data.links as l}
              <option value={l.id}>{l.title} · {l.id.slice(-6)}</option>
            {/each}
          </select>
        </label>
        <label>{zh ? "显示方式" : "View"}
          <select bind:value={sort} onchange={() => { limit = 20; chosen = []; }} disabled={busy}>
            <option value="recent">{zh ? "最新提交" : "Newest first"}</option>
            <option value="expiry">{zh ? "最早到期" : "Expiring first"}</option>
            <option value="pending">{zh ? "本次尚未下载" : "Not downloaded this visit"}</option>
          </select>
        </label>
      </div>
      {#if !matches.length}<small>{zh ? "没有符合条件的提交。" : "No matching submissions."}</small>{/if}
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
            <small>{saved[entry.fileId] === "local" ? (zh ? "本次已保存到本机" : "Saved locally this visit") :
              (zh ? "本次已交给浏览器，请检查下载记录" : "Handed to browser this visit. Check downloads.")}</small>
          {/if}
          <strong>{link.title} · {entry.files}{zh ? " 个文件" : entry.files === 1 ? " file" : " files"} · {size(entry.plain)}</strong>
          <small>{new Date(entry.committed * 1000).toLocaleString()} · {zh ? "到期 " : "Expires "}{new Date(entry.fileExpires * 1000).toLocaleString()}</small>
          {#if item}
            <ul>{#each item.manifest.files as file}<li class="line"><bdi>{file.name}</bdi><small>{size(file.size)}</small></li>{/each}</ul>
            <label class="check"><input type="checkbox" disabled={busy} value={entry.fileId} bind:group={chosen} />{zh ? "加入批量保存" : "Select for batch save"}</label>
          {/if}
          <div class="actions">
            {#if item}<button class="primary" disabled={busy} onclick={() => save([item])}>{zh ? "保存文件" : "Save files"}</button>
            {:else}<button disabled={busy} onclick={() => review(link, entry)}>{zh ? "查看清单" : "Review files"}</button>{/if}
            <button disabled={busy} onclick={() => reject(entry)}>{zh ? "拒收并删除" : "Reject and delete"}</button>
          </div>
        </article>
      {/if}
    {/each}
    {#if visible.length < matches.length}
      <button disabled={busy} onclick={() => limit += 20}>{zh ? "查看更多" : "Show more"} · {visible.length}/{matches.length}</button>
    {/if}
  {:else if refreshError}
    <button onclick={() => owner && sync(owner)}>{zh ? "重试" : "Retry"}</button>
  {:else}
    <p role="status">{zh ? "正在加载…" : "Loading…"}</p>
  {/if}
</section>

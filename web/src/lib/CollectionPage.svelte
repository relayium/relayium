<script lang="ts">
  import { onDestroy } from "svelte";
  import { session } from "./auth.svelte";
  import { setLoginOpen } from "./login.svelte";
  import { confirmDialog } from "./confirm-dialog.svelte";
  import { lang } from "./i18n.svelte";
  import { UploadError } from "./stored-file";
  import { dashboard, createLink, modify, inspect, discard, size, saveReviewed,
    type Dashboard, type Link, type Review, type Receipt } from "./collection";
  import CollectionLink from "./CollectionLink.svelte";
  import "./collection.css";

  const zh = $derived(lang() === "zh");
  const owner = $derived(session().user?.id);
  let data = $state.raw<Dashboard>();
  let busy = $state(false), error = $state(""), status = $state("");
  let form = $state<"fixed" | "link" | "">("");
  let title = $state(""), description = $state(""), password = $state("");
  let files = $state(1), count = $state(1), mb = $state(1), hours = $state(1), weekly = $state(true);
  let inspected = $state.raw<Review[]>([]);
  let chosen = $state<string[]>([]);
  let saving = $state<AbortController>();
  let latest = 0;
  let received = $state<HTMLHeadingElement>();
  const active = $derived(data?.links.filter(l => l.state === "open" || l.state === "paused") ?? []);
  const fixed = $derived(active.find(l => l.fixed));
  const temporary = $derived(active.filter(l => !l.fixed).length);
  const selected = $derived(inspected.filter(v => chosen.includes(v.receipt.fileId)));
  function problem(e: unknown) {
    if (e instanceof UploadError && e.status === 429) return zh ? "已达到当前额度，请稍后重试。" : "Limit reached. Try again later.";
    if (e instanceof UploadError && e.status === 400) return zh ? "请检查填写的上限和密码长度。" : "Check the limits and password length.";
    return zh ? "操作未完成。请检查网络、登录状态和浏览器存储权限。" : "Check your connection, sign-in and browser storage access.";
  }

  async function sync(id: string) {
    const turn = ++latest;
    try {
      const d = await dashboard();
      if (turn !== latest || id !== owner || id !== d.owner) return;
      if (data && d.entries.some(e => !data?.entries.some(old => old.fileId === e.fileId)))
        status = zh ? "收到新文件，请查看下方提交记录。" : "New files received. Review the submissions below.";
      inspected = inspected.filter(v => d.entries.some(e => e.fileId === v.receipt.fileId));
      data = d;
    } catch (e) { if (id === owner && turn === latest) error = problem(e); }
  }
  $effect(() => {
    const id = owner;
    data = undefined; inspected = []; chosen = []; form = ""; status = ""; error = ""; password = "";
    if (!id) return;
    void sync(id);
    const timer = setInterval(() => { if (!document.hidden && !busy) void sync(id); }, 20000);
    return () => { clearInterval(timer); latest++; saving?.abort(); };
  });
  onDestroy(() => saving?.abort());

  async function change(action: () => Promise<unknown>, note = "") {
    if (!owner || busy) return;
    const id = owner;
    busy = true; error = ""; status = "";
    try {
      await action();
      if (owner === id) { status = note; await sync(id); }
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
      error = zh ? "清单无法验证。请使用创建地址的浏览器，或拒收这批文件。" : "Cannot verify the file list. Use the original browser or reject this submission.";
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
    saving = new AbortController(); busy = true; error = ""; status = "";
    try {
      const committed = await saveReviewed(batch, saving.signal, n => status = (zh ? "正在下载 " : "Downloading ") + size(n));
      if (id === owner) status = committed ? (zh ? "文件已保存。" : "Files saved.") :
        (zh ? "已交给浏览器下载，请检查下载记录。" : "Download handed to the browser. Check your downloads.");
    } catch {
      status = "";
      if (id === owner) error = zh ? "保存中止，部分文件可能已经写入。" : "Save interrupted. Some files may already be on disk.";
    } finally { saving = undefined; busy = false; }
  }
</script>

<section class="collection page-enter">
  <header class="ui-page-head">
    <h1>{zh ? "文件收集" : "Collect files"}</h1>
    <p class="tagline">{zh ? "让别人直接交文件给你。对方无需注册，也看不到其他人的提交。" : "Receive files from anyone. Senders need no account and cannot see other submissions."}</p>
  </header>
  {#if error}<p role="alert">{error}</p>{/if}
  {#if status}<p role="status">{status}</p>{/if}
  {#if !owner}
    <div class="box">
      <p>{zh ? "登录后可启用固定地址，或为不同用途创建临时链接。Free 两种都能用。" : "Sign in for a permanent address and temporary links. Both are available on Free."}</p>
      <button class="primary" onclick={() => setLoginOpen(true)}>{zh ? "登录" : "Sign in"}</button>
    </div>
  {:else if data && owner === data.owner}
    {@const p = data.policy}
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
          <button class="primary" disabled={busy || temporary >= p.links} onclick={() => begin("link")}>{zh ? "创建收集链接" : "Create link"}</button>
        </div>
        {/if}
      </div>
      {/if}
      <small>{zh ? "每次最多 " + p.files + " 个文件。临时链接每个、固定地址每 24 小时最多 " + p.submissions + " 次，共 " + size(p.bytes) + "。"
        : p.files + " files per submission. Up to " + p.submissions + " submissions and " + size(p.bytes) + " per link or per 24 hours for the permanent address."}
        {#if p.submissionsDay || p.bytesDay || p.createsDay}
          {zh ? " 两种入口共用最近 24 小时限额" : " Shared over 24 hours"}
          {#if p.submissionsDay} · {p.submissionsDay}{zh ? " 次" : " submissions"}{/if}
          {#if p.bytesDay} · {size(p.bytesDay)}{/if}
          {#if p.createsDay} · {p.createsDay}{zh ? " 个新临时链接" : " new temporary links"}{/if}
        {/if}
      </small>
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
        <small>{zh ? "解密密钥仅保存在这个浏览器。请用它查看提交，清除站点数据会丢失密钥。接收文件会使用你的存储和传输额度。" : "Use this browser to open submissions. Clearing site data erases your decryption keys. Your storage and transfer limits apply."}</small>
        <div class="actions">
          <button class="primary" disabled={busy || !title.trim()}>{zh ? "确认创建" : "Create"}</button>
          <button type="button" disabled={busy} onclick={() => { form = ""; password = ""; }}>{zh ? "取消" : "Cancel"}</button>
        </div>
      </form>
    {/if}
    {#each data.links as link (link.id)}
      <CollectionLink {link} {owner} {busy} {manage} policy={p} tier={data.tier} />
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
    {#each data.entries as entry (entry.fileId)}
      {@const link = data.links.find(l => l.id === entry.link)}
      {@const item = inspected.find(v => v.receipt.fileId === entry.fileId)}
      {#if link}
        <article class="box">
          <strong>{link.title} · {entry.files}{zh ? " 个文件" : entry.files === 1 ? " file" : " files"} · {size(entry.plain)}</strong>
          <small>{new Date(entry.committed * 1000).toLocaleString()} · {zh ? "到期 " : "Expires "}{new Date(entry.fileExpires * 1000).toLocaleString()}</small>
          {#if item}
            <ul>{#each item.manifest.files as file}<li class="line"><bdi>{file.name}</bdi><small>{size(file.size)}</small></li>{/each}</ul>
            <label class="check"><input type="checkbox" value={entry.fileId} bind:group={chosen} />{zh ? "加入批量保存" : "Select for batch save"}</label>
          {/if}
          <div class="actions">
            {#if item}<button class="primary" disabled={busy} onclick={() => save([item])}>{zh ? "保存文件" : "Save files"}</button>
            {:else}<button disabled={busy} onclick={() => review(link, entry)}>{zh ? "查看清单" : "Review files"}</button>{/if}
            <button disabled={busy} onclick={() => reject(entry)}>{zh ? "拒收并删除" : "Reject and delete"}</button>
          </div>
        </article>
      {/if}
    {/each}
  {:else if error}
    <button onclick={() => owner && sync(owner)}>{zh ? "重试" : "Retry"}</button>
  {:else}
    <p role="status">{zh ? "正在加载…" : "Loading…"}</p>
  {/if}
</section>

<script lang="ts">
  import { DownloadPrefix, shareCacheOwner } from "./download-prefix";
  import { clearDownloads, expireDownloads } from "./collection-cache";
  import { onMount, onDestroy } from "svelte";
  import { fetchMeta, parseDownloadKey, keyFromFragment, DownloadNetworkError, InvalidStoredObjectIdError, StoredDownloadHttpError } from "./stored-file";
  import { decryptManifest, type StoredManifest } from "./store-crypto";
  import ConflictOptions from "./ConflictOptions.svelte";
  import TransferDetails from "./TransferDetails.svelte";
  import { isFlatSingleFile, supportsSharedFolder, type ConflictPolicy, pickSaveTarget, warnsAboutMemory, LARGE_DOWNLOAD_WARN_BYTES, SaveCancelledError, SinkCancelledError, SinkTransportError, type SaveOptions, type SaveTarget } from "./filesink";
  import { lang, messages, legalUrl, type Messages } from "./i18n.svelte";
  import { holdRefresh } from "./app-update.svelte";
  import { formatRemaining, formatSize } from "./format";
  import { storedSaveSpecs, writeStoredObject } from "./stored-download";
  import CommandBlock from "./CommandBlock.svelte";
  import { RELEASE_PAGE_URL, downCommand, storedLink, tempDownloaderScript, windowsTempDownloaderScript } from "./temp-downloader";

  let { id }: { id: string } = $props();

  const t = $derived<Messages>(messages[lang()]);

  type PageState = "loading" | "ready" | "downloading" | "done" | "error";
  type ErrKey =
    | "invalidLink" | "notFound" | "expired" | "singleUseUnavailable" | "wasAvailable"
    | "noKey" | "decryptFail" | "unsupported"
    | "netFail" | "cancelled" | "swFail" | "limited" | "unavailable" | "";
  let pageState: PageState = $state("loading");
  let errKey: ErrKey = $state("");

  /**
   * 下载页是**唯一**打开 service worker 流式落盘的地方。
   *
   * 这条路让没有 File System Access API 的浏览器（Firefox / Safari / 所有手机）
   * 也能把大文件边收边写盘，而不是整份堆进内存。实时接收路（App.svelte）刻意不开：
   * 那边的「已 ack」被当成 durability 信号回给发送端，而 SW 的 ack 只代表字节进了
   * ReadableStream，不代表落盘。理由详见 filesink.ts 的 SaveOptions。
   */
  const SAVE_OPTS: SaveOptions = { swStream: true };
  let manifest = $state<StoredManifest | null>(null);
  let key: CryptoKey | null = null;
  /**
   * onMount 读到的那把 #k=，原样留在内存里。
   *
   * 地址栏里的那份在读到的下一行就被 history.replaceState 抹掉了（零知识密钥不能
   * 留在历史记录和 Referer 里），所以**页面活着的这段时间里这是唯一一份**。元数据
   * 那一步失败时的重试全靠它：再去读一次 location.hash 只会拿到空串，把用户从
   * 「网络故障，可以重试」踢进「链接不完整」，而且再也回不来；location.reload 同理
   * ——重新加载的那条 URL 已经没有密钥了。
   *
   * 用 $state 而不是普通 let：重试按钮的显示条件要读它。
   */
  let fragKey = $state("");
  let rate = $state(0);
  let lastDataAt = 0;
  let stalled = $state(false);
  $effect(() => {
    if (pageState !== "downloading" || saving || recovery) return;
    const timer = setInterval(() => {
      if (performance.now() - lastDataAt >= 5000) {
        stalled = true;
        rate = 0;
        remaining = 0;
      }
    }, 1000);
    return () => clearInterval(timer);
  });
  let remaining = $state(0);
  let saving = $state(false);
  let progress = $state(0); // 0..100
  /**
   * 正在重连的那一段。null = 字节在正常流动。
   *
   * 断线重连期间进度条**一个字节都不退**：那些字节已经落盘了，清零会让用户以为要从
   * 头再来。停住不动的进度条又和"卡死了"看不出区别，所以这句话是必须说出来的那一半。
   */
  let recovery = $state<{ attempt: number; max: number } | null>(null);
  let expiresAt = $state(0); // unix seconds; 0 until meta loads
  let burnAfterRead = $state(false);
  let msLeft = $state(0);

  let ticker: ReturnType<typeof setTimeout> | undefined;

  // Refresh as the last minute begins and again at the deadline.
  // Keep the link usable at 1 ms and the one-minute label at exactly 60 s.
  function tickExpiry() {
    msLeft = expiresAt > 0 ? expiresAt * 1000 - Date.now() : 0;
    if (msLeft <= 0) return;
    const nextBoundary = msLeft >= 60_000 ? msLeft - 60_000 + 1 : msLeft;
    ticker = setTimeout(tickExpiry, Math.min(nextBoundary, 30_000));
  }

  let restartSize = $state(0);
  let cacheDownload = $state(false);
  let cacheMessage = $state("");
  function cacheFailure() {
    cacheMessage = lang()==="zh" ? "缓存不可用或空间不足，请检查浏览器存储。" : "Cache unavailable. Check browser storage.";
  }
  async function clearCache() {
    try {
      await clearDownloads(shareCacheOwner,id);
      cacheMessage = lang()==="zh" ? "缓存已清除" : "Cache cleared";
    } catch { cacheFailure(); }
  }

  /**
   * 页面被拆掉时用来掐断还在跑的那次下载。
   *
   * 以前没有：`writeStoredObject` 不带 signal，于是页面卸载之后，取字节、解密、落盘
   * 的那个循环照样跑到底 —— 连接开着、sink 收着、进度往一个不存在的界面上写。断线
   * 自动重连之后这件事更要紧：重连本身要**等**（退避），一个没人看的页面不该在那儿
   * 等着再开一条连接。
   *
   * signal 负责停下来；`destroyed` 管另一半 —— 已经在 await 里的那一步回来之后不再
   * 写状态。两者都要：只有 signal 的话，卸载会被当成一次失败归因。
   */
  let run: AbortController | null = null;
  let destroyed = false;
  onMount(async () => {
    if (!window.isSecureContext || !crypto.subtle) { pageState = "error"; errKey = "unsupported"; return; }
    const k = parseDownloadKey(location.hash);
    // Scrub the key from the URL as soon as it's read: #k= is the zero-knowledge
    // decryption secret and must not linger in the address bar, browser history,
    // or any Referer header sent on a later navigation. It's already captured in k.
    if (location.hash) {
      history.replaceState(null, "", location.pathname + location.search);
    }
    if (!k) { pageState = "error"; errKey = "noKey"; return; }
    fragKey = k;
    await loadMeta();
  });
  onDestroy(() => {
    destroyed = true;
    clearTimeout(ticker);
    // 真正掐断正在流的那次下载（为什么外面没有别的办法，见 downloadBlob），连同
    // 重连之间的退避一起。sink 一律是"丢掉"而不是 close() —— close() 就是提交，在
    // 这里提交等于把半个文件交给用户（见 stored-download 的 openSink）。
    run?.abort();
    run = null;
  });

  /** 读元数据、解出清单，走到「可以下载」那一屏。重试也走这里，所以它不读地址栏
   *  ——密钥从 fragKey 来（见那里的注释）。先把状态打回 loading：错误屏连同重试
   *  按钮一起消失，用户点不出第二次，也就不会有两个并发的元数据请求。 */
  async function loadMeta() {
    pageState = "loading";
    errKey = "";
    try {
      const meta = await fetchMeta(id);
      key = await keyFromFragment(fragKey);
      manifest = await decryptManifest(key, base64ToBytes(meta.encManifest));
      // 元数据这一段也有三个 await，页面同样可能在它们中间被拆掉。晚到的结果不再
      // 写状态 —— 没有观众，而且那次写会把一次卸载记成一屏内容或一屏错误。
      if (destroyed) return;
      // Only use well-formed hints from this link, after opening its manifest.
      const endOfYear9999 = 253_402_300_799; // Last four-digit UTC year, in Unix seconds.
      expiresAt = Number.isSafeInteger(meta.expiresAt) && meta.expiresAt > 0 && meta.expiresAt <= endOfYear9999
        ? meta.expiresAt : 0;
      burnAfterRead = meta.burnAfterRead === true;
      restartSize = meta.restartable && !burnAfterRead && expiresAt && Number.isSafeInteger(meta.size)
        && meta.size > (1<<20) ? meta.size : 0;
      if (restartSize) void expireDownloads().catch(()=>{});
      tickExpiry();
      pageState = "ready";
    } catch (e) {
      if (destroyed) return;
      pageState = "error";
      errKey = classifyError(e);
    }
  }

  /** 重试按下之后该重做哪一步：清单还没读出来就重读元数据，读出来了就重取字节。
   *  两条路都在页面内完成 —— 不重新加载，因为那条 URL 上的 #k= 早就没了。
   *
   *  两条路都**先**同步离开错误屏，然后才 await 任何东西：错误屏连同重试按钮一起
   *  消失，用户点不出第二次；而且下载真要在取字节之前停下来问一句（大文件 + 不能
   *  流式落盘的浏览器要弹内存提示），那一屏是长在非 error 分支里的 —— 停在 error
   *  上就等于「点了重试什么都没发生」，用户只会以为自己没点中。 */
  async function retry() {
    if (manifest === null || key === null) { await loadMeta(); return; } // loadMeta 自己会打回 loading
    pageState = "ready";
    errKey = "";
    await download(lastConflict);
  }

  /**
   * 一次失败该说哪句话 —— 加载阶段和取字节阶段共用这一个判据。
   *
   * 两个阶段以前各写各的 if 链，而且加载阶段那条只有两个分支（404 / 其它），于是
   * 「服务端在读密文之前就答了个状态码」和「密钥错误或文件损坏」被混成一句话。那句
   * 话是这一页最重的指控：它说收件人手里的密钥不对，或者这份文件坏了。可 429（限流
   * 或发件人流量用尽）、最终 403、5xx、以及请求压根没发出去这四种，全都发生在
   * StoreDecryptor 拿到第一个字节**之前** —— 密钥一次都没用上，指控它没有任何依据。
   *
   * 排序是有讲究的：先认最具体的类型，最后才落到 decryptFail。decryptFail 是**兜底**
   * 而不是某一类错误的名字，所以它必须排在最后，且只接住真正没被认出来的东西。
   */
  function classifyError(e: unknown): ErrKey {
    if (e instanceof SinkCancelledError) return "cancelled";
    if (e instanceof SinkTransportError) return "swFail";
    if (e instanceof InvalidStoredObjectIdError) return "invalidLink";
    if (e instanceof StoredDownloadHttpError) {
      // The public endpoint deliberately hides why a link disappeared.
      // Use only what this page already learned, never a diagnostic GET.
      if (e.status === 404 || e.status === 410) {
        if (!manifest) return "notFound";
        if (expiresAt > 0 && Date.now() >= expiresAt * 1000) return "expired";
        return burnAfterRead ? "singleUseUnavailable" : "wasAvailable";
      }
      // 429 只有一个状态码，背后却是两个闸门：per-IP 的下载起始限流，和发件人账号的
      // 月流量上限。服务端**只在英文响应体里**区分它们，而按那段文本分流等于把归因
      // 钉死在一句服务端文案上 —— 改一个词前端就错。一句话覆盖两者，不给立即重试。
      if (e.status === 429) return "limited";
      // 剩下的结构化失败（最终 403、5xx）：服务端/存储侧暂时不可用，可重试。
      // downloadBlob 已经替一次性直连令牌做过它那唯一一次 403 重放，走到这里的 403
      // 是真的被拒了。
      return "unavailable";
    }
    if (e instanceof DownloadNetworkError) return "netFail";
    return "decryptFail";
  }

  /** 能在这一页原地重来的失败。429 刻意不在里面：那个按钮除了把同一个闸门撞得更响
   *  什么也做不到。notFound / noKey / unsupported / decryptFail 重试同样没有意义。 */
  const RETRYABLE: readonly ErrKey[] = ["netFail", "swFail", "cancelled", "unavailable"];
  // fragKey 是闸门的另一半：没有密钥就没有可以重做的事（noKey / unsupported 那两屏
  // 根本没走到读密钥这一步）。不必再判 pageState —— 这个按钮只长在模板的 error
  // 分支里面，而 errKey 只和 pageState = "error" 同时被写。
  const canRetry = $derived(RETRYABLE.includes(errKey) && fragKey !== "");
  function base64ToBytes(b64: string): Uint8Array {
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  const totalBytes = $derived(manifest ? manifest.files.reduce((n, f) => n + f.size, 0) : 0);
  const secLeft = $derived(Math.ceil(msLeft / 1000));
  // Only replace a pending action. Keep in-flight transfers, results and terminal errors intact.
  const expired = $derived(expiresAt > 0 && msLeft <= 0);
  const deadline = $derived(new Date(expiresAt * 1000).toLocaleString(lang()));

  // 内存提示已经显示，等用户决定继续还是换个浏览器。
  let memWarn = $state(false);

  /**
   * 已经有一次下载在跑了。
   *
   * 点下载到 pageState 变成 "downloading" 之间隔着一整个 `await pickSaveTarget`
   * ——「保存到哪里」的对话框开着的那段时间里，按钮还长在「就绪」那一屏上原地没动。
   * 手快点两下（或者点完没反应又补一下）就会开出**两次**下载：两个保存目标、两条
   * 各自往同一批 sink 里写的字节流、两个 holdRefresh 闸门。第二个闸门永远放不掉的
   * 那一半更糟——全站更新提示条的刷新按钮就此一直是灰的，而页面看上去完全正常。
   *
   * 装在 startDownload 这个公共边界上，所以三个入口（下载按钮、「仍要下载」、重试）
   * 都被同一道闸门挡住。必须**同步**置位：任何 await 之后再置就还留着同一个窗口。
   * 普通 let 而不是 $state：模板不读它，它只负责让第二次调用当场返回。
   */
  let downloadInFlight = false;

  let displayedBytes = $state(0);
  let lastConflict: ConflictPolicy = "rename";
  async function download(conflict: ConflictPolicy = "rename") {
    if (!downloadInFlight) lastConflict = conflict;
    await startDownload(false, conflict);
  }

  /**
   * 下载页是唯一同时知道「总共多大」和「这个浏览器能不能流式落盘」的地方，
   * 而且这两件事在下载开始之前就已经知道。没有流式能力（Firefox/Safari/所有
   * 手机浏览器）时整个文件必须先攒进内存，接收方却从来没参与决定文件多大 ——
   * 所以在按下下载之后、真正取字节之前先说一声。
   *
   * 这是提示不是硬拦：桌面 Firefox 上内存管够的用户比我们更清楚自己的情况，
   * 给一个明确的「仍要下载」（force=true）。默认不继续。
   */
  async function startDownload(force: boolean, conflict: ConflictPolicy = "rename") {
    if (!manifest || !key) return;
    if (downloadInFlight) return; // 见 downloadInFlight：第二下当场丢掉
    // A suspended tab can deliver a click before its timer catches up.
    if (expiresAt > 0 && Date.now() >= expiresAt * 1000) {
      msLeft = 0;
      return;
    }
    // warnsAboutMemory 而不是手写的同一条件：文件夹清单现在会走 ZIP 分支，峰值约
    // 2× 批次总量，而 memoryPeakBytes 正是按 pickSaveTarget 的分支逐字算这个的。
    // 手写版对扁平批次结果完全一样，只有文件夹会（正确地）更早提示。
    if (!force && warnsAboutMemory(saveSpecs, totalBytes, SAVE_OPTS)) {
      memWarn = true;
      return; // 一个字节都还没取——闸门还没置位，紧接着的「仍要下载」才进得来
    }
    memWarn = false;
    // 同步置位，且**在第一个 await 之前** —— 这一行往下再没有第二次能进来。
    downloadInFlight = true;
    // 从这里到这个函数结束是「刷新会毁掉东西」的那一段：保存位置一旦选好、字节一旦
    // 开始落，刷新就等于把这次下载整个丢掉从零再来。全站更新提示条据此禁用刷新按钮
    // （见 app-update 的 holdRefresh）——这条路完全在 workspace 之外，warnsOnLeave
    // 看不见它。**只显示内存提示的那次早退不占闸门**：那时候一个字节都还没取。
    const releaseRefresh = holdRefresh();
    try {
      await runDownload(conflict);
    } finally {
      // 两个闸门在同一个 finally 里一起放：选择器取消、选择器失败、下载成功、下载
      // 失败，以及 runDownload 万一漏出来的抛出，走的都是这里。漏放一次这一页的
      // 下载能力就永久废掉了（而且看不出来：按钮还在，点了没反应）。
      releaseRefresh();
      downloadInFlight = false;
    }
  }

  /** The manifest's entries as the save layer wants them — see storedSaveSpecs,
   *  which owns the "the folder tree lives inside `name`" rule for every caller. */
  const saveSpecs = $derived(storedSaveSpecs(manifest ?? { files: [] }));

  // ── 终端那条路 ───────────────────────────────────────────────────────────
  //
  // 浏览器下载之外的两条：装了 CLI 的一行命令，和「无需持久安装」的可见序列。
  // 三件事必须同时成立，缺一条这一段就不该存在：
  //
  //  1. 完整链接是在这里**重新拼出来**的。地址栏里的 #k= 在 onMount 第一行就被
  //     抹掉了，fragKey 是页面活着这段时间里仅存的一份（见那里的注释）。
  //  2. 拼出来的链接只进入命令文本和剪贴板 —— 绝不能变成 href / src / fetch 的
  //     一部分。一旦进了地址，它就会以 Referer、access log、CDN 日志的形式离开
  //     这台机器，零知识承诺当场作废。dest 也一样是本地字符串，不发给任何人。
  //  3. 引号由 shQuote 上，不是模板字符串顺手加的一对单引号：链接里的 #
  //     不加引号会被当成注释起点，密钥连同后半段一起被 shell 吃掉。
  //
  // 这一段只在 fragKey 非空时渲染 —— 没有密钥的那两屏（noKey / unsupported）
  // 本来也拼不出可用的命令，给一条缺密钥的命令只会让用户在终端里再失败一次。
  let dest = $state(".");
  const fullLink = $derived(
    fragKey ? storedLink(typeof location === "undefined" ? "" : location.origin, id, fragKey) : "",
  );
  const installedCmd = $derived(fullLink ? downCommand(fullLink, dest) : "");
  const tempScript = $derived(fullLink ? tempDownloaderScript({ link: fullLink, dest }) : "");
  const windowsScript = $derived(fullLink ? windowsTempDownloaderScript(fullLink, dest) : "");

  /** startDownload 的破坏性那一段。单独拆出来只为让 holdRefresh 的释放落在一个
   *  finally 上，而不用给下面每一条 return / catch 各补一次。 */
  async function runDownload(conflict: ConflictPolicy) {
    if (!manifest || !key) return;
    // 闸门在**选保存位置之前**就开。那一步是系统对话框（或 SW 握手），是这一页最长
    // 的一个 await —— 它开着的时候页面完全可能被拆掉（返回、切走、SPA 导航）。开在
    // 它后面的话，onDestroy 看到的是 run === null，掐不到任何东西；等对话框回来，
    // 一次全新的下载就在一个已经不存在的页面上开跑了。
    const ac = new AbortController();
    run = ac;
    try {
      await runWith(ac, conflict);
    } finally {
      // 这一次的句柄只归这一次：重试会开一个新的 AbortController，晚落地的 finally
      // 不能把新那次的句柄清掉。
      if (run === ac) run = null;
    }
  }

  /** runDownload 的正文，句柄的生命周期由上面那一层统一收口。 */
  async function runWith(ac: AbortController, conflict: ConflictPolicy) {
    if (!manifest || !key) return;
    let target: SaveTarget;
    try {
      target = await pickSaveTarget(saveSpecs, conflict === "rename" ? SAVE_OPTS : {...SAVE_OPTS, conflict});
    } catch (e) {
      if (destroyed) return;
      // 用户自己取消保存位置：什么都没发生，回到按钮那一屏就是最诚实的表达。
      if (e instanceof SaveCancelledError) return;
      // 保存这一段用不了（选择器坏了，而这一批大到不能安全塞进内存）。这时静默
      // 返回会让用户看到「按了下载什么都没发生」；如实报出来并给重试入口。
      pageState = "error";
      errKey = "swFail";
      return;
    }
    // 对话框落定时页面可能已经没了、或者这次运行已经被掐断。target 是一个通往磁盘的
    // 写入端，但没有人在等这些文件：一个字节都不取，也**不** close / done() —— 未提交
    // 地丢掉它就是这里的「中止」（理由见 stored-download 的 openSink）。
    if (destroyed || ac.signal.aborted) return;
    pageState = "downloading";
    progress = 0;
    rate = 0;
    saving = false;
    stalled = false;
    remaining = 0;
    lastDataAt = performance.now();
    let sampledAt = lastDataAt;
    let sampledBytes = 0;
    displayedBytes = 0;
    let latest = 0;
    recovery = null;
    let prefix: DownloadPrefix | undefined;
    try {
      if (cacheDownload && restartSize && !target.bundled) {
        prefix = await DownloadPrefix.open(id,restartSize,expiresAt,cacheFailure)
          .catch(()=>{cacheFailure(); return undefined;});
      }
      // The whole "plaintext is the concatenation, split it by the manifest"
      // job — including the zero-byte tail and the sink-open failure mode —
      // lives in stored-download.ts, shared with the pre-upload receiver so the
      // two cannot drift. Classification of whatever it throws stays here.
      await writeStoredObject({
        id,
        key,
        manifest,
        target,
        specs: saveSpecs,
        ...(prefix ? {prefix} : {}),
        onProgress: (received) => {
          // 封顶 99。这条数字是"收到的明文字节"，而"下载完成"还差两件事：最后一帧的
          // 认证校验（StoreDecryptor.end）和把文件真正交给磁盘（close / done()）。
          // 最后一块交付完、这两件事还没做的那一瞬间，四舍五入出来的 100% 就是一句
          // 提前说出口的"好了"——这时候失败，用户会以为文件已经到手。100% 只由
          // pageState = "done" 那一屏来说。
          displayedBytes = latest = received;
          saving = received === totalBytes;
          const now = performance.now();
          if (stalled) {
            sampledAt = now;
            sampledBytes = received;
            stalled = false;
          }
          lastDataAt = now;
          const elapsed = now - sampledAt;
          if (elapsed >= 500 && received > sampledBytes) {
            rate = Math.round((received - sampledBytes) * 1000 / elapsed);
            remaining = rate ? Math.ceil((totalBytes - received) / rate) : 0;
            sampledAt = now;
            sampledBytes = received;
          }
          progress = totalBytes > 0 ? Math.min(99, Math.floor((received / totalBytes) * 100)) : 0;
        },
        // 页面被拆掉时真的停下来，包括还卡在退避里的那次重连。
        signal: ac.signal,
        // 重连由 downloadBlob 完成，这一页只负责把它说出来 —— 退避期间没有任何字节
        // 到达，沉默和"这次下载已经死了"在界面上完全一样。
        onRecovery: (r) => {
          if (destroyed) return;
          if (r.phase !== "streaming" || recovery) {
            stalled = false;
            lastDataAt = performance.now();
            sampledAt = lastDataAt;
            sampledBytes = latest;
            rate = 0;
          }
          recovery = r.phase === "streaming" ? null : { attempt: r.attempt, max: r.max };
        },
      });
      if (destroyed) return;
      recovery = null;
      pageState = "done";
      await prefix?.clear().catch(cacheFailure);
    } catch (e) {
      // 页面已经没了：这里的 e 多半就是我们自己 abort 出来的 AbortError，而且没有任何
      // 界面在等着被写。照常归因只会把一次卸载说成一次失败。
      if (destroyed) return;
      recovery = null;
      pageState = "error";
      // 和加载阶段同一个 classifyError。这一段是每一条归因的第二个入口：清单读出来
      // 了、文件列表都显示了，故障才发生 —— 对象在按下下载的那一刻没了（TTL 到期、
      // 被别的接收方 burn、GC 撞上）、限流闸门落下、节点正在重启、用户自己取消。
      // 两个阶段共用一个判据，正是为了不让其中一边悄悄少认一类错误。
      errKey = classifyError(e);
    } finally { prefix?.close(); }
  }

</script>

<!-- No header of its own since 2026-09-22. This page used to carry a brand
     wordmark, a language <select> and the theme control, because it rendered
     outside the app shell; the owner brought it inside (see SHELL_ROUTES in
     App.svelte), so Nav supplies all three — and the brand it supplies is the
     drawn Logo rather than the `⇌` text glyph that used to sit here. Keeping
     this header would have printed the wordmark and the language control
     twice. -->
<section class="dl" aria-labelledby="dl-title">
  <!-- <section>, not <main>: App.svelte already opens the page's one <main>
       around every route, so this was a SECOND main landmark nested inside the
       first. It had been that way all along and nothing saw it, because
       /d/<id> had no accessibility scan target until this page joined the
       shell on 2026-09-22 — the first scan reported it immediately.

       The <h1> arrived with the same scan ("Page must have a level-one
       heading"). It is `download.title`, the string this route's document
       title is already built from in page-meta.ts, so the page now says on
       screen what the tab has always said, and no new copy was written for
       either maintained language. `.sr-only` because the visible hierarchy
       starts at the file card's <h2> and a second visible title above it would
       be the tab's words repeated at the top of the page. -->
  <h1 id="dl-title" class="sr-only">{t.download.title}</h1>
  {#if pageState === "loading"}
    <p>{t.download.loading}</p>
  {:else if expired && (pageState === "ready" || (pageState === "error" && canRetry))}
    <p class="error">{t.download.expiredAt(deadline)}</p>
  {:else if pageState === "error"}
    <p class="error">
      {#if errKey === "invalidLink"}{t.download.invalidLink}
      {:else if errKey === "notFound"}{t.download.notFound}
      {:else if errKey === "expired"}{t.download.expiredAt(deadline)}
      {:else if errKey === "singleUseUnavailable"}{t.download.singleUseUnavailable}
      {:else if errKey === "wasAvailable"}{t.download.wasAvailable}
      {:else if errKey === "noKey"}{t.download.noKey}
      {:else if errKey === "unsupported"}{t.download.unsupported}
      {:else if errKey === "netFail"}{t.download.netFail}
      {:else if errKey === "swFail"}{t.download.swFail}
      {:else if errKey === "cancelled"}{t.download.cancelled}
      {:else if errKey === "limited"}{t.download.limited}
      {:else if errKey === "unavailable"}{t.download.unavailable}
      {:else}{t.download.decryptFail}{/if}
    </p>
    <!-- 传输类故障（掉线 / SW 落盘中断 / 服务端暂时不可用）和用户主动取消都可以
         原地重来；429 / decryptFail / notFound / noKey / unsupported 重试没有意义。
         按下之后 retry 会自己决定是重读元数据还是重取字节。 -->
    {#if canRetry}
      <button class="btn btn-primary" onclick={retry}>{t.download.retry}</button>
    {/if}
  {:else}
    <div class="head">
      <h2>{t.download.files}</h2>
      {#if manifest}
        <span class="summary">{t.download.summary(manifest.files.length, formatSize(totalBytes))}</span>
      {/if}
    </div>
    {#snippet listing()}
      <ul class="filelist">
        {#each manifest?.files ?? [] as f}
          <li><span class="fname">{f.name}</span><span class="fsize">{formatSize(f.size)}</span></li>
        {/each}
      </ul>
    {/snippet}
    {#if manifest && manifest.files.length > 4}
      <details class="all-files">
        <summary>{t.deviceInboxPage.showAll(manifest.files.length)}</summary>
        {@render listing()}
      </details>
    {:else}
      {@render listing()}
    {/if}

    {#if secLeft > 0}
      <p class="expiry" class:soon={secLeft < 3600}>
        ⏳ {msLeft < 60_000 ? t.download.expiresSoon : t.download.expiresIn(formatRemaining(secLeft, t.download.durUnits))}
      </p>
    {/if}

    <p class="trust">{t.download.zeroKnowledge}</p>
    {#if burnAfterRead}
      <p class="burn">{t.download.burnWarning}</p>
    {/if}

    {#if pageState === "downloading"}
      <div class="progress-bar" role="progressbar" aria-label={t.download.downloading} aria-valuenow={progress} aria-valuemin="0" aria-valuemax="100"><div class="progress-fill" style:width="{progress}%"></div></div>
      <!-- 不加 aria-live：百分比每块都在变，读屏会被刷屏（进度本身已由上面的
           role="progressbar" + aria-valuenow 如实传达）。aria-live 只留给状态切换。 -->
      {#if recovery}
        <!-- aria-live 只留给状态切换，这正是一次状态切换（而百分比本身仍然只由上面
             的 progressbar 传达，不会被读屏刷屏）。 -->
        <p class="recovering" role="status">{t.download.resuming(recovery.attempt, recovery.max)} {progress}%</p>
      {:else}
        <p>{saving ? t.download.saving : t.download.downloading} {progress}%</p>
        {#if stalled && !saving}<p class="summary" role="status">{t.download.stalled}</p>{/if}
        {#if rate > 0 && !saving}
          <p class="summary">{formatSize(rate)}/s · {t.speed.etaLine(remaining)}</p>
        {/if}
      {/if}
      <TransferDetails showRates={rate > 0 && !stalled && !saving} zh={lang()==="zh"} transfer={{sent:displayedBytes,total:totalBytes,status:recovery?"resuming":"receiving",done:false}}/>
    {:else if pageState === "done"}
      <p class="ok">{t.download.done}</p>
    {:else if memWarn}
      <div class="memwarn" role="alert">
        <p>{t.download.memWarn(formatSize(totalBytes))}</p>
        <p class="how">{t.download.memWarnHow}</p>
        <button class="btn btn-ghost" onclick={() => startDownload(true, lastConflict)}>{t.download.memWarnContinue}</button>
      </div>
    {:else}
      {#if restartSize}
        <label><input type="checkbox" bind:checked={cacheDownload}/>
          {lang()==="zh"?"缓存加密分块以便续传（最长 24 小时）":"Cache encrypted blocks for up to 24 hours"}</label>
        <small>{lang()==="zh"?"中断后在本浏览器重开完整链接，再次勾选并选择保存位置。ZIP 除外。":"Reopen the full link in this browser, check again and choose a destination. Excludes ZIP."}</small>
        <button class="btn btn-ghost" onclick={clearCache}>{lang()==="zh"?"清除此链接缓存":"Clear cache for this link"}</button>
      {/if}
      <ConflictOptions enabled={supportsSharedFolder() && !isFlatSingleFile(saveSpecs)}>
        {#snippet children(policy)}
          <button class="btn btn-primary" onclick={() => download(policy)}>{t.download.downloadBtn}</button>
        {/snippet}
      </ConflictOptions>
    {/if}

    {#if cacheMessage}<small role="status">{cacheMessage}</small>{/if}
    <!-- 终端那条路。只在手里真有密钥时才出现 —— 没有 fragKey 就拼不出能用的
         命令，给一条缺密钥的命令等于让用户在终端里再失败一次。

         这里所有链接文本都只是**文本**：唯一的 <a> 指向 GitHub 发布页，而完整
         链接（含 #k=）只出现在 <code> 里和剪贴板里，从不出现在任何 href/src。
         DownloadPage.test.ts 逐个属性检查这件事。 -->
    {#if fragKey}
      <section class="terminal" aria-labelledby="dl-cli-heading">
        <h3 id="dl-cli-heading">{t.download.cli.heading}</h3>

        <div class="field">
          <label for="dl-cli-dest">{t.stored.cliDestLabel}</label>
          <!-- dir="ltr"：这是一个会被贴进命令里的路径，阿拉伯语页面里也必须按
               它真正的字节顺序显示，否则用户核对不了自己粘贴的是什么。 -->
          <input
            id="dl-cli-dest"
            type="text"
            dir="ltr"
            spellcheck="false"
            autocapitalize="off"
            autocorrect="off"
            bind:value={dest}
          />
          <p class="hint">{t.stored.cliDestHint}</p>
        </div>

        <h4>{t.download.cli.installedTitle}</h4>
        <p>{t.download.cli.installedIntro}</p>
        <CommandBlock
          code={installedCmd}
          title="relayium down"
          copyLabel={t.stored.cliCopy}
          copiedLabel={t.stored.copied}
          copyAria="{t.stored.cliCopy}: relayium down"
        />

        <h4>{t.download.cli.tempTitle}</h4>
        <p>{t.download.cli.tempMeans}</p>
        <p class="curlnote">{t.download.cli.tempCurlNote}</p>
        <ol class="steps">
          {#each t.download.cli.steps as step, i (i)}
            <li>{step}</li>
          {/each}
        </ol>
        <div class="script">
          <CommandBlock
            code={tempScript}
            title="temporary · verified"
            copyLabel={t.stored.cliCopy}
            copiedLabel={t.stored.copied}
            copyAria="{t.stored.cliCopy}: {t.download.cli.tempTitle}"
          />
        </div>
        <p class="attest">{t.download.cli.verified}</p>
        <p class="attest">{t.download.cli.keyStaysLocal}</p>

        <h4>{t.download.cli.windowsTitle}</h4>
        <p>{t.download.cli.windowsNote}</p>
        <CommandBlock
          code={windowsScript}
          title="powershell · pinned SHA-256"
          copyLabel={t.stored.cliCopy}
          copiedLabel={t.stored.copied}
          copyAria="{t.stored.cliCopy}: {t.download.cli.windowsTitle}"
        />
        <p>
          <!-- noreferrer as well as noopener: the address bar no longer holds
               the fragment, but this is the one outbound navigation on the
               page and it costs nothing to make that independent of scrubbing. -->
          <a class="releases" href={RELEASE_PAGE_URL} target="_blank" rel="noopener noreferrer">
            {t.download.cli.releasesLink}
          </a>
        </p>
      </section>
    {/if}
  {/if}

  <section class="sendcta">
    <span>{t.download.sendPrompt}</span>
    <a href="/">{t.download.sendCta}</a>
  </section>

  <footer>
    <a href={legalUrl("security", lang())}>{t.legal.security}</a>
    <a href={legalUrl("privacy", lang())}>{t.legal.privacy}</a>
    <a href={legalUrl("terms", lang())}>{t.legal.terms}</a>
  </footer>
</section>

<style>

  /* Clipped, not `display: none`: the page's <h1> has to exist for the
     document outline and for a screen reader, and `display: none` would take
     it out of both. Local rather than global because app.css has no such
     utility — only `.file-pick-input`, which is the same technique for a
     different job — and inventing a site-wide one is a wider change than this
     heading needs. */
  .sr-only {
    position: absolute; width: 1px; height: 1px; padding: 0; margin: -1px;
    overflow: hidden; clip-path: inset(50%); white-space: nowrap; border: 0;
  }

  /* 宽度声明的顺序别动：DownloadPage.test.ts 按 `.dl { width: 560px; max-width: 100%` 取匹配。 */
  .dl { width: 560px; max-width: 100%; box-sizing: border-box; margin: 0 auto; padding: var(--space-5) var(--space-5) var(--space-7); text-align: start; }
  .head { display: flex; align-items: baseline; justify-content: space-between; gap: var(--space-3); margin: var(--space-2) 0 var(--space-3); }
  .dl h2 { font-size: var(--fs-h3); margin: 0; }
  .summary { font-size: var(--fs-xs); color: var(--text); white-space: nowrap; }
  .all-files { margin-block-end: var(--space-3); }
  .all-files summary { cursor: pointer; padding-block: .6rem; }
  .all-files .filelist { max-block-size: 30dvh; overflow: auto; }
  .filelist { list-style: none; margin: 0 0 var(--space-4); padding: 0; }
  .filelist li { display: flex; justify-content: space-between; gap: var(--space-3); padding: 7px 0; border-bottom: 1px dashed var(--border); }
  .fname { color: var(--text-h); word-break: break-all; }
  .fsize { color: var(--text); white-space: nowrap; }

  .expiry { font-size: var(--fs-xs); color: var(--text); margin: 0 0 var(--space-3); }
  .expiry.soon { color: var(--accent-fg); font-weight: 500; }
  .trust {
    font-size: var(--fs-xs); line-height: 1.55; color: var(--text-h);
    margin: 0 0 var(--space-3); padding: var(--space-3) var(--space-4); border-radius: var(--radius-sm);
    background: var(--accent-bg); border: 1px solid var(--accent-border);
  }
  .burn {
    font-size: var(--fs-xs); line-height: 1.55; color: var(--text-h);
    margin: 0 0 var(--space-4); padding: var(--space-3) var(--space-4); border-radius: var(--radius-sm);
    background: var(--code-bg); border: 1px solid var(--accent-border);
  }

  .memwarn {
    font-size: var(--fs-xs); line-height: 1.55; color: var(--text-h);
    margin: 0 0 var(--space-3); padding: var(--space-3) var(--space-4); border-radius: var(--radius-sm);
    background: var(--code-bg); border: 1px solid var(--danger);
  }
  .memwarn p { margin: 0 0 var(--space-2); }
  .memwarn .how { color: var(--text); }
  /* 不是错误色：这不是一次失败，而是一次还在进行中的恢复。用和"快过期了"同一个
     强调色，和下面的 .error 明确分开。 */
  .recovering { color: var(--accent-fg); }
  .error { color: var(--danger); } .ok { color: var(--ok); }

  /* 终端那条路。
     窄屏是硬要求：这一段里最长的一行是 openssl 那条验签命令，比手机屏宽得多。
     命令块自己用 overflow-x 横向滚（见 CommandBlock 的 <pre>），所以这里只要
     保证外层容器**允许**自己被压窄 —— min-width: 0 就是那一条：网格/弹性子项
     的默认 min-width 是 auto，会被里面那条不换行的 <pre> 顶开，于是整页出现
     横向滚动条，文件列表和下载按钮一起被挤出屏幕。 */
  .terminal { margin-top: var(--space-7); min-width: 0; }
  .terminal h3 { font-size: var(--fs-h3); margin: 0 0 var(--space-2); }
  .terminal h4 {
    font-size: var(--fs-sm); font-weight: 600; color: var(--text-h);
    margin: var(--space-5) 0 var(--space-2);
  }
  .terminal p { font-size: var(--fs-xs); line-height: 1.6; color: var(--text); margin: 0 0 var(--space-3); }
  .terminal :global(.term) { margin-bottom: var(--space-3); min-width: 0; }

  .field { margin: 0 0 var(--space-4); }
  .field label { display: block; font-size: var(--fs-xs); color: var(--text-h); margin-bottom: 5px; }
  .field input {
    font: inherit; font-size: var(--fs-sm); font-family: var(--mono);
    width: 100%; box-sizing: border-box; padding: 7px 10px;
    border-radius: var(--radius-sm); border: 1px solid var(--border);
    background: var(--code-bg); color: var(--text-h);
  }
  .field input:focus { border-color: var(--accent-border); }
  .terminal p.hint { margin: 5px 0 0; }

  /* 「普通 curl 只能存密文」那句。它是这一段里唯一一句**否定**性的话，也是最容易
     被跳过的一句 —— 它必须看起来和步骤同级，而不是脚注。attest 是另外两句
     供应链断言，同样不能读成装饰性小字。 */
  .terminal p.curlnote, .terminal p.attest {
    color: var(--text-h);
    padding: var(--space-3) var(--space-4); border-radius: var(--radius-sm);
  }
  .terminal p.curlnote { background: var(--code-bg); border: 1px solid var(--border); }
  .terminal p.attest { background: var(--accent-bg); border: 1px solid var(--accent-border); }
  /* 完整脚本三十多行。手机上它是一千多像素的等宽文字，会把后面的 Windows 指引和
     发布页链接整个埋掉 —— 而那两块恰恰是 POSIX 块覆盖不到的人唯一能用的东西。
     给它一个高度上限并纵向可滚；<pre> 本来就是键盘可聚焦的（CommandBlock 的
     tabindex="0"），所以滚得到的人也包括不用鼠标的人。 */
  .script :global(pre) { max-height: 24rem; overflow-y: auto; }

  .steps { margin: 0 0 var(--space-3); padding-inline-start: var(--space-5); }
  .steps li { font-size: var(--fs-xs); line-height: 1.6; color: var(--text); margin-bottom: 6px; }
  .releases { color: var(--accent-fg); text-decoration: none; font-weight: 500; }
  .releases:hover { text-decoration: underline; }

  .sendcta {
    margin-top: var(--space-7); padding: var(--space-4); border-radius: var(--radius-sm);
    border: 1px solid var(--border); background: var(--surface-2);
    display: flex; align-items: center; gap: var(--space-3); flex-wrap: wrap;
    font-size: var(--fs-xs); color: var(--text);
  }
  .sendcta a { color: var(--accent-fg); text-decoration: none; font-weight: 500; white-space: nowrap; }
  .sendcta a:hover { text-decoration: underline; }

  footer { margin-top: var(--space-5); display: flex; gap: var(--space-4); font-size: 12.5px; }
  footer a { color: var(--text-h); text-decoration: none; }
</style>

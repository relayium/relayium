import { ZipWriter, safeSegments } from "./zip";
import { streamURL, contentDisposition } from "./sw-stream";
import { isMobileBrowser } from "./platform";

/**
 * 一个文件的写入端。
 *
 * **调用必须串行**：每次 write/close 都要 await 到 settle 之后才能发起下一次。
 * 这不是实现偷懒——sink 写的是一条字节流，两个并发的 write 谁先落盘是未定义的，
 * 文件内容本身就已经错了，再怎么排队也救不回来。所以违约不是「不支持」而是
 * 「调用方的字节序已经没有意义」，实现应当**响亮地失败**（swStreamSink 会直接
 * 把这次下载判死并让两侧的 promise 都 reject），而不是默默排队掩盖问题。
 */
export interface FileSink {
  abort?(): Promise<void>;
  write(chunk: Uint8Array): Promise<void>;
  close(): Promise<void>;
}

/** 用户在浏览器的下载界面里主动取消了这次下载（或浏览器掐了它）。
 *  和「解密失败」「网络中断」都不是一回事，下载页要按取消如实提示。 */
export class SinkCancelledError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SinkCancelledError";
  }
}

/**
 * 把字节交给磁盘这一段出了问题：SW 被回收、部署换版顶掉了它、浏览器一直没来取流。
 *
 * 和 SinkCancelledError（用户自己取消）、DownloadNetworkError（取字节的那一段断了）
 * 并列，三者都**不是**「密钥错误或文件损坏」。分出这个类型只有一个目的：下载页据此
 * 如实归因并给出重试按钮。把 SW 故障落进 decryptFail 等于告诉用户他的文件坏了，
 * 而且连重试的入口都不给——数据其实一个字节都没错。
 */
export class SinkTransportError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SinkTransportError";
  }
}

/**
 * 用户在保存位置选择器里**自己**取消了这次接收/下载。
 *
 * 只可能来自桌面：手机上根本不开选择器（见 pickersAllowed），所以这条路手机永远
 * 走不到。调用方据此把「用户取消」和「保存这一段坏了」分开报，并且**只有**取消
 * 才可以把接收卡片留在原地等一次重试。
 */
export class SaveCancelledError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SaveCancelledError";
  }
}

/**
 * 选择器坏了，而这一批**不能**安全地退到内存分支。
 *
 * 「回落」不等于「安全」：一批 2 GiB 的文件退到 Blob 分支就是把整批攒进内存，
 * 而用户之所以没看到内存提示，恰恰是因为点击之前 asksWhereToSave 说了「浏览器
 * 会问你存哪里」。这种时候如实失败，比一声不吭地把标签页拖到被系统回收好。
 * 判定见 fallbackIsSafe。
 */
export class SaveUnavailableError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SaveUnavailableError";
  }
}

/**
 * 保存目标出问题时该给用户看哪一条状态。
 *
 * 两条接收路（transfer-session 的局域网路径与 mixed-file-session 的实时路径）
 * 共用这一个判定，免得各自归因、慢慢跑偏 —— 这次线上事故就是「所有失败一律
 * 算成用户取消」造成的：Android 上选择器一个界面都没弹就 reject，用户看到的
 * 却是「未选择保存位置，已取消」，既没有选择器也没有文件，还被告知是自己取消的。
 */
export function saveFailureStatus(err: unknown): "noSave" | "saveFail" {
  return err instanceof SaveCancelledError ? "noSave" : "saveFail";
}

/**
 * 这台设备上允不允许开 File System Access 选择器。
 *
 * **手机一律不开，哪怕属性存在。** 这不是保守估计，是真机证据：
 *  - 安卓自带浏览器（各家 ROM 的 WebView 壳）上 `showSaveFilePicker` 存在，调用
 *    却根本给不出可用的选择界面，用户当场卡死；
 *  - 安卓版 Chrome 确实弹得出文件夹选择器，但那个界面是一个系统级页面，一次误触
 *    返回键就把整次接收连同选择一起取消掉 —— 而「返回」在手机上是最容易误触的
 *    手势，只有正正好点中「选择此文件夹」才算成功。
 *
 * 两种都不是可用的保存流程，而且**同一台设备上会不会出问题不可预测**，于是界面
 * 说的话和实际发生的事必然对不上。所以手机这条路整条关掉：一律走浏览器下载
 * （Blob/ZIP），接收前就明说文件会落到下载目录 —— 确定、可预期、可解释。
 *
 * 桌面不变：原生选择器是那里最好的体验（真流式落盘，不吃内存）。
 */
export function supportsSharedFolder(){
  return typeof window!=="undefined" && pickersAllowed() && typeof (window as SavePickerWindow).showDirectoryPicker==="function";
}
function pickersAllowed(): boolean {
  return !isMobileBrowser();
}

/**
 * 目标选择的能力开关。
 *
 * `swStream` 就是「允许走 service worker 流式落盘那条分支」，**默认关**，目前只有
 * 下载页（DownloadPage.svelte）打开。
 *
 * 为什么是显式开关而不是「能用就用」：SW sink 的「已 ack」只代表 SW 把这一块塞进了
 * ReadableStream，**不代表已经落盘**。实时接收路（App.svelte）拿这个 ack 当作
 * durability 信号回给发送端（`resumable` 与流控 ACK），语义对不上，而且完全没验证过。
 * 下载页那条路没有对端、没有 durability 承诺，是干净的试验田。
 *
 * 开关必须显式传，不能靠「有没有 path」「是不是单文件」这类隐式判别——那种判别会在
 * 下一次有人改调用方形状时悄悄把实时路也打开。filesink.test.ts 有用例钉住这一点。
 */
export type ConflictPolicy = "rename" | "compare" |
  ((path: string, existing: File, incomingSize: number) => Promise<boolean>);

export interface SaveOptions {
  conflict?: ConflictPolicy;
  swStream?: boolean;
  boundedCollection?: boolean;
  directoryOnly?: boolean;
}

export interface FileMetaLite {
  name: string;
  size: number;
  path?: string; // relative path within a sent folder; absent for a flat file
}

/**
 * 一个目标的 close()/done() 到底**承诺了什么**。
 *
 * 不是 UI 文案，也不是可靠性打分：它回答的是一个会造成不可逆后果的问题 ——
 * 「可以据此告诉服务器把密文删掉了吗」（预上传的 completion，见
 * docs/protocol/relayium-pair-room-v1.md §7）。
 *
 * - `localCommit`：sink 的 close() 是**提交到这台设备的磁盘**。File System
 *   Access 的 writable（Save As 与目录句柄）就是这样：close() 返回时文件已在
 *   用户选的位置上，之后不再有会失败的一步。
 * - `browserHandoff`：字节只是**交给了浏览器**——一次 `<a download>` 点击、一个
 *   object URL、一条 SW 流。之后下载还可能失败（磁盘满、用户在下载栏取消、标签
 *   页被系统回收、SW 换版），而那一步我们既看不见也管不着。
 *
 * 两个方向的代价不对称，这是缺省值的全部理由：把 localCommit 保守地说成
 * browserHandoff，只会让密文在服务器上多留一会儿；反过来说错，是接收方替一个
 * 还没落地的下载签了字，服务器把唯一一份密文删了 —— 文件就此丢失。所以缺省是
 * `browserHandoff`，新目标必须**主动**声明自己更强。
 */
export type SaveDelivery = "localCommit" | "browserHandoff";

/** A destination for a whole batch: hands out one sink per file, in arrival order. */
export interface SaveTarget {
  /** Human-readable description of where files are going (for the UI). */
  label: string;
  file(name: string, size: number, path?: string): Promise<FileSink>;
  /**
   * 这个目标的交付确信度。见 SaveDelivery。
   *
   * 可选**且缺省为 `browserHandoff`**，和 `bundled` 同一个理由与同一个方向：
   * 显式字段而不是从 label / done 的有无反推，缺省取安全的那一边。测试里的替身
   * 目标因此不必逐个改口 —— 它们本来也不该被当成本地提交。真实分支必须逐条写
   * 明，filesink.test.ts 里有用例真跑 pickSaveTarget 的每种能力组合守这一点。
   */
  delivery?: SaveDelivery;
  /** Finalise the batch (e.g. flush a bundled ZIP). Called once, after the last
   *  file's sink closes. Optional: streaming targets need no finalisation. */
  done?(): Promise<void>;
  /**
   * 这一批要**整批**在 done() 里才交付（ZIP 分支），还是每个文件 close() 就落地。
   *
   * 只有报「失败了，但已经存下几个」时才需要问它，而那句话在两个方向上都可能是谎：
   * 目录句柄/Blob/SW 流那几条路每关一个 sink 就交付一个文件，说「一个都没保存」
   * 是假的（用户手上有半个文件夹却被告知没有）；ZIP 分支在 finish() 之前一个字节
   * 都没交给用户，说「已保存 N 个」同样是假的。
   *
   * 显式字段而不是 `done === undefined` 反推：那只是今天刚好成立的巧合，
   * 下一个需要收尾却逐个落地的目标会让它静静地答错。缺省视为逐文件落地——
   * 既有目标里只有 ZIP 一条是打包的。
   */
  bundled?: boolean;
}

interface SavePickerWindow {
  showSaveFilePicker?: (o: { suggestedName: string }) => Promise<FsFileHandle>;
  showDirectoryPicker?: (options?: {mode: "readwrite"}) => Promise<FsDirHandle>;
}
interface FsFileHandle { getFile?: () => Promise<File>; createWritable: () => Promise<FsWritable>; }
interface FsDirHandle {
  queryPermission?(options: {mode: "readwrite"}): Promise<PermissionState>;
  getFileHandle: (name: string, o: { create: boolean }) => Promise<FsFileHandle>;
  getDirectoryHandle: (name: string, o: { create: boolean }) => Promise<FsDirHandle>;
}
interface FsWritable {
  abort?(): Promise<void>;
  write: (d: Uint8Array) => Promise<void>;
  close: () => Promise<void>;
}

/**
 * 下载总量超过这个数，且浏览器没有流式落盘能力时，下载页会先提示再下载。
 *
 * 保守估计，不是实测出来的硬数字：没有 File System Access API 的浏览器
 * （Firefox、Safari、以及所有手机浏览器——iOS 上全是 WebKit）必须把整个文件
 * 攒在内存里才能交给用户，手机标签页在这个量级上已经很容易被系统回收。真实
 * 崩溃点随设备内存、系统和标签页数量浮动，需要真机验证后再调。
 */
export const LARGE_DOWNLOAD_WARN_BYTES = 256 * 1024 * 1024; // 256 MiB

/**
 * 这一批文件在当前浏览器里能不能流式写盘（而不是先攒进内存）。
 *
 * 必须与下面 pickSaveTarget 的分支选择保持一致——它是同一套条件的提前问法，
 * 供下载页在开始下载前判断要不要提示。filesink.test.ts 里有一条用例真跑
 * pickSaveTarget 逐个组合比对，专门守这个耦合。
 *
 * 手机上答的一定是 false：那里整条选择器分支都不开（见 pickersAllowed），真实
 * 路径就是内存分支，所以最需要内存提示的设备一定拿得到提示。
 *
 * 桌面上唯一的缺口是选择器**存在却坏掉**的那一批：提示必须在点击之前问出来，
 * 那时还没人试过选择器。这个缺口由 pickSaveTarget 的 fallbackIsSafe 兜住 ——
 * 大到本该提示的批次不会被悄悄塞进内存，而是如实失败。
 *
 * 多文件走的是目录选择器那条路：拿到目录句柄后每个文件仍是原生流式写入，同样
 * 不吃内存。所以**扁平**单文件看 showSaveFilePicker（拿不到则回落到目录选择器），
 * 其余（多文件，以及带目录层级的单文件）只看 showDirectoryPicker。
 *
 * opts 必须和传给 pickSaveTarget 的那一份**一致**，否则这个提前问法就问的是另一条路。
 */
export function canStreamToDisk(files: FileMetaLite[], opts: SaveOptions = {}): boolean {
  if (asksWhereToSave(files)) return true;
  return isFlatSingleFile(files) && !!opts.swStream && swStreamReady();
}

/**
 * 这一批是不是一棵文件夹树（任何一个 path 含 "/"）。
 *
 * **判分支的唯一依据**，pickSaveTarget 的 ZIP 分支、memoryPeakBytes 的 2× 估算、
 * 单文件分支的排除条件全都问它。以前这条判断在三处各写一遍
 * `files.some(f => f.path?.includes("/"))`，而单文件的两条分支（Save As 与 SW 流）
 * 干脆只看 `length === 1` 从来不问路径 —— 于是 `solo/only.txt` 在桌面 Chrome 上
 * 落成一个孤零零的 only.txt，solo/ 没了。同一批文件在不同浏览器里得到不同的树，
 * 这是最难被用户发现、也最难被我们复现的一类错。
 */
export function isNestedFolderBatch(files: FileMetaLite[]): boolean {
  return files.some((f) => f.path && f.path.includes("/"));
}

/**
 * 单文件**而且**不带目录层级 —— 也就是「可以整批当成一个字节流交付」的那一批。
 *
 * 单文件分支（Save As、SW 流）的准入条件必须是它而不是 `length === 1`：一个带
 * 路径的单文件是一棵一层的树，把它交给一条字节流就等于把这层目录扔掉。
 */
export function isFlatSingleFile(files: FileMetaLite[]): boolean {
  return files.length === 1 && !isNestedFolderBatch(files);
}

/**
 * 点「接收」之后，浏览器会不会弹出一个让用户挑保存位置的选择器。
 *
 * 接收前的文案就靠它二选一：弹选择器 → 「会让你选择保存位置」；不弹 → 「保存到
 * 浏览器的下载目录」。用户报的这次事故里最刺眼的一句是「没看到任何选择器，也不
 * 知道该怎么选」—— 界面从来没说过点下去会发生什么。
 *
 * 必须与 pickSaveTarget 真正会走的分支**逐条**对齐：手机上先被 pickersAllowed
 * 一票否决，所以那里恒为 false，而 pickSaveTarget 在手机上也确实一次选择器都不开。
 * 与 canStreamToDisk 是同一套条件的两个问法（选择器分支既问位置也流式落盘），
 * 所以直接把 canStreamToDisk 定义在它上面，两者不可能各自漂移。SW 流那条路不问
 * 位置、直接落到下载目录，因此不在这里。
 */
export function asksWhereToSave(files: FileMetaLite[]): boolean {
  if (!pickersAllowed()) return false;
  const w = window as unknown as SavePickerWindow;
  // 带路径的单文件走不到 Save As（那会丢掉目录层级），它要的是目录选择器 ——
  // 所以这里问的是 isFlatSingleFile 而不是 length === 1，与 pickSaveTarget 逐字一致。
  if (isFlatSingleFile(files) && w.showSaveFilePicker) return true;
  return !!w.showDirectoryPicker;
}

// --- service worker 流式下载 -------------------------------------------------

/**
 * 探测结果缓存。**必须是同步可读的**：canStreamToDisk 是同步函数，pickSaveTarget
 * 又必须整个跑在用户手势里，在里面 await navigator.serviceWorker.ready 会把手势
 * 花掉（之后 showSaveFilePicker 之类就开不出来了）。所以就绪判断在启动时异步做完，
 * 这里只留一个布尔。
 */
let swStreamProbed = false;

/** 上一次 probeStreamSupport 挂的 controllerchange 监听器的摘除函数。
 *  探测可以被调用多次（启动一次，测试里每条用例一次），不摘旧的就会一次叠一个，
 *  之后每次换版都触发 N 遍重探。 */
let swProbeCleanup: (() => void) | null = null;

/**
 * 当前有多少条流式下载在途。
 *
 * 用途是发版换 SW 的时机：旧 SW 一被顶掉，它全局作用域里的 streams 注册表就消失，
 * 在途下载会永远等不到 ack。换版放行（share-target.ts 的 activateWhenIdle）拿这个
 * 数当闸门——为 0 才放行。
 */
let liveStreams = 0;

/** 此刻是否有流式下载在途。见 liveStreams。 */
export function streamDownloadsActive(): boolean {
  return liveStreams > 0;
}

/**
 * 探测正在控制本页的 SW 认不认识流式路由，结果存进 swStreamProbed。
 * 由 share-target.ts 的 registerServiceWorker 在启动时调用（dev 不注册 SW，
 * 因此 dev 下这条路径永远不就绪，和既有的 import.meta.env.PROD 门一致）。
 *
 * 为什么要真的握一次手，而不是只看 controller 非空：部署换版时控制本页的可能还是
 * 一个旧 SW（skipWaiting + clients.claim 换版有窗口），旧 SW 不认识 STREAM_ROUTE，
 * 下载请求会漏到 nginx 被 try_files 兜底成 index.html——用户下载到一个网页。
 */
export function probeStreamSupport(): void {
  swStreamProbed = false; // 重新探测就重新验证
  swProbeCleanup?.(); // 摘掉上一轮的 controllerchange，别每次调用都叠一个
  swProbeCleanup = null;
  const sw = navigator.serviceWorker;
  if (!sw || typeof MessageChannel === "undefined") return;
  const ping = () => {
    const c = sw.controller;
    if (!c) return; // 首次访问：SW 刚注册还没 claim，controller 是 null
    const ch = new MessageChannel();
    ch.port1.onmessage = (e) => {
      if ((e.data as { type?: string } | null)?.type === "stream-probe-ok") swStreamProbed = true;
    };
    c.postMessage({ type: "stream-probe" }, [ch.port2]);
  };
  // claim 到来（首次访问）或换版都会触发 controllerchange，两种情况都要重探。
  const onChange = () => { swStreamProbed = false; ping(); };
  sw.addEventListener("controllerchange", onChange);
  // 闭包捕获的是**这一次**的 sw 对象，即使之后 navigator.serviceWorker 被换掉也摘得干净。
  swProbeCleanup = () => sw.removeEventListener("controllerchange", onChange);
  sw.ready.then(ping).catch(() => {});
  ping();
}

/**
 * 这个浏览器现在能不能走 SW 流式下载。
 *
 * controller 非空这一项**每次都现查**而不是缓存：它随时可能变回 null（SW 注销、
 * 换版窗口）。缓存它就等于在 controller 已经没了的时候仍然承诺能流式下载，那次
 * 下载会漏到 nginx 变成一个 index.html。filesink.test.ts 有一条用例守这个。
 */
export function swStreamReady(): boolean {
  return swStreamProbed && !!navigator.serviceWorker?.controller;
}

/** 16 字节随机 token，字母表落在 sw-stream.ts 的 TOKEN_RE 里（十六进制是其子集）。 */
function randomToken(): string {
  const b = new Uint8Array(16);
  crypto.getRandomValues(b);
  return Array.from(b, (n) => n.toString(16).padStart(2, "0")).join("");
}

/** 等 stream-ready 握手的上限。超时就当 SW 不可用，回落到内存分支。 */
const STREAM_OPEN_TIMEOUT_MS = 5000;
/** 保活心跳间隔，必须明显小于浏览器约 30s 的 SW 空闲回收窗口。 */
const STREAM_KEEPALIVE_MS = 10_000;
/** 从触发 iframe 导航到 SW 真的开始供流的上限。超时说明这次下载根本没被接住。 */
const STREAM_SERVE_TIMEOUT_MS = 30_000;
/**
 * **每一次** ack 等待的停滞上限。
 *
 * 这是整条路径上唯一能兜住「SW 被浏览器回收」的东西，而回收恰恰是手机上最常见的
 * 失败方式：SW 死了不会触发 controllerchange（registration 没变），stream-ping 只会
 * 把 SW 拉起来一个**新实例**——新实例的 streams 是空的、旧 port 已随 worker 消失，
 * 之后的 chunk 全发进虚空。没有这个超时，write() 就永远 pending，下载界面停在
 * 某个百分比上一动不动。
 *
 * 取 60s 的理由：ack 由浏览器的下载消费方 pull 触发，它写的是本地磁盘，正常节奏
 * 是毫秒级；真实停顿只可能来自磁盘忙或系统压力，60s 远超这些。再长就等于让用户
 * 盯着一个已经死掉的进度条多熬一分钟。
 * 已知取舍：用户在浏览器下载界面里**暂停**这次下载会让消费方停止 pull，超过 60s
 * 就会被判成停滞而中止。相比「永久挂死」，一个明确的报错 + 重下更可接受。
 */
const STREAM_ACK_TIMEOUT_MS = 60_000;
/**
 * 等 close 回执（SW 确认流已收尾）的上限。
 *
 * SW 活着时这就是一次 postMessage 往返，毫秒级；等不到基本只有一种解释——SW 已经
 * 被回收，这条流永远不会收尾。15s 给手机上被抢占的主线程留足余量，又不至于让用户
 * 在「就差最后一步」的地方干等太久。
 */
const STREAM_CLOSE_TIMEOUT_MS = 15_000;

/**
 * 打开一条 SW 流并触发浏览器下载，返回写入端。
 *
 * 触发方式是隐藏 iframe 而不是 <a download> 或 location.href：万一 SW 没接住
 * （探测和这一刻之间 SW 被换掉），iframe 里静默加载一个 index.html，页面本身
 * 毫发无损；换成顶层导航同样的故障会把用户整个带走。
 *
 * iframe 的 src 赋值不需要用户激活，所以这里 await 握手是安全的——不像
 * showSaveFilePicker 那样必须在手势里同步开出来。
 */
async function openSwStream(name: string, cd: string): Promise<FileSink> {
  const controller = navigator.serviceWorker.controller!;
  const path = streamURL(randomToken(), name);
  const ch = new MessageChannel();
  const port = ch.port1;

  let failure: Error | null = null;
  let settle: { ok: () => void; fail: (e: Error) => void } | null = null;
  let keepalive: ReturnType<typeof setInterval> | undefined;
  let serveTimer: ReturnType<typeof setTimeout> | undefined;
  let iframe: HTMLIFrameElement | undefined;

  // 这条流不再占着换版闸门。counted 保证只在真的记过数之后减（握手就失败的流
  // 从没加过），released 保证只减一次（close 成功之后 fail 仍可能被调用）。
  let counted = false;
  let released = false;
  const release = () => {
    if (released || !counted) return;
    released = true;
    liveStreams--;
  };
  const stopTimers = () => {
    clearInterval(keepalive);
    clearTimeout(serveTimer);
    navigator.serviceWorker.removeEventListener("controllerchange", onSwapped);
  };
  const fail = (err: Error): Error => {
    const first = !failure;
    if (!failure) { failure = err; release(); }
    const s = settle;
    settle = null;
    stopTimers();
    port.onmessage = null;
    if (first) {
      // 必须在 port.close() **之前**通知 SW 放弃这条流。只关端口的话 SW 那边什么都
      // 不知道：ReadableStream 的 reader.read() 永远 pending，注册表条目一直活着，
      // 浏览器那份下载吊在一个半截临时文件上，直到 SW 被回收才连带蒸发。
      try { port.postMessage({ type: "abort" }); } catch { /* 端口已经没了 */ }
    }
    port.close();
    iframe?.remove(); // 失败时确实要掐断这次导航
    s?.fail(failure);
    return failure;
  };
  // 部署换版会顶掉旧 SW，注册表随之蒸发，这条流再也不会有 ack。宁可立刻报错，
  // 也不要让下载永远卡在 99%。
  const onSwapped = () => fail(new SinkTransportError("service worker replaced mid-download"));

  /**
   * 占住唯一的 settle 槽，等 SW 的一次回执，带**独立的停滞超时**。
   *
   * 每一次等待都要有超时，不只是握手期：SW 被浏览器回收时既不会触发
   * controllerchange 也不会有任何回执，唯一还能让 write()/close() 结束的就是这里。
   *
   * 这里所有的失败都用 SinkTransportError：调用方（下载页）据此归因成「传输问题，
   * 可重试」。并发误用严格说是调用方的 bug 而不是传输故障，但它照样不是「文件损坏」，
   * 归到可重试那一类比让用户看到「密钥错误或文件损坏」诚实得多。
   *
   * 槽被占着就说明调用方并发调用了 write/close，违反了 FileSink 的串行约定。
   * 这时不排队而是直接把整条流判死（两侧 promise 都 reject）：并发写入的字节序
   * 本来就已经是未定义的，落一个内容错乱的文件比响亮地失败糟得多。
   */
  const awaitReply = (what: string, ms: number): Promise<void> =>
    new Promise<void>((resolve, reject) => {
      if (settle) {
        reject(fail(new SinkTransportError(`FileSink misuse: concurrent ${what} — calls must be serialised`)));
        return;
      }
      const timer = setTimeout(
        () => fail(new SinkTransportError(`service worker stopped responding (${what} timed out)`)),
        ms,
      );
      settle = {
        ok: () => { clearTimeout(timer); resolve(); },
        fail: (e) => { clearTimeout(timer); reject(e); },
      };
    });

  port.onmessage = (e) => {
    const t = (e.data as { type?: string } | null)?.type;
    if (t === "stream-ready" || t === "ack" || t === "closed") {
      const s = settle;
      settle = null;
      s?.ok();
    } else if (t === "stream-serving") {
      clearTimeout(serveTimer); // iframe 的请求到了 SW，这条流真的在供
    } else if (t === "stream-refused") {
      // SW 已经预约退休（新版本马上顶上，见 sw-template 的 retireIfIdle），它不会再
      // 收新流。**不是**用户取消，所以不能报 SinkCancelledError：那会让下载页把一次
      // 换版说成用户自己的操作。归到可重试的传输问题，pickSaveTarget 收到它会立刻
      // 回落到内存分支，这次下载照常完成。
      fail(new SinkTransportError("service worker is being replaced; not accepting new streams"));
    } else if (t === "cancel") {
      fail(new SinkCancelledError("download cancelled in the browser"));
    }
  };
  navigator.serviceWorker.addEventListener("controllerchange", onSwapped);
  const opened = awaitReply("open", STREAM_OPEN_TIMEOUT_MS);
  controller.postMessage(
    { type: "stream-open", path, headers: { "Content-Disposition": cd } },
    [ch.port2],
  );
  await opened;
  liveStreams++; // 换版闸门：从这里到 release() 之间不允许激活新 SW
  counted = true;

  // SW 空闲约 30s 会被回收，注册表跟着没。写入本身就是消息，会不断刷新计时器；
  // 心跳只覆盖上游长时间不出数据的那段（对端卡住、暂停）。
  keepalive = setInterval(() => controller.postMessage({ type: "stream-ping" }), STREAM_KEEPALIVE_MS);

  serveTimer = setTimeout(
    () => fail(new SinkTransportError("the browser never fetched the stream")),
    STREAM_SERVE_TIMEOUT_MS,
  );
  iframe = document.createElement("iframe");
  iframe.hidden = true;
  iframe.src = path;
  document.body.appendChild(iframe);

  return {
    abort: async () => { fail(new SinkTransportError("download cancelled")); },
    write: async (chunk) => {
      if (failure) throw failure;
      // slice 拷一份：chunk 常常是更大缓冲区的 subarray（DownloadPage 就是这么切的），
      // 直接转移会把调用方手里的缓冲区一并 detach 掉。
      const copy = chunk.slice();
      const ack = awaitReply("write", STREAM_ACK_TIMEOUT_MS);
      port.postMessage({ type: "chunk", chunk: copy }, [copy.buffer]);
      await ack; // ← 背压：SW 只在消费方真的要下一块时才 ack
    },
    close: async () => {
      if (failure) throw failure;
      // 必须等 SW 回 closed 才算收尾。只发不等的话，SW 早被回收时 ctrl.close()
      // 根本没发生，浏览器那份下载永远不收尾（用户拿到半个文件），而页面已经把
      // 界面置成「完成」——比它要取代的内存提示糟得多。
      const closed = awaitReply("close", STREAM_CLOSE_TIMEOUT_MS);
      port.postMessage({ type: "close" });
      await closed;
      release();
      // 收尾成功之后才停心跳/摘监听：在此之前 controllerchange 仍是最后的救场。
      stopTimers();
      // 不在这里 close() 端口、也不立刻摘 iframe：流虽然已经收尾，浏览器可能还在
      // 把最后几块落盘，摘掉承载这次导航的 iframe 有可能把它掐了。晚一点再收。
      const el = iframe;
      setTimeout(() => { port.onmessage = null; port.close(); el?.remove(); }, STREAM_KEEPALIVE_MS);
    },
  };
}

/**
 * 没有流式落盘能力时，把这一批文件交付给用户的内存峰值估算。
 *
 * 两条内存分支的峰值差一倍：
 * - 文件夹（有 path 含 "/"）走 ZipWriter：每个文件先攒 parts[]，close 时 concat
 *   复制一份进 zip 缓冲，finish 再拼出完整 zip —— 整批同时在内存里且被复制过，
 *   峰值约 2× 批次总量。
 * - 扁平批次走 blobSink 逐个下载，真实峰值约等于最大单文件；这里仍按总量算，
 *   偏保守，与下载页的既有口径一致（宁可多提示一次，不要崩了才知道）。
 *
 * 判文件夹的条件必须与 pickSaveTarget 的 ZIP 分支逐字一致，否则这个估算会
 * 系统性偏低。filesink.test.ts 里有一条用例真跑 pickSaveTarget 比对 label。
 */
export function memoryPeakBytes(files: FileMetaLite[], totalBytes: number): number {
  return isNestedFolderBatch(files) ? totalBytes * 2 : totalBytes;
}

/**
 * 开始接收/下载这一批文件之前，要不要先提示内存风险。
 *
 * 阈值只有 LARGE_DOWNLOAD_WARN_BYTES 一个，而且它比的是**估算峰值**而不是批次
 * 总量 —— 这样 ZIP 分支的 2× 不需要第二个常量就能被算进去。两个都是没实测过的
 * 估计值，再拆一个只是多一个同样没底的数字。
 */
export function warnsAboutMemory(files: FileMetaLite[], totalBytes: number, opts: SaveOptions = {}): boolean {
  // 整个 files 传进去，不是 files.length：带路径的单文件在没有目录选择器时会打成
  // ZIP（峰值 2×），而按数量问的 canStreamToDisk 会答「能流式落盘」并把提示吞掉。
  if (canStreamToDisk(files, opts)) return false;
  return memoryPeakBytes(files, totalBytes) > LARGE_DOWNLOAD_WARN_BYTES;
}

/**
 * 试一次 File System Access 选择器（**只在桌面**被调用）。
 *
 * 抛 SaveCancelledError = 用户按了取消。桌面上 `AbortError` 就是取消，没有别的
 * 含义 —— 那些「属性在、界面弹不出来也抛 AbortError」的设备全是手机，而手机在
 * pickersAllowed 那一层就已经整条关掉了。所以这里不需要任何计时启发式：曾经用
 * 耗时去猜「这是不是真的取消」，猜错的两个方向都伤人，而且同一台机器上还不稳定。
 *
 * 返回 null = 选择器坏了（非取消的失败，含 createWritable 失败）。调用方按
 * pickSaveTarget 里的规则处理：能安全回落就回落，不能就如实失败。
 */
async function attemptPicker<T>(what: string, run: () => Promise<T>): Promise<T | null> {
  try {
    return await run();
  } catch (err) {
    if ((err as { name?: string } | null)?.name === "AbortError") {
      throw new SaveCancelledError(`save picker cancelled by the user (${what})`);
    }
    console.warn(`relayium: ${what} failed, falling back to a browser download`, err);
    return null;
  }
}

/**
 * 选择器坏掉之后，退到剩下的分支**安不安全**。
 *
 * 安全 = 这一批不会被整个攒进内存。SW 流那条路真落盘，安全；剩下的 ZIP / Blob
 * 分支只有在批次小到本来就不会触发内存提示时才安全。
 *
 * 这个判断是桌面上唯一的诚实性缺口的补丁：接收前的文案基于「属性存在」说了
 * 「浏览器会问你存哪里」，于是用户没看到内存提示；如果选择器随后坏掉就悄悄
 * 退到内存，用户等来的会是一个被系统回收的标签页 —— 而且是在一条他被告知会
 * 流式落盘的路径上。宁可失败并让他重试。
 */
function fallbackIsSafe(files: FileMetaLite[], opts: SaveOptions): boolean {
  // 只有**扁平**单文件才能靠 SW 兜底。带路径的单文件根本进不了 SW 分支（那会丢
  // 掉目录层级），它真正的退路是 ZIP —— 把它算成「SW 安全」会让一批大文件夹在
  // 选择器坏掉之后被悄悄塞进内存。
  if (isFlatSingleFile(files) && opts.swStream && swStreamReady()) return true;
  return memoryFallbackIsSafe(files);
}

/**
 * 只剩内存分支（Blob / ZIP）时，这一批扛不扛得住。
 *
 * 和 warnsAboutMemory 用同一个阈值、同一个估算，边界也一样（`<=` 安全）——不然会
 * 出现「接收前提示说没问题、真跑起来却拒绝」这种自相矛盾。
 */
function memoryFallbackIsSafe(files: FileMetaLite[]): boolean {
  const total = files.reduce((n, f) => n + f.size, 0);
  return memoryPeakBytes(files, total) <= LARGE_DOWNLOAD_WARN_BYTES;
}

function nativeSink(writable: FsWritable): FileSink {
  return { write: (c) => writable.write(c), close: () => writable.close(), abort: async()=>{await writable.abort?.();} };
}

/** Split a filename into base + extension, keeping the dot with the extension.
 *  A leading dot (dotfile) or no dot means the whole name is the base. */
export function splitExtension(name: string): { base: string; ext: string } {
  const dot = name.lastIndexOf(".");
  if (dot <= 0) return { base: name, ext: "" };
  return { base: name.slice(0, dot), ext: name.slice(dot) };
}

/** First non-colliding variant of `name` given a `taken` predicate: returns the
 *  name as-is if free, otherwise "base (1).ext", "base (2).ext", … Pure/testable. */
export function nextAvailableName(name: string, taken: (n: string) => boolean): string {
  if (!taken(name)) return name;
  const { base, ext } = splitExtension(name);
  for (let i = 1; ; i++) {
    const candidate = `${base} (${i})${ext}`;
    if (!taken(candidate)) return candidate;
  }
}

// Fallback: buffer in memory, download as a Blob on close. Memory-bound — fine for
// small files on Firefox/Safari, which lack the File System Access API.
function blobSink(name: string): FileSink {
  const parts: Uint8Array[] = [];
  return {
    write: async (chunk) => { parts.push(chunk); },
    abort: async () => { parts.length = 0; },
    close: async () => download(new Blob(parts as BlobPart[]), name),
  };
}

// Compare incrementally. Identical files keep their original timestamp.
// On the first difference, replay only the matched prefix from disk using
// bounded reads, then stream the rest to a newly allocated sibling.
function comparingSink(old: File, verify: () => Promise<void>, create: () => Promise<FileSink>): FileSink {
  let offset = 0;
  let copy: FileSink | undefined;
  return {
    async write(bytes) {
      if (!copy) {
        const prior = new Uint8Array(await old.slice(offset, offset + bytes.length).arrayBuffer());
        if (prior.length === bytes.length && prior.every((v, i) => v === bytes[i])) {
          offset += bytes.length;
          return;
        }
        copy = await create();
        const block = 256 * 1024;
        for (let i = 0; i < offset; i += block) {
          const end = Math.min(i + block, offset);
          const part = new Uint8Array(await old.slice(i, end).arrayBuffer());
          if (part.length !== end - i) throw new Error("Original changed");
          await copy.write(part);
        }
      }
      await copy.write(bytes);
    },
    async abort() { await copy?.abort?.(); },
    async close() {
      if (copy) return copy.close();
      if (offset !== old.size) throw new Error("Incomplete comparison");
      await verify();
    },
  };
}

function directoryTarget(root: FsDirHandle, policy: ConflictPolicy = "rename"): SaveTarget {
  const claimed = new Set<string>();
  const suffix = new Map<string, number>();
  const dirs = new Map<string, FsDirHandle>();
  return {
    label: "已选择目标文件夹",
    delivery: "localCommit",
    async file(name, size, path) {
      if (/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/u.test(path || name)) {
        throw new SaveUnavailableError("Unsafe destination name");
      }
      const segments = safeSegments(path || name);
      const base = segments.pop() ?? "file";
      let dir = root;
      let prefix = "";
      for (const segment of segments) {
        prefix += segment + "/";
        dir = dirs.get(prefix) ?? await dir.getDirectoryHandle(segment, {create:true});
        dirs.set(prefix, dir);
      }
      const key = prefix + base;
      const {base: stem, ext} = splitExtension(base);
      const allocate = async (): Promise<FileSink> => {
        for (let i = suffix.get(key) ?? 0; ; i++) {
          const candidate = i ? stem + " (" + i + ")" + ext : base;
          suffix.set(key, i + 1);
          const relative = prefix + candidate;
          const reservation = relative.normalize("NFC").toLowerCase();
          if (claimed.has(reservation)) continue;
          claimed.add(reservation);
          let handle: FsFileHandle;
          try {
            handle = await dir.getFileHandle(candidate, {create:false});
          } catch (error) {
            const reason = (error as Error)?.name;
            if (reason === "TypeMismatchError") continue;
            if (reason !== "NotFoundError") throw error;
            const fresh = await dir.getFileHandle(candidate, {create:true});
            if (fresh.getFile && (await fresh.getFile()).size !== 0) continue;
            return nativeSink(await fresh.createWritable());
          }
          // Never replace a generated sibling, a normalized unsafe path or
          // an earlier file from this batch. Consent is scoped to one file.
          if (i || policy === "rename" || !handle.getFile || key !== (path || name)) continue;
          const old = await handle.getFile();
          const verify = async () => {
            const now = await handle.getFile!();
            if (now.size !== old.size || now.lastModified !== old.lastModified) {
              throw new Error("Destination changed during transfer");
            }
          };
          if (policy === "compare") {
            if (old.size === size) return comparingSink(old, verify, allocate);
          } else if (await policy(key, old, size)) {
            await verify();
            const sink = nativeSink(await handle.createWritable());
            return {...sink, async close() {
              try { await verify(); await sink.close(); }
              catch (e) { await sink.abort?.(); throw e; }
            }};
          }
        }
      };
      return allocate();
    },
  };
}

/**
 * Open a save destination for a batch. MUST be called from a user gesture
 * (e.g. a click handler) so the underlying picker is allowed to open.
 *
 * - 桌面 + 1 file + File System Access API → a familiar "Save As" dialog, streamed to disk.
 * - 桌面 + >1 file + API → one directory picker; files stream into the chosen folder.
 * - 1 file + opts.swStream + a SW that owns this page → streamed to disk via the SW.
 * - 手机，或没有 API（Firefox/Safari）→ in-memory Blob/ZIP, downloaded on completion.
 *
 * **手机上一次选择器都不开**（见 pickersAllowed）：那里的选择器要么根本弹不出
 * 可用界面，要么是一个误触返回键就整批取消的系统页面。手机因此永远走不到
 * SaveCancelledError 这条路，行为是确定的、和接收前的文案逐字一致的。
 *
 * 桌面上选择器坏掉（非取消的 reject、createWritable 失败）就往下落，除非这一批
 * 大到不能安全塞进内存 —— 那时抛 SaveUnavailableError。见 fallbackIsSafe。
 */
export async function pickSaveTarget(files: FileMetaLite[], opts: SaveOptions = {}): Promise<SaveTarget> {
  const w = window as unknown as SavePickerWindow;
  let pickerBroke = false;

  if (pickersAllowed()) {
    // **扁平**单文件才用 Save As：它交付的是一个文件名，容不下 solo/only.txt 里的
    // solo/。带路径的单文件因此跳过这里，落到下面的目录选择器，由
    // directoryTarget 的 safeSegments(path || name) 把目录建出来。
    if (!opts.directoryOnly && isFlatSingleFile(files) && w.showSaveFilePicker) {
      // Open the Save As dialog now, while the gesture is live.
      const writable = await attemptPicker("showSaveFilePicker", async () => {
        const handle = await w.showSaveFilePicker!({ suggestedName: files[0].name });
        return handle.createWritable();
      });
      if (writable) {
        const sink = nativeSink(writable);
        let used = false;
        return {
          label: "已选择保存位置",
          // 同上：Save As 拿到的也是原生 writable。
          delivery: "localCommit",
          file: async () => {
            if (used) throw new Error("single-file target already consumed");
            used = true;
            return sink;
          },
        };
      }
      // 这套 API 已经证明是坏的，别再拿目录选择器试第二次：点击那一下的
      // transient activation 早被第一个选择器花掉了，第二个只会再抛一次，
      // 而用户看到的是两个凭空冒出来又消失的对话框。
      pickerBroke = true;
    }

    if (!pickerBroke && w.showDirectoryPicker) {
      // Grant folder access now; per-file handles afterwards need no further gesture.
      const root = await attemptPicker("showDirectoryPicker", () => w.showDirectoryPicker!({mode: "readwrite"}));
      if (root) {
        if (root.queryPermission && await root.queryPermission({mode:"readwrite"}) !== "granted") {
          throw new SaveUnavailableError("Folder is not writable");
        }
        return directoryTarget(root, opts.conflict);
      }
      pickerBroke = true;
    }
  }

  if(opts.directoryOnly)throw new SaveCancelledError("Shared folder unavailable");
  if (pickerBroke && !fallbackIsSafe(files, opts)) {
    throw new SaveUnavailableError(
      "the save picker failed and this batch is too large to hold in memory",
    );
  }

  // 没有 File System Access API，但 SW 在管着这一页：让 SW 造一个流式响应，
  // 浏览器边收边写盘。这条排在目录选择器**之后**有两个理由：原生句柄那条路不
  // 依赖 SW 生命周期（空闲回收、部署换版都能掐断 SW 流），可靠性更高；而且插到
  // 前面会把「只有 showDirectoryPicker + 单文件」这个组合从既有分支上抢走，等于
  // 改了现有分支的行为。所以这条只服务真正没有 FSA 的浏览器——Firefox / Safari /
  // 所有手机，也正是这一步想覆盖的人群。
  //
  // 只接**扁平**单文件：SW 流是一条字节流，交付的是一个文件名。
  //
  // 这里曾经写着「单文件即使带着文件夹路径也走这里，落盘就是那个文件本身（丢掉
  // 一层只有它自己的目录）—— 比为了一个文件打一个 ZIP 更接近用户想要的东西」。
  // 那是文件夹传输存在之前的判断，现在它是个 bug：发送方明确发了一棵树，接收方
  // 却按浏览器的不同拿到不同的形状。宁可为一个文件打一个 ZIP，也不要让同一批
  // 文件在 Chrome、Firefox、手机上落出三种结果。多文件仍走目录句柄或 ZIP。
  //
  // opts.swStream 是显式开关，只有下载页打开；实时接收路（App.svelte）一律走不到
  // 这里，理由见 SaveOptions 的注释（ack ≠ 已落盘，与那条路的 durability 语义冲突）。
  if (isFlatSingleFile(files) && opts.swStream && swStreamReady()) {
    try {
      const sink = await openSwStream(files[0].name, contentDisposition(files[0].name));
      let used = false;
      return {
        label: "将流式下载到默认下载目录",
        // ack 只代表 SW 把这一块塞进了 ReadableStream —— 和上面 SaveOptions 那段
        // 注释是同一个判断。浏览器之后仍可能把这次下载丢掉。
        delivery: "browserHandoff",
        file: async () => {
          if (used) throw new Error("single-file target already consumed");
          used = true;
          return sink;
        },
      };
    } catch {
      // 握手没成：SW 刚被换掉/回收，或者它已经交接过、正当场拒收新流（见
      // sw-template 的 retireIfIdle / stream-refused）。
      //
      // 回落到内存分支**只有这一批本来就够小时才诚实**。canStreamToDisk 早就对下载页
      // 说过「这次是流式落盘」，于是 memWarn 那道提示根本没出现过；这时候再默默攒一个
      // 256 MiB 以上的 Blob，用户等来的是一个被系统回收的标签页——而且是在一条他被
      // 明确告知会流式落盘的路径上。宁可如实失败并给他重试入口（下载页把这类归到
      // swFail：字节一个都没错，只是没交到磁盘）。
      //
      // 这条规矩和桌面上选择器坏掉那条是同一条，见上面的 pickerBroke / fallbackIsSafe。
      if (!memoryFallbackIsSafe(files)) {
        throw new SaveUnavailableError(
          "the service worker refused to stream this download and it is too large to hold in memory",
        );
      }
    }
  }

  if (opts.boundedCollection && (!memoryFallbackIsSafe(files) || files.length>10000 ||
      (isNestedFolderBatch(files) && files.reduce((sum,f)=>sum+f.size,0)>128*1024*1024))) {
    throw new SaveUnavailableError("Choose fewer files or a browser with a folder picker");
  }
  // No File System Access API (Firefox/Safari). A folder send can't stream to
  // disk here, and per-file downloads would lose the tree, so bundle the batch
  // into one ZIP that preserves paths. Flat batches keep per-file downloads.
  if (isNestedFolderBatch(files)) {
    const topDir = files.find((f) => f.path?.includes("/"))!.path!.split("/")[0];
    return zipTarget(topDir);
  }
  return {
    label: "将逐个下载到默认下载目录",
    // blobSink 的 close() 是一次 `<a download>` 点击：交给浏览器，不是落盘。
    delivery: "browserHandoff",
    file: async (name) => blobSink(name),
  };
}

/** Concatenate chunks into one contiguous buffer (the ZIP writer stores whole files). */
function concat(parts: Uint8Array[]): Uint8Array {
  const total = parts.reduce((n, p) => n + p.length, 0);
  const out = new Uint8Array(total);
  let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return out;
}

/**
 * Trigger a browser download of a blob under the given filename.
 *
 * This is the *only* download path on Firefox/Safari/mobile (no File System
 * Access API, no SW stream), so two details are load-bearing rather than
 * cosmetic:
 *  - the anchor must be in the document. Firefox ignores programmatic clicks on
 *    a detached anchor.
 *  - the object URL must outlive the click. Starting a download is async; a
 *    synchronous revoke races it and the download fails with nothing on screen.
 *    The delay is the browser's window to latch the blob, after which we still
 *    free it — a leaked object URL pins the whole file in memory.
 */
function download(blob: Blob, name: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  a.rel = "noopener";
  a.style.display = "none";
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
}


/** Explicit ZIP and the folder fallback share identical safe path handling. */
export function zipTarget(topDir="relayium"): SaveTarget {
  const zip = new ZipWriter();
  return {
    label: "将打包为 ZIP 下载",
    // 整批攒在 zip 里，finish() 之前用户手上什么都没有。
    bundled: true,
    // 而 finish() 之后交出去的也只是一次浏览器下载：那一步失败我们看不见。
    delivery: "browserHandoff",
    file: async (name, _size, path) => {
      const parts: Uint8Array[] = [];
      return {
        write: async (c) => { parts.push(c); },
        abort: async () => { parts.length = 0; },
        close: async () => { zip.add(path || name, concat(parts)); },
      };
    },
    done: async () => download(zip.finish(), `${topDir || "relayium"}.zip`),
  };
}

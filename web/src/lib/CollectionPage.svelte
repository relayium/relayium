<script lang="ts">
  import CollectionPassword from "./CollectionPassword.svelte";
  import CollectionCode from "./CollectionCode.svelte";
  import CollectionMailbox from "./CollectionMailbox.svelte";
  import { onDestroy, tick, untrack } from "svelte";
  import { session } from "./auth.svelte";
  import CollectionAgreement from "./CollectionAgreement.svelte";
  import CollectionWelcome from "./CollectionWelcome.svelte";
  import Icon from "./Icon.svelte";
  import { confirmDialog } from "./confirm-dialog.svelte";
  import { lang } from "./i18n.svelte";
  import { UploadError } from "./stored-file";
  import type { DeviceRow } from "./device-list";
  import { destinations, forward } from "./collection-forward";
  import { compatibleWindow, loadWindow, scrollAnchor, unlockLists, possibleDuplicates } from "./collection-window";
  import {linkPreferences, reminders} from "./collection-reminders";
  import {sweepForward,ForwardStorageError} from "./collection-spool";
  import { updateLimits, markReceipts, PartialMarkError, saveOne, canZip, type Mark } from "./collection";
  import { savedHere, remember } from "./collection-history";
  import { sweepGuest, watchSubmissions, dashboard, createLink, enableAccountAccess, acceptCollectionAgreement, namedAddress, modify, inspect, discard, size, saveReviewed,
    type Dashboard, type Link, type Review, type Receipt } from "./collection";
  import CollectionOptions from "./CollectionOptions.svelte";
  import { notifyTransfer } from "./notify";
  import CollectionBackup from "./CollectionBackup.svelte";
  import { holdCollection } from "./collection-activity.svelte";
  import CollectionDeliveries from "./CollectionDeliveries.svelte";
  import { validCollectionPassword, validPersonalPassword } from "./collection-invitation";
  import CollectionLink from "./CollectionLink.svelte";
  import "./collection.css";
  import CollectionWindow from "./CollectionWindow.svelte";
  import CollectionFormFields from "./CollectionFormFields.svelte";
  import type {CollectionForm} from "./collection";
  import {matchIndex,library,archiveName,previewType,previewFile,indexedText,type Memo,type CollectionTemplate} from "./collection-library";
  import {SaveUnavailableError} from "./filesink";

  const zh = $derived(lang() === "zh");
  const owner = $derived(session().user?.id);
  let data = $state.raw<Dashboard>();
  let refreshError = $state("");
  let busy = $state(false), error = $state(""), status = $state("");
  let creating = $state(false);
  let requestError = $state("");
  let previousCount = 1;
  let title = $state(""), description = $state(""), password = $state("");
  let requirePassword = $state(false);
  // Only the matching temporary link, account and revision can use this short-lived password.
  type RecentPassword = { owner: string; revision: number; password: string; timer: ReturnType<typeof setTimeout> };
  let recent = $state<Record<string, RecentPassword>>({});
  function forgetPassword(id: string) {
    if (!recent[id]) return;
    clearTimeout(recent[id].timer);
    delete recent[id];
  }
  function forgetAll() {
    for (const id of Object.keys(recent)) forgetPassword(id);
  }
  let disposed = false;
  onDestroy(() => { disposed = true; forgetAll(); });
  function rememberPassword(account: string, link: Link, value: string, revision: number) {
    if (disposed || owner !== account || link.fixed || !value) return;
    const id = link.id;
    forgetPassword(id);
    recent[id] = { owner: account, revision, password: value, timer: setTimeout(() => forgetPassword(id), 120_000) };
  }
  function currentPassword(link: Link) {
    const entry = recent[link.id];
    return !link.fixed && link.protected && entry?.owner === owner && entry?.revision === link.revision
      ? entry?.password ?? "" : "";
  }
  let files = $state(1), count = $state(1), mb = $state(1), hours = $state(1);
  let inspected = $state.raw<Review[]>([]);
  let chosen = $state<string[]>([]);
  import {clearDownloads,expireDownloads,hasDownloads} from "./collection-cache";
  let recover=$state(false);
  let hasCache=$state(false);
  function refreshCache(id:string){
    void hasDownloads(id).then(found=>{if(id===owner)hasCache=found;}).catch(()=>{});
  }
  let cacheWarning=$state(false);
  async function clearLocal(){
    const id=owner;
    if(!id||busy)return;
    busy=true;
    try{
      await clearDownloads(id);
      if(owner===id){hasCache=false;cacheWarning=false;status=zh?"已清除本账号的下载缓存。":"Download cache cleared for this account.";}
    }catch{if(owner===id)cacheWarning=true;}
    finally{busy=false;}
  }
  let saving = $state<AbortController>();
  let latest = 0, tag = "";
  let refresh: AbortController | undefined;
  let filterLink = $state(""), sort = $state("recent"), dateFilter = $state(""), search = $state("");
  let prefs=$state<ReturnType<typeof linkPreferences>>({});
  let rules=$state<CollectionForm>({});
  let templates=$state<CollectionTemplate[]>([]);
  let memos=$state<Record<string,Memo>>({});
  let singleForward=$state<number>();
  let hashes=$state(0);
  const matches=$derived(hashes ? matchIndex(inspected) : undefined);
  let groupBy=$state("day"),archive=$state(""),rename=$state(false);
  let quietFrom=$state(""),quietTo=$state("");
  let linkList=$state(true);
  import ConflictOptions from "./ConflictOptions.svelte";
  import {pickSaveTarget as folderTarget, type ConflictPolicy} from "./filesink";
  import {saveIndependently,finishIndependentSave,type SaveRetry} from "./collection-independent";
  type BatchState={saved:number[];failed:number[];expires:number};
  let separate=$state<Record<string,BatchState>>({});
  async function independent(item:Review,policy:ConflictPolicy,retry=false){
    const id=owner,entry=item.receipt,key=entry.fileId;
    if(!id||busy||reviewById.get(key)!==item)return;
    const prior=retry?separate[key]?.saved??[]:[];
    const release=holdCollection();
    const controller=new AbortController();
    saving=controller;busy=true;error=status="";cacheWarning=false;
    try{
      await saveIndependently(item,prior,controller.signal,(saved,failed)=>{
        if(owner!==id)return;
        const state={saved,failed,expires:entry.fileExpires};
        const failures=separate[key]?.failed.length??0;
        separate[key]=state;
        if(saved.length<entry.files&&(saved.length===1||saved.length%16===0||failed.length>failures)){
          journal=journal.then(async()=>{await library(id,"independent/"+key,state);})
            .catch(()=>{if(owner===id)cacheWarning=true;});
        }
        status=(zh?"已保存 ":"Saved ")+saved.length+"/"+entry.files+(zh?" · 失败 ":" · Failed ")+failed.length;
      },recover?{owner:id,unavailable:()=>{if(id===owner)cacheWarning=true;}}:undefined,
        (files,opts)=>folderTarget(files,{...opts,conflict:policy}));
      if(id===owner&&separate[key]?.saved.length===entry.files){
        delete separate[key];
        retrySave=finishIndependentSave(key,partial,retrySave);
        checkpoint(id,entry,0);
        mark(entry,"local");
        await setMark([entry],"saved");
      }
    }catch{
      if(id===owner)error=zh?"保存中断。可重新选择可用位置，仅重试未完成文件。":"Interrupted. Choose an available location to retry unfinished files.";
    }finally{
      if(owner===id){
        refreshCache(id);
        const state=separate[key];
        await journal;
        await library(id,"independent/"+key,state??null).catch(()=>{if(owner===id)cacheWarning=true;});
      }
      release();saving=undefined;busy=false;
    }
  }
  let partial=new Map<string,number>();
  let restored=$state<Record<string,number>>({});
  let journal=Promise.resolve();
  // Keep only confirmed local closes. Never retain paths, handles or keys.
  function checkpoint(account:string,entry:Receipt,count:number) {
    const key=entry.fileId;
    if(account===owner) restored[key]=count;
    journal=journal.then(async()=>{
      await library(account,"resume/"+key,count?{count,expires:entry.fileExpires}:null);
    }).catch(()=>{
      if(account===owner)error=zh?"未能记录进度，刷新前请核对下载。":"Could not save progress. Check your files before reloading.";
    });
  }
  async function restoreProgress(account:string,entry:Receipt) {
    if(entry.files<2)return;
    const key=entry.fileId;
    const snapshot=await library<BatchState>(account,"independent/"+key).catch(()=>undefined);
    const valid=(xs:number[])=>Array.isArray(xs)&&xs.length<=entry.files&&xs.every(i=>Number.isInteger(i)&&i>=0&&i<entry.files);
    if(snapshot&&account===owner&&!separate[key]&&snapshot.expires===entry.fileExpires&&snapshot.expires>Date.now()/1000&&
       valid(snapshot.saved)&&valid(snapshot.failed)&&snapshot.saved.length<entry.files&&new Set(snapshot.saved).size===snapshot.saved.length){
      separate[key]=snapshot;
    }
    const prior=await library<{count:number;expires:number}>(account,"resume/"+key).catch(()=>undefined);
    if(prior && account===owner && restored[key]===undefined && prior.expires===entry.fileExpires &&
        prior.expires>Date.now()/1000 && Number.isInteger(prior.count) && prior.count>0 && prior.count<entry.files){
      restored[key]=prior.count;
    }
  }
  function continueLocal(item:Review,count:number){
    if(busy||reviewById.get(item.receipt.fileId)!==item||restored[item.receipt.fileId]!==count)return;
    partial=new Map([[item.receipt.fileId,count]]);
    void save([item],false,undefined,true);
  }
  let preview=$state<Awaited<ReturnType<typeof previewFile>>>();
  let viewer=$state<HTMLDialogElement>();
  let gallery=$state.raw<{item:Review;index:number}>();
  let zoom=$state(false);
  let extension=$state(""), senderFilter=$state("");
  let minMiB=$state<number|undefined>();
  const galleryFiles=$derived(gallery?.item.manifest.files.flatMap((_,i)=>
    previewType(gallery!.item,i)?.startsWith("image/")?[i]:[])??[]);
  function movePhoto(delta:number){
    if(!gallery||busy||galleryFiles.length<2)return;
    const target=(galleryFiles.indexOf(gallery.index)+delta+galleryFiles.length)%galleryFiles.length;
    void showFile(gallery.item,galleryFiles[target]);
  }
  function exportRows(){
    const rows=visible.map(e=>[e.reference??"",new Date(e.committed*1000).toISOString(),e.files,e.plain,e.status??""]);
    const blob=new Blob(["\uFEFF",["reference,utc,files,bytes,status",...rows.map(r=>r.join(","))].join("\r\n")],{type:"text/csv;charset=utf-8"});
    const url=URL.createObjectURL(blob),a=document.createElement("a");
    a.download="Relayium-receipts.csv";a.href=url;a.click();
    setTimeout(()=>URL.revokeObjectURL(url),30000);
  }
  function closePreview(){
    if(preview)URL.revokeObjectURL(preview.url);
    preview=undefined;gallery=undefined;zoom=false;
  }
  $effect(() => {
    const changed = (event: Event) => {
      if (owner && (event as CustomEvent).detail === owner) void sync(owner, true);
    };
    window.addEventListener("collection-mailbox-changed", changed);
    return () => window.removeEventListener("collection-mailbox-changed", changed);
  });
  onDestroy(closePreview);
  async function showFile(item:Review,index:number){
    if(busy||!owner)return;
    const account=owner;
    saving=new AbortController();busy=true;error="";
    try{
      const result=await previewFile(item,index,saving.signal);
      if(account!==owner){URL.revokeObjectURL(result.url);return;}
      closePreview();preview=result;gallery={item,index};hashes++;
      await tick();if(!viewer?.open)viewer?.showModal();
    }catch{error=zh?"预览失败，请尝试保存查看。":"Preview unavailable. Try saving the file.";}
    finally{busy=false;saving=undefined;}
  }
  function quiet(){
    const t=new Date(),now=t.getHours()*60+t.getMinutes();
    const minutes=(s:string)=>Number(s.slice(0,2))*60+Number(s.slice(3));
    const a=minutes(quietFrom),b=minutes(quietTo);
    return !!quietFrom&&!!quietTo&&(a>b?now>=a||now<b:now>=a&&now<b);
  }
  async function storePrefs(){
    const id=owner;
    await tick(); // change handlers can run before the value binding.
    if(!id||id!==owner)return;
    try{await library(id,"settings", $state.snapshot({templates,archive,rename,quietFrom,quietTo}));}
    catch{if(id===owner)error=zh?"偏好仅本次有效。":"Preferences apply to this visit only.";}
  }
  async function storeMemo(id:string,note:string,tag:string){
    const account=owner;if(!account)return;
    memos[id]={note,tag};
    try{await library(account,"memo/"+id,note||tag?{note,tag}:null);}
    catch{if(account===owner)error=zh?"备注仅本次有效。":"Note kept in this session only.";}
  }
  function addTemplate(){
    if(!title.trim())return;
    templates=[{title,description,files,count,mb,hours,rules:{...$state.snapshot(rules),start:undefined}},...templates.filter(t=>t.title!==title)].slice(0,20);
    void storePrefs();
  }
  function useTemplate(t:CollectionTemplate){
    if(!data)return;
    const p=data.policy;
    title=t.title;description=t.description;files=Math.min(t.files,p.files);count=Math.min(t.count,p.submissions);
    mb=Math.min(t.mb,p.bytes/1e6);hours=Math.min(t.hours,p.hours);rules=$state.snapshot(t.rules);password="";
  }
  let notices=$state<string[]>([]);
  let historyOpen = $state(false);
  let historyPanel = $state<HTMLDetailsElement>();
  let emailPanel = $state<HTMLElement>();
  // Old fixed PINs have their own quota, even after migration.
  function inHistory(link: Link) {
    return !data?.collectionEnabled || (link.fixed && !link.personal) ||
      (!!data.accountAccess && !link.accountManaged);
  }
  const historyLinks = $derived((data?.links ?? []).filter(inHistory)
    .sort((a,b) => Number(!!b.personal) - Number(!!a.personal) ||
      Number(!!prefs[b.id]?.pinned) - Number(!!prefs[a.id]?.pinned)));
  const otherLinks = $derived((data?.links ?? []).filter(link => !link.fixed && !link.personal && !inHistory(link))
    .sort((a,b) => Number(!!prefs[b.id]?.pinned) - Number(!!prefs[a.id]?.pinned)));
  function toggle(id:string,key:"folded"|"pinned"){
    prefs[id]={...prefs[id],[key]:!prefs[id]?.[key]};
    try {localStorage.setItem("collect-display:"+owner,JSON.stringify(prefs));} catch { /* session only */ }
  }
  $effect(()=>{
    const d=data,now=time;
    if (!d || d.owner!==owner) return;
    const next=reminders(d,now,zh);
    untrack(()=>{
      const fresh=next.filter(text=>!notices.includes(text));
      if (fresh.length && browserAlerts && !quiet()) void notifyTransfer(fresh.join(" "));
      notices=next;
    });
  });
  let filterStatus=$state(""), loadedQuery=$state("");
  let readFailed=$state<string[]>([]);
  let retrySave=$state<SaveRetry>();
  let reviewing=$state(false);
  const duplicates=$derived(possibleDuplicates(inspected));
  const marks=$derived<Record<Mark,string>>({unread:zh?"未读":"Unread",read:zh?"已读":"Read",saved:zh?"已保存":"Saved",done:zh?"已处理":"Done"});
  let moreBusy = $state(false);
  let deliveries=$state<CollectionDeliveries>();
  let targets = $state.raw<DeviceRow[]>([]);
  let forDevice = $state(""), linkChoices = $state<string[]>([]);
  let batchFiles = $state(1), batchCount = $state(1), batchMB = $state(1);
  let thisVisit = $state<Record<string,boolean>>({});
  const countShown = $derived(data?.total ?? data?.entries.length ?? 0);
  let saved = $state<Record<string, "local" | "browser">>({});
  let time = $state(Date.now() / 1000);
  let pushAlerts=$state(false);
  let browserAlerts = $state(false);
  let keyVersion = $state(0);
  const linksById = $derived(new Map(data?.links.map(l => [l.id,l])));
  const reviewById = $derived(new Map(inspected.map(v => [v.receipt.fileId, v])));
    function heading(e:Receipt){
    if(groupBy==="link")return linksById.get(e.link)?.title??"—";
    if(groupBy==="sender")return reviewById.get(e.fileId)?.manifest.sender?.name||(zh?"未署名或未解锁":"Unnamed or locked");
    const day=new Date(e.committed*1000);day.setHours(0,0,0,0);
    const today=new Date(time*1000);today.setHours(0,0,0,0);
    if(day.getTime()===today.getTime())return zh?"今天":"Today";
    today.setDate(today.getDate()-1);
    return day.getTime()===today.getTime()?(zh?"昨天":"Yesterday"):day.toLocaleDateString();
  }
  // Never let a previous server result appear under newly selected criteria.
  const awaitingResults = $derived(!!data && loadedQuery !== page().toString());
  const visible = $derived.by(() => {
    if (awaitingResults) return [];
    const ext=extension.trim().toLowerCase().replace(/^\./,"");
    const sender=senderFilter.trim().normalize("NFC").toLowerCase();
    const query = search.trim().normalize("NFC").toLowerCase();
    return (data?.entries ?? []).filter(e => {
      if ((filterLink && e.link !== filterLink) || (sort === "pending" && saved[e.fileId] === "local")) return false;
      const item=reviewById.get(e.fileId);
      if(sender&&!item?.manifest.sender?.name?.normalize("NFC").toLowerCase().includes(sender))return false;
      if(ext&&!item?.manifest.files.some(f=>f.name.toLowerCase().endsWith("."+ext)))return false;
      if(minMiB && e.plain<minMiB*1048576)return false;
      if (!query) return true;
      return !!item&&indexedText(item).includes(query)||[e.reference,linksById.get(e.link)?.title,memos[e.fileId]?.tag,memos[e.fileId]?.note]
        .some(field=>field?.normalize("NFC").toLowerCase().includes(query));
    });
  });
  const ordered=$derived(groupBy==="day"?visible:[...visible].sort((a,b)=>heading(a).localeCompare(heading(b))));
  const blocks=$derived(Array.from({length:Math.ceil(ordered.length/24)},(_,i)=>ordered.slice(i*24,i*24+24)));
  let received = $state<HTMLHeadingElement>();
  let settings = $state<HTMLHeadingElement>();
  let backup = $state<HTMLDetailsElement>();
  function restoreKeys() {
    if (!backup) return;
    backup.open = true;
    jump(backup.querySelector("summary") ?? settings);
  }
  let modeButtons = $state<HTMLDivElement>();
  let requestForm = $state<HTMLFormElement>();
  async function focusRequest() {
    await tick();
    requestForm?.querySelector<HTMLInputElement>(requirePassword ? ".password-field input" : ".request-title")?.focus();
  }
  let lastCreated = $state("");
  let filtersOpen = $state(false);
  $effect(() => {
    if (!lastCreated) return;
    const timer = setTimeout(() => lastCreated = "", 12_000);
    return () => clearTimeout(timer);
  });
  const filteredCount = $derived([filterStatus, filterLink, dateFilter, extension, senderFilter,
    minMiB, sort !== "recent"].filter(Boolean).length);
  const filtered = $derived(!!filteredCount || !!search);
  const statusLabel = $derived(filterStatus === "pending" ? (zh ? "待处理" : "Pending")
    : filterStatus === "soon" ? (zh ? "1 小时内到期" : "Expiring within 1h")
    : marks[filterStatus as Mark]);

  function jump(target?: HTMLElement) {
    if (!target) return;
    target.focus({ preventScroll: true });
    target.scrollIntoView({ block: "start" });
  }

  async function showSettings() {
    if (!data?.collectionEnabled) historyOpen = true;
    await tick();
    jump(settings);
  }
  async function showHistory() {
    historyOpen = true;
    await tick();
    jump(historyPanel?.querySelector("summary") ?? undefined);
  }
  function showSubmissions(status: "" | "soon" | "pending") {
    if (busy) return;
    const order = status === "soon" ? "expiry" : "recent";
    const queryChanged = filterStatus !== status || filterLink || dateFilter || sort !== order;
    if (!queryChanged && chosen.length) {
      const keep = new Set(visible.map(e => e.fileId));
      chosen = chosen.filter(id => keep.has(id));
    }
    filterStatus = status;
    filterLink = dateFilter = search = extension = senderFilter = "";
    minMiB = undefined;
    sort = order;
    if (queryChanged) filtersChanged();
    jump(received);
  }

  const active = $derived(data?.links.filter(l => l.state === "open" || l.state === "paused") ?? []);
  const pickedLinks = $derived(active.filter(l => linkChoices.includes(l.id)));
  const personalLink = $derived(active.find(l => l.personal));
  const temporary = $derived(active.filter(l => !l.fixed).length);
  const historicalSlots = $derived(active.filter(l => !l.fixed && inHistory(l)).length);
  const selected = $derived(visible.flatMap(e => {
    const review = reviewById.get(e.fileId);
    return review && chosen.includes(e.fileId) ? [review] : [];
  }));
  function problem(e: unknown) {
    if (e instanceof UploadError && e.status === 429) return zh ? "已达到当前额度，请稍后重试。" : "Limit reached. Try again later.";
    if (e instanceof UploadError && e.status === 409) return zh?"链接已更改，请刷新后重新编辑。":"Link changed. Refresh before editing.";
    if (e instanceof UploadError && e.status === 400) return zh ? "请检查填写的上限和密码长度。" : "Check the limits and password length.";
    return zh ? "操作未完成。请检查网络、登录状态和浏览器存储权限。" : "Check your connection, sign-in and browser storage access.";
  }

  function page(cursor = "") {
    const query = new URLSearchParams({limit:"20",order:sort === "expiry" ? "expiry" : "recent"});
    if (filterStatus) query.set("status",filterStatus);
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
    chosen = []; tag=""; readFailed=[]; retrySave=undefined;
    queueMicrotask(() => { if (owner) void sync(owner,true); });
  }
  async function more() {
    if (!owner || !data?.next || busy || moreBusy) return;
    const id = owner, snapshot = data;
    moreBusy = true;
    try {
      const result = await dashboard("",undefined,page(snapshot.next));
      if (!result || owner!==id || data!==snapshot || result.data.owner!==id) return;
      if (!compatibleWindow(snapshot,result.data)) {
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
      const query=page(), same=loadedQuery===query.toString();
      if (!same) refreshError = "";
      // Keep the default page bounded during a burst until the owner
      // has actually reviewed, selected, scrolled through or appended rows.
      const keep=same && data && (data.entries.length>20 || inspected.length || chosen.length ||
        (received && received.getBoundingClientRect().top<0));
      const result = await loadWindow(id,query,controller.signal,force||!same?"":tag,keep?data:undefined);
      if (turn !== latest || id !== owner) return;
      if (result && result.data.owner !== id) throw new UploadError(401);
      refreshError = "";
      if (!result) return;
      const d = result.data;
      if (data && (d.version ?? 0) > (data.version ?? 0)) {
        status = zh ? "收到新文件，请查看下方提交记录。" : "New files received. Review the submissions below.";
        if (browserAlerts && !pushAlerts && !quiet()) void notifyTransfer(zh ? "有新文件待查收。" : "You have new file submissions.","relayium-collection");
      }
      const adjust=same?scrollAnchor():undefined;
      const live = new Set(d.entries.map(e => e.fileId));
      if (retrySave) {
        const ids=retrySave.ids.filter(k=>live.has(k));
        retrySave=ids.length?{...retrySave,ids}:undefined;
      }
      inspected = inspected.filter(v => live.has(v.receipt.fileId));
      chosen = chosen.filter(k => live.has(k));
      if (filterLink && !d.links.some(l => l.id === filterLink)) {
        filterLink = ""; filtersChanged(); return;
      }
      loadedQuery=query.toString(); tag=result.tag;
      readFailed=readFailed.filter(k=>live.has(k));
      data = d;
      await tick();
      if (turn===latest) adjust?.();
    } catch (e) {
      if (turn !== latest || id !== owner || controller.signal.aborted) return;
      if (e instanceof UploadError && e.status === 401) {
        retrySave=undefined; readFailed=[]; forDevice=""; targets=[];
        tag = ""; data = undefined; inspected = []; chosen = []; saved = {}; password = ""; forgetAll(); requestError = ""; creating = false; saving?.abort();
      }
      refreshError = problem(e);
    } finally { if (refresh === controller) refresh = undefined; }
  }
  $effect(() => {
    const id = owner;
    untrack(forgetAll); requestError = ""; requirePassword = false;
    lastCreated = ""; linkList = true; historyOpen = false; filtersOpen = false; groupBy = "day";
    tag = ""; data = undefined; inspected = []; chosen = []; saved = {}; filterLink = "";
    filterStatus=""; loadedQuery=""; readFailed=[]; retrySave=undefined;
    linkChoices = []; targets = []; forDevice = "";
    refreshError = ""; thisVisit = {}; dateFilter = ""; search = ""; sort = "recent"; creating = false; status = ""; error = ""; password = "";
    extension=senderFilter="";minMiB=undefined;
    templates=[];memos={};archive="";rename=false;quietFrom=quietTo="";partial.clear();restored={};separate={};rules={};
    untrack(closePreview);
    if (!id) return;
    void library<{templates:CollectionTemplate[];archive:string;rename:boolean;quietFrom:string;quietTo:string}>(id,"settings").then(p=>{
      if(id!==owner||!p)return;
      templates=p.templates;archive=p.archive;rename=p.rename;quietFrom=p.quietFrom;quietTo=p.quietTo;
    }).catch(()=>{});
    try { browserAlerts = localStorage.getItem("collect-notify:"+id) === "on"; }
    catch { browserAlerts = false; }
    pushAlerts=false; notices=[]; prefs=linkPreferences(id);
    recover=false;cacheWarning=false;
    hasCache=false;
    void expireDownloads().then(()=>refreshCache(id)).catch(()=>{});
    void sweepForward().catch(()=>{});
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
  async function confirmLocal(entry:Receipt) {
    const confirmed=saved[entry.fileId]==="browser";
    mark(entry,confirmed?"local":undefined);
    if (confirmed) await change(()=>markReceipts([entry],"saved"));
    else if (entry.status==="saved") await change(()=>markReceipts([entry],"read"));
  }

  async function reviewPage(all=false,retry=false) {
    if (busy || moreBusy || !data || !owner) return;
    const id=owner, controller=new AbortController();
    const {signal}=controller;
    refresh?.abort(); latest++;
    saving=controller; reviewing=busy=true; error=""; status="";
    try {
      if (all) {
        const query=page();
        const result=await loadWindow(id,query,signal,"",data,true,(n,total)=>{
          if (owner===id) status=(zh?"读取记录 ":"Loading ")+n+"/"+total;
        });
        if (!result || id!==owner || signal.aborted) return;
        const live=new Set(result.data.entries.map(e=>e.fileId));
        inspected=inspected.filter(v=>live.has(v.receipt.fileId));
        chosen=chosen.filter(k=>live.has(k));
        data=result.data; tag=result.tag; loadedQuery=query.toString();
      }
      const jobs=data.entries.filter(e=>!reviewById.has(e.fileId)&&(!retry||readFailed.includes(e.fileId)));
      const failures:string[]=[], buffer:Review[]=[];
      let n=0;
      const flush=()=>{if (owner===id && buffer.length) inspected=[...inspected,...buffer.splice(0)];};
      await unlockLists(data,jobs,signal,(item,entry)=>{
        if (owner!==id) return;
        if(item){
          buffer.push(item);
          void restoreProgress(id,entry);
          void library<Memo>(id,"memo/"+entry.fileId).then(m=>{if(m&&id===owner&&!memos[entry.fileId])memos[entry.fileId]=m;}).catch(()=>{});
        } else failures.push(entry.fileId);
        if (++n%20===0) flush();
        status=(zh?"本机验证清单 ":"Verifying locally ")+n+"/"+jobs.length;
      });
      if (owner!==id) return;
      flush();
      readFailed=failures;
      if (failures.length) error=zh?failures.length+" 批未能验证，请重试。旧链接可能需要先恢复密钥。":"Could not verify "+failures.length+" lists. Retry or restore missing keys for older links.";
    } catch (e) {if(owner===id&&!signal.aborted) error=problem(e);}
    finally {if (owner===id) status=""; reviewing=busy=false; saving=undefined;}
  }

  async function reportPartial(id: string, failure: PartialMarkError) {
    await sync(id, true);
    if (owner !== id) return;
    const n = failure.confirmed, rest = failure.total - n;
    error = zh ? "前 " + n + " 批已确认。请核对剩余 " + rest + " 批的状态。"
      : "Confirmed the first " + n + " submissions. Check the status of the remaining " + rest + ".";
  }

  async function setMark(entries: Receipt[],mode:Mark|"seen") {
    const id=owner;
    if (!id) return;
    try {
      await markReceipts(entries,mode);
      if (owner===id) await sync(id,true);
    } catch (e) {
      if (owner !== id) return;
      if (e instanceof PartialMarkError) await reportPartial(id, e);
      else error=zh?"状态未同步，请刷新核对。":"Status not synced. Refresh to check.";
    }
  }

  async function change(action: () => Promise<unknown>, note = "", randomRequest = false) {
    if (!owner || busy) return;
    const id = owner;
    busy = true; error = ""; status = "";
    try {
      await action();
      if (owner === id) { if (note) status = note; await sync(id, true); }
    } catch (e) {
      if (id !== owner) return;
      if (e instanceof PartialMarkError) await reportPartial(id, e);
      else if (randomRequest) requestError = problem(e);
      else error = problem(e);
    }
    finally { busy = false; }
  }
  async function enableCollection(version: string) {
    const id = owner;
    if (!id || !data || data.collectionEnabled || data.collectionAgreement !== version) return;
    await change(() => acceptCollectionAgreement(id, version), zh ? "已开通文件收集。" : "File collection enabled.");
    if (owner === id && data?.collectionEnabled) {
      historyOpen = false;
      await tick();
      if (owner === id) jump(historyPanel?.querySelector("summary") ?? emailPanel);
    }
  }
  function begin(protectedLink: boolean) {
    if (!data?.collectionEnabled || busy) return;
    requestError = "";
    if (creating) {
      // Switching protection must not discard the title, limits or custom fields.
      if (!protectedLink) password = "";
      requirePassword = protectedLink;
      void focusRequest();
      return;
    }
    const p = data.policy;
    lastCreated = "";
    requirePassword = protectedLink;
    rules = {}; creating = true; title = "";
    description = ""; password = ""; files = p.files; count = p.submissions;
    mb = p.bytes / 1e6; hours = p.hours;
    error = ""; status = "";
    previousCount = p.submissions;
    void focusRequest();
  }
  function cancelRequest() {
    modeButtons?.querySelector<HTMLButtonElement>('[aria-pressed="true"]')?.focus();
    creating = false; password = ""; requestError = "";
  }
  async function migrate(link: Link) {
    const id = owner, revision = link.revision;
    if (!id || !data?.accountAccess || busy || link.accountManaged) return;
    const label = link.title + " · #" + link.id.slice(-6);
    const message = zh
      ? "为「" + label + "」启用账号收件？\n\n浏览器会把该链接的收件密钥交给 Relayium 加密保存。服务器将能解密这条链接过去和今后收到的文件、文件名和留言。任何登录你账号的人都能下载未到期的文件。\n\n网址、上传密码和文件到期时间不变。启用后无法撤回。"
      : "Enable account access for “" + label + "”?\n\nYour browser will send this link’s receiving key to Relayium for encrypted storage. The server will be able to decrypt past and future files, names and messages. Anyone signed in to your account can download unexpired files.\n\nThe link, upload password and expiry dates stay the same. This cannot be undone.";
    if (!await confirmDialog(message, zh ? "同意并启用" : "Agree and enable") || busy || owner !== id ||
        !data?.links.some(l => l.id === link.id && l.revision === revision && !l.accountManaged)) return;
    await change(async () => {
      const enabled = await enableAccountAccess(id, link);
      if (id !== owner) return;
      if (enabled) status = zh ? "已启用账号收件。现在可以在其他浏览器登录下载。" : "Account access enabled. Sign in on another browser to download.";
      else error = zh ? "这条旧链接的密钥不在此浏览器。请用原浏览器启用，或先恢复收件密钥。" : "This browser lacks the original key. Enable access in the original browser or restore its receiving key first.";
    });
  }
  // The email form has its own secret and uses only the verified mailbox.
  // Never copy the temporary request’s fields, limits or password into it.
  async function create(code?: string) {
    if (!owner || busy || !data?.policy.enabled || !data.collectionEnabled) return;
    const { policy, day, mailbox, accountAccess } = data;
    const personal = code !== undefined;
    if (personal) {
      if (personalLink || !data.fixedCodeAvailable || !mailbox?.email || !validPersonalPassword(code)) return;
    } else if (!creating || !title.trim() || (requirePassword && !validCollectionPassword(password)) ||
      temporary >= policy.links || (policy.createsDay > 0 && day.creates >= policy.createsDay)) return;
    const id = owner;
    if (!personal) requestError = "";
    let createdId = "";
    await change(async () => {
      const secret = code ?? (requirePassword ? password : "");
      const created = await createLink(id, personal ? {
        fixed: true, personal: true, aliasFor: mailbox?.email,
        title: zh ? "固定收件链接" : "Fixed upload link", description: "", password: secret,
        files: policy.files, submissions: policy.submissions, bytes: policy.bytes, hours: policy.hours,
      } : {
        fixed: false, form: $state.snapshot(rules), title, description, password: secret,
        files, submissions: count, bytes: Math.floor(mb * 1e6), hours,
      }, accountAccess);
      if (owner !== id) return;
      if (!personal) {
        if (created.protected && created.revision) rememberPassword(id, created, secret, created.revision);
        linkList = true;
        creating = false; password = ""; requirePassword = false;
      }
      createdId = created.id;
    }, "", !personal);
    if (owner !== id || !createdId) return;
    lastCreated = createdId;
    await tick();
    if (owner !== id) return;
    const card = document.querySelector<HTMLElement>(".collection .new-address");
    if (card) jump(card);
    else if (refreshError) status = zh ? "链接已创建，请刷新查看。" : "Link created. Refresh to view it.";
  }
  async function replaceEmail(link: Link) {
    const id = owner, revision = link.revision;
    const eligible = () => id && id === owner && !busy && data?.accountAccess && data.policy.enabled &&
      data.fixedCodeAvailable && personalLink?.id === link.id && personalLink.revision === revision &&
      !personalLink.pending && !personalLink.accountManaged && !!link.aliasEmail && data.mailbox?.email === link.aliasEmail;
    if (!eligible()) return;
    const message = zh
      ? "永久关闭原邮箱链接并重新设置？旧密码将立即失效。下一步需为同一邮箱设置新密码才能继续收件。已收文件保留到期，仍需原密钥才能下载。关闭后无法撤销。"
      : "Permanently close the current email link? Its password will stop working immediately. Set a new password for the same email in the next step to resume uploads. Existing files keep their expiry dates and still require the original key. Closing cannot be undone.";
    if (!await confirmDialog(message) || !eligible()) return;
    await change(() => modify(link, "close"), zh ? "原链接已关闭。请设置新密码继续收件。" : "Old link closed. Set a new password to resume uploads.");
    await tick();
    if (owner === id && !personalLink) {
      historyOpen = false;
      jump(emailPanel?.querySelector<HTMLInputElement>(".code-value") ?? emailPanel);
    }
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
  async function chooseDevice(entry:Receipt,index?:number) {
    const id = owner;
    if (!id || busy) return;
    if (forDevice === entry.fileId && singleForward===index) {forDevice="";return;}
    singleForward=index;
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
    const index=singleForward;
    const chosenFile=index===undefined?undefined:item.manifest.files[index];
    if (!id || busy || !await confirmDialog((zh ? "将所选文件重新加密并发送到自己的设备？会额外占用流量和存储。仅转发可信文件。" :
      "Re-encrypt and send this selection to your device? Uses additional transfer and storage. Only forward files you trust.")+"\n"+d.Name+" · "+(chosenFile?chosenFile.name+" · ":"")+size(chosenFile?.size??item.receipt.plain))
      || owner !== id || busy) return;
    const release = holdCollection();
    saving = new AbortController(); busy=true; error=""; status="";
    try {
      const task=await forward(item,d,saving.signal,(sending,n) => {
        if (owner===id) status = (sending ? (zh?"正在发送 ":"Sending ") : (zh?"正在验证 ":"Verifying "))+size(n);
      },index);
      if (owner===id) {deliveries?.track(d.ID,task,item.receipt.reference??"");forDevice="";status = zh ? "已加入设备收件箱，请在目标设备确认保存。" : "Queued for Device Inbox. Check the destination for delivery.";}
    } catch (e) {
      if (id===owner && (e instanceof ForwardStorageError || (e instanceof DOMException && e.name==="QuotaExceededError"))) {
        status=""; error=zh?"大文件转交需要浏览器支持私有存储和足够的可用空间。":"Large transfers need browser private storage and free space.";
      } else if (id===owner) {status=""; error=zh?"转交未确认。请先检查设备收件箱再重试。":"Transfer unconfirmed. Check Device Inbox before retrying.";}
    } finally {release(); busy=false; saving=undefined;}
  }
  async function review(link: Link, entry: Receipt) {
    if (!owner || busy) return;
    const id = owner;
    busy = true; error = "";
    try {
      const v = await inspect(id, link, entry);
      if (id === owner) {
        inspected = [...inspected, v];
        void restoreProgress(id,entry);
        const memo=await library<Memo>(id,"memo/"+entry.fileId).catch(()=>undefined);
        if(memo&&owner===id)memos[entry.fileId]=memo;
        if (entry.status==="unread" && filterStatus!=="unread") await setMark([entry],"seen");
      }
    } catch {
      if (id === owner) error = link.accountManaged
        ? (zh ? "未能验证文件清单，请刷新页面或重新登录后重试。" : "Could not verify the file list. Refresh or sign in again.")
        : (zh ? "清单无法验证。请先恢复密钥或使用原浏览器。" : "Cannot verify the file list. Restore your keys or use the original browser.");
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
          await library(id,"independent/"+entry.fileId,null).catch(()=>{if(id===owner)cacheWarning=true;});
          if(owner===id)delete separate[entry.fileId];
          await clearDownloads(id,entry.fileId).catch(()=>{if(id===owner)cacheWarning=true;});
          if (owner !== id) return;
          mark(entry);
          chosen = chosen.filter(k => k !== entry.fileId);
        } catch { failed++; }
      }
      if (owner!==id) return;
      refreshCache(id);
      if (failed) error = zh ? failed+" 批未确认删除，请刷新核对。" : "Unconfirmed deletions · "+failed+". Refresh to check.";
      else status = zh ? "已删除 "+n+" 批文件。" : "Deleted submissions · "+n;
      await sync(id,true);
    } finally { busy=false; }
  }
  async function save(batch: Review[], zip=false, single?:number, retry=false) {
    if (!batch.length || busy || !owner) return;
    const id = owner;
    const release = holdCollection();
    const remaining=new Set(batch.map(item=>item.receipt.fileId));
    const localSaved:Receipt[]=[];
    if(!retry)partial=new Map();
    const plan=partial;
    const organize=archive||rename?(review:Review,name:string,i:number)=>{
      const relative=archiveName(review,name,i,archive,rename,linksById.get(review.receipt.link)?.title??"");
      return !archive&&batch.length>1?review.receipt.fileId+"/"+relative:relative;
    }:undefined;
    retrySave=undefined;
    saving = new AbortController(); busy = true; error = ""; status = "";
    try {
      cacheWarning=false;
      const recovery=recover&&!zip?{owner:id,unavailable:()=>{if(owner===id)cacheWarning=true;}}:undefined;
      // Legacy servers stream the entire submission even for one file.
      const total=single!==undefined&&batch[0].slices?batch[0].manifest.files[single].size:batch.reduce((sum,item)=>
        sum+item.manifest.files.slice(item.slices?(plan.get(item.receipt.fileId)??0):0).reduce((s,f)=>s+f.size,0),0);
      let last=performance.now(),bytes=0,rate=0;
      status=zh?"准备保存…":"Preparing to save…";
      const progress=(n:number)=>{
        if(owner!==id)return;
        if(n>=total){status=zh?"正在验证并保存…":"Verifying and saving…";return;}
        const now=performance.now(),elapsed=now-last;
        if(elapsed<500)return;
        const sample=(n-bytes)*1000/elapsed;
        rate=rate?rate*0.75+sample*0.25:sample;
        last=now;bytes=n;
        status=(zh?"正在保存 ":"Saving ")+size(n)+" / "+size(total)+
          (rate>0?" · "+size(Math.round(rate))+"/s · "+(zh?"约 ":"~")+Math.ceil((total-n)/rate)+(zh?" 秒":" s"):"");
      };
      const committed=single!==undefined ? await saveOne(batch[0],single,saving.signal,progress,recovery) :
        await saveReviewed(batch, saving.signal, progress, (entry, local) => {
        remaining.delete(entry.fileId);
        if(entry.files>1)checkpoint(id,entry,0);
        if (local) {
          localSaved.push(entry);
          if(owner===id&&separate[entry.fileId]){
            delete separate[entry.fileId];
            void library(id,"independent/"+entry.fileId,null).catch(()=>{if(owner===id)cacheWarning=true;});
          }
        }
        if (owner !== id) return;
        mark(entry,local ? "local" : "browser");
        chosen = chosen.filter(k => k !== entry.fileId);
      },zip,plan,organize,(entry,n)=>{
        if(n===1||n%16===0)checkpoint(id,entry,n);
      },recovery);
      if (id===owner)hashes++;
      if (id === owner) status = committed ? (zh ? "文件已保存。" : "Files saved.") :
        (zh ? "已交给浏览器下载，请检查下载记录。" : "Download handed to the browser. Check your downloads.");
    } catch (failure) {
      status = "";
      if(single===undefined&&!zip)for(const {receipt} of batch){
        const count=plan.get(receipt.fileId);
        if(count && count<receipt.files && remaining.has(receipt.fileId))checkpoint(id,receipt,count);
      }
      await journal;
      if (id===owner && remaining.size) retrySave={ids:[...remaining],zip,single};
      if (id===owner && failure instanceof SaveUnavailableError)error=zh?"浏览器无法安全保存这么多文件，请分批保存或使用支持文件夹选择的浏览器。":"This browser cannot safely save this many files. Choose fewer files or use a folder picker.";
      else if(id===owner && failure instanceof DOMException && failure.name==="QuotaExceededError")
        error=zh?"存储空间不足，请释放空间或更换位置后重试。":"Not enough space. Free space or retry in another location.";
      else if(id===owner && failure instanceof DOMException && failure.name==="NotAllowedError")
        error=zh?"没有写入权限，请重新授权或选择其他文件夹。":"Write access denied. Grant access or select another folder.";
      else if (id === owner) error = zh ? "保存中止，部分文件可能已经写入。" : "Save interrupted. Some files may already be on disk.";
    } finally {
      if(owner===id&&recover)refreshCache(id);
      if (owner===id && localSaved.length) await setMark(localSaved,"saved");
      release(); saving = undefined; busy = false;
    }
  }
</script>

<section class="collection page-enter collect-owner">
  <header class="ui-page-head collect-head">
    <div>
      <h1>{zh ? "文件收集" : "Collect files"}</h1>
      {#if owner && session().user?.email}
        <small class="collection-account">{zh ? "当前账户" : "Signed in as"} · <span dir="auto">{session().user?.email}</span></small>
      {/if}
    </div>
    {#if owner && data?.owner === owner}
      <div class="actions">
        <button disabled={busy} onclick={() => owner && sync(owner)}>
          <svg width="16" height="16" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <path d="M20 10a8 8 0 1 0-1.4 6.6M20 4v6h-6"/>
          </svg>
          {zh ? "刷新" : "Refresh"}
        </button>
        {#if data.collectionEnabled || data.links.length}
          <button onclick={showSettings}>{zh ? "收件设置" : "Settings"}</button>
        {/if}
      </div>
    {/if}
  </header>
  {#if refreshError && !awaitingResults}<p role="alert">{refreshError}</p>{/if}
  {#if error}<p role="alert">{error}</p>{/if}
  {#if status}<p role="status">{status}</p>{/if}
  {#if !owner}
    <CollectionWelcome />
  {:else if data && owner === data.owner}
    {@const p = data.policy}
    {#if !data.collectionEnabled}
      {#key owner + "/" + data.collectionAgreement}
        <CollectionAgreement {busy} notice={data.collectionAgreement} hasLinks={!!data.links.length} allowed={p.enabled} enable={enableCollection} />
      {/key}
    {/if}
    {#if data.collectionEnabled || data.links.length}
    {@const d = data.day}
    {@const createFull = p.createsDay > 0 && d.creates >= p.createsDay}
    {@const sharedFull = (p.submissionsDay > 0 && d.count >= p.submissionsDay) || (p.bytesDay > 0 && d.bytes >= p.bytesDay)}
    {#snippet addressCard(link: Link)}
      <CollectionLink historical={inHistory(link)}
        replaceEmail={data?.accountAccess && p.enabled && data.fixedCodeAvailable && link.personal && link.aliasEmail && data.mailbox?.email === link.aliasEmail ? replaceEmail : undefined}
        migrate={data?.accountAccess ? migrate : undefined} {restoreKeys} {rememberPassword} fresh={lastCreated === link.id} {change} {time} codeAvailable={!!data?.fixedCodeAvailable}
        recent={currentPassword(link)}
        forget={() => forgetPassword(link.id)} pinned={!!prefs[link.id]?.pinned} folded={!!prefs[link.id]?.folded} toggle={key=>toggle(link.id,key)} {link} {owner} {busy} {manage} policy={p} tier={data!.tier} {sharedFull} />
    {/snippet}
    {#if historyLinks.length}
      <details class="link-history" bind:open={historyOpen} bind:this={historyPanel}>
        <summary>
          <span>{zh ? "历史收件链接" : "Previous upload links"} · {historyLinks.length}</span>
          {#if !data.collectionEnabled && countShown}
            <small>{zh ? "收到的文件" : "Submissions"} · {countShown}</small>
          {/if}
        </summary>
        {#if historyOpen}
          <div class="previous-links">
            {#if historyLinks.some(l => !l.accountManaged)}
              <p>{data.accountAccess
                ? (zh ? "在持有原密钥的浏览器逐条迁移，或先恢复备份、连接密钥同步。迁移前仍使用原密钥。" : "Migrate each link in the original browser, or restore a backup or connect key sync here first. Until then, the original keys are required.")
                : (zh ? "开通与否不影响旧链接。可在原浏览器继续查收，或在这里恢复收件密钥。" : "Existing links keep their current status. Use the original browser or restore your receiving keys here.")}</p>
              <div class="actions">
                <button class="restore-keys" onclick={restoreKeys}>{zh ? "恢复收件密钥" : "Restore receiving keys"}</button>
                {#if countShown}<button onclick={() => jump(received)}>{zh ? "查看收件" : "View submissions"}</button>{/if}
              </div>
            {/if}
            {#each historyLinks as link (link.id + "/" + keyVersion)}
              {@render addressCard(link)}
            {/each}
          </div>
        {/if}
      </details>
    {/if}
    <div class="collection-tools" hidden={!data.collectionEnabled && !historyOpen}>
    {#if countShown || filtered || data.overview?.pending || data.overview?.soon}
      <nav class="collect-shortcuts" aria-label={zh ? "收件概览" : "Collection overview"}>
        <button onclick={() => jump(received)}>
          <Icon name="inbox" size={18} />{zh ? "查看收件" : "Submissions"}
        </button>
        {#if data.overview}
          <button class:active={filterStatus === "pending"} disabled={busy} onclick={() => showSubmissions("pending")}>
            {zh ? "待处理" : "Pending"} <strong>{data.overview.pending}</strong>
          </button>
          <button class:active={filterStatus === "soon"} disabled={busy} onclick={() => showSubmissions("soon")}>
            {zh ? "1 小时内到期" : "Expiring in 1h"} <strong>{data.overview.soon}</strong>
          </button>
        {/if}
      </nav>
    {/if}
    {#if d.pending}
      <div class="upload-progress" role="status">{zh ? d.pending + " 批正在上传，已预留收件额度。" : d.pending + " uploads in progress. Capacity reserved."}</div>
    {/if}
    {#if data.accountAccess}
      <div class="collect-guide account-notice">
        <strong>{zh ? "账号收件" : "Account access"}</strong>
        <span>{zh
          ? "新链接可发给任何人，对方无需登录就能上传。你在任意浏览器登录同一账号，即可查看链接、管理密码并下载未到期的文件。"
          : "Anyone you invite can upload without signing in. Sign in to the same account in any browser to see new links, manage passwords and download files before expiry."}</span>
        <p>{zh
          ? "文件在上传前加密。Relayium 服务器保管收件密钥，能解密这些文件。账号收件不提供端到端加密。"
          : "Files are encrypted before upload. Relayium holds the receiving key, so the server can decrypt these files. Account access does not provide end-to-end encryption."}</p>
        <details>
          <summary>{zh ? "登录后为什么能下载？" : "How does signing in unlock files?"}</summary>
          <p>{zh
            ? "每个链接都有自己的收件密钥。创建时，浏览器将密钥交给服务器加密保存。登录后，服务器核对账号和链接归属，再把密钥发给浏览器，用于解密文件、文件名和留言。创建链接的浏览器也可保留加密副本，供备份或同步。"
            : "Each link has its own receiving key. At creation your browser sends it to the server for encrypted storage. The server checks your signed-in account owns the link before returning its key. Your browser decrypts files, names and messages. The original browser may also keep an encrypted copy for backup or sync."}</p>
          <p>{zh
            ? "收件密码只控制上传。任何能登录你账号的人都能下载，请在公用设备上用完退出。旧链接需单独启用账号收件，其他传输方式不变。"
            : "Upload passwords only control submission. Anyone signed in to your account can download, so sign out on shared devices. Older links need individual approval. Other transfer modes are unchanged."}</p>
        </details>
      </div>
    {:else if data.collectionEnabled}
    <p class="collect-guide">{zh
      ? "把链接发给对方，对方无需登录就能上传。你可以在文件到期前，随时用持有收件密钥的手机或电脑下载。"
      : "Send a link so others can upload without signing in. Download their files before expiry on any phone or computer with your receiving keys."}</p>
    {/if}
    {#if data.collectionEnabled}
    <section class="collect-purpose personal-area" bind:this={emailPanel} tabindex="-1">
      <div class="purpose-head">
        <span class="purpose-icon"><Icon name="link" size={20} /></span>
        <div class="purpose-copy">
          <h2>{zh ? "固定邮箱链接" : "Fixed email link"}</h2>
          {#if personalLink && inHistory(personalLink)}
            <p>{zh ? "此邮箱已有旧链接。请在「历史收件链接」迁移或重新设置。" : "This email has an older link. Open Previous upload links to migrate it or set it up again."}</p>
          {:else if personalLink && !personalLink.pinBox}
            <p>{zh ? "对方凭原密码反复上传。可换成 6 位数字密码，链接不变，旧密码立即失效。" : "Senders can reuse your current password. Set a 6-digit password to replace it and keep the same URL."}</p>
          {:else}
            <p>{zh ? "对方凭 6 位数字密码反复上传。换密码后，链接不变，旧密码立即失效。" : "Each upload requires a 6-digit password. Change it to revoke the old password and keep the same URL."}</p>
          {/if}
        </div>
      </div>
      {#if personalLink && inHistory(personalLink)}
        <button class="review-previous" onclick={showHistory}>{zh ? "管理旧邮箱链接" : "Manage previous email link"}</button>
      {:else if personalLink}
        {#key owner + "/" + personalLink.id + "/" + keyVersion}{@render addressCard(personalLink)}{/key}
      {:else if data.mailbox?.email}
        <div class="email-preview">
          <div class="line">
            <span>{zh ? "邮箱链接预览" : "Email link preview"}</span>
            <small>{zh ? "尚未启用" : "Not active"}</small>
          </div>
          <bdi dir="ltr">{namedAddress(data.mailbox.email)}</bdi>
        </div>
        {#if !p.enabled}
          <small>{zh ? "当前套餐的文件收集暂时停用。" : "Collection is paused for this plan."}</small>
        {:else if !data.fixedCodeAvailable}
          <small>{zh ? "正在更新固定链接，请稍后刷新。" : "Fixed links are being updated. Refresh shortly."}</small>
        {:else}
          {#key owner + "/" + data.mailbox.email}
            <CollectionCode setup managed={!!data.accountAccess} {busy} save={create} />
          {/key}
        {/if}
      {/if}
      {#if data.mailbox}
        {#snippet mailbox()}
          {#key JSON.stringify(data?.mailbox)}
            <CollectionMailbox {owner} loginEmail={session().user?.email} initial={data?.mailbox} />
          {/key}
        {/snippet}
        {#if personalLink || data.mailbox.email}
          <details class="mailbox-details">
            <summary>{zh ? "管理收件邮箱" : "Manage receiving email"}</summary>
            {@render mailbox()}
          </details>
        {:else}
          <small>{zh ? "先验证收件邮箱，再设置 6 位密码。链接会显示这个邮箱。" : "Verify your receiving email, then set a 6-digit password. The address will appear in the link."}</small>
          {@render mailbox()}
        {/if}
      {:else if !personalLink}
        <small role="alert">{zh ? "未能读取收件邮箱，请刷新页面。" : "Could not load your receiving email. Reload this page."}</small>
      {/if}
    </section>
    {/if}
    {#if data.collectionEnabled}
    <section class="collect-purpose random-area">
      <div class="purpose-head">
        <span class="purpose-icon"><Icon name="clock" size={20}/></span>
        <div class="purpose-copy">
          <h2>{zh ? "随机收件链接" : "Random upload links"}</h2>
          <p>{zh ? "不显示邮箱。可限制有效期、提交次数，或只收一次。" : "Keep your email private. Set an expiry and allow one or more submissions."}</p>
        </div>
        <span class="link-capacity" title={data.tier.toUpperCase()}>{zh ? "已用" : "In use"} {temporary}/{p.links}</span>
      </div>
      {#if historicalSlots}
        <small>{zh ? "已用额度包含历史收件链接中的 " + historicalSlots + " 条随机链接。" : "Random links in Previous upload links also count toward this limit (" + historicalSlots + ")."}</small>
      {/if}
      {#if !p.enabled}
        <p>{zh ? "当前套餐的文件收集暂时停用。" : "Collection is paused for this plan."}</p>
      {:else if data.collectionEnabled}
        <div bind:this={modeButtons} class="actions choices" class:choosing={creating}>
          <button class:primary={!creating || requirePassword} aria-pressed={creating && requirePassword}
            disabled={busy || createFull || temporary >= p.links} onclick={() => begin(true)}>
            <Icon name="lock" />{zh ? "创建带密码链接" : "Create password link"}
          </button>
          <button class:primary={creating && !requirePassword} aria-pressed={creating && !requirePassword}
            disabled={busy || createFull || temporary >= p.links} onclick={() => begin(false)}>
            <Icon name="link" />{zh ? "创建免密码链接" : "Create password-free link"}
          </button>
        </div>
        {#if createFull}
          <small>{zh ? "今日新建额度已用完，可再次创建的时间 " : "Daily creation limit reached. Try again after "}{new Date(d.nextCreate * 1000).toLocaleString()}</small>
        {/if}
        {#if temporary >= p.links}
          <small>{zh ? "随机链接数量已达上限。可继续使用已有链接，或关闭一条后再创建。" : "All random link slots are in use. Keep using an existing link or close one to create another."}</small>
        {/if}
      {/if}
      {#if creating && p.enabled && data.collectionEnabled}
        <form bind:this={requestForm} class="box create-link" onsubmit={e => {e.preventDefault(); void create();}}>
          <div class="line">
            <h3>{zh ? "设置随机链接" : "Set up random link"}</h3>
            <button type="button" disabled={busy} class="dismiss-form" onclick={cancelRequest}>
              <Icon name="close" />{zh ? "取消" : "Cancel"}
            </button>
          </div>
          {#if requirePassword}
            <CollectionPassword bind:password {busy} />
          {:else}
            <small>{zh ? "无需密码，任何拿到完整链接的人都能提交文件。" : "Anyone with the full link can upload without a password."}</small>
          {/if}
          <label>{zh ? "给提交者看的标题" : "Title for senders"}<input required disabled={busy} maxlength="80" placeholder={zh ? "例如，活动照片" : "e.g. Event photos"} class="request-title" bind:value={title} /></label>
          <label>{zh ? "说明（选填）" : "Instructions (optional)"}<textarea disabled={busy} maxlength="500" rows="2" bind:value={description}></textarea></label>
          <div class="line limit-mode">
            <strong>{zh ? "收件限制" : "Submission limits"}</strong>
            <button class="once-only" type="button" disabled={busy || p.submissions === 1} aria-pressed={count === 1}
              onclick={() => {
                if (count === 1) count = Math.min(previousCount, p.submissions);
                else { previousCount = count > 1 ? count : p.submissions; count = 1; }
              }}>
              {#if count === 1}✓ {/if}{zh ? "只收一次" : "One submission only"}
            </button>
          </div>
          <div class="fields create-limits">
            <label>{zh ? "单次文件数" : "Files per submission"}<input type="number" disabled={busy} required min="1" max={p.files} bind:value={files} /></label>
            <label>{zh ? "累计提交次数" : "Submissions"}<input type="number" disabled={busy} required min="1" max={p.submissions} bind:value={count} /></label>
            <label>{zh ? "累计大小（MB）" : "Total MB"}<input type="number" disabled={busy} required min="0.000001" step="0.000001" max={p.bytes / 1e6} bind:value={mb} /></label>
            <label>{zh ? "有效小时数" : "Hours"}<input type="number" disabled={busy} required min="1" max={p.hours} bind:value={hours} /></label>
          </div>
          {#if data.accountAccess}
            <small>{zh ? "新链接使用账号收件，服务器能解密收到的文件。收件会使用你的存储和传输额度。" : "Account access lets the server decrypt submitted files. Your storage and transfer limits apply."}</small>
          {:else}
          <small>{zh ? "密钥保存在这个浏览器。创建后请备份，以免换设备或清除站点数据时丢失。接收文件会使用你的存储和传输额度。" : "Back up your keys before changing browsers or clearing site data. Your storage and transfer limits apply."}</small>
          {/if}
          <div class="actions">
            <CollectionFormFields bind:value={rules} {busy}/>
            <details class="collect-rules"><summary>{zh?"本机模板":"Local templates"}</summary>
                <small>{zh?"不保存密码、密钥或开始时间。":"Excludes passwords, keys and start times."}</small>
                <button type="button" disabled={busy||!title.trim()} onclick={addTemplate}>{zh?"用当前设置保存模板":"Save current settings"}</button>
                {#each templates as t}<div class="actions">
                  <button type="button" disabled={busy} onclick={()=>useTemplate(t)}>{t.title}</button>
                  <button type="button" disabled={busy} onclick={()=>{templates=templates.filter(x=>x!==t);void storePrefs();}}>{zh?"删除模板":"Remove template"}</button>
                </div>{/each}
            </details>
            {#if requestError}<p role="alert">{requestError}</p>{/if}
            <button class="primary create-submit" disabled={busy || createFull || temporary >= p.links || !title.trim() || (requirePassword && !validCollectionPassword(password))}>{zh ? "确认创建" : "Create"}</button>
          </div>
        </form>
      {/if}
      {#if otherLinks.length}
        <button class="list-toggle" aria-expanded={linkList} onclick={() => linkList = !linkList}>
          {linkList ? (zh ? "收起随机链接" : "Hide random links") : (zh ? "显示随机链接" : "Show random links")}
          · {otherLinks.length}
        </button>
      {/if}
      {#if linkList}
        {#each otherLinks as link (link.id + "/" + keyVersion)}
          {@render addressCard(link)}
        {/each}
      {/if}
    </section>
    {/if}
    {#key owner}<CollectionDeliveries {owner} bind:this={deliveries}/>{/key}
    {#each notices as notice}<p role="status">{notice}</p>{/each}
    <div class="line inbox-heading" class:collect-sticky={selected.length>0||!!saving}>
      <h2 bind:this={received} tabindex="-1">{zh ? "收到的文件" : "Submissions"} {#if !awaitingResults}<span>{countShown}</span>{/if}</h2>
      {#if saving}
        <button onclick={() => saving?.abort()}>{reviewing?(zh?"停止验证":"Stop verifying"):(zh ? "取消传输" : "Cancel transfer")}</button>
      {:else if selected.length}
        <div class="actions">
          <button disabled={busy} onclick={() => save(selected)}>{zh ? "保存所选" : "Save selected"} ({selected.length})</button>
          {#if canZip(selected)}<button disabled={busy} onclick={()=>save(selected,true)}>{zh?"打包所选 ZIP":"ZIP selected"}</button>{/if}
          <button disabled={busy} onclick={()=>change(()=>markReceipts(selected.map(v=>v.receipt),"done"))}>{zh?"标记所选已处理":"Mark selected done"}</button>
          <button disabled={busy} onclick={() => reject(selected.map(v => v.receipt))}>{zh ? "删除所选" : "Delete selected"} ({selected.length})</button>
        </div>
      {/if}
    </div>
    {#if data.collectionEnabled && !countShown && !filtered && !awaitingResults}
      <div class="empty-inbox">
        <Icon name="inbox" size={28} />
        <div>
          <h3>{zh ? "还没有收到文件" : "No submissions yet"}</h3>
          <p>{active.some(link => link.state === "open")
            ? (zh ? "分享收件链接后，对方提交的文件会显示在这里。" : "Share an upload link. Files will appear here when submitted.")
            : (zh ? "把邮箱链接或随机链接发给对方，收到的文件会出现在这里。" : "Set up a fixed link or create a random one to start collecting files.")}</p>
        </div>
      </div>
    {/if}
    {#if countShown || filtered || hasCache || recover || cacheWarning}
    <small>{zh ? "请先检查文件清单，只保存信任的文件。不会自动下载。" : "Review each list and save only files you trust. Nothing downloads automatically."}</small>
    <div class="line cache-control">
      <label class="check"><input class="recover-download" type="checkbox" disabled={busy} bind:checked={recover}/>{zh?"缓存加密分块以便续传":"Cache encrypted blocks for resume"}</label>
      {#if hasCache||recover}<button disabled={busy} onclick={clearLocal}>{zh?"清除下载缓存":"Clear download cache"}</button>{/if}
    </div>
    {#if hasCache&&!recover}<small>{zh?"本机有未完成的下载缓存。勾选续传后重新保存对应文件。":"Unfinished downloads on this browser. Enable resume and save the matching files again."}</small>{/if}
    {#if recover}<small>{zh?"支持分段下载的文件从 1.5 MiB 起可用，ZIP 除外。中断后在同一浏览器重新勾选并保存。缓存最多可用 24 小时，可能提前失效。":"For range-enabled files from 1.5 MiB, excluding ZIP. Check again and save in this browser to resume. Cached blocks are usable for up to 24 hours and may expire earlier."}</small>{/if}
    {#if cacheWarning}<small role="alert">{zh?"无法完整读写缓存，请检查浏览器存储权限和剩余空间。":"Cache unavailable or incomplete. Check browser storage permissions and free space."}</small>{/if}
    {/if}
    {#if retrySave}
      {@const retry=retrySave}
      {@const items=retry.ids.flatMap(k=>reviewById.get(k)??[])}
      {#if items.length}<button disabled={busy} onclick={()=>save(items,retry.zip,retry.single,true)}>{zh?"重试未完成的保存":"Retry unfinished downloads"} · {items.length}</button>{/if}
    {/if}
    {#if data.entries.length || filtered || awaitingResults}
      <div class="inbox-tools">
        <div class="search-tools">
          <label>
            <span>{zh ? "在已加载的记录中搜索" : "Search loaded results"}</span>
            <input type="search" bind:value={search} placeholder={zh ? "回执或标题" : "Ref. or title"}/>
          </label>
          <button aria-expanded={filtersOpen} onclick={() => filtersOpen = !filtersOpen}>
            {zh ? "筛选与排序" : "Filters and sort"}{filteredCount ? " · " + filteredCount : ""}
          </button>
        </div>
        {#if filtered}
          <div class="line filter-feedback">
            <small>
              {#if statusLabel}{statusLabel}{/if}
              {#if !awaitingResults}
                {statusLabel ? " · " : ""}{zh ? "已加载的记录中匹配 " + visible.length + " 批" : visible.length + " matches in loaded results"}
              {/if}
            </small>
            <button disabled={busy} onclick={() => showSubmissions("")}>{zh ? "清除全部筛选" : "Clear all filters"}</button>
          </div>
        {/if}
        <div hidden={!filtersOpen}>
          <div class="fields">
            <label>{zh ? "收件地址" : "Receiving address"}
              <select class="filter-address" bind:value={filterLink} onchange={filtersChanged} disabled={busy}>
                <option value="">{zh ? "全部地址" : "All addresses"}</option>
                {#each data.links as l}
                  <option value={l.id}>{l.title} · {l.id.slice(-6)}</option>
                {/each}
              </select>
            </label>
            <label>{zh?"分组":"Group by"}<select bind:value={groupBy}>
              <option value="day">{zh?"日期":"Date"}</option><option value="link">{zh?"链接":"Link"}</option>
              <option value="sender">{zh?"提交人":"Sender"}</option></select></label>
            <label>{zh ? "显示方式" : "View"}
              <select bind:value={sort} onchange={filtersChanged} disabled={busy}>
                <option value="recent">{zh ? "最新提交" : "Newest first"}</option>
                <option value="expiry">{zh ? "最早到期" : "Expiring first"}</option>
                <option value="pending">{zh ? "本机尚未确认保存" : "Not confirmed saved here"}</option>
              </select>
            </label>
            <label>{zh?"处理状态":"Status"}
              <select bind:value={filterStatus} onchange={filtersChanged} disabled={busy}>
                <option value="">{zh?"全部状态":"All states"}</option>
                <option value="pending">{zh?"待处理":"Pending"}</option>
                <option value="soon">{zh?"一小时内到期":"Expiring within 1h"}</option>
                {#each Object.entries(marks) as [key,text]}<option value={key}>{text}</option>{/each}
              </select>
            </label>
            <label>{zh ? "提交日期（本地）" : "Submitted on (local time)"}
              <input type="date" disabled={busy} bind:value={dateFilter} onchange={filtersChanged}/>
            </label>
          </div>
          <details class="collect-rules">
            <summary>{zh?"更多筛选与导出":"More filters and export"} · {visible.length}</summary>
            <div class="fields">
              <label>{zh?"文件扩展名":"Extension"}<input placeholder="pdf" bind:value={extension}/></label>
              <label>{zh?"提交人":"Sender"}<input bind:value={senderFilter}/></label>
              <label>{zh?"每批最小体积 (MiB)":"Minimum batch MiB"}<input type="number" min="0" step="any" bind:value={minMiB}/></label>
            </div>
            <small>{zh?"扩展名和提交人仅匹配已解密的清单。导出只包含筛选出的已加载记录，不含文件名与留言。":"Sender and extension require unlocked lists. Export covers loaded matches without names or notes."}</small>
            <div class="actions">
              <button onclick={()=>{extension=senderFilter="";minMiB=undefined;}}>{zh?"重置更多筛选":"Reset extra filters"}</button>
              <button disabled={!visible.length} onclick={exportRows}>{zh?"导出收件记录 CSV":"Export receipts CSV"} · {visible.length}</button>
            </div>
          </details>
        </div>
      </div>
      {#if awaitingResults}
        {#if refreshError}
          <div class="line">
            <p role="alert">{zh ? "无法加载筛选结果。" : "Could not load results."} {refreshError}</p>
            <button class="retry-filter" disabled={busy} onclick={() => owner && sync(owner, true)}>{zh ? "重试" : "Retry"}</button>
          </div>
        {:else}
          <small role="status">{zh ? "正在加载收件记录…" : "Loading submissions…"}</small>
        {/if}
      {:else if data.next || data.entries.some(e => !reviewById.has(e.fileId))}
        <div class="actions">
          <button disabled={busy} onclick={()=>reviewPage()}>{zh ? "在本机解密已加载的清单" : "Unlock loaded lists locally"}</button>
          <button disabled={busy||moreBusy} onclick={()=>reviewPage(true)}>{zh?"搜索筛选范围内的全部收件":"Search all matching submissions"}</button>
          {#if readFailed.length}<button disabled={busy} onclick={()=>reviewPage(false,true)}>{zh?"重试失败清单":"Retry failed lists"} · {readFailed.length}</button>{/if}
          <small>{zh ? "解密清单后可搜索文件名和留言。搜索内容不会上传。" : "Unlock lists to search filenames and notes. Search terms stay on this device."}</small>
        </div>
      {/if}
      {#if !awaitingResults && !visible.length}
        <small role="status">{zh ? "没有符合条件的提交。" : "No matching submissions."}</small>
      {/if}
    {/if}
    {#each blocks as block,bi}
      <CollectionWindow count={block.length} always={ordered.length<=72}>
      {#each block as entry,ei (entry.fileId)}
      {@const link = linksById.get(entry.link)}
      {@const item = reviewById.get(entry.fileId)}
      {#if link}
        {#if !(bi||ei)||heading(ordered[bi*24+ei-1])!==heading(entry)}<h2>{heading(entry)}</h2>{/if}
        <article class="box receipt" data-file={entry.fileId}>
          <div class="line">
            <small>{zh?"回执":"Reference"} · <code>{entry.reference??"—"}</code></small>
            {#if entry.status}
              <select aria-label={(zh?"修改处理状态":"Update status")+" · "+(entry.reference || entry.fileId.slice(0,12))} disabled={busy} value={entry.status}
                onchange={e=>{const mode=e.currentTarget.value as Mark;e.currentTarget.value=entry.status!;void change(()=>markReceipts([entry],mode));}}>
                {#each Object.entries(marks) as [key,text]}<option value={key}>{text}</option>{/each}
              </select>
            {/if}
          </div>
          {#if duplicates.has(entry.fileId)}<small>{zh?"可能重复，文件名和大小相同。仅标出已在本机核对一致的内容。":"Possible duplicate. Names and sizes match. Contents may differ."}</small>{/if}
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
            <button disabled={busy} onclick={() => confirmLocal(entry)}>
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
            {#each item.manifest.sender?.answers??[] as [question,answer]}
              <small><bdi>{question}</bdi> · <bdi>{answer}</bdi></small>
            {/each}
            <details class="collect-rules"><summary>{zh?"本机备注与标签":"Local notes and tags"} {memos[entry.fileId]?.tag??""}</summary>
              <label>{zh?"标签":"Tag"}<input maxlength="40" value={memos[entry.fileId]?.tag??""} onchange={e=>storeMemo(entry.fileId,memos[entry.fileId]?.note??"",e.currentTarget.value)}/></label>
              <label>{zh?"备注":"Note"}<textarea maxlength="500" value={memos[entry.fileId]?.note??""} onchange={e=>storeMemo(entry.fileId,e.currentTarget.value,memos[entry.fileId]?.tag??"")}></textarea></label>
            </details>
            {#if entry.files>1&&!item.slices}<small>{zh?"另存单个文件也需下载整批以校验内容。":"Saving one file downloads the batch for verification."}</small>{/if}
            <ul>{#each item.manifest.files as file,i}<li class="line"><bdi>{file.name}</bdi><small>{size(file.size)}</small>
              {#if matches?.(item,i)}<small>{zh?"与其他收件中的文件内容相同":"Content matches a file in another submission"}</small>{/if}
              {#if item.slices && file.size && entry.files>1}<button disabled={busy} onclick={()=>chooseDevice(entry,i)}>{zh?"仅转交此文件":"Forward only this file"}</button>{/if}
              {#if previewType(item,i)}<button disabled={busy} onclick={()=>showFile(item,i)}>{zh?"预览":"Preview"}</button>{/if}
              {#if entry.files>1}<button title={item.slices?size(file.size):zh?"会下载整批以完成验证":"Downloads the batch for verification"} disabled={busy} onclick={()=>save([item],false,i)}>{zh?"仅保存此文件":"Save this file"}</button>{/if}
            </li>{/each}</ul>
            <label class="check"><input type="checkbox" aria-label={(zh?"选择此批":"Select submission")+" · "+(entry.reference || entry.fileId.slice(0,12))} disabled={busy} value={entry.fileId} bind:group={chosen} />{zh ? "选择此批" : "Select submission"}</label>
          {/if}
          <div class="actions">
            {#if item?.slices && entry.files>1}
              {@const state=separate[entry.fileId]}
              <details class="collect-rules">
                <summary>{zh?"逐个保存与失败重试":"Save individually and retry failures"}</summary>
                <small>{zh?"按原目录结构逐个保存。单个失败会跳过，连续失败或磁盘断开会暂停。":"Save original paths separately. Skip individual errors and stop on repeated errors or a disconnected drive."}</small>
                {#key item}
                <ConflictOptions enabled={true} disabled={busy}>
                  {#snippet children(policy)}
                {#if state}
                  <p>{zh?"已保存 ":"Saved "}{state.saved.length}/{entry.files}</p>
                  <details><summary>{zh?"核对已保存文件":"Review saved files"}</summary>
                    {#each state.saved as i}<div><bdi>{item.manifest.files[i]?.name}</bdi></div>{/each}
                  </details>
                  {#each state.failed as i}<div><bdi>{item.manifest.files[i]?.name}</bdi></div>{/each}
                  <button disabled={busy} onclick={()=>independent(item,"compare")}>{zh?"重新核对目录并补齐文件":"Recheck folder and save missing files"}</button>
                  <small>{zh?"重新读取整批数据，可能消耗流量。逐字节核对同名文件，内容不同则另存。":"Reads the entire batch again and may use data. Compares matching names byte by byte and saves differences separately."}</small>
                  <button disabled={busy} onclick={()=>independent(item,policy,true)}>{zh?"确认已保存项，重选位置并重试剩余文件":"Confirm saved files and retry remaining in a new location"}</button>
                {/if}
                <button disabled={busy} onclick={()=>independent(item,policy)}>{zh?"选择位置并逐个保存全部":"Choose location and save each file"}</button>
                  {/snippet}
                </ConflictOptions>
                {/key}
              </details>
            {/if}
            {#if item && restored[entry.fileId] && !retrySave?.ids.includes(entry.fileId)}
              {@const count=restored[entry.fileId]}
              <details class="collect-rules">
                <summary>{zh?"上次未完成":"Interrupted download"} · {count}/{entry.files}</summary>
                <p>{zh?"请核对以下文件仍在本机。若有缺失，请重新保存整批。":"Check that these files are still present. Save the full batch if any are missing."}</p>
                <ul>{#each item.manifest.files.slice(0,count) as f}<li><bdi>{f.name}</bdi> · {size(f.size)}</li>{/each}</ul>
                <button disabled={busy} onclick={()=>continueLocal(item,count)}>{zh?"确认已保存以上文件，继续剩余下载":"Confirm these files and resume"}</button>
                <button disabled={busy} onclick={()=>owner&&checkpoint(owner,entry,0)}>{zh?"忘记进度":"Forget progress"}</button>
              </details>
            {/if}
            {#if item}<button class="primary" disabled={busy} onclick={() => save([item])}>{zh ? "保存文件" : "Save files"}</button>
            {:else}<button disabled={busy} onclick={() => review(link, entry)}>{zh ? "查看清单" : "Review files"}</button>{/if}
            {#if item && canZip([item])}<button disabled={busy} onclick={()=>save([item],true)}>{zh?"下载 ZIP":"Download ZIP"}</button>{/if}
            {#if item}
              <button disabled={busy} onclick={()=>chooseDevice(entry)}>{zh?"发送到我的设备":"Send to my device"}</button>
            {/if}
            <button disabled={busy} onclick={() => reject([entry])}>{zh ? "拒收并删除" : "Reject and delete"}</button>
          </div>
          {#if item && forDevice===entry.fileId}
            {#if singleForward!==undefined}<strong>{item.manifest.files[singleForward]?.name}</strong>{/if}
            <small>{zh?"仅转交文件。超过 32 MiB 时需本机加密暂存。转交使用额外流量和存储。":"Files only. Over 32 MiB requires encrypted temporary space. Uses additional transfer and storage."}</small>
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
    </CollectionWindow>
    {/each}
    {#if data.next && !awaitingResults}
      <button disabled={busy || moreBusy} onclick={more}>{zh ? "查看更多" : "Show more"} · {data.entries.length}/{countShown}</button>
    {/if}
    <section class="collect-settings">
      <h2 bind:this={settings} tabindex="-1">{zh ? "收件设置" : "Collection settings"}</h2>
      <div class="settings-stack">
        {#if p.enabled}
          <details class="link-usage">
            <summary>{zh ? "收件额度和用量" : "Limits and usage"} · {data.tier.toUpperCase()}</summary>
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
          </details>
        {/if}
        {#if data.profile}
          {#key owner}
            <CollectionOptions {owner} profile={data.profile} links={data.links} bind:browserAlerts bind:pushAlerts {keyVersion}
              restored={() => keyVersion++} refresh={async () => { if (owner) await sync(owner,true); }} />
          {/key}
        {/if}
        {#if data.links.length}
          {#key owner}
            <CollectionBackup bind:panel={backup} {owner} links={data.links} restored={() => keyVersion++} />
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
        <details class="box collect-rules">
          <summary>{zh?"本机归档与免打扰":"Local filing and quiet hours"}</summary>
          <div class="fields">
            <label>{zh?"整批保存时按目录归档":"File batches by"}<select disabled={busy} bind:value={archive} onchange={()=>void storePrefs()}>
              <option value="">{zh?"保留原目录":"Original folders"}</option>
              <option value="date">{zh?"提交日期":"Submission date"}</option><option value="sender">{zh?"提交人":"Sender"}</option>
              <option value="link">{zh?"收集链接":"Collection link"}</option>
            </select></label>
            <label class="check"><input type="checkbox" disabled={busy} bind:checked={rename} onchange={()=>void storePrefs()}/>{zh?"提交人、日期、序号重命名":"Rename by sender, date and number"}</label>
            <label>{zh?"页面通知静音开始":"Mute page alerts from"}<input type="time" bind:value={quietFrom} onchange={()=>void storePrefs()}/></label>
            <label>{zh?"静音结束":"Until"}<input type="time" bind:value={quietTo} onchange={()=>void storePrefs()}/></label>
          </div>
          <small>{zh?"只在主动保存整批时归档。静音仅影响此页面通知，邮件和系统推送单独设置。":"Filing runs on batch save only. Quiet hours apply to this page, separate from email and push."}</small>
        </details>
      </div>
    </section>
    </div>
    {/if}
  {:else if refreshError}
    <button onclick={() => owner && sync(owner)}>{zh ? "重试" : "Retry"}</button>
  {:else}
    <p role="status">{zh ? "正在加载…" : "Loading…"}</p>
  {/if}
  <dialog bind:this={viewer} class="collect-viewer" onclose={()=>{if(gallery && busy)saving?.abort();closePreview();}}
    onkeydown={e=>{if(preview?.type.startsWith("image/")){
      if(e.key==="ArrowLeft")movePhoto(-1);
      if(e.key==="ArrowRight")movePhoto(1);
    }}}>
    {#if preview}
      <div class="line"><bdi>{preview.name}</bdi><button onclick={()=>viewer?.close()}>{zh?"关闭":"Close"}</button></div>
      {#if preview.type.startsWith("image/")}
        <div class="actions">
          {#if gallery && galleryFiles.length>1}
            <button disabled={busy} onclick={()=>movePhoto(-1)}>{zh?"上一张":"Previous"}</button>
            <span>{galleryFiles.indexOf(gallery.index)+1}/{galleryFiles.length}</span>
            <button disabled={busy} onclick={()=>movePhoto(1)}>{zh?"下一张":"Next"}</button>
          {/if}
          <button onclick={()=>zoom=!zoom}>{zoom?(zh?"适应窗口":"Fit"):(zh?"原图":"Actual size")}</button>
        </div>
        <div class="photo-scroll"><img class:actual={zoom} src={preview.url} alt={preview.name}/></div>
      {:else if preview.type.startsWith("audio/")}<audio src={preview.url} controls></audio>
      {:else if preview.type.startsWith("video/")}<video controls src={preview.url}><track kind="captions"/></video>
      {:else}
        <small>{zh?"若浏览器未显示 PDF，请关闭预览并在核实来源后保存到本机查看。":"If the PDF is blank, close the preview and save a local copy after checking the source."}</small>
        <iframe title={preview.name} sandbox="" src={preview.url}></iframe>
      {/if}
    {/if}
  </dialog>
</section>

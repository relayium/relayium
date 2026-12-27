<script lang="ts">
  import {onMount} from "svelte";
  import {lang} from "./i18n.svelte";

  let {owner,connected=$bindable()}:{owner:string;connected:boolean}=$props();
  const zh=$derived(lang()==="zh");
  let key=$state(""),available=$state(false),busy=$state(false),error=$state(false);
  let start=$state(""),stop=$state("");
  const minutes=(v:string)=>Number(v.slice(0,2))*60+Number(v.slice(3));
  const abort=new AbortController();
  async function request(method:string,endpoint?:string) {
    const r=await fetch("/api/collections/push",{method,signal:abort.signal,cache:"no-store",
      credentials:"same-origin",redirect:"error",
      headers:{"Content-Type":"application/json"},
      body:endpoint?JSON.stringify({owner,endpoint,quiet:start&&stop?{start:minutes(start),stop:minutes(stop),zone:Intl.DateTimeFormat().resolvedOptions().timeZone}:undefined}):undefined});
    if (!r.ok) throw new Error("Push unavailable");
    return r;
  }
  onMount(()=>{
    if (!("PushManager" in window) || !navigator.serviceWorker) return;
    void (async()=>{
      const info=await (await request("GET")).json();
      const reg=await navigator.serviceWorker.getRegistration("/");
      if (abort.signal.aborted||!reg?.active||!reg.pushManager) return;
      key=info.key;
      const existing=await reg.pushManager.getSubscription();
      connected=!!(info.active && existing);
      available=!!key||connected;
    })().catch(()=>{});
    return ()=>abort.abort();
  });
  async function toggle(){
    if (busy) return;
    busy=true;error=false;
    try {
      if (!connected && await Notification.requestPermission()!=="granted") throw new Error();
      const reg=await navigator.serviceWorker.getRegistration("/");
      if (!reg?.active || abort.signal.aborted) throw new Error();
      const existing=await reg.pushManager.getSubscription();
      if (connected) {
        await request("DELETE");
        connected=false;
        await existing?.unsubscribe();
      } else {
        const raw=Uint8Array.from(atob(key.replaceAll("-","+").replaceAll("_","/")+"="),ch=>ch.charCodeAt(0));
        const prior=existing?.options.applicationServerKey;
        if (existing && (!prior || prior.byteLength!==raw.length || !raw.every((b,i)=>new Uint8Array(prior)[i]===b)))
          await existing.unsubscribe();
        const sub=await reg.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:raw});
        try {await request("PUT",sub.endpoint);}
        catch (e) {await sub.unsubscribe().catch(()=>{});throw e;}
        connected=true;
      }
    } catch {error=true;}
    finally {busy=false;}
  }
</script>

{#if available}
  {#if !connected}
    <div class="fields">
      <label>{zh?"关页推送静音开始":"Mute push from"}<input type="time" disabled={busy} bind:value={start}/></label>
      <label>{zh?"静音结束":"Until"}<input type="time" disabled={busy} bind:value={stop}/></label>
    </div>
    <small>{zh?"留空则随时接收。设置后按启用时的本地时区延后并合并推送，重新订阅可修改。":"Leave blank for immediate push. Quiet hours use this time zone and combine delayed alerts. Resubscribe to change."}</small>
  {/if}
  <button onclick={toggle} disabled={busy||(!connected&&!!start!==!!stop)}>
    {connected?(zh?"关闭关页提醒":"Disable push"):(zh?"网页关闭后也提醒":"Notify after closing this page")}
  </button>
  <small>{zh?"仅本次登录有效。经浏览器推送服务发送无内容提醒，系统可能延迟送达。":"For this sign-in only. The browser push provider receives an empty notification. Delivery can be delayed."}</small>
  {#if error}<small role="alert">{zh?"请检查通知权限和推送服务。":"Check notification permission and push availability."}</small>{/if}
{/if}

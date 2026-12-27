<script lang="ts">
  import {onMount} from "svelte";
  import {lang} from "./i18n.svelte";
  import {confirmDialog} from "./confirm-dialog.svelte";
  import {isInertId,isSaved,type InboxTaskView} from "./device-inbox";
  import {fetchInboxTask,cancelInboxTask,CANCELLABLE_STATES} from "./device-send";
  let {owner}:{owner:string}=$props();
  const zh=$derived(lang()==="zh");
  type RecordID={device:string;task:string;ref:string};
  type RecordView=RecordID & {view?:InboxTaskView|null; stale?:boolean; cancelled?:boolean};
  const key=$derived("collect-deliveries:"+owner);
  let jobs=$state<RecordView[]>([]), active=$state(""), failure=$state(false);
  const labels=$derived<Record<string,string>>({
    queued:zh?"已排队":"Queued",notified:zh?"已通知":"Notified",downloading:zh?"下载中":"Downloading",
    verifying:zh?"校验中":"Verifying",attention_required:zh?"需在设备上确认":"Check device",
    failed_retryable:zh?"等待重试":"Retry pending",failed_terminal:zh?"接收失败":"Failed",
    expired:zh?"已到期":"Expired",revoked:zh?"已撤销":"Revoked"
  });
  function persist(){
    try {localStorage.setItem(key,JSON.stringify(jobs.filter(j=>!j.cancelled).map(({device,task,ref})=>({device,task,ref}))));}
    catch { /* visits without local storage keep live receipts */ }
  }
  export function track(device:string,task:InboxTaskView,ref:string) {
    jobs=[{device,task:task.ID,ref,view:task},...jobs.filter(j=>j.task!==task.ID)].slice(0,20);
    persist();
  }
  const controller=new AbortController();
  let polling=false;
  async function poll(){
    if (document.hidden || polling) return;
    polling=true;
    try {
      for (const j of jobs) {
        if (controller.signal.aborted || document.hidden) break;
        if (j.view===null || j.view?.Terminal || j.cancelled || j.task===active) continue;
        const v=await fetchInboxTask(j.device,j.task,controller.signal);
        if (v===undefined || (v && v.ID!==j.task)) j.stale=true;
        else {j.view=v;j.stale=false;}
      }
    } finally {polling=false;}
  }
  onMount(()=>{
    try {
      const rows:RecordID[]=JSON.parse(localStorage.getItem(key)??"[]");
      jobs=rows.filter(j=>isInertId(j.task)&&isInertId(j.device)&&/^[A-F0-9]{12}$/.test(j.ref))
        .slice(0,20).map(({device,task,ref})=>({device,task,ref}));
    } catch { /* ignore invalid history */ }
    void poll();
    const timer=setInterval(poll,6000);
    document.addEventListener("visibilitychange",poll);
    return ()=>{clearInterval(timer);document.removeEventListener("visibilitychange",poll);controller.abort();};
  });
  async function cancel(j:RecordView) {
    if (active || !await confirmDialog(zh?"取消等待中的转交？原收件会保留。":"Cancel queued delivery? The original submission stays available.")) return;
    if (controller.signal.aborted || !j.view || j.stale || !CANCELLABLE_STATES.has(j.view.State)) return;
    active=j.task;failure=false;
    if (await cancelInboxTask(j.device,j.task)) {j.cancelled=true;persist();}
    else {failure=true;j.stale=true;}
    active="";
    void poll();
  }
</script>

{#if jobs.length}
  <aside class="box deliveries">
    <div class="line">
      <strong>{zh?"设备转交记录":"Device deliveries"}</strong>
      <button disabled={!!active} onclick={()=>{jobs=jobs.filter(j=>!j.cancelled&&j.view!==null&&!j.view?.Terminal);persist();}}>{zh?"清理已结束记录":"Clear finished"}</button>
    </div>
    {#if failure}<small>{zh?"取消未确认，请检查目标设备。":"Cancellation unconfirmed. Check destination."}</small>{/if}
    {#each jobs as j (j.task)}
      <div class="line">
        <small>{j.ref} → …{j.device.slice(-6)}</small>
        <span>{j.cancelled?(zh?"已取消":"Cancelled"):j.stale?(zh?"等待更新":"Awaiting update"):
          j.view===null?(zh?"记录不可用":"Unavailable"):isSaved(j.view??null)?(zh?"设备已保存":"Saved on device"):
          labels[j.view?.State??""]??(zh?"待确认":"Unconfirmed")}</span>
        {#if j.view && !j.cancelled && !j.stale && CANCELLABLE_STATES.has(j.view.State)}
          <button disabled={!!active} onclick={()=>cancel(j)}>{zh?"取消转交":"Cancel delivery"}</button>
        {/if}
      </div>
    {/each}
  </aside>
{/if}

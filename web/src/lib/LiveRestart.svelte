<script lang="ts">
  import {onDestroy,onMount} from "svelte";
  import {pickedFromInput,type PickedFile} from "./drag";
  import {enableReceipt,forgetReceipt,lastReceipt,remainingFiles} from "./live-restart";
  let {zh,send}:{zh:boolean;send:(files:PickedFile[])=>void}=$props();
  let code=$state(""), receipt=$state(""), checked=$state(false), error=$state(false), busy=$state(false);
  let selected=$state.raw<PickedFile[]>([]);
  let controller=new AbortController();
  onMount(()=>{lastReceipt();});
  onDestroy(()=>{controller.abort();enableReceipt(false);});
  async function pick(e:Event){
    const input=e.currentTarget as HTMLInputElement;
    if(!input.files?.length||busy)return;
    const files=pickedFromInput(input.files);
    input.value="";
    busy=true;error=false;selected=[];
    try{selected=await remainingFiles(code,files,controller.signal);}
    catch{error=true;}
    finally{busy=false;}
  }
</script>
<details class="ui-callout">
  <summary>{zh?"重启后继续多文件传输":"Continue a batch after restart"}</summary>
  <p>{zh?"接收前开启。仅记录已校验且单独保存的文件，保留最近一批的内容摘要 24 小时。中断的文件从头传。":"Enable before receiving. Keep the latest batch digest for 24 hours for verified individual saves. A partial file starts over."}</p>
  <label><input type="checkbox" onchange={e=>enableReceipt(e.currentTarget.checked)}/>{zh?"在此连接记录接收进度":"Remember progress on this connection"}</label>
  <button onclick={()=>{receipt=lastReceipt();checked=true;}}>{zh?"查看上次进度码":"Show last receipt"}</button>
  <button onclick={()=>{forgetReceipt();receipt="";checked=false;}}>{zh?"清除":"Clear"}</button>
  {#if checked&&!receipt}<small>{zh?"没有仍有效的进度码。":"No current receipt."}</small>{/if}
  {#if receipt}<input readonly value={receipt} aria-label={zh?"接收进度码":"Receipt"} onclick={e=>e.currentTarget.select()}/>{/if}
  <p>{zh?"重新配对并核对对方，确认文件仍在后，仅向原发送方提供进度码。发送方按原顺序重选整批文件，核对后再发送。":"Pair again, verify the peer and check saved files. Share the receipt only with the original sender. Reselect the whole batch in order and review before sending."}</p>
  <input placeholder={zh?"粘贴接收方进度码":"Paste receiver receipt"} disabled={busy} bind:value={code} oninput={()=>{selected=[];error=false;}}/>
  {#if code}
    <input type="file" multiple disabled={busy} onchange={pick} aria-label={zh?"原文件":"Original files"}/>
    <input type="file" webkitdirectory disabled={busy} onchange={pick} aria-label={zh?"原文件夹":"Original folder"}/>
  {/if}
  {#if busy}<p>{zh?"正在核对文件…":"Checking files…"}</p>{/if}
  {#if error}<p role="alert">{zh?"进度码或文件不匹配，请核对顺序和内容。":"Check receipt, order and file contents."}</p>{/if}
  {#if selected.length}
    <ul>{#each selected as item}<li><bdi>{item.path??item.file.name}</bdi> · {item.file.size} B</li>{/each}</ul>
    <button onclick={()=>{send(selected);selected=[];code="";}}>{zh?"确认发送剩余文件":"Send remaining files"} ({selected.length})</button>
  {/if}
</details>

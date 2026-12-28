<script lang="ts">
  import {onDestroy,onMount} from "svelte";
  import {pickedFromInput,type PickedFile} from "./drag";
  import {enableReceipt,forgetReceipt,lastReceipt,remainingFiles} from "./live-restart";
  import {splitFile,joinParts} from "./live-parts";
  import {pickSaveTarget} from "./filesink";
  let parts=$state.raw<File[]>([]);
  let message=$state("");
  let source=$state("");
  async function split(input:HTMLInputElement){
    const file=input.files?.[0];
    if(!file||busy)return;
    input.value="";busy=true;message="";error=false;selected=[];
    try{
      const batch=await splitFile(file,controller.signal);
      selected=code.trim()?await remainingFiles(code,batch,controller.signal):batch;
      source=file.name;
    }catch{message=zh?"请核对文件大小、内容和进度码。":"Check file size, contents and receipt.";}
    finally{busy=false;}
  }
  async function join(){
    if(busy)return;
    busy=true;message="";
    try{
      const size=parts.reduce((n,f)=>n+f.size,0);
      const name="joined.bin";
      await joinParts(parts,controller.signal,async()=>{
        const target=await pickSaveTarget([{name,size}],{boundedCollection:true});
        if(target.delivery!=="localCommit"||target.bundled)throw Error("Local save required");
        return target.file(name,size);
      });
      parts=[];
      message=zh?"校验通过，已合并保存。":"Verified and saved.";
    }catch{message=zh?"未合并。请检查分段是否齐全、名称和内容是否完整，以及保存位置。":"Not joined. Check part names, contents and destination.";}
    finally{busy=false;}
  }
  let {zh,send}:{zh:boolean;send:(files:PickedFile[])=>void}=$props();
  let code=$state(""), receipt=$state(""), checked=$state(false), error=$state(false), busy=$state(false);
  let selected=$state.raw<PickedFile[]>([]);
  let controller=new AbortController();
  onMount(()=>{lastReceipt();});
  onDestroy(()=>{controller.abort();enableReceipt(false);});
  async function pick(e:Event){
    const input=e.currentTarget as HTMLInputElement;
    if(!input.files?.length||busy)return;
    source="";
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
  <details>
    <summary>{zh?"单个大文件分段续传":"Resume a large file in parts"}</summary>
    <p>{zh?"发送方选择大于 16 MiB、最多 16000 MiB 的原文件。首次留空进度码，重启后在上方粘贴再重选。每段 16 MiB，未完成段需重传。":"Select the original (over 16 MiB, up to 16000 MiB). Leave the receipt blank initially. After restart paste it above and reselect. Unfinished 16 MiB parts restart."}</p>
    <input type="file" disabled={busy} aria-label={zh?"分段发送":"Split to send"} onchange={e=>split(e.currentTarget)}/>
    <p>{zh?"接收方需使用支持本地文件保存的浏览器，开启上方记录，逐个保存到空目录，保留分段原名。收齐后选择全部分段，另存为原文件名，需额外一份文件空间。":"Use a browser with local file saving. Enable progress above and save individually into an empty folder. Keep part names unchanged. Select all parts below and save under the original name. Allow space for a second copy."}</p>
    <input type="file" multiple accept=".relaypart" disabled={busy} aria-label={zh?"全部分段":"All parts"} onchange={e=>{parts=Array.from(e.currentTarget.files??[]);message="";}}/>
    <button disabled={busy||!parts.length} onclick={join}>{zh?"校验并合并":"Verify and join"} ({parts.length})</button>
    {#if message}<p role="status">{message}</p>{/if}
  </details>
  {#if busy}<p>{zh?"正在核对文件…":"Checking files…"}</p>{/if}
  {#if error}<p role="alert">{zh?"进度码或文件不匹配，请核对顺序和内容。":"Check receipt, order and file contents."}</p>{/if}
  {#if selected.length}
    {#if source}<bdi>{source}</bdi>{:else}<ul>{#each selected as item}<li><bdi>{item.path??item.file.name}</bdi> · {item.file.size} B</li>{/each}</ul>{/if}
    <button onclick={()=>{send(selected);selected=[];code="";}}>{source?(zh?"确认发送分段":"Send parts"):(zh?"确认发送剩余文件":"Send remaining files")} ({selected.length})</button>
  {/if}
</details>

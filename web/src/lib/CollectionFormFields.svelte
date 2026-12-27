<script lang="ts">
  import {lang} from "./i18n.svelte";
  import type {CollectionForm} from "./collection";
  let {value=$bindable(),busy}:{value:CollectionForm;busy:boolean}=$props();
  const zh=$derived(lang()==="zh");
  function local(t:number){
    const date=new Date(t*1000);
    return new Date(date.getTime()-date.getTimezoneOffset()*60000).toISOString().slice(0,16);
  }
</script>
<details class="collect-rules">
  <summary>{zh?"定时收集、文件类型和提交表单":"Schedule, file types and submission form"}</summary>
  <div class="fields">
    <label>{zh?"开放时间（本地，留空立即开放）":"Open from (local, blank for now)"}
      <input disabled={busy} type="datetime-local" value={value.start?local(value.start):""} onchange={e=>value.start=e.currentTarget.value?Math.floor(Date.parse(e.currentTarget.value)/1000):undefined}/>
    </label>
    <label>{zh?"允许的扩展名（英文逗号分隔）":"Allowed extensions (comma-separated)"}
      <input disabled={busy} type="text" placeholder="pdf, jpg, png" maxlength="260" value={value.extensions?.join(", ")??""}
        onchange={e=>value.extensions=[...new Set(e.currentTarget.value.toLowerCase().split(/[,， ]+/).map(v=>v.replace(/^\./,"")).filter(Boolean))]}/>
    </label>
  </div>
  <label>{zh?"必填字段，每行一个，最多 5 项":"Required fields, one per line, up to five"}
    <textarea disabled={busy} rows="2" maxlength="165" placeholder={zh?"姓名\n学号":"Name\nStudent ID"} value={value.fields?.join("\n")??""}
      onchange={e=>value.fields=e.currentTarget.value.split("\n").map(v=>v.trim()).filter(Boolean)}></textarea>
  </label>
  <label>{zh?"提交后的感谢语":"Thank-you message"}<textarea disabled={busy} maxlength="300" rows="2" bind:value={value.thanks}></textarea></label>
  <small>{zh?"设置会展示给访客。回答随文件清单加密。扩展名由访客页面检查，接收前仍需核对内容。":"Guests see these settings. Answers are encrypted. The guest page filters extensions. Review files before opening."}</small>
</details>

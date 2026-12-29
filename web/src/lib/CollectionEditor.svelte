<script lang="ts">
  import { validCollectionPassword } from "./collection-invitation";
  import CollectionFormFields from "./CollectionFormFields.svelte";
  import {untrack} from "svelte";
  import {lang} from "./i18n.svelte";
  import {confirmDialog} from "./confirm-dialog.svelte";
  import {editLink,type Link} from "./collection";
  let {link,busy,change,close,aliasFor,aliasAvailable}:{
    aliasFor?:string; aliasAvailable:boolean;link:Link;busy:boolean;change:(action:()=>Promise<unknown>,note?:string)=>Promise<void>;close:()=>void;
  }=$props();
  // Keep the original revision while the user is editing. Refreshes may
  // update the surrounding card but must not authorize a stale overwrite.
  const initial=untrack(()=>link);
  // Consent follows the address shown when the owner checked the box.
  // A mailbox can be bound or replaced while this editor is open.
  let approved=$state<string | null>(initial.aliasEmail ?? null);
  const enabled=$derived(aliasAvailable && approved !== null && approved === (aliasFor ?? initial.aliasEmail ?? ""));
  let rules=$state(structuredClone(initial.form??{}));
  const zh=$derived(lang()==="zh");
  let title=$state(initial.title),description=$state(initial.description),password=$state("");
  let rate=$state(initial.controls?.rate??0), freeze=$state(-1), protection=$state("keep");
  function local(seconds:number) {
    const d=new Date(seconds*1000);
    return new Date(d.getTime()-d.getTimezoneOffset()*60000).toISOString().slice(0,16);
  }
  let expires=$state(initial.fixed?"":local(initial.expires));
  async function save(){
    if (protection === "change" && !validCollectionPassword(password)) return;
    const target=aliasFor, emailAlias=enabled;
    const edited=JSON.stringify(rules)!==JSON.stringify(initial.form??{});
    const revoke=emailAlias!==!!initial.aliasEmail||protection!=="keep"||freeze>0||edited||(!initial.fixed&&expires!==local(initial.expires));
    if (busy || !await confirmDialog(revoke?(zh?"访问设置将改变，进行中的提交需要重新开始。确认修改？":"Access changes restart pending uploads. Continue?"):(zh?"保存修改？正在上传的文件将继续传输。":"Save changes? Current uploads will continue.")))return;
    await change(async()=>{
      await editLink(initial,{form:edited?$state.snapshot(rules):undefined,title,description,rate,freezeMinutes:freeze<0?undefined:freeze,
        aliasFor: initial.fixed && emailAlias && !initial.aliasEmail ? target : undefined,
        emailAlias: initial.fixed && emailAlias!==!!initial.aliasEmail ? emailAlias : undefined,
        password:protection==="keep"?undefined:protection==="remove"?"":password,
        expires:initial.fixed||expires===local(initial.expires)?undefined:Math.floor(new Date(expires).getTime()/1000)});
      close();
    },zh?"已更新收件设置。":"Receiving settings updated.");
  }
</script>
<form class="edit-collection" onsubmit={e=>{e.preventDefault();void save();}}>
  <label>{zh?"标题":"Title"}<input required maxlength="80" bind:value={title}/></label>
  <label>{zh?"说明":"Description"}<textarea maxlength="500" bind:value={description}></textarea></label>
  {#if !initial.fixed}
    <label>{zh?"到期时间（本地）":"Expires (local)"}<input type="datetime-local" required bind:value={expires}/></label>
    <small>{zh?"总有效期仍受创建时和当前套餐限制。":"Total lifetime must fit both the original and current plans."}</small>
    <label>{zh?"访问密码":"Password"}
      <select bind:value={protection}>
        <option value="keep">{zh?"保持不变":"Keep current"}</option>
        <option value="change">{zh?"设置新密码":"Set new password"}</option>
        {#if initial.protected}<option value="remove">{zh?"移除密码":"Remove password"}</option>{/if}
      </select>
    </label>
    {#if protection==="change"}<label>{zh?"新密码（6 至 72 字节）":"New password (6–72 bytes)"}<input type="password" autocomplete="new-password" maxlength="72" required bind:value={password}/></label>{/if}
  {:else}
    {#if aliasAvailable}
      <label class="check"><input class="enable-alias" type="checkbox" checked={enabled}
        onchange={event => approved=event.currentTarget.checked ? aliasFor ?? initial.aliasEmail ?? "" : null}/>
        {zh ? "启用带邮箱的固定链接" : "Enable an email-based address"} <bdi>{aliasFor ?? initial.aliasEmail ?? ""}</bdi>
      </label>
      <small>{zh ? "分享邮箱链接会公开你的邮箱。关闭后，随机链接仍然可用。" : "The email link shows your email. The random link still works if you turn this off."}</small>
    {:else}
      <small>{zh ? "要使用邮箱链接，请先在上方验证邮箱。" : "Verify your email above to enable an email link."}</small>
    {/if}
    <small>{zh ? "固定地址必须使用六位 PIN。可在地址卡片中重置 PIN。" : "A six-digit PIN is required. Reset it on the address card."}</small>
  {/if}
  <div class="fields">
    <label>{zh?"每分钟新提交上限（0 为默认）":"Starts per minute (0 for default)"}<input type="number" min="0" max="30" required bind:value={rate}/></label>
    <label>{zh?"临时冻结":"Temporary freeze"}
      <select bind:value={freeze}>
        <option value={-1}>{zh?"保持不变":"Keep current"}</option>
        <option value={0}>{zh?"解除冻结":"Unfreeze"}</option>
        {#each [15,60,360,1440] as n}<option value={n}>{n} {zh?"分钟":"minutes"}</option>{/each}
      </select>
    </label>
  </div>
  <CollectionFormFields bind:value={rules} {busy}/>
  {#if link.revision!==initial.revision}<small>{zh?"设置已变化，请取消后重新编辑。":"Settings changed. Cancel and reopen."}</small>{/if}
  <div class="actions">
    <button disabled={busy||link.revision!==initial.revision||!title.trim()||(protection==="change"&&!validCollectionPassword(password))}>{zh?"保存设置":"Save settings"}</button>
    <button type="button" disabled={busy} onclick={close}>{zh?"取消":"Cancel"}</button>
  </div>
</form>

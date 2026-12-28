<script lang="ts">
  import type {Snippet} from "svelte";
  import type {ConflictPolicy} from "./filesink";
  import {formatSize} from "./format";
  import {confirmDialog} from "./confirm-dialog.svelte";
  import {lang} from "./i18n.svelte";

  let {enabled, children, disabled = false}: {
    enabled: boolean;
    disabled?: boolean;
    children: Snippet<[ConflictPolicy]>;
  } = $props();
  let mode = $state<"rename" | "compare" | "ask">("rename");
  const zh = $derived(lang() === "zh");
  function ask(path: string, old: File, size: number) {
    const date = new Date(old.lastModified).toLocaleString();
    return confirmDialog(
      (zh ? "替换同名文件？取消将保留两份。" : "Replace this file? Cancel keeps both.") +
      " " + String.fromCharCode(0x2068) + path + String.fromCharCode(0x2069) + " · " + formatSize(old.size) + " (" + date + ") → " + formatSize(size),
      zh ? "替换原文件" : "Replace original");
  }
</script>

{#if enabled}
  <label>
    {zh ? "本批同名文件" : "Name conflicts in this batch"}
    <select bind:value={mode} {disabled}>
      <option value="rename">{zh ? "自动改名，保留两份" : "Rename and keep both"}</option>
      <option value="compare">{zh ? "内容相同保留原件，不同则改名" : "Keep identical files, rename differences"}</option>
      <option value="ask">{zh ? "逐个询问是否替换" : "Ask before replacing each file"}</option>
    </select>
  </label>
  {#if mode === "compare"}
    <small>{zh ? "逐块比对本地内容，仍会传输完整文件。" : "Compares local bytes. The full file is still transferred."}</small>
  {/if}
{/if}
{@render children(!enabled ? "rename" : mode === "ask" ? ask : mode)}
<style>
  label {display:flex;flex-wrap:wrap;align-items:center;gap:.5rem;margin:.6rem 0;font-size:.88rem}
  select {max-width:100%;font:inherit;color:inherit;background:transparent;border:1px solid currentColor;border-radius:.5rem;padding:.4rem}
  option {color:CanvasText;background:Canvas}
</style>

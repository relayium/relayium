<script lang="ts">
  import { confirmDialog } from "./confirm-dialog.svelte";
  import { tick } from "svelte";
  import { changeSavedHistory, historyStorage, deviceRecords, matchRecord, type DeviceHistoryRecord } from "./device-history.svelte";
  import { lang, messages } from "./i18n.svelte";
  import type { DeviceRow } from "./device-list";
  let { account, devices, selected, onSelect }: { account: string; devices: DeviceRow[]; selected: string; onSelect: (peer: string) => void } = $props();
  let query = $state("");
  let searchLimit = $state(50);
  let focus = $state<DeviceHistoryRecord | null>(null);
  const copy = $derived(messages[lang()].deviceInboxPage);
  const rows = $derived(deviceRecords(account));
  const names = $derived(new Map(devices.map(d => [d.ID, d.Name])));
  let expanded = $state("");
  const matches = $derived(!query.trim() ? [] : rows.flatMap(row => {
    const snippet = matchRecord(row, query, names.get(row.peer) || row.device);
    return snippet === null ? [] : [{ row, snippet }];
  }));
  async function eraseHistory() {
    const current = account;
    if (!(await confirmDialog(copy.historyEraseConfirm, copy.historyErase)) || account !== current) return;
    focus = null;
    await changeSavedHistory(current, false);
  }
  async function locate(row: DeviceHistoryRecord) {
    focus = row;
    expanded = row.peer;
    onSelect(row.peer);
    await tick();
    const element = document.getElementById("sent-history-" + row.id);
    element?.focus({ preventScroll: true });
    element?.scrollIntoView({ block: "center" });
  }
</script>
<section aria-label={copy.historyTitle}>
  <label class="preference"><input type="checkbox" checked={historyStorage().enabled} disabled={historyStorage().busy}
    onchange={event => {
      if (event.currentTarget.checked) void changeSavedHistory(account, true);
      else {
        event.currentTarget.checked = historyStorage().enabled;
        void eraseHistory();
      }
    }} /> {copy.historySave}</label>
  <p>{copy.historyRetention}</p>
  {#if historyStorage().failed}
    <p role="status">{copy.historyFailed}</p>
    <button type="button" disabled={historyStorage().busy} onclick={() => void eraseHistory()}>{copy.historyErase}</button>
  {/if}
  <label>{copy.historySearch}<input type="search" bind:value={query} oninput={() => searchLimit = 50} /></label>
  {#if query.trim()}
    {#if !matches.length}<p role="status">{copy.historyEmpty}</p>{/if}
    <ul>{#each matches.slice(0,searchLimit) as hit (hit.row.id)}<li><button type="button" onclick={() => void locate(hit.row)}>{names.get(hit.row.peer) || hit.row.device} · {hit.snippet} · {new Date(hit.row.at * 1000).toLocaleString()}</button></li>{/each}</ul>
    {#if matches.length > searchLimit}
      <button type="button" onclick={() => searchLimit += 50}>
        {lang() === "zh" ? "查看更多" : "Show more"} · {searchLimit} / {matches.length}
      </button>
    {/if}
  {/if}
  {#if selected || (focus && !names.has(focus.peer))}
    {@const peer = selected || focus?.peer}
    {@const history = rows.filter(row => row.peer === peer)}
    {#if history.length}
      <h3>{copy.historyTitle} · {names.get(peer ?? "") || focus?.device}</h3>
      {#each (expanded === peer ? history : history.slice(0, 5)) as row (row.id)}
        <article tabindex="-1" id={"sent-history-" + row.id} class:located={focus?.id === row.id}>
          <time>{new Date(row.at * 1000).toLocaleString()}</time>
          {#each row.fields as field}<p>{field}</p>{/each}
        </article>
      {/each}
      {#if history.length > 5}
        <button type="button" class="btn btn-ghost" aria-expanded={expanded === peer}
          onclick={() => expanded = expanded === peer ? "" : peer ?? ""}>
          {expanded === peer ? copy.collapse : copy.showAll(history.length)}
        </button>
      {/if}
    {/if}
  {/if}
</section>
<style>
  label { display: grid; gap: .35rem; }
  .preference { display: flex; align-items: center; }
  input { font: inherit; padding: .5rem; }
  article { padding: .65rem; }
  article p { white-space: pre-wrap; overflow-wrap: anywhere; }
  .located { outline: 2px solid currentColor; }
</style>

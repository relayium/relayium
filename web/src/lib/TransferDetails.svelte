<script lang="ts">
  import {untrack} from "svelte";
  import {formatSize} from "./format";
  import type {Xfer} from "./transfer-model";
  import {TransferSamples} from "./transfer-samples";

  type Progress = Pick<Xfer, "sent" | "total" | "status" | "done" | "unreadable"> &
    Partial<Pick<Xfer, "files" | "index">>;
  let {transfer, route = "", zh, showRates = true}: {transfer:Progress; route?:string; zh:boolean; showRates?:boolean} = $props();
  const file = $derived(transfer.files?.[transfer.index ?? 0]);
  // Reading a freshly spread transfer object in the clock effect would
  // reset the timer on every progress event, starving fast transfers.
  const done = $derived(transfer.done);
  const active = $derived(transfer.status === "sending" || transfer.status === "receiving");
  let sampler: TransferSamples | undefined;
  let stats = $state.raw<ReturnType<TransferSamples["sample"]>>();
  let expanded = $state(false);
  let retries = $state(0);
  let previous = "";
  let lastRoute = $state("");
  const points = $derived(stats?.rates.map((value,i) =>
    (i*5) + "," + (49 - 47*value / Math.max(1,stats!.peak))).join(" "));
  const speed = (rate:number) => formatSize(Math.round(rate)) + "/s";

  function tick() {
    stats = sampler?.sample(performance.now(), transfer.sent);
  }
  $effect(() => {
    if (route) lastRoute = route;
    const status = transfer.status;
    if (status === "resuming" && previous !== status) retries++;
    previous = status;
  });
  $effect(() => {
    if (!sampler && active) sampler = new TransferSamples(performance.now());
    if (!sampler) return;
    if (done) { untrack(tick); return; }
    const timer = setInterval(tick,500);
    return () => clearInterval(timer);
  });
</script>

{#if transfer.unreadable}
  <p role="alert">{zh ? "源文件不可读或路径无效，请检查名称、磁盘和权限后重新选择。" : "Check file names, drive and read permissions, then reselect the files."}</p>
{:else if !transfer.done && (transfer.status === "finishing" || (transfer.status === "receiving" && transfer.total > 0 && transfer.sent === transfer.total))}
  <p role="status">{zh ? "数据已传完，正在等待校验和保存确认…" : "Data transferred. Waiting for verification and save confirmation…"}</p>
{/if}
<details bind:open={expanded}>
  <summary>{zh ? "传输详情" : "Transfer details"}</summary>
  {#if expanded}
  {#if file}<div><bdi>{file.path || file.name}</bdi> · {formatSize(file.size)}</div>{/if}
  <div>{formatSize(transfer.sent)} / {formatSize(transfer.total)}
    {#if lastRoute} · {lastRoute}{/if} {#if transfer.files} · {zh ? "重连" : "Reconnects"} {retries}{/if}</div>
  {#if stats && showRates && transfer.status !== "resuming"}
    {@const latest = stats.rates.at(-1) ?? 0}
    {#if !transfer.done && latest > 0 && transfer.total > transfer.sent}
      <div>{speed(latest)} · ~{Math.ceil((transfer.total-transfer.sent)/latest)}s</div>
    {/if}
    <div>{zh ? "平均" : "Average"} {speed(stats.average)} · {zh ? "峰值" : "Peak"} {speed(stats.peak)} · {(stats.elapsed/1000).toFixed(1)}s</div>
    {#if stats.rates.length > 1}
      <svg role="img" aria-label={zh ? "最近 60 次速度采样" : "Last 60 speed samples"} viewBox="0 0 300 50" preserveAspectRatio="none">
        <polyline {points} fill="none" stroke="currentColor" stroke-width="2" vector-effect="non-scaling-stroke"/>
      </svg>
    {/if}
  {/if}
  {/if}
</details>
<style>
  details,p {font-size:.85rem;margin-top:.6rem;overflow-wrap:anywhere;line-height:1.65}
  summary {cursor:pointer}
  svg {display:block;width:100%;height:4rem;background:color-mix(in srgb,currentColor 5%,transparent);border-radius:.4rem}
</style>

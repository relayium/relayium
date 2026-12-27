<script lang="ts">
  import {onMount,type Snippet} from "svelte";
  let {children,count,always=false}:{children:Snippet;count:number;always?:boolean}=$props();
  let el:HTMLDivElement;
  let shown=$state(false),height=$state(0);
  onMount(()=>{
    if(typeof IntersectionObserver==="undefined"){shown=true;return;}
    const observe=new IntersectionObserver(([entry])=>{
      if(!entry.isIntersecting && el.contains(document.activeElement))return;
      if(!entry.isIntersecting && shown)height=el.getBoundingClientRect().height;
      shown=entry.isIntersecting;
    },{rootMargin:"900px 0px"});
    observe.observe(el);
    return ()=>observe.disconnect();
  });
</script>
<div bind:this={el} class="receipt-block" style:min-height={always||shown?undefined:(height||count*210)+"px"}>
  {#if always||shown}{@render children()}{/if}
</div>

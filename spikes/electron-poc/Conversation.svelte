<script lang="ts">
  import {onMount,tick} from 'svelte'
  import MarkdownIt from 'markdown-it'
  import {Virtualizer,observeElementRect,observeElementOffset,elementScroll,type VirtualItem} from '@tanstack/virtual-core'
  import {benchmark} from './benchmark'
  let {id,title,back}:{id:number,title:string,back:()=>void}=$props()
  let pane:HTMLElement, measure:HTMLDivElement
  let items=$state.raw<VirtualItem[]>([])
  let height=$state(0), first=$state(0), fps=$state('—'), error=$state(false)
  let rows=$state.raw<{role:string,text:string}[]>([])
  const md=new MarkdownIt({html:false}).disable('image')
  md.renderer.rules.link_open=()=>'<span class="link">'
  md.renderer.rules.link_close=()=>'</span>'
  const html:string[]=[]
  function highlight(node:HTMLElement){
    if(node.querySelector('pre code[class]')){
      const handle=requestIdleCallback(()=>import('./highlight').then(m=>m.paint(node)).catch(console.warn))
      return {destroy:()=>cancelIdleCallback(handle)}
    }
  }
  onMount(()=>{
    let disposed=false, stop:()=>void=()=>{}, raf=0
    async function open(){
      const start=performance.now()
      const data:{role:string,text:string}[]=JSON.parse(await window.reader.history(id))
      if(disposed) return
      rows=data
      const sizes:number[]=[]
      // Same fixed width and typography as the live column, including speaker labels.
      for(let i=0;i<data.length;i++){
        const row=data[i]
        html.push('<header>'+(row.role==='user'?'You':'Assistant')+'</header>'+md.render(row.text))
        const node=document.createElement('article')
        node.innerHTML=html[i]
        measure.append(node)
        if(i%80===79 || i===data.length-1){
          for(const el of measure.children) sizes.push(el.getBoundingClientRect().height)
          measure.replaceChildren()
        }
      }
      const v=new Virtualizer<HTMLElement,HTMLElement>({
        count:data.length,getScrollElement:()=>pane,estimateSize:i=>sizes[i],
        observeElementOffset,observeElementRect,scrollToFn:elementScroll,overscan:5,
        onChange:instance=>items=instance.getVirtualItems()
      })
      height=v.getTotalSize()
      await tick()
      if(disposed) return
      pane.focus()
      stop=v._didMount()
      v._willUpdate()
      pane.scrollTop=pane.scrollHeight
      items=v.getVirtualItems()
      await tick()
      const frame=()=>new Promise<number>(resolve=>requestAnimationFrame(resolve))
      await frame()
      await frame()
      if(disposed) return
      first=Math.round(performance.now()-start)
      window.reader.painted()
      let since=performance.now(),frames=0
      function sample(now:number){
        frames++
        if(now-since>=500){
          fps=Math.round(frames*1000/(now-since)).toString()
          since=now
          frames=0
        }
        raf=requestAnimationFrame(sample)
      }
      raf=requestAnimationFrame(sample)
      if(new URLSearchParams(location.search).get('bench')==='true') await benchmark(pane,first,frame)
    }
    open().catch(e=>{error=true;console.error(e)})
    return ()=>{disposed=true;stop();cancelAnimationFrame(raf)}
  })
</script>
<div class="bar">
  <button onclick={back}>← Board</button><b>{title}</b>
  <aside>{fps} fps · {items.length} mounted / {rows.length} · {first} ms</aside>
</div>
<main bind:this={pane} tabindex="-1">
  {#if error}<p>Could not open snapshot. Run pnpm export and reopen the card.</p>
  {:else if !first}<p>Opening conversation…</p>{/if}
  <section style:height="{height}px">
    {#each items as item (item.index)}
      <article use:highlight class:user={rows[item.index].role==='user'} style:top="{item.start}px">{@html html[item.index]}</article>
    {/each}
  </section>
</main>
<div class="measure" bind:this={measure}></div>

<style>
  .bar{display:flex;gap:18px;align-items:center;height:54px;padding:0 28px;background:#1c2028}
  button{color:#aadacb;background:none;border:none;cursor:pointer;font:inherit}
  aside{margin-left:auto;color:#aadacb;font:13px monospace}
  main{position:fixed;inset:107px 0 0;overflow:auto;overflow-anchor:none;outline:none}
  main>p{position:absolute;left:40%}
  section,.measure{width:800px;margin:auto;position:relative;font:16px/1.55 system-ui}
  .measure{position:fixed;visibility:hidden;top:0}
  :is(section,.measure) :global(article){display:flow-root;box-sizing:border-box;width:100%;padding:20px;overflow-wrap:anywhere;border-bottom:1px solid #ffffff12}
  section article{position:absolute}
  .user{background:#202c40;border-radius:14px}
  :is(section,.measure) :global(header){font-size:12px;letter-spacing:1px;text-transform:uppercase;color:#80dcc1;font-weight:650}
  .user :global(header),section :global(.link){color:#92bfff}
  :is(section,.measure) :global(:is(pre,code)){background:#0d1117;border-radius:5px;font:14px/1.5 monospace}
  :is(section,.measure) :global(pre){padding:14px;overflow:auto}
  :is(section,.measure) :global(table){display:block;overflow:auto;border-collapse:collapse}
  :is(section,.measure) :global(:is(td,th)){padding:6px;border:1px solid #424950}
</style>

<script lang="ts">
  import Conversation from './Conversation.svelte'
  const tasks=['Standalone chat','Plan Linux Porting Workflow and Parity Strategy']
  const stages=['Backlog','In progress','Review','Done']
  let selected=$state(new URLSearchParams(location.search).get('bench')==='true'?0:-1)
  let board:HTMLElement
  function back(){
    const card=board.querySelectorAll('button')[selected]
    selected=-1
    requestAnimationFrame(()=>card?.focus())
  }
</script>

<svelte:window onkeydown={e=>{if(e.key==='Escape' && selected>=0) back()}}/>
<nav><strong>Playhouse</strong><span>Workspace</span><small>LOCAL SNAPSHOT</small></nav>
<div bind:this={board} hidden={selected>=0}>
  <h1>Task board</h1>
  <p>2 conversations · Read only</p>
  <div class="columns">
    {#each stages as stage,i}
      <section>
        <h3><i style:background={['#98a2b4','#69baff','#dcaf65','#66d6aa'][i]}></i>{stage}
          <span>{tasks[i-1]?1:0}</span>
        </h3>
        {#if tasks[i-1]}
          <button onclick={()=>selected=i-1}>
            <small>{i===1?'CHAT':'PLAYHOUSE'}</small>
            <b>{tasks[i-1]}</b>
            <footer>Open conversation <span>→</span></footer>
          </button>
        {:else}
          <p>No tasks</p>
        {/if}
      </section>
    {/each}
  </div>
</div>
{#if selected>=0}
  {#key selected}
    <Conversation id={selected} title={tasks[selected]} {back}/>
  {/key}
{/if}

<style>
  :global(body){margin:0;background:#13151b;color:#e4e8f1;font:14px/1.5 system-ui}
  nav,h3,footer{display:flex;align-items:center;gap:10px}
  nav{height:52px;padding:0 28px;border-bottom:1px solid #ffffff14;background:#191c24}
  strong{font-size:17px;margin-right:16px}
  nav small,footer span{margin-left:auto}
  small{font:11px monospace;letter-spacing:1px;color:#80dcc1}
  h1{margin:32px 28px 0;font-size:25px}
  p,span,footer{color:#9da8bd}
  p{margin:4px 28px 24px}
  .columns{display:grid;grid-template-columns:repeat(4,1fr);gap:14px;margin:0 28px}
  section{background:#191c24;border-radius:12px;padding:12px;min-height:calc(100vh - 230px)}
  section p{text-align:center;margin:36px 0}
  h3{margin:4px 5px 16px;font-size:14px}
  i{width:9px;height:9px;border-radius:50%}
  button{width:100%;text-align:left;color:inherit;font:inherit;background:#242934;padding:16px;border:1px solid #353d4e;border-radius:10px;cursor:pointer}
  button:hover{border-color:#80dcc1;background:#293340}
  b{display:block;margin:10px 0 22px;font-size:16px}
  footer{font-size:12px}
</style>

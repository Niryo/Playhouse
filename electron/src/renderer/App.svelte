<script lang="ts">
  import icon from './icon.png'
  import { QueryClient, createQuery } from '@tanstack/svelte-query'
  import { onMount } from 'svelte'

  const client = new QueryClient()
  const queryKey = ['tasks']
  const board = createQuery(() => ({
    queryKey,
    queryFn: () => window.playhouse.tasks(),
    refetchInterval: 15000,
    retry: 1
  }), () => client)
  // The saved appearance (settings set-appearance) picks light-dark() colors on the root, as the
  // native app's theme does. A focus or visibility change refetches it, like the board.
  const settings = createQuery(() => ({
    queryKey: ['settings'],
    queryFn: () => window.playhouse.settings(),
    refetchInterval: 15000,
    retry: 1
  }), () => client)
  $effect(() => {
    const appearance = settings.data?.appearance
    if (appearance) document.documentElement.style.colorScheme = appearance
  })
  let selected = $state('')
  onMount(() => {
    client.mount()
    const unsubscribe = window.playhouse.onChange(() => {
      void client.invalidateQueries({ queryKey })
      void client.invalidateQueries({ queryKey: ['settings'] })
    })
    return () => { unsubscribe(); client.unmount() }
  })
  let dialog: HTMLDialogElement
  let title = $state('')
  let prompt = $state('')
  let saving = $state(false)
  let failure = $state('')
  function open(id = '', name = '', text = '') {
    selected = id
    title = name
    prompt = text
    failure = ''
    dialog.showModal()
  }
  async function save(event: SubmitEvent) {
    event.preventDefault()
    if (selected || saving) return
    saving = true
    try {
      await window.playhouse.create(title, prompt)
      dialog.close()
      void client.invalidateQueries({ queryKey })
    } catch {
      failure = 'Could not confirm the save. Check the board before retrying.'
    } finally { saving = false }
  }
  const columns = [['Blocked', 'Backlog'], ['Waiting Response', 'In Progress'], ['Review', 'Done']]
</script>

<header>
  <img src={icon} alt="" width="42" height="42">
  <div><strong data-testid="board-title">Playhouse</strong><small>Let the show begin.</small></div>
  <span role="status">{board.isError ? 'Reconnecting…' : board.isPending ? 'Connecting…' : ''}</span>
  <button data-testid="new-task-button" onclick={() => open()}>+ New Task</button>
</header>
<main data-testid="board-columns-scroll-view">
  {#each columns as column}
    <div>
      {#each column as status}
        {@const tasks = board.data?.filter(task => task.status === status) ?? []}
        {#if tasks.length || status !== 'Done'}
          <section data-testid={'column-' + status.toLowerCase().replaceAll(' ', '-')}>
            <h2><i></i>{status}<span>{tasks.length}</span></h2>
            {#each tasks as task (task.id)}
              <button data-testid={'task-card-' + task.id} aria-pressed={selected === task.id} onclick={() => open(task.id, task.title, task.savedPrompt)}>
                <span data-testid={'task-title-' + task.id}>{task.title}</span>
              </button>
            {/each}
          </section>
        {/if}
      {/each}
    </div>
  {/each}
</main>
<dialog bind:this={dialog} oncancel={e => { if (saving) e.preventDefault() }}>
  <form onsubmit={save}>
    <input aria-label="Title" placeholder="Task title" required readonly={!!selected} bind:value={title}>
    <textarea id="message-composer" aria-label="Prompt" placeholder="Describe the task" required readonly={!!selected} bind:value={prompt}></textarea>
    {#if failure}<p role="alert">{failure}</p>{/if}
    <button type="button" disabled={saving} onclick={() => dialog.close()}>Close</button>
    {#if !selected}<button disabled={saving}>Save to Backlog</button>{/if}
  </form>
</dialog>
<style>
  :global(:root) { color-scheme:light dark }
  :global(body) { margin:0; background:light-dark(#fafafa,#1e1e1e); color:light-dark(#222,#eee); font:13px system-ui }
  header { display:flex; align-items:center; gap:10px; padding:20px 28px; border-bottom:1px solid #8883 }
  strong { font-size:18px }
  small { display:block; opacity:.7; margin-top:3px }
  header span, h2 span { margin-left:auto; opacity:.7 }
  main { display:grid; grid-template-columns:repeat(3,minmax(0,1fr)); max-width:870px; margin:auto; padding:20px; gap:14px }
  section, dialog { background:light-dark(#f1f1f3,#242426); border:1px solid #8883; border-radius:14px; padding:12px; margin-bottom:12px }
  dialog { width:min(480px,80vw); margin:auto; padding:20px }
  dialog::backdrop { background:#0006 }
  input,textarea { box-sizing:border-box; width:100%; padding:12px; font:inherit; margin-bottom:10px; border:1px solid #8885; border-radius:8px }
  textarea { min-height:160px }
  h2 { display:flex; align-items:center; gap:6px; text-transform:uppercase; letter-spacing:.07em; font-size:11px; margin:0 3px 12px }
  h2 span { background:#8883; border-radius:30px; padding:2px 6px }
  i { width:7px; height:7px; border-radius:50%; background:#888 }
  main>div:first-child section:first-child i { background:#ed5353 }
  main>div:nth-child(2) i { background:#ed9735 }
  main>div:nth-child(2) section:first-child i { background:#ae77d3 }
  button { cursor:pointer; border:none; background:#007aca; color:white; font:600 13px system-ui; padding:8px 16px; border-radius:6px }
  section button { display:block; width:100%; text-align:left; color:inherit; background:light-dark(white,#1e1e1e); border-radius:10px; padding:14px; margin-top:9px; overflow-wrap:anywhere }
  button:hover { filter:brightness(1.12) }
  button[aria-pressed=true] { outline:2px solid #3688ee }
</style>

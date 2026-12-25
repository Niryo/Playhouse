<!--
  The board window: the title bar over the board, which stays mounted and live, and whatever
  covers it (a task conversation or the Settings page). See shell/navigation.svelte.ts.
-->
<script lang="ts">
  import { QueryClient, createQuery } from '@tanstack/svelte-query'
  import { onMount } from 'svelte'
  import type { Outcome, Task } from '../api'
  import { applyTheme, currentPlatform } from './design/theme'
  import Board from './shell/Board.svelte'
  import { Navigation } from './shell/navigation.svelte'
  import SettingsPage from './shell/SettingsPage.svelte'
  import TaskView from './shell/TaskView.svelte'
  import TitleBar from './shell/TitleBar.svelte'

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
    if (appearance) applyTheme(appearance)
  })

  const nav = new Navigation()
  const linux = currentPlatform() === 'linux'
  let title = $state('')
  let debug = $state(false)
  onMount(() => {
    client.mount()
    void window.playhouse.windowInfo().then(info => { title = info.title; debug = info.debug })
    const unsubscribe = window.playhouse.onChange(() => {
      void client.invalidateQueries({ queryKey })
      void client.invalidateQueries({ queryKey: ['settings'] })
    })
    const commands = window.playhouse.onCommand(name => { if (name === 'settings') nav.openPage('settings') })
    return () => { unsubscribe(); commands(); client.unmount() }
  })
  const refresh = () => void client.invalidateQueries({ queryKey })

  // New Task creates the pending task, then opens it; the board never shows its card on the way.
  // A failure (the store couldn't save it) comes back for the board's "Couldn't save changes" alert.
  let creating = $state(false)
  let created: Task | undefined = $state()
  async function newTask(): Promise<Outcome<Task> | undefined> {
    if (creating) return undefined
    creating = true
    try {
      const result = await window.playhouse.newTask()
      if (result.ok) {
        created = result.value
        nav.openTask(result.value.id, true)
        refresh()
      }
      return result
    } finally { creating = false }
  }

  const connection = $derived(board.isError ? 'Reconnecting…' : board.isPending ? 'Connecting…' : '')
  const openTask = $derived(nav.route.kind === 'task' ? nav.route : undefined)
  const task = $derived(openTask && (board.data?.find(item => item.id === openTask.id) ??
    (created?.id === openTask.id ? created : undefined)))
</script>

<div class="window">
  <TitleBar {title} {linux} {debug} openSettings={() => nav.openPage('settings')} />
  <div class="content">
    <div class="layer" class:covered={nav.boardCovered} inert={nav.boardCovered} aria-hidden={nav.boardCovered}>
      <Board {nav} tasks={board.data} {connection} {creating} {newTask} {refresh} />
    </div>
    {#if openTask}
      {#key openTask.id}
        <div class="layer" inert={nav.page !== null}>
          <TaskView {nav} {task} isNew={openTask.isNew} active={nav.page === null} {refresh} />
        </div>
      {/key}
    {/if}
    {#if nav.page === 'settings'}<SettingsPage close={() => void nav.closePage()} />{/if}
  </div>
</div>

<style>
  :global(html), :global(body) { height: 100%; }
  :global(body) {
    margin: 0; overflow: hidden; background: var(--ph-color-window); color: var(--ph-color-primary);
    font: 13px var(--ph-font-system);
  }
  .window { display: flex; flex-direction: column; height: 100vh; }
  .content { position: relative; flex: 1 1 auto; min-height: 0; }
  .layer { position: absolute; inset: 0; }
  /* The covered board keeps its layout and scroll positions; it just isn't drawn or reachable. */
  .covered { visibility: hidden; }
</style>

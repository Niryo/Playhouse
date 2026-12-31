<!--
  The board window: the title bar over the board, which stays mounted and live, and whatever
  covers it (a task conversation or, on Linux, the Settings page). See shell/navigation.svelte.ts.
-->
<script lang="ts">
  import { QueryClient, createQuery } from '@tanstack/svelte-query'
  import { onMount } from 'svelte'
  import type { Outcome, Task } from '../api'
  import { applyTheme, currentPlatform } from './design/theme'
  import { agentUsage } from './shell/agents/usage.svelte'
  import { boardReader } from './boardReader'
  import Board from './shell/Board.svelte'
  import { Navigation } from './shell/navigation.svelte'
  import SettingsPage from './shell/SettingsPage.svelte'
  import TaskView from './shell/TaskView.svelte'
  import TitleBar from './shell/TitleBar.svelte'
  import UpdateStatusBar from './shell/updates/UpdateStatusBar.svelte'
  import TokenStatsHost from './shell/usage/TokenStatsHost.svelte'
  import PluginAlertHost from './plugins/PluginAlertHost.svelte'
  import PluginEditorHost from './plugins/authoring/PluginEditorHost.svelte'
  import PluginModeBanner from './plugins/PluginModeBanner.svelte'
  import SuggestionsFolderPrompt from './shell/SuggestionsFolderPrompt.svelte'
  import { needsSuggestionsFolder, requestSuggestionsFolder } from './shell/suggestionsFolder.svelte'
  import { pluginRegistry } from './plugins/registry.svelte'

  const client = new QueryClient()
  const queryKey = ['tasks']
  const readBoard = boardReader()
  const board = createQuery(() => ({
    queryKey,
    queryFn: readBoard,
    structuralSharing: false,
    refetchInterval: 15000,
    retry: 1
  }), () => client)
  // The Backlog's epics and the board's labels, refetched with the tasks.
  const epics = createQuery(() => ({ queryKey: ['epics'], queryFn: () => window.playhouse.epics(), refetchInterval: 15000, retry: 1 }), () => client)
  const labels = createQuery(() => ({ queryKey: ['labels'], queryFn: () => window.playhouse.labels(), refetchInterval: 15000, retry: 1 }), () => client)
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

  // The board waits for the usage its sidebar's Agents info section shows, 1.5 seconds at the most,
  // so the agents' blocks come with its first frame (BoardSidebarLaunch).
  let sidebarReady = $state(false)
  void agentUsage.prepared().then(() => { sidebarReady = true })
  const nav = new Navigation()
  const linux = currentPlatform() === 'linux'
  let title = $state('')
  let debug = $state(false)
  // Acknowledge an upgrade only after the deferred board has rendered. A launch with no Suggestions
  // from folder then asks for it, once (SuggestionsFolderPromptModifier's hasPromptedAtLaunch).
  $effect(() => {
    if (sidebarReady) void window.playhouse.windowInfo(true).then(async info => {
      title = info.title
      debug = info.debug
      if (info.asksForFolder && await needsSuggestionsFolder([])) requestSuggestionsFolder()
    })
  })
  // The board and what opens over it take the main window's tint (tokens.css), as the native scene sets it.
  onMount(() => {
    const syncFocus = (active: boolean) => document.documentElement.toggleAttribute('data-inactive', !active)
    syncFocus(document.hasFocus())
    return window.playhouse.onBoardFocus(syncFocus)
  })
  onMount(() => {
    client.mount()
    const unsubscribe = window.playhouse.onChange(() => void client.invalidateQueries())
    return () => { unsubscribe(); client.unmount() }
  })
  const refresh = () => void client.invalidateQueries()

  // New Task creates the pending task, then opens it; the board never shows its card on the way.
  // A failure (the store couldn't save it) comes back for the board's "Couldn't save changes" alert.
  let creating = $state(false)
  let created: Task | undefined = $state()
  async function newTask(scheduleHint?: 'recurring'): Promise<Outcome<Task> | undefined> {
    if (creating) return undefined
    creating = true
    try {
      const result = await window.playhouse.newTask()
      if (result.ok) {
        created = result.value
        nav.openTask(result.value.id, true, scheduleHint)
        refresh()
      }
      return result
    } finally { creating = false }
  }

  const connection = $derived(board.isError ? 'Reconnecting…' : board.isPending ? 'Connecting…' : '')
  const openTask = $derived(nav.route.kind === 'task' ? nav.route : undefined)
  // A task off the board (a recurring schedule's template) is read on its own, afresh at every open
  // (gcTime 0 drops it once closed), so its composer never starts from a prompt cached earlier.
  const listed = $derived(openTask && board.data?.find(item => item.id === openTask.id))
  const single = createQuery(() => ({
    queryKey: ['task', openTask?.id], queryFn: () => window.playhouse.task(openTask!.id),
    enabled: openTask != null && board.data != null && listed == null, retry: 1, gcTime: 0
  }), () => client)
  const task = $derived(openTask && (listed ?? (single.data?.id === openTask.id ? single.data : undefined) ??
    // The task New Task just created, until the board lists it; reopened later, it is read again.
    (openTask.isNew && created?.id === openTask.id ? created : undefined)))
  // The conversation opens once its task is read, so its composer starts from the saved prompt; a
  // task that is gone opens empty, as before.
  const taskReady = $derived(task != null || single.isFetched || board.isError)
</script>

<div class="window">
  <TitleBar {title} {linux} {debug} openSettings={() => nav.openPage('settings')} />
  <!-- Add Plugin mode's bar spans the window above the board, an open task or a plugin editor. -->
  {#if pluginRegistry.addMode}<PluginModeBanner />{/if}
  {#if linux}<UpdateStatusBar />{/if}
  <div class="content">
    <div class="layer" class:covered={nav.boardCovered} inert={nav.boardCovered} aria-hidden={nav.boardCovered}>
      {#if sidebarReady}
        <Board {nav} tasks={board.data} epics={epics.data} labels={labels.data} {connection} {creating} {newTask} {refresh} />
      {/if}
    </div>
    {#if openTask && taskReady}
      {#key openTask.id}
        <div class="layer" inert={nav.page !== null}>
          <TaskView {nav} {task} isNew={openTask.isNew} scheduleHint={openTask.scheduleHint} active={nav.page === null} {refresh} />
        </div>
      {/key}
    {/if}
    <PluginEditorHost {nav} />
    {#if nav.page === 'settings'}<SettingsPage close={() => void nav.closePage()} {refresh} />{/if}
    <TokenStatsHost />
    <PluginAlertHost />
    <SuggestionsFolderPrompt />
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

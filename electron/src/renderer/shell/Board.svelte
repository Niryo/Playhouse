<!--
  The board's chrome (KanbanBoardView): the header with the theater logo, the title and the
  Done archive and New Task buttons over a hairline; the fixed 216-point Kanban sidebar with the
  Chat and Scheduled Tasks entries; and the columns, which start 22 points below the header,
  center across a board wider than they are and start 30 points past the sidebar's rule in a
  narrower one, scrolling on both axes while the sidebar stays put. The standalone chat overlays
  the board beside the sidebar and the Done archive slides in from the trailing edge. Kept
  mounted behind a conversation; `covered` turns its shortcuts off.
-->
<script lang="ts">
  import type { Outcome, Task } from '../../api'
  import ScrollKnob from '../atoms/containers/ScrollKnob.svelte'
  import { assets } from '../design/assets'
  import PHIcon from '../design/PHIcon.svelte'
  import Alert, { type AlertModel } from './Alert.svelte'
  import BoardSearch from './board/BoardSearch.svelte'
  import DoneDrawer from './board/DoneDrawer.svelte'
  import KanbanColumn from './board/KanbanColumn.svelte'
  import { manualDoneSources, manualReviewSources, type Status } from './board/model'
  import RenameSheet from './board/RenameSheet.svelte'
  import ChatPanel from './ChatPanel.svelte'
  import DoneArchive from './DoneArchive.svelte'
  import type { Navigation } from './navigation.svelte'
  import { AppShortcut, hint, useAppShortcut } from './shortcuts'

  let { nav, tasks, connection, creating, newTask, refresh }: {
    nav: Navigation; tasks: Task[] | undefined; connection: string; creating: boolean
    /** New Task, from the header, Command-N or the Backlog's Add button; a failure comes back to show. */
    newTask: () => Promise<Outcome<Task> | undefined>
    refresh: () => void
  } = $props()

  const shown = () => !nav.boardCovered
  useAppShortcut(AppShortcut.newTask, () => shown() && !creating, () => void create())
  useAppShortcut(AppShortcut.chat, shown, () => { nav.chatShown = !nav.chatShown })
  useAppShortcut(AppShortcut.doneArchive, shown, () => { nav.archiveShown = !nav.archiveShown })
  useAppShortcut(AppShortcut.search, shown, () => { searchShown = true; searchFocus += 1 })

  // What the board is doing to its cards: a card being dragged, cards whose delete is under way
  // (gone at once, back if it fails), the card being renamed and the alert on screen.
  let dragged: Task | undefined = $state()
  let deleting = $state(new Set<string>())
  let renaming: Task | undefined = $state()
  let alert: AlertModel | undefined = $state()
  let searchShown = $state(false)
  let searchText = $state('')
  let searchFocus = $state(0)

  const visible = $derived((tasks ?? []).filter(task => !deleting.has(task.id)))
  const query = $derived(searchText.trim().toLocaleLowerCase())
  const matches = (task: Task) => !query || task.title.toLocaleLowerCase().includes(query)
  const tasksIn = (status: Status) => visible.filter(task => task.status === status && matches(task))
  const has = (status: Status) => visible.some(task => task.status === status)

  /** KanbanColumns: Blocked stacks above Backlog and Waiting Response above In Progress, each only while it has tasks. */
  const stacks = $derived.by(() => {
    const pair = (top: Status, bottom: Status) => has(top) ? [{ status: top, height: 220 }, { status: bottom, height: 220 }] : [{ status: bottom, height: 480 }]
    return [pair('Blocked', 'Backlog'), pair('Waiting Response', 'In Progress'), [{ status: 'Review' as Status, height: 480 }]]
  })

  const ok = (title: string) => [{ title: 'OK', role: 'cancel' as const, help: title }]
  const fail = (title: string, message: string, help: string, testID?: string) => {
    alert = { title, message: message || 'Please try again.', buttons: [{ ...ok(help)[0], testID }] }
  }
  const saveFailed = (message: string) => fail("Couldn't save changes", message, 'Dismiss save error')

  async function create() {
    const result = await newTask()
    if (result && !result.ok) saveFailed(result.message)
  }

  /** KanbanPullRequestActions.moveTask: to Review from Waiting Response or Blocked, to Done with its confirmations. */
  async function move(task: Task, status: 'Review' | 'Done', options: { allowUnmergedPullRequests?: boolean; allowDiscardingUncommittedChanges?: boolean } = {}) {
    if (task.status === status) return
    if (status === 'Review' && !manualReviewSources.has(task.status)) return
    const result = await window.playhouse.moveTask(task.id, status, options)
    refresh()
    if (result.ok) return
    if (status === 'Review') return fail("Couldn't move task to Review", result.message, 'Dismiss Review move error')
    if (result.reason === 'unmerged_pull_requests') {
      alert = {
        title: 'This task has an unmerged pull request',
        message: "The pull request hasn't been merged. Marking this task Done removes its worktree and keeps its branch.",
        buttons: [
          { title: 'Mark Done Anyway', role: 'destructive', help: 'Mark Done Anyway', action: () => void move(task, 'Done', { ...options, allowUnmergedPullRequests: true }) },
          { title: 'Cancel', role: 'cancel', help: 'Cancel marking this task Done' }
        ]
      }
    } else if (result.reason === 'uncommitted_changes') {
      alert = {
        title: 'Discard uncommitted changes?', message: result.message,
        buttons: [
          { title: 'Discard Changes and Mark Done', role: 'destructive', testID: 'discard-changes-confirm-button', help: 'Discard uncommitted changes and mark this task Done',
            action: () => void move(task, 'Done', { allowUnmergedPullRequests: true, allowDiscardingUncommittedChanges: true }) },
          { title: 'Cancel', role: 'cancel', testID: 'discard-changes-cancel-button', help: 'Keep the worktree and leave this task in Review' }
        ]
      }
    } else {
      fail("Couldn't move task to Done", result.message, 'Dismiss move to Done error')
    }
  }

  async function start(task: Task) {
    const result = await window.playhouse.startTask(task.id)
    refresh()
    if (!result.ok) fail("Couldn't start task", result.message, 'Dismiss start task error')
  }

  async function rename(task: Task, title: string) {
    renaming = undefined
    const result = await window.playhouse.renameTask(task.id, title)
    refresh()
    if (!result.ok) saveFailed(result.message)
  }

  function confirmDelete(task: Task) {
    alert = {
      title: 'Delete this task?', message: 'The task conversation and saved working folders will also be deleted.',
      buttons: [
        { title: 'Delete Task', role: 'destructive', testID: 'confirm-delete-task-button', help: 'Delete Task', action: () => void remove(task) },
        { title: 'Cancel', role: 'cancel', testID: 'cancel-delete-task-button', help: 'Cancel task deletion' }
      ]
    }
  }

  async function remove(task: Task) {
    deleting = new Set([...deleting, task.id])
    const result = await window.playhouse.deleteTask(task.id)
    if (!result.ok) fail("Couldn't delete task", result.message, 'Dismiss delete error', 'dismiss-delete-error-button')
    refresh()
    // The card comes back if the delete failed; a deleted one leaves with the next list.
    if (!result.ok) deleting = new Set([...deleting].filter(id => id !== task.id))
  }
  // Forget deleted cards once the board no longer lists them.
  $effect(() => {
    const listed = new Set((tasks ?? []).map(task => task.id))
    if ([...deleting].some(id => !listed.has(id))) deleting = new Set([...deleting].filter(id => listed.has(id)))
  })

  function menu(task: Task, id: string) {
    if (id === 'done') void move(task, 'Done')
    else if (id === 'review') void move(task, 'Review')
    else if (id === 'rename') renaming = task
    else if (id === 'delete') confirmDelete(task)
  }

  const dropOn = (status: 'Review' | 'Done') => (taskID: string) => {
    const task = visible.find(item => item.id === taskID)
    dragged = undefined
    if (task) void move(task, status)
  }
  const cards = {
    open: (task: Task) => nav.openTask(task.id),
    menu, start: (task: Task) => void start(task),
    dragStarted: (task: Task) => { dragged = task },
    // The drop lands before dragend; let it read the dragged task first.
    dragEnded: () => { setTimeout(() => { dragged = undefined }, 0) }
  }
  // The board's overlay scrollers (HoverRevealScrollers): hidden until the pointer is over the
  // columns or they scroll, as the native board's.
  let viewport: HTMLDivElement | undefined = $state()
  let content: HTMLDivElement | undefined = $state()
  let hovering = $state(false)
  let scrolling = $state(false)
  let scrollTimer: ReturnType<typeof setTimeout> | undefined
  function scrolled() {
    scrolling = true
    clearTimeout(scrollTimer)
    scrollTimer = setTimeout(() => { scrolling = false }, 1000)
  }
  const closeSearch = () => { searchText = ''; searchShown = false }
  const logo = assets.get('PlayhouseLogo')
</script>

<div class="board">
  <header class="header">
   <div class="header-row" role="group" aria-label="Kanban header" data-testid="kanban-header">
    <div class="branding">
      <img class="logo" src={logo} alt="Playhouse logo" width="50" height="50" draggable="false">
      <div class="names">
        <strong data-testid="board-title">Playhouse</strong>
        <small>Let the show begin.</small>
      </div>
    </div>
    <span class="connection" role="status">{connection}</span>
    <div class="actions">
    <button type="button" class="archive-button" data-testid="done-archive-button" aria-label="Done tasks"
      aria-pressed={nav.archiveShown} title={hint('Browse completed tasks', AppShortcut.doneArchive)}
      onclick={() => { nav.archiveShown = !nav.archiveShown }}>
      <PHIcon name="archivebox" size={14} />
    </button>
    <button type="button" class="new-task" data-testid="new-task-button" disabled={creating}
      title={hint('Create a new task', AppShortcut.newTask)} onclick={() => void create()}>
      <PHIcon name="plus" size={13} />New Task
    </button>
    </div>
   </div>
  </header>
  <div class="body">
    <nav class="sidebar" aria-label="Kanban sidebar" data-testid="kanban-sidebar">
      <div class="entries">
        <button type="button" class="entry" class:selected={nav.chatShown} data-testid="chat-sidebar-button" aria-label="Chat"
          aria-pressed={nav.chatShown} data-accessibility-value={nav.chatShown ? 'Shown' : 'Hidden'}
          title={hint(nav.chatShown ? 'Hide the standalone chat' : 'Open the standalone chat', AppShortcut.chat)}
          onclick={() => { nav.chatShown = !nav.chatShown }}>
          <PHIcon name="bubble.left.and.bubble.right" size={12} />Chat
        </button>
        <button type="button" class="entry" data-testid="plugin-entry-scheduled-tasks" aria-label="Scheduled Tasks" title="Scheduled Tasks">
          <PHIcon name="clock" size={12} />Scheduled Tasks
        </button>
      </div>
    </nav>
    <div class="lane" role="presentation" onpointerenter={() => { hovering = true }} onpointerleave={() => { hovering = false }}>
      <!-- Not a tab stop of its own: Tab goes from the sidebar straight to the first card. -->
      <div class="columns-scroll" data-testid="board-columns-scroll-view" bind:this={viewport} onscroll={scrolled}>
        <div class="columns" bind:this={content}>
          <span class="leading"></span>
          {#each stacks as stack (stack[stack.length - 1].status)}
            <div class="stack">
              {#each stack as column (column.status)}
                <KanbanColumn status={column.status} tasks={tasksIn(column.status)} minHeight={column.height}
                  accepts={column.status === 'Review' && dragged != null && manualReviewSources.has(dragged.status)}
                  add={() => void create()} drop={dropOn('Review')} {cards} />
              {/each}
            </div>
          {/each}
          <span class="trailing"></span>
        </div>
      </div>
      {#if viewport && content}
        <ScrollKnob {viewport} {content} orientation="v" shown={hovering || scrolling} />
        <ScrollKnob {viewport} {content} orientation="h" shown={hovering || scrolling} />
      {/if}
      <DoneDrawer open={dragged != null && manualDoneSources.has(dragged.status)} drop={dropOn('Done')} />
    </div>
    {#if nav.chatShown}<ChatPanel {nav} />{/if}
  </div>
  {#if searchShown && !nav.boardCovered}
    <div class="search">
      <BoardSearch text={searchText} matches={visible.filter(task => task.status !== 'Done' && matches(task)).length}
        focusRequest={searchFocus} change={text => { searchText = text }} close={closeSearch} />
    </div>
  {/if}
  {#if nav.archiveShown && !nav.boardCovered}<DoneArchive {nav} fail={saveFailed} />{/if}
  {#if renaming}<RenameSheet title={renaming.title} save={title => renaming && void rename(renaming, title)} cancel={() => { renaming = undefined }} />{/if}
  {#if alert}<Alert {alert} close={() => { alert = undefined }} />{/if}
</div>

<style>
  .board { position: absolute; inset: 0; display: flex; flex-direction: column; background: var(--ph-color-window); }
  .header-row { display: flex; align-items: center; gap: 24px; }
  .actions { display: flex; align-items: center; gap: 14px; }
  .header {
    flex-shrink: 0; padding: 24px 30px 21px;
    box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); position: relative; z-index: 1;
  }
  .branding { display: flex; align-items: center; gap: 14px; flex: 1 1 auto; min-width: 0; }
  .logo { width: 50px; height: 50px; object-fit: contain; flex-shrink: 0; }
  .names { display: flex; flex-direction: column; gap: 3px; }
  .names strong { font: 600 21px var(--ph-font-rounded); color: var(--ph-color-primary); line-height: 25px; }
  .names small { font-size: 12.5px; color: var(--ph-color-secondary); }
  /* The connection state sits above the buttons, out of the row, so an empty one takes no room. */
  .connection { position: absolute; top: 6px; right: 30px; font-size: 12px; color: var(--ph-color-secondary); }
  .archive-button, .new-task {
    display: inline-flex; align-items: center; justify-content: center; border: none; cursor: default; font: 600 13px var(--ph-font-system);
  }
  .archive-button { width: 30px; height: 30px; border-radius: 6px; background: var(--ph-control-fill); color: var(--ph-control-label); }
  .archive-button:hover { background: var(--ph-control-fill-hover); }
  .archive-button[aria-pressed='true'] { color: var(--ph-color-theme-accent); }
  .new-task {
    gap: 6px; min-height: 30px; padding: 3px 19px; border-radius: 6px; background: var(--ph-color-theme-accent); color: #ffffff;
  }
  .new-task:hover:not(:disabled) { filter: brightness(1.08); }
  .new-task:disabled { opacity: 0.6; }
  .body { position: relative; display: flex; flex: 1 1 auto; min-height: 0; }
  .sidebar {
    box-sizing: border-box; width: 216px; flex-shrink: 0; padding: 12px; display: flex; flex-direction: column; gap: 12px;
    background: color-mix(in srgb, var(--ph-color-panel) 62%, transparent);
    box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); margin-right: 1px;
  }
  .entries { display: flex; flex-direction: column; gap: 6px; }
  .entry {
    display: flex; align-items: center; gap: 8px; padding: 9px 12px; border: none; border-radius: 8px; background: transparent;
    color: var(--ph-color-primary); font: 500 13px var(--ph-font-system); text-align: left; cursor: default;
  }
  .entry:hover { background: var(--ph-hover-fill); }
  .entry.selected { background: color-mix(in srgb, var(--ph-color-accent) 14%, transparent); }
  .lane { position: relative; display: flex; flex: 1 1 auto; min-width: 0; }
  .columns-scroll { flex: 1 1 auto; min-width: 0; overflow: auto; scrollbar-width: none; overscroll-behavior: contain; outline: none; }
  .columns-scroll::-webkit-scrollbar { display: none; }
  .columns { display: flex; align-items: flex-start; box-sizing: border-box; min-width: 100%; min-height: 100%; width: max-content; padding: 22px 0 28px; }
  /* SwiftUI's spacers: equal shares of the spare width, at least 30 and 94 points (the Done drawer's gutter). */
  .leading { flex: 1 1 0; min-width: 30px; }
  .trailing { flex: 1 1 0; min-width: 94px; }
  .stack { display: flex; flex-direction: column; gap: 12px; margin-right: 16px; }
  .stack:last-of-type { margin-right: 0; }
  /* The search bar floats over the board's top trailing corner, 360 wide. */
  .search { position: absolute; top: 16px; right: 20px; z-index: 3; width: 360px; display: flex; flex-direction: column; }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>

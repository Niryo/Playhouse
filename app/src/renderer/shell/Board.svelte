<!--
  The board's chrome (KanbanBoardView): the header with the theater logo, the title and the
  Done archive and New Task buttons over a hairline; the fixed 216-point Kanban sidebar with the
  Chat and Scheduled Tasks entries; and the columns, which start 22 points below the header,
  center across a board wider than they are and start 30 points past the sidebar's rule in a
  narrower one, scrolling on both axes while the sidebar stays put. The standalone chat overlays
  the board beside the sidebar and the Done archive slides in from the trailing edge. The Backlog
  heads its cards with its epics (organize.ts); every card tags its epic and labels, and its menu
  opens Add to Epic and Labels. Kept mounted behind a conversation; `covered` turns its shortcuts off.
-->
<script lang="ts">
  import type { Epic, Label, MoveOptions, Organize, Outcome, Task } from '../../api'
  import { forgetTaskPreferences } from './composer/taskPreferences'
  import ScrollKnob from '../atoms/containers/ScrollKnob.svelte'
  import { assets } from '../design/assets'
  import PHIcon from '../design/PHIcon.svelte'
  import Alert, { type AlertModel } from './Alert.svelte'
  import BoardSearch from './board/BoardSearch.svelte'
  import DoneDrawer from './board/DoneDrawer.svelte'
  import KanbanColumn from './board/KanbanColumn.svelte'
  import LifecycleResetNotice from './board/LifecycleResetNotice.svelte'
  import { manualDoneSources, manualReviewSources, type Status } from './board/model'
  import RenameSheet from './board/RenameSheet.svelte'
  import TreeSheet from './board/TreeSheet.svelte'
  import { backlogEpics, epicListTree, epicPickerTree, labelsTree, type BacklogEpic, type CardTags } from './board/organize'
  import ScheduledTasks from './board/ScheduledTasks.svelte'
  import AgentsInfo from './agents/AgentsInfo.svelte'
  import Monitors from './monitors/Monitors.svelte'
  import ChatPanel from './ChatPanel.svelte'
  import PageChatHeader from './PageChatHeader.svelte'
  import PageChatPane from './PageChatPane.svelte'
  import TaskView from './TaskView.svelte'
  import DoneArchive from './DoneArchive.svelte'
  import type { Navigation } from './navigation.svelte'
  import { AppShortcut, hint, useAppShortcut } from './shortcuts'
  import { onMount } from 'svelte'
  import type { PluginRecord } from '../../api'
  import type { PluginConfirmation, PluginUIActions } from '../plugins/host'
  import PluginPresentation from '../plugins/PluginPresentation.svelte'
  import PluginSectionSlot from '../plugins/PluginSectionSlot.svelte'
  import PluginSlot from '../plugins/PluginSlot.svelte'
  import { confirmPlugin, confirmPluginDelete } from '../plugins/alerts.svelte'
  import { pluginActive, pluginRegistry, startPlugins } from '../plugins/registry.svelte'
  import { startPluginAuthoring } from '../plugins/authoring'
  import { openPluginEditor } from '../plugins/authoring/editor.svelte'

  let { nav, tasks, epics, labels, connection, creating, newTask, refresh }: {
    nav: Navigation; tasks: Task[] | undefined
    /** The Backlog's epics and the board's labels (epic list, label list). */
    epics: Epic[] | undefined; labels: Label[] | undefined
    connection: string; creating: boolean
    /** New Task, from the header, Command-N or the Backlog's Add button; a failure comes back to show. */
    newTask: (scheduleHint?: 'recurring') => Promise<Outcome<Task> | undefined>
    refresh: () => void
  } = $props()

  const shown = () => !nav.boardCovered
  useAppShortcut(AppShortcut.newTask, () => shown() && !creating, () => void create())
  useAppShortcut(AppShortcut.chat, shown, () => { nav.chatShown = !nav.chatShown })
  useAppShortcut(AppShortcut.doneArchive, shown, () => { nav.archiveShown = !nav.archiveShown })
  function searchTasks() { if (shown()) { searchShown = true; searchFocus += 1 } }
  useAppShortcut(AppShortcut.search, shown, searchTasks)
  onMount(() => window.playhouse.onSearchTasks(searchTasks))

  // What the board is doing to its cards: a card being dragged, cards whose delete is under way
  // (gone at once, back if it fails), the card being renamed and the alert on screen.
  let dragged: Task | undefined = $state()
  let deleting = $state(new Set<string>())
  let renaming: Task | undefined = $state()
  let alert: AlertModel | undefined = $state()
  // The epic and label sheets on screen, by ID so they follow the store's changes.
  let renamingEpic: Epic | undefined = $state()
  let epicList: { epicID: string; list: 'started' | 'done' } | undefined = $state()
  let pickingEpicFor: string | undefined = $state()
  let newEpicTitle = $state('')
  let labelingTask: string | undefined = $state()
  let newLabelName = $state('')
  let scheduledShown = $state(false)
  let searchShown = $state(false)
  let searchText = $state('')
  let searchFocus = $state(0)

  // Installed plugins on the board (KanbanBoardView): the sidebar's entries, the sections under
  // Agents info, the plugin a sidebar entry presents (a page stays up behind a task it opens) and
  // the Plugins menu's commands (an editor to open, a delete to confirm).
  let openBoardPlugin: PluginRecord | undefined = $state()
  let needsLoginItemsApproval = $state(false)
  void startPlugins()
  onMount(() => {
    void window.playhouse.schedulerAgent().then(agent => { needsLoginItemsApproval = agent.needsLoginItemsApproval }, () => {})
    return window.playhouse.onPluginCommand(command => {
      if (command.name === 'edit') openPluginEditor(command.taskID)
      else if (command.name === 'alert') fail(command.title, command.message, 'Dismiss')
      else if (command.name === 'confirm-delete') confirmPluginDelete(command.pluginID, command.title, command.message)
    })
  })
  const boardPluginActions: PluginUIActions = {
    openTask: id => {
      if (openBoardPlugin?.presentation !== 'page') openBoardPlugin = undefined
      nav.openTask(id)
    },
    confirm: confirmPlugin,
    newTask: schedule => void newTask(schedule === 'recurring' ? 'recurring' : undefined).then(result => { if (result && !result.ok) saveFailed(result.message) }),
    openLoginItems: () => void window.playhouse.openLoginItems()
  }
  // The native chat beside a page plugin (Playhouse.ui.showChat): a task's, or the main chat for a null taskID.
  let pageChat = $state<{ pageID: string; taskID: string | null }>()
  $effect(() => {
    if (pageChat && pageChat.pageID !== openBoardPlugin?.id) pageChat = undefined
  })
  const showPageChat = (taskID: string | null) => { if (openBoardPlugin) pageChat = { pageID: openBoardPlugin.id, taskID } }
  const pageActions: PluginUIActions = {
    ...boardPluginActions, openTask: id => void openTaskFromPage(id), showChat: showPageChat, hideChat: () => { pageChat = undefined },
    toggleChat: () => { if (pageChat) pageChat = undefined; else showPageChat(null) }
  }
  const mainSidebarProps = (plugin: PluginRecord) => ({
    schedules: { needsLoginItemsApproval },
    ...(plugin.presentation === 'page' ? { chat: { visible: pageChat?.pageID === plugin.id, taskID: pageChat?.pageID === plugin.id ? pageTaskID : null } } : {})
  })
  /** The task whose chat the pane shows; a task being deleted gives way to the main chat, and comes back if its delete fails. */
  const pageTaskID = $derived(pageChat?.taskID && !deleting.has(pageChat.taskID) ? pageChat.taskID : null)
  // The pane's task follows the board's list. One the board doesn't list (a recurring schedule, a
  // Done task) is read on its own at every store change. The main chat replaces a deleted task.
  let pageTask = $state.raw<Task>()
  const listedPageTask = $derived(pageTaskID ? tasks?.find(task => task.id === pageTaskID) : undefined)
  $effect(() => { if (listedPageTask) pageTask = listedPageTask })
  $effect(() => {
    const id = pageTaskID
    if (!id || listedPageTask) return
    let closed = false, reads = 0
    let retry: ReturnType<typeof setTimeout> | undefined
    async function read() {
      clearTimeout(retry)
      const current = ++reads
      try {
        const found = await window.playhouse.task(id!)
        if (closed || current !== reads) return
        if (found) pageTask = found
        else showPageChat(null)
      } catch (error) {
        console.error('The task beside the page could not be read; trying again.', error)
        if (!closed && current === reads) retry = setTimeout(() => void read(), 1000)
      }
    }
    void read()
    const stop = window.playhouse.onChange(() => void read())
    return () => { closed = true; clearTimeout(retry); stop() }
  })
  let pageTaskView = $state<TaskView>()
  let pageWidth = $state(0)
  /** Every way from the page to a full task: it reads the draft the pane leaves, so the draft is saved first. */
  async function openTaskFromPage(taskID: string) {
    try { await pageTaskView?.saveDraft() } catch (error) { console.error('The draft could not be saved.', error) }
    boardPluginActions.openTask?.(taskID)
  }
  // One task has one live conversation: the pane's leaves as the full task opens, and comes back
  // once the full one has closed and left its draft behind.
  let boardInFront = $state(true)
  $effect(() => { boardInFront = nav.route.kind === 'board' })
  const startAuthoring = (placement: string) => startPluginAuthoring(placement, nav, saveFailed)
  // A task card's modal, sidebar or page plugin, over the board with that card's task as its context.
  let openTaskItemPlugin = $state<PluginRecord>()
  let openTaskItemPluginTask = $state<string>()

  const visible = $derived((tasks ?? []).filter(task => !deleting.has(task.id)))
  const query = $derived(searchText.trim().toLocaleLowerCase())
  const matches = (task: Task) => !query || task.title.toLocaleLowerCase().includes(query)
  const openEpics = $derived(epics ?? [])
  const openEpicIDs = $derived(new Set(openEpics.map(epic => epic.id)))
  const epicByID = $derived(new Map(openEpics.map(epic => [epic.id, epic])))
  const labelByID = $derived(new Map((labels ?? []).map(label => [label.id, label])))
  /** A Backlog card in one of the Backlog's epics shows inside it rather than on its own. */
  const tasksIn = (status: Status) => visible.filter(task => task.status === status && matches(task) &&
    !(status === 'Backlog' && task.epicID && openEpicIDs.has(task.epicID)))
  const shownEpics = $derived(backlogEpics(openEpics, visible, query))
  /** A card's tags: its epic's (except inside the epic) and its labels', in their colors. */
  function tagsFor(task: Task, insideEpic: boolean): CardTags {
    const epic = insideEpic || !task.epicID ? undefined : epicByID.get(task.epicID)
    return {
      epic: epic && { title: epic.title, color: epic.color },
      labels: task.labelIDs.flatMap(id => { const label = labelByID.get(id); return label ? [{ name: label.name, color: label.color }] : [] })
    }
  }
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
  async function move(task: Task, status: 'Review' | 'Done', options: MoveOptions = {}) {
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
    else {
      void forgetTaskPreferences(task.id)
      if (pageChat?.taskID === task.id) showPageChat(null)
    }
    refresh()
    // The card comes back if the delete failed; a deleted one leaves with the next list.
    if (!result.ok) deleting = new Set([...deleting].filter(id => id !== task.id))
  }
  // Forget deleted cards once the board no longer lists them.
  $effect(() => {
    const listed = new Set((tasks ?? []).map(task => task.id))
    if ([...deleting].some(id => !listed.has(id))) deleting = new Set([...deleting].filter(id => listed.has(id)))
  })

  /** An epic, label or schedule change through the shared manager; a failure says so, as a rename's does. */
  async function organize(operation: Organize) {
    const result = await window.playhouse.organize(operation)
    refresh()
    if (!result.ok) saveFailed(result.message)
    return result.ok
  }

  function epicActions(item: BacklogEpic) {
    const epic = item.epic
    return {
      toggle: () => void organize({ op: epic.isExpanded ? 'epic.collapse' : 'epic.expand', epicID: epic.id }),
      showList: (list: 'started' | 'done') => { epicList = { epicID: epic.id, list } },
      addTask: async () => {
        const result = await newTask()
        if (result?.ok) await organize({ op: 'epic.add', epicID: epic.id, taskIDs: [result.value.id] })
        else if (result) saveFailed(result.message)
      },
      markDone: () => void organize({ op: 'epic.done', epicID: epic.id }),
      menu: (id: string) => {
        if (id === 'rename') renamingEpic = epic
        else if (id === 'delete') confirmDeleteEpic(epic)
      }
    }
  }

  function confirmDeleteEpic(epic: Epic) {
    alert = {
      title: 'Delete this epic?', message: 'Deleting Backlog tasks also removes their conversations and working folders. Tasks outside Backlog are kept.',
      buttons: [
        { title: 'Keep Tasks', role: 'default', testID: 'confirm-delete-epic-keep-tasks-button', help: 'Delete the epic and keep its tasks on the board',
          action: () => void organize({ op: 'epic.delete', epicID: epic.id, deleteTasks: false }) },
        { title: 'Delete Epic and Backlog Tasks', role: 'destructive', testID: 'confirm-delete-epic-and-tasks-button',
          help: 'Delete the epic and its Backlog tasks. Keep tasks in other columns.',
          action: () => void organize({ op: 'epic.delete', epicID: epic.id, deleteTasks: true }) },
        { title: 'Cancel', role: 'cancel', testID: 'cancel-delete-epic-button', help: 'Cancel epic deletion' }
      ]
    }
  }

  const pickingTask = $derived(pickingEpicFor ? visible.find(task => task.id === pickingEpicFor) : undefined)
  const labeledTask = $derived(labelingTask ? visible.find(task => task.id === labelingTask) : undefined)
  const listedEpic = $derived(epicList ? epicByID.get(epicList.epicID) : undefined)
  /** Each label's task count, as the Labels sheet shows it. */
  const labelCounts = $derived(new Map((labels ?? []).map(label => [label.id, label.tasks.length])))

  function menu(task: Task, id: string) {
    if (id === 'done') void move(task, 'Done')
    else if (id === 'done-merged') void move(task, 'Done', { skipMergeVerification: true })
    else if (id === 'review') void move(task, 'Review')
    else if (id === 'epic') { newEpicTitle = ''; pickingEpicFor = task.id }
    else if (id === 'labels') { newLabelName = ''; labelingTask = task.id }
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
    alert: (title: string, message: string) => fail(title, message, 'Dismiss'),
    plugins: {
      actions: {
        ...boardPluginActions,
        close: () => { openTaskItemPlugin = undefined },
        moveTask: (id: string, status: string) => {
          const task = visible.find(item => item.id.toUpperCase() === id.toUpperCase())
          if (task && (status === 'Review' || status === 'Done')) void move(task, status)
        },
        alert: (title: string, message: string) => fail(title, message, 'Dismiss')
      } satisfies PluginUIActions,
      open: (plugin: PluginRecord, task: Task) => { openTaskItemPluginTask = task.id; openTaskItemPlugin = plugin },
      add: (placement: string) => void startAuthoring(placement)
    },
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
  <header class="header" class:covered={openBoardPlugin?.presentation === 'page'}>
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
        {#if pluginActive('scheduled-tasks')}
        <ScheduledTasks {nav} shown={scheduledShown && !nav.boardCovered} toggle={shown => { scheduledShown = shown }}
          newTask={async () => { scheduledShown = false; const result = await newTask('recurring'); if (result && !result.ok) saveFailed(result.message) }} />
        {/if}
        <PluginSlot placement="mainSidebar" props={mainSidebarProps} actions={boardPluginActions} open={plugin => { openBoardPlugin = plugin }}
          add={startAuthoring} openPluginID={openBoardPlugin?.id} />
        <Monitors covered={nav.boardCovered} />
      </div>
      <AgentsInfo {tasks} confirm={model => { alert = model }} />
      <PluginSectionSlot actions={boardPluginActions} add={startAuthoring} />
    </nav>
    <!-- The chat's room: the columns start past it, as the native board reserves its width. -->
    {#if nav.chatShown}<span class="chat-room" style:width="{nav.chatWidth}px"></span>{/if}
    <div class="lane" role="presentation" onpointerenter={() => { hovering = true }} onpointerleave={() => { hovering = false }}>
      <!-- Not a tab stop of its own: Tab goes from the sidebar straight to the first card. -->
      <div class="columns-scroll" data-testid="board-columns-scroll-view" bind:this={viewport} onscroll={scrolled}>
        <div class="columns" bind:this={content}>
          <span class="leading"></span>
          {#each stacks as stack (stack[stack.length - 1].status)}
            <div class="stack">
              {#each stack as column (column.status)}
                <KanbanColumn status={column.status} tasks={tasksIn(column.status)} minHeight={column.height}
                  epics={column.status === 'Backlog' ? shownEpics : []} {epicActions} {tagsFor}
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
      <LifecycleResetNotice ready={tasks !== undefined} />
    </div>
    {#if nav.chatShown && !pageChat}<ChatPanel {nav} />{/if}
    <!-- A sidebar entry's modal, sidebar or page plugin, over the board (PluginPresentationModifier). -->
    {#snippet pageChatPane()}
      {@const taskID = pageTaskID}
      {@const task = pageTask?.id === taskID ? pageTask : undefined}
      <PageChatPane available={pageWidth}>
        <PageChatHeader taskTitle={taskID ? task?.title ?? '' : undefined} showMainChat={() => showPageChat(null)}
          expand={() => { if (taskID) void openTaskFromPage(taskID) }} close={() => { pageChat = undefined }} />
        <div class="page-chat-body">
          {#if !taskID}
            <ChatPanel {nav} embedded />
          {:else if task && boardInFront && nav.route.kind === 'board'}
            {#key taskID}<TaskView bind:this={pageTaskView} {nav} {task} isNew={false} embedded active={!nav.boardCovered} {refresh} />{/key}
          {/if}
        </div>
      </PageChatPane>
    {/snippet}
    <div class="plugin-layer" class:presenting={openBoardPlugin != null} bind:clientWidth={pageWidth}>
      <PluginPresentation bind:plugin={openBoardPlugin} props={mainSidebarProps} actions={pageActions} companion={pageChat ? pageChatPane : undefined}>
        <div class="plugin-base"></div>
      </PluginPresentation>
    </div>
    <div class="plugin-layer" class:presenting={openTaskItemPlugin != null}>
      <PluginPresentation bind:plugin={openTaskItemPlugin} taskID={openTaskItemPluginTask} actions={cards.plugins.actions}>
        <div class="plugin-base"></div>
      </PluginPresentation>
    </div>
  </div>
  {#if searchShown && !nav.boardCovered}
    <div class="search">
      <BoardSearch text={searchText} matches={visible.filter(task => task.status !== 'Done' && matches(task)).length}
        focusRequest={searchFocus} change={text => { searchText = text }} close={closeSearch} />
    </div>
  {/if}
  {#if nav.archiveShown && !nav.boardCovered}<DoneArchive {nav} fail={saveFailed} alert={cards.alert} />{/if}
  {#if renamingEpic}
    <RenameSheet title={renamingEpic.title} dialogTitle="Rename epic" placeholder="Epic title"
      save={title => { const epic = renamingEpic; renamingEpic = undefined; if (epic) void organize({ op: 'epic.rename', epicID: epic.id, title }) }}
      cancel={() => { renamingEpic = undefined }} />
  {/if}
  {#if epicList && listedEpic}
    {@const list = epicList.list}
    <TreeSheet build={() => epicListTree(listedEpic, list, taskID => { epicList = undefined; nav.openTask(taskID) }, () => { epicList = undefined })} />
  {/if}
  {#if pickingTask}
    {@const task = pickingTask}
    <TreeSheet build={() => epicPickerTree(task, openEpics, newEpicTitle, title => { newEpicTitle = title }, {
      // `task` is reactive (@const): read it before clearing the picker, which makes it undefined.
      choose: epicID => { const taskIDs = [task.id]; pickingEpicFor = undefined; void organize({ op: 'epic.add', epicID, taskIDs }) },
      create: title => { const taskIDs = [task.id]; pickingEpicFor = undefined; void organize({ op: 'epic.create', title, taskIDs }) },
      remove: () => { const { id, epicID } = task; pickingEpicFor = undefined; if (epicID) void organize({ op: 'epic.remove', epicID, taskIDs: [id] }) },
      cancel: () => { pickingEpicFor = undefined }
    })} />
  {/if}
  {#if labeledTask}
    {@const task = labeledTask}
    <TreeSheet build={() => labelsTree(task, labels ?? [], labelCounts, newLabelName, name => { newLabelName = name }, {
      toggle: (label, on) => void organize({ op: on ? 'label.remove' : 'label.add', labelID: label.id, taskIDs: [task.id] }),
      create: name => { newLabelName = ''; void organize({ op: 'label.create', name, taskIDs: [task.id] }) },
      close: () => { labelingTask = undefined }
    })} />
  {/if}
  {#if renaming}<RenameSheet title={renaming.title} save={title => renaming && void rename(renaming, title)} cancel={() => { renaming = undefined }} />{/if}
  {#if alert}<Alert {alert} close={() => { alert = undefined }} />{/if}
</div>

<style>
  .page-chat-body { position: relative; flex: 1 1 auto; min-height: 0; }
  .plugin-layer { position: absolute; inset: 0; display: flex; pointer-events: none; z-index: 4; }
  .plugin-layer.presenting { pointer-events: auto; }
  .plugin-layer > :global(*) { flex: 1 1 auto; }
  .plugin-base { width: 100%; height: 100%; }
  .board { position: absolute; inset: 0; display: flex; flex-direction: column; background: var(--ph-color-window); }
  .header.covered { display: none; }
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
  :global(html[data-platform='darwin']) .archive-button { width: 54px; height: 38px; flex-shrink: 0; }
  .archive-button:hover { background: var(--ph-control-fill-hover); }
  .archive-button[aria-pressed='true'] { color: var(--ph-color-theme-accent); }
  .new-task {
    gap: 6px; min-height: 30px; padding: 3px 19px; border-radius: 6px; background: var(--ph-color-theme-accent); color: #ffffff;
  }
  :global(html[data-platform="darwin"]) .new-task { gap: 8px; min-width: 120px; padding-inline: 18px; }
  .new-task:hover:not(:disabled) { filter: brightness(1.08); }
  .new-task:disabled { opacity: 0.6; }
  .body { position: relative; display: flex; flex: 1 1 auto; min-height: 0; }
  .sidebar {
    box-sizing: border-box; width: 216px; flex-shrink: 0; padding: 13px 12px 12px; display: flex; flex-direction: column; gap: 12px;
    background: color-mix(in srgb, var(--ph-color-panel) 62%, transparent);
    box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); margin-right: 1px;
  }
  .entries { display: flex; flex-direction: column; gap: 6px; }
  .entry {
    display: flex; align-items: center; gap: 8px; min-height: 34px; padding: 9px 12px; border: none; border-radius: 8px; background: transparent;
    color: var(--ph-color-primary); font: 500 13px var(--ph-font-system); text-align: left; cursor: default;
  }
  .entry:hover { background: var(--ph-hover-fill); }
  .entry.selected { background: color-mix(in srgb, var(--ph-color-accent) 14%, transparent); }
  .lane { position: relative; display: flex; flex: 1 1 auto; min-width: 0; }
  .chat-room { flex-shrink: 0; }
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
  :global(html[data-platform="darwin"]) .entry {
    -webkit-font-smoothing: antialiased;
    letter-spacing: -0.25px;
  }
  :global(html[data-platform="darwin"]) .archive-button :global([data-icon]) { translate: 0 0.5px; filter: drop-shadow(0 0.5px currentColor); }
  :global(html[data-platform="darwin"]) .new-task { font-variation-settings: "wght" 560; border-radius: 5px; }
  :global(html[data-platform="darwin"]) .new-task :global([data-icon]) { filter: drop-shadow(0.4px 0 white); }
</style>

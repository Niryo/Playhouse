<!--
  A task's conversation over the board (TaskConversationView's frame): the 232-point task sidebar,
  which Control-Command-S folds into a 38-point rail; the header with Back to Kanban (Command-[),
  the title and the status; the conversation; and the composer. A new task focuses its composer.
  Back saves the composer's draft as the task's unsent prompt and silently discards a new task
  nobody added work to, as the native saveAndBack does, then shows the board again. Skills,
  Rules & MCP (Shift-Command-K) opens over the conversation and returns focus to the composer
  when it closes. The composer (composer/Composer.svelte) sends, steers, queues and stops turns
  and autosaves the draft; `active` is false while a page covers the view, which turns its shortcuts off.
  `embedded` is the narrow pane beside a plugin page (Playhouse.ui.showChat), whose header the board
  draws: only the conversation shows, and text dropped on it (a Card's dragText) joins the draft.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte'
  import type { Task } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import type { Navigation } from './navigation.svelte'
  import { AppShortcut, hint, useAppShortcut } from './shortcuts'
  import SkillsPage from './SkillsPage.svelte'
  import { queueFixPrompt } from './skills/fixPrompts'
  import Composer from './composer/Composer.svelte'
  import DependencyLinks from './DependencyLinks.svelte'
  import { accents, type Status } from './board/model'
  import Transcript from '../conversation/Transcript.svelte'
  import SubagentPanel from '../conversation/SubagentPanel.svelte'
  import { transcriptFor } from '../conversation/store.svelte'
  import TodosOverlay from '../conversation/TodosOverlay.svelte'
  import CommentLayer from '../conversation/CommentLayer.svelte'
  import { CommentState, setComments } from '../conversation/commentState.svelte'
  import ArtifactsPanel from '../panels/ArtifactsPanel.svelte'
  import { todosClearance, transcriptInset } from '../conversation/todos'
  import { TodosLayout } from '../conversation/todosLayout.svelte'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setLinkOpener } from '../atoms/common'
  import RepositoryChips from './repositories/RepositoryChips.svelte'
  import { folderName, headerPullRequestLinksTree, standardPath, unplacedPullRequests } from './repositories/model'
  import type { ChangeEntry } from '../../api'
  import ChangesSection from './changes/ChangesSection.svelte'
  import { entryKey } from './changes/model'
  import DiffOverlay from './diff/DiffOverlay.svelte'
  import TerminalPanel from './terminal/TerminalPanel.svelte'
  import { terminalLayout, TerminalSessionView } from './terminal/session.svelte'
  import { followAppearance } from './terminal/theme'
  import { TreeBuilder } from './board/model'
  import { phFly } from '../design/motion'
  import type { PluginRecord } from '../../api'
  import type { PluginUIActions, SkillsFocus } from '../plugins/host'
  import PluginSlot from '../plugins/PluginSlot.svelte'
  import PluginInlineSlot from '../plugins/PluginInlineSlot.svelte'
  import PluginPresentation from '../plugins/PluginPresentation.svelte'
  import { alertPlugin, confirmPlugin } from '../plugins/alerts.svelte'
  import { pluginActive, pluginRegistry } from '../plugins/registry.svelte'
  import { startPluginAuthoring } from '../plugins/authoring'

  let { nav, task, isNew, active, refresh, scheduleHint, embedded = false }: {
    nav: Navigation; task: Task | undefined; isNew: boolean; active: boolean; refresh: () => void; scheduleHint?: 'recurring'
    embedded?: boolean
  } = $props()

  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  const provider = $derived(providers[task?.provider ?? ''] ?? 'the agent')
  let composer: Composer | undefined = $state()
  let assistant = $state('')
  let skillsShown = $state(false)
  /** What the Skills page opens on (a plugin's or a / command's openSkills); null opens it as it is. */
  let skillsFocus: SkillsFocus = $state(null)
  const openSkillsOn = (focus: SkillsFocus) => { skillsFocus = focus; skillsShown = true }
  let leaving = $state(false)
  let failure = $state('')
  // A repository, folder or pull request change that failed (TaskConversationView.errorMessage).
  let workspaceError = $state('')
  let pickerRequest = $state(0)
  function showRepositoryPicker() {
    pickerRequest += 1
  }
  // A drag that starts in the pane, such as selected draft text, keeps its own drop.
  let draggingOwnText = false
  function dropText(event: DragEvent) {
    const text = event.dataTransfer?.getData('text/plain')
    if (!embedded || draggingOwnText || !text) return
    event.preventDefault()
    event.stopPropagation()
    composer?.pluginEdit({ kind: 'insertText', text: ` ${text} ` })
  }
  function dragOver(event: DragEvent) {
    if (embedded && !draggingOwnText && event.dataTransfer?.types.includes('text/plain')) event.preventDefault()
  }
  // Folders among the task's roots that are Git repositories: the empty heading names them.
  let gitRoots = $state<string[]>([])
  // Undefined until the saved selection is known. Keep the preview until the board
  // supplies worktrees, then discard it so removing the last chip stays effective.
  let restoringPaths = $state<string[]>()
  $effect(() => {
    if (task?.worktrees.length) restoringPaths = []
  })
  const awaitingSelection = $derived(isNew && !task?.worktrees.length && restoringPaths === undefined)
  $effect(() => {
    const roots = task?.worktrees.length ? [] : task?.workspaceRoots ?? []
    if (!roots.length) { gitRoots = []; return }
    void window.playhouse.gitFolders(roots).then(found => { gitRoots = found })
  })
  /** emptyConversationRepositoryNames: the task's repositories, else its roots that are repositories. */
  const repositoryNames = $derived(task?.worktrees.length ? task.worktrees.map(record => folderName(record.repositoryPath))
    : restoringPaths?.length ? restoringPaths.map(folderName) : gitRoots.map(folderName))
  /** showsEmptyConversationAddRepositoryPrompt: with no repository selected, the empty state offers to add one. */
  const addsRepository = $derived(!repositoryNames.length && task?.status !== 'Done')
  /** safetyNotice: the task's roots that aren't one of its repository worktrees, in root order. */
  const additionalFolders = $derived((task?.workspaceRoots ?? []).filter(root => !task?.worktrees.some(record => standardPath(record.worktreePath) === standardPath(root))))
  // The todo list's room beside the transcript: the rows move right only as far as they must.
  let historyWidth = $state(0)
  // svelte-ignore state_referenced_locally
  const todosLayout = new TodosLayout(embedded)
  const todoInset = $derived(task?.todos.length && !todosLayout.collapsed ? transcriptInset(todosClearance(todosLayout.width(historyWidth)), historyWidth) : 0)
  const headerLinks = $derived(task ? headerPullRequestLinksTree(unplacedPullRequests(task)) : undefined)
  const hasHeaderLinks = $derived(task ? unplacedPullRequests(task).length > 0 : false)
  // The view's atom trees: the header's pull request links, and the terminal's resize handle under its own keyed ID.
  setDispatch((node, event, value) => {
    if (node.id === resizeHandle.tree.id) resizeHandle.builder.dispatch(node, event, value)
    else headerLinks?.builder.dispatch(node, event, value)
  })
  setLinkOpener(url => void window.playhouse.openExternal(url))

  // The conversation's history, read from the daemon's store a page at a time and kept current
  // by its events; a brand-new task has none, so it shows its empty state at once (no read) and
  // its first turn appears in the same transcript once it is sent.
  // svelte-ignore state_referenced_locally
  const transcript = task ? transcriptFor(task.id) : undefined
  // svelte-ignore state_referenced_locally
  if (isNew) transcript?.startEmpty()
  // Comments and side chats on the conversation's text; a Done task's are read-only.
  // svelte-ignore state_referenced_locally
  const comments = task ? new CommentState(task.id, transcript, () => task?.status === 'Done') : undefined
  if (comments) setComments(comments)
  let history: HTMLElement | undefined = $state()
  // The conversation shows first; its comments and side chats load once its first read answers.
  let commentsLoaded = false
  $effect(() => {
    if (commentsLoaded || !comments || (transcript && !transcript.loaded)) return
    commentsLoaded = true
    void comments.load()
  })
  // Comments saved elsewhere (the CLI, another window) change the record's count: read them again.
  // Only the record's count is followed: the list changing here first (a comment just added) waits
  // for its save to come back as the count instead of being read over.
  $effect(() => {
    const count = task?.pendingCommentCount
    untrack(() => {
      if (commentsLoaded && comments && count !== undefined && count !== comments.unsent.length) void comments.load()
    })
  })
  onMount(() => {
    const stop = window.playhouse.onChange(() => transcript?.storeChanged())
    void window.playhouse.layoutPreferences().then(saved => {
      nav.taskSidebarHidden = saved.taskSidebarCollapsed
      terminalWidth = saved.terminalPanelWidth
    }).catch(() => {})
    const stopAppearance = followAppearance(dark => terminal?.setDark(dark))
    return () => {
      stop()
      comments?.dispose()
      stopAppearance()
      transcript?.close()
      // Closing the task's conversation ends its shells.
      terminal?.close()
    }
  })

  /** The task sidebar hidden to its rail, a global preference (taskSidebarCollapsed). */
  function setSidebarHidden(hidden: boolean) {
    nav.taskSidebarHidden = hidden
    void window.playhouse.setLayoutPreferences({ taskSidebarCollapsed: hidden }).catch(() => {})
  }

  // The task's folders may have changed: the Changes section rescans and an open diff re-reads.
  let workspaceRevision = $state(0)
  const refreshWorkspace = () => { workspaceRevision += 1 }
  const watchedRoots = $derived(JSON.stringify(task?.workspaceRoots ?? []))
  const worktreeSignature = $derived(JSON.stringify(task?.worktrees.map(record => [record.worktreePath, record.isPending]) ?? []))
  $effect(() => {
    const roots = JSON.parse(watchedRoots) as string[]
    const id = task?.id
    if (!id || !roots.length) return
    return window.playhouse.watchWorkspace(id, roots, refreshWorkspace)
  })
  $effect(() => {
    let connection: number | undefined
    return window.playhouse.onConversationRuntime(runtime => {
      if (connection !== undefined && connection !== runtime.connection) refreshWorkspace()
      connection = runtime.connection
    })
  })
  let seenWorktrees = ''
  $effect(() => {
    const signature = watchedRoots + worktreeSignature
    if (seenWorktrees && signature !== seenWorktrees) refreshWorkspace()
    seenWorktrees = signature
  })

  // The file diff over the conversation.
  let selectedChange = $state<ChangeEntry>()
  let diffShown = $state(false)
  function openDiff(entry: ChangeEntry) {
    selectedChange = entry
    diffShown = true
  }

  // The conversation's plugin placements (the sidebar's, its toolbar's and the composer's), with
  // the context only the window has: the workspace revision and open diff, the sidebar's state and
  // the draft (TaskConversationView.pluginProps), and the actions the conversation answers.
  let openConversationPlugin = $state<PluginRecord>()
  /** In Add Plugin mode the sidebar shows expanded, so its placeholders are reachable. */
  const sidebarShownCollapsed = $derived(nav.taskSidebarHidden && !pluginRegistry.addMode)
  function pluginProps(plugin: PluginRecord): Record<string, unknown> | undefined {
    if (plugin.placement === 'conversationSidebar') {
      return {
        workspace: { revision: workspaceRevision, openDiff: diffShown && selectedChange ? { repository: selectedChange.repository, path: selectedChange.path, group: selectedChange.group } : null },
        sidebar: { collapsed: sidebarShownCollapsed }
      }
    }
    if (plugin.placement === 'composerActions') return { composer: composer?.pluginContext() ?? { draft: '', selection: { location: 0, length: 0, text: '' } } }
    return undefined
  }
  const conversationReadOnly = false
  const pluginActions: PluginUIActions = {
    close: () => { openConversationPlugin = undefined },
    openTask: id => { openConversationPlugin = undefined; void nav.openTask(id) },
    composer: conversationReadOnly ? undefined : edit => composer?.pluginEdit(edit),
    openDiff: entry => openDiff(entry as unknown as ChangeEntry),
    refreshWorkspace: () => refreshWorkspace(),
    confirm: confirmPlugin,
    alert: alertPlugin,
    setMode: conversationReadOnly ? undefined : mode => composer?.pluginSetMode(mode),
    openSkills: openSkillsOn,
    editPlugin: pluginID => void window.playhouse.pluginAction({ op: 'edit', pluginID })
  }
  const startAuthoring = (placement: string) => startPluginAuthoring(placement, nav, message => { workspaceError = message })

  // The terminal panel floating over the conversation's right edge.
  let terminal = $state<TerminalSessionView>()
  let terminalShown = $state(false)
  let terminalWidth = $state(terminalLayout.defaultWidth)
  let resizeStart: number | undefined
  let viewWidth = $state(0)
  /** TaskTerminalLaunch.unavailableReason: the terminal runs only in a created worktree. */
  const terminalUnavailable = $derived(!task?.worktrees.length ? 'Add a repository to this task to open a terminal in its worktree.'
    : task.worktrees.every(record => record.isPending) ? "The terminal opens once the task's worktree is created, when the task starts." : undefined)
  /** The width the panel can float over: the conversation, beside the sidebar and its divider. */
  const available = $derived(viewWidth - (nav.taskSidebarHidden ? 38 : 232) - 1)
  const panelWidth = $derived(terminalLayout.clampedWidth(terminalWidth, available))
  function setTerminalShown(shown: boolean) {
    if (shown && task) {
      terminal ??= new TerminalSessionView(task.id)
      void terminal.open()
    }
    terminalShown = shown
  }
  const resizeHandle = $derived.by(() => {
    const b = new TreeBuilder()
    const width = panelWidth
    const tree = b.keyed('terminal-resize-handle', 'ResizeHandle', { testID: 'terminal-resize-handle', label: 'Resize terminal', value: `${Math.round(width)} points`, width: 17, fillHeight: true }, [],
      (event, value) => {
        if (event === 'onDrag') {
          resizeStart ??= width
          terminalWidth = terminalLayout.clampedWidth(resizeStart - Number(value ?? 0), available)
        } else if (event === 'onDragEnd') {
          resizeStart = undefined
          void window.playhouse.setLayoutPreferences({ terminalPanelWidth: terminalWidth }).catch(() => {})
        }
      }, ['onDrag', 'onDragEnd'])
    return { tree, builder: b }
  })

  export async function saveDraft() { await composer?.flush() }

  async function back() {
    if (leaving || !task) return
    leaving = true
    failure = ''
    try {
      await composer?.saveAndName()
      if (isNew) await window.playhouse.discardIfEmpty(task.id)
      refresh()
      await nav.back()
    } catch {
      failure = "Couldn't save the draft. Try again."
      leaving = false
    }
  }

  /** Send saved the schedule with the draft as its message; a task that hadn't started returns to the board. */
  async function scheduled(leaves: boolean) {
    refresh()
    if (!leaves || embedded) return
    leaving = true
    await nav.back()
  }

  function scheduleRemoved(prompt: string | undefined) {
    // A typed draft was saved before clearing; an empty composer gets the cancelled message back.
    composer?.restore(prompt)
    refresh()
  }

  async function closeSkills() {
    skillsShown = false
    await tick()
    composer?.focus()
  }

  const usable = () => active && !skillsShown
  const usableFull = () => !embedded && usable()
  useAppShortcut(AppShortcut.back, usableFull, () => void back())
  useAppShortcut(AppShortcut.sidebar, usableFull, () => setSidebarHidden(!nav.taskSidebarHidden))
  useAppShortcut(AppShortcut.terminal, () => usableFull() && (terminalShown || !terminalUnavailable), () => setTerminalShown(!terminalShown))
  useAppShortcut(AppShortcut.skills, () => active, () => { skillsShown ? void closeSkills() : openSkillsOn(null) })
</script>

<div class="task" data-testid="task-conversation" role="presentation" bind:clientWidth={viewWidth} ondropcapture={dropText} ondragover={dragOver}
  ondragstart={() => { draggingOwnText = true }} ondragend={() => { draggingOwnText = false }}>
  {#if embedded}
    <!-- The pane shows only the conversation. -->
  {:else if sidebarShownCollapsed}
    <aside class="rail" data-testid="task-sidebar-collapsed" aria-label="Task sidebar">
      <button type="button" class="tool" data-testid="show-task-sidebar-button" aria-label="Show sidebar"
        title={hint('Show sidebar', AppShortcut.sidebar)} onclick={() => setSidebarHidden(false)}>
        <PHIcon name="sidebar.left" size={14} />
      </button>
      {#if task}
        {#if pluginActive('changes')}{@render changes(true)}{/if}
        {#if transcript?.loaded}<PluginInlineSlot placement="conversationSidebar" taskID={task.id} props={pluginProps} actions={pluginActions} />{/if}
      {/if}
      <span class="grow"></span>
      {@render skillsButton()}
    </aside>
  {:else}
    <aside class="sidebar" data-testid="task-sidebar" aria-label="Task sidebar">
      <div class="sidebar-top">
        <button type="button" class="tool" data-testid="hide-task-sidebar-button" aria-label="Hide sidebar"
          title={hint('Hide sidebar', AppShortcut.sidebar)} onclick={() => setSidebarHidden(true)}>
          <PHIcon name="sidebar.left" size={14} />
        </button>
      </div>
      {#if task}
        <!-- Plugins lead the sidebar's sections, above the inline ones such as Changes. -->
        <div class="sidebar-plugins">
          <PluginSlot placement="conversationSidebar" taskID={task.id} props={pluginProps} actions={pluginActions}
            open={plugin => { openConversationPlugin = plugin }} add={startAuthoring} openPluginID={openConversationPlugin?.id} />
        </div>
        {#if pluginActive('changes')}{@render changes(false)}{/if}
        {#if transcript?.loaded}<PluginInlineSlot placement="conversationSidebar" taskID={task.id} props={pluginProps} actions={pluginActions} />{/if}
      {/if}
      <!-- sidebarCommandRow: quick actions, right-aligned along the sidebar's bottom. -->
      <div class="sidebar-bottom" data-testid="sidebar-command-row" role="group" aria-label="Task commands">
        {#if task}
          <PluginSlot placement="conversationToolbar" taskID={task.id} props={pluginProps} actions={pluginActions} axis="h"
            open={plugin => { openConversationPlugin = plugin }} add={startAuthoring} openPluginID={openConversationPlugin?.id} />
        {/if}
        {@render skillsButton()}
        {@render terminalButton()}
      </div>
    </aside>
  {/if}
  <div class="main">
    <!-- An open agent conversation covers this one, which then leaves the keyboard's and accessibility's reach (accessibilityHidden). -->
    <div class="covered" inert={!!transcript?.subagent}>
    {#if embedded && task}
      <div class="pane-tools">
        {#if !task.worktrees.length && task.status !== 'Done'}
          <RepositoryChips {task} {isNew} deferPicker readOnly={false} {pickerRequest}
            fail={message => { workspaceError = message }} changed={refresh} restoring={paths => { restoringPaths = paths }} />
        {/if}
        {@render skillsButton()}
      </div>
    {:else if !embedded}
    <header class="conversation-header" data-testid="conversation-header">
      <button type="button" class="back" data-testid="back-to-board-button" aria-label="Back to Kanban board"
        title={hint('Back to Kanban', AppShortcut.back)} disabled={leaving} onclick={() => void back()}>
        <PHIcon name="chevron.left" size={13} />
      </button>
      <div class="titles">
        <!-- TaskConversationTitle: selectable text, with no copy button. -->
        {#if task?.title === 'Generating title…'}
          <!-- The title the daemon is generating: a spinner beside the placeholder (task-title-generating). -->
          <span class="generating" data-testid="task-title-generating" role="status" aria-label="Generating title…">
            <span class="title-spinner" data-testid="task-title-generating-loader" role="progressbar" aria-label="Loading"></span>Generating title…
          </span>
        {:else}
          <h1 data-testid="conversation-title"><span class="title-text" data-testid="task-view-title">{task?.title ?? ''}</span></h1>
        {/if}
        {#if task}
          <!-- The status (task-header-status) and, beside it, the dependencies, which a recurring template doesn't have. -->
          <div class="status-row">
            <span class="status" data-testid="task-header-status"><i style:background={accents[task.status as Status] ?? accents.Backlog}></i><span data-testid="conversation-status">{task.status}</span></span>
            {#if task.schedule?.kind !== 'recurring'}<DependencyLinks {task} open={id => void nav.openTask(id)} />{/if}
          </div>
          {#if task.statusMessage}
            <span class="status-message" class:blocked={task.status === 'Blocked'} data-testid="task-status-message">{task.statusMessage}</span>
          {/if}
        {/if}
      </div>
      {#if failure}<span class="failure" role="alert">{failure}</span>{/if}
      {#if task && hasHeaderLinks && headerLinks}<div class="header-links"><AtomNode node={headerLinks.tree} /></div>{/if}
      {#if task}
        <RepositoryChips {task} {isNew} readOnly={task.status === 'Done'} {pickerRequest}
          fail={message => { workspaceError = message }} changed={refresh} restoring={paths => { restoringPaths = paths }} />
      {/if}
    </header>
    {/if}
    {#if task}
      <!-- A sidebar or composer entry's modal, sidebar or page plugin, over the conversation (pluginPresentation). -->
      <PluginPresentation bind:plugin={openConversationPlugin} taskID={task.id} props={pluginProps} actions={pluginActions}>
        <ArtifactsPanel taskID={task.id}>{@render conversationBody()}</ArtifactsPanel>
      </PluginPresentation>
    {:else}
      {@render conversationBody()}
    {/if}
    </div>
    {#if diffShown && selectedChange && task}
      <div class="diff-layer" transition:phFly={{ x: -60, speed: 'base' }}>
        <DiffOverlay taskID={task.id} entry={selectedChange} revision={workspaceRevision} close={() => { diffShown = false }}
          entryChanged={entry => { if (entry) selectedChange = entry }} />
      </div>
    {/if}
    {#if transcript?.subagent}
      <!-- An agent's read-only conversation covers this one, header included (subagentConversation). -->
      <div class="subagent-layer" transition:phFly={{ x: 60, speed: 'base' }}><SubagentPanel store={transcript} agent={transcript.subagent} /></div>
    {/if}
  </div>
  {#if terminalShown && terminal}
    <!-- The terminal floats over the conversation's right edge, so opening it never reflows the transcript or the composer. -->
    <div class="terminal-layer" style:width="{panelWidth}px" transition:phFly={{ x: panelWidth, speed: 'base' }}>
      <div class="terminal-border">
        <span class="terminal-rule"></span>
        <div class="terminal-handle"><AtomNode node={resizeHandle.tree} /></div>
      </div>
      <TerminalPanel session={terminal} close={() => setTerminalShown(false)} />
    </div>
  {/if}
  {#if skillsShown && task}
    <SkillsPage taskID={task.id} focus={skillsFocus} close={() => void closeSkills()}
      use={token => { skillsShown = false; void tick().then(() => composer?.useSkill(token)) }}
      fixTask={(id, prompt) => { skillsShown = false; queueFixPrompt(id, prompt); void nav.openTask(id) }} />
  {/if}
</div>

{#snippet conversationBody()}
  {#if additionalFolders.length}
    <!-- safetyNotice: the roots that aren't repository worktrees, read as their full paths. -->
    <div class="working-folders"><div class="working-folders-line" role="group" data-testid="working-folders-summary"
      aria-label={`Working in: ${additionalFolders.join(' · ')}`}>Working in: {additionalFolders.map(folderName).join(' · ')}</div></div>
  {/if}
  <div class="history" data-testid="conversation-history" bind:clientWidth={historyWidth} bind:this={history}>
    {#if task}<TodosOverlay todos={task.todos} layout={todosLayout} transcriptWidth={historyWidth} />{/if}
    {#if comments && history}<CommentLayer {comments} container={history} />{/if}
    {#if transcript}
      <Transcript store={transcript} provider={task?.provider} empty={emptyConversation} inset={todoInset} />
    {:else}
      {@render emptyConversation()}
    {/if}
  </div>
  <!-- The line between the conversation and the composer (conversationPanelBody's panelRule). -->
  <div class="composer-rule" data-testid="conversation-composer-rule"></div>
  {#if embedded && failure}<span class="workspace-error" role="alert">{failure}</span>{/if}
  {#if workspaceError}
    <span class="workspace-error" data-testid="codex-chat-error" role="alert"><PHIcon name="exclamationmark.triangle.fill" size={11} />{workspaceError}</span>
  {/if}
  {#if task}
    <Composer bind:this={composer} {task} {isNew} {transcript} active={active && !skillsShown} {scheduleHint} scheduled={leaves => void scheduled(leaves)}
      removed={scheduleRemoved} fail={message => { failure = message }} {showRepositoryPicker}
      openSkills={openSkillsOn} assistantLabel={label => { assistant = label }} pluginActions={composerPlugins} folderPrompt savesOnClose={embedded} />
  {/if}
{/snippet}

{#snippet composerPlugins()}
  <PluginSlot placement="composerActions" taskID={task!.id} props={pluginProps} actions={pluginActions} axis="h"
    open={plugin => { openConversationPlugin = plugin }} add={startAuthoring} openPluginID={openConversationPlugin?.id} />
{/snippet}

{#snippet changes(rail: boolean)}
  <ChangesSection taskID={task!.id} revision={workspaceRevision} {rail} open={openDiff} refresh={refreshWorkspace}
    openKey={diffShown && selectedChange ? entryKey(selectedChange) : undefined} />
{/snippet}

{#snippet terminalButton()}
  {@const disabled = terminalUnavailable !== undefined && !terminalShown}
  <button type="button" class="tool" class:active={terminalShown} data-testid="toggle-terminal-button"
    aria-label={terminalShown ? 'Hide terminal' : 'Open terminal'} data-accessibility-value={terminalShown ? 'Shown' : 'Hidden'} {disabled}
    title={hint(terminalUnavailable ?? (terminalShown ? 'Hide the terminal' : "Open a terminal in this task's worktree"), AppShortcut.terminal)}
    onclick={() => setTerminalShown(!terminalShown)}>
    <PHIcon name="terminal" size={12} />
  </button>
{/snippet}

{#snippet emptyConversation()}
  {#if !awaitingSelection}
  <!-- The conversation's empty state (TaskConversationTranscriptView). -->
  <div class="empty" data-testid="empty-conversation" role="group" aria-label="Empty conversation">
    <!-- emptyConversationPlaceholder: the repositories' names as its heading, then the add prompt or the provider's. -->
    <h2 class="repository-title" data-testid="empty-conversation-repository-title" aria-label={repositoryNames.length ? repositoryNames.join(' · ') : 'No repository selected'}>{repositoryNames.length ? repositoryNames.join(' · ') : 'No repository selected'}</h2>
    <div class="empty-space above"></div>
    <div class="empty-prompt" class:add={addsRepository}>
    {#if addsRepository}
      <button type="button" class="add-repository" data-testid="empty-conversation-add-repository-button" aria-label="Add repository"
        title="Add a repository" onclick={showRepositoryPicker}><PHIcon name="plus" size={18} color="var(--ph-color-accent)" /></button>
      <span class="add-caption" data-testid="empty-conversation-add-repository-caption">Add repositories to the task's context</span>
    {:else}
      <PHIcon name="bubble.left.and.bubble.right" size={30} color="var(--ph-color-theme-accent)" label="Conversation" />
      <span data-testid="model-prompt" aria-label={`Send a message to ${assistant || provider}.`}>Send a message to {assistant || provider}.</span>
    {/if}
    </div>
    <div class="empty-space"></div>
  </div>
  {/if}
{/snippet}

{#snippet skillsButton()}
  <button type="button" class="tool" class:active={skillsShown} data-testid="open-skills-button" aria-label="Skills"
    title={hint('Skills, Rules & MCP', AppShortcut.skills)} onclick={() => openSkillsOn(null)}>
    <PHIcon name="sparkles" size={13} />
  </button>
{/snippet}

<style>
  .pane-tools { display: flex; align-items: center; justify-content: flex-end; gap: 8px; padding: 4px 12px; }
  .task { position: absolute; inset: 0; display: flex; background: var(--ph-color-window); }
  .sidebar, .rail {
    box-sizing: border-box; flex-shrink: 0; display: flex; flex-direction: column;
    background: color-mix(in srgb, var(--ph-color-panel) 62%, transparent);
    box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); margin-right: 1px;
  }
  .sidebar { width: 232px; }
  .rail { width: 38px; align-items: center; padding: 10px 0; }
  .sidebar-top { display: flex; padding: 12px 10px 5px; box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); }
  .sidebar-bottom { margin-top: auto; display: flex; justify-content: flex-end; gap: 4px; padding: 6px 10px; box-shadow: 0 -1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); }
  .grow { flex: 1 1 auto; }
  .sidebar-plugins { display: flex; flex-direction: column; padding: 8px 10px 0; }
  .sidebar-plugins:empty { display: none; }
  .tool {
    display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-secondary); cursor: default;
  }
  .tool:hover { background: var(--ph-hover-fill); }
  .tool.active { color: var(--ph-color-theme-accent); background: color-mix(in srgb, var(--ph-color-theme-accent) 12%, transparent); }
  .tool:disabled { opacity: 0.35; }
  .tool:disabled:hover { background: none; }
  .diff-layer { position: absolute; inset: 0; z-index: 3; display: flex; }
  .subagent-layer { position: absolute; inset: 0; z-index: 4; display: flex; }
  .terminal-layer {
    position: absolute; top: 0; right: 0; bottom: 0; z-index: 4; display: flex;
    box-shadow: -4px 0 12px rgb(0 0 0 / 0.22);
  }
  /* The panel's left border: a one-point rule with the 17-point resize strip centred on it. */
  .terminal-border { position: relative; width: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 8%, transparent); }
  .terminal-rule { display: none; }
  .terminal-handle { position: absolute; top: 0; bottom: 0; left: -8px; width: 17px; display: flex; z-index: 1; }
  .terminal-handle > :global(*) { flex: 1 1 auto; }
  .main { position: relative; flex: 1 1 auto; min-width: 0; display: flex; flex-direction: column; }
  .covered { display: contents; }
  /* The line under it is the shadow, which the margin gives its point of room (panelRule). */
  .conversation-header {
    margin-bottom: 1px; display: flex; align-items: center; gap: 12px; padding: 15px 26px; flex-shrink: 0;
    background: color-mix(in srgb, var(--ph-color-window) 96%, transparent);
    box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  .back {
    display: inline-flex; align-items: center; justify-content: center; width: 28px; height: 28px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-primary); cursor: default;
  }
  .back:hover { background: var(--ph-hover-fill); }
  .titles { display: flex; flex-direction: column; gap: 4px; min-width: 0; flex: 1 1 auto; }
  .generating { display: inline-flex; align-items: center; gap: 7px; font: 13px var(--ph-font-system); color: var(--ph-color-primary); }
  .title-spinner {
    width: 10px; height: 10px; border-radius: 50%; border: 2px solid color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    border-top-color: var(--ph-color-secondary); animation: title-spin 0.9s linear infinite;
  }
  @keyframes title-spin { to { transform: rotate(360deg); } }
  @media (prefers-reduced-motion: reduce) { .title-spinner { animation: none; } }
  .title-text { user-select: text; -webkit-user-select: text; cursor: text; }
  /* emptyConversationPlaceholder: at least 280 points, the room left split evenly above and below the prompt.
     Its 38-point padding adds to the transcript's 24. */
  .empty { min-height: 280px; margin: 62px 30px; display: flex; flex-direction: column; align-items: center; }
  .empty-space { flex: 1 0 0; min-height: 28px; }
  .empty-space.above { min-height: 58px; }
  .empty-prompt { display: flex; flex-direction: column; align-items: center; gap: 14px; }
  .empty-prompt.add { gap: 12px; }
  .working-folders { display: flex; justify-content: center; padding: 12px 28px 0; }
  .working-folders-line { width: 100%; max-width: 820px; font: 10px var(--ph-font-system); color: var(--ph-color-secondary); display: -webkit-box; -webkit-line-clamp: 2; line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; user-select: text; }
  .repository-title { color: light-dark(#2E4FAD, var(--ph-color-orange)); margin: 0; font: 700 30px var(--ph-font-system); text-align: center; display: -webkit-box; -webkit-line-clamp: 2; line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; }
  .add-repository {
    display: inline-flex; align-items: center; justify-content: center; width: 44px; height: 44px; border-radius: 50%; cursor: default;
    background: color-mix(in srgb, var(--ph-color-accent) 14%, transparent); border: 1px solid color-mix(in srgb, var(--ph-color-accent) 22%, transparent);
    transition: background-color 0.12s ease-out, border-color 0.12s ease-out;
  }
  .add-repository:hover { background: color-mix(in srgb, var(--ph-color-accent) 24%, transparent); border-color: color-mix(in srgb, var(--ph-color-accent) 40%, transparent); }
  .add-caption { font-size: 13px; font-weight: 500; color: var(--ph-color-secondary); text-align: center; }
  .header-links { display: flex; flex-shrink: 0; }
  .workspace-error { display: flex; align-items: center; gap: 6px; padding: 6px 26px 0; font-size: 11px; font-weight: 500; color: var(--ph-color-red); }
  h1 { margin: 0; font: 600 14px var(--ph-font-system); color: var(--ph-color-primary); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .status-row { display: flex; align-items: center; gap: 14px; }
  .status { display: inline-flex; align-items: center; gap: 6px; font-size: 11px; font-weight: 500; color: var(--ph-color-secondary); }
  .status i { width: 6px; height: 6px; border-radius: 50%; }
  .status-message { font-size: 10px; color: var(--ph-color-secondary); display: -webkit-box; -webkit-line-clamp: 3; line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; }
  .status-message.blocked { color: var(--ph-color-red); }
  .failure { font-size: 12px; color: var(--ph-control-red); }
  .history { position: relative; flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; justify-content: center;
    font-size: 14px; font-weight: 500; color: var(--ph-color-secondary); }
  .composer-rule { height: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 7%, transparent); }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>

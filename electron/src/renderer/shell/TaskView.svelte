<!--
  A task's conversation over the board (TaskConversationView's frame): the 232-point task sidebar,
  which Control-Command-S folds into a 38-point rail; the header with Back to Kanban (Command-[),
  the title and the status; the conversation; and the composer. A new task focuses its composer.
  Back saves the composer's draft as the task's unsent prompt and silently discards a new task
  nobody added work to, as the native saveAndBack does, then shows the board again. Skills,
  Rules & MCP (Shift-Command-K) opens over the conversation and returns focus to the composer
  when it closes. The history, the composer's controls and the sidebar's panels belong to the
  conversation ports; `active` is false while a page covers the view, which turns its shortcuts off.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte'
  import type { Task } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import type { Navigation } from './navigation.svelte'
  import { AppShortcut, hint, useAppShortcut } from './shortcuts'
  import SkillsPage from './SkillsPage.svelte'
  import ComposerSchedule from './ComposerSchedule.svelte'
  import DependencyLinks from './DependencyLinks.svelte'
  import { accents, type Status } from './board/model'
  import Transcript from '../conversation/Transcript.svelte'
  import { transcriptFor } from '../conversation/store.svelte'
  import TodosOverlay from '../conversation/TodosOverlay.svelte'
  import CommentLayer from '../conversation/CommentLayer.svelte'
  import { CommentState, setComments } from '../conversation/commentState.svelte'
  import ArtifactsPanel from '../panels/ArtifactsPanel.svelte'
  import { todosClearance, transcriptInset } from '../conversation/todos'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setLinkOpener } from '../atoms/common'
  import RepositoryChips from './repositories/RepositoryChips.svelte'
  import { folderName, headerPullRequestLinksTree, standardPath, unplacedPullRequests } from './repositories/model'

  let { nav, task, isNew, active, refresh, scheduleHint }: {
    nav: Navigation; task: Task | undefined; isNew: boolean; active: boolean; refresh: () => void; scheduleHint?: 'recurring'
  } = $props()

  const providers: Record<string, string> = { codex: 'Codex', claude: 'Claude', opencode: 'OpenCode' }
  const provider = $derived(providers[task?.provider ?? ''] ?? 'the agent')
  // The draft starts from the task's unsent draft, read once as the view opens; a saved prompt
  // that was sent is not a draft (ConversationStateHandling).
  const draftOf = (record: Task | undefined) => record?.hasUnsentDraft ? record.savedPrompt ?? '' : ''
  // svelte-ignore state_referenced_locally
  const saved = draftOf(task)
  let draft = $state(saved)
  // The draft the store holds, so Back saves only what changed since (a schedule saves it too).
  let stored = $state(saved)
  let composer: HTMLTextAreaElement | undefined = $state()
  let skillsShown = $state(false)
  let leaving = $state(false)
  let failure = $state('')
  // A repository, folder or pull request change that failed (TaskConversationView.errorMessage).
  let workspaceError = $state('')
  let pickerRequest = $state(0)
  // Folders among the task's roots that are Git repositories: the empty heading names them.
  let gitRoots = $state<string[]>([])
  let restoringPaths = $state<string[]>([])
  $effect(() => {
    const roots = task?.worktrees.length ? [] : task?.workspaceRoots ?? []
    if (!roots.length) { gitRoots = []; return }
    void window.playhouse.gitFolders(roots).then(found => { gitRoots = found })
  })
  /** emptyConversationRepositoryNames: the task's repositories, else its roots that are repositories. */
  const repositoryNames = $derived(task?.worktrees.length ? task.worktrees.map(record => folderName(record.repositoryPath))
    : restoringPaths.length ? restoringPaths.map(folderName) : gitRoots.map(folderName))
  /** safetyNotice: the task's roots that aren't one of its repository worktrees, in root order. */
  const additionalFolders = $derived((task?.workspaceRoots ?? []).filter(root => !task?.worktrees.some(record => standardPath(record.worktreePath) === standardPath(root))))
  // The todo list's room beside the transcript: the rows move right only as far as they must.
  let historyWidth = $state(0)
  const todoInset = $derived(task?.todos.length ? transcriptInset(todosClearance, historyWidth) : 0)
  const headerLinks = $derived(task ? headerPullRequestLinksTree(unplacedPullRequests(task)) : undefined)
  const hasHeaderLinks = $derived(task ? unplacedPullRequests(task).length > 0 : false)
  setDispatch((node, event, value) => headerLinks?.builder.dispatch(node, event, value))
  setLinkOpener(url => void window.playhouse.openExternal(url))

  // The conversation's history, read from the daemon's store a page at a time and kept current
  // by its events; a brand-new task has none, so it shows its empty state at once (no read).
  // svelte-ignore state_referenced_locally
  const transcript = task && !isNew ? transcriptFor(task.id) : undefined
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
  // A draft saved elsewhere replaces the composer's unless the reader has typed, as the native
  // view follows its task model: from the board's refreshed record, or the record the opening
  // read reconciled (ConversationStateHandling).
  function adoptSavedPrompt(prompt: string | undefined) {
    if (prompt === undefined || draft !== stored || prompt === stored) return
    draft = prompt
    stored = prompt
  }
  // svelte-ignore state_referenced_locally
  const taskAtOpen = transcript?.task
  $effect(() => {
    const reconciled = transcript?.task
    if (reconciled && reconciled !== taskAtOpen) adoptSavedPrompt(draftOf(reconciled))
  })
  // svelte-ignore state_referenced_locally
  let boardPrompt = draftOf(task)
  $effect(() => {
    const prompt = draftOf(task)
    if (prompt === boardPrompt) return
    boardPrompt = prompt
    adoptSavedPrompt(prompt)
  })

  onMount(() => {
    if (isNew) composer?.focus()
    const stop = window.playhouse.onChange(() => transcript?.storeChanged())
    return () => {
      stop()
      comments?.dispose()
      transcript?.close()
    }
  })

  async function back() {
    if (leaving || !task) return
    leaving = true
    failure = ''
    try {
      if (draft !== stored) await window.playhouse.saveDraft(task.id, draft)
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
    stored = draft
    refresh()
    if (!leaves) return
    leaving = true
    await nav.back()
  }

  function scheduleRemoved(prompt: string | undefined) {
    // A typed draft was saved before clearing; an empty composer gets the cancelled message back.
    if (draft.trim()) stored = draft
    else if (prompt) { draft = prompt; stored = prompt }
    refresh()
  }

  async function closeSkills() {
    skillsShown = false
    await tick()
    composer?.focus()
  }

  const usable = () => active && !skillsShown
  useAppShortcut(AppShortcut.back, usable, () => void back())
  useAppShortcut(AppShortcut.sidebar, usable, () => { nav.taskSidebarHidden = !nav.taskSidebarHidden })
  useAppShortcut(AppShortcut.skills, () => active, () => { skillsShown ? void closeSkills() : (skillsShown = true) })
</script>

<div class="task" data-testid="task-conversation">
  {#if nav.taskSidebarHidden}
    <aside class="rail" data-testid="task-sidebar-collapsed" aria-label="Task sidebar">
      <button type="button" class="tool" data-testid="show-task-sidebar-button" aria-label="Show sidebar"
        title={hint('Show sidebar', AppShortcut.sidebar)} onclick={() => { nav.taskSidebarHidden = false }}>
        <PHIcon name="sidebar.left" size={14} />
      </button>
      <span class="grow"></span>
      {@render skillsButton()}
    </aside>
  {:else}
    <aside class="sidebar" data-testid="task-sidebar" aria-label="Task sidebar">
      <div class="sidebar-top">
        <button type="button" class="tool" data-testid="hide-task-sidebar-button" aria-label="Hide sidebar"
          title={hint('Hide sidebar', AppShortcut.sidebar)} onclick={() => { nav.taskSidebarHidden = true }}>
          <PHIcon name="sidebar.left" size={14} />
        </button>
      </div>
      <span class="grow"></span>
      <div class="sidebar-bottom">{@render skillsButton()}</div>
    </aside>
  {/if}
  <div class="main">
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
    {#if task}
      <ArtifactsPanel taskID={task.id}>{@render conversationBody()}</ArtifactsPanel>
    {:else}
      {@render conversationBody()}
    {/if}
  </div>
  {#if skillsShown}<SkillsPage close={() => void closeSkills()} />{/if}
</div>

{#snippet conversationBody()}
{#if additionalFolders.length}
    <!-- safetyNotice: the roots that aren't repository worktrees, read as their full paths. -->
    <div class="working-folders"><div class="working-folders-line" role="group" data-testid="working-folders-summary"
      aria-label={`Working in: ${additionalFolders.join(' · ')}`}>Working in: {additionalFolders.map(folderName).join(' · ')}</div></div>
  {/if}
  <div class="history" data-testid="conversation-history" bind:clientWidth={historyWidth} bind:this={history}>
    {#if task}<TodosOverlay todos={task.todos} />{/if}
    {#if comments && history}<CommentLayer {comments} container={history} />{/if}
    {#if transcript}
      <Transcript store={transcript} provider={task?.provider} empty={emptyConversation} inset={todoInset} />
    {:else}
      {@render emptyConversation()}
    {/if}
  </div>
  {#if workspaceError}
    <span class="workspace-error" data-testid="codex-chat-error" role="alert"><PHIcon name="exclamationmark.triangle.fill" size={11} />{workspaceError}</span>
  {/if}
  <div class="composer-row">
    <div class="composer">
      {#if comments?.unsent.length}
        <!-- The unsent comments' chip (pending-comment-count) with its Discard comments badge. -->
        <div class="comment-chips">
          <span class="comment-chip" data-testid="pending-comment-count">
            <PHIcon name="text.bubble" size={13} />{comments.unsent.length} comment{comments.unsent.length === 1 ? '' : 's'}
            <button type="button" class="discard-comments" data-testid="discard-pending-comments-button" aria-label="Discard comments"
              title="Discard comments" onclick={() => comments.discardAll()}><PHIcon name="xmark.circle.fill" size={14} /></button>
          </span>
        </div>
      {/if}
      <textarea bind:this={composer} bind:value={draft} id="message-composer" data-testid="message-composer"
        aria-label="Message" placeholder="Message..." rows="2"></textarea>
      {#if task}
        <div class="composer-controls">
          <ComposerSchedule {task} {draft} {scheduleHint} scheduled={leaves => void scheduled(leaves)} removed={scheduleRemoved}
            fail={message => { failure = message }} />
        </div>
      {/if}
    </div>
  </div>
{/snippet}

{#snippet emptyConversation()}
  <!-- The conversation's empty state (TaskConversationTranscriptView). -->
  <div class="empty" data-testid="empty-conversation" role="group" aria-label="Empty conversation">
    <!-- emptyConversationPlaceholder: the repositories' names as its heading, then the add prompt or the provider's. -->
    <h2 class="repository-title" data-testid="empty-conversation-repository-title" aria-label={repositoryNames.length ? repositoryNames.join(' · ') : 'No repository selected'}>{repositoryNames.length ? repositoryNames.join(' · ') : 'No repository selected'}</h2>
    {#if !repositoryNames.length && task?.status !== 'Done'}
      <button type="button" class="add-repository" data-testid="empty-conversation-add-repository-button" aria-label="Add repository"
        title="Add a repository" onclick={() => { pickerRequest += 1 }}><PHIcon name="plus" size={18} color="var(--ph-color-accent)" /></button>
      <span class="add-caption" data-testid="empty-conversation-add-repository-caption">Add repositories to the task's context</span>
    {:else}
      <PHIcon name="bubble.left.and.bubble.right" size={30} color="var(--ph-color-theme-accent)" label="Conversation" />
      <span>Send a message to {provider}.</span>
    {/if}
  </div>
{/snippet}

{#snippet skillsButton()}
  <button type="button" class="tool" class:active={skillsShown} data-testid="open-skills-button" aria-label="Skills"
    title={hint('Skills, Rules & MCP', AppShortcut.skills)} onclick={() => { skillsShown = true }}>
    <PHIcon name="sparkles" size={13} />
  </button>
{/snippet}

<style>
  .task { position: absolute; inset: 0; display: flex; background: var(--ph-color-window); }
  .sidebar, .rail {
    box-sizing: border-box; flex-shrink: 0; display: flex; flex-direction: column;
    background: color-mix(in srgb, var(--ph-color-panel) 62%, transparent);
    box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); margin-right: 1px;
  }
  .sidebar { width: 232px; }
  .rail { width: 38px; align-items: center; padding: 10px 0; }
  .sidebar-top { display: flex; padding: 12px 10px; box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); }
  .sidebar-bottom { display: flex; justify-content: flex-end; padding: 10px; box-shadow: 0 -1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); }
  .grow { flex: 1 1 auto; }
  .tool {
    display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-secondary); cursor: default;
  }
  .tool:hover { background: var(--ph-hover-fill); }
  .tool.active { color: var(--ph-color-theme-accent); background: color-mix(in srgb, var(--ph-color-theme-accent) 12%, transparent); }
  .main { position: relative; flex: 1 1 auto; min-width: 0; display: flex; flex-direction: column; }
  .conversation-header {
    display: flex; align-items: center; gap: 12px; padding: 15px 26px; flex-shrink: 0;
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
  .empty { display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 38px 30px; }
  .working-folders { display: flex; justify-content: center; padding: 12px 28px 0; }
  .working-folders-line { width: 100%; max-width: 820px; font: 10px var(--ph-font-system); color: var(--ph-color-secondary); display: -webkit-box; -webkit-line-clamp: 2; line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; user-select: text; }
  .repository-title { color: light-dark(#2E4FAD, var(--ph-color-orange)); margin: 0 0 46px; font: 700 30px var(--ph-font-system); text-align: center; display: -webkit-box; -webkit-line-clamp: 2; line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; }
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
  .comment-chips { display: flex; gap: 8px; padding-bottom: 10px; }
  .comment-chip {
    position: relative; display: inline-flex; align-items: center; gap: 6px; padding: 8px 12px; border-radius: 13px;
    background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent); box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 8%, transparent);
    font-size: 13px; font-weight: 500; color: color-mix(in srgb, var(--ph-color-primary) 82%, transparent);
  }
  .discard-comments {
    all: unset; position: absolute; top: -6px; right: -6px; display: inline-flex; color: rgb(0 0 0 / 0.7); cursor: default;
    border-radius: 50%; background: white;
  }
  .discard-comments:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .composer-controls { display: flex; justify-content: flex-end; padding-top: 8px; }
  .failure { font-size: 12px; color: var(--ph-control-red); }
  .history { position: relative; flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; justify-content: center;
    font-size: 14px; font-weight: 500; color: var(--ph-color-secondary); }
  .composer-row { display: flex; justify-content: center; padding: 16px 26px 22px; box-shadow: 0 -1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); }
  .composer {
    box-sizing: border-box; width: min(764px, 100%); padding: 12px 16px; border-radius: 16px;
    background: var(--ph-color-panel); box-shadow: inset 0 0 0 1px light-dark(rgb(0 0 0 / 0.1), rgb(255 255 255 / 0.1));
  }
  textarea {
    box-sizing: border-box; width: 100%; min-height: 44px; max-height: 240px; resize: none; border: none; outline: none; padding: 0;
    background: transparent; color: var(--ph-color-primary); font: 14px var(--ph-font-system); line-height: 20px; field-sizing: content;
  }
  textarea::placeholder { color: var(--ph-color-tertiary); }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>

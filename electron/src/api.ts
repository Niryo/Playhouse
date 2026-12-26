/** A task's live progress report, as the agent publishes it (task progress publish/custom). */
export type TaskProgress = { label: string; detail?: string; type?: string }
/**
 * A board task: the fields the board's cards, the Done archive and the conversation shell read
 * (BoardTaskRecord, narrowed). Dates are ISO 8601 strings.
 */
export type Task = {
  id: string; title: string; status: string; savedPrompt?: string; provider?: string
  /** savedPrompt is the composer's unsent draft rather than the last sent prompt. */
  hasUnsentDraft?: boolean
  /** The Codex thread the task's conversation runs on, which a Goal the daemon observes names. */
  codexThreadID?: string
  statusMessage?: string
  progress?: TaskProgress
  createdAt?: string
  /** When the current In Progress stretch began. */
  inProgressStartedAt?: string
  /** Seconds the task spent In Progress in earlier stretches. */
  totalInProgressSeconds: number
  /** A Backlog task that hasn't started: its card offers the Send arrow (BoardTask.offersBacklogStart). */
  offersBacklogStart: boolean
  /** A one-time schedule's run time, which the card shows as a relative badge. */
  scheduledAt?: string
  /** The pull requests the task linked, which its Done archive row links to. */
  pullRequests: { number: number; url: string }[]
  /** The epic the task belongs to (BoardTaskRecord.epicID). */
  epicID?: string
  /** The task's labels, in the order they were added. */
  labelIDs: string[]
  /** The tasks this one waits for, in the order they were added. */
  dependencyIDs: string[]
  schedule?: Schedule
  /** The repositories the task works in, by folder name (the Scheduled Tasks row lists them). */
  repositories: string[]
  /** The task has a conversation (ComposerSchedule.isExistingConversation): it schedules one-time messages only. */
  existingConversation: boolean
  /** The task's worktrees, in its order (RepositoryWorktreeRecord), and those it retired (a renewal's, a removed one's). */
  worktrees: Worktree[]
  pastWorktrees: Worktree[]
  /** Pull requests linked by URL alone, with no worktree (LinkedPullRequestRecord). */
  linkedPullRequests: LinkedPullRequest[]
  /** The folders the next turn works in, the first its working directory. */
  workspaceRoots: string[]
  /** A recurring schedule's run: it inherits its template's pull request mode. */
  scheduleSourceTaskID?: string
  /** The agent's todos (task todo), in list order, which float beside the conversation. */
  todos: TaskTodo[]
  /** Unsent review comments saved with the draft (task comments). */
  pendingCommentCount: number
}
/** A checkpoint the task's agent keeps with `task todo` (TaskTodo); its ID is a short per-task number. */
export type TaskTodo = { id: number; title: string; status: 'pending' | 'in_progress' | 'completed' | 'cancelled' }
/** A task's worktree of a repository (RepositoryWorktreeRecord). A pending one waits for the next turn to create it. */
export type Worktree = {
  repositoryPath: string; worktreePath: string; branch: string; branchFrom: string; mergeTarget?: string
  isPending: boolean
  pullRequestNumber?: number; pullRequestURL?: string
  isPullRequestMerged: boolean; isPullRequestClosed: boolean
  /** A started worktree with no open or merged pull request that isn't known to be unchanged. */
  awaitsPullRequest: boolean
}
/** A pull request linked by URL alone: `repository` is GitHub's "owner/name". */
export type LinkedPullRequest = { number: number; url: string; repository: string; merged: boolean; closed: boolean; problem?: string }
/** One pull request as `task pr status` probes it (PullRequestReviewState, narrowed). */
export type PullRequestState = {
  repositoryPath: string; worktreePath: string; number: number; url?: string
  merged: boolean; closed: boolean; hasConflicts: boolean
  headRefOid?: string; localHeadOid?: string
  health: 'green' | 'red' | 'pending' | 'merged' | 'closed'
  linkOnly?: boolean; problem?: string
}
/** What the repository picker and the New Task restore read from the settings. */
export type WorkspaceSettings = { parentFolder?: string; lastSelectedRepositories: string[] }
/** A worktree a repository operation names: its repository, and its path or branch among several. */
export type WorktreeSelector = { repositoryPath: string; worktreePath?: string; worktreeBranch?: string }
/**
 * The task's repository, worktree, folder and pull request operations, each a bridge command the
 * CLI also runs (task repository …, task roots set, task pr …, settings set-parent).
 */
export type WorkspaceOperation =
  | { op: 'repository.select' | 'repository.replace'; taskID: string; repositoryPaths: string[] }
  /** A new task restoring the saved selection: those whose folder is still a Git repository. */
  | { op: 'repository.restore'; taskID: string; repositoryPaths: string[] }
  | { op: 'repository.remove'; taskID: string; worktree: WorktreeSelector; allWorktrees?: boolean }
  | { op: 'repository.resolve' | 'repository.renew'; taskID: string; worktree: WorktreeSelector }
  | { op: 'repository.edit'; taskID: string; worktree: WorktreeSelector; branch: string; branchFrom: string; mergeTarget?: string }
  | { op: 'repository.add-worktree'; taskID: string; repositoryPath: string; branch?: string }
  | { op: 'roots.set'; taskID: string; roots: string[] }
  | { op: 'pr.create' | 'pr.sync'; taskID: string }
  | { op: 'pr.mode'; taskID: string; mode: PullRequestMode }
  | { op: 'settings.set-parent'; path: string }
/** The built-in pull request plugins' card state: saved modes by task ID, and which plugins are enabled. */
export type PullRequestPlugins = { modes: Record<string, string>; modeEnabled: boolean; linksEnabled: boolean }

/** The pull request mode pill's modes (PullRequestMode): Green is stored as autopilot. */
export type PullRequestMode = 'manual' | 'pr' | 'autopilot' | 'merge'
/** A task's schedule (TaskScheduleRecord). */
export type Schedule = {
  kind: 'once' | 'recurring'
  scheduledAt?: string
  /** Every day at 09:00, or Once. */
  summary: string
  prompt?: string
  paused: boolean
  lastRunTaskID?: string
  recurrence?: Recurrence
}
export type Recurrence = { preset: 'hourly' | 'daily' | 'weekdays' | 'weekly'; hour: number; minute: number; weekday?: number }
/** An epic's or a label's member (EpicTaskRecord). */
export type MemberTask = { id: string; title: string; status: string }
/** An epic as epic list reports it (BoardEpicRecord). */
export type Epic = {
  id: string; title: string; color: string; isExpanded: boolean
  progress: { waiting: number; started: number; done: number }
  tasks: MemberTask[]
}
/** A board label (BoardLabelRecord). */
export type Label = { id: string; name: string; color: string; tasks: MemberTask[] }
/** What the composer's schedule hint saves (schedule set); without a prompt it moves a saved schedule. */
export type ScheduleRequest =
  | { kind: 'once'; at: string; prompt?: string }
  | { kind: 'recurring'; title: string; repeat: Recurrence['preset']; time: string; minute: number; weekday?: number; prompt?: string }
/**
 * The board's organizing operations, each a bridge command the CLI also runs: epic and label
 * changes, a task's dependencies and its schedule.
 */
export type Organize =
  | { op: 'epic.create'; title: string; taskIDs: string[] }
  | { op: 'epic.rename'; epicID: string; title: string }
  | { op: 'epic.add' | 'epic.remove'; epicID: string; taskIDs: string[] }
  | { op: 'epic.expand' | 'epic.collapse' | 'epic.done'; epicID: string }
  | { op: 'epic.delete'; epicID: string; deleteTasks: boolean }
  | { op: 'label.create'; name: string; taskIDs: string[] }
  | { op: 'label.add' | 'label.remove'; labelID: string; taskIDs: string[] }
  | { op: 'task.dependency.add'; taskID: string; dependencyIDs: string[] }
  | { op: 'schedule.set'; taskID: string; schedule: ScheduleRequest }
  | { op: 'schedule.clear' | 'schedule.pause' | 'schedule.resume' | 'schedule.run-now'; taskID: string }
export type Settings = { appearance: 'dark' | 'light' }
/** A board operation's result: its value, or the daemon's error for the board to show. */
export type Outcome<T> = { ok: true; value: T } | { ok: false; message: string; code?: string; reason?: string }
/** What a move to Done may override once the user confirmed it: an unmerged pull request, uncommitted changes. */
export type MoveOptions = { allowUnmergedPullRequests?: boolean; allowDiscardingUncommittedChanges?: boolean }
/** An SF Symbol rendered by Electron main on macOS, as a template PNG data URL at its natural size. */
export type SymbolImage = { url: string; width: number; height: number }
/** A catalog page's tree as plugin.render reports it (see renderer/atoms/types.ts). */
export type CatalogRender = {
  atoms: string[]; containerAtoms: string[]; tree: unknown; errors: string[]
  commits: { step: string; number: number; ops: string[]; touchedNodes: number[] }[]; log: string[]
}
/** A model call's tokens, as the daemon encodes ConversationTokenUsage (its total is computed). */
export type TokenUsage = { inputTokens: number; outputTokens: number; cacheReadTokens: number; cacheCreationTokens: number }
/** A transcript message (ConversationMessage), narrowed to what the transcript draws. */
export type ConversationMessage = {
  id: string; role: 'user' | 'assistant'; text: string; createdAt?: string
  /** What the transcript shows (the daemon's presentation): the text, and who sent an automatic message. */
  display: { text: string; automaticSender?: string }
  imageDataURLs: string[]; imagesDeferred: boolean
  phase?: string; turnID?: string; timelineOrder?: number; provider?: string; modelID?: string; submittedMode?: string
  turnTokenUsage?: TokenUsage; callTokenUsage?: { usage: TokenUsage; calls: number }
}
/** A tool call, compaction or subagent (ConversationActivity), narrowed. */
export type ConversationActivity = {
  id: string; title: string; detail: string; status: string
  childThreadID?: string; agentPath?: string; model?: string; reasoningEffort?: string
  toolKind?: string; server?: string; tool?: string; durationMs?: number; startedAt?: string
  isContextCompaction: boolean; turnID?: string; timelineOrder?: number
  backgroundTaskSummary?: string; summary?: string; input?: string; output?: string
  /** A note the provider runtime added about the result (Claude Code shrinking an image), shown as a caption. */
  resultNote?: string; afterMessageID?: string
  compaction?: { trigger: string; preTokens?: number; postTokens?: number }
  callTokenUsage?: { usage: TokenUsage; calls: number }
  /** A history summary standing for a group of calls the read left out (ConversationToolCallGroup). */
  deferredToolCalls?: { count: number; lastID: string; usesTimelineOrder: boolean }
}
/** A page of history (ConversationHistory), newest page first on open. */
export type ConversationPage = {
  messages: ConversationMessage[]
  /** The latest turn's calls. */
  activities: ConversationActivity[]
  /** Every returned turn's calls, each after the message it followed. */
  timelineActivities: ConversationActivity[]
  toolCallCounts: Record<string, number>
  omittedActivityCount: number
  providerBoundaries: { id: string; provider: string; afterMessageID?: string }[]
  /** Messages before and after this page; undefined when the page is the whole conversation. */
  earlierMessageCount?: number; laterMessageCount?: number
  /** The task as the read reconciled it, when asked for (includeTask). */
  task?: Task
}
/** `page` reads forward from a standalone chat page's first message (a jump to that page). */
export type HistoryRequest = { limit?: number; before?: string; after?: string; page?: string; includeTask?: boolean }
/** A live turn update (ConversationUpdate) a window watching the task receives. */
export type ConversationEvent = {
  type: string; text?: string; itemID?: string; phase?: string; message?: string; taskStatus?: string
  activity?: ConversationActivity; imageDataURLs?: string[]
}
/** The daemon's turn state a transcript follows (ConversationRuntimeSnapshot), keyed by task ID. */
export type ConversationRuntime = {
  /** Counts the daemon connections the state came over: a new one may have missed changes. */
  connection: number
  activeTaskIDs: string[]
  conversationRevisions: Record<string, number>
  unstreamedHistoryRevisions: Record<string, number>
  /** The Codex Goals the daemon observes, and counts of the turns they started and finished. */
  goal: { observedThreadIDs: string[]; turnRevision: number; turnCompletedRevision: number }
  /** Each running turn's generation by task ID: an artifact declared in it shows Generating. */
  activeTurnGenerations: Record<string, string>
}
export type ArtifactFormat = 'pdf' | 'html' | 'mp4'
/**
 * A deliverable the conversation's agent declared (ConversationArtifact): its tab's title and
 * format, the turn that declared it, and the revision of its published preview, if any.
 */
export type Artifact = { id: string; title: string; format: ArtifactFormat; turnGeneration?: string; published: boolean; revision?: string }
/**
 * A comment on selected conversation text (ConversationAnnotation): its message, the blocks and
 * UTF-16 offsets of the selection in their shown text, the text, the comment, and whether it is
 * still unsent.
 */
export type CommentSource = { messageID: string; blockID: number; startOffset: number; endBlockID: number; endOffset: number }
export type Annotation = CommentSource & { id: string; text: string; comment: string; pending: boolean }

/** A side chat saved on a task (SavedSideChat): the selection it is about and every exchange. */
export type SideChat = {
  id: string; provider: string; modelID?: string; effort?: string; selectedText: string; source?: CommentSource
  messages: { isUser: boolean; text: string }[]; createdAt?: string
}
export type SideChatRequest = {
  taskID: string; message: string; sideChatID?: string; selection?: string; source?: CommentSource; model?: string; effort?: string
}

/** A standalone chat page (StandaloneChatPage). */
export type ChatPage = { id: string; title: string; summary?: string; createdAt?: string; closedAt?: string; messageCount: number }
/** A parallel page beside the standalone chat (ParallelChatBubble). */
export type ChatBubble = { id: string; chatID: string; prompt: string; createdAt?: string; anchorTurnID?: string; isRunning: boolean }

export interface Bridge {
  /** process.platform of the window's machine. */
  platform: string
  /** The board's tasks: every column but Done, newest first. */
  tasks(): Promise<Task[]>
  /** A page of Done tasks, newest first, for the Done archive. */
  doneTasks(offset: number, limit: number): Promise<Task[]>
  /** Searches the Done archive by title or by conversation content. */
  searchArchive(query: string, scope: 'titles' | 'content'): Promise<Outcome<Task[]>>
  /** New Task: creates the empty pending Untitled task the conversation opens on. */
  newTask(): Promise<Outcome<Task>>
  /** Saves the composer draft as the task's unsent prompt. */
  saveDraft(taskID: string, prompt: string): Promise<Task>
  /** Discards a pending new task if it is still empty; reports whether it did. */
  discardIfEmpty(taskID: string): Promise<boolean>
  /** Moves a card to Review or Done through the shared manager (task.move). */
  moveTask(taskID: string, status: 'Review' | 'Done', options?: MoveOptions): Promise<Outcome<Task>>
  renameTask(taskID: string, title: string): Promise<Outcome<Task>>
  /** Deletes a task, stopping its turn and removing its worktrees (task.delete). */
  deleteTask(taskID: string): Promise<Outcome<boolean>>
  /** A Backlog card's Send arrow: starts the task with its saved description (task.start). */
  startTask(taskID: string): Promise<Outcome<Task>>
  /** The Backlog's epics, oldest first, each with its members (epic list). */
  epics(): Promise<Epic[]>
  /** Every board label with its tasks (label list). */
  labels(): Promise<Label[]>
  /** Every scheduled task, recurring templates included, soonest first (schedule list). */
  scheduledTasks(): Promise<Task[]>
  /** One task by ID, whatever its status (task get); null once it is gone. */
  task(taskID: string): Promise<Task | null>
  /** The tasks a task waits for, in order, with their statuses (task dependency list). */
  dependencies(taskID: string): Promise<MemberTask[]>
  /** The tasks a task could wait for, by title or ID (task dependency choices). */
  dependencyChoices(taskID: string, search: string): Promise<Outcome<MemberTask[]>>
  /** Runs an epic, label, dependency or schedule change; a failure comes back to show. */
  organize(operation: Organize): Promise<Outcome<unknown>>
  settings(): Promise<Settings>
  /** The repository suggestion folder and the repositories the next new task starts with (settings get). */
  workspaceSettings(): Promise<WorkspaceSettings>
  /** The Git repositories under a folder, for the picker's search (workspace suggest). */
  suggestedRepositories(parent: string): Promise<string[]>
  /** Recently selected repositories the task doesn't have, newest first (task repository recent). */
  recentRepositories(taskID: string): Promise<string[]>
  /** Runs a repository, folder or pull request change; a refusal comes back to show. */
  workspace(operation: WorkspaceOperation): Promise<Outcome<Task | unknown>>
  /** The task's pull requests as GitHub reports them, sharing a recent probe (task pr status --shared). */
  pullRequestStatus(taskID: string): Promise<Outcome<PullRequestState[]>>
  /** The pull-request-mode plugin's saved modes, and whether it and the pull-requests plugin are enabled. */
  pullRequestModes(): Promise<PullRequestPlugins>
  /** Those of `paths` that are Git repositories (hold a .git), in order. */
  gitFolders(paths: string[]): Promise<string[]>
  /** Chooses a folder in the system's open panel; null when cancelled. */
  chooseFolder(startingAt?: string): Promise<string | null>
  /** Opens a pull request in the browser. */
  openExternal(url: string): Promise<void>
  onChange(callback: () => void): () => void
  /** The daemon's turn state now and whenever it changes. */
  onConversationRuntime(callback: (runtime: ConversationRuntime) => void): () => void
  /** The window's title (PlayhouseAppIdentity.windowTitle), which the renderer's title bar shows. */
  windowInfo(): Promise<{ title: string; debug: boolean; prCheckCooldownSeconds: number }>
  /** The Linux title bar's window buttons: minimize, maximize (or restore) and close. */
  windowControl(action: 'minimize' | 'maximize' | 'close'): Promise<void>
  /** Raises the window's minimum width (the standalone chat widens the board's), growing it to fit. */
  setMinimumWidth(width: number): Promise<void>
  /** Plugins ▸ Plugin Catalog from the Linux title bar. */
  openCatalog(): Promise<void>
  /** Debug ▸ Highlight Native Atoms from the Linux title bar. */
  setHighlight(enabled: boolean): Promise<void>
  /** App commands chosen in the menu bar: Settings… (Command-comma). */
  onCommand(callback: (name: 'settings') => void): () => void
  /** The SF Symbol named `name`, on macOS only (null elsewhere or for an unknown name). */
  symbol(name: string): Promise<SymbolImage | null>
  /** Renders a catalog page in the daemon, replaying `events` (`<testID>:<event>[:<value>]`) in order. */
  renderCatalog(page: string, events: string[]): Promise<CatalogRender>
  /** Debug ▸ Highlight Native Atoms, persisted in the Electron profile. */
  highlight(): Promise<boolean>
  onHighlight(callback: (enabled: boolean) => void): () => void
  /** Edit ▸ Select All (Cmd/Ctrl+A), which the window scopes to the view the reader is in. */
  onSelectAll(callback: () => void): () => void
  /** A page of a task's history from the daemon's store (conversation history), images and long tool groups deferred. */
  history(taskID: string, request: HistoryRequest): Promise<Outcome<ConversationPage>>
  /** The images a history page deferred, by message (conversation images). */
  messageImages(taskID: string, messageIDs: string[]): Promise<{ id: string; imageDataURLs: string[] }[]>
  /** A provider's saved model list as the task reads it (conversation models --cached), which names the models replies ran. */
  cachedModels(taskID: string, provider: string): Promise<{ id: string; name: string }[]>
  /** A page of the calls a deferred tool group stands for (conversation tool-calls). */
  toolCalls(taskID: string, group: { turnID: string; firstID: string; lastID: string; usesTimelineOrder: boolean }, offset: number):
    Promise<{ calls: ConversationActivity[]; nextOffset?: number }>
  /**
   * Follows the task's running turn (conversation watch, waiting for a turn held at a restart).
   * `event` receives its updates; `ended` reports whether a turn was followed. Returns a stop function.
   */
  watchConversation(taskID: string, event: (update: ConversationEvent) => void, ended: (watched: boolean) => void): () => void
  /** The standalone chat's task ID (chat open). */
  standaloneChat(): Promise<string | null>
  /** Opens a reply's link in the default browser or mail app (http, https and mailto only). */
  openLink(url: string): Promise<void>
  /** Places text on the system clipboard, replacing what was there (Copy message). */
  copyText(text: string): Promise<void>
  /** The conversation's declared artifacts, in order (conversation artifact list). */
  artifacts(taskID: string): Promise<Artifact[]>
  /** A published HTML artifact as a self-contained preview document that loads nothing; null when it can't be shown. */
  artifactDocument(taskID: string, artifactID: string): Promise<string | null>
  /** The unsent comments saved with the task's draft (task comments list). */
  comments(taskID: string): Promise<Annotation[]>
  /** Saves the unsent comments (task comments --json); `append` adds only new ones. Resolves the saved count. */
  saveComments(taskID: string, comments: Annotation[], append?: boolean): Promise<Outcome<number>>
  /** Changes an unsent comment's text; empty text deletes it (task comments edit). */
  editComment(taskID: string, commentID: string, text: string): Promise<Outcome<number>>
  /** The task's saved side chats, oldest first (conversation side-chats). */
  sideChats(taskID: string): Promise<SideChat[]>
  /** Starts or continues a side chat; `delta` streams the reply's text as it arrives (conversation side-chat). */
  sideChat(request: SideChatRequest, delta: (text: string) => void): Promise<Outcome<{ sideChatID: string; reply: string; sideChat: SideChat }>>
  /** Closes a side chat's live session (conversation side-chat-close). */
  closeSideChat(taskID: string, sideChatID: string): Promise<void>
  /** The standalone chat's pages, newest first; `title` keeps those whose title contains it (chat page list). */
  chatPages(limit: number, title?: string): Promise<ChatPage[]>
  /** The page each of the chat's turns was filed on (chat page turns). */
  chatPageTurns(): Promise<Record<string, string>>
  /** One page's title, or null when it doesn't exist (chat page read). */
  chatPage(pageID: string): Promise<ChatPage | null>
  /** The chat's open parallel pages, oldest first (chat bubble list). */
  chatBubbles(): Promise<ChatBubble[]>
  /** Asks on a new parallel page beside the chat (chat bubble send). */
  sendChatBubble(message: string): Promise<Outcome<ChatBubble | null>>
  /** Closes a finished parallel page into the chat at its placeholder (chat bubble close). */
  closeChatBubble(bubbleID: string): Promise<Outcome<boolean>>
}
declare global {
  interface Window { playhouse: Bridge }
}

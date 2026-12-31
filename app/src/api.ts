import type {
  CPUUsage, RawInputExport, RawInputExportQuery, RawInputPage, RawInputQuery, RawInputText, RawInputTextQuery, TokenCounter, TokenStatsData,
  UsageScales
} from './usage-types'
import type { AgentAccountAction, AgentsInfoPlugin, AgentUsageReport } from './agents-types'

/** A task's live progress report, as the agent publishes it (task progress publish/custom). */
export type TaskProgress = { label: string; detail?: string; type?: string }
/**
 * A board task: the fields the board's cards, the Done archive and the conversation shell read
 * (BoardTaskRecord, narrowed). Dates are ISO 8601 strings.
 */
export type BoardUpdate = { revision: string; tasks: Task[]; removed?: string[]; order?: string[] }
export type Task = {
  id: string; title: string; status: string; savedPrompt?: string; provider?: string
  /** savedPrompt is the composer's unsent draft rather than the last sent prompt. */
  hasUnsentDraft?: boolean
  /** The unsent draft's revision (task get's draftRevision), which a later save or send names to avoid overwriting a newer draft. */
  draftRevision?: number
  /** The unsent draft's attached images; undefined where the read leaves them out (the board's list). */
  draftImageDataURLs?: string[]
  /** The Codex thread the task's conversation runs on, which a Goal the daemon observes names. */
  codexThreadID?: string
  statusMessage?: string
  /** A sent prompt whose turn the daemon hasn't settled yet. */
  pendingSubmittedPrompt?: string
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
  /** What the card's token counter shows, once the task has sent tokens. */
  tokenCounter?: TokenCounter
  /** The provider conversation the task runs on now (activeConversationID), which its CPU sample is keyed by. */
  conversationID?: string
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
/** The Settings page's General tab: `settings get`, narrowed (the default folder as saved, and whether it still exists). */
export type GeneralSettings = {
  appearance: 'dark' | 'light'; defaultParentFolder?: string; defaultParentAvailable: boolean
  tokenUsageColorMax: number; cpuUsageColorMax: number; statusSounds: boolean; promptSuggestions: boolean
  autoCompaction: { enabled: boolean; idleMinutes: number; minimumTokens: number }
}
/** A prompt Playhouse sends on its own that Settings ▸ System Prompts rewrites (`settings prompts`). */
export type SystemPrompt = { id: string; title: string; usage: string; text: string; defaultText: string; custom: boolean }
/** An option of a pop-up button's system menu. */
export type PopUpMenuItem = { value: string; label: string; checked: boolean }

/** A Settings change, each a `settings` bridge command the CLI also runs. */
export type SettingsOperation =
  | { op: 'set-appearance'; appearance: 'dark' | 'light' }
  | { op: 'set-parent'; path: string }
  | { op: 'clear-parent' }
  | { op: 'set-status-sounds' | 'set-prompt-suggestions'; enabled: boolean }
  | { op: 'set-token-usage-color-max' | 'set-cpu-usage-color-max'; max: number }
  | { op: 'set-auto-compaction'; enabled?: boolean; idleMinutes?: number; minimumTokens?: number }
  | { op: 'set-prompt'; prompt: string; text: string }
  | { op: 'reset-prompt'; prompt: string }
/** A board operation's result: its value, or the daemon's error for the board to show. */
export type Outcome<T> = { ok: true; value: T } | { ok: false; message: string; code?: string; reason?: string }
/** What a move to Done may override once the user confirmed it: an unmerged pull request, uncommitted changes. */
/** `skipMergeVerification`: the card already showed every pull request merged, so GitHub isn't asked again. */
export type MoveOptions = { allowUnmergedPullRequests?: boolean; allowDiscardingUncommittedChanges?: boolean; skipMergeVerification?: boolean }
/** An SF Symbol rendered by Electron main on macOS, as a template PNG data URL at its natural size. */
export type SymbolImage = { url: string; width: number; height: number }
/** A catalog page's tree as plugin.render reports it (see renderer/atoms/types.ts). */
export type CatalogRender = {
  atoms: string[]; containerAtoms: string[]; tree: unknown; errors: string[]
  commits: { step: string; number: number; ops: string[]; touchedNodes: number[] }[]; log: string[]
  /** Each atom's own props and events, and the props every atom takes (the catalog's Props list). */
  atomSchema: Record<string, { props: string[]; events: string[] }>; commonProps: string[]
}
/** A model call's tokens, as the daemon encodes ConversationTokenUsage (its total is computed). */
export type TokenUsage = { inputTokens: number; outputTokens: number; cacheReadTokens: number; cacheCreationTokens: number }
/** A transcript message (ConversationMessage), narrowed to what the transcript draws. */
export type ConversationMessage = {
  id: string; role: 'user' | 'assistant'; text: string; createdAt?: string
  /** What the transcript shows (the daemon's presentation): the text, and who sent an automatic message. */
  display: { text: string; automaticSender?: string }
  imageDataURLs: string[]; imagesDeferred: boolean
  phase?: string; turnID?: string; reattached?: boolean; timelineOrder?: number; provider?: string; modelID?: string; submittedMode?: string
  turnTokenUsage?: TokenUsage; callTokenUsage?: { usage: TokenUsage; calls: number }
  /** Codex's asynchronous questions this reply asked (a non-blocking `agentMessage`), drawn as a question card. */
  asyncQuestions?: AsyncQuestion[]
}
/** One of Codex's asynchronous questions (ConversationAsyncQuestion): its title and the choices it offers, if any. */
export type AsyncQuestion = { title: string; options?: string[] }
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
  /** The agent's question waiting for an answer, if any. */
  pendingUserInputRequest?: UserInputRequest
  /** Asynchronous questions (Codex) already answered, by message ID. */
  answeredAsyncQuestionIDs: string[]
  /** Whether the prompt a read checked (checkSubmission) is recorded. */
  submissionIsRecorded?: boolean
  /** A submitted prompt the provider has not recorded yet (ConversationHistory.unrecordedSubmittedPrompt). */
  unrecordedSubmittedPrompt?: string
}
export type HistoryRequest = {
  limit?: number; before?: string; after?: string; includeTask?: boolean
  /** Reads forward from a standalone chat page's first message (a jump to that page). */
  page?: string
  /** Checks whether this prompt, sent after `submittedAfter`, reached the conversation (submissionIsRecorded). */
  checkSubmission?: string; submittedAfter?: string
}
/** A conversation mode as the daemon names it (ConversationMode): Code mode is `default`. */
export type ConversationMode = 'default' | 'plan'
/** A reasoning effort (ConversationEffort). */
export type Effort = 'low' | 'medium' | 'high' | 'xhigh'
export type Provider = 'codex' | 'claude' | 'opencode'
/** One question of an agent's request for input (ConversationUserQuestion). */
export type UserQuestion = {
  id: string; header: string; question: string; options: { label: string; description?: string }[]
  allowsOther: boolean; isSecret: boolean
}
/** An agent's pending request for input (ConversationUserInputRequest). */
export type UserInputRequest = { id: string; threadID: string; questions: UserQuestion[]; isBlocking: boolean; mode: ConversationMode }
/** A message waiting for the running turn to end (QueuedConversationMessage). */
export type QueuedMessage = {
  id: string; text: string; imageDataURLs: string[]; state: 'queued' | 'dispatching' | 'needsAction'
  asyncQuestionItemID?: string
}
/** A model the provider offers (ConversationModelOption). */
export type ModelOption = { id: string; name: string; isDefault: boolean; supportedEfforts?: Effort[] }
/** The next prompt Playhouse suggests after a turn (PromptSuggestion). */
export type PromptSuggestion = { text: string; source: 'native' | 'inline' | 'generated'; turnID?: string }
/** An `@` mention the composer offers (MentionItem). */
export type MentionItem = { id: string; kind: 'skill' | 'mcp' | 'agent' | 'repository' | 'task'; handle: string; title: string; detail: string; reference: string }
export type MentionCatalog = { items: MentionItem[]; recentIDs: string[] }
/** A `/` command the composer offers (SlashCommandEntry). */
export type SlashEntry = { name: string; title: string; detail: string; list: boolean; enabled: boolean; plugin?: string; icon?: string; disabledReason?: string }
/** A listed command's rows (PluginCommandItem), narrowed. */
export type SlashItem = { id: string; title: string; detail?: string; disabled?: boolean; icon?: string; help?: string; buttons?: SlashItemButton[] }
/** One of a listed row's buttons (PluginCommandButton): `slash-<id>-<item>`, a borderless icon or a small bordered button with its text. */
export type SlashItemButton = { id: string; label: string; help?: string; icon?: string; text?: string; style?: string; disabled?: boolean; destructive?: boolean }
/** The `/` menu for what was typed (SlashCommandMenu). */
export type SlashMenu = {
  commands: SlashEntry[]; command?: SlashEntry; filter: string
  list?: { title: string; items: SlashItem[]; empty?: string; noMatch?: string; pending?: string }
}
/** What a `/` command did: the text that replaces it, and the window actions it asked for. */
export type SlashOutcome = { text?: string; notice?: string; hostCalls: { kind: string; name: string; arguments?: unknown }[] }
/** What a provider brings to a task (ConversationProviderCapabilities), narrowed to the notice's counts. */
export type ProviderCapabilities = { provider: Provider; isAvailable: boolean; supportsGoals: boolean; skills: number; mcpServers: number }
/** Whether a provider's CLI is installed (ConversationProviderInstallStatus). */
export type ProviderInstall = { provider: Provider; productName: string; isInstalled: boolean }
/** A Codex or Claude Goal (ConversationGoal), narrowed. */
export type Goal = { objective: string; status: string; tokensUsed?: number; timeUsedSeconds?: number }
/**
 * The composer's conversation operations, each a bridge command the CLI also runs
 * (conversation steer, queue …, stop, model, effort, provider, goal, suggestion, task draft save …).
 */
export type ConversationOperation =
  | { op: 'steer' | 'queue' | 'queue.missed-steer'; taskID: string; message: string; images: string[] }
  | { op: 'queue.list'; taskID: string }
  | { op: 'queue.edit'; taskID: string; messageID: string; message: string }
  | { op: 'queue.remove' | 'queue.steer'; taskID: string; messageID: string }
  | { op: 'stop'; taskID: string; confirmationID?: string; actionID?: string }
  /** The cached list; with the provider it is for, a replaced executable refreshes it first (checkModelCatalog). */
  | { op: 'models.cached'; taskID: string; provider?: string }
  | { op: 'models' | 'model.get' | 'effort.get' | 'provider.get' | 'answered-async' | 'suggestion' | 'suggestion.recover' | 'suggestion.dismiss' | 'mentions'; taskID: string }
  | { op: 'provider.capabilities' | 'providers.list' | 'context-mode.get'; taskID: string }
  | { op: 'context-mode.set'; taskID: string; mode: 'full' | 'optimized' }
  | { op: 'model.set'; taskID: string; modelID: string }
  | { op: 'effort.set'; taskID: string; effort: Effort }
  /** `remembersDefault: false` is the window's own move to an installed provider, which keeps the saved default. */
  | { op: 'provider.set'; taskID: string; provider: Provider; remembersDefault?: boolean }
  /** Runs the provider's official installer through the daemon (providers.install). */
  | { op: 'providers.install'; taskID: string; provider: Provider }
  | { op: 'goal'; taskID: string; action: 'get' | 'set' | 'pause' | 'resume' | 'clear'; objective?: string }
  | { op: 'answer-async'; taskID: string; itemID: string; answers: string[]; mode: ConversationMode }
  /** `writeRevision` names this write (the store's draft revision once it lands), as composer.draft records it. */
  | { op: 'draft.save'; taskID: string; prompt: string; images: string[]; revision?: number; writeRevision?: number }
  /** Back's naming of an untitled task from its saved draft (task draft-title). */
  | { op: 'draft.title'; taskID: string }
  | { op: 'slash.list'; taskID: string; query: string; draft: string; complete?: boolean }
  | { op: 'slash.run'; taskID: string; command: string; item?: string; button?: string; draft: string; confirm?: boolean }
/** A request that runs (or resumes) a turn and streams its updates until it ends. */
/** A window event the daemon records (PlayhouseDiagnostics.windowEvents). */
export type WindowDiagnostic = { event: 'ui.interaction.started' | 'composer.draft'; fields: Record<string, string> }
export type TurnRequest =
  | { op: 'send'; taskID: string; message: string; images: string[]; mode: ConversationMode; model?: string; submission?: { text?: string; draftRevision?: number }; actionID?: string; contextPages?: string[]; newPage?: boolean }
  | { op: 'answer-user-input'; taskID: string; requestID: string; answers: Record<string, string[]>; model?: string }
  | { op: 'queue.retry'; taskID: string; messageID: string }
  | { op: 'suggestion.send'; taskID: string; expectedWaitTurnID?: string }
/** A live turn update (ConversationUpdate) a window watching the task receives. */
export type ConversationEvent = {
  type: string; text?: string; itemID?: string; phase?: string; message?: string; taskStatus?: string
  activity?: ConversationActivity; imageDataURLs?: string[]
  /** A `user_input` update's question. */
  userInputRequest?: UserInputRequest
  /** An `assistant_progress` update's asynchronous questions (Codex). */
  asyncQuestions?: AsyncQuestion[]
}
/** How a turn the composer ran ended: its newest history page, or the daemon's error. */
export type TurnResult = Outcome<{ page?: ConversationPage; accepted?: boolean }>
/** The daemon's turn state a transcript follows (ConversationRuntimeSnapshot), keyed by task ID. */
export type ConversationRuntime = {
  /** Counts the daemon connections the state came over: a new one may have missed changes. */
  connection: number
  activeTaskIDs: string[]
  conversationRevisions: Record<string, number>
  unstreamedHistoryRevisions: Record<string, number>
  /** The Codex Goals the daemon observes, and counts of the turns they started and finished. */
  goal: { observedThreadIDs: string[]; turnRevision: number; turnCompletedRevision: number; turnCompletedTurnID?: string; stateRevision: number; stateThreadID?: string }
  /** Turns waiting on background work for the user's reply, by task ID (waitingReplyTurns). */
  waitingReplyTurns: Record<string, string>
  /** Each running turn's generation by task ID: an artifact declared in it shows Generating. */
  activeTurnGenerations: Record<string, string>
}
export type ArtifactFormat = 'pdf' | 'html' | 'mp4'
/**
 * A deliverable the conversation's agent declared (ConversationArtifact): its tab's title and
 * format, the turn that declared it, and the revision of its published preview, if any.
 */
export type Artifact = { id: string; title: string; format: ArtifactFormat; turnGeneration?: string; published: boolean; revision?: string; sourceURL?: string; previewPath?: string }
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
/** A changed file of a task's repositories (WorkspaceChangeEntry), as `task changes list` reports it. */
export type ChangeEntry = {
  repository: string; path: string; originalPath?: string; status: string; statusCode: string
  group: 'unviewed' | 'viewed'; isUncommitted: boolean; hasViewedSnapshot: boolean
}
/** The task's Git changes (WorkspaceChangeInventory): pending and reviewed files, and repositories mid-merge. */
export type ChangeInventory = { unviewed: ChangeEntry[]; viewed: ChangeEntry[]; mergingRepositories: string[] }
/** One changed file's two sides (WorkspaceFileDiff); a binary or non-UTF-8 file has a message instead. */
export type FileDiff = {
  repository: string; path: string; group: 'unviewed' | 'viewed'
  original?: string; modified?: string; isText: boolean; message?: string
}
export type ChangeOperation =
  | { op: 'mark-viewed' | 'mark-unviewed'; taskID: string; repository: string; path: string }
  | { op: 'mark-all-viewed'; taskID: string }
/** One shell of a task's terminal (TaskTerminalPane), running in one repository worktree. */
export type TerminalPane = {
  id: string; name: string; directory: string; repositoryPath: string
  running: boolean; exitStatus?: string
}
/** The task's shells, or why none could start (TaskTerminalSession). */
export type TerminalSession = { panes: TerminalPane[]; error?: string }
/** What the main process tells a window about its shells. */
export type TerminalEvent =
  | { type: 'data'; paneID: string; data: string }
  | { type: 'exit'; paneID: string; exitStatus: string }
/** Layout the native app keeps in its defaults: the hidden task sidebar and the terminal's dragged width. */
export type LayoutPreferences = { taskSidebarCollapsed: boolean; terminalPanelWidth: number }


/** A monitor's saved configuration (MonitorConfiguration), as the daemon stores and validates it. */
export type MonitorStep = { kind: 'script' | 'prompt'; text: string }
export type MonitorEventTrigger = { names?: string[]; name?: string; fields?: Record<string, unknown>; once?: boolean }
export type MonitorConfiguration = {
  name: string; intervalSeconds: number; eventTrigger?: MonitorEventTrigger; workingDirectory: string
  action: MonitorStep; stopCondition?: MonitorStep; provider?: 'codex' | 'claude' | 'opencode'; model?: string
  effort?: 'low' | 'medium' | 'high' | 'xhigh'; ttlSeconds?: number; deleteWhenDone: boolean; timeoutSeconds: number
}
/** A monitor as `monitor list` reports it; dates are ISO 8601. */
export type MonitorRecord = {
  id: string; configuration: MonitorConfiguration; nextRun?: string; lastRun?: string
  enabled: boolean; completed: boolean; running: boolean; error?: string; unreadCount: number
}
export type MonitorNotification = { id: number; message: string; createdAt: string }
export type MonitorModel = { id: string; name: string; supportedEfforts?: string[] }
/** A Monitors popover operation: the daemon's `monitor` command of the same name. */
export type MonitorOperation =
  | { op: 'list' } | { op: 'create'; configuration: MonitorConfiguration }
  | { op: 'edit'; monitorID: string; configuration: MonitorConfiguration }
  | { op: 'enable' | 'disable' | 'remove' | 'run-now' | 'history'; monitorID: string }
  | { op: 'mark-read'; monitorID: string; through: number }
  | { op: 'models'; provider: string; workingDirectory: string }
/** The login item that runs schedules and monitors while the app is closed (schedule agent). */
export type SchedulerAgent = { status: string; needsLoginItemsApproval: boolean }

/** An installed or built-in plugin, as `plugin list` reports it (PluginRecord). */
export type PluginRecord = {
  id: string; name: string; icon: string; version: number; placement: string; presentation: string
  width?: number; height?: number; folder: string; sourceSignature?: string; builtIn: boolean; enabled: boolean; valid: boolean; errors: string[]
  state: Record<string, unknown>; commands: { name: string; detail: string; icon?: string; list: boolean }[]; events: string[]
}
/** A plugin editor conversation (`plugin sessions`). */
export type PluginAuthoringSession = { id: string; title: string; authoredPluginID: string; pluginPlacement?: string }
/** A plugin editor conversation as its editor opens it: the session's task record and its setup choices. */
export type PluginEditorSession = PluginAuthoringSession & { task: Task; authoringName?: string; authoringPresentation?: string }
/** What the plugin editor's preview shows (`plugin versions`): the history, the draft and whether it differs. */
export type PluginDraftState = { versions: number[]; hasChanges: boolean; installed: boolean; draft?: PluginRecord; draftSignature?: string }
export type PluginList = { revision: number; directory: string; plugins: PluginRecord[]; sessions: PluginAuthoringSession[] }
/** A row of the Plugins menu as the Linux title bar draws it; `icon` is an SF Symbol name. */
export type PluginMenuRow = {
  id?: string; label: string; help?: string; testID?: string; icon?: string
  separator: boolean; enabled: boolean; checked?: boolean; submenu?: PluginMenuRow[]
}
/** A Plugins menu or editor action: the CLI's `plugin` commands. */
export type PluginAction =
  | { op: 'enable' | 'disable' | 'delete' | 'edit' | 'save' | 'discard' | 'versions'; pluginID: string }
  | { op: 'restore'; pluginID: string; version: number }
  | { op: 'refresh' }
  | { op: 'mode'; enabled: boolean }
  | { op: 'author'; placement: string; name?: string; presentation?: string }
  | { op: 'state'; pluginID: string; key: string; value: unknown }
  | { op: 'session'; taskID: string }
/** What a live surface runs: an installed plugin at its placement (with its task), its unpublished draft (the editor's preview), or a catalog page. */
export type PluginSurfaceSpec = { pluginID?: string; page?: string; taskID?: string; props?: Record<string, unknown>; draft?: boolean }
/** The daemon's stream for a live surface: its tree after each commit, and each `Playhouse.ui` call to answer. */
export type PluginSurfaceFrame =
  | { type: 'plugin_surface_tree'; payload: { tree: import('./renderer/atoms/types').PluginNode | null; commit: { number: number; ops: string[]; touchedNodes: number[] } | null; errors: string[] } }
  | { type: 'plugin_surface_host_call'; payload: { callID: number; kind: string; name: string; arguments: any } }
  | { type: 'plugin_surface_ended'; payload: { error?: string } }
export type PluginSurfaceOperation =
  | { op: 'dispatch'; nodeID: number; event: string; value?: unknown }
  | { op: 'update'; props?: Record<string, unknown>; reload?: boolean }
  | { op: 'emit'; name: 'app.focus' | 'app.launched' | 'task.pullRequestMerged'; payload?: Record<string, unknown> }
  | { op: 'answer'; callID: number; ok: true; result?: unknown }
  | { op: 'answer'; callID: number; ok: false; error: { code: string; message: string } }
/** A release the update feed offers (UpdateRelease): its version, notes and publication day. */
export type UpdateRelease = { version: string; notes: string; publishedDay?: string }
/** What the last install did (UpdateInstallRecord), kept until its notice is dismissed. */
export type UpdateInstall = { status: 'installed' | 'failed' | 'rolled-back' | string; fromVersion: string; toVersion: string; message?: string; notes?: string }
/** The daemon's update status (update.status): the channel, phase and what is offered or downloading. */
export type UpdateStatus = {
  channel: string; currentVersion: string
  phase: 'development' | 'misplaced' | 'idle' | 'checking' | 'available' | 'downloading' | 'ready' | 'waiting' | 'installing' | 'failed' | string
  lastCheckedAt?: string; available?: UpdateRelease; progress?: number
  activeTurns?: number; unsentDrafts?: number; error?: string
}
/** The app's update state, which main's controller sends every window (UpdateController). */
export type UpdateState = { status?: UpdateStatus; notice?: UpdateInstall; working: boolean; lastError?: string; release: boolean }
/** What a window can ask the update controller to do. */
export type UpdateAction = 'check' | 'update' | 'restart-now' | 'cancel' | 'dismiss-notice'

export interface Bridge {
  /** process.platform of the window's machine. */
  platform: string
  /** The task's changed files (task changes list). */
  changes(taskID: string): Promise<Outcome<ChangeInventory>>
  /** One changed file's diff (task changes diff). */
  changeDiff(taskID: string, entry: { repository: string; path: string; group: string }): Promise<Outcome<FileDiff>>
  /** Marks files viewed or unviewed (task changes mark-viewed, mark-unviewed, mark-all-viewed). */
  changeOperation(operation: ChangeOperation): Promise<Outcome<unknown>>
  /** Whether the built-in Changes section is collapsed (its `collapsed` plugin state). */
  changesCollapsed(): Promise<boolean>
  setChangesCollapsed(collapsed: boolean): Promise<Outcome<unknown>>
  /**
   * Watches the task's folders and their worktrees' Git directories, calling `changed` (debounced)
   * whenever a file in them changes, as the native WorkspaceChangeWatcher does. Returns a stop function.
   */
  watchWorkspace(taskID: string, roots: string[], changed: () => void): () => void
  /**
   * Starts the task's shells the first time, or brings them in line with its worktrees: a new
   * worktree gets a pane, a removed one's shell ends, running shells keep going (task terminal).
   */
  openTerminal(taskID: string, size: { cols: number; rows: number }): Promise<TerminalSession>
  /** Ends a pane's shell and starts a new one in its worktree; with no pane, starts every pane afresh (Try Again). */
  restartTerminal(taskID: string, paneID?: string): Promise<TerminalSession>
  /** Ends every shell of the task, as closing its conversation does. */
  closeTerminal(taskID: string): Promise<void>
  terminalInput(paneID: string, data: string): void
  resizeTerminal(paneID: string, cols: number, rows: number): void
  /** Puts text on the system clipboard (the terminal's Copy, Copy on a queued follow-up, Copy message). */
  copyText(text: string): Promise<void>
  /** Output and exits of this window's shells. */
  onTerminal(callback: (event: TerminalEvent) => void): () => void
  layoutPreferences(): Promise<LayoutPreferences>
  setLayoutPreferences(preferences: Partial<LayoutPreferences>): Promise<void>
  /** The board's tasks: every column but Done, newest first. */
  tasks(): Promise<Task[]>
  boardUpdate(cursor?: string): Promise<BoardUpdate>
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
  /** The dirty managed worktrees the one-time task lifecycle rollout kept (takeLifecycleResetNotice), read once. */
  takeLifecycleResetNotice(): Promise<string[]>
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
  /** Settings ▸ General's values (settings get). */
  generalSettings(): Promise<GeneralSettings>
  /** Settings ▸ System Prompts, in order (settings prompts). */
  systemPrompts(): Promise<SystemPrompt[]>
  /** Saves a Settings change; the settings manager's refusal comes back to show. */
  changeSetting(operation: SettingsOperation): Promise<Outcome<unknown>>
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
  onChange(callback: (appearance?: 'light' | 'dark') => void): () => void
  /** The daemon's turn state now and whenever it changes. */
  onConversationRuntime(callback: (runtime: ConversationRuntime) => void): () => void
  /** The window's title (PlayhouseAppIdentity.windowTitle), which the renderer's title bar shows. */
  windowInfo(boardMounted?: boolean): Promise<{ title: string; debug: boolean; prCheckCooldownSeconds: number; prPollSeconds: number; asksForFolder: boolean }>
  /** The Linux title bar's window buttons: minimize, maximize (or restore) and close. */
  windowControl(action: 'minimize' | 'maximize' | 'close'): Promise<void>
  /** Raises the window's minimum width (the standalone chat widens the board's), growing it to fit. */
  setMinimumWidth(width: number): Promise<void>
  /** The Plugins menu's rows, for the Linux title bar, and choosing one by its ID. */
  pluginsMenu(): Promise<PluginMenuRow[]>
  choosePluginsMenuItem(id: string): Promise<void>
  /** Plugins ▸ Plugin Catalog. */
  openCatalog(): Promise<void>
  /** Debug ▸ Highlight Native Atoms from the Linux title bar. */
  setHighlight(enabled: boolean): Promise<void>
  /** Titles and sizes macOS's Settings window for its chosen tab. */
  showSettingsTab(tab: 'general' | 'system-prompts'): Promise<void>
  /** Whether macOS's Keyboard navigation setting lets the Tab key reach every control. */
  keyboardNavigation(): Promise<boolean>
  /** Opens a pop-up button's system menu (macOS) with its checked item at the point; the chosen value, or null. */
  popUpMenu(items: PopUpMenuItem[], x: number, y: number): Promise<string | null>
  /** The SF Symbol named `name`, on macOS only (null elsewhere or for an unknown name). */
  symbol(name: string): Promise<SymbolImage | null>
  /** Renders a catalog page in the daemon, replaying `events` (`<testID>:<event>[:<value>]`) in order. */
  renderCatalog(page: string, events: string[]): Promise<CatalogRender>
  /** An Image atom's http(s) or file picture, loaded by Electron main as a data URL (null when it isn't a picture or fails). */
  loadImage(url: string): Promise<string | null>
  /** Debug ▸ Highlight Native Atoms, persisted in the Electron profile. */
  highlight(): Promise<boolean>
  onHighlight(callback: (enabled: boolean) => void): () => void
  /** Edit ▸ Select All (Cmd/Ctrl+A), which the window scopes to the view the reader is in. */
  onSearchTasks(callback: () => void): () => void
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
  /** A subagent's own conversation, read only (conversation subagent-history). */
  subagentHistory(taskID: string, activity: ConversationActivity): Promise<ConversationPage>
  /**
   * Follows the task's running turn (conversation watch, waiting for a turn held at a restart).
   * `event` receives its updates; `ended` reports whether a turn was followed. Returns a stop function.
   */
  watchConversation(taskID: string, event: (update: ConversationEvent) => void, ended: (watched: boolean) => void): () => void
  /** Runs a composer operation (steer, queue, stop, model, effort, provider, goal, draft …); a refusal comes back to show. */
  conversation(operation: ConversationOperation, confirm?: (question: { title: string; message: string; confirm: string; destructive: boolean }) => Promise<boolean>): Promise<Outcome<unknown>>
  /** Records a window event in the daemon's diagnostics log under `actionID` (diagnostics record); best effort. */
  recordDiagnostic(diagnostic: WindowDiagnostic, actionID?: string): Promise<void>
  /**
   * Runs a turn the composer started (a send, an answer, a queued retry, a suggestion), streaming
   * its updates to `event` until `ended` reports how it ended. Returns a function that stops
   * listening (the turn keeps running; Stop is its own operation).
   */
  runTurn(request: TurnRequest, event: (update: ConversationEvent) => void, ended: (result: TurnResult) => void): () => void
  /** Chooses image files in the system's open panel and reads them as data URLs; rejected files come back as messages. */
  chooseImages(): Promise<{ images: string[]; errors: string[] }>
  /** Encodes pasted or dropped image bytes as the native composer does (PNG, or JPEG within 10 MB); rejected ones come back as messages. */
  encodeImages(files: { name: string; bytes: Uint8Array }[]): Promise<{ images: string[]; errors: string[] }>
  /** The standalone chat's task ID (chat open). */
  standaloneChat(): Promise<string | null>
  /** Opens a reply's link in the default browser or mail app (http, https and mailto only). */
  openLink(url: string): Promise<void>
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
  sendChatBubble(message: string, contextPages: string[]): Promise<Outcome<ChatBubble | null>>
  /** Closes a finished parallel page into the chat at its placeholder (chat bubble close). */
  closeChatBubble(bubbleID: string): Promise<Outcome<boolean>>
  /** Token Stats' reads for a task, or one finished turn of it (task token-usage, task token-waste). */
  tokenStats(taskID: string, turnID?: string): Promise<TokenStatsData>
  /** A page of the raw input the task's model requests were sent (task raw-input). */
  rawInput(query: RawInputQuery): Promise<Outcome<RawInputPage>>
  /** A chunk of one raw input item's full text (task raw-input-text). */
  rawInputText(query: RawInputTextQuery): Promise<Outcome<RawInputText>>
  /** One whole request as text or JSON (task raw-input-export). */
  rawInputExport(query: RawInputExportQuery): Promise<Outcome<RawInputExport>>
  /** Writes a raw input's text to a temporary file and opens it in the default editor. */
  openTextInEditor(name: string, text: string): Promise<void>
  /** The token counter's and CPU bar's ceilings (settings get), re-read as they change. */
  usageScales(): Promise<UsageScales>
  /** The live CPU load of each turn-active conversation, now and whenever it changes. */
  onCPUUsage(callback: (usage: CPUUsage) => void): () => void
  /**
   * The Agents info section's usage report as the app read it at launch (waiting up to 1.5 seconds
   * for that read, as the native board waits before its first frame); null when none came.
   */
  agentUsage(): Promise<AgentUsageReport | null>
  /** Every report the daemon's usage watch pushes, and the reads after a reconnect. */
  onAgentUsage(callback: (report: AgentUsageReport) => void): () => void
  /** Log in or Switch account for an agent; Codex's sign-in page opens in the browser. Usage is read again after. */
  agentAccount(action: AgentAccountAction, provider: string): Promise<Outcome<unknown>>
  /** Whether the Agents info plugin is enabled and its section minimized. */
  agentsInfoPlugin(): Promise<AgentsInfoPlugin>
  setAgentsInfoCollapsed(collapsed: boolean): Promise<Outcome<unknown>>
  /** Runs a Monitors popover operation through the daemon's MonitorManager; a refusal comes back to show. */
  monitor(operation: MonitorOperation): Promise<Outcome<unknown>>
  /** Runs one Skills, Rules & MCP page command (skills.*, rules.*, mcp.*); a refusal comes back to show. */
  skills(operation: import('./skills-types').SkillsOperation): Promise<Outcome<unknown>>
  /** Checks MCP sign-in for a task, calling back with each provider's answer as it arrives. */
  mcpStatus(taskID: string, update: (update: import('./skills-types').McpProviderStatusUpdate) => void): Promise<Outcome<unknown>>
  /** Shows a catalog file or folder in Finder. */
  revealSkillPath(path: string): Promise<void>
  /** Calls back after monitors change (a run, a notification, an edit) and when the daemon reconnects. */
  onMonitorsChange(callback: () => void): () => void
  /** The scheduler login item's status, for the Login Items notice (schedule agent). */
  schedulerAgent(): Promise<SchedulerAgent>
  /** Opens Login Items in System Settings (SMAppService.openSystemSettingsLoginItems); macOS only. */
  openLoginItems(): Promise<void>
  /** The user's home folder, a new monitor's default working directory (MonitorConfiguration). */
  homeDirectory(): Promise<string>
  /** Every plugin (built-ins first), the plugins revision and the open plugin editor conversations. */
  pluginList(): Promise<PluginList>
  /** Add Plugin mode and the plugins revision. */
  pluginMode(): Promise<{ enabled: boolean; revision: number }>
  /** Calls back when the plugins revision or Add Plugin mode changes (a refresh, an enable, a save). */
  onPluginsChange(callback: (mode: { enabled: boolean; revision: number }) => void): () => void
  /** Calls back when the app comes to the front from another app, as the daemon's services hear app.focus (mounted plugin surfaces raise it too). */
  onBoardFocus(callback: (active: boolean) => void): () => void
  onAppFocus(callback: () => void): () => void
  /** A Plugins menu or editor action, through the daemon's shared plugin commands. */
  pluginAction(action: PluginAction): Promise<Outcome<unknown>>
  /** Mounts a live plugin surface in the daemon's plugin runtime; frames arrive on `onPluginSurface` under `token`. */
  openPluginSurface(token: string, spec: PluginSurfaceSpec): Promise<void>
  closePluginSurface(token: string): Promise<void>
  pluginSurface(token: string, operation: PluginSurfaceOperation): Promise<Outcome<unknown>>
  onPluginSurface(callback: (token: string, frame: PluginSurfaceFrame) => void): () => void
  /** Plugins menu commands for the board window: Add Plugin mode's placeholders, an editor to open. */
  onPluginCommand(callback: (command: { name: 'edit'; taskID: string } | { name: 'alert'; title: string; message: string } | { name: 'confirm-delete'; pluginID: string; title: string; message: string }) => void): () => void
  /** The app's update state now (UpdateController). */
  updates(): Promise<UpdateState>
  /** Calls back with the update state each time it changes. Returns a function that stops. */
  onUpdates(callback: (state: UpdateState) => void): () => void
  /** Asks the update controller to check, download and install, restart now, cancel or dismiss the notice. */
  updateAction(action: UpdateAction): Promise<void>
}
declare global {
  interface Window { playhouse: Bridge }
}

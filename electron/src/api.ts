/** A task's live progress report, as the agent publishes it (task progress publish/custom). */
export type TaskProgress = { label: string; detail?: string; type?: string }
/**
 * A board task: the fields the board's cards, the Done archive and the conversation shell read
 * (BoardTaskRecord, narrowed). Dates are ISO 8601 strings.
 */
export type Task = {
  id: string; title: string; status: string; savedPrompt?: string; provider?: string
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
}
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
  settings(): Promise<Settings>
  onChange(callback: () => void): () => void
  /** The window's title (PlayhouseAppIdentity.windowTitle), which the renderer's title bar shows. */
  windowInfo(): Promise<{ title: string; debug: boolean }>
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
}
declare global {
  interface Window { playhouse: Bridge }
}

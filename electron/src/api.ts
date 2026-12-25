export type Task = { id: string; title: string; status: string; savedPrompt?: string; provider?: string }
export type Settings = { appearance: 'dark' | 'light' }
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
  tasks(): Promise<Task[]>
  /** New Task: creates the empty pending Untitled task the conversation opens on. */
  newTask(): Promise<Task>
  /** Saves the composer draft as the task's unsent prompt. */
  saveDraft(taskID: string, prompt: string): Promise<Task>
  /** Discards a pending new task if it is still empty; reports whether it did. */
  discardIfEmpty(taskID: string): Promise<boolean>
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

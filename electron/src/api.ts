export type Task = { id: string; title: string; status: string; savedPrompt?: string }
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
  create(title: string, prompt: string): Promise<void>
  tasks(): Promise<Task[]>
  settings(): Promise<Settings>
  onChange(callback: () => void): () => void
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

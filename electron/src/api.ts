export type Task = { id: string; title: string; status: string; savedPrompt?: string }
export type Settings = { appearance: 'dark' | 'light' }
export interface Bridge {
  create(title: string, prompt: string): Promise<void>
  tasks(): Promise<Task[]>
  settings(): Promise<Settings>
  onChange(callback: () => void): () => void
}
declare global {
  interface Window { playhouse: Bridge }
}

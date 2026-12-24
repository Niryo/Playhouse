export type Task = { id: string; title: string; status: string; savedPrompt?: string }
export interface Bridge {
  create(title: string, prompt: string): Promise<void>
  tasks(): Promise<Task[]>
  onChange(callback: () => void): () => void
}
declare global {
  interface Window { playhouse: Bridge }
}

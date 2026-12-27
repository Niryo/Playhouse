/**
 * MonacoDiffWebViewHost for the window: Monaco is expensive to boot, so its chunk loads only when
 * the first diff opens and the one editor it builds stays for the window's session. Opening a
 * later diff reuses that warm editor and only swaps its models. `tag` counts the editors built,
 * which stays at one for a warm session; a failed load is retried by the next diff.
 */
import type { DiffEditor } from './editor'

let editor: Promise<DiffEditor> | undefined
let loads = 0

export type LoadedEditor = { editor: DiffEditor; tag: string; reused: boolean }

/** Whether Monaco has finished loading, so the next diff opens without loading anything. */
let warm = false

export async function diffEditor(): Promise<LoadedEditor> {
  const reused = warm
  if (!editor) {
    loads += 1
    editor = import('./editor').then(module => new module.DiffEditor())
    editor.catch(() => { editor = undefined })
  }
  const loaded = await editor
  warm = true
  return { editor: loaded, tag: String(loads), reused }
}

/** Throws the editor away so the next diff loads it again (Reload editor). */
export function resetDiffEditor() {
  editor = undefined
  warm = false
}

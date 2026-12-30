/**
 * WorkspaceChangeWatcher for a window: watches a task's folders and, for each linked worktree
 * among or directly under them, the worktree's Git directory (where commits and the index live),
 * and reports a change 250 ms after the last event, so the Changes section rescans when the agent,
 * a terminal or another app edits, stages or commits.
 */
import { existsSync, readFileSync, statSync, watch, type FSWatcher } from 'node:fs'
import { readdir } from 'node:fs/promises'
import { join, resolve } from 'node:path'

/** A root's `.git` file names its worktree's Git directory; a plain repository's `.git` folder is inside the root. */
function gitDirectory(folder: string): string | undefined {
  try {
    const contents = readFileSync(join(folder, '.git'), 'utf8')
    if (!contents.startsWith('gitdir: ')) return undefined
    const directory = resolve(folder, contents.slice('gitdir: '.length).trim())
    return statSync(directory).isDirectory() ? directory : undefined
  } catch {
    return undefined
  }
}

export async function watchPaths(roots: string[]): Promise<string[]> {
  const paths = new Set<string>()
  for (const root of roots) {
    if (!existsSync(root)) continue
    paths.add(resolve(root))
    const own = gitDirectory(root)
    if (own) { paths.add(own); continue }
    // RepositoryScanner: the repositories directly under a parent folder root.
    try {
      for (const entry of await readdir(root, { withFileTypes: true })) {
        if (!entry.isDirectory() || entry.name.startsWith('.')) continue
        const directory = gitDirectory(join(root, entry.name))
        if (directory) paths.add(directory)
      }
    } catch {}
  }
  return [...paths].sort()
}

export function watchWorkspace(paths: string[], changed: () => void): () => void {
  let timer: ReturnType<typeof setTimeout> | undefined
  let stopped = false
  const schedule = () => {
    if (stopped) return
    clearTimeout(timer)
    timer = setTimeout(() => { if (!stopped) changed() }, 250)
  }
  const watchers: FSWatcher[] = []
  for (const path of paths) {
    try {
      const watcher = watch(path, { recursive: true, persistent: false }, (_type, name) => {
        // Git's own lock files come and go around every operation, including the rescan's status read.
        if (typeof name === 'string' && name.endsWith('.lock')) return
        schedule()
      })
      watcher.on('error', () => {})
      watchers.push(watcher)
    } catch {}
  }
  return () => {
    stopped = true
    clearTimeout(timer)
    for (const watcher of watchers) watcher.close()
  }
}

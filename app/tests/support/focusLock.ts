/**
 * The app-focus lock across Playwright workers. A case that counts the app coming to the front
 * (app.focus, through `refocusApp`) runs alone: another worker's app launching, coming forward or
 * quitting would move the focus and count as an activation the native suite, which runs one app
 * at a time, never sees. Such a case carries an `app-focus` annotation (not a tag, which the runner's
 * case-ID grep would see) and holds the lock exclusively; every
 * other case holds it shared, so it starts only when no focus case runs and a focus case starts
 * once the running ones have finished. Holders are files named with their worker's pid, so a
 * worker that died leaves nothing that blocks the others.
 */
import { mkdirSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const directory = join(tmpdir(), 'playhouse-electron-focus-lock')
const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))

function alive(pid: number) {
  try { process.kill(pid, 0); return true } catch (error) { return (error as NodeJS.ErrnoException).code === 'EPERM' }
}

/** The live holders of one kind (`w` exclusive, `r` shared), clearing those of dead workers. */
function holders(kind: 'w' | 'r', except?: string): string[] {
  return readdirSync(directory).filter(name => {
    if (!name.startsWith(kind + '-') || name === except) return false
    const pid = Number(name.split('-')[1])
    if (alive(pid)) return true
    rmSync(join(directory, name), { force: true })
    return false
  })
}

/** Takes the lock, exclusively for a focus case; resolves with its release. */
export async function acquireFocusLock(exclusive: boolean): Promise<() => void> {
  mkdirSync(directory, { recursive: true })
  const name = `${exclusive ? 'w' : 'r'}-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2)}`
  const path = join(directory, name)
  for (;;) {
    // A focus case goes first: a shared holder steps back while one waits or runs.
    if (holders('w', name).length === 0) {
      writeFileSync(path, '')
      const writers = holders('w', name)
      if (!exclusive && writers.length === 0) break
      // Two focus cases arriving together: the one whose name sorts first goes.
      if (exclusive && writers.every(other => other > name)) {
        while (holders('r').length > 0) await sleep(200)
        break
      }
      rmSync(path, { force: true })
    }
    await sleep(200)
  }
  return () => rmSync(path, { force: true })
}

import { spawn, spawnSync } from 'node:child_process'
import { mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'

/**
 * Another process holding one of Playhouse's POSIX record locks (fcntl F_WRLCK), as the native
 * TaskOperationLockBarrier, ConversationTurnLockBarrier and TaskStoreWriteLockBarrier do. A
 * python3 child takes the lock, so it is held by a different process than the daemon's.
 */
export type HeldLock = { release(): Promise<void> }

export async function holdLock(path: string): Promise<HeldLock> {
  mkdirSync(dirname(path), { recursive: true })
  const child = spawn('python3', ['-c', `
import fcntl, os, sys
descriptor = os.open(sys.argv[1], os.O_CREAT | os.O_RDWR, 0o600)
fcntl.lockf(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
print("locked", flush=True)
sys.stdin.read()
`, path], { stdio: ['pipe', 'pipe', 'pipe'] })
  let errors = ''
  child.stderr.on('data', chunk => { errors += chunk })
  await new Promise<void>((resolve, reject) => {
    child.stdout.on('data', chunk => { if (String(chunk).includes('locked')) resolve() })
    child.on('exit', status => reject(Error(`Could not hold ${path} (${status}): ${errors}`)))
  })
  const exited = new Promise<void>(resolve => child.on('exit', () => resolve()))
  return {
    async release() {
      if (child.exitCode !== null) return
      child.stdin.end()
      await exited
    }
  }
}

export const taskOperationLock = (dataDirectory: string, taskID: string) => join(dataDirectory, 'task-operation-locks', `${taskID}.lock`)
export const conversationTurnLock = (dataDirectory: string, taskID: string) => join(dataDirectory, 'conversation-turn-locks', `${taskID}.lock`)

/** ConversationTurnLockBarrier.isHeldByAnotherProcess: probes the lock without keeping it. */
export function isLockHeld(path: string): boolean {
  const result = spawnSync('python3', ['-c', `
import fcntl, os, sys
try:
    descriptor = os.open(sys.argv[1], os.O_RDWR)
except FileNotFoundError:
    print("free"); sys.exit(0)
try:
    fcntl.lockf(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    fcntl.lockf(descriptor, fcntl.LOCK_UN)
    print("free")
except OSError:
    print("held")
`, path], { encoding: 'utf8' })
  return result.stdout.trim() !== 'free'
}

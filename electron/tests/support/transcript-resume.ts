import { spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import type { ElectronApplication, Page } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'

/**
 * The native restart and resume helpers (PlayhouseUITestSupport03, ConversationTurnLockWaiter,
 * restartProvider, assertSettledTurnShowsOnce) for the Electron conversation cases: the daemon's
 * process and the processes its manifests record, killing the daemon as a crash would, the
 * provider fixtures' JSON-lines logs, a test-held conversation-turn reservation and the
 * transcript's visible running state.
 *
 * Each Electron test profile already has its own bridge service and socket (profile.mjs), so a
 * case may kill its daemon without the private service name the native cases create.
 */

/** A process an agent manifest recorded (AgentProcessIdentity): its pid and start time in microseconds. */
export type AgentProcess = { pid?: number; startTime?: number; [key: string]: unknown }
export type AgentManifest = { kind: 'codex' | 'claude' | 'opencode'; path: string; manifest: Record<string, any> }

function readJSON(path: string): Record<string, any> | undefined {
  try { return JSON.parse(readFileSync(path, 'utf8')) } catch { return undefined }
}

const entries = (directory: string) => existsSync(directory) ? readdirSync(directory) : []

/** agentManifests: the shared Codex servers, Claude runs and OpenCode servers this profile's data folder recorded. */
export function agentManifests(playhouse: Playhouse): AgentManifest[] {
  const found: AgentManifest[] = []
  const flat = (kind: 'codex' | 'opencode', folder: string) => {
    const directory = join(playhouse.dataDirectory, folder)
    for (const name of entries(directory)) {
      if (!name.endsWith('.json') || name.startsWith('.')) continue
      const manifest = readJSON(join(directory, name))
      if (manifest) found.push({ kind, path: join(directory, name), manifest })
    }
  }
  flat('codex', 'codex-runs')
  const runs = join(playhouse.dataDirectory, 'provider-runs')
  for (const folder of entries(runs)) {
    const path = join(runs, folder, 'run.json')
    const manifest = readJSON(path)
    if (manifest) found.push({ kind: 'claude', path, manifest })
  }
  flat('opencode', 'opencode-runs')
  return found
}

/** A process that still runs and has not exited into a zombie. */
export function processRunning(pid: number | undefined): boolean {
  if (!pid || pid <= 0) return false
  try { process.kill(pid, 0) } catch { return false }
  const state = spawnSync('ps', ['-o', 'stat=', '-p', String(pid)], { encoding: 'utf8' })
  return state.status === 0 && state.stdout.trim() !== '' && !state.stdout.trim().startsWith('Z')
}

/**
 * agentIsAlive: the process a manifest recorded, while it still runs as that process. The native
 * check compares the kernel's start time to the microsecond; ps reports it to the second here, so
 * on macOS the start time must match within a second (a reused pid would start later). Linux
 * reports no comparable wall-clock start through ps, so there the pid's liveness decides.
 */
export function agentIsAlive(recorded: AgentProcess | undefined): boolean {
  const pid = typeof recorded?.pid === 'number' ? recorded.pid : undefined
  if (!processRunning(pid)) return false
  if (process.platform !== 'darwin' || typeof recorded?.startTime !== 'number' || recorded.startTime <= 0) return true
  const started = spawnSync('ps', ['-o', 'lstart=', '-p', String(pid)], { encoding: 'utf8', env: { ...process.env, LC_ALL: 'C', TZ: 'UTC' } })
  const seconds = Date.parse(`${started.stdout.trim()} UTC`) / 1000
  if (Number.isNaN(seconds)) return true
  return Math.abs(seconds - recorded.startTime / 1_000_000) <= 1.5
}

/**
 * agentManifest: this profile's live agent of a kind, newest first; a title-generation server
 * started earlier under another key can still be listed while it idles out.
 */
export function agentManifest(playhouse: Playhouse, kind: AgentManifest['kind']): AgentManifest | undefined {
  const service = playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME
  const rank = (entry: AgentManifest) => [agentIsAlive(entry.manifest.process) ? 1 : 0, Number(entry.manifest.createdAt ?? 0)]
  return agentManifests(playhouse)
    .filter(entry => entry.kind === kind && entry.manifest.serviceName === service)
    .sort((first, second) => {
      const [a, b] = [rank(first), rank(second)]
      return b[0] - a[0] || b[1] - a[1]
    })[0]
}

/**
 * daemonProcessID: the daemon's process ID from `status`, or undefined when nothing answers.
 * Unlike `cli`, a failed connection is not a test failure. (`status` starts a daemon on demand.)
 */
export function daemonPID(playhouse: Playhouse): number | undefined {
  const result = spawnSync(join(playhouse.bin, 'playhouse-cli'), ['status'], { env: playhouse.env, encoding: 'utf8', timeout: 60_000 })
  if (result.status !== 0) return undefined
  try {
    const id = JSON.parse(result.stdout.trim().split('\n').pop() ?? '').result?.processID
    return typeof id === 'number' ? id : undefined
  } catch {
    return undefined
  }
}

/**
 * daemonLogProcessIDs: every daemon that started on this profile's socket, from the log the
 * launcher keeps beside it (BridgeSocket: `<socket>.log`, each line `playhouse-daemon[pid]: …`).
 * Reading it starts no daemon, so it tells which process started one.
 */
export function daemonLogPIDs(playhouse: Playhouse): number[] {
  const log = playhouse.socket + '.log'
  if (!existsSync(log)) return []
  return [...new Set([...readFileSync(log, 'utf8').matchAll(/playhouse-daemon\[(\d+)\]/g)].map(match => Number(match[1])))]
}

/** killDaemon: kills this profile's running daemon as a crash would and waits for it to exit. */
export async function killDaemon(playhouse: Playhouse): Promise<number> {
  const pid = daemonPID(playhouse)
  expect(pid, 'The profile\'s daemon should be running.').toBeTruthy()
  process.kill(pid!, 'SIGKILL')
  await expect.poll(() => processRunning(pid), { timeout: 10_000, message: 'The killed daemon should exit.' }).toBe(false)
  return pid!
}

/** historyTexts: the texts of every message in the task's history. */
export function historyTexts(playhouse: Playhouse, taskID: string): string[] {
  return ((playhouse.cli('conversation', 'history', taskID).messages ?? []) as any[])
    .map(message => message.text).filter((text): text is string => typeof text === 'string')
}

/** How many times `needle` occurs in `text`. */
export const occurrences = (text: string, needle: string) => text.split(needle).length - 1

/** waitForStatus: polls `task get` until the task has `status`. */
export async function waitForStatus(playhouse: Playhouse, taskID: string, status: string, timeout = 30_000, message?: string) {
  await expect.poll(() => {
    try { return playhouse.cli('task', 'get', taskID).status } catch { return undefined }
  }, { timeout, message: message ?? `The task should reach ${status}.` }).toBe(status)
}

/** jsonLines: a fixture's JSON-lines log, one value per line (fragments allowed). */
export function jsonLines(path: string): any[] {
  if (!existsSync(path)) return []
  return readFileSync(path, 'utf8').split('\n').filter(line => line.trim()).flatMap(line => {
    try { return [JSON.parse(line)] } catch { return [] }
  })
}

export const touch = (path: string) => writeFileSync(path, '')

/** The streamed event lines a CLI command printed before its final response. */
export function streamedEvents(stdout: string): Record<string, any>[] {
  const lines = stdout.trim().split('\n').filter(Boolean)
  return lines.slice(0, -1).flatMap(line => {
    try { return [JSON.parse(line)] } catch { return [] }
  })
}

/** The live text the `text_delta` events of a stream carried, in order. */
export const streamedText = (events: Record<string, any>[]) =>
  events.filter(event => event.type === 'text_delta').map(event => String(event.payload?.text ?? '')).join('')

/**
 * ConversationTurnLockWaiter: takes a task's conversation-turn reservation as soon as the process
 * holding it lets go. A python3 child blocks on the POSIX record lock (F_SETLKW) the daemon holds,
 * so the kernel hands it the lock the moment that daemon dies, long before a daemon started next
 * could see the reservation free.
 */
export class TurnLockWaiter {
  private readonly child
  private readonly acquired: Promise<boolean>
  private held = false

  private constructor(path: string, ready: (value: void) => void) {
    mkdirSync(dirname(path), { recursive: true })
    this.child = spawn('python3', ['-I', '-c', `
import fcntl, os, sys
descriptor = os.open(sys.argv[1], os.O_CREAT | os.O_RDWR, 0o600)
print("waiting", flush=True)
fcntl.lockf(descriptor, fcntl.LOCK_EX)
print("locked", flush=True)
sys.stdin.read()
`, path], { stdio: ['pipe', 'pipe', 'pipe'] })
    let output = ''
    this.acquired = new Promise<boolean>(resolve => {
      this.child.stdout.on('data', chunk => {
        output += String(chunk)
        if (output.includes('waiting')) ready()
        if (output.includes('locked')) resolve(true)
      })
      this.child.on('exit', () => resolve(false))
    })
  }

  /** Starts waiting for the lock at `path`; resolves once the waiter is about to block on it. */
  static async start(path: string): Promise<TurnLockWaiter> {
    let ready!: (value: void) => void
    const started = new Promise<void>(resolve => { ready = resolve })
    const waiter = new TurnLockWaiter(path, ready)
    await started
    // The print precedes the blocking call by a few instructions; let it reach the kernel's wait.
    await new Promise(resolve => setTimeout(resolve, 100))
    return waiter
  }

  /** Whether the lock came to the waiter within `timeout` milliseconds. */
  async waitUntilHeld(timeout: number): Promise<boolean> {
    if (this.held) return true
    this.held = await Promise.race([this.acquired, new Promise<boolean>(resolve => setTimeout(() => resolve(false), timeout))])
    return this.held
  }

  /** Lets go of the lock, or of the wait for it, so the waiter can never take it later and keep it. */
  async release() {
    if (this.child.exitCode !== null || this.child.signalCode !== null) return
    const exited = new Promise<void>(resolve => this.child.on('exit', () => resolve()))
    if (this.held) this.child.stdin.end()
    else this.child.kill('SIGKILL')
    await exited
  }
}

/**
 * restartProvider: stops the case's own fixture provider (its path is unique to the profile) so
 * the next send relaunches it and resumes the thread, as after a provider restart: pkill by path,
 * then the shared Codex app-server through the pid its manifest records.
 */
export async function restartProvider(playhouse: Playhouse, executable: string) {
  spawnSync('pkill', ['-f', executable])
  const resolved = realpathSync(executable)
  const servers = agentManifests(playhouse)
    .filter(entry => entry.kind === 'codex' && entry.manifest.resolvedExecutablePath === resolved && agentIsAlive(entry.manifest.process))
    .map(entry => entry.manifest.process as AgentProcess)
  for (const server of servers) {
    try { process.kill(server.pid!, 'SIGTERM') } catch {}
  }
  await expect.poll(() => servers.every(server => !agentIsAlive(server)), {
    timeout: 10_000, message: `The fixture's Codex app-server should stop: ${executable}`
  }).toBe(true)
  await expect.poll(() => spawnSync('pgrep', ['-f', executable]).status !== 0, {
    timeout: 10_000, message: `The fixture provider did not stop: ${executable}`
  }).toBe(true)
}

/**
 * The transcript's running state. The native cases read it from the composer's Stop button,
 * which Electron 09 ports; the Electron transcript shows a running turn that has no final answer
 * yet as Working for in its disclosure, or as Thinking while it has reported nothing to list
 * (TaskConversationView.isDisplayingActiveResponse, activityList).
 */
export const workingIndicator = (page: Page) =>
  page.locator('[data-testid="codex-working-duration"], [data-testid="codex-activity-thinking"]').first()

/** Assistant message rows whose label is exactly `text` (identifier BEGINSWITH assistant-message- AND label == text). */
export const assistantRows = (page: Page, text: string) =>
  page.locator(`[data-testid^="assistant-message-"][aria-label=${JSON.stringify(text)}]`)

/**
 * assertSettledTurnShowsOnce: a settled turn shows each text exactly once, as its answer or as a
 * progress message inside the expanded Worked for section.
 */
export async function expectSettledTurnShowsOnce(page: Page, texts: string[]) {
  const disclosure = page.getByTestId('codex-activity-disclosure')
  try {
    await disclosure.first().waitFor({ state: 'attached', timeout: 5_000 })
    if ((await disclosure.first().getAttribute('data-accessibility-value')) !== 'Expanded, down chevron') await disclosure.first().click()
  } catch {}
  const details = page.getByTestId('codex-activity-details')
  for (const text of texts) {
    await expect.poll(async () => {
      const answers = await assistantRows(page, text).count()
      const progress = await details.count()
        ? await details.locator('[data-testid^="codex-progress-message-"]').evaluateAll(
          (rows, wanted) => rows.filter(row => (row as HTMLElement).innerText.trim() === wanted).length, text)
        : 0
      return answers + progress
    }, { timeout: 15_000, message: `The window shows ${text} exactly once.` }).toBe(1)
  }
}

/**
 * relaunchApp: the window closes and opens again on the same profile and daemon, and waits for
 * the board.
 */
export async function relaunch(playhouse: Playhouse, app: ElectronApplication): Promise<{ app: ElectronApplication; page: Page }> {
  await app.close()
  const next = await playhouse.launch()
  const page = await next.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title'), 'The relaunched app opens on the board.').toBeVisible({ timeout: 20_000 })
  return { app: next, page }
}

/** A path with its symbolic links resolved while it exists (the native `resolvingSymlinksInPath`). */
export function resolved(path: string | undefined): string | undefined {
  if (path === undefined) return undefined
  try { return realpathSync(path) } catch { return path }
}

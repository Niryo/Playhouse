import { createConnection } from 'node:net'
import { test as base, expect, _electron, type ElectronApplication, type Locator, type Page } from '@playwright/test'
import { spawn, spawnSync, type ChildProcess } from 'node:child_process'
import { createHash } from 'node:crypto'
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { acquireFocusLock } from './focusLock'

/**
 * Moves the real macOS cursor into the menu bar, which no window covers. Playwright's pointer is
 * synthetic, but a window another worker opens under the real cursor gets real pointer moves at
 * the cursor's position, which would override the hover a case set up (the page labels', a
 * comment's). Only the system cursor moves; nothing in the app is changed.
 */
function parkSystemCursor() {
  if (process.platform !== 'darwin') return
  spawnSync('osascript', ['-l', 'JavaScript', '-e', "ObjC.import('CoreGraphics'); $.CGWarpMouseCursorPosition($.CGPointMake(4, 4))"], { stdio: 'ignore', timeout: 5_000 })
}

/**
 * Isolated real-store Electron profiles for the Playwright parity suite.
 *
 * Each profile owns an Electron instance, CLI launcher, SQLite store, preferences,
 * worktrees and socket. Git fixtures are committed repositories inside the profile.
 */

export const electronRoot = resolve(__dirname, '../..')
export const repositoryRoot = resolve(process.env.PLAYHOUSE_REPOSITORY || join(electronRoot, '..'))
export const artifacts = resolve(process.env.PLAYHOUSE_ELECTRON_ARTIFACTS || join(electronRoot, 'test-results', 'artifacts'))
const OWNER = '.playhouse-electron-fixture'
const OWNER_CONTENTS = 'Playhouse Electron Playwright tests own this profile (v1).\n'
/** Native fixture tasks carry this prompt, then clear it (PlayhouseUITests.fixtureTaskPrompt). */
export const fixtureTaskPrompt = 'Fixture task description.'
/** The worktree label the native UI cases launch with, which titles the window. */
export const windowLabel = 'Playhouse UI Test Worktree'
export const windowTitle = `Playhouse — ${windowLabel}`

export type CLIFailure = { ok?: boolean; status: number | null; code?: string; message?: string }
export type Task = { id: string; title: string; status: string; [key: string]: unknown }
/** A CLI command left running; finish() waits for its exit and last JSON response. */
export type RunningCLI = {
  readonly running: boolean
  finish(timeout?: number): Promise<{ status: number | null; response: any; stdout: string; stderr: string }>
}

export class Playhouse {
  readonly apps: ElectronApplication[] = []
  private profileUsed = false
  constructor(
    readonly root: string,
    readonly bin: string,
    readonly env: NodeJS.ProcessEnv,
    readonly dataDirectory: string,
    readonly socket: string,
    /** The DEBUG test identity dev-bin.mjs gave this profile's CLI and daemon. */
    readonly electronID: string,
    /** The managed task-worktree root profile.mjs requests for the daemon. */
    readonly worktreeDirectory: string
  ) {}

  private run(args: string[], extraEnvironment: NodeJS.ProcessEnv = {}) {
    this.profileUsed = true
    const result = spawnSync(join(this.bin, 'playhouse-cli'), args, {
      env: { ...this.env, ...extraEnvironment }, encoding: 'utf8', timeout: 60_000, maxBuffer: 64 * 1024 * 1024
    })
    const line = result.stdout.trim().split('\n').pop() ?? ''
    let response: { version?: number; ok?: boolean; result?: unknown; error?: { code?: string; message?: string } } = {}
    try { response = JSON.parse(line) } catch {}
    return { result, response }
  }

  /** Runs the app-bundled CLI against this profile's daemon and returns its result. */
  cli<T = any>(...args: string[]): T {
    return this.cliWith<T>({}, ...args)
  }

  /** Runs a CLI command that prints plain text (help), returning its output. */
  cliText(...args: string[]): string {
    this.profileUsed = true
    const result = spawnSync(join(this.bin, 'playhouse-cli'), args, { env: this.env, encoding: 'utf8', timeout: 60_000 })
    const text = result.stdout + result.stderr
    expect(result.status, `CLI ${args.join(' ')} exited unexpectedly: ${text}`).toBe(0)
    return text
  }

  /** Runs a CLI command that must fail, returning its error. */
  cliFailure(...args: string[]): CLIFailure {
    return this.cliFailureWith({}, ...args)
  }

  /** As cli(), with extra environment (a provider fixture, a gh fixture's PATH). */
  cliWith<T = any>(environment: NodeJS.ProcessEnv, ...args: string[]): T {
    const { result, response } = this.run(args, environment)
    expect(result.status, `CLI ${args.join(' ')} exited unexpectedly: ${result.stdout} ${result.stderr}`).toBe(0)
    expect(response.version).toBe(1)
    // As the native runCLI: a task created with the fixture prompt has it cleared right away, so
    // its conversation opens with an empty composer. Cases that test the prompt pass their own.
    const created = response.result as { id?: string } | undefined
    if (args[0] === 'task' && args[1] === 'create' && args.includes(fixtureTaskPrompt) && created?.id) {
      this.run(['task', 'prompt', created.id, '--text', ''], environment)
    }
    return response.result as T
  }

  cliFailureWith(environment: NodeJS.ProcessEnv, ...args: string[]): CLIFailure {
    const { result, response } = this.run(args, environment)
    // The CLI's exit status names the kind of failure (PlayhouseCLIUtilities.exitStatus).
    const statuses: Record<string, number> = { invalid_argument: 2, unsupported_version: 2, unknown_command: 2, not_found: 3, service_unavailable: 69 }
    expect(result.status, `CLI ${args.join(' ')} should fail with its error's exit status: ${result.stdout} ${result.stderr}`)
      .toBe(statuses[response.error?.code ?? ''] ?? 1)
    return { ok: response.ok, status: result.status, code: response.error?.code, message: response.error?.message }
  }

  /**
   * Starts a CLI command that keeps running (a held fixture turn), as the native cases start a
   * Process; `finish()` waits for it and returns its last JSON line.
   */
  startCLI(environment: NodeJS.ProcessEnv, ...args: string[]): RunningCLI {
    this.profileUsed = true
    const child = spawn(join(this.bin, 'playhouse-cli'), args, { env: { ...this.env, ...environment }, stdio: ['ignore', 'pipe', 'pipe'] })
    let stdout = '', stderr = ''
    child.stdout.on('data', chunk => { stdout += chunk })
    child.stderr.on('data', chunk => { stderr += chunk })
    const exited = new Promise<number | null>(resolve => child.on('exit', status => resolve(status)))
    this.running.push(child)
    return {
      get running() { return child.exitCode === null && child.signalCode === null },
      async finish(timeout = 60_000) {
        const status = await Promise.race([exited, new Promise<'timeout'>(resolve => setTimeout(() => resolve('timeout'), timeout))])
        expect(status, `CLI ${args.join(' ')} should finish: ${stdout} ${stderr}`).not.toBe('timeout')
        const line = stdout.trim().split('\n').pop() ?? ''
        let response: any = {}
        try { response = JSON.parse(line) } catch {}
        return { status: status as number | null, response, stdout, stderr }
      }
    }
  }

  /**
   * A Codex app-server fixture named for its behavior, as the UI suites install them
   * (scripts/install-ui-provider-fixtures.sh): the fixture and its modules in this profile.
   */
  codexFixture(behavior: string): string {
    const directory = join(this.root, 'fixtures', 'codex')
    mkdirSync(directory, { recursive: true })
    // The daemon runs a provider override only from a folder a test marks as its own
    // (ConversationProviderFixture.ownsDirectory); otherwise it would start the machine's Codex.
    writeFileSync(join(directory, '.playhouse-codex-fixture-owner'), 'Playhouse test owns this Codex protocol fixture (v1).\n')
    const sources = join(repositoryRoot, 'scripts/fixtures')
    for (const module of readdirSync(sources).filter(name => /_fixture_.*\.py$/.test(name))) {
      copyFileSync(join(sources, module), join(directory, module))
    }
    const executable = join(directory, `codex-fixture-${behavior}`)
    copyFileSync(join(sources, 'codex-app-server-fixture.py'), executable)
    chmodSync(executable, 0o755)
    for (const suffix of ['.history', '.hold-release', '.outcome-hold', '.turn-active', '.turn-release']) rmSync(executable + suffix, { force: true })
    return executable
  }

  /**
   * A Claude Code protocol fixture named for its case, as installClaudeFixtureExecutable installs
   * scripts/install-ui-provider-fixtures.sh's claude-fixture-ui: the fixture and its modules in
   * this profile, in a folder marked as the test's own so the daemon runs it.
   */
  claudeFixture(name: string): string {
    const directory = join(this.root, 'fixtures', 'claude')
    mkdirSync(directory, { recursive: true })
    writeFileSync(join(directory, '.playhouse-claude-fixture-owner'), 'Playhouse test owns this Claude Code protocol fixture (v1).\n')
    const sources = join(repositoryRoot, 'scripts/fixtures')
    for (const module of readdirSync(sources).filter(name => /_fixture_.*\.py$/.test(name))) {
      copyFileSync(join(sources, module), join(directory, module))
    }
    const executable = join(directory, name)
    copyFileSync(join(sources, 'claude-code-fixture.py'), executable)
    chmodSync(executable, 0o755)
    rmSync(executable + '.history', { force: true })
    return executable
  }

  /** The turns a Claude fixture recorded (`<executable>.history`), oldest first. */
  claudeTurns(executable: string): { userText?: string; arguments: string[]; sessionID?: string }[] {
    const history = executable + '.history'
    if (!existsSync(history)) return []
    try { return JSON.parse(readFileSync(history, 'utf8')).turns ?? [] } catch { return [] }
  }

  /** claudeFixturePrompts: what each recorded turn sent. */
  claudePrompts(executable: string): string[] {
    return this.claudeTurns(executable).map(turn => turn.userText).filter((text): text is string => typeof text === 'string')
  }

  /** Electron keeps the canonical /private prefix on macOS. Preserve symlink paths supplied by the fixture. */
  stored(path: string): string {
    return process.platform === 'darwin' ? path.replace(/^\/(tmp|var|etc)(?=\/|$)/, '/private/$1') : path
  }

  /** The daemon's correlated diagnostics (Diagnostics.jsonl in the data directory). */
  diagnostics(): Record<string, any>[] {
    const log = join(this.dataDirectory, 'Diagnostics.jsonl')
    if (!existsSync(log)) return []
    return readFileSync(log, 'utf8').split('\n').filter(Boolean).flatMap(line => {
      try { return [JSON.parse(line)] } catch { return [] }
    })
  }

  private readonly running: ChildProcess[] = []
  private readonly duplicateMessages: string[] = []

  tasks(): Task[] {
    return this.cli<{ tasks: Task[] }>('task', 'list').tasks
  }

  taskID(title: string): string {
    const task = this.tasks().find(candidate => candidate.title === title)
    expect(task, `A task named ${title} exists`).toBeTruthy()
    return task!.id
  }

  /** As the native createTaskFixture: a task with the fixture prompt, which is then cleared. */
  createTaskFixture(title: string, options: { repository?: string; roots?: string[] } = {}): string {
    const args = ['task', 'create', '--title', title, '--prompt', fixtureTaskPrompt]
    for (const root of options.roots ?? []) args.push('--root', root)
    if (options.repository) args.push('--repo', options.repository)
    const created = this.cli<Task>(...args)
    expect(created.title).toBe(title)
    return created.id
  }

  /** Puts tasks in a board column directly, as a finished turn would (scripts/seed-task-status.swift). */
  seedTaskStatus(status: string, taskIDs: string[]) {
    const result = spawnSync(seeder('seed-task-status'), [this.dataDirectory, status, ...taskIDs], { encoding: 'utf8' })
    expect(result.status, `The task statuses should be seeded: ${result.stdout}${result.stderr}`).toBe(0)
    expect(result.stdout).toContain(`as ${status}`)
  }

  /**
   * seedLegacyStandaloneChatTask: a standalone chat left in the store as a hidden board task, as an
   * earlier build kept it (scripts/seed-legacy-standalone-chat-task.swift); returns its ID.
   */
  seedLegacyStandaloneChatTask(sessionID = 'legacy-chat-session'): string {
    // The seeder writes into the store a Playhouse process has opened; listing tasks with none
    // stored yet migrates nothing.
    this.cli('task', 'list')
    const result = spawnSync(seeder('seed-legacy-standalone-chat-task'), [this.dataDirectory, sessionID], { encoding: 'utf8' })
    expect(result.status, `The legacy hidden chat task should be seeded: ${result.stdout}${result.stderr}`).toBe(0)
    return result.stdout.trim().split('\n').pop()!
  }

  /** Links a pull request to a task's worktree, as GitHub would have (scripts/seed-task-pr-link.swift). */
  seedTaskPullRequest(taskID: string, number: number, url: string, repositoryIndex?: number) {
    // The repository index picks another of the task's worktrees (seedTaskPullRequest's repositoryIndex).
    const args = [this.dataDirectory, taskID, String(number), url, ...(repositoryIndex === undefined ? [] : [String(repositoryIndex)])]
    const result = spawnSync(seeder('seed-task-pr-link'), args, { encoding: 'utf8' })
    expect(result.status, `The task's pull request should be seeded: ${result.stdout}${result.stderr}`).toBe(0)
    expect(result.stdout + result.stderr).toContain(`Seeded linked PR #${number}`)
  }

  /**
   * The gh fixture (scripts/fixtures/gh-fixture.sh) first on the daemon's PATH, with every pull
   * request in `numbers` unmerged; as makeGitHubStateFixture, it must come before the daemon starts.
   */
  ghFixture(numbers: number[]): { state: string } {
    expect(this.profileUsed, 'The gh fixture is set up before the daemon starts.').toBe(false)
    const directory = join(this.dataDirectory, 'fixtures', 'gh-fixture')
    mkdirSync(join(directory, 'started'), { recursive: true })
    const gh = join(directory, 'gh')
    copyFileSync(join(repositoryRoot, 'scripts/fixtures/gh-fixture.sh'), gh)
    chmodSync(gh, 0o755)
    const state = join(directory, 'state')
    writeFileSync(state, numbers.map(number => `${number}=unmerged`).join('\n') + '\n')
    Object.assign(this.env, {
      PATH: `${directory}:${this.env.PATH ?? '/usr/bin:/bin'}`,
      PLAYHOUSE_E2E_GH_STATE_PATH: state,
      PLAYHOUSE_E2E_GH_CALL_LOG: join(directory, 'calls'),
      PLAYHOUSE_E2E_GH_CREATE_LOG: join(directory, 'create-calls'),
      PLAYHOUSE_E2E_GH_DETECT_LOG: join(directory, 'detect-calls'),
      PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH: join(directory, 'fail-create-attempt'),
      PLAYHOUSE_E2E_GH_CREATE_FIRST_NUMBER: '501',
      PLAYHOUSE_E2E_GH_STARTED_DIRECTORY: join(directory, 'started'),
      PLAYHOUSE_E2E_GH_EXPECTED_IDS: numbers.join(' '),
      // PlayhouseUITests.prCheckCooldownEnvironment
      PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS: '3', PLAYHOUSE_E2E_PR_STATUS_CACHE_SECONDS: '1'
    })
    return { state }
  }

  /** A committed Git repository fixture with a clean main branch, inside this profile. */
  repository(name = 'primary'): string {
    const directory = join(this.root, 'fixtures', name)
    if (existsSync(directory)) return directory
    mkdirSync(directory, { recursive: true })
    writeFileSync(join(directory, 'README.md'), `# ${name}\n\nPlayhouse Electron parity fixture.\n`)
    const git = (...args: string[]) => {
      const result = spawnSync('git', ['-C', directory, ...args], { encoding: 'utf8' })
      if (result.status !== 0) throw Error(`git ${args.join(' ')}: ${result.stderr}`)
      return result.stdout
    }
    git('init', '--initial-branch=main')
    git('config', 'user.name', 'Playhouse Electron Test')
    git('config', 'user.email', 'playhouse-electron-test@example.invalid')
    git('add', '.')
    git('commit', '-m', 'Create clean Playhouse Electron fixture')
    expect(git('status', '--porcelain')).toBe('')
    return directory
  }

  /**
   * A case launched without a folder starts on a usable board, as the native cases do by setting
   * one at launch and clearing it (clearsParentAfterLaunch): the Suggestions from prompt can't be dismissed and would cover it.
   * The prompt's own case passes `asksForFolder`.
   */
  async launch(options: { asksForFolder?: boolean } = {}): Promise<ElectronApplication> {
    await this.closeBootstrap()
    parkSystemCursor()
    const app = await _electron.launch({
      args: ['.'], cwd: electronRoot, env: {
        ...this.env, PLAYHOUSE_ELECTRON_PROFILE: this.root,
        ...(options.asksForFolder ? {} : { PLAYHOUSE_E2E_SKIP_LAUNCH_FOLDER_PROMPT: '1' })
      } as Record<string, string>
    })
    this.profileUsed = true
    this.apps.push(app)
    // The renderer's warnings and errors go to the test's output, so a failure says why.
    app.on('window', page => page.on('console', message => {
      if (message.type() === 'warning' || message.type() === 'error') console.warn(`[renderer ${message.type()}] ${message.text()}`)
      // The store drops a message listed twice to keep its keyed rows working; a test still fails on it.
      if (message.text().startsWith('Transcript message listed twice')) this.duplicateMessages.push(message.text())
    }))
    return app
  }

  // A CLI call can precede Playwright, for example when a test seeds the store.
  // Only stop the isolated Electron instance started for this test's setup.
  async closeBootstrap() {
    // Checking status via the CLI would start a new app on a stale socket.
    if (!existsSync(this.socket)) return
    const listening = await new Promise<boolean>(resolve => {
      const probe = createConnection(this.socket)
      probe.once('error', () => resolve(false))
      probe.once('connect', () => { probe.destroy(); resolve(true) })
    })
    if (!listening) return
    const status = this.cli<{ fixtureBootstrap?: boolean; processID: number }>('status')
    if (!status.fixtureBootstrap) return
    process.kill(status.processID, 'SIGTERM')
    await expect.poll(() => {
      try { process.kill(status.processID, 0); return false }
      catch (error) { return (error as NodeJS.ErrnoException).code === 'ESRCH' && !existsSync(this.socket) }
    }, { timeout: 15000 }).toBe(true)
  }

  async close() {
    for (const app of this.apps.splice(0)) await app.close().catch(() => {})
    for (const child of this.running.splice(0)) if (child.exitCode === null) child.kill()
    await this.closeBootstrap()
    // Remove only a profile this harness created and marked.
    if (readFileSync(join(this.root, OWNER), 'utf8') === OWNER_CONTENTS) rmSync(this.root, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 })
    // Checked after the cleanup, so a failure leaves no daemon or profile behind.
    expect(this.duplicateMessages, 'The transcript never lists a message twice.').toEqual([])
  }
}

const compiledSeeders = new Map<string, string>()
/** A task-store seeder (scripts/<name>.swift with task-store-seeding.swift), compiled once per source. */
function seeder(name: string): string {
  const compiled = compiledSeeders.get(name)
  if (compiled) return compiled
  const sources = ['scripts/task-store-seeding.swift', `scripts/${name}.swift`].map(path => join(repositoryRoot, path))
  const digest = createHash('sha256')
  for (const source of sources) digest.update(readFileSync(source))
  digest.update(process.platform + process.arch)
  const cache = join(tmpdir(), 'playhouse-electron-seeders')
  mkdirSync(cache, { recursive: true, mode: 0o700 })
  const executable = join(cache, `${name}-${digest.digest('hex').slice(0, 16)}`)
  if (!existsSync(executable)) {
    const partial = `${executable}.${process.pid}`
    const flags = ['-parse-as-library', '-swift-version', '5', '-O']
    const command = process.platform === 'darwin'
      ? ['xcrun', ['swiftc', ...flags, ...sources, '-o', partial]] as const
      : ['swiftc', [...flags, '-I', join(repositoryRoot, 'Vendor/GRDB.swift/Sources/GRDBSQLite'), ...sources, '-o', partial]] as const
    const result = spawnSync(command[0], [...command[1]], { encoding: 'utf8', timeout: 600_000 })
    if (result.status !== 0) throw Error(`Could not compile ${name}: ${result.stderr}`)
    renameSync(partial, executable)
  }
  compiledSeeders.set(name, executable)
  return executable
}

/** A fresh isolated profile; close() shuts its daemon down and removes it. */
export async function openProfile(): Promise<Playhouse> {
  // dev-bin.mjs and profile.mjs are ES modules shared with the app's main process.
  const { development } = await import('../../dev-bin.mjs')
  const { profile } = await import('../../profile.mjs')
  const root = realpathSync.native(mkdtempSync(join(tmpdir(), 'ph-electron-')))
  writeFileSync(join(root, OWNER), OWNER_CONTENTS)
  const tools = development(root)
  // profile() also creates the data directory, which Swift needs to exist before the first CLI call.
  const { env: base, request, socket } = profile(root, false, undefined, tools)
  // A system-wide TZ would change the dates the captures show.
  // The window is titled with the worktree label the native UI cases launch with.
  const env: NodeJS.ProcessEnv = {
    ...base, PLAYHOUSE_E2E_CLI_BOOTSTRAP: '1', CODEX_HOME: join(request.dataDirectory, 'codex-home'), TZ: process.env.TZ || 'UTC',
    PLAYHOUSE_WORKTREE_LABEL: windowLabel, PLAYHOUSE_WINDOW_TITLE: '',
    // As the native runners do: status sounds still play and are recorded, at volume 0, so a
    // machine without an audio device (the Linux container) records them as played.
    PLAYHOUSE_MUTE_SOUNDS: '1',
    // As the native launchApp does: no provider CLI unless the case installs a fixture (it sets
    // these before launch), so the machine's own Claude Code, Codex or OpenCode never answers a
    // case, and the sidebar's Agents info section stays hidden where the native case has none.
    PLAYHOUSE_E2E_CODEX_EXECUTABLE: process.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE || 'none',
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: process.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE || 'none',
    PLAYHOUSE_E2E_OPENCODE_EXECUTABLE: process.env.PLAYHOUSE_E2E_OPENCODE_EXECUTABLE || 'none'
  }
  return new Playhouse(root, tools.PLAYHOUSE_BIN, env, request.dataDirectory, socket, tools.PLAYHOUSE_ELECTRON_ID,
    request.worktreeDirectory!)
}

export const test = base.extend<{ playhouse: Playhouse; focusLock: void }>({
  // A case annotated app-focus runs alone (support/focusLock.ts); waiting for the others has its own timeout.
  focusLock: [async ({}, use, testInfo) => {
    const release = await acquireFocusLock(testInfo.annotations.some(annotation => annotation.type === 'app-focus'))
    try { await use() } finally { release() }
  }, { timeout: 1_200_000 }],
  playhouse: async ({ focusLock }, use) => {
    void focusLock
    const playhouse = await openProfile()
    try {
      await use(playhouse)
    } finally {
      await playhouse.close()
    }
  }
})
export { expect }

/** The case's capture folder, named like the native screen comparison expects (case ID without test_). */
export function captureDirectory(caseID: string) {
  const directory = join(artifacts, caseID.replace(/^test_/, ''))
  mkdirSync(directory, { recursive: true })
  return directory
}

/** The capture canvas of scripts/screen-snapshots/fixtures.json. */
export function referenceSize(): [number, number] {
  const manifest = JSON.parse(readFileSync(join(repositoryRoot, 'scripts/screen-snapshots/fixtures.json'), 'utf8'))
  return manifest.size
}

/** Sizes the window's content to the reference canvas, as the native case sizes its window. */
export async function sizeWindow(app: ElectronApplication, page: Page, [width, height] = referenceSize()) {
  await app.evaluate(({ BrowserWindow, screen }, [w, h]) => {
    const window = BrowserWindow.getAllWindows()[0]
    // On macOS, where the native case puts its window: against the display's trailing edge, 100
    // points down. The menu bar's menus are translucent, so what lies under them is in their crops.
    const display = screen.getPrimaryDisplay().size
    const fits = process.platform === 'darwin' && display.width >= w && display.height >= h + 100
    window.setPosition(fits ? display.width - w : 0, fits ? 100 : 0)
    window.setContentSize(w, h)
  }, [width, height])
  await expect.poll(() => page.evaluate(() => [innerWidth, innerHeight])).toEqual([width, height])
}

/** Captures the window's content at one pixel per CSS pixel, as the native references are normalized. */
export async function captureWindow(page: Page, caseID: string, fixture: string) {
  const [width, height] = referenceSize()
  expect(await page.evaluate(() => [innerWidth, innerHeight])).toEqual([width, height])
  return page.screenshot({ path: join(captureDirectory(caseID), `${fixture}.png`), scale: 'css', animations: 'disabled', caret: 'hide' })
}

/** Crops one element at its own size, as the native element fixtures do. */
export async function captureElement(locator: Locator, caseID: string, fixture: string) {
  return locator.screenshot({ path: join(captureDirectory(caseID), `${fixture}.png`), scale: 'css', animations: 'disabled', caret: 'hide' })
}

type BoardFixture = {
  initial: { key: string; title: string; repository?: string }[]
  tasks: { key: string; title: string }[]
  statuses: { status: string; tasks: string[] }[]
  labels: { name: string; tasks: string[] }[]
  epic: { title: string; tasks: string[]; expanded: boolean }
  schedules: { task: string; prompt: string; repeat: string; weekday?: string; time: string; title: string }[]
}

export function boardFixture(): BoardFixture {
  return JSON.parse(readFileSync(join(repositoryRoot, 'scripts/screen-snapshots/board-fixture.json'), 'utf8'))
}

/** The two tasks the case starts with: one with the primary repository, one with no roots. */
export function seedInitialTasks(playhouse: Playhouse): Record<string, string> {
  const ids: Record<string, string> = {}
  for (const task of boardFixture().initial) {
    if (task.repository) {
      // The native case creates this one with the CLI directly and keeps its prompt.
      ids[task.key] = playhouse.cli<Task>('task', 'create', '--title', task.title, '--prompt', fixtureTaskPrompt,
        '--repo', playhouse.repository(task.repository)).id
    } else {
      ids[task.key] = playhouse.createTaskFixture(task.title)
    }
  }
  return ids
}

/** The shared busy board, seeded in the order the native captureScreenFixtures helpers use. */
export function seedBusyBoard(playhouse: Playhouse): { ids: Record<string, string>; epic: string } {
  const fixture = boardFixture()
  const ids: Record<string, string> = {}
  for (const task of fixture.tasks) ids[task.key] = playhouse.createTaskFixture(task.title)
  for (const { status, tasks } of fixture.statuses) playhouse.seedTaskStatus(status, tasks.map(key => ids[key]))
  for (const label of fixture.labels)
    playhouse.cli('label', 'create', '--name', label.name, ...label.tasks.flatMap(key => ['--task', ids[key]]))
  const epic = playhouse.cli<{ id: string }>('epic', 'create', '--title', fixture.epic.title,
    ...fixture.epic.tasks.flatMap(key => ['--task', ids[key]])).id
  if (fixture.epic.expanded) playhouse.cli('epic', 'expand', epic)
  return { ids, epic }
}

/** The daily and weekly schedules the Scheduled Tasks popover shows once it is no longer empty. */
export function seedSchedules(playhouse: Playhouse, ids: Record<string, string>) {
  for (const schedule of boardFixture().schedules) {
    const args = ['schedule', 'set', ids[schedule.task], '--prompt', schedule.prompt, '--repeat', schedule.repeat,
      '--time', schedule.time, '--title', schedule.title]
    if (schedule.weekday) args.push('--weekday', schedule.weekday)
    playhouse.cli(...args)
  }
}

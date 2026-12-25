import { test as base, expect, _electron, type ElectronApplication, type Locator, type Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

/**
 * Isolated real-store Electron profiles for the Playwright parity suite.
 *
 * Each test gets its own DEBUG test identity (dev-bin.mjs), Swift data directory, preferences,
 * managed worktree root and bridge socket (profile.mjs), so it reaches the real GRDB store
 * through the real playhouse-daemon, exactly as the native UI cases do through runCLI. The CLI
 * and Electron share that daemon. Git fixtures are committed repositories inside the profile.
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

export type CLIFailure = { status: number | null; code?: string; message?: string }
export type Task = { id: string; title: string; status: string; [key: string]: unknown }

export class Playhouse {
  readonly apps: ElectronApplication[] = []
  private daemonUsed = false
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
    this.daemonUsed = true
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
    const { result, response } = this.run(args)
    expect(result.status, `CLI ${args.join(' ')} exited unexpectedly: ${result.stdout} ${result.stderr}`).toBe(0)
    expect(response.version).toBe(1)
    return response.result as T
  }

  /** Runs a CLI command that prints plain text (help), returning its output. */
  cliText(...args: string[]): string {
    this.daemonUsed = true
    const result = spawnSync(join(this.bin, 'playhouse-cli'), args, { env: this.env, encoding: 'utf8', timeout: 60_000 })
    const text = result.stdout + result.stderr
    expect(result.status, `CLI ${args.join(' ')} exited unexpectedly: ${text}`).toBe(0)
    return text
  }

  /** Runs a CLI command that must fail, returning its error. */
  cliFailure(...args: string[]): CLIFailure {
    const { result, response } = this.run(args)
    expect(result.status, `CLI ${args.join(' ')} should fail`).not.toBe(0)
    return { status: result.status, code: response.error?.code, message: response.error?.message }
  }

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
    this.cli('task', 'prompt', created.id, '--text', '')
    return created.id
  }

  /** Puts tasks in a board column directly, as a finished turn would (scripts/seed-task-status.swift). */
  seedTaskStatus(status: string, taskIDs: string[]) {
    const result = spawnSync(taskStatusSeeder(), [this.dataDirectory, status, ...taskIDs], { encoding: 'utf8' })
    expect(result.status, `The task statuses should be seeded: ${result.stdout}${result.stderr}`).toBe(0)
    expect(result.stdout).toContain(`as ${status}`)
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

  async launch(): Promise<ElectronApplication> {
    const app = await _electron.launch({
      args: ['.'], cwd: electronRoot, env: { ...this.env, PLAYHOUSE_ELECTRON_PROFILE: this.root } as Record<string, string>
    })
    this.daemonUsed = true
    this.apps.push(app)
    return app
  }

  async close() {
    for (const app of this.apps.splice(0)) await app.close().catch(() => {})
    if (this.daemonUsed) this.run(['daemon', 'shutdown'])
    // Remove only a profile this harness created and marked.
    if (readFileSync(join(this.root, OWNER), 'utf8') === OWNER_CONTENTS) rmSync(this.root, { recursive: true, force: true })
  }
}

let compiledSeeder: string | undefined
function taskStatusSeeder(): string {
  if (compiledSeeder) return compiledSeeder
  const sources = ['scripts/task-store-seeding.swift', 'scripts/seed-task-status.swift'].map(path => join(repositoryRoot, path))
  const digest = createHash('sha256')
  for (const source of sources) digest.update(readFileSync(source))
  digest.update(process.platform + process.arch)
  const cache = join(tmpdir(), 'playhouse-electron-seeders')
  mkdirSync(cache, { recursive: true, mode: 0o700 })
  const executable = join(cache, `seed-task-status-${digest.digest('hex').slice(0, 16)}`)
  if (!existsSync(executable)) {
    const partial = `${executable}.${process.pid}`
    const flags = ['-parse-as-library', '-swift-version', '5', '-O']
    const command = process.platform === 'darwin'
      ? ['xcrun', ['swiftc', ...flags, ...sources, '-o', partial]] as const
      : ['swiftc', [...flags, '-I', join(repositoryRoot, 'Vendor/GRDB.swift/Sources/GRDBSQLite'), ...sources, '-o', partial]] as const
    const result = spawnSync(command[0], [...command[1]], { encoding: 'utf8', timeout: 600_000 })
    if (result.status !== 0) throw Error(`Could not compile the task-status seeder: ${result.stderr}`)
    renameSync(partial, executable)
  }
  return (compiledSeeder = executable)
}

/** A fresh isolated profile; close() shuts its daemon down and removes it. */
export async function openProfile(): Promise<Playhouse> {
  // dev-bin.mjs and profile.mjs are ES modules shared with the app's main process.
  const { development } = await import('../../dev-bin.mjs')
  const { profile } = await import('../../profile.mjs')
  if (!process.env.PLAYHOUSE_BIN) throw Error('Set PLAYHOUSE_BIN to the directory with playhouse-cli and playhouse-daemon')
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'ph-electron-')))
  writeFileSync(join(root, OWNER), OWNER_CONTENTS)
  const tools = development(root)
  // profile() also creates the data directory, which Swift needs to exist before the first CLI call.
  const { env: base, request, socket } = profile(root, false, undefined, tools)
  // A system-wide TZ would change the dates the captures show.
  // The window is titled with the worktree label the native UI cases launch with.
  const env: NodeJS.ProcessEnv = {
    ...base, CODEX_HOME: join(request.dataDirectory, 'codex-home'), TZ: process.env.TZ || 'UTC',
    PLAYHOUSE_WORKTREE_LABEL: windowLabel, PLAYHOUSE_WINDOW_TITLE: ''
  }
  return new Playhouse(root, tools.PLAYHOUSE_BIN, env, request.dataDirectory, socket, tools.PLAYHOUSE_ELECTRON_ID,
    request.worktreeDirectory!)
}

export const test = base.extend<{ playhouse: Playhouse }>({
  playhouse: async ({}, use) => {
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
  await app.evaluate(({ BrowserWindow }, [w, h]) => {
    const window = BrowserWindow.getAllWindows()[0]
    window.setPosition(0, 0)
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

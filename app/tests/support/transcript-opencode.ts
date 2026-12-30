import { spawn, spawnSync } from 'node:child_process'
import { chmodSync, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import type { Page } from '@playwright/test'
import { card } from './board'
import { expect, fixtureTaskPrompt, repositoryRoot, type Playhouse } from './playhouse'
import { openTask } from './transcript'
import { noTurnIsRunning, until } from './transcript-live'

/**
 * The native OpenCode helpers (PlayhouseUITests+Cases36, PlayhouseUITestSupport01/02/03) for the
 * Electron parity suite: the OpenCode server fixture installed as installOpenCodeFixture does, the
 * turns, launches and sessions it records, the shared server's manifest and process, the
 * daemon's process, a waiter for a task's conversation-turn reservation, and the skill
 * repositories and plugins the OpenCode catalog cases write.
 */

/** The marker ConversationProviderFixture checks beside an OpenCode override (OpenCodeClient.fixtureMarker). */
const OPENCODE_OWNER = { name: '.playhouse-opencode-fixture-owner', value: 'Playhouse test owns this OpenCode protocol fixture (v1).\n' }

/**
 * installOpenCodeFixture: copies scripts/fixtures/opencode-serve-fixture.py (which
 * install-ui-provider-fixtures.sh installs as opencode-fixture-ui) under `name` into this
 * profile, in a folder marked as the test's own so the daemon runs it. Returns the executable;
 * it leaves the profile's environment alone, so a second fixture (the old release) can be passed
 * to one CLI call only.
 */
export function installOpenCodeFixture(playhouse: Playhouse, name: string): string {
  const directory = join(playhouse.root, 'fixtures', 'opencode')
  mkdirSync(directory, { recursive: true })
  writeFileSync(join(directory, OPENCODE_OWNER.name), OPENCODE_OWNER.value)
  const executable = join(directory, name)
  copyFileSync(join(repositoryRoot, 'scripts/fixtures/opencode-serve-fixture.py'), executable)
  chmodSync(executable, 0o755)
  return executable
}

/**
 * installOpenCodeFixture as the cases use it before launchApp: the fixture becomes the profile's
 * OpenCode, so the window's requests and every CLI call carry it (PLAYHOUSE_E2E_OPENCODE_EXECUTABLE).
 */
export function useOpenCodeFixture(playhouse: Playhouse, name: string): string {
  const executable = installOpenCodeFixture(playhouse, name)
  playhouse.env.PLAYHOUSE_E2E_OPENCODE_EXECUTABLE = executable
  return executable
}

/** jsonLines: each JSON line of a fixture's log, skipping lines that don't parse. */
export function jsonLines(path: string): any[] {
  if (!existsSync(path)) return []
  return readFileSync(path, 'utf8').split('\n').filter(Boolean).flatMap(line => {
    try { return [JSON.parse(line)] } catch { return [] }
  })
}

/** openCodeTurns: the prompt turns the fixture recorded (`<executable>.history`), oldest first. */
export const openCodeTurns = (executable: string): Record<string, any>[] =>
  jsonLines(executable + '.history').filter(turn => turn && typeof turn === 'object')

/** The server launches the fixture recorded (`<executable>.launches`). */
export const openCodeLaunches = (executable: string): Record<string, any>[] => jsonLines(executable + '.launches')

/** The sessions the fixture keeps (`<executable>.sessions.json`), by ID. */
export function openCodeSessions(executable: string): Record<string, any> {
  const path = executable + '.sessions.json'
  if (!existsSync(path)) return {}
  try { return JSON.parse(readFileSync(path, 'utf8')) ?? {} } catch { return {} }
}

/**
 * waitForOpenCodeTurn: the newest recorded turn whose prompt contains `prompt`, once no turn is
 * running any more (the daemon runs no thread and the window shows no Stop button).
 */
export async function waitForOpenCodeTurn(playhouse: Playhouse, page: Page, executable: string, prompt: string, timeout = 30_000) {
  let found: Record<string, any> | undefined
  await until(async () => {
    found = [...openCodeTurns(executable)].reverse().find(turn => String(turn.prompt ?? '').includes(prompt))
    return !!found && await noTurnIsRunning(playhouse, page)
  }, timeout)
  expect(found, `The OpenCode turn containing ${JSON.stringify(prompt)} runs.`).toBeTruthy()
  return found!
}

/** createOpenCodeTask: an OpenCode task on `roots` with the fixture prompt, which is then cleared. */
export function createOpenCodeTask(playhouse: Playhouse, title: string, roots: string[]): string {
  const args = ['task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--provider', 'opencode']
  for (const root of roots) args.push('--root', root)
  return playhouse.cli<{ id: string }>(...args).id
}

/** openTask(named:) from wherever the window is: back to the board first when a task is open. */
export async function openTaskFromAnywhere(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.count() && await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  }
  await expect(card(page, title), `The card ${title} is on the board.`).toBeVisible({ timeout: 20_000 })
  await openTask(page, title)
}

/** A CLI call's exit status and whole JSON response, with extra environment (runCLI(expectedStatus:extraEnvironment:)). */
export function rawCLIWith(playhouse: Playhouse, environment: NodeJS.ProcessEnv, ...args: string[]) {
  const result = spawnSync(join(playhouse.bin, 'playhouse-cli'), args, {
    env: { ...playhouse.env, ...environment }, encoding: 'utf8', timeout: 60_000, maxBuffer: 64 * 1024 * 1024
  })
  let response: Record<string, any> = {}
  try { response = JSON.parse(result.stdout.trim().split('\n').pop() ?? '') } catch {}
  return { status: result.status, response, text: JSON.stringify(response) + result.stdout + result.stderr }
}

/** agentManifests, OpenCode's: the shared servers this profile's data folder records (opencode-runs/*.json). */
export function openCodeManifests(playhouse: Playhouse): Record<string, any>[] {
  const folder = join(playhouse.dataDirectory, 'opencode-runs')
  if (!existsSync(folder)) return []
  return readdirSync(folder).filter(name => name.endsWith('.json') && !name.startsWith('.')).flatMap(name => {
    try { return [JSON.parse(readFileSync(join(folder, name), 'utf8'))] } catch { return [] }
  })
}

/** openCodeServerManifest: the manifest of the one OpenCode server this profile records. */
export const openCodeServerManifest = (playhouse: Playhouse): Record<string, any> | undefined => openCodeManifests(playhouse)[0]

/** openCodeServerTurns: the sessions whose turns an OpenCode server records. */
export function openCodeServerTurns(playhouse: Playhouse): Set<string> {
  return new Set(openCodeManifests(playhouse).flatMap(manifest => Object.keys(manifest.turns ?? {})))
}

/**
 * agentIsAlive: the process a manifest recorded still runs (not gone, not a zombie). The native
 * helper also compares its start time against pid reuse; ps reports start times only to the
 * second, so this checks the pid's state alone.
 */
export function processIsAlive(record: Record<string, any> | undefined): boolean {
  const pid = Number(record?.pid)
  if (!Number.isInteger(pid) || pid <= 0) return false
  try { process.kill(pid, 0) } catch (error: any) { if (error?.code !== 'EPERM') return false }
  const state = spawnSync('ps', ['-o', 'stat=', '-p', String(pid)], { encoding: 'utf8' }).stdout.trim()
  return state !== '' && !state.startsWith('Z')
}

/**
 * agentManifest(kind: "opencode", service:): this profile's live OpenCode server, newest first.
 * Every Electron profile has a private bridge service, so it is the profile's own.
 */
export function openCodeAgentManifest(playhouse: Playhouse): Record<string, any> | undefined {
  const service = playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME
  const rank = (manifest: Record<string, any>) => [processIsAlive(manifest.process) ? 1 : 0, Number(manifest.createdAt ?? 0)]
  return openCodeManifests(playhouse).filter(manifest => manifest.serviceName === service).sort((a, b) => {
    const [aliveA, createdA] = rank(a), [aliveB, createdB] = rank(b)
    return aliveB - aliveA || createdB - createdA
  })[0]
}

/** The profile's daemon process ID (daemonProcessID); `status` starts one when none runs. */
export function daemonProcessID(playhouse: Playhouse): number {
  const pid = playhouse.cli<{ processID: number }>('status').processID
  expect(pid, 'The daemon reports its process.').toBeGreaterThan(0)
  return pid
}

/**
 * killDaemon: kills the profile's daemon. The native case kills a private service's daemon so
 * the runner's shared one survives; each Electron profile already has its own. The next CLI call
 * or the window's reconnect starts a new daemon.
 */
export async function killDaemon(playhouse: Playhouse) {
  const pid = daemonProcessID(playhouse)
  process.kill(pid, 'SIGKILL')
  await expect.poll(() => processIsAlive({ pid }), { timeout: 10_000, message: 'The killed daemon should exit.' }).toBe(false)
}

/** waitForStatus: polls the task's status until it reads `status`. */
export async function waitForStatus(playhouse: Playhouse, taskID: string, status: string, timeout = 30_000): Promise<boolean> {
  return until(() => playhouse.cli('task', 'get', taskID)?.status === status, timeout, 250)
}

/** historyTexts: the texts of the task's history messages. */
export function historyTexts(playhouse: Playhouse, taskID: string, environment: NodeJS.ProcessEnv = {}): string[] {
  return (playhouse.cliWith(environment, 'conversation', 'history', taskID).messages ?? [])
    .map((message: any) => message.text).filter((text: unknown): text is string => typeof text === 'string')
}

/** How many answers in the window read exactly `text` (transcriptMessages). */
export async function transcriptMessages(page: Page, text: string): Promise<number> {
  return page.locator(`[data-testid^="assistant-message-"][aria-label=${JSON.stringify(text)}]`).count()
}

/**
 * ConversationTurnLockWaiter: takes a task's conversation-turn reservation as soon as the process
 * holding it lets go. A python3 child blocks on the POSIX record lock (lockf, F_SETLKW), so the
 * kernel hands it the lock the moment the daemon dies, before a daemon started next can see it free.
 */
export function conversationTurnLockWaiter(dataDirectory: string, taskID: string) {
  const path = join(dataDirectory, 'conversation-turn-locks', `${taskID}.lock`)
  mkdirSync(dirname(path), { recursive: true })
  const child = spawn('python3', ['-I', '-c', `
import fcntl, os, sys
descriptor = os.open(sys.argv[1], os.O_CREAT | os.O_RDWR, 0o600)
while True:
    try:
        fcntl.lockf(descriptor, fcntl.LOCK_EX)
        break
    except InterruptedError:
        continue
print("locked", flush=True)
sys.stdin.read()
`, path], { stdio: ['pipe', 'pipe', 'pipe'] })
  let held = false
  child.stdout.on('data', chunk => { if (String(chunk).includes('locked')) held = true })
  const exited = new Promise<void>(resolve => child.on('exit', () => resolve()))
  return {
    /** Whether the lock came to this test within `timeout`. */
    async waitUntilHeld(timeout: number): Promise<boolean> {
      return until(() => held, timeout, 50)
    },
    /** Lets go of the lock, or of the wait for it, so the waiter can never take it later. */
    async release() {
      if (child.exitCode !== null || child.signalCode !== null) return
      if (held) child.stdin.end()
      else child.kill('SIGKILL')
      await exited
    }
  }
}

/** The isolated skill homes the daemon gives a test identity (PlayhouseBridgeRuntime: <store>/skills-home, CODEX_HOME). */
export const skillsHome = (playhouse: Playhouse) => join(playhouse.dataDirectory, 'skills-home')
export const skillsCodexHome = (playhouse: Playhouse) => join(playhouse.dataDirectory, 'codex-home')

export function writeText(path: string, text: string) {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text)
}

export const skillManifest = (name: string, description: string, body = 'Follow these steps.') =>
  `---\nname: ${name}\ndescription: ${description}\n---\n\n${body}\n`

/** writeSkill: a SKILL.md for `name` in `folder`. */
export function writeSkill(folder: string, name: string, description: string) {
  writeText(join(folder, name, 'SKILL.md'), skillManifest(name, description))
}

/** makeSkillRepository: a committed Git repository in the profile's data directory with these files. */
export function makeSkillRepository(playhouse: Playhouse, name: string, files: Record<string, string>): string {
  const repository = join(playhouse.dataDirectory, name)
  mkdirSync(repository, { recursive: true })
  const git = (...args: string[]) => {
    const result = spawnSync('git', ['-C', repository, ...args], { encoding: 'utf8' })
    if (result.status !== 0) throw Error(`git ${args.join(' ')}: ${result.stderr}`)
  }
  git('init', '-q', '-b', 'main')
  writeFileSync(join(repository, 'README.md'), `# ${name}\n`)
  for (const [relative, text] of Object.entries(files)) writeText(join(repository, relative), text)
  git('add', '-A')
  git('-c', 'user.name=Playhouse Test', '-c', 'user.email=playhouse@example.com', 'commit', '-q', '-m', 'Skills fixture')
  return repository
}

/** createSkillsTask: a task (with the fixture prompt) whose repositories are added in one batch. */
export function createSkillsTask(playhouse: Playhouse, title: string, repositories: string[], provider?: string): string {
  const args = ['task', 'create', '--title', title, '--prompt', fixtureTaskPrompt]
  if (provider) args.push('--provider', provider)
  const taskID = playhouse.cli<{ id: string }>(...args).id
  const added = playhouse.cli('task', 'repository', 'add-batch', taskID, ...repositories.flatMap(path => ['--repo', path]))
  expect((added.repositoryWorktrees ?? []).every((record: any) => record.isPending === false), 'The repositories are added.').toBe(true)
  return taskID
}

/** writeInstalledPlugin: a plugin folder (plugin.json and index.js) in the profile's plugins folder. */
export function writeInstalledPlugin(playhouse: Playhouse, id: string, source: string, options: {
  placement?: string; presentation?: string; name?: string; icon?: string; extra?: Record<string, unknown>
} = {}) {
  const folder = join(playhouse.dataDirectory, 'plugins', id)
  mkdirSync(folder, { recursive: true })
  const manifest = {
    id, name: options.name ?? id.split('-').map(part => part.charAt(0).toUpperCase() + part.slice(1)).join(' '),
    icon: options.icon ?? 'puzzlepiece.extension', placement: options.placement ?? 'composerActions',
    presentation: options.presentation ?? 'popover', ...(options.extra ?? {})
  }
  writeFileSync(join(folder, 'plugin.json'), JSON.stringify(manifest))
  writeFileSync(join(folder, 'index.js'), source)
}

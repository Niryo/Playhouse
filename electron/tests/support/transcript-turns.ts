import { spawnSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { conversationTurnLock, isLockHeld } from './locks'
import { expect, type Playhouse } from './playhouse'

/**
 * The native helpers the turn-runtime cases share (PlayhouseUITestSupport02/03): task records,
 * the shared Codex servers and Claude runs a data folder records (agentManifests, agentIsAlive),
 * the fixtures' JSON-lines logs, killing the profile's daemon (killDaemon), a CLI call's whole
 * response with extra environment, and whether the open window still follows a running turn.
 */

/** taskRecord(id:): the task as a fresh CLI/XPC read returns it. */
export const taskRecord = (playhouse: Playhouse, taskID: string): Record<string, any> => playhouse.cli('task', 'get', taskID)

/** The task's status from a fresh read, or undefined when the read fails. */
export function taskStatus(playhouse: Playhouse, taskID: string): string | undefined {
  try { return taskRecord(playhouse, taskID).status } catch { return undefined }
}

/** jsonLines: every JSON line of a fixture's log, skipping lines that don't parse. */
export function jsonLines(path: string): any[] {
  if (!existsSync(path)) return []
  return readFileSync(path, 'utf8').split('\n').filter(Boolean).flatMap(line => {
    try { return [JSON.parse(line)] } catch { return [] }
  })
}

/** A CLI call's exit status and whole JSON response with extra environment (runCLI with an expected status). */
export function cliResponse(playhouse: Playhouse, environment: NodeJS.ProcessEnv, ...args: string[]): { status: number | null; response: Record<string, any> } {
  const result = spawnSync(join(playhouse.bin, 'playhouse-cli'), args, {
    env: { ...playhouse.env, ...environment }, encoding: 'utf8', timeout: 120_000, maxBuffer: 64 * 1024 * 1024
  })
  let response: Record<string, any> = {}
  try { response = JSON.parse(result.stdout.trim().split('\n').pop() ?? '') } catch {}
  return { status: result.status, response }
}

/** The messages of a fresh history read. */
export function historyMessages(playhouse: Playhouse, taskID: string, environment: NodeJS.ProcessEnv = {}): Record<string, any>[] {
  return playhouse.cliWith(environment, 'conversation', 'history', taskID).messages ?? []
}

/** historyTexts: the text of every message in a fresh history read. */
export function historyTexts(playhouse: Playhouse, taskID: string, environment: NodeJS.ProcessEnv = {}): string[] {
  return historyMessages(playhouse, taskID, environment).map(message => message.text).filter((text): text is string => typeof text === 'string')
}

/** The context compaction rows of a fresh history read. */
export function compactionRows(playhouse: Playhouse, taskID: string, environment: NodeJS.ProcessEnv = {}): Record<string, any>[] {
  return (playhouse.cliWith(environment, 'conversation', 'history', taskID).activities ?? []).filter((activity: any) => activity.isContextCompaction === true)
}

/** The daemon's diagnostics as one text, for checks that something never appears in them. */
export const diagnosticsText = (playhouse: Playhouse) => JSON.stringify(playhouse.diagnostics())

export type AgentManifest = { kind: 'codex' | 'claude' | 'opencode'; path: string; manifest: Record<string, any> }

/** agentManifests: the shared Codex and OpenCode servers and Claude runs this profile's data folder recorded. */
export function agentManifests(playhouse: Playhouse): AgentManifest[] {
  const manifests: AgentManifest[] = []
  const read = (kind: AgentManifest['kind'], path: string) => {
    try { manifests.push({ kind, path, manifest: JSON.parse(readFileSync(path, 'utf8')) }) } catch {}
  }
  for (const [kind, folder] of [['codex', 'codex-runs'], ['opencode', 'opencode-runs']] as const) {
    const directory = join(playhouse.dataDirectory, folder)
    if (!existsSync(directory)) continue
    for (const name of readdirSync(directory).sort()) if (name.endsWith('.json') && !name.startsWith('.')) read(kind, join(directory, name))
  }
  const claudeRuns = join(playhouse.dataDirectory, 'provider-runs')
  if (existsSync(claudeRuns)) for (const name of readdirSync(claudeRuns).sort()) read('claude', join(claudeRuns, name, 'run.json'))
  return manifests
}

/** The profile's bridge service, which every manifest its daemon wrote names. */
export const serviceName = (playhouse: Playhouse) => playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME!

/** agentManifest(kind:service:): this profile's newest manifest of a kind, a live one first. */
export function agentManifest(playhouse: Playhouse, kind: AgentManifest['kind']): AgentManifest | undefined {
  const rank = (entry: AgentManifest) => [agentIsAlive(playhouse, entry.manifest.process) ? 1 : 0, Number(entry.manifest.createdAt ?? 0)]
  return agentManifests(playhouse).filter(entry => entry.kind === kind && entry.manifest.serviceName === serviceName(playhouse))
    .sort((a, b) => { const [x, y] = [rank(a), rank(b)]; return x[0] - y[0] || x[1] - y[1] }).at(-1)
}

/** Whether a pid names a running process (kill(pid, 0) == 0). */
export function pidIsRunning(pid: number): boolean {
  if (!(pid > 0)) return false
  try { process.kill(pid, 0); return true } catch (error: any) { return error?.code === 'EPERM' }
}

/**
 * agentIsAlive: the manifest's process still runs as the process it recorded. As the CLI suite's
 * agent_process_alive does, a live, non-zombie process whose command line names this profile
 * stands for the recorded one, since a reused pid would belong to some other program.
 */
export function agentIsAlive(playhouse: Playhouse, recorded: any): boolean {
  const pid = Number(recorded?.pid)
  if (!(pid > 0)) return false
  const result = spawnSync('ps', ['-o', 'stat=,command=', '-p', String(pid)], { encoding: 'utf8' })
  const line = result.stdout.trim()
  if (!line || line.startsWith('Z')) return false
  return line.includes(playhouse.root) || line.includes(playhouse.stored(playhouse.root))
}

/** The pids of the live Codex manifests this profile's daemon wrote. */
export const liveCodexPIDs = (playhouse: Playhouse) => agentManifests(playhouse)
  .filter(entry => entry.kind === 'codex' && agentIsAlive(playhouse, entry.manifest.process))
  .map(entry => Number(entry.manifest.process.pid))

/**
 * The app-servers a Codex fixture recorded in its `.app-servers` log: socket servers, and stdio
 * launches that are not a socket server's own stdio child.
 */
export function recordedAppServers(log: string): Record<string, any>[] {
  const records = jsonLines(log)
  const socketServers = new Set(records.filter(record => String(record.listen ?? '').startsWith('unix://')).map(record => record.pid))
  return records.filter(record => String(record.listen ?? '').startsWith('unix://') || !socketServers.has(record.parentPID ?? -1))
}

/** The pids of the socket servers a Codex fixture recorded. */
export const recordedSocketServers = (log: string): number[] =>
  jsonLines(log).filter(record => String(record.listen ?? '').startsWith('unix://')).map(record => Number(record.pid))

/** The profile daemon's pid (`status`, as daemonProcessID reads it). */
export const daemonPID = (playhouse: Playhouse): number => Number(playhouse.cli('status').processID)

/**
 * killDaemon: SIGKILLs the profile's daemon, as a crash would. The profile is private to the
 * test, as the native case's restart service is; the next CLI call or the window's reconnect
 * starts a fresh daemon for the same data folder.
 */
export async function killDaemon(playhouse: Playhouse, pid = daemonPID(playhouse)) {
  expect(pid, 'The daemon should be running.').toBeGreaterThan(0)
  process.kill(pid, 'SIGKILL')
  await expect.poll(() => pidIsRunning(pid), { timeout: 10_000, message: 'The killed daemon should exit.' }).toBe(false)
}

/**
 * Whether the open window follows a running turn: the latest turn's Working for, or the Thinking
 * row that stands in for an empty one. The native cases read the composer's Stop button
 * (pause-response-button), which Electron 09 ports; this is the transcript's own running state.
 */
export async function windowShowsResponding(page: Page): Promise<boolean> {
  return (await page.getByTestId('codex-working-duration').count()) > 0 || (await page.getByTestId('codex-activity-thinking').count()) > 0
}

/** transcriptMessages(text): how many answers in the window read exactly `text`. */
export async function answerCount(page: Page, text: string): Promise<number> {
  return page.locator('[data-testid^="assistant-message-"]').and(page.getByRole('group', { name: text, exact: true })).count()
}

/** A user message the window shows whose text contains every one of `parts`. */
export function userMessageContaining(page: Page, ...parts: string[]) {
  let locator = page.locator('[data-testid^="user-message-"]')
  for (const part of parts) locator = locator.filter({ hasText: part })
  return locator.first()
}

/** The task's pending structured question from a fresh history read (pendingUserInputRequest). */
export function pendingQuestion(playhouse: Playhouse, taskID: string, environment: NodeJS.ProcessEnv = {}): Record<string, any> | undefined {
  try {
    return playhouse.cliWith(environment, 'conversation', 'history', taskID).pendingUserInputRequest ?? undefined
  } catch {
    return undefined
  }
}

/**
 * completeCurrentTaskWithFixtureAnswers for the Codex fixture `executable`: sends the prompt with
 * the fixture's answers (Blue, fixture-secret), optionally reports the completed outcome while the
 * fixture holds the turn, releases it, and waits for the answer and the expected status. The
 * native case sends from the composer and answers in the question form, which Electron 09 ports;
 * `conversation send --answer` answers the same questions through the CLI.
 */
export async function completeWithFixtureAnswers(playhouse: Playhouse, page: Page, taskID: string, executable: string,
  { prompt = 'Complete this task.', reportCompletedOutcome = true }: { prompt?: string; reportCompletedOutcome?: boolean } = {}) {
  const hold = `${executable}.outcome-hold`, active = `${executable}.outcome-active`, release = `${executable}.outcome-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  writeFileSync(hold, '120')
  const answer = 'Answers received: Blue / fixture-secret.'
  const answersBefore = historyTexts(playhouse, taskID).filter(text => text === answer).length
  try {
    const turn = playhouse.startCLI({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }, 'conversation', 'send', taskID, '--message', prompt,
      '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
    await expect.poll(() => existsSync(active), { timeout: 30_000, message: 'The fixture should hold after receiving answers so the task outcome can be reported.' }).toBe(true)
    if (reportCompletedOutcome) {
      await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 10_000, message: 'The task should be In Progress before reporting the fixture outcome.' }).toBe('In Progress')
      expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    }
    writeFileSync(release, 'Release the answered fixture turn.\n')
    expect((await turn.finish(60_000)).response.ok, 'The answered fixture turn should succeed.').toBe(true)
    await expect.poll(() => historyTexts(playhouse, taskID).filter(text => text === answer).length, { timeout: 10_000 }).toBeGreaterThan(answersBefore)
    await expect(page.getByRole('group', { name: answer, exact: true }).first(), 'The open conversation shows the answered turn.').toBeAttached({ timeout: 10_000 })
    const expected = reportCompletedOutcome ? 'Review' : 'Waiting Response'
    await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 10_000, message: `The completed turn should settle in ${expected}.` }).toBe(expected)
    if (expected === 'Review') {
      await expect.poll(() => isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), {
        timeout: 10_000, message: 'The completed turn should release its conversation-turn reservation.'
      }).toBe(false)
    }
  } finally {
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect.poll(() => existsSync(active), { timeout: 10_000 }).toBe(false).catch(() => {})
    for (const file of [hold, active, release]) rmSync(file, { force: true })
  }
}

/** A task created with the fixture prompt (cleared, as runCLI does) and extra create arguments. */
export function createTask(playhouse: Playhouse, title: string, ...extra: string[]): string {
  const created = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', ...extra)
  expect(created.title).toBe(title)
  return created.id
}

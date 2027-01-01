import { revealInConversation } from './support/transcript-history'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, expectTaskIn } from './support/board'
import { expectConversationFillsPanel } from './support/conversationLayout'
import { captureDirectory, expect, fixtureTaskPrompt, test, type Playhouse, type RunningCLI } from './support/playhouse'
import { repositoryFixture } from './support/repositories'
import { clickStop, openTask, revealWholeTranscript, rowEdges, scrollView, transcriptRow, wheel } from './support/transcript'
import { transcriptContains, transcriptMessage, until, noTurnIsRunning } from './support/transcript-live'
import { agentManifest, killDaemon, waitForStatus } from './support/transcript-resume'
import { expandActivityDetails, expandLatestWorkedFor, scrollTranscriptUntilExists, waitForFile } from './support/transcript-tools'
import { historyMessages, historyTexts, taskRecord, taskStatus } from './support/transcript-turns'

/**
 * Task outcomes, background work and nudged turns (Electron 09): the stopping outcomes and the one
 * private recovery prompt, a Codex turn that waits for a background command (through a queued
 * follow-up and a daemon restart), progress that clears on failed turns and questions, Claude
 * background agents and shells that keep a turn open, a reported outcome deciding over background
 * work, and the work of a turn Playhouse's status nudge started. Ports of PlayhouseUITests+Cases06
 * (outcomes and background commands), +Cases07 (progress), +Cases12 (daemon restart), +Cases21
 * (background agent and shell, nudged turns) and +Cases22 (stopping outcome over background work),
 * with the same fixtures by executable name and the same CLI/XPC checks.
 *
 * Where the native case sends with `conversation send` it does here too; turns the native window
 * sends from the composer are sent from the composer.
 */

const recoveryMarker = 'ended without reporting a task outcome'
const resultsMarker = 'background work results'
/** PlayhouseUITests.nativePromptSuggestion */
const nativePromptSuggestion = 'Run the fixture tests next'

const el = (page: Page, id: string) => page.getByTestId(id)
const composer = (page: Page) => page.getByTestId('message-composer')
const sleep = (milliseconds: number) => new Promise(resolve => setTimeout(resolve, milliseconds))

/** launchApp(defaultParent:): the repository suggestions folder, then the window on the board. */
async function launch(playhouse: Playhouse, parent: string): Promise<{ app: ElectronApplication; page: Page }> {
  playhouse.cli('settings', 'set-parent', parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

/** relaunchApp: the window closes and opens again on the same profile and daemon. */
async function relaunch(playhouse: Playhouse, app: ElectronApplication, parent: string) {
  await app.close()
  return launch(playhouse, parent)
}

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await composer(page).click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

/** The composer's whole text (its accessibility value; CodeMirror renders only nearby lines). */
const composerValue = async (page: Page) => (await composer(page).getAttribute('data-accessibility-value')) ?? ''

/** XCTAssertFalse(waitUntil(condition)): the condition stays false for the whole period. */
async function staysFalse(condition: () => Promise<boolean> | boolean, milliseconds: number): Promise<boolean> {
  const end = Date.now() + milliseconds
  while (Date.now() < end) {
    if (await condition()) return false
    await sleep(100)
  }
  return !(await condition())
}

/**
 * The rendered frame of the first match. A streamed row can be redrawn between finding it and reading
 * its frame, so a missing frame is read again; NaNs, which fail every comparison, if it stays missing.
 */
async function box(locator: Locator) {
  for (let attempt = 0; attempt < 20; attempt++) {
    const frame = await locator.first().boundingBox()
    if (frame) return frame
    await new Promise(resolve => setTimeout(resolve, 50))
  }
  return { x: NaN, y: NaN, width: NaN, height: NaN }
}
const maxY = (frame: { y: number; height: number }) => frame.y + frame.height

/**
 * assertAutomaticMessageBubble: the newest history message containing `text` renders as an
 * automatic message from Playhouse, with its label, and not as the user's own bubble.
 */
async function expectAutomaticMessageBubble(page: Page, playhouse: Playhouse, taskID: string, text: string, sender = 'Playhouse'): Promise<Locator> {
  const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const sent = messages.filter(message => message.role === 'user' && String(message.text ?? '').includes(text)).at(-1)
  expect(sent, `History should hold the Playhouse-sent message containing: ${text}`).toBeTruthy()
  const bubble = page.getByTestId(`playhouse-message-${sent.id}`)
  await expect(bubble, 'The message renders as an automatic Playhouse message.').toBeAttached({ timeout: 10_000 })
  const label = page.getByTestId(`playhouse-message-label-${sent.id}`)
  await expect(label, 'The automatic message carries its label.').toBeAttached({ timeout: 5_000 })
  await expect(label, `The label says the message is automatic from ${sender}.`).toContainText(`Automatic message from ${sender}`)
  await expect(page.getByTestId(`user-message-${sent.id}`), "An automatic message is not rendered as the user's own bubble.").toHaveCount(0)
  return bubble
}

/** A fixture's recorded history (`<executable>.history`), or nothing before its first turn. */
function fixtureHistory(executable: string): Record<string, any> {
  const path = executable + '.history'
  if (!existsSync(path)) return {}
  try { return JSON.parse(readFileSync(path, 'utf8')) } catch { return {} }
}
/** fixtureTurns: what each recorded Codex turn sent (userMessage), oldest first. */
const codexTurns = (executable: string): string[] =>
  ((fixtureHistory(executable).turns ?? []) as any[]).map(turn => String(turn.userMessage ?? ''))
const recoveryTurns = (executable: string) => codexTurns(executable).filter(text => text.includes(recoveryMarker))

/** A Codex background fixture's `.background-state`: its running commands and its counters. */
function backgroundState(executable: string): Record<string, any> {
  try { return JSON.parse(readFileSync(executable + '.background-state', 'utf8')) } catch {
    return { running: {}, started: 0, listCalls: 0, terminated: [] }
  }
}
const running = (executable: string) => Object.keys(backgroundState(executable).running ?? {}).length
const count = (executable: string, key: string) => Number(backgroundState(executable)[key] ?? 0)
const terminated = (executable: string): string[] => backgroundState(executable).terminated ?? []
/** releaseCommand: ends the fixture's held command with this result. */
const releaseCommand = (executable: string, result: Record<string, unknown>) =>
  writeFileSync(executable + '.background-release', JSON.stringify(result))

/** A Codex background fixture, its earlier state and release cleared. */
function backgroundFixture(playhouse: Playhouse, behavior: string): string {
  const executable = playhouse.codexFixture(behavior)
  for (const suffix of ['.background-state', '.background-release', '.history']) rmSync(executable + suffix, { force: true })
  return executable
}

type HeldTurn = { cli: RunningCLI; active: string; release: string }
/** startProgressFixtureTurn: `conversation send` on the held Codex fixture, its markers cleared first. */
function startProgressTurn(playhouse: Playhouse, taskID: string, executable: string, held: HeldTurn[]): HeldTurn {
  const active = `${executable}.turn-active`, release = `${executable}.turn-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  const cli = playhouse.startCLI({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }, 'conversation', 'send', taskID, '--message', 'Work on this task.')
  const turn = { cli, active, release }
  held.push(turn)
  return turn
}
const releaseMarker = (marker: string, text: string) => writeFileSync(marker, text + '\n')

/**
 * sendSettledSeconds: seconds from the task's latest accepted send to the last provider turn that
 * ended after it, from the daemon's diagnostics (to the second, as the native ISO8601 read).
 */
function sendSettledSeconds(playhouse: Playhouse, taskID: string): number {
  const events = playhouse.diagnostics()
  const key = taskID.toUpperCase()
  let accepted = -1
  events.forEach((event, index) => {
    if (event.event === 'conversation.send.accepted' && String(event.taskID ?? '').toUpperCase() === key) accepted = index
  })
  expect(accepted, "the send's accepted event").toBeGreaterThanOrEqual(0)
  const ended = events.slice(accepted).filter(event => String(event.event ?? '').endsWith('.turn.ended')).at(-1)
  expect(ended, 'a turn that ended after the send').toBeTruthy()
  const seconds = (value: string) => Math.floor(Date.parse(value) / 1000)
  return seconds(ended!.timestamp) - seconds(events[accepted].timestamp)
}

/** The task's board card status line (task-status-message-<id>). */
const cardMessage = (page: Page, taskID: string) => el(page, `task-status-message-${taskID.toUpperCase()}`)

/** transcriptScan: runs `found` from the top of the transcript to its end, as rows render only near the viewport. */
async function transcriptScan(page: Page, found: () => Promise<boolean>): Promise<boolean> {
  await wheel(page, -40_000)
  for (let step = 0; step < 80; step++) {
    if (await found()) return true
    const before = await scrollView(page).evaluate(element => element.scrollTop)
    await wheel(page, 400)
    const after = await scrollView(page).evaluate(element => element.scrollTop)
    if (after === before && await found()) return true
    if (after === before) return false
  }
  throw Error('The scan did not reach the end of the transcript.')
}

/**
 * sendLaterTurnAndAssertNudgedCallInline: an ordinary turn from the composer, then the earlier
 * nudged turn's work stays visible, its call renders inline and the nudge Playhouse sent stays shown.
 */
async function sendLaterTurnAndAssertNudgedCallInline(page: Page, playhouse: Playhouse, taskID: string, callID: string, visibleTexts: string[]) {
  const message = "Thanks, that's all."
  await sendFromComposer(page, message)
  await expect.poll(async () => {
    const messages = historyMessages(playhouse, taskID)
    const user = messages.map(entry => entry.role === 'user' && entry.text === message).lastIndexOf(true)
    return user >= 0 && messages.slice(user + 1).some(entry => entry.role === 'assistant' && entry.phase === 'final_answer') && await noTurnIsRunning(playhouse, page)
  }, { timeout: 60_000, message: 'The later ordinary turn should finish with an answer.' }).toBe(true)
  await revealWholeTranscript(page)
  const input = el(page, `conversation-tool-call-command-${callID}`)
  expect(await scrollTranscriptUntilExists(page, input), "After a later turn, the nudged turn's call should render inline.").toBe(true)
  expect(((await input.first().getAttribute('aria-label')) ?? '') + ' ' + (await input.first().innerText()),
    "The inline call should show the nudged turn's exact command.").toContain('echo NUDGED CHECK PASSED')
  for (const text of visibleTexts) {
    expect(await transcriptScan(page, () => transcriptContains(page, text)), `A later turn keeps the nudged turn's message: ${text}`).toBe(true)
  }
  expect(await transcriptScan(page, () => transcriptContains(page, recoveryMarker)), 'A later turn keeps the nudge Playhouse sent shown.').toBe(true)
  // assertTranscriptLacks: no row anywhere in the transcript shows a placeholder.
  expect(await transcriptScan(page, () => transcriptContains(page, 'Playhouse private outcome')), 'No placeholder replaces the nudge.').toBe(false)
  const texts = historyTexts(playhouse, taskID)
  expect(texts.some(text => text.includes(recoveryMarker)), 'History after a later turn keeps the nudge shown.').toBe(true)
  expect(texts.some(text => text.includes('private outcome')), 'No placeholder replaces the nudge.').toBe(false)
  for (const text of visibleTexts) expect(texts, `History after a later turn keeps: ${text}`).toContain(text)
}

/** settledFrames: the elements' frames once each is laid out and unchanged for a second. */
async function settledFrames(locators: Locator[], timeout = 10_000) {
  const deadline = Date.now() + timeout
  let previous = ''
  while (Date.now() < deadline) {
    const frames = await Promise.all(locators.map(locator => locator.first().boundingBox().catch(() => null)))
    const key = JSON.stringify(frames)
    if (frames.every(Boolean) && key === previous) return frames as { x: number; y: number; width: number; height: number }[]
    previous = key
    await sleep(1_000)
  }
  return undefined
}

/**
 * assertWorkStaysAboveSteer: the work a turn did before a steer stays above the steer.
 */
async function assertWorkStaysAboveSteer(page: Page, steer: string, state: string) {
  const bubble = transcriptMessage(page, steer)
  const work = page.getByTestId('codex-activity-disclosure').first()
  await expect(bubble, `The steer and the turn's work are both shown ${state}.`).toBeAttached({ timeout: 10_000 })
  await expect(work, `The steer and the turn's work are both shown ${state}.`).toBeAttached({ timeout: 10_000 })
  // A row the running turn replaces while it is measured has no frame.
  await expect.poll(async () => {
    const [done, steered] = [await work.boundingBox(), await bubble.boundingBox()]
    return !!done && !!steered && done.y + done.height <= steered.y
  }, { timeout: 5_000, message: `The turn's work stays above the steered message ${state}.` }).toBe(true)
}

/** assistantBubbles(labeled:): answers whose label is exactly `text`. */
const assistantBubbles = (page: Page, text: string) =>
  page.locator(`[data-testid^="assistant-message-"][aria-label=${JSON.stringify(text)}]`)

/** A Claude task with the fixture prompt on the primary repository. */
const claudeTask = (playhouse: Playhouse, title: string, primary: string): string =>
  playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', primary, '--provider', 'claude').id

// MARK: Stopping outcomes and the one recovery prompt

// case-contract: test_task_stopping_outcomes_and_single_recovery_prompt | A turn has three stopping outcomes and none for unfinished work. A blocked report needs a reason and settles the task in Blocked with that reason; a blocked report without one, or with one longer than 500 characters, is rejected, as is a reason on any other outcome; a completed report is rejected while any todo is pending or in progress, with an error that lists each open todo by number and title and says to complete or cancel them, and is accepted once every todo is completed or cancelled or when the task has none, while waiting-response and blocked reports are accepted with open todos, and each accepted report returns the task's todos; a legacy in-progress report is answered with guidance, records nothing, withdraws an outcome staged earlier in the turn, and leaves the task In Progress. A turn that ends with no stopping outcome and nothing running gets exactly one private recovery prompt, during which the task stays In Progress; a completed report in that turn settles the task in Review, and a recovery turn that also ends unsettled leaves the task Blocked with a missing-outcome reason and no further prompts. The recovery prompt and its reply appear in the conversation history as a Playhouse-sent message and its reply. The user taking the work back ends Playhouse's private driving: stopping the recovery turn keeps the Stop's Waiting Response with no failure reason, and a queued follow-up runs next instead of a recovery prompt.
test('test_task_stopping_outcomes_and_single_recovery_prompt', async ({ playhouse }) => {
  const CASE = 'test_task_stopping_outcomes_and_single_recovery_prompt'
  test.setTimeout(480_000)
  const fixture = repositoryFixture(playhouse)
  const held: HeldTurn[] = []
  const executable = playhouse.codexFixture('outcome-recovery-hold-release')
  // The app reads each opened conversation through this fixture.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  let { app, page } = await launch(playhouse, fixture.parent)
  try {
    const taskID = playhouse.createTaskFixture('Recovers once', { roots: [fixture.primary] })
    const turn = startProgressTurn(playhouse, taskID, executable, held)
    await expect.poll(() => existsSync(turn.active), { timeout: 15_000, message: 'The fixture should hold the first turn open.' }).toBe(true)
    // A legacy in-progress report withdraws an outcome staged earlier in the turn: the
    // recovery prompt below is only sent because nothing is left staged.
    const untracked = playhouse.cli('task', 'outcome', taskID, 'completed')
    expect(untracked.recorded, 'A task with no todos can report completed.').toBe(true)
    expect(untracked.todos).toHaveLength(0)
    playhouse.cli('task', 'todo', 'add', taskID, '--title', 'Write the fix', '--title', 'Run the checks', '--title', 'Update the docs')
    await openTask(page, 'Recovers once')
    const todoList = el(page, 'conversation-todos')
    await expect(todoList, "The task's open todos float beside the conversation.").toHaveAttribute('aria-label', 'Todos, 0 of 3 done', { timeout: 15_000 })
    const staged = playhouse.cli('task', 'outcome', taskID, 'waiting-response')
    expect(staged.recorded, "Open todos don't hold back a waiting-response outcome.").toBe(true)
    expect((staged.todos as any[]).map(todo => todo.status), "A report returns the task's todos.").toEqual(['pending', 'pending', 'pending'])
    const unfinished = playhouse.cliFailure('task', 'outcome', taskID, 'completed')
    expect(unfinished.status).toBe(2)
    expect(unfinished.code).toBe('invalid_argument')
    expect(unfinished.message).toContain('3 todos are still open: #1 Write the fix, #2 Run the checks, #3 Update the docs.')
    expect(unfinished.message).toContain('Complete each one that is done, cancel each one that no longer applies')
    await expectConversationFillsPanel(page, 'The conversation beside its open todos', 'messages beside todos')
    await attachScreenshot(page, CASE, 'Open todos beside the conversation hold back a completed outcome')
    await attachElementScreenshot(todoList, CASE, 'Three open todos')
    const legacy = playhouse.cli('task', 'outcome', taskID, 'in-progress')
    expect(legacy.recorded, 'in-progress is no longer an outcome, so nothing is staged for it.').toBe(false)
    expect(legacy.taskStatus).toBe('In Progress')
    expect(legacy.message).toContain('no longer a turn outcome')
    expect(legacy.message).toContain('blocked --reason')
    const unexplained = playhouse.cliFailure('task', 'outcome', taskID, 'blocked')
    expect(unexplained.status).toBe(2)
    expect(unexplained.message).toContain('--reason')
    const overlong = playhouse.cliFailure('task', 'outcome', taskID, 'blocked', '--reason', 'x'.repeat(501))
    expect(overlong.status).toBe(2)
    expect(overlong.message).toContain('1 to 500 characters')
    const misplaced = playhouse.cliFailure('task', 'outcome', taskID, 'completed', '--reason', 'Not a blocker.')
    expect(misplaced.status).toBe(2)
    expect(misplaced.message).toContain('Only a blocked outcome takes --reason')
    releaseMarker(turn.release, 'Release the unsettled turn.')
    await expect.poll(() => existsSync(turn.active), { timeout: 15_000, intervals: [20], message: 'The first turn should end without a stopping outcome.' }).toBe(false)
    await expect.poll(() => existsSync(turn.active), { timeout: 15_000, intervals: [20], message: 'Playhouse should send one recovery prompt for a turn that ended unsettled.' }).toBe(true)
    expect(taskRecord(playhouse, taskID).status, 'The task stays In Progress while the recovery turn is running.').toBe('In Progress')
    await expectTaskIn(page, 'Recovers once', 'In Progress')
    await attachScreenshot(page, CASE, 'Task stays In Progress while its recovery turn runs')
    await openTask(page, 'Recovers once')
    playhouse.cli('task', 'todo', 'complete', taskID, '1')
    playhouse.cli('task', 'todo', 'start', taskID, '2')
    playhouse.cli('task', 'todo', 'cancel', taskID, '3')
    const inProgress = playhouse.cliFailure('task', 'outcome', taskID, 'completed')
    expect(inProgress.status).toBe(2)
    expect(inProgress.message, 'An in-progress todo is still open; completed and cancelled ones are not.').toContain('1 todo is still open: #2 Run the checks.')
    await expect(todoList, 'The in-progress todo is the one left open.').toHaveAttribute('aria-label', 'Todos, 2 of 3 done', { timeout: 15_000 })
    playhouse.cli('task', 'todo', 'complete', taskID, '2')
    await expect(todoList, 'Every todo shows as done.').toHaveAttribute('aria-label', 'Todos, 3 of 3 done', { timeout: 15_000 })
    const completed = playhouse.cli('task', 'outcome', taskID, 'completed')
    expect(completed.outcome).toBe('completed')
    expect(completed.recorded, 'Completed succeeds once every todo is completed or cancelled.').toBe(true)
    expect((completed.todos as any[]).map(todo => todo.status)).toEqual(['completed', 'completed', 'cancelled'])
    await attachScreenshot(page, CASE, 'Completed outcome accepted once every todo is done')
    await attachElementScreenshot(todoList, CASE, 'Every todo done')
    expect(completed.taskStatus, 'The outcome is staged until the turn completes.').toBe('In Progress')
    releaseMarker(turn.release, 'Release the recovery turn.')
    const recovered = await turn.cli.finish()
    expect(recovered.status, `The recovery conversation should finish successfully: ${recovered.stdout} ${recovered.stderr}`).toBe(0)
    expect(taskRecord(playhouse, taskID).status, 'A completed report during the recovery turn settles the task in Review.').toBe('Review')
    await expectTaskIn(page, 'Recovers once', 'Review')
    expect(recoveryTurns(executable), 'An unsettled turn earns exactly one recovery prompt.').toHaveLength(1)
    expect(recoveryTurns(executable)[0]).toContain('This is the only recovery prompt')

    const blockedID = playhouse.createTaskFixture('Blocked with a reason', { roots: [fixture.primary] })
    const blockedExecutable = playhouse.codexFixture('outcome-blocked-hold-release')
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = blockedExecutable
    const blocked = startProgressTurn(playhouse, blockedID, blockedExecutable, held)
    await expect.poll(() => existsSync(blocked.active), { timeout: 15_000, message: 'The blocked fixture should hold its turn open.' }).toBe(true)
    playhouse.cli('task', 'todo', 'add', blockedID, '--title', 'Sign the build')
    const reported = playhouse.cli('task', 'outcome', blockedID, 'blocked', '--reason', 'The signing certificate expired.')
    expect(reported.recorded, "Open todos don't hold back a blocked outcome.").toBe(true)
    expect(reported.outcome).toBe('blocked')
    expect(reported.taskStatus, 'A blocked outcome is staged until the turn completes.').toBe('In Progress')
    releaseMarker(blocked.release, 'Release the blocked turn.')
    const blockedResult = await blocked.cli.finish()
    expect(blockedResult.status, `The blocked conversation should finish successfully: ${blockedResult.stdout} ${blockedResult.stderr}`).toBe(0)
    const blockedRecord = taskRecord(playhouse, blockedID)
    expect(blockedRecord.status).toBe('Blocked')
    expect(blockedRecord.statusMessage).toBe('The signing certificate expired.')
    expect(recoveryTurns(blockedExecutable), 'A reported stopping outcome needs no recovery prompt.').toHaveLength(0)
    await expectTaskIn(page, 'Blocked with a reason', 'Blocked')
    await expect(cardMessage(page, blockedID), "The Blocked card should show the agent's reason.").toBeVisible({ timeout: 10_000 })
    await expect(cardMessage(page, blockedID)).toContainText('The signing certificate expired.')
    await attachScreenshot(page, CASE, 'Blocked card shows the reason the agent reported')

    const unansweredID = playhouse.createTaskFixture('Never settles', { roots: [fixture.primary] })
    const unansweredExecutable = playhouse.codexFixture('outcome-unanswered-hold-release')
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = unansweredExecutable
    const unanswered = startProgressTurn(playhouse, unansweredID, unansweredExecutable, held)
    await expect.poll(() => existsSync(unanswered.active), { timeout: 15_000, message: 'The unanswered fixture should hold its first turn open.' }).toBe(true)
    releaseMarker(unanswered.release, 'Release the unsettled turn.')
    await expect.poll(() => existsSync(unanswered.active), { timeout: 15_000, intervals: [20], message: 'The first turn should end without a stopping outcome.' }).toBe(false)
    await expect.poll(() => existsSync(unanswered.active), { timeout: 15_000, intervals: [20], message: 'Playhouse should send its one recovery prompt.' }).toBe(true)
    expect(taskRecord(playhouse, unansweredID).status, 'A recovery turn that is running keeps the task In Progress.').toBe('In Progress')
    releaseMarker(unanswered.release, 'Release the recovery turn.')
    const unansweredResult = await unanswered.cli.finish()
    expect(unansweredResult.status, `The unanswered recovery conversation should finish successfully: ${unansweredResult.stdout} ${unansweredResult.stderr}`).toBe(0)
    const unansweredRecord = taskRecord(playhouse, unansweredID)
    expect(unansweredRecord.status, 'An unanswered recovery prompt is Blocked, not Waiting Response.').toBe('Blocked')
    expect(unansweredRecord.statusMessage).toContain('one recovery prompt went unanswered')
    expect(recoveryTurns(unansweredExecutable), 'Playhouse sends no second recovery prompt.').toHaveLength(1)
    await expectTaskIn(page, 'Never settles', 'Blocked')
    await expect(cardMessage(page, unansweredID), 'The Blocked card should explain the missing outcome.').toBeVisible({ timeout: 10_000 })
    await expect(cardMessage(page, unansweredID)).toContainText('one recovery prompt went unanswered')
    await attachScreenshot(page, CASE, 'Blocked card explains the missing stopping outcome')

    // Stopping the recovery turn is the user taking the work back.
    const stopID = playhouse.createTaskFixture('Stopped mid recovery', { roots: [fixture.primary] })
    const stopExecutable = playhouse.codexFixture('outcome-stop-hold-release')
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = stopExecutable
    const stopped = startProgressTurn(playhouse, stopID, stopExecutable, held)
    await expect.poll(() => existsSync(stopped.active), { timeout: 15_000, message: 'The stop fixture should hold its first turn open.' }).toBe(true)
    releaseMarker(stopped.release, 'Release the unsettled turn.')
    await expect.poll(() => existsSync(stopped.active), { timeout: 15_000, intervals: [20], message: 'The first turn should end without a stopping outcome.' }).toBe(false)
    await expect.poll(() => existsSync(stopped.active), { timeout: 15_000, intervals: [20], message: 'Playhouse should send its recovery prompt before the Stop.' }).toBe(true)
    // Stop persists the paused state before the provider answers, and the held fixture turn only
    // replies once released, so the Stop has to run alongside the release rather than before it.
    const stopper = playhouse.startCLI({}, 'conversation', 'stop', stopID)
    await expect.poll(() => taskStatus(playhouse, stopID), { timeout: 20_000, message: 'Stop should persist the paused state before the provider acknowledges it.' })
      .toBe('Waiting Response')
    releaseMarker(stopped.release, 'Release the stopped recovery turn.')
    const stopResult = await stopper.finish()
    expect(stopResult.status, `The stop should succeed: ${stopResult.stdout} ${stopResult.stderr}`).toBe(0)
    await stopped.cli.finish()
    await expect.poll(() => taskStatus(playhouse, stopID), { timeout: 30_000, message: "A Stop during the recovery turn keeps the user's paused state." }).toBe('Waiting Response')
    expect(taskRecord(playhouse, stopID).statusMessage ?? null, 'A user-requested Stop must not be reported as a Playhouse failure.').toBeNull()
    await expectTaskIn(page, 'Stopped mid recovery', 'Waiting Response')
    expect(recoveryTurns(stopExecutable), 'Playhouse must not restart the work once the user stops it.').toHaveLength(1)

    // A queued follow-up is the other way the user takes over.
    const queuedID = playhouse.createTaskFixture('Queued over recovery', { roots: [fixture.primary] })
    const queuedExecutable = playhouse.codexFixture('outcome-queue-hold-release')
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = queuedExecutable
    const queued = startProgressTurn(playhouse, queuedID, queuedExecutable, held)
    await expect.poll(() => existsSync(queued.active), { timeout: 15_000, message: 'The queue fixture should hold its first turn open.' }).toBe(true)
    playhouse.cli('conversation', 'queue', queuedID, '--message', 'Follow-up from the user.')
    await expect.poll(() => {
      releaseMarker(queued.release, 'Release the next turn.')
      return !queued.cli.running
    }, { timeout: 60_000, message: 'The queued follow-up should run instead of a recovery prompt.' }).toBe(true)
    await queued.cli.finish()
    const queuedTurns = codexTurns(queuedExecutable)
    expect(queuedTurns.length).toBeGreaterThanOrEqual(2)
    expect(queuedTurns[1], 'A queued follow-up must be the next turn the provider receives, ahead of any recovery prompt.').toContain('Follow-up from the user.')

    // The recovery prompt and its reply stay visible in the conversation they ran in.
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = unansweredExecutable
    ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
    await expectTaskIn(page, 'Never settles', 'Blocked')
    await openTask(page, 'Never settles')
    await expect.poll(() => transcriptContains(page, recoveryMarker), { timeout: 15_000, message: 'The recovery prompt Playhouse sent must appear in the visible transcript.' }).toBe(true)
    await expectAutomaticMessageBubble(page, playhouse, unansweredID, recoveryMarker)
    await expect.poll(() => transcriptContains(page, 'Fixture internal reminder reply.'), { timeout: 10_000, message: 'The reply to the recovery prompt must appear in the visible transcript.' }).toBe(true)
    await attachScreenshot(page, CASE, 'Recovery prompt shown as an automatic message')
    for (const hidden of ['Playhouse private outcome reminder hidden', 'Playhouse private outcome response hidden']) {
      expect(await transcriptContains(page, hidden), 'No placeholder replaces the recovery prompt or its reply.').toBe(false)
    }
  } finally {
    for (const turn of held) {
      if (turn.cli.running) releaseMarker(turn.release, 'Release the held turn.')
    }
  }
})

// MARK: A Codex turn waiting for its background command

// case-contract: test_codex_background_command_holds_task_in_progress_until_its_result | A Codex turn that ends without a stopping outcome while a required command it started is still running keeps the task In Progress, with no private prompt, for as long as the command runs, across many more reconciliations of the provider's background terminals than the old five-continuation allowance. When the command ends, Playhouse delivers its real exit status and output to Codex in exactly one private results turn, and the outcome Codex reports there settles the task: Review after a passing command; after a failing command either In Progress again while the agent's rerun is running and Review once the rerun passes, or Blocked with the agent's reason. A command that disappears without a result is reported to the agent as unknown, never as successful. A command still running when Playhouse's wait ceiling passes is reported as still running in the one results turn, is neither terminated nor waited for again, and a turn that ends unsettled after it leaves the task Blocked with the missing-outcome reason. The runtime reports the background wait active and interruptible, so the conversation exposes Stop and asks for confirmation. Declining leaves the command running. Confirming terminates the command, leaves the task in Waiting Response with no failure reason, and starts no further turn. A turn that reports completed while leaving a command running, as with a dev server, settles in Review at once with no wait, no termination, and no results turn.
test('test_codex_background_command_holds_task_in_progress_until_its_result', async ({ playhouse }) => {
  const CASE = 'test_codex_background_command_holds_task_in_progress_until_its_result'
  test.setTimeout(480_000)
  const fixture = repositoryFixture(playhouse)
  const releases: [RunningCLI, string, Record<string, unknown>][] = []
  const startTurn = (taskID: string, executable: string, extra: NodeJS.ProcessEnv = {}, release: Record<string, unknown> = { exitCode: 0, output: '' }) => {
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
    const cli = playhouse.startCLI({
      PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable, PLAYHOUSE_E2E_CODEX_BACKGROUND_RECONCILE_SECONDS: '0.2', ...extra
    }, 'conversation', 'send', taskID, '--message', 'Run the required UI test.')
    releases.push([cli, executable, release])
    return cli
  }
  const status = (taskID: string) => taskStatus(playhouse, taskID)

  const passingExecutable = backgroundFixture(playhouse, 'unique-turns-background-pass')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = passingExecutable
  const { page } = await launch(playhouse, fixture.parent)
  try {
    const passingID = playhouse.createTaskFixture('Waits for the UI test', { roots: [fixture.primary] })
    const passing = startTurn(passingID, passingExecutable)
    // Far more reconciliations than the five continuation turns that used to end in Blocked.
    await expect.poll(() => running(passingExecutable) === 1 && count(passingExecutable, 'listCalls') >= 12, {
      timeout: 30_000, message: 'Playhouse should keep reconciling the running command through the app-server.'
    }).toBe(true)
    expect(status(passingID), 'A required command still running keeps the task In Progress.').toBe('In Progress')
    expect(passing.running, 'The send stays open while the command it waits for runs.').toBe(true)
    expect(codexTurns(passingExecutable), 'Waiting for a command sends the model no prompts.').toHaveLength(1)
    await expectTaskIn(page, 'Waits for the UI test', 'In Progress')
    await attachScreenshot(page, CASE, 'Task stays In Progress while its background command runs')
    releaseCommand(passingExecutable, { exitCode: 0, output: 'Executed 1 test, with 0 failures\n' })
    const passed = await passing.finish()
    expect(passed.status, `The send should finish: ${passed.stdout} ${passed.stderr}`).toBe(0)
    expect(status(passingID), "The outcome reported from the command's result settles the task.").toBe('Review')
    await expectTaskIn(page, 'Waits for the UI test', 'Review')
    const passingTurns = codexTurns(passingExecutable)
    expect(passingTurns, "The command's result is delivered in exactly one private turn.").toHaveLength(2)
    for (const expected of [resultsMarker, 'scripts/test-ui-tart.sh --case fixture', 'completed, exit code 0', 'Executed 1 test, with 0 failures']) {
      expect(passingTurns[1], `The results turn should carry ${expected}.`).toContain(expected)
    }
    expect(terminated(passingExecutable), 'A command that ends on its own is never terminated.').toEqual([])
    await openTask(page, 'Waits for the UI test')
    await expect.poll(() => transcriptContains(page, 'completed, exit code 0'), { timeout: 10_000, message: 'The delivered result must appear in the visible transcript.' }).toBe(true)
    await expectAutomaticMessageBubble(page, playhouse, passingID, 'completed, exit code 0')
    await attachScreenshot(page, CASE, 'Background command result delivered as an automatic message')
    await el(page, 'back-to-board-button').click()
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })

    const retryID = playhouse.createTaskFixture('Fixes the failing UI test', { roots: [fixture.primary] })
    const retryExecutable = backgroundFixture(playhouse, 'unique-turns-background-retry')
    const retry = startTurn(retryID, retryExecutable)
    await expect.poll(() => running(retryExecutable) === 1 && count(retryExecutable, 'listCalls') >= 2, { timeout: 30_000, message: 'The first run should be waited for.' }).toBe(true)
    releaseCommand(retryExecutable, { exitCode: 1, output: 'XCTAssertEqual failed: fixture regression\n' })
    await expect.poll(() => count(retryExecutable, 'started') === 2 && running(retryExecutable) === 1, {
      timeout: 30_000, message: 'The agent should rerun the command after reading its failure.'
    }).toBe(true)
    expect(status(retryID), 'A rerun that is running keeps the task In Progress.').toBe('In Progress')
    releaseCommand(retryExecutable, { exitCode: 0, output: 'Executed 1 test, with 0 failures\n' })
    const retried = await retry.finish()
    expect(retried.status, `The send should finish: ${retried.stdout} ${retried.stderr}`).toBe(0)
    expect(status(retryID)).toBe('Review')
    await expectTaskIn(page, 'Fixes the failing UI test', 'Review')
    const retryTurns = codexTurns(retryExecutable)
    expect(retryTurns, 'Each command result is delivered once: the failure, then the passing rerun.').toHaveLength(3)
    expect(retryTurns[1]).toContain('failed, exit code 1')
    expect(retryTurns[1]).toContain('XCTAssertEqual failed: fixture regression')
    expect(retryTurns[2]).toContain('completed, exit code 0')
    expect(retryTurns[2], 'A delivered result is not delivered again.').not.toContain('XCTAssertEqual failed')

    const failingID = playhouse.createTaskFixture('Cannot fix the UI test', { roots: [fixture.primary] })
    const failingExecutable = backgroundFixture(playhouse, 'unique-turns-background-fail')
    const failing = startTurn(failingID, failingExecutable, {}, { exitCode: 1, output: '' })
    await expect.poll(() => running(failingExecutable) === 1 && count(failingExecutable, 'listCalls') >= 2, { timeout: 30_000, message: 'The failing run should be waited for.' }).toBe(true)
    releaseCommand(failingExecutable, { exitCode: 1, output: 'XCTAssertEqual failed: fixture regression\n' })
    await failing.finish()
    const failingRecord = taskRecord(playhouse, failingID)
    expect(failingRecord.status).toBe('Blocked')
    expect(failingRecord.statusMessage).toContain('The required UI test failed')
    expect(codexTurns(failingExecutable)).toHaveLength(2)
    await expectTaskIn(page, 'Cannot fix the UI test', 'Blocked')
    await expect(cardMessage(page, failingID), "The Blocked card should show the agent's reason.").toBeVisible({ timeout: 10_000 })
    await expect(cardMessage(page, failingID)).toContainText('The required UI test failed')
    await attachScreenshot(page, CASE, "Failed background command ends in Blocked with the agent's reason")

    const vanishedID = playhouse.createTaskFixture('Loses the UI test', { roots: [fixture.primary] })
    const vanishedExecutable = backgroundFixture(playhouse, 'unique-turns-background-vanish')
    const vanished = startTurn(vanishedID, vanishedExecutable, {}, { vanish: true })
    await expect.poll(() => running(vanishedExecutable) === 1 && count(vanishedExecutable, 'listCalls') >= 2, { timeout: 30_000, message: 'The vanishing run should be waited for.' }).toBe(true)
    releaseCommand(vanishedExecutable, { vanish: true })
    await vanished.finish()
    const vanishedTurns = codexTurns(vanishedExecutable)
    expect(vanishedTurns).toHaveLength(2)
    expect(vanishedTurns[1]).toContain('Playhouse did not see its result')
    expect(vanishedTurns[1], 'A command gone from the list is not assumed to have passed.').not.toContain('exit code 0')
    const vanishedRecord = taskRecord(playhouse, vanishedID)
    expect(vanishedRecord.status).toBe('Blocked')
    expect(vanishedRecord.statusMessage).toContain('without a result')
    await expectTaskIn(page, 'Loses the UI test', 'Blocked')

    const stoppedID = playhouse.createTaskFixture('Stopped while waiting', { roots: [fixture.primary] })
    const stoppedExecutable = backgroundFixture(playhouse, 'unique-turns-background-stop')
    const stopped = startTurn(stoppedID, stoppedExecutable)
    await expect.poll(() => running(stoppedExecutable) === 1 && count(stoppedExecutable, 'listCalls') >= 2, { timeout: 30_000, message: 'The run should be waited for before the Stop.' }).toBe(true)
    await openTask(page, 'Stopped while waiting')
    const stop = el(page, 'pause-response-button')
    await expect(stop, 'The conversation should expose Stop during its background wait.').toBeVisible({ timeout: 10_000 })
    await expect(stop).toBeEnabled()
    await clickStop(stop)
    const confirmation = page.getByRole('alertdialog', { name: 'Stop background work?' })
    await expect(confirmation).toBeVisible({ timeout: 5_000 })
    await attachScreenshot(page, CASE, 'Codex background work confirmation')
    await attachScreenshot(page, CASE, 'Codex confirmation in context')
    await attachElementScreenshot(confirmation, CASE, 'Codex confirmation choices')
    await confirmation.getByRole('button', { name: 'Keep Running', exact: true }).click()
    await expect(confirmation).toHaveCount(0, { timeout: 5_000 })
    expect(status(stoppedID)).toBe('In Progress')
    expect(running(stoppedExecutable)).toBe(1)
    await clickStop(stop)
    await expect(confirmation).toBeVisible({ timeout: 5_000 })
    await confirmation.getByRole('button', { name: 'Stop All', exact: true }).click()
    await stopped.finish()
    expect(status(stoppedID), "A Stop during the wait keeps the user's paused state.").toBe('Waiting Response')
    expect(taskRecord(playhouse, stoppedID).statusMessage ?? null, 'A user-requested Stop must not be reported as a failure.').toBeNull()
    expect(backgroundState(stoppedExecutable).terminated, 'Stop ends the command the task was waiting for.').toEqual(['49264'])
    expect(codexTurns(stoppedExecutable), 'Nothing restarts the work after a Stop.').toHaveLength(1)
    await sleep(1_500)
    expect(codexTurns(stoppedExecutable), 'Nothing restarts the work after a Stop.').toHaveLength(1)
    expect(status(stoppedID)).toBe('Waiting Response')
    await expectTaskIn(page, 'Stopped while waiting', 'Waiting Response')

    const serverID = playhouse.createTaskFixture('Leaves a dev server running', { roots: [fixture.primary] })
    const serverExecutable = backgroundFixture(playhouse, 'unique-turns-background-server')
    const server = startTurn(serverID, serverExecutable)
    const served = await server.finish()
    expect(served.status, `The send should finish: ${served.stdout} ${served.stderr}`).toBe(0)
    expect(status(serverID), 'A completed outcome settles the task even with a command left running.').toBe('Review')
    expect(running(serverExecutable), 'The dev server keeps running.').toBe(1)
    expect(terminated(serverExecutable)).toEqual([])
    expect(codexTurns(serverExecutable), 'A settled task gets no results turn.').toHaveLength(1)
    await expectTaskIn(page, 'Leaves a dev server running', 'Review')

    const outlastingID = playhouse.createTaskFixture('Outlasts the wait', { roots: [fixture.primary] })
    const outlastingExecutable = backgroundFixture(playhouse, 'unique-turns-background-timeout')
    const outlasting = startTurn(outlastingID, outlastingExecutable, { PLAYHOUSE_E2E_BACKGROUND_JOB_WAIT_SECONDS: '1.5' })
    await outlasting.finish()
    const outlastingTurns = codexTurns(outlastingExecutable)
    expect(outlastingTurns, 'A command that outlasts the wait earns one prompt and is not waited for again.').toHaveLength(2)
    for (const expected of [resultsMarker, 'still running. Playhouse stopped waiting for it.', 'ran longer than Playhouse waits for a command']) {
      expect(outlastingTurns[1], `The results turn should carry ${expected}.`).toContain(expected)
    }
    expect(outlastingTurns[1], 'A command still running has no result to report.').not.toContain('exit code')
    const outlastingRecord = taskRecord(playhouse, outlastingID)
    expect(outlastingRecord.status, 'An unsettled turn after the wait ran out is not left In Progress.').toBe('Blocked')
    expect(outlastingRecord.statusMessage).toContain('stopped without reporting a stopping outcome')
    expect(running(outlastingExecutable), 'Playhouse does not end a command it merely stopped waiting for.').toBe(1)
    expect(terminated(outlastingExecutable)).toEqual([])
    await expectTaskIn(page, 'Outlasts the wait', 'Blocked')
    await expect(cardMessage(page, outlastingID), 'The Blocked card should say no outcome was reported.').toBeVisible({ timeout: 10_000 })
    await expect(cardMessage(page, outlastingID)).toContainText('stopped without reporting a stopping outcome')
    await attachScreenshot(page, CASE, 'Board after background command outcomes settle')
  } finally {
    for (const [cli, executable, release] of releases) if (cli.running) releaseCommand(executable, release)
  }
})

// case-contract: test_codex_follow_up_queued_during_background_wait_runs_next | A completed answer shows a suggestion while the command runs. Only an explicit click or --send queues it. A follow-up the user queues while a task waits for a command its Codex turn left running ends the wait at once: the follow-up is the next turn the provider receives, ahead of any results or recovery prompt, and the command is neither terminated nor forgotten. When the follow-up's turn ends without a stopping outcome the task stays In Progress and Playhouse waits for the same command again, with no further prompt. When the command ends, its real exit status and output are delivered once in one private results turn, and the outcome Codex reports there settles the task in Review. The follow-up appears once in history.
test('test_codex_follow_up_queued_during_background_wait_runs_next', async ({ playhouse }) => {
  const CASE = 'test_codex_follow_up_queued_during_background_wait_runs_next'
  test.setTimeout(300_000)
  const fixture = repositoryFixture(playhouse)
  const followUp = nativePromptSuggestion
  const executable = backgroundFixture(playhouse, 'unique-turns-background-queue')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const { page } = await launch(playhouse, fixture.parent)
  const taskID = playhouse.createTaskFixture('Follow-up while waiting', { roots: [fixture.primary] })
  const turn = playhouse.startCLI({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable, PLAYHOUSE_E2E_CODEX_BACKGROUND_RECONCILE_SECONDS: '0.2' },
    'conversation', 'send', taskID, '--message', 'Run the required UI test.')
  try {
    await expect.poll(() => running(executable) === 1 && count(executable, 'listCalls') >= 2, { timeout: 30_000, message: 'The command should be waited for before the follow-up.' }).toBe(true)
    expect(codexTurns(executable)).toHaveLength(1)
    await expectTaskIn(page, 'Follow-up while waiting', 'In Progress')
    await openTask(page, 'Follow-up while waiting')
    // waitForPromptSuggestionChip: the completed answer's suggestion shows while the Codex turn
    // waits for its command (the runtime's waitingReplyTurns).
    const chip = el(page, 'prompt-suggestion-chip')
    await expect.poll(async () => await chip.count() > 0 &&
      ((await chip.first().getAttribute('aria-label')) ?? '').concat(await chip.first().textContent() ?? '').includes(followUp), {
      timeout: 40_000, message: `The suggestion ${followUp} should show above the composer.`
    }).toBe(true)
    expect(playhouse.cli('conversation', 'suggestion', taskID)?.source).toBe('native')
    // An automatic send would queue the suggestion or start a second turn; give it time to show.
    await sleep(1_000)
    expect(playhouse.cli('conversation', 'queue-list', taskID), 'Nothing is queued before the click.').toHaveLength(0)
    expect(codexTurns(executable)).toHaveLength(1)
    expect(running(executable)).toBe(1)
    await attachScreenshot(page, CASE, 'Suggested reply while the command runs')
    await attachElementScreenshot(chip, CASE, 'Reply during command wait')
    await chip.click()
    await expect.poll(() => codexTurns(executable).length >= 2, { timeout: 30_000, message: 'The queued follow-up should end the wait and run as the next turn.' }).toBe(true)
    let turns = codexTurns(executable)
    expect(turns[1], 'The follow-up is the next turn the provider receives.').toContain(followUp)
    expect(turns[1]).not.toContain(resultsMarker)
    expect(turns[1]).not.toContain(recoveryMarker)
    const callsAfterFollowUp = count(executable, 'listCalls')
    await expect.poll(() => running(executable) === 1 && count(executable, 'listCalls') >= callsAfterFollowUp + 3, {
      timeout: 30_000, message: 'The same command should be waited for again after the follow-up\'s turn.'
    }).toBe(true)
    expect(count(executable, 'started'), 'The follow-up starts no second command.').toBe(1)
    expect(terminated(executable), 'A queued follow-up does not terminate the command.').toEqual([])
    expect(taskRecord(playhouse, taskID).status, 'The command still running keeps the task In Progress after the follow-up.').toBe('In Progress')
    expect(codexTurns(executable), 'Waiting again sends the model no prompt.').toHaveLength(2)
    // The follow-up's text equals the next chip's, so check the user message's own row.
    await expect.poll(async () => {
      const sent = historyMessages(playhouse, taskID).find(message => message.role === 'user' && String(message.text ?? '').includes(followUp))
      if (!sent) return false
      return await transcriptRow(page, sent as { id: string; role: string }).count() > 0
    }, { timeout: 15_000, message: 'The follow-up must appear in the visible transcript.' }).toBe(true)
    // The running command keeps starting new transitions. Wait for the
    // current frame's transitions, then capture the live transcript.
    await page.evaluate(() => Promise.allSettled(document.getAnimations()
      .filter(animation => animation.playState === 'running' && animation.effect?.getTiming().iterations !== Infinity)
      .map(animation => animation.finished)).then(() => undefined))
    await page.screenshot({ path: join(captureDirectory(CASE), 'Follow-up answered while the command is still waited for.png') })

    releaseCommand(executable, { exitCode: 0, output: 'Executed 1 test, with 0 failures\n' })
    await waitForStatus(playhouse, taskID, 'Review', 60_000, "The outcome reported from the command's result should settle the task.")
    await turn.finish()
    turns = codexTurns(executable)
    expect(turns, "The command's result is delivered in exactly one private turn after the follow-up.").toHaveLength(3)
    expect(turns.filter(text => text.includes(resultsMarker))).toHaveLength(1)
    expect(turns[2]).toContain('completed, exit code 0')
    expect(turns[2]).toContain('Executed 1 test, with 0 failures')
    expect(turns.some(text => text.includes(recoveryMarker)), 'No recovery prompt is sent while a command is waited for.').toBe(false)
    expect(terminated(executable)).toEqual([])
    expect(historyTexts(playhouse, taskID).filter(text => text.includes(followUp)), 'The follow-up appears once in history.').toHaveLength(1)
    await expect.poll(() => transcriptContains(page, 'completed, exit code 0'), { timeout: 15_000, message: 'The delivered result must appear in the visible transcript.' }).toBe(true)
    const resultBubble = page.locator('[data-testid^="playhouse-message-"]').filter({ hasText: 'completed, exit code 0' }).last()
    await expect(resultBubble.getByRole('button', { name: 'Expand automatic message to show all text' })).toBeVisible()
    const sender = await resultBubble.locator('[data-testid^="playhouse-message-label-"]').boundingBox()
    const preview = await resultBubble.locator('[data-testid^="automatic-message-preview-"]').boundingBox()
    expect(sender!.y + sender!.height).toBeLessThan(preview!.y)
    expect(sender!.x + sender!.width).toBeGreaterThanOrEqual(preview!.x + preview!.width)
    expect(await resultBubble.locator('.more').evaluate(button => {
      const first = Array.from(button.childNodes).find(node => node.nodeType === Node.ELEMENT_NODE || node.textContent?.trim())
      return first?.nodeType === Node.ELEMENT_NODE
    })).toBe(true)
    await attachScreenshot(page, CASE, 'Command result delivered once after the follow-up')
    await expectTaskIn(page, 'Follow-up while waiting', 'Review')
    await attachScreenshot(page, CASE, 'Review card after the follow-up and the command result')
  } finally {
    if (turn.running) releaseCommand(executable, { exitCode: 0, output: '' })
  }
})

// case-contract: test_codex_background_wait_survives_daemon_restart | A daemon killed while a task waits for a command its Codex turn left running does not strand the task: the next daemon finds the persisted wait, reconnects to the same app-server, keeps the task In Progress with no new prompt, and resumes reconciling the provider's background terminals. A command that ends after the restart has its real exit status and output delivered once, and the agent's rerun is waited for again. A command that ended while no daemon was connected is reported to the agent as having no result Playhouse saw, never as successful, and the agent's blocked outcome settles the task in Blocked with its reason. The user's message appears once in history across both restarts.
test('test_codex_background_wait_survives_daemon_restart', async ({ playhouse }) => {
  const CASE = 'test_codex_background_wait_survives_daemon_restart'
  test.setTimeout(360_000)
  const fixture = repositoryFixture(playhouse)
  const executable = backgroundFixture(playhouse, 'unique-turns-background-retry-daemon')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  // restartServiceEnvironment: the profile's daemon is private to this test; its reconcile period
  // reaches every daemon the profile starts and every request the window sends.
  playhouse.env.PLAYHOUSE_E2E_CODEX_BACKGROUND_RECONCILE_SECONDS = '0.2'
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Waits across a restart', '--prompt', fixtureTaskPrompt,
    '--root', fixture.primary, '--provider', 'codex').id
  let { page } = await launch(playhouse, fixture.parent)
  try {
    await openTask(page, 'Waits across a restart')
    // Sent from the composer, as the native window does: when the daemon dies mid-send, the window's
    // send follows the reattached turn on the fresh daemon (bridge.ts runTurn) and shows no error.
    await sendFromComposer(page, 'Run the required UI test.')
    await expect.poll(() => running(executable) === 1 && count(executable, 'listCalls') >= 2, { timeout: 30_000, message: 'The command should be waited for before the daemon dies.' }).toBe(true)
    const server = agentManifest(playhouse, 'codex')?.manifest.process
    expect(server, 'The turn runs on a shared Codex app-server.').toBeTruthy()

    await killDaemon(playhouse)
    const callsBeforeRestart = count(executable, 'listCalls')
    page = await (await playhouse.launch()).firstWindow()
    await openTask(page, 'Waits across a restart')
    await expect.poll(() => running(executable) === 1 && count(executable, 'listCalls') >= callsBeforeRestart + 3, {
      timeout: 40_000, message: 'The fresh daemon should resume reconciling the running command.'
    }).toBe(true)
    expect(agentManifest(playhouse, 'codex')?.manifest.process, 'The fresh daemon reconnects to the same app-server.').toEqual(server)
    await waitForStatus(playhouse, taskID, 'In Progress', 30_000, 'A wait cut off by a restart keeps the task In Progress.')
    expect(codexTurns(executable), 'Resuming the wait sends the model no prompt.').toHaveLength(1)
    await expect(el(page, 'codex-chat-error'), 'A resumed wait is not a failed turn.').toHaveCount(0)
    await expectTaskIn(page, 'Waits across a restart', 'In Progress')
    await attachScreenshot(page, CASE, 'Task stays In Progress after the daemon restarts mid-wait')

    releaseCommand(executable, { exitCode: 1, output: 'XCTAssertEqual failed: fixture regression\n' })
    await expect.poll(() => count(executable, 'started') === 2 && running(executable) === 1, {
      timeout: 30_000, message: 'The agent should rerun the command after reading the failure delivered after the restart.'
    }).toBe(true)
    let turns = codexTurns(executable)
    expect(turns, 'The result is delivered in exactly one private turn.').toHaveLength(2)
    expect(turns[1]).toContain('failed, exit code 1')
    expect(turns[1]).toContain('XCTAssertEqual failed: fixture regression')
    const rerunCalls = count(executable, 'listCalls')
    await expect.poll(() => count(executable, 'listCalls') >= rerunCalls + 3, { timeout: 30_000, message: 'The rerun should be waited for before the second restart.' }).toBe(true)
    await waitForStatus(playhouse, taskID, 'In Progress', 30_000, 'A rerun that is running keeps the task In Progress.')
    await openTask(page, 'Waits across a restart')
    await expect.poll(() => transcriptContains(page, 'failed, exit code 1'), { timeout: 15_000, message: 'The result delivered after the restart must appear in the visible transcript.' }).toBe(true)
    await attachScreenshot(page, CASE, 'Failure delivered after the restart and rerun in progress')

    // The rerun ends with no daemon connected: its completion event reaches nobody.
    await killDaemon(playhouse)
    releaseCommand(executable, { vanish: true })
    page = await (await playhouse.launch()).firstWindow()
    await openTask(page, 'Waits across a restart')
    await waitForStatus(playhouse, taskID, 'Blocked', 60_000, "The agent's outcome for the lost result should settle the task.")
    expect(taskRecord(playhouse, taskID).statusMessage).toContain('without a result')
    turns = codexTurns(executable)
    expect(turns, 'The lost result is reported in exactly one more private turn.').toHaveLength(3)
    expect(turns[2]).toContain('Playhouse did not see its result')
    expect(turns[2], 'A command that ended unseen is not assumed to have passed.').not.toContain('exit code 0')
    expect(turns[2], 'A delivered result is not delivered again.').not.toContain('XCTAssertEqual failed')
    expect(terminated(executable)).toEqual([])
    expect(historyTexts(playhouse, taskID).filter(text => text === 'Run the required UI test.'), "The user's message appears once across both restarts.").toHaveLength(1)
    await expect.poll(() => transcriptContains(page, 'Playhouse did not see its result'), { timeout: 15_000, message: "The lost result's report must appear in the visible transcript." }).toBe(true)
    await attachScreenshot(page, CASE, 'Lost result reported after the second restart')
    await expectTaskIn(page, 'Waits across a restart', 'Blocked')
    await expect(cardMessage(page, taskID), "The Blocked card should show the agent's reason.").toBeVisible({ timeout: 10_000 })
    await expect(cardMessage(page, taskID)).toContainText('without a result')
    await attachScreenshot(page, CASE, 'Blocked card after the result was lost in a restart')
  } finally {
    if (running(executable) > 0) releaseCommand(executable, { exitCode: 0, output: '' })
  }
})

// MARK: Progress on failed turns and questions

// case-contract: test_task_progress_reports_clear_on_failed_turns_and_questions | Progress reports clear when turns fail or are interrupted and when Codex requests user input; a staged completed outcome is discarded if its turn fails, leaving the task Blocked. The task card removes the report while lifecycle states remain Blocked or In Progress. A blocking structured question appears inline and moves the task to Waiting Response; its answer resumes the active turn in In Progress, and the answered turn finishes in Waiting Response. First-thread instructions distinguish source repository paths from active task worktree paths, allow read-only inspection without attaching a repo, and reserve repository add APIs for changes that need a worktree.
test('test_task_progress_reports_clear_on_failed_turns_and_questions', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const fixture = repositoryFixture(playhouse)
  let { app, page } = await launch(playhouse, fixture.parent)
  const held: HeldTurn[] = []
  const markers: string[] = []
  try {
    for (const [behavior, expectedReason] of [['progress-hold-release-failed', 'failed'], ['progress-hold-release-interrupted', 'interrupted']]) {
      const title = `Progress ${expectedReason}`
      const taskID = playhouse.createTaskFixture(title, { roots: [fixture.primary] })
      const executable = playhouse.codexFixture(behavior)
      const turn = startProgressTurn(playhouse, taskID, executable, held)
      await expect.poll(() => existsSync(turn.active), { timeout: 10_000 }).toBe(true)
      const staged = playhouse.cli('task', 'outcome', taskID, 'completed')
      expect(staged.outcome).toBe('completed')
      expect(staged.taskStatus).toBe('In Progress')
      const id = taskID.toUpperCase()
      const report = () => el(page, `task-progress-report-${id}`)
      const label = () => el(page, `task-progress-label-${id}`)
      playhouse.cli('task', 'progress', 'publish', taskID, '--type', 'testing', '--detail', 'Waiting for the result')
      expect(taskRecord(playhouse, taskID).progressLabel).toBe('Testing')
      // Closing the app also stops this CLI send. Replace the window during
      // the turn, then restart the app between turns below.
      const previous = page
      const next = app.waitForEvent('window')
      await app.evaluate(({ Menu }) => Menu.getApplicationMenu()!.getMenuItemById('new-window')!.click())
      page = await next
      await page.getByTestId('board-title').waitFor()
      await previous.close()
      await expect(el(page, `task-card-${id}`), 'The active task should appear on the board.').toBeVisible({ timeout: 5_000 })
      expect(taskRecord(playhouse, taskID).progressLabel, 'Progress should remain persisted after the window reopens.').toBe('Testing')
      await expect(label(), 'The active task card should show progress before a failed turn.').toContainText('Testing', { timeout: 20_000 })
      expect(taskRecord(playhouse, taskID).status).toBe('In Progress')

      releaseMarker(turn.release, 'Release the active turn.')
      const result = await turn.cli.finish()
      expect(result.response.ok ?? true, `The fixture turn should end as ${expectedReason}.`).toBe(false)
      const stopped = taskRecord(playhouse, taskID)
      expect(stopped.status).toBe('Blocked')
      expect(stopped.progressLabel ?? null).toBeNull()
      await expect(report(), 'A failed or interrupted turn should remove its progress row from the card.').toHaveCount(0, { timeout: 10_000 })
      await expectTaskIn(page, title, 'Blocked')
    }

    const questionFixture = playhouse.codexFixture('progress-user-question')
    playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = questionFixture
    ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
    const questionTask = playhouse.cli('task', 'create', '--title', 'Progress question', '--prompt', fixtureTaskPrompt,
      '--repo', fixture.primary, '--root', fixture.parent)
    expect((questionTask.repositoryWorktrees as any[]).map(worktree => worktree.repositoryPath)).toEqual([fixture.primary])
    await openTask(page, 'Progress question')
    const questionTaskID = playhouse.taskID('Progress question')
    const questionHistory = questionFixture + '.history'
    const active = questionFixture + '.turn-active', release = questionFixture + '.turn-release'
    const outcomeHold = questionFixture + '.outcome-hold', outcomeActive = questionFixture + '.outcome-active', outcomeRelease = questionFixture + '.outcome-release'
    for (const marker of [active, release, outcomeHold, outcomeActive, outcomeRelease]) rmSync(marker, { force: true })
    markers.push(release, outcomeRelease)
    await sendFromComposer(page, 'Please share your plan.')
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The question fixture should hold the turn before asking for input.' }).toBe(true)
    const waitingReport = playhouse.cli('task', 'progress', 'publish', questionTaskID, '--type', 'reviewing', '--detail', 'Preparing a question')
    expect(waitingReport.progressLabel).toBe('Reviewing')
    releaseMarker(release, 'Release the active turn.')
    const questionForm = el(page, 'conversation-user-input-request')
    await expect(questionForm, 'Structured questions should appear inline in the conversation.').toBeVisible({ timeout: 10_000 })
    await expect.poll(() => existsSync(questionHistory), { timeout: 5_000 }).toBe(true)
    const threadInstructions = String(JSON.parse(readFileSync(questionHistory, 'utf8')).threadStartDeveloperInstructions ?? '')
    for (const text of ['Active task worktrees for edits', 'workspace repos list', 'task repository add', 'read-only inspection of returned source paths',
      'Add a repository to this task only when you intend to create or commit changes in it', 'workspace repos list', 'task repository add',
      'Do not interrupt the user or ask them to confirm the selection merely because the task appears unrelated.']) {
      expect(threadInstructions).toContain(text)
    }
    expect(existsSync(questionFixture + '.assessment.history'), 'A question should not spawn a parallel repository-assessment thread.').toBe(false)
    await expect(el(page, 'ai-question-form-title')).toBeVisible()
    expect(taskRecord(playhouse, questionTaskID).status).toBe('Waiting Response')
    expect(taskRecord(playhouse, questionTaskID).progressLabel ?? null, 'Progress should clear as soon as Codex requests user input.').toBeNull()
    await el(page, 'back-to-board-button').click()
    await expect(el(page, 'board-title'), 'The board should reopen after leaving the pending question.').toBeVisible({ timeout: 5_000 })
    await expect(el(page, `task-progress-label-${questionTaskID.toUpperCase()}`), "The active task card should not retain the agent's progress row.").toHaveCount(0, { timeout: 10_000 })
    await openTask(page, 'Progress question')
    await expect(questionForm, 'Reopening should restore the pending question inline.').toBeVisible({ timeout: 5_000 })
    const option = questionForm.getByRole('button', { name: 'Continue', exact: true }).first()
    await expect(option, 'Question option is missing: Continue').toBeVisible({ timeout: 5_000 })
    await option.scrollIntoViewIfNeeded()
    await option.click()
    await expect(option, 'Clicking the question option should select it: Continue').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
    releaseMarker(outcomeHold, 'Hold final turn completion for answer status verification.')
    await el(page, 'submit-ai-answers-button').click()
    await expect.poll(() => existsSync(outcomeActive), { timeout: 10_000, message: 'The fixture should acknowledge the answer and hold final completion.' }).toBe(true)
    await expect.poll(() => taskStatus(playhouse, questionTaskID), { timeout: 10_000, message: 'Answering should leave the active turn In Progress until it finishes.' }).toBe('In Progress')
    await el(page, 'back-to-board-button').click()
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
    await expectTaskIn(page, 'Progress question', 'In Progress')
    await openTask(page, 'Progress question')
    releaseMarker(outcomeRelease, 'Release final turn completion.')
    await expect(questionForm, 'Submitting the answer should remove the inline question.').toHaveCount(0, { timeout: 5_000 })
    await expect(transcriptMessage(page, 'Answer received: Continue.'), 'The resumed turn should receive the submitted answer.').toBeAttached({ timeout: 10_000 })
    await expect.poll(() => taskStatus(playhouse, questionTaskID), {
      timeout: 10_000, intervals: [50], message: 'An answered turn without an explicit completion outcome should return to Waiting Response.'
    }).toBe('Waiting Response')
    expect(taskRecord(playhouse, questionTaskID).progressLabel ?? null).toBeNull()
    await el(page, 'back-to-board-button').click()
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
    await expectTaskIn(page, 'Progress question', 'Waiting Response')
  } finally {
    for (const turn of held) if (turn.cli.running) releaseMarker(turn.release, 'Release the active turn.')
    for (const marker of markers) releaseMarker(marker, 'Release after the case.')
  }
})

// MARK: Claude background agents and shells

// case-contract: test_claude_background_agent_keeps_turn_open_until_resolved | A Claude background Agent/Task call renders a live subagent activity that stays in progress through its launch confirmation and intermediate progress, resolves only once its real completion notification arrives, and keeps the turn open until then instead of settling early. A status-only completion update is not shown as an agent result; the summary-bearing notification is persisted as one normal assistant message in the parent conversation, appears in the visible transcript as the agent's row (named, finished working, with an arrow) rather than a reply bubble, opens the report in the read-only agent window when clicked, and survives fresh CLI/XPC history reads and app reopening without duplication. The agent's window, opened while it runs and again after it finishes, also shows its own work read from its Claude Code sidechain file (found by the meta file naming the launching tool use): its prompt without Claude Code's own reminders, its text, and its tool calls with their input and output, each after the text it followed, ending with its report once as the final answer only after it finishes; a window left open on the running agent updates with that report when the agent finishes, without reopening it. A failed background agent remains inspectable as a failed activity, and its error summary is not added as an assistant result. When a background agent's notification wakes the parent after its result, the turn stays open through that resumed work, including when the last agent finishes while the woken parent is still streaming, and ends only with the parent's next result, keeping its final answer and both agent reports. A failed agent whose notification the running turn already consumed ends the send promptly instead of waiting for a wake. The system prompt Playhouse appends for Claude lets it run shell commands and agents in the foreground or background, forbids only processes detached with & or nohup, says it can end its response while background work runs instead of waiting and must report the outcome only after the background results, and no longer tells it to sleep, keep shell commands in the foreground, or keep its turn open for work it started.
test('test_claude_background_agent_keeps_turn_open_until_resolved', async ({ playhouse }) => {
  const CASE = 'test_claude_background_agent_keeps_turn_open_until_resolved'
  test.setTimeout(360_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.claudeFixture('claude-fixture-background-agent')
  const summaryPause = executable + '.background-summary-pause', summaryReady = executable + '.background-summary-ready'
  const summaryRelease = executable + '.background-summary-release'
  const wakePause = executable + '.background-wake-pause', wakeReady = executable + '.background-wake-ready'
  const wakeRelease = executable + '.background-wake-release'
  writeFileSync(summaryPause, 'Pause after status-only completion.\n')
  const taskID = claudeTask(playhouse, 'Claude background agent', fixture.primary)
  // The fixture writes the agent's own work where Claude Code keeps its session files.
  const claudeConfig = join(playhouse.dataDirectory, 'claude-config')
  Object.assign(playhouse.env, { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable, CLAUDE_CONFIG_DIR: claudeConfig, PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR: claudeConfig })
  let { app, page } = await launch(playhouse, fixture.parent)
  const claudeEnvironment = { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable }
  try {
    await openTask(page, 'Claude background agent')
    await sendFromComposer(page, 'Launch a background agent for this turn.')
    await waitForFile(summaryReady, 15_000, 'The fixture should pause after its status-only completion update.')

    const subagentRow = el(page, 'codex-subagent-row-toolu_background_agent')
    await expect(subagentRow, 'A background Agent/Task call should render a live subagent row.').toBeAttached({ timeout: 10_000 })
    await expect(subagentRow).toHaveAttribute('aria-label', /started working/)
    await expect.poll(() => transcriptContains(page, 'STARTED'), {
      timeout: 10_000, message: 'The parent response should be visible while the background summary notification is still pending.'
    }).toBe(true)
    expect(taskRecord(playhouse, taskID).status,
      'The parent task must remain active after Claude returns its result but before the background summary notification.').toBe('In Progress')
    const reportRow = el(page, 'agent-report-row-toolu_background_agent')
    await expect(reportRow, 'A status-only completion must not render progress text as the agent result.').toHaveCount(0)
    // The running agent's window shows its own work so far, read from its sidechain file.
    await subagentRow.getByTestId('subagent-row-chevron').click()
    const agentWindow = el(page, 'subagent-conversation-panel')
    await expect(agentWindow, "The running agent's arrow should open its window.").toBeVisible({ timeout: 5_000 })
    await expect(agentWindow, "The running agent's window should show the prompt it was given.").toContainText('check something', { timeout: 10_000 })
    await expect(agentWindow, "The running agent's window should show its text.").toContainText('Checking the fixture README first.')
    expect(await transcriptContains(page, 'Fixture reminder'), "Claude Code's own reminders are not part of the agent's work.").toBe(false)
    await expect(agentWindow, "Claude Code's own reminders are not part of the agent's work.").not.toContainText('Fixture reminder')
    const agentToolCall = agentWindow.getByTestId('conversation-tool-call-toolu_bg_sub_read')
    await expect(agentToolCall, "The running agent's window should show its tool calls.").toBeVisible({ timeout: 5_000 })
    await expect(agentWindow, 'The report is not shown before the agent finishes.').not.toContainText('Background check finished.')
    expect(await transcriptContains(page, 'Background check finished.'), 'The report is not shown before the agent finishes.').toBe(false)
    const agentText = agentWindow.getByTestId('assistant-message-msg_bg_sub_1-0')
    await expect(agentText, "The agent's text renders as its own message.").toBeVisible()
    const [toolCall, followed] = await rowEdges(page, [agentToolCall, agentText], "in the running agent's window")
    expect(toolCall.top, "The agent's tool call sits after the text it followed.").toBeGreaterThanOrEqual(followed.bottom - 1)
    // The agent's shell call collapses to its command; expanding shows its purpose, input and output.
    await expect(agentWindow.getByTestId('conversation-tool-call-command-toolu_bg_sub_read'), 'The collapsed agent tool call shows the start of its command.')
      .toContainText('cat README.md')
    await agentWindow.getByTestId('conversation-tool-call-toggle-toolu_bg_sub_read').click()
    const agentToolSummary = agentWindow.getByTestId('conversation-tool-call-summary-toolu_bg_sub_read')
    await expect(agentToolSummary, "Expanding the agent's tool call shows its purpose.").toBeVisible({ timeout: 5_000 })
    await expect(agentToolSummary).toHaveText(/^\s*Read the fixture/)
    await expect(agentWindow.getByTestId('conversation-tool-call-input-toolu_bg_sub_read'), "The agent's tool call shows its input.").toContainText('cat README.md')
    await expect(agentWindow.getByTestId('conversation-tool-call-output-toolu_bg_sub_read'), "The agent's tool call shows its output.").toContainText('Fixture README')
    await attachScreenshot(page, CASE, 'Claude background agent work while running')
    // The window left open on the running agent updates once it finishes, without reopening it.
    writeFileSync(summaryRelease, 'Release summary notification.\n')
    const agentReport = agentWindow.getByTestId('assistant-message-msg_bg_sub_2-0')
    await expect(agentReport, 'The open agent window should show the report once the agent finishes.').toBeVisible({ timeout: 15_000 })
    await expect(agentWindow, 'The agent window stays open while it updates.').toBeVisible()
    await expect(el(page, 'assistant-message-toolu_background_agent-report'),
      'The report the agent already wrote as its last text is shown once, not added again.').toHaveCount(0)
    const [earlierWork, reported] = await rowEdges(page, [agentToolCall, agentReport], "once the agent's report shows")
    expect(earlierWork.bottom, "The report follows the agent's earlier work.").toBeLessThanOrEqual(reported.top + 1)
    await attachScreenshot(page, CASE, 'Claude background agent window updated with its report')
    await el(page, 'subagent-back-button').click()
    await expect(agentWindow).toHaveCount(0, { timeout: 5_000 })
    // The suggestion chip that arrived under the agent's window doesn't leave the composer over the transcript.
    const transcriptScrollView = scrollView(page)
    await expect(el(page, 'prompt-suggestion-chip'), "The turn's suggested prompt shows once the window closes.").toBeVisible({ timeout: 30_000 })
    await expect(transcriptScrollView, 'The transcript takes pointer input again once the agent\'s window closes.').toBeVisible({ timeout: 5_000 })
    // isHittable: a trial click fails while anything else would take the pointer at the transcript's middle.
    await transcriptScrollView.click({ trial: true, timeout: 5_000 })
    expect((await box(el(page, 'chat-composer'))).y, 'The composer, suggestion included, sits below the transcript.')
      .toBeGreaterThanOrEqual(maxY(await box(transcriptScrollView)) - 1)
    // The fixture reports no outcome, so an outcome nudge turn follows at once; each turn that
    // settles folds Worked for closed again. Expand only after everything has settled.
    await waitForStatus(playhouse, taskID, 'Waiting Response', 30_000, 'The turn and its outcome nudge should settle.')
    await expect(el(page, 'pause-response-button'), 'The window should show the settled turn.').toHaveCount(0, { timeout: 15_000 })
    const finishedRow = page.locator('[data-testid="codex-subagent-row-toolu_background_agent"][aria-label*="finished working"]')
    await expect.poll(async () => {
      // The final answer folds agent rows into a collapsed Worked for; expand only when it is collapsed.
      if (!(await subagentRow.count())) await expandActivityDetails(page, 2_000)
      return await finishedRow.count() > 0
    }, { timeout: 10_000, message: 'The row must resolve to completed only once the real notification arrives, not the launch confirmation.' }).toBe(true)
    expect(await scrollTranscriptUntilExists(page, reportRow), 'The completed background-agent result should appear in the parent conversation transcript.').toBe(true)
    await expect(reportRow, 'The result should appear exactly once in the parent conversation.').toHaveCount(1)
    await expect(reportRow, "The result should appear as the agent's row, not as a reply bubble.").toHaveAttribute('aria-label', /Explore finished working/)
    await expect(el(page, 'assistant-message-claude-background-agent-result-toolu_background_agent'),
      "The agent's report should not render as a parent reply bubble.").toHaveCount(0)
    const reportChevron = reportRow.getByTestId('subagent-row-chevron')
    await expect(reportChevron, "The agent's row should show an arrow that opens it.").toBeVisible()
    await attachScreenshot(page, CASE, 'Claude background agent report row')
    await reportChevron.click()
    await expect(agentWindow, "The agent row's arrow should open the agent's window.").toBeVisible({ timeout: 5_000 })
    await expect(agentWindow, "The agent window should show the agent's report.").toContainText('Background check finished.', { timeout: 10_000 })
    await expect(agentWindow, "The finished agent's window keeps its earlier work.").toContainText('Checking the fixture README first.')
    await expect(agentWindow.getByTestId('conversation-tool-call-toolu_bg_sub_read'), "The finished agent's window keeps its tool calls.").toBeVisible()
    await attachScreenshot(page, CASE, 'Claude background agent report opened')
    await el(page, 'subagent-back-button').click()
    await expect(agentWindow).toHaveCount(0, { timeout: 5_000 })

    const history = playhouse.cliWith(claudeEnvironment, 'conversation', 'history', taskID)
    const activity = (history.activities as any[]).find(entry => entry.childThreadID === 'toolu_background_agent')
    expect(activity, 'The background agent is a stored activity.').toBeTruthy()
    expect(activity.status).toBe('completed')
    expect(activity.backgroundTaskID).toBe('bgtask-fixture-1')
    const launchArguments = playhouse.claudeTurns(executable)[0]?.arguments ?? []
    const systemPromptIndex = launchArguments.indexOf('--append-system-prompt')
    expect(systemPromptIndex, 'Claude is launched with Playhouse\'s system prompt.').toBeGreaterThanOrEqual(0)
    const systemPrompt = launchArguments[systemPromptIndex + 1]
    for (const guidance of ['Never detach a process with & or nohup', "in the foreground or with the Bash tool's run_in_background",
      'run Agent/Task calls in the foreground or in the background', 'you can end your response instead of waiting',
      'Report the task outcome only after you have handled every background result']) {
      expect(systemPrompt, `Claude should be told how Playhouse handles background agents: ${guidance}`).toContain(guidance)
    }
    for (const contradiction of ['including long sleeps', 'never end your turn while work you started is still running', 'Never background a shell command']) {
      expect(systemPrompt, `Claude must not be told to block on background agents it launched: ${contradiction}`).not.toContain(contradiction)
    }

    ;({ app, page } = await relaunch(playhouse, app, fixture.parent))
    await openTask(page, 'Claude background agent')
    const restoredReport = el(page, 'agent-report-row-toolu_background_agent')
    expect(await scrollTranscriptUntilExists(page, restoredReport), 'The result should remain visible after reopening the conversation.').toBe(true)
    await expect(restoredReport, 'Reopening should not duplicate the result message.').toHaveCount(1)

    await el(page, 'back-to-board-button').click()
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
    const failedTaskID = claudeTask(playhouse, 'Claude failed background agent', fixture.primary)
    await openTask(page, 'Claude failed background agent')
    await sendFromComposer(page, 'Launch a background agent failure case.')
    const failedSentAt = Date.now()
    await expect.poll(() => transcriptContains(page, 'The background check failed.'), {
      timeout: 15_000, message: "The parent's answer should remain visible for a failed agent turn."
    }).toBe(true)
    // The section is open while the turn runs and folds into Worked for once the answer lands, so
    // expand only when it is actually collapsed.
    const failedAgentRow = el(page, 'codex-subagent-row-toolu_background_agent')
    const failedAgentRowWithFailure = page.locator('[data-testid="codex-subagent-row-toolu_background_agent"][aria-label*="failed"]')
    let failedExpandAttempts = 0
    await expect.poll(async () => {
      if (!(await failedAgentRow.count()) && failedExpandAttempts < 3) {
        failedExpandAttempts += 1
        await expandActivityDetails(page, 2_000)
      }
      return await failedAgentRowWithFailure.count() > 0
    }, { timeout: 15_000, message: 'The failed agent row never appeared.' }).toBe(true)
    await expect(el(page, 'agent-report-row-toolu_background_agent'), 'A failed agent summary must not appear as a successful assistant result.').toHaveCount(0)
    await expect(el(page, 'pause-response-button')).toHaveCount(0, { timeout: 20_000 })
    // The time the send took is read from the daemon's own record of when its turns ended.
    expect(sendSettledSeconds(playhouse, failedTaskID),
      `A notification the running turn already consumed must not hold the turn open for a wake that never comes (observed ${(Date.now() - failedSentAt) / 1000} s).`).toBeLessThan(10)
    const failedHistory = playhouse.cliWith(claudeEnvironment, 'conversation', 'history', failedTaskID)
    const failedActivity = (failedHistory.activities as any[]).find(entry => entry.childThreadID === 'toolu_background_agent')
    expect(failedActivity?.status).toBe('failed')
    expect((failedHistory.messages as any[] ?? []).some(message => message.phase === 'subagent_report')).toBe(false)

    await el(page, 'back-to-board-button').click()
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
    writeFileSync(wakePause, 'Pause after the last notification arrives mid-work.\n')
    const wakeTaskID = claudeTask(playhouse, 'Claude woken parent', fixture.primary)
    await openTask(page, 'Claude woken parent')
    await sendFromComposer(page, 'Launch background agents wake the parent.')
    await waitForFile(wakeReady, 15_000, 'The fixture should pause after the last notification arrives mid-work.')
    await expect.poll(() => transcriptContains(page, 'WAKE STARTED'), { timeout: 10_000 }).toBe(true)
    // A fast fixture can stream its first message before the composer swaps Send for Stop.
    await expect(el(page, 'pause-response-button'), "The composer should show Stop once the woken parent's turn is running.").toBeVisible({ timeout: 5_000 })
    // Settling on the stale earlier result would end the turn right after the last notification;
    // give that regression time to show.
    expect(await staysFalse(async () => await el(page, 'pause-response-button').count() === 0, 2_000),
      "The woken parent's turn must stay active until its next result.").toBe(true)
    const wakeStopButton = el(page, 'pause-response-button')
    await expect(wakeStopButton, 'The composer should keep its Stop control visible during resumed work.').toBeVisible()
    await attachScreenshot(page, CASE, 'Claude woken parent remains active with Stop available')
    await attachElementScreenshot(wakeStopButton, CASE, 'Claude woken parent Stop control')
    expect(taskRecord(playhouse, wakeTaskID).status).toBe('In Progress')
    expect(await transcriptContains(page, 'WAKE FINAL')).toBe(false)
    writeFileSync(wakeRelease, "Release the woken parent's final answer.\n")
    await expect.poll(() => transcriptContains(page, 'WAKE FINAL'), {
      timeout: 15_000, message: "The woken parent's final answer should appear once it sends its next result."
    }).toBe(true)
    // The final answer folds the turn's commentary into Worked for; expand it.
    let wakeExpandAttempts = 0
    await expect.poll(async () => {
      if (await transcriptContains(page, 'WAKE RESUMED')) return true
      if (wakeExpandAttempts < 3) {
        wakeExpandAttempts += 1
        await expandActivityDetails(page, 2_000)
      }
      return false
    }, { timeout: 10_000, message: 'Work the woken parent does should be visible.' }).toBe(true)
    const wakeMessages = (playhouse.cliWith(claudeEnvironment, 'conversation', 'history', wakeTaskID).messages ?? []) as any[]
    expect(wakeMessages.filter(message => message.role === 'assistant' && message.phase !== 'subagent_report').at(-1)?.text).toBe('WAKE FINAL')
    expect(wakeMessages.filter(message => message.phase === 'subagent_report').map(message => message.text).sort())
      .toEqual(['Reviewer A finished.', 'Reviewer B finished.'])
  } finally {
    writeFileSync(summaryRelease, 'Release summary notification.\n')
    writeFileSync(wakeRelease, "Release the woken parent's final answer.\n")
  }
})

// case-contract: test_claude_background_shell_keeps_turn_open_through_wake | A Claude Bash call launched with run_in_background stays an in-progress activity after its launch confirmation and keeps the turn open after Claude's result while the shell runs, and still after the shell's notification empties the background task list, until the parent turn Claude Code wakes to deliver that notification sends its own result. The woken turn's answer is the final answer, the outcome it reports moves the task to Review without private outcome reminders, and the shell's completion resolves its activity with the command status without becoming an agent report. When the shell finishes before Claude's first result, so the woken turn starts before that result arrives, the turn waits for both results.
test('test_claude_background_shell_keeps_turn_open_through_wake', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.claudeFixture('claude-fixture-background-shell')
  const stage = (name: string) => `${executable}.background-shell-${name}`
  writeFileSync(stage('running-pause'), 'Pause while the shell runs.\n')
  writeFileSync(stage('wake-pause'), 'Pause before the woken turn.\n')
  const taskID = claudeTask(playhouse, 'Claude background shell', fixture.primary)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const claudeEnvironment = { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable }
  const { page } = await launch(playhouse, fixture.parent)
  const stop = el(page, 'pause-response-button')
  try {
    await openTask(page, 'Claude background shell')
    await sendFromComposer(page, 'Launch a background shell for this turn.')
    await waitForFile(stage('running-ready'), 15_000, "The fixture should pause after Claude's result while the shell runs.")
    await expect.poll(() => transcriptContains(page, 'SHELL STARTED'), { timeout: 10_000 }).toBe(true)
    await expect(stop, 'The turn must stay active while a background shell runs.').toBeVisible({ timeout: 5_000 })
    expect(taskRecord(playhouse, taskID).status).toBe('In Progress')
    const runningShell = (playhouse.cliWith(claudeEnvironment, 'conversation', 'history', taskID).activities as any[])
      .find(entry => entry.id === 'toolu_background_shell')
    expect(runningShell?.status, 'The launch confirmation must not resolve a background shell.').toBe('inProgress')

    writeFileSync(stage('running-release'), 'Finish the shell.\n')
    await waitForFile(stage('wake-ready'), 15_000, "The fixture should pause between the shell's notification and the woken turn.")
    // Settling when the background task list empties would end the turn here; give that regression time to show.
    expect(await staysFalse(async () => await stop.count() === 0, 2_000),
      "The turn must stay active until the woken turn that delivers the shell's notification reports.").toBe(true)
    expect(taskRecord(playhouse, taskID).status).toBe('In Progress')
    expect(await transcriptContains(page, 'SHELL HANDLED')).toBe(false)

    writeFileSync(stage('wake-release'), 'Start the woken turn.\n')
    await expect.poll(() => transcriptContains(page, 'SHELL HANDLED'), { timeout: 15_000, message: "The woken turn's answer should appear as the final answer." }).toBe(true)
    await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 15_000, message: 'The outcome Claude reports in its woken turn should move the task to Review.' }).toBe('Review')
    const history = playhouse.cliWith(claudeEnvironment, 'conversation', 'history', taskID)
    const shell = (history.activities as any[]).find(entry => entry.id === 'toolu_background_shell')
    expect(shell, 'The background shell is a stored activity.').toBeTruthy()
    expect(shell.status).toBe('completed')
    expect(shell.backgroundTaskID).toBe('bgshell-fixture-1')
    expect(String(shell.detail ?? '')).toContain('completed (exit code 0)')
    expect(shell.backgroundTaskSummary ?? null, "A shell's status line is not an agent result.").toBeNull()
    const messages = (history.messages ?? []) as any[]
    expect(messages.some(message => message.phase === 'subagent_report')).toBe(false)
    expect(messages.filter(message => message.role === 'assistant').at(-1)?.text).toBe('SHELL HANDLED')

    await el(page, 'back-to-board-button').click()
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
    rmSync(stage('running-pause'))
    rmSync(stage('wake-pause'))
    writeFileSync(stage('second-result-pause'), "Pause between the first and the woken turn's results.\n")
    const earlyID = claudeTask(playhouse, 'Claude early background shell', fixture.primary)
    await openTask(page, 'Claude early background shell')
    await sendFromComposer(page, 'Launch a background shell that finishes early.')
    await waitForFile(stage('second-result-ready'), 15_000, "The fixture should pause between the first result and the woken turn's result.")
    // The turn's running state reaches the window on the runtime feed, separately from the
    // streamed answer, so the answer can show a moment before Stop does.
    await expect.poll(() => transcriptContains(page, 'SHELL STARTED'), { timeout: 10_000 }).toBe(true)
    await expect(stop, 'The turn must be active once its first answer streams in.').toBeVisible({ timeout: 5_000 })
    expect(await staysFalse(async () => await stop.count() === 0, 2_000),
      "The first turn's result must not end the turn while the woken turn that started before it is unfinished.").toBe(true)
    expect(taskRecord(playhouse, earlyID).status).toBe('In Progress')
    writeFileSync(stage('second-result-release'), "Send the woken turn's result.\n")
    const secondResultSentAt = Date.now()
    await expect.poll(() => taskStatus(playhouse, earlyID), {
      timeout: 20_000, message: "When the woken turn starts before Claude's first result, the turn must wait for both results."
    }).toBe('Review')
    expect((Date.now() - secondResultSentAt) / 1000, "The woken turn's result should settle the turn without waiting for the wake backstop.").toBeLessThan(10)
    expect(await transcriptContains(page, 'SHELL HANDLED')).toBe(true)
    const earlyMessages = (playhouse.cliWith(claudeEnvironment, 'conversation', 'history', earlyID).messages ?? []) as any[]
    expect(earlyMessages.filter(message => message.role === 'assistant').at(-1)?.text).toBe('SHELL HANDLED')
    expect(playhouse.claudeTurns(executable).some(turn => String(turn.userText ?? '').includes('previous request finished without reporting')),
      'An outcome reported in the woken turn must not trigger private outcome reminders.').toBe(false)
  } finally {
    for (const name of ['running-release', 'wake-release', 'second-result-release']) writeFileSync(stage(name), 'Release.\n')
  }
})

// case-contract: test_claude_stopping_outcome_decides_over_background_work | A Claude turn that reports completed and then leaves a background shell running, a dev server, settles in Review as soon as Claude's result arrives, without waiting for a notification that never comes and without a recovery prompt. A completed outcome reported while a background agent is still running does not settle the turn: the task stays In Progress while the agent runs, and when the woken parent turn then does more work and ends without a new report, the earlier outcome is treated as stale, so the task does not reach Review; Playhouse sends exactly one recovery prompt and the outcome reported in it places the task in Waiting Response. When Claude Code starts the woken turn for a finished background shell and then stays silent, with no outcome reported and no queued follow-up, Playhouse's backstop ends the wait and the same single recovery prompt decides the task's column instead of leaving it In Progress. The UI shows each task in the matching column and the recovery prompt in the transcript.
test('test_claude_stopping_outcome_decides_over_background_work', async ({ playhouse }) => {
  const CASE = 'test_claude_stopping_outcome_decides_over_background_work'
  test.setTimeout(300_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.claudeFixture('claude-fixture-stopping-outcome')
  const pause = executable + '.early-report-pause', ready = executable + '.early-report-ready', release = executable + '.early-report-release'
  const woken = executable + '.consumed-wake-woken', serverResult = executable + '.dev-server-result-sent'
  writeFileSync(pause, '')
  // The window forwards these PLAYHOUSE_E2E_ overrides to the daemon, as the native launch environment does.
  Object.assign(playhouse.env, {
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable, PLAYHOUSE_E2E_CLAUDE_WAKE_GRACE_SECONDS: '2', PLAYHOUSE_E2E_CLAUDE_WOKEN_SILENCE_GRACE_SECONDS: '3'
  })
  const status = (taskID: string) => taskStatus(playhouse, taskID)
  const nudges = () => playhouse.claudePrompts(executable).filter(text => text.toLowerCase().includes('playhouse internal outcome nudge:'))
  const serverID = claudeTask(playhouse, 'Claude dev server', fixture.primary)
  const earlyID = claudeTask(playhouse, 'Claude early report', fixture.primary)
  const silentID = claudeTask(playhouse, 'Claude silent wake', fixture.primary)
  const { page } = await launch(playhouse, fixture.parent)
  const stop = el(page, 'pause-response-button')
  /** send: the fixture can answer before the composer clears the sent draft, so wait for it to clear. */
  const send = async (text: string) => {
    await sendFromComposer(page, text)
    await expect.poll(() => composerValue(page), { timeout: 5_000, message: "Sending clears the composer's draft." }).toBe('')
  }
  try {
    // A reported outcome settles the turn even with a shell left running.
    await openTask(page, 'Claude dev server')
    await send('Please leave-dev-server-running.')
    await waitForFile(serverResult, 20_000, 'The fixture should report its outcome and result with the dev server still running.')
    await expect(stop, 'A reported stopping outcome ends the turn without waiting for the dev server.').toHaveCount(0, { timeout: 20_000 })
    await expect.poll(() => status(serverID), { timeout: 20_000, message: 'A reported outcome settles the task even with a shell left running.' }).toBe('Review')
    expect(await transcriptContains(page, 'DEV SERVER RUNNING')).toBe(true)
    expect(nudges(), 'A reported stopping outcome needs no recovery prompt.').toHaveLength(0)
    await attachScreenshot(page, CASE, 'Completed outcome ends the turn with the dev server still running')
    await el(page, 'back-to-board-button').click()
    await expectTaskIn(page, 'Claude dev server', 'Review')

    // An outcome reported while a background agent runs does not settle the turn.
    await openTask(page, 'Claude early report')
    await send('Please report-early-then-continue.')
    await waitForFile(ready, 20_000, 'The fixture should pause after its early outcome and result.')
    await expect.poll(() => transcriptContains(page, 'REPORTED EARLY'), { timeout: 10_000 }).toBe(true)
    await expect(stop, 'A running background agent keeps the turn open even after an outcome report.').toBeVisible({ timeout: 5_000 })
    expect(status(earlyID), 'The early outcome must not move the task while the agent runs.').toBe('In Progress')
    await attachScreenshot(page, CASE, 'Turn stays active while the background agent runs after an early outcome')
    writeFileSync(release, 'Finish the background agent.\n')
    await expect.poll(() => transcriptContains(page, 'MORE WORK FOUND'), { timeout: 30_000, message: "The woken parent turn's further work belongs in the conversation." }).toBe(true)
    await expect.poll(() => status(earlyID), { timeout: 60_000, message: "The stale completed report must not reach Review; the recovery prompt's outcome decides." }).toBe('Waiting Response')
    expect(nudges(), 'The woken turn that ended unreported earns exactly one recovery prompt.').toHaveLength(1)
    expect(nudges()[0]).toContain('This is the only recovery prompt')
    await expectAutomaticMessageBubble(page, playhouse, earlyID, recoveryMarker)
    await attachScreenshot(page, CASE, 'Recovery prompt after the woken turn ended without a new outcome')
    await el(page, 'back-to-board-button').click()
    await expectTaskIn(page, 'Claude early report', 'Waiting Response')

    // A silently consumed wake ends in the single recovery prompt, not In Progress forever.
    await openTask(page, 'Claude silent wake')
    await send('Park a shell and then consumed wake notification.')
    await waitForFile(woken, 20_000, 'The fixture should start the woken turn and then stay silent.')
    await expect.poll(() => status(silentID), { timeout: 90_000, message: "A lost wake ends in the column the recovery prompt's outcome names, not In Progress forever." }).toBe('Waiting Response')
    expect(nudges(), 'The lost wake earns exactly one recovery prompt of its own.').toHaveLength(2)
    await expect(stop).toHaveCount(0, { timeout: 20_000 })
    await el(page, 'back-to-board-button').click()
    await expectTaskIn(page, 'Claude silent wake', 'Waiting Response')
    await expectTaskIn(page, 'Claude dev server', 'Review')
    await attachScreenshot(page, CASE, 'Board after the Claude stopping outcomes settle')
  } finally {
    writeFileSync(release, 'Release the early-report fixture pause.\n')
    rmSync(pause, { force: true })
  }
})

// MARK: Nudged turns

// case-contract: test_claude_nudged_turn_work_stays_in_conversation | A Claude turn answers while a background review runs, the review's notification arrives right after that answer, and the woken turn adds nothing and reports no outcome; the review's report and the answer both stay in history, the answer once and as the final answer. Playhouse's private status nudge then starts a turn that keeps working, and a message the user steers into it is kept too: its commentary, its shell call, the background suite it launches, that suite's report delivered in a notification-driven woken turn, the screenshot it presents, and its final answer are streamed and recorded in order, and the completed outcome it reports moves the task to Review. Fresh history, a paged history read, and a later ordinary turn all keep that work, with the final report as the latest message before the later turn, while the nudge prompt Playhouse sent is shown once as its own message and no placeholder replaces it.
test('test_claude_nudged_turn_work_stays_in_conversation', async ({ playhouse }) => {
  const CASE = 'test_claude_nudged_turn_work_stays_in_conversation'
  test.setTimeout(300_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.claudeFixture('claude-fixture-nudged-work')
  const claudeEnvironment = { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable }
  const staleAnswer = 'The task review is approved. Only the UI review is still pending.'
  const finalReport = 'All checks passed and the screenshot is attached. The work is complete.'
  const nudgedCommentary = ['Every review is approved. Running the final check.', 'Starting the final suite in the background.']
  const steerReady = executable + '.nudged-steer-ready'
  writeFileSync(executable + '.nudged-steer-pause', 'Hold the nudged turn for a steer.\n')
  const taskID = claudeTask(playhouse, 'Claude nudged work', fixture.primary)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const { page } = await launch(playhouse, fixture.parent)
  await openTask(page, 'Claude nudged work')
  await sendFromComposer(page, 'Wait for the pending UI review.')
  await waitForFile(steerReady, 40_000, 'The private nudge turn should start and wait for a steer.')
  const steerResult = playhouse.cliWith(claudeEnvironment, 'conversation', 'steer', taskID, '--message', 'Also double check the docs.')
  expect(steerResult.accepted, 'A user can steer the running nudge turn.').toBe(true)

  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 40_000, message: 'The completed outcome reported inside the nudged turn should move the task to Review.' }).toBe('Review')
  await expect.poll(() => transcriptContains(page, finalReport), { timeout: 15_000, message: "The nudged turn's final report should appear in the visible transcript." }).toBe(true)
  // The nudged turn's answer, with its screenshot, is taller than the viewport; read the earlier rows by scrolling up.
  const scrollUpUntilShown = async (text: string) => {
    // The transcript reloads when the turn ends; the earlier rows are briefly absent while it re-renders.
    if (await until(() => transcriptContains(page, text), 5_000)) return true
    for (let step = 0; step < 20; step++) {
      await wheel(page, -300)
      if (await until(() => transcriptContains(page, text), 1_000)) return true
    }
    return false
  }
  expect(await scrollUpUntilShown(staleAnswer), "The earlier turn's answer should stay in the transcript.").toBe(true)
  const history = playhouse.cliWith(claudeEnvironment, 'conversation', 'history', taskID)
  const messages = history.messages as any[]
  const assistant: string[][] = messages.filter(message => message.role === 'assistant').map(message => [message.phase ?? '', message.text ?? ''])
  const reviewReport = JSON.stringify(['subagent_report', 'UI review approved.'])
  expect(assistant.map(entry => JSON.stringify(entry)), 'The review report that arrived right after the answer should be kept.').toContain(reviewReport)
  expect(messages.some(message => message.role === 'user' && message.text === 'Also double check the docs.'),
    'The steered message that joined the nudge turn should stay in the conversation.').toBe(true)
  expect(assistant.filter(entry => JSON.stringify(entry) !== reviewReport).slice(-7), "The nudged turn's work should be recorded in order after the stale answer.").toEqual([
    ['final_answer', staleAnswer],
    ['commentary', nudgedCommentary[0]],
    ['commentary', 'STEERED NUDGE: Also double check the docs.'],
    ['commentary', nudgedCommentary[1]],
    ['subagent_report', 'Final suite passed: all cases green.'],
    ['agent_image', 'Nudged turn screenshot'],
    ['final_answer', finalReport]
  ])
  expect(assistant.filter(entry => entry[1] === staleAnswer), 'The answer recorded before the review\'s report is kept once, as the final answer.')
    .toEqual([['final_answer', staleAnswer]])
  expect(messages.at(-1)?.text, 'The final report is the latest message.').toBe(finalReport)
  const imageID = messages.find(message => message.phase === 'agent_image')?.id
  expect(imageID, 'The nudged turn presented a screenshot.').toBeTruthy()
  expect(await scrollTranscriptUntilExists(page, el(page, `chat-image-${imageID}-0`)), 'The screenshot the nudged turn presented should render.').toBe(true)
  const publishedImage = el(page, `chat-image-${imageID}-0`).locator('img')
  await expect.poll(() => publishedImage.evaluate(image => (image as HTMLImageElement).naturalWidth)).toBeGreaterThan(0)
  expect(await revealInConversation(page, publishedImage)).toBe(true)
  // The fixture deliberately publishes one transparent pixel. Its preview still has
  // the native fitted size and can be opened from its full hit target.
  await expect(publishedImage).toHaveCSS('width', '420px')
  await publishedImage.hover()
  await attachScreenshot(page, CASE, 'Published screenshot in the nudged turn')
  const timeline = ((history.timelineActivities ?? []) as any[]).filter(entry => entry.id === 'toolu_nudged_check')
  expect(timeline[0]?.input, "The nudged turn's shell call should be a timeline row.").toBe('echo NUDGED CHECK PASSED')
  expect(await scrollUpUntilShown(recoveryMarker), 'The nudge Playhouse sent is shown in the transcript.').toBe(true)
  await expectAutomaticMessageBubble(page, playhouse, taskID, recoveryMarker)
  expect(await transcriptContains(page, 'Playhouse private outcome'), 'No placeholder replaces the nudge.').toBe(false)
  await attachScreenshot(page, CASE, 'Claude nudged turn work follows the stale answer')
  expect(await expandLatestWorkedFor(page), "The nudged turn's work should collapse into an expandable Worked for summary.").toBe(true)
  await expect(el(page, 'codex-activity-row-toolu_nudged_check'), "The nudged turn's shell call should be listed in its Worked for details.").toBeAttached({ timeout: 10_000 })
  for (const text of nudgedCommentary) {
    await expect.poll(() => transcriptContains(page, text), { timeout: 10_000, message: `Worked for should list the nudged turn's commentary: ${text}` }).toBe(true)
  }
  expect(await scrollTranscriptUntilExists(page, el(page, 'agent-report-row-toolu_nudged_suite')),
    "The background suite's report from the woken turn should render as its agent row.").toBe(true)
  await attachScreenshot(page, CASE, 'Claude nudged turn Worked for shows its call and agent report')
  const pageRead = playhouse.cliWith(claudeEnvironment, 'conversation', 'history', taskID, '--limit', '3')
  expect((pageRead.messages as any[] ?? []).map(message => message.text ?? ''), "A paged read should end on the nudged turn's work.")
    .toEqual(['Final suite passed: all cases green.', 'Nudged turn screenshot', finalReport])

  await el(page, 'back-to-board-button').click()
  await expectTaskIn(page, 'Claude nudged work', 'Review')
  await attachScreenshot(page, CASE, 'Claude nudged task in Review')
  await openTask(page, 'Claude nudged work')
  await expect.poll(() => transcriptContains(page, finalReport), { timeout: 15_000, message: "Reopening keeps the nudged turn's final report." }).toBe(true)
  await expect(el(page, `chat-image-${imageID}-0`), "Reopening keeps the nudged turn's screenshot.").toBeAttached({ timeout: 10_000 })
  // The window reopens at the question that started the turn the steer joined; the nudged turn's
  // work sits further down, after the nudge and above the steer.
  expect(await scrollTranscriptUntilExists(page, el(page, 'codex-activity-disclosure')), "Reopening shows the nudged turn's work below the nudge.").toBe(true)
  expect(await expandLatestWorkedFor(page), "Reopening keeps the nudged turn's Worked for summary.").toBe(true)
  await expect.poll(() => transcriptContains(page, nudgedCommentary[0]), { timeout: 10_000, message: "Reopening keeps the nudged turn's commentary." }).toBe(true)

  await sendLaterTurnAndAssertNudgedCallInline(page, playhouse, taskID, 'toolu_nudged_check', [finalReport, ...nudgedCommentary])
  expect(await scrollTranscriptUntilExists(page, el(page, `chat-image-${imageID}-0`)), "A later turn keeps the nudged turn's screenshot.").toBe(true)
  await attachScreenshot(page, CASE, 'Claude nudged turn work after a later turn')
})

// case-contract: test_codex_nudged_turn_work_stays_in_conversation | A Codex turn that reports no outcome receives Playhouse's private status nudge, and the nudged turn keeps working, with a message the user steers into it kept too: its commentary, its shell command, and its final answer are streamed and appear in fresh history after the earlier answer, with the shell command as a timeline tool row, and the completed outcome it reports moves the task to Review. Fresh history shows the nudge prompt Playhouse sent exactly once as its own message, with no placeholder replacing it; after a later ordinary turn the earlier nudge stays shown, the later turn's own nudge appears after its message, and no placeholder replaces either. The steered message is recorded inside the nudge turn it joined rather than as a turn of its own, and the transcript shows the turn's work above it and the final answer below it. Commentary sent in the same stdout write as the steer acknowledgement streams after the steered message, renders below it while the turn still runs, and stays after it in fresh history.
test('test_codex_nudged_turn_work_stays_in_conversation', async ({ playhouse }) => {
  const CASE = 'test_codex_nudged_turn_work_stays_in_conversation'
  test.setTimeout(300_000)
  const fixture = repositoryFixture(playhouse)
  const executable = playhouse.codexFixture('nudged-work-success')
  const codexEnvironment = { PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }
  const steerReady = executable + '.nudged-steer-ready'
  writeFileSync(executable + '.nudged-steer-pause', 'Hold the nudged turn for a steer.\n')
  writeFileSync(executable + '.nudged-final-pause', "Hold the nudged turn's final answer.\n")
  const steer = 'Also double check the docs.'
  const commentary = 'Codex is finishing the remaining check after the nudge.'
  const finalReport = 'Codex finished the remaining check after the nudge. Everything is done.'
  const nudgePrefix = 'Playhouse internal outcome nudge:'
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const { page } = await launch(playhouse, fixture.parent)
  try {
    const nudgedTaskID = playhouse.createTaskFixture('Codex nudged work', { roots: [fixture.primary] })
    await openTask(page, 'Codex nudged work')
    await sendFromComposer(page, 'Start the work.')
    await waitForFile(steerReady, 40_000, 'The private nudge turn should start and wait for a steer.')
    const steerResult = playhouse.cliWith(codexEnvironment, 'conversation', 'steer', nudgedTaskID, '--message', steer)
    expect(steerResult.accepted, 'A user can steer the running nudge turn.').toBe(true)
    await waitForFile(executable + '.nudged-final-ready', 40_000, 'The steered nudge turn keeps working before its final answer.')
    // The steer came from outside this window, which follows the running turn's stream: what the
    // turn streams after the steer renders below it while the turn still runs. The nudge turn's
    // running state arrives on the runtime feed, separately from its stream, so wait for Stop.
    await expect(el(page, 'pause-response-button'), 'The steered nudge turn is still running.').toBeVisible({ timeout: 5_000 })
    await assertWorkStaysAboveSteer(page, steer, 'while the steered nudge turn runs')
    const liveCommentary = transcriptMessage(page, commentary)
    await expect(liveCommentary, 'The work streamed after the steer shows while the turn runs.').toBeAttached({ timeout: 10_000 })
    const [steered, streamed] = await rowEdges(page, [transcriptMessage(page, steer), liveCommentary], 'while the steered nudge turn streams')
    expect(steered.bottom, 'Commentary sent with the acknowledgement renders below the steer while the turn runs.').toBeLessThanOrEqual(streamed.top)
    // The earlier turn's answer already settled as a final answer; the work item streamed after the
    // steer must not take its place above the steer, nor repeat it.
    const heldMessages = historyMessages(playhouse, nudgedTaskID, codexEnvironment)
    const earlierAnswer = String(heldMessages.find(message => message.role === 'assistant')?.text ?? '')
    expect(earlierAnswer, 'The earlier turn recorded an answer.').not.toBe('')
    await expect(transcriptMessage(page, earlierAnswer), 'The earlier answer stays shown while the steered turn runs.').toBeAttached({ timeout: 10_000 })
    const [answered, steeredBelow] = await rowEdges(page, [transcriptMessage(page, earlierAnswer), transcriptMessage(page, steer)], 'while the steered nudge turn runs')
    expect(answered.bottom, 'The earlier answer stays above the steer while the turn runs.').toBeLessThanOrEqual(steeredBelow.top)
    expect(await assistantBubbles(page, earlierAnswer).count(), 'The earlier answer is shown once while the steered turn runs.').toBe(1)
    await attachScreenshot(page, CASE, 'Codex nudged turn: commentary streams below the steer')
    writeFileSync(executable + '.nudged-final-release', 'Finish the nudged turn.\n')

    await expect.poll(() => taskStatus(playhouse, nudgedTaskID), { timeout: 40_000, message: 'The completed outcome reported inside the nudged turn should move the task to Review.' }).toBe('Review')
    await expect.poll(() => transcriptContains(page, finalReport), { timeout: 15_000, message: "The nudged turn's final answer should appear in the visible transcript." }).toBe(true)
    const history = playhouse.cliWith(codexEnvironment, 'conversation', 'history', nudgedTaskID)
    const messages = history.messages as any[]
    const assistant: string[][] = messages.filter(message => message.role === 'assistant').map(message => [message.phase ?? '', message.text ?? ''])
    expect(messages.some(message => message.role === 'user' && message.text === steer),
      'The steered message that joined the nudge turn should stay in the conversation.').toBe(true)
    const steerMessage = messages.find(message => message.role === 'user' && message.text === steer)
    const nudge = messages.find(message => message.role === 'user' && String(message.text ?? '').includes(nudgePrefix))
    const steerIndex = messages.findIndex(message => message.role === 'user' && message.text === steer)
    const commentaryIndex = messages.findIndex(message => message.role === 'assistant' && message.text === commentary)
    expect(commentaryIndex, 'The commentary is recorded.').toBeGreaterThanOrEqual(0)
    expect(steerIndex, 'The recorded commentary stays after the steer.').toBeLessThan(commentaryIndex)
    expect(steerMessage?.turnID).toBeTruthy()
    expect(steerMessage?.turnID, 'The steered message is recorded inside the nudge turn it joined, not as a turn of its own.').toBe(nudge?.turnID)
    await expect(transcriptMessage(page, steer)).toBeAttached({ timeout: 10_000 })
    await expect(el(page, 'codex-activity-disclosure').first()).toBeAttached({ timeout: 10_000 })
    // The final answer's arrival lays the transcript out again, so the rows are read together once the layout settles.
    const rows = await settledFrames([
      el(page, 'codex-activity-disclosure'),
      page.locator('[data-testid^="user-message-"]').and(page.getByRole('group', { name: steer, exact: true })),
      assistantBubbles(page, finalReport)
    ])
    expect(rows, 'The disclosure, the steer and the final answer settle in the transcript.').toBeTruthy()
    expect(maxY(rows![0]), "The turn's work stays above the message steered into it.").toBeLessThanOrEqual(rows![1].y)
    expect(maxY(rows![1]), 'The answer that followed the steer renders below it.').toBeLessThanOrEqual(rows![2].y)
    expect(assistant.length, 'The earlier answer should stay ahead of the nudged work.').toBeGreaterThan(2)
    expect(assistant.slice(1, 3), 'The nudged work should follow the earlier answer in order.').toEqual([['commentary', commentary], ['final_answer', finalReport]])
    expect(messages.at(-1)?.text, "The nudged turn's final answer is the latest message.").toBe(finalReport)
    const timeline = ((history.timelineActivities ?? []) as any[]).filter(entry => entry.id === 'item_nudged_check_1')
    expect(timeline[0]?.input, 'The nudged shell command should be a timeline row.').toBe('echo NUDGED CHECK PASSED')
    expect(messages.filter(message => message.role === 'user' && String(message.text ?? '').includes(nudgePrefix)),
      'Fresh history shows the nudge Playhouse sent exactly once.').toHaveLength(1)
    await expect.poll(() => transcriptContains(page, recoveryMarker), { timeout: 10_000, message: 'The nudge Playhouse sent is shown in the transcript.' }).toBe(true)
    await expectAutomaticMessageBubble(page, playhouse, nudgedTaskID, recoveryMarker)
    expect(await transcriptContains(page, 'Playhouse private outcome'), 'No placeholder replaces the nudge.').toBe(false)
    await attachScreenshot(page, CASE, 'Codex nudged turn work follows the earlier answer')
    expect(await expandLatestWorkedFor(page), "The nudged turn's work should collapse into an expandable Worked for summary.").toBe(true)
    await expect(el(page, 'codex-activity-row-item_nudged_check_1'), "The nudged turn's shell command should be listed in its Worked for details.").toBeAttached({ timeout: 10_000 })
    await expect.poll(() => transcriptContains(page, commentary), { timeout: 10_000, message: "Worked for should list the nudged turn's commentary." }).toBe(true)
    await attachScreenshot(page, CASE, 'Codex nudged turn Worked for shows its command')

    await el(page, 'back-to-board-button').click()
    await expectTaskIn(page, 'Codex nudged work', 'Review')
    await attachScreenshot(page, CASE, 'Codex nudged task in Review')
    await openTask(page, 'Codex nudged work')
    await expect.poll(() => transcriptContains(page, finalReport), { timeout: 15_000, message: "Reopening keeps the nudged turn's final answer." }).toBe(true)
    expect(await expandLatestWorkedFor(page), "Reopening keeps the nudged turn's Worked for summary.").toBe(true)
    await expect.poll(() => transcriptContains(page, commentary), { timeout: 10_000, message: "Reopening keeps the nudged turn's commentary." }).toBe(true)

    await sendLaterTurnAndAssertNudgedCallInline(page, playhouse, nudgedTaskID, 'item_nudged_check_1', [finalReport, commentary])
    expect(taskRecord(playhouse, nudgedTaskID).status, "The later turn's own nudge keeps working and reports completed instead of blocking the task.").toBe('Review')
    const laterMessages = historyMessages(playhouse, nudgedTaskID, codexEnvironment)
    const laterStart = laterMessages.map(message => message.role === 'user' && message.text === "Thanks, that's all.").lastIndexOf(true)
    expect(laterStart, 'The later message is in history.').toBeGreaterThanOrEqual(0)
    expect(laterMessages.slice(laterStart + 1).some(message => message.role === 'user' && String(message.text ?? '').includes(nudgePrefix)),
      "The later turn's own nudge is shown after its message.").toBe(true)
    await attachScreenshot(page, CASE, 'Codex nudged turn work after a later turn')
  } finally {
    writeFileSync(executable + '.nudged-final-release', 'Finish the nudged turn.\n')
  }
})

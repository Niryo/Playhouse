import type { ElectronApplication, Page } from '@playwright/test'
import { readFileSync, rmSync, writeFileSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { holdLock, taskOperationLock, type HeldLock } from './support/locks'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { clickStop, openTask, returnToBoard, rowEdges, scrollView } from './support/transcript'
import { scrollTranscriptUntilExists } from './support/transcript-history'
import { fixtureHistory, noTurnIsRunning, transcriptContains, transcriptMessage, until, visibleText, waitForStableFrame } from './support/transcript-live'
import { createOpenCodeTask, historyTexts, jsonLines, openCodeServerTurns, openTaskFromAnywhere, useOpenCodeFixture, waitForOpenCodeTurn, waitForStatus } from './support/transcript-opencode'
import { exists, expandLatestWorkedFor, waitForFile } from './support/transcript-tools'
import { taskRecord } from './support/transcript-turns'

/**
 * Stop and steer around a turn's launch and while it runs (Electron 09): a Stop or a steer that
 * arrives while the provider is still starting the thread or session, a Stop for a message waiting
 * behind a turn that is still being stopped, steering a Claude turn parked on background work or
 * paused at a progress report, OpenCode's steer and Stop, and a Stop that leaves a parallel Claude
 * conversation running. Ports of PlayhouseUITests+Cases32 (launch cases), +Cases21 (parked and
 * reported steers), +Cases36 (OpenCode) and +Cases15 (parallel stop), with the same fixtures by
 * executable name and the same CLI/XPC checks.
 *
 * The composer is editable during a launch as natively: a send prepares only until the daemon's
 * `started` update, which comes before the provider's thread or session starts
 * (ConversationTurnExecution), so a steer or a follow-up can be typed while the provider is held.
 */

const cmd = process.platform === 'darwin' ? 'Meta' : 'Control'
/** The composer's steer shortcut: Cmd-Return on macOS, Ctrl-Return on Linux (ChatEditor.steerModifier). */
const steerKey = `${cmd}+Enter`

const composer = (page: Page) => page.getByTestId('message-composer')

/** Types into the composer after focusing it (composer.click(); composer.typeText). */
async function typeInComposer(page: Page, text: string) {
  // The editor takes typing once the daemon reports the turn started (isPreparingSubmittedMessage);
  // a fixture's launch marker can appear just before that update reaches the window.
  await expect(composer(page), 'The composer should take typing.').toHaveAttribute('contenteditable', 'true', { timeout: 10_000 })
  await composer(page).click()
  await page.keyboard.type(text)
}

/**
 * composer.value: the editor's whole text, which CodeMirror exposes as its accessibility value
 * (its DOM text drops the line breaks between lines).
 */
async function composerValue(page: Page): Promise<string> {
  return (await composer(page).getAttribute('data-accessibility-value')) ?? ''
}

/** sendFromComposer: types the message, then presses an enabled Send. */
async function sendFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await typeInComposer(page, text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await send.click()
}

/** steerFromComposer: Command-Return steers the running turn with the composer's text. */
async function steerFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await typeInComposer(page, text)
  await page.keyboard.press(steerKey)
}

/** app.groups.matching(identifier BEGINSWITH "user-message-"). */
const userMessageGroups = (page: Page) => page.locator('[role="group"][data-testid^="user-message-"]')

/** The user bubbles labelled exactly `text` (identifier BEGINSWITH user-message- AND label == text). */
const userBubbles = (page: Page, text: string) =>
  page.locator('[data-testid^="user-message-"]').and(page.getByRole('group', { name: text, exact: true }))

/** assistantBubbles(labeled:): answers whose label is exactly `text`. */
const assistantBubbles = (page: Page, text: string) =>
  page.locator(`[data-testid^="assistant-message-"][aria-label=${JSON.stringify(text)}]`)

/** queue-list rows, or undefined when the read fails (the native `?? 1` keeps a failed read from passing). */
function queueRows(playhouse: Playhouse, taskID: string): Record<string, any>[] | undefined {
  try { return playhouse.cli<Record<string, any>[]>('conversation', 'queue-list', taskID) ?? undefined } catch { return undefined }
}
const queueCount = (playhouse: Playhouse, taskID: string) => queueRows(playhouse, taskID)?.length ?? -1

/** The daemon's active provider threads (`conversation runtime` activeThreadIDs), undefined when unread. */
function activeThreadIDs(playhouse: Playhouse): string[] | undefined {
  try { return playhouse.cli('conversation', 'runtime')?.activeThreadIDs } catch { return undefined }
}

const sameID = (a: unknown, b: string) => typeof a === 'string' && a.toLowerCase() === b.toLowerCase()

async function openApp(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  return { app, page }
}

// MARK: Launch fixtures (prepareLaunchFixture, clearLaunchMarkers, createLaunchTask)

const launchMarkers = ['thread-start-pause', 'thread-start-ready', 'thread-start-release', 'turn-start-pause', 'turn-start-ready', 'turn-start-release', 'turn-response-pause', 'turn-response-ready',
  'launch-pause', 'launch-ready', 'launch-release', 'interrupt-ready', 'interrupt-received', 'interrupt-release',
  'steer-ready', 'steer-answer-pause', 'steer-answer-ready', 'steer-answer-release', 'resolve-ready', 'resolve-continue', 'reject-next-steer', 'steers-received', 'held-turns',
  'serial-first-turn', 'serial-second-turn-started']

/** Removes the hold markers a launch case leaves beside a fixture when it fails midway. */
function clearLaunchMarkers(executable: string) {
  for (const suffix of launchMarkers) rmSync(`${executable}.${suffix}`, { force: true })
}

/**
 * prepareLaunchFixture: the provider's fixture by its executable name (codex-fixture-<behavior>
 * or a Claude fixture's name), with no leftover markers, as the provider of the window and CLI.
 */
function prepareLaunchFixture(playhouse: Playhouse, provider: 'codex' | 'claude', name: string): string {
  const executable = provider === 'codex' ? playhouse.codexFixture(name.replace(/^codex-fixture-/, '')) : playhouse.claudeFixture(name)
  clearLaunchMarkers(executable)
  rmSync(`${executable}.history`, { force: true })
  if (provider === 'codex') playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  else playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  return executable
}

function createLaunchTask(playhouse: Playhouse, title: string, provider: string): string {
  return playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', provider).id
}

const writeLaunchMarker = (executable: string, suffix: string) => writeFileSync(`${executable}.${suffix}`, `${suffix}\n`)
const launchMarkerExists = (executable: string, suffix: string) => exists(`${executable}.${suffix}`)

/** Polls queue-list until a row with `text` is there and returns its ID ('' when none came). */
async function queuedID(playhouse: Playhouse, taskID: string, text: string, message: string): Promise<string> {
  let id = ''
  await expect.poll(() => (id = queueRows(playhouse, taskID)?.find(row => row.text === text)?.id ?? '') !== '', { timeout: 5_000, message }).toBe(true)
  return id
}

// MARK: Codex stop during launch

const CODEX_STOP_LAUNCH = 'test_codex_stop_during_turn_launch_stops_before_agent_starts'

// case-contract: test_codex_stop_during_turn_launch_stops_before_agent_starts | A Stop that arrives while Codex is still starting the thread moves the task out of In Progress at once, before Codex answers. Nothing of the message is sent: the send ends with turn_stopped, no turn starts, the prompt returns to the draft with no failure reason, and the task returns to the status it had before the send. A steer sent for that message before the Stop is stopped with it: it ends with turn_stopped, is not queued and never runs as a turn of its own. A follow-up queued during that launch stays in the queue, marked as needing the user's action, and does not run. A Stop that arrives after turn/start was sent but before Codex acknowledged the turn also leaves In Progress at once, and Codex's turn/interrupt follows as soon as the turn has its ID, leaving the task in Waiting Response. Reading history before dispatch and during launch leaves the task free of a restart notice. A stale empty draft save does not erase the restored draft. The window can read history and Stop before dispatching a follow-up with a response comment; after the Stop catches the launch, the text and comment return to the composer. In the window double-clicking Send leaves one launch active. A later Stop replaces Stop at once while the provider is still held; the stopped steer's bubble leaves the transcript and its text returns to the composer with the stopped message, without an error. Before the prompt is recorded, bridge history reports it as unrecorded and opening the task during that hold shows exactly one pending bubble.
test('test_codex_stop_during_turn_launch_stops_before_agent_starts', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const CASE = CODEX_STOP_LAUNCH
  const title = 'Codex stop during launch'
  const prompt = 'Hold until stopped.'
  const steerText = 'Steer the message that is about to be stopped.'
  const followUpText = 'Run this follow-up after the stopped message.'
  const executable = prepareLaunchFixture(playhouse, 'codex', 'codex-fixture-hold-interrupt')
  const taskID = createLaunchTask(playhouse, title, 'codex')
  const priorStatus: string = taskRecord(playhouse, taskID).status
  expect(priorStatus, 'The task has a status before the send.').toBeTruthy()

  // Stopped while the thread is starting: nothing was sent yet.
  writeLaunchMarker(executable, 'thread-start-pause')
  const { page } = await openApp(playhouse)
  let barrier: HeldLock | undefined
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, prompt)
    const sentText = await composerValue(page)
    expect(sentText, 'The composer holds the typed prompt.').toBe(prompt)
    // The second click of the double-click lands on Stop within the 200 ms send guard.
    await page.getByTestId('send-message-button').dblclick()
    await waitForFile(`${executable}.thread-start-ready`, 15_000, 'Codex should be held while starting the thread.')
    const stop = page.getByTestId('pause-response-button')
    const send = page.getByTestId('send-message-button')
    const error = page.getByTestId('codex-chat-error')
    await expect(stop, 'Send should turn into Stop as soon as the message is sent.').toBeVisible({ timeout: 5_000 })
    await expect(stop, 'Double-clicking Send must leave the launch active.').toBeEnabled()
    expect(taskRecord(playhouse, taskID).status).toBe('In Progress')
    playhouse.cli('conversation', 'history', taskID)
    expect(taskRecord(playhouse, taskID).statusMessage == null, 'Reading history during the launch leaves no restart notice.').toBe(true)
    expect(await userMessageGroups(page).count(), 'The launching message shows exactly one bubble.').toBe(1)
    await typeInComposer(page, steerText)
    await page.keyboard.press(steerKey)
    await expect(transcriptMessage(page, steerText), 'The steer should join the transcript at once.').toBeAttached({ timeout: 2_000 })
    await typeInComposer(page, followUpText)
    await page.getByTestId('composer-queue-message-button').click()
    const followUpID = await queuedID(playhouse, taskID, followUpText, 'Queue should save a follow-up while Codex is still starting the conversation.')
    await expect(page.getByTestId(`queued-message-text-${followUpID}`)).toBeVisible({ timeout: 2_000 })
    await attachScreenshot(page, CASE, 'Codex launch: Stop is available while the thread starts')
    await attachElementScreenshot(stop, CASE, 'Codex launch: the Stop button while the thread starts')
    await clickStop(stop)
    await expect(stop, 'Stop should be replaced as soon as it is clicked, while Codex is still held.').toHaveCount(0, { timeout: 2_000 })
    expect(await send.count(), 'Stop gives way to Send.').toBe(1)
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 5_000, message: 'Stop should move the task out of In Progress while Codex is still starting.' })
      .not.toBe('In Progress')
    await attachScreenshot(page, CASE, 'Codex launch: stopped at once while the thread starts')
    rmSync(`${executable}.thread-start-pause`, { force: true })
    writeLaunchMarker(executable, 'thread-start-release')
    await expect.poll(async () => {
      const value = await composerValue(page)
      return value.includes(sentText) && value.includes(steerText)
    }, { timeout: 15_000, message: 'The stopped message and its stopped steer should return to the composer.' }).toBe(true)
    const returnedText = await composerValue(page)
    expect(returnedText, 'The composer exposes the returned text.').toBeTruthy()
    expect(returnedText.length, 'Each stopped text returns once.').toBe(sentText.length + steerText.length + 1)
    await expect(send, 'A message stopped before it was sent leaves nothing to continue.').toBeVisible({ timeout: 5_000 })
    const keptRows = queueRows(playhouse, taskID)
    expect(keptRows, 'The queue can be read after the stop.').toBeTruthy()
    expect(keptRows!.map(row => row.id), 'The stopped steer must not be queued; only the queued follow-up stays.').toEqual([followUpID])
    expect(keptRows![0]?.state, 'A follow-up queued for a stopped message waits for the user instead of running.').toBe('needsAction')
    await expect(page.getByTestId(`queued-message-needs-action-${followUpID}`), "The kept follow-up should show that it needs the user's action.").toBeVisible({ timeout: 5_000 })
    expect(await userMessageGroups(page).count(), 'A message stopped before it was sent should leave the transcript.').toBe(0)
    await attachScreenshot(page, CASE, 'Codex launch: the queued follow-up waits for the user after the stop')
    await page.getByTestId(`remove-queued-message-${followUpID}`).click()
    await expect.poll(() => queueCount(playhouse, taskID), { timeout: 5_000, message: 'The kept follow-up can be removed.' }).toBe(0)
    expect(await error.count(), "A user's stop is not an error.").toBe(0)
    expect(taskRecord(playhouse, taskID).status, 'A message stopped before it was sent leaves the task where it was.').toBe(priorStatus)
    await expect.poll(() => taskRecord(playhouse, taskID).savedPrompt, { timeout: 5_000, message: 'The returned text is saved as the draft.' }).toBe(returnedText)
    expect(taskRecord(playhouse, taskID).statusMessage == null, "A user's stop leaves no failure reason.").toBe(true)
    expect(launchMarkerExists(executable, 'interrupt-ready'), 'No Codex turn may start for a message stopped before it was sent.').toBe(false)
    await attachScreenshot(page, CASE, 'Codex launch: the stopped message is back in the composer')

    // Stopped after turn/start was sent, before Codex acknowledged the turn.
    writeLaunchMarker(executable, 'turn-start-pause')
    await send.click()
    await waitForFile(`${executable}.turn-start-ready`, 15_000, 'Codex should hold its turn/start answer.')
    await expect(stop).toBeVisible({ timeout: 5_000 })
    await expect(stop, 'Stop should work before Codex acknowledges the turn.').toBeEnabled()
    await clickStop(stop)
    await expect(send, 'Send should replace Stop at once, before Codex acknowledges the turn.').toBeVisible({ timeout: 2_000 })
    expect(await stop.count()).toBe(0)
    await attachScreenshot(page, CASE, 'Codex launch: Send before Codex acknowledged the turn')
    await attachElementScreenshot(send, CASE, 'Codex launch: the Send button before the turn is acknowledged')
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 5_000 }).toBe('Waiting Response')
    expect(launchMarkerExists(executable, 'interrupt-received'), 'Codex cannot be interrupted before the turn has an ID.').toBe(false)
    writeLaunchMarker(executable, 'turn-start-release')
    await waitForFile(`${executable}.interrupt-received`, 15_000, 'The interrupt should follow as soon as the turn has its ID.')
    expect(await stop.count(), 'The stopped turn starting late must not bring Stop back.').toBe(0)
    writeLaunchMarker(executable, 'interrupt-release')
    await expect.poll(() => activeThreadIDs(playhouse), { timeout: 15_000, message: 'The stopped turn should settle.' }).toEqual([])
    // The window hears the settled turn over its own runtime connection a moment later.
    await expect(send, 'The stopped turn stays resumable.').toHaveCount(1, { timeout: 5_000 })
    expect(taskRecord(playhouse, taskID).status).toBe('Waiting Response')
    expect(taskRecord(playhouse, taskID).statusMessage == null).toBe(true)

    // The interrupted turn already has a real user message to comment on. Force the follow-up
    // onto a new provider thread so Stop can catch it before it starts.
    const historyMessages: Record<string, any>[] | undefined = playhouse.cli('conversation', 'history', taskID)?.messages
    expect(historyMessages, 'History lists its messages.').toBeTruthy()
    const source = [...historyMessages!].reverse().find(message => message.role === 'user')
    expect(source, 'History holds the interrupted turn’s user message.').toBeTruthy()
    const sourceID: string = source!.id
    const sourceText: string = source!.text
    expect(sourceID).toBeTruthy()
    expect(sourceText).toBeTruthy()
    const comment = [{
      id: crypto.randomUUID().toUpperCase(), messageID: sourceID, blockID: 0,
      startOffset: 0, endBlockID: 0, endOffset: 4, text: sourceText.slice(0, 4),
      comment: 'Clarify this response.', pending: true
    }]
    playhouse.cli('task', 'comments', taskID, '--json', JSON.stringify(comment))
    playhouse.cli('conversation', 'context-mode', taskID, 'set', 'optimized')
    await returnToBoard(page)
    await openTask(page, title)
    const commentChip = page.getByTestId('pending-comment-count')
    await expect(commentChip, 'The composer shows the saved comment.').toBeVisible({ timeout: 10_000 })
    const followUp = 'Keep this stopped follow-up.'
    await typeInComposer(page, followUp)
    writeLaunchMarker(executable, 'thread-start-pause')
    for (const marker of ['thread-start-ready', 'thread-start-release']) rmSync(`${executable}.${marker}`, { force: true })
    // Hold the real task lock while the window attempts to save its predispatch draft.
    barrier = await holdLock(taskOperationLock(playhouse.dataDirectory, taskID))
    const diagnosticCount = playhouse.diagnostics().length
    await page.keyboard.press('Enter')
    await expect(stop).toBeVisible({ timeout: 2_000 })
    await expect(commentChip, 'The send takes the comment off the chip.').toHaveCount(0, { timeout: 2_000 })
    const historyRead = playhouse.startCLI({}, 'conversation', 'history', taskID)
    await expect.poll(() => playhouse.diagnostics().slice(diagnosticCount).some(row => row.event === 'bridge.request.started' &&
      row.command === 'conversation.history' && sameID(row['argument.taskID'], taskID)), { timeout: 3_000, message: 'History reaches the daemon during preflight.' }).toBe(true)
    expect(taskRecord(playhouse, taskID).status, 'The daemon has yet to receive the send.').toBe('Waiting Response')
    expect(taskRecord(playhouse, taskID).statusMessage == null).toBe(true)
    await page.waitForTimeout(250)
    await clickStop(stop)
    await expect.poll(() => playhouse.diagnostics().slice(diagnosticCount).some(row => row.event === 'conversation.interrupt.skipped' &&
      row.reason === 'no_active_turn' && sameID(row.taskID, taskID)), { timeout: 5_000, message: 'The first Stop reaches the daemon before dispatch.' }).toBe(true)
    await barrier.release()
    expect((await historyRead.finish()).response.ok).toBe(true)
    await expect.poll(async () => launchMarkerExists(executable, 'thread-start-ready') || await composerValue(page) === followUp, { timeout: 15_000 }).toBe(true)
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 5_000 }).toBe('Waiting Response')
    rmSync(`${executable}.thread-start-pause`, { force: true })
    writeLaunchMarker(executable, 'thread-start-release')
    await expect.poll(() => composerValue(page), { timeout: 15_000 }).toBe(followUp)
    await expect(commentChip, 'The stopped send returns the comment to the chip.').toBeVisible({ timeout: 5_000 })
    await expect.poll(() => taskRecord(playhouse, taskID).pendingCommentCount, { timeout: 5_000 }).toBe(1)
    expect(taskRecord(playhouse, taskID).statusMessage == null).toBe(true)
    expect(await error.count()).toBe(0)
    await attachScreenshot(page, CASE, 'Stopped before dispatch: follow-up draft and comment restored')

    clearLaunchMarkers(executable)
    const pendingTitle = 'Reopen before recording the prompt'
    const pendingTask = createLaunchTask(playhouse, pendingTitle, 'codex')
    writeLaunchMarker(executable, 'thread-start-pause')
    const pendingSend = playhouse.startCLI({}, 'conversation', 'send', pendingTask, '--message', prompt)
    await waitForFile(`${executable}.thread-start-ready`, 15_000, 'Codex should hold the CLI send while starting the thread.')
    await openTaskFromAnywhere(page, pendingTitle)
    await expect(scrollView(page)).not.toHaveAttribute('data-accessibility-value', 'Loading conversation history', { timeout: 15_000 })
    expect(await transcriptMessage(page, prompt).count(), 'The loaded conversation shows the pending prompt at once.').toBe(1)
    expect(await userMessageGroups(page).count()).toBe(1)
    await attachScreenshot(page, CASE, 'launch-pending-prompt-on-open')
    const pendingStop = playhouse.startCLI({}, 'conversation', 'stop', pendingTask)
    await expect.poll(() => taskRecord(playhouse, pendingTask).status, { timeout: 10_000 }).not.toBe('In Progress')
    writeLaunchMarker(executable, 'thread-start-release')
    expect((await pendingStop.finish()).response.ok).toBe(true)
    const sendResult = await pendingSend.finish()
    expect(sendResult.status).toBe(1)
    expect(sendResult.response.ok).toBe(false)
  } finally {
    await barrier?.release()
    for (const suffix of ['thread-start-release', 'turn-start-release', 'interrupt-release']) writeLaunchMarker(executable, suffix)
  }
})

// MARK: Claude stop during launch

// case-contract: test_claude_stop_during_turn_launch_interrupts_once_started | A Stop that arrives while Claude Code is still starting the session moves the task to Waiting Response at once, before the session answers. The control interrupt follows as soon as the turn has started, the send settles as stopped without a failure reason, and the task stays in Waiting Response. In the window Stop is enabled as soon as the message is sent, and clicking it replaces Stop with Send at once while the session is still starting.
test('test_claude_stop_during_turn_launch_interrupts_once_started', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const CASE = 'test_claude_stop_during_turn_launch_interrupts_once_started'
  const title = 'Claude stop during launch'
  const executable = prepareLaunchFixture(playhouse, 'claude', 'claude-fixture-ui')
  const taskID = createLaunchTask(playhouse, title, 'claude')
  writeLaunchMarker(executable, 'launch-pause')
  const { page } = await openApp(playhouse)
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold until stopped.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(`${executable}.launch-ready`, 15_000, 'Claude Code should be held while starting the session.')
    const stop = page.getByTestId('pause-response-button')
    const send = page.getByTestId('send-message-button')
    await expect(stop, 'Send should turn into Stop as soon as the message is sent.').toBeVisible({ timeout: 5_000 })
    await expect(stop, 'Stop should work while Claude Code is still starting the session.').toBeEnabled()
    await attachScreenshot(page, CASE, 'Claude launch: Stop is available while the session starts')
    await attachElementScreenshot(stop, CASE, 'Claude launch: the Stop button while the session starts')
    await clickStop(stop)
    await expect(send, 'Send should replace Stop at once, while the session is still starting.').toBeVisible({ timeout: 2_000 })
    await attachElementScreenshot(send, CASE, 'Claude launch: the Send button while the session starts')
    expect(await stop.count()).toBe(0)
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 5_000, message: 'Stop should move the task to Waiting Response while the session is still starting.' })
      .toBe('Waiting Response')
    expect(launchMarkerExists(executable, 'interrupt-received'), 'A session that has not started cannot be interrupted yet.').toBe(false)
    await attachScreenshot(page, CASE, 'Claude launch: stopped at once while the session starts')
    rmSync(`${executable}.launch-pause`, { force: true })
    writeLaunchMarker(executable, 'launch-release')
    await waitForFile(`${executable}.interrupt-received`, 15_000, 'The interrupt should follow as soon as the turn has started.')
    expect(await stop.count(), 'The stopped turn starting late must not bring Stop back.').toBe(0)
    writeLaunchMarker(executable, 'interrupt-release')
    await expect.poll(() => activeThreadIDs(playhouse), { timeout: 15_000, message: 'The stopped turn should settle.' }).toEqual([])
    // The window hears the settled turn over its own runtime connection a moment later.
    await expect(send, 'The stopped turn stays resumable.').toHaveCount(1, { timeout: 5_000 })
    expect(await page.getByTestId('codex-chat-error').count(), "A user's stop is not an error.").toBe(0)
    expect(taskRecord(playhouse, taskID).status).toBe('Waiting Response')
    expect(taskRecord(playhouse, taskID).statusMessage == null, "A user's stop leaves no failure reason.").toBe(true)
  } finally {
    for (const suffix of ['launch-release', 'interrupt-release']) writeLaunchMarker(executable, suffix)
  }
})

// MARK: Codex stop for a message waiting behind a stopping turn

// case-contract: test_codex_stop_reaches_message_waiting_behind_stopping_turn | A message sent while the task's earlier turn is still being stopped waits for that turn, and a Stop that arrives while it waits stops it too. That Stop answers at once without asking Codex to interrupt a second time; once the earlier turn is over the waiting send ends with turn_stopped, no second turn starts, and the task stays in Waiting Response with no failure reason. In the window Send replaces Stop at once, the stopped follow-up leaves the transcript without an error and returns as an editable draft. A direct CLI send leaves the existing draft unchanged and clears the pending prompt.
test('test_codex_stop_reaches_message_waiting_behind_stopping_turn', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const CASE = 'test_codex_stop_reaches_message_waiting_behind_stopping_turn'
  const title = 'Codex stop while a message waits'
  const followUpText = 'Explain the result.'
  const executable = prepareLaunchFixture(playhouse, 'codex', 'codex-fixture-hold-interrupt')
  const taskID = createLaunchTask(playhouse, title, 'codex')
  const events = (name: string) => playhouse.diagnostics().filter(event => event.event === name && sameID(event.taskID, taskID)).length
  const { page } = await openApp(playhouse)
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold until stopped.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(`${executable}.interrupt-ready`, 15_000, 'The first turn should be running.')
    const stop = page.getByTestId('pause-response-button')
    await expect(stop).toBeVisible({ timeout: 5_000 })
    await clickStop(stop)
    await waitForFile(`${executable}.interrupt-received`, 10_000, 'Codex should hold its answer to the first Stop.')
    const followUpSend = page.getByTestId('send-message-button')
    await expect(followUpSend).toBeVisible({ timeout: 2_000 })
    expect(await page.getByTestId('continue-response-button').count()).toBe(0)
    await typeInComposer(page, followUpText)
    await expect(followUpSend).toBeEnabled({ timeout: 5_000 })
    await expect(page.getByTestId('codex-activity-thinking')).toHaveCount(0)
    await expect(page.getByTestId('codex-working-duration')).toHaveCount(0)
    await expect(page.getByTestId('codex-activity-disclosure')).toContainText('Codex activity')
    const command = page.locator('[data-testid^="codex-activity-title-"]').filter({ hasText: 'Running git status --short' })
    await expect(command).toBeVisible()
    expect(await command.evaluate(element => element.scrollWidth <= element.clientWidth)).toBe(true)
    await attachScreenshot(page, CASE, 'Typed follow-up after Stop')
    await attachElementScreenshot(followUpSend, CASE, 'Send the typed follow-up')
    await expect(followUpSend, 'follow-up should work while Codex is still stopping the turn.').toBeEnabled()
    await followUpSend.click()
    await expect.poll(() => events('conversation.send.accepted'), { timeout: 10_000, message: 'The follow-up should be accepted while the first turn is still being stopped.' }).toBe(2)
    await expect(transcriptMessage(page, followUpText), 'The follow-up should show while it waits.').toBeAttached({ timeout: 5_000 })
    await expect(stop, 'A message that waits for its turn can be stopped.').toBeVisible({ timeout: 5_000 })
    await expect(stop).toBeEnabled()
    await attachScreenshot(page, CASE, 'Codex waiting message: Stop is available while the earlier turn is still stopping')
    await attachElementScreenshot(stop, CASE, 'Codex waiting message: the Stop button')
    await clickStop(stop)
    await expect(followUpSend, 'Send should replace Stop at once, while Codex still holds the first Stop.').toBeVisible({ timeout: 2_000 })
    expect(await stop.count()).toBe(0)
    expect(launchMarkerExists(executable, 'interrupt-release')).toBe(false)
    await attachScreenshot(page, CASE, 'Codex waiting message: stopped at once')
    await attachElementScreenshot(followUpSend, CASE, 'Codex waiting message: the Send button')
    writeLaunchMarker(executable, 'interrupt-release')
    await expect.poll(() => activeThreadIDs(playhouse), { timeout: 15_000, message: 'The stopped turn should settle.' }).toEqual([])
    await expect(transcriptMessage(page, followUpText), 'The stopped follow-up should leave the transcript.').toHaveCount(0, { timeout: 10_000 })
    await expect(followUpSend, 'Send stays available for the turn that was stopped first.').toBeVisible({ timeout: 5_000 })
    expect(await stop.count()).toBe(0)
    expect(await page.getByTestId('codex-chat-error').count(), "A user's stop is not an error.").toBe(0)
    await expect.poll(() => composerValue(page), { timeout: 10_000 }).toBe(followUpText)
    expect(taskRecord(playhouse, taskID).status).toBe('Waiting Response')
    expect(taskRecord(playhouse, taskID).statusMessage == null, "A user's stop leaves no failure reason.").toBe(true)
    await expect.poll(() => {
      const record = taskRecord(playhouse, taskID)
      return record.hasUnsentDraft === true && record.pendingSubmittedPrompt == null && record.savedPrompt === followUpText
    }, { timeout: 10_000, message: 'The stopped follow-up returns as a draft.' }).toBe(true)
    const heldTurns = readFileSync(`${executable}.held-turns`, 'utf8').split(/\r?\n/).filter(Boolean)
    expect(heldTurns.length, 'Codex should have received one turn only.').toBe(1)
    expect(launchMarkerExists(executable, 'interrupt-ready'), 'Codex must not be running a second turn.').toBe(false)
    await attachScreenshot(page, CASE, 'Codex waiting message: Send remains for the first stopped turn')
  } finally {
    writeLaunchMarker(executable, 'interrupt-release')
  }
})

// MARK: Codex steer during launch

/** assertSteersPrecede: each steer's bubble renders above the commentary's, in the order they were sent. */
async function assertSteersPrecede(page: Page, commentary: string, steers: string[], state: string) {
  const written = transcriptMessage(page, commentary)
  await expect(written, `The turn's commentary is shown ${state}.`).toBeAttached({ timeout: 10_000 })
  for (const steer of steers) {
    const bubble = transcriptMessage(page, steer)
    await expect(bubble, `The steer ${JSON.stringify(steer)} is shown ${state}.`).toBeAttached({ timeout: 10_000 })
    const [steered, commented] = await rowEdges(page, [bubble, written], state)
    expect(steered.bottom, `The steer ${JSON.stringify(steer)} renders above the commentary ${state}.`).toBeLessThanOrEqual(commented.top)
  }
  const sent = await rowEdges(page, steers.map(steer => transcriptMessage(page, steer)), state)
  for (let index = 1; index < sent.length; index++) {
    expect(sent[index - 1].bottom, `The steers keep the order they were sent in ${state}.`).toBeLessThanOrEqual(sent[index].top)
  }
}

// case-contract: test_codex_steer_during_turn_launch_reaches_started_turn | A steer sent while Codex is still starting the thread waits for the turn instead of missing it: once the turn has its ID the steer reaches that turn through turn/steer and is not queued for a turn of its own. A follow-up can be queued during the same launch, before Codex has named the conversation; steered, it reaches that turn the same way and leaves the queue. One left in the queue runs once as a turn of its own after that turn ends. In the window the steer's bubble joins the transcript and the composer clears at once, a follow-up submitted with the Queue button joins the queue at once without an error, and its row gives way to its bubble at once when steered, while Codex is still held and has not received either. When Codex sends the turn's first commentary ahead of its turn/start answer, and so takes both steers only after Playhouse recorded that commentary, both steers still stay above it: in recorded history, and in the window as the turn streams and after the task is reopened while the turn still runs.
test('test_codex_steer_during_turn_launch_reaches_started_turn', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const CASE = 'test_codex_steer_during_turn_launch_reaches_started_turn'
  const title = 'Codex steer during launch'
  const steerText = 'Steer the turn that is still starting.'
  const rowText = 'Steer this queued follow-up into the starting turn.'
  const laterText = 'Run this follow-up after the starting turn.'
  const executable = prepareLaunchFixture(playhouse, 'codex', 'codex-fixture-steer-queue-serial-success-wait')
  const taskID = createLaunchTask(playhouse, title, 'codex')
  writeLaunchMarker(executable, 'thread-start-pause')
  // Codex sends the turn's first item ahead of its turn/start answer, so it reaches Playhouse
  // before either steer can reach Codex.
  writeLaunchMarker(executable, 'commentary-before-turn-response')
  const commentary = 'Codex wrote this before Playhouse saw its turn start.'
  const { page } = await openApp(playhouse)
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Start a turn slowly.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(`${executable}.thread-start-ready`, 15_000, 'Codex should be held while starting the thread.')
    await typeInComposer(page, steerText)
    await page.keyboard.press('Enter')
    await expect(transcriptMessage(page, steerText), 'The steer should join the transcript at once, while Codex is still held.').toBeAttached({ timeout: 2_000 })
    expect(await composerValue(page), 'The composer should clear as soon as the steer is sent.').toBe('')
    expect(launchMarkerExists(executable, 'resolve-ready'), 'Codex has not started the turn, so it cannot have the steer yet.').toBe(false)
    await attachScreenshot(page, CASE, 'Codex launch: the steer shows before Codex has it')
    await attachElementScreenshot(transcriptMessage(page, steerText), CASE, "Codex launch: the steer's bubble")

    // A queued follow-up steered during the same launch.
    await typeInComposer(page, rowText)
    await page.getByTestId('composer-queue-message-button').click()
    const rowID = await queuedID(playhouse, taskID, rowText, 'Queue should save a follow-up while Codex is still starting the conversation.')
    await expect(page.getByTestId(`queued-message-text-${rowID}`), "The queued follow-up's row should show at once.").toBeVisible({ timeout: 2_000 })
    expect(await composerValue(page), 'The composer should clear as soon as the follow-up is queued.').toBe('')
    expect(await page.getByTestId('codex-chat-error').count(), 'Queueing during the launch is not an error.').toBe(0)
    expect(launchMarkerExists(executable, 'resolve-ready')).toBe(false)
    await attachScreenshot(page, CASE, 'Codex launch: a follow-up is queued while the thread starts')
    const rowSteer = page.getByTestId(`steer-queued-message-${rowID}`)
    await expect(rowSteer, 'The queued follow-up should offer Steer while Codex is still starting.').toBeVisible({ timeout: 5_000 })
    await rowSteer.click()
    await expect(transcriptMessage(page, rowText), "The steered follow-up's bubble should join the transcript at once.").toBeAttached({ timeout: 2_000 })
    await expect(page.getByTestId(`queued-message-text-${rowID}`), "The steered follow-up's row should give way to its bubble at once.").toHaveCount(0, { timeout: 2_000 })
    expect(launchMarkerExists(executable, 'resolve-ready'), 'Codex has not started the turn, so it cannot have the follow-up yet.').toBe(false)
    await attachScreenshot(page, CASE, 'Codex launch: the steered follow-up shows before Codex has it')

    // Codex starts the thread and writes its commentary, but its turn/start answer is held, so it
    // can take neither steer yet.
    writeLaunchMarker(executable, 'turn-response-pause')
    rmSync(`${executable}.thread-start-pause`, { force: true })
    writeLaunchMarker(executable, 'thread-start-release')
    await waitForFile(`${executable}.turn-response-ready`, 15_000, "Codex should be held before answering the turn's start.")
    await expect(transcriptMessage(page, commentary)).toBeAttached({ timeout: 10_000 })

    // A follow-up queued during the launch and left in the queue. Queueing it has the window read
    // the history, which has the prompt and the commentary but neither steer.
    await typeInComposer(page, laterText)
    await page.getByTestId('composer-queue-message-button').click()
    const laterID = await queuedID(playhouse, taskID, laterText, 'Queue should save a second follow-up while Codex is still starting the conversation.')
    await expect(page.getByTestId(`queued-message-text-${laterID}`)).toBeVisible({ timeout: 2_000 })
    await expect(page.locator('[data-testid^="user-message-"]').first(), 'The window read the recorded prompt.')
      .not.toHaveAttribute('data-testid', /^user-message-local-/, { timeout: 10_000 })
    expect(launchMarkerExists(executable, 'resolve-ready'), 'Codex can still take neither steer.').toBe(false)
    await assertSteersPrecede(page, commentary, [steerText, rowText], 'while Codex has yet to take them')
    rmSync(`${executable}.turn-response-pause`, { force: true })
    await waitForFile(`${executable}.resolve-ready`, 15_000, 'The steered turn should be active.')
    await expect.poll(() => { try { return readFileSync(`${executable}.steers-received`, 'utf8') } catch { return '' } },
      { timeout: 15_000, message: 'Codex should take both steers in the turn that was starting.' }).toBe('2')
    await expect.poll(() => queueRows(playhouse, taskID)?.map(row => row.id), { timeout: 10_000, message: 'Only the follow-up that was not steered stays queued.' }).toEqual([laterID])
    expect(await page.getByTestId(`queued-message-text-${laterID}`).count()).toBe(1)
    // Both steers were sent before the window saw anything of the turn, so what Codex wrote ahead
    // of its turn/start answer renders below them, though Codex took them after it: as streamed,
    // and as recorded once the task is reopened while the turn still runs.
    await assertSteersPrecede(page, commentary, [steerText, rowText], 'as the turn streams')
    await attachScreenshot(page, CASE, "Codex launch: the turn's first commentary renders below both steers")
    await returnToBoard(page)
    await openTask(page, title)
    await assertSteersPrecede(page, commentary, [steerText, rowText], 'after reopening the running task')
    await attachScreenshot(page, CASE, 'Codex launch: reopened, the recorded commentary stays below both steers')
    const running = playhouse.cli('conversation', 'history', taskID)
    expect(running, 'History reads while the turn still runs.').toBeTruthy()
    const runningTexts: string[] = (running?.messages ?? [])
      .map((message: any) => message.text).filter((text: unknown): text is string => typeof text === 'string')
    expect(runningTexts.filter(text => text === commentary).length, 'The commentary is recorded once.').toBe(1)
    const commentaryIndex = runningTexts.indexOf(commentary), steerIndex = runningTexts.indexOf(steerText), rowIndex = runningTexts.indexOf(rowText)
    expect(commentaryIndex >= 0 && steerIndex >= 0 && rowIndex >= 0, `History should hold both steers and the commentary: ${JSON.stringify(runningTexts)}`).toBe(true)
    expect(Math.max(steerIndex, rowIndex), `Both steers are recorded above the commentary: ${JSON.stringify(runningTexts)}`).toBeLessThan(commentaryIndex)
    writeLaunchMarker(executable, 'resolve-continue')
    await expect.poll(() => queueCount(playhouse, taskID), { timeout: 30_000, message: 'The follow-up left in the queue should be delivered after the steered turn.' }).toBe(0)
    await expect(transcriptMessage(page, laterText), 'The delivered follow-up should join the transcript.').toBeAttached({ timeout: 10_000 })
    await expect(page.getByTestId('pause-response-button'), 'Both turns should finish.').toHaveCount(0, { timeout: 30_000 })
    const protocolHistory = fixtureHistory(executable)
    expect(exists(`${executable}.history`), 'The fixture records its protocol history.').toBe(true)
    const steerRequests: any[] | undefined = protocolHistory.steerRequests
    expect(steerRequests, 'Codex should have received the steers through turn/steer.').toBeTruthy()
    expect(new Set(steerRequests!.map(request => request.input?.[0]?.text).filter(Boolean))).toEqual(new Set([steerText, rowText]))
    expect(steerRequests!.length).toBe(2)
    const turnPrompts: string[] = (protocolHistory.messages ?? []).map((turn: any) => turn.userMessage).filter((text: unknown): text is string => typeof text === 'string')
    expect(turnPrompts.includes(steerText), 'The steer must not have started a turn of its own.').toBe(false)
    expect(turnPrompts.includes(rowText), 'The steered follow-up must not have started a turn of its own.').toBe(false)
    expect(turnPrompts.filter(text => text === laterText).length, 'The follow-up left in the queue runs once as a turn of its own.').toBe(1)
    expect(turnPrompts.indexOf(laterText), 'It runs right after the turn that was starting.').toBe(1)
    expect(await page.getByTestId(`queued-message-text-${laterID}`).count()).toBe(0)
    for (const text of [steerText, rowText, laterText]) {
      // The transcript renders rows near the viewport only, so each is scrolled to first.
      expect(await scrollTranscriptUntilExists(page, userBubbles(page, text).first()), `The delivered message ${JSON.stringify(text)} is in the transcript.`).toBe(true)
      expect(await userBubbles(page, text).count(), 'The delivered steer should stay in the transcript exactly once.').toBe(1)
    }
    expect(await page.getByTestId(`queued-message-text-${rowID}`).count()).toBe(0)
    await attachScreenshot(page, CASE, 'Codex launch: both steers stayed in the finished turn')
  } finally {
    rmSync(`${executable}.turn-response-pause`, { force: true })
    for (const suffix of ['thread-start-release', 'resolve-continue']) writeLaunchMarker(executable, suffix)
  }
})

// MARK: Claude steer during launch

/**
 * assertWorkStaysAboveSteer: the work a turn did before a steer stays above the steer, even when
 * no reply came before it.
 */
async function assertWorkStaysAboveSteer(page: Page, steer: string, state: string) {
  const bubble = transcriptMessage(page, steer)
  const work = page.getByTestId('codex-activity-disclosure').first()
  await expect(bubble, `The steer and the turn's work are both shown ${state}.`).toBeAttached({ timeout: 10_000 })
  await expect(work, `The steer and the turn's work are both shown ${state}.`).toBeAttached({ timeout: 10_000 })
  // The transcript can scroll between two separate boundingBox calls.
  await expect.poll(async () => {
    const row = await bubble.elementHandle()
    try {
      return await work.evaluate((element, message) => {
        if (!message.isConnected || !message.getClientRects().length || !element.getClientRects().length) return NaN
        return element.getBoundingClientRect().bottom - message.getBoundingClientRect().top
      }, row)
    } finally { await row.dispose() }
  }, { message: `The turn's work stays above the steered message ${state}.` }).toBeLessThanOrEqual(0)
}

/** assertThinkingFollowsSteer: a running turn with no work to list yet shows only its Thinking row, which ends the transcript. */
async function assertThinkingFollowsSteer(page: Page, steer: string, state: string) {
  const bubble = transcriptMessage(page, steer), thinking = page.getByTestId('codex-activity-thinking')
  await expect(bubble, `The steer is shown ${state}.`).toBeAttached({ timeout: 10_000 })
  await expect(thinking, `The turn shows it is thinking ${state}.`).toBeAttached({ timeout: 10_000 })
  await expect(page.getByTestId('codex-activity-disclosure'), `The turn has no work to list ${state}.`).toHaveCount(0)
  const [steered, status] = await rowEdges(page, [bubble, thinking], state)
  expect(steered.bottom, `Thinking stays below the steered message ${state}.`).toBeLessThanOrEqual(status.top)
}

// case-contract: test_claude_steer_during_turn_launch_reaches_started_turn | A steer sent while Claude Code is still starting the session waits for the turn instead of missing it: once the turn has started the steer reaches it as a next-priority message, the turn answers it, and it is not queued for a turn of its own. The steer is recorded inside the turn it steered, before any reply in it. In the window the steer's bubble joins the transcript and the composer clears at once, while the session is still starting and has not received it, Thinking stays below the bubble while it waits and while Claude Code holds it unanswered, and the turn's work stays above it once its answer renders below.
test('test_claude_steer_during_turn_launch_reaches_started_turn', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const CASE = 'test_claude_steer_during_turn_launch_reaches_started_turn'
  const title = 'Claude steer during launch'
  const steerText = 'Steer the session that is still starting.'
  const executable = prepareLaunchFixture(playhouse, 'claude', 'claude-fixture-ui')
  const taskID = createLaunchTask(playhouse, title, 'claude')
  writeLaunchMarker(executable, 'launch-pause')
  const { page } = await openApp(playhouse)
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold for a steer.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(`${executable}.launch-ready`, 15_000, 'Claude Code should be held while starting the session.')
    await typeInComposer(page, steerText)
    await page.keyboard.press(steerKey)
    await expect(transcriptMessage(page, steerText), 'The steer should join the transcript at once, while the session is still starting.').toBeAttached({ timeout: 2_000 })
    expect(await composerValue(page), 'The composer should clear as soon as the steer is sent.').toBe('')
    expect(launchMarkerExists(executable, 'steer-ready'), 'The session has not started the turn, so it cannot have the steer yet.').toBe(false)
    await attachScreenshot(page, CASE, 'Claude launch: the steer shows before Claude Code has it')
    await attachElementScreenshot(transcriptMessage(page, steerText), CASE, "Claude launch: the steer's bubble")
    await assertThinkingFollowsSteer(page, steerText, 'while the steer waits for the session')
    // Claude Code takes the steer but holds its answer, so the steer is the turn's newest message.
    writeLaunchMarker(executable, 'steer-answer-pause')
    rmSync(`${executable}.launch-pause`, { force: true })
    writeLaunchMarker(executable, 'launch-release')
    await waitForFile(`${executable}.steer-answer-ready`, 20_000, 'Claude Code should take the steer before answering it.')
    await assertThinkingFollowsSteer(page, steerText, 'while Claude Code holds the steer unanswered')
    await attachScreenshot(page, CASE, "Claude launch: Thinking stays below the unanswered steer")
    writeLaunchMarker(executable, 'steer-answer-release')
    const answer = transcriptMessage(page, `STEERED: ${steerText}`)
    await expect(answer, 'Claude Code should answer the steer inside the launched turn.').toBeAttached({ timeout: 20_000 })
    await expect(page.getByTestId('pause-response-button'), 'The steered turn should finish.').toHaveCount(0, { timeout: 20_000 })
    // The outcome nudge that follows the turn scrolls the transcript; the order is read once that
    // private turn has settled the task, so both frames come from the same layout.
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 15_000, message: 'The outcome nudge after the steered turn settles the task.' }).not.toBe('In Progress')
    expect(await waitForStableFrame(transcriptMessage(page, steerText)), 'The transcript stops moving once the nudge turn is shown.').toBe(true)
    await assertWorkStaysAboveSteer(page, steerText, 'after the turn ends')
    const [steered, answered] = await rowEdges(page, [transcriptMessage(page, steerText), answer], 'after the steered turn ends')
    expect(steered.bottom, "The steer's answer renders below it.").toBeLessThanOrEqual(answered.top)
    expect(queueCount(playhouse, taskID), 'The steer should not be queued for a turn of its own.').toBe(0)
    expect(await userBubbles(page, steerText).count(), 'The delivered steer should stay in the transcript exactly once.').toBe(1)
    await attachScreenshot(page, CASE, 'Claude launch: the steer was answered in the launched turn')
  } finally {
    for (const suffix of ['launch-release', 'steer-answer-release']) writeLaunchMarker(executable, suffix)
  }
})

// MARK: Claude steers a turn parked on background work, or paused at a progress report

/**
 * assertSteerFollowsEarlierWork: a steered message reads in order: the turn's work and the answer
 * before it sit above its bubble, and what the turn did after it sits below.
 */
async function assertSteerFollowsEarlierWork(page: Page, steer: string, earlierAnswer: string | undefined, laterAnswer: string, state: string) {
  const bubble = transcriptMessage(page, steer)
  const later = transcriptMessage(page, laterAnswer)
  const work = page.getByTestId('codex-activity-disclosure').first()
  for (const shown of [bubble, later, work]) {
    await expect(shown, `The steer, the answer after it, and the turn's work are all shown ${state}.`).toBeAttached({ timeout: 10_000 })
  }
  const earlier = earlierAnswer ? transcriptMessage(page, earlierAnswer) : undefined
  if (earlier) await expect(earlier, `The answer given before the steer is shown ${state}.`).toBeAttached({ timeout: 10_000 })
  const [activity, message, reply, prior] = await rowEdges(page, [work, bubble, later, ...(earlier ? [earlier] : [])], state)
  expect(activity.bottom, `The work the turn did before the steer stays above the steered message ${state}.`).toBeLessThanOrEqual(message.top)
  if (earlierAnswer) {
    expect(prior.bottom, `The answer given before the steer stays above it ${state}.`).toBeLessThanOrEqual(message.top)
    // Claude closes that answer as an item at its result or when the steer reaches it, which can
    // follow the steer's bubble; the item settles where the answer streamed instead of repeating.
    expect(await assistantBubbles(page, earlierAnswer).count(), `The answer given before the steer is shown once ${state}.`).toBe(1)
  }
  // Within a point: the frames are fractional and adjacent rows may share an edge.
  expect(message.bottom, `What the turn said after the steer renders below it ${state}.`).toBeLessThanOrEqual(reply.top + 1)
}

// case-contract: test_claude_steers_turn_parked_on_background_work | A Claude turn whose result is already out while a background shell keeps it open is still steerable: a queued follow-up's Steer reaches the running turn instead of silently staying queued, leaves the queue, appears in the conversation, and the turn waits for Claude's answer to it before the woken parent turn ends the send. The steered follow-up is recorded inside the turn it steered rather than as a turn of its own, so the transcript keeps it in order: while the turn runs and after it ends, the turn's work stays above its bubble, as does the answer given before it while it is shown, and what the turn said after it renders below it. Once Claude's answer to the steer has its own result while the shell still holds the turn open, that answer is already recorded in history exactly once, below the steered follow-up with the answer given before the steer above it, and stays shown rather than living only in the stream; after the turn ends both earlier answers are kept once as commentary and only the woken parent turn's answer is final.
test('test_claude_steers_turn_parked_on_background_work', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const CASE = 'test_claude_steers_turn_parked_on_background_work'
  const executable = playhouse.claudeFixture('claude-fixture-parked-steer')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const parkedReady = `${executable}.parked-shell-ready`
  const steeredAnswerPause = `${executable}.steered-answer-pause`
  const steeredAnswerReady = `${executable}.steered-answer-ready`
  const steeredAnswerRelease = `${executable}.steered-answer-release`
  for (const path of [parkedReady, steeredAnswerReady, steeredAnswerRelease]) rmSync(path, { force: true })
  writeFileSync(steeredAnswerPause, '')
  const fixtureEnvironment = { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable }
  const created = playhouse.cli('task', 'create', '--title', 'Claude parked steer', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude')
  expect(created, 'The CLI should return the created task.').toBeTruthy()
  const taskID: string = created?.id
  expect(taskID, 'The CLI should create the Claude task.').toBeTruthy()
  const { page } = await openApp(playhouse)
  try {
    await openTask(page, 'Claude parked steer')
    await typeInComposer(page, 'Launch a parked background shell for this turn.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(parkedReady, 15_000, 'The fixture should park the turn after its result while the shell runs.')
    await expect.poll(() => transcriptContains(page, 'PARKED STARTED'), { timeout: 10_000 }).toBe(true)
    await expect(page.getByTestId('pause-response-button'), 'The parked turn must still read as the active turn after its provider result settles.').toBeVisible({ timeout: 10_000 })

    const followUp = 'Check the other blocked tasks too.'
    await typeInComposer(page, followUp)
    await page.getByTestId('composer-queue-message-button').click()
    // The native case reads queue-list right after the click; the window's queue call is asynchronous here.
    const queuedRowID = await queuedID(playhouse, taskID, followUp, 'The queued follow-up should be saved.')
    const steerButton = page.getByTestId(`steer-queued-message-${queuedRowID}`)
    await expect(steerButton, 'The queued follow-up should offer its row Steer action.').toBeVisible({ timeout: 10_000 })
    await attachScreenshot(page, CASE, 'Parked turn with the queued follow-up ready to steer')

    await steerButton.click()
    await expect.poll(() => transcriptContains(page, followUp), { timeout: 15_000, message: 'Steering a turn parked on background work must deliver the follow-up into that turn.' }).toBe(true)
    await expect.poll(() => queueCount(playhouse, taskID), { timeout: 10_000, message: 'An accepted steer must leave the queue.' }).toBe(0)
    expect(await page.getByTestId(`queued-message-text-${queuedRowID}`).count(), 'The steered row should no longer be queued.').toBe(0)
    await waitForFile(steeredAnswerReady, 10_000, 'Claude should answer the steered follow-up while the shell still runs.')
    await expect.poll(() => transcriptContains(page, `STEERED: ${followUp}`), { timeout: 15_000, message: "Claude's answer to the steered follow-up stays shown after its result, while the turn is parked." }).toBe(true)
    expect(await page.getByTestId('pause-response-button').count(), 'The parked turn remains active until its woken parent answer arrives.').toBe(1)
    // Nothing settles the turn yet, so the answer must already be recorded, in order, not only streamed.
    const parked = playhouse.cliWith(fixtureEnvironment, 'conversation', 'history', taskID)
    expect(parked, 'History reads while the turn is parked.').toBeTruthy()
    const parkedTexts: string[] = (parked.messages ?? []).map((message: any) => message.text).filter((text: unknown): text is string => typeof text === 'string')
    for (const text of ['PARKED STARTED', followUp, `STEERED: ${followUp}`]) {
      expect(parkedTexts.filter(candidate => candidate === text).length, `${text} is recorded once while the turn is parked.`).toBe(1)
    }
    const started = parkedTexts.indexOf('PARKED STARTED'), steered = parkedTexts.indexOf(followUp), answer = parkedTexts.indexOf(`STEERED: ${followUp}`)
    if (started >= 0 && steered >= 0 && answer >= 0) {
      expect(started < steered, 'The answer given before the steer stays above it in history.').toBe(true)
      expect(steered < answer, "Claude's answer to the steer follows it in history.").toBe(true)
    }
    await assertSteerFollowsEarlierWork(page, followUp, 'PARKED STARTED', `STEERED: ${followUp}`, 'while the turn runs')
    await attachScreenshot(page, CASE, 'Steered follow-up answered inside the parked turn')

    writeFileSync(steeredAnswerRelease, 'Release after the same-turn answer is visible.\n')
    await expect.poll(() => transcriptContains(page, 'PARKED HANDLED'), { timeout: 20_000, message: "The woken parent turn's answer still ends the turn." }).toBe(true)
    const history = playhouse.cliWith(fixtureEnvironment, 'conversation', 'history', taskID)
    expect(history, 'History reads after the turn.').toBeTruthy()
    const messages: any[] = history.messages ?? []
    expect(messages.some(message => message.role === 'user' && message.text === followUp), 'The steered follow-up belongs in the conversation it steered.').toBe(true)
    const assistantMessages = messages.filter(message => message.role === 'assistant')
    expect(assistantMessages.at(-1)?.text).toBe('PARKED HANDLED')
    const assistant = assistantMessages.map(message => `${message.phase ?? ''} ${message.text ?? ''}`)
    expect(assistant.slice(-3), 'Answers recorded while the turn was parked are kept once, and only the turn\'s last answer is final.')
      .toEqual(['commentary PARKED STARTED', `commentary STEERED: ${followUp}`, 'final_answer PARKED HANDLED'])
    const question = messages.find(message => message.role === 'user' && message.text === 'Launch a parked background shell for this turn.')
    const steer = messages.find(message => message.role === 'user' && message.text === followUp)
    expect(typeof steer?.turnID, 'The steered follow-up has a turn ID.').toBe('string')
    expect(steer?.turnID, 'The steered follow-up is recorded inside the turn it steered, not as a turn of its own.').toBe(question?.turnID)
    // The finished turn folds its progress into its work, which stays above the steer. The outcome
    // nudge that follows the turn scrolls the transcript; the order is read once that private turn
    // has settled the task, so both frames come from the same layout.
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 15_000, message: 'The outcome nudge after the parked turn settles the task on the user.' }).toBe('Waiting Response')
    expect(await waitForStableFrame(transcriptMessage(page, followUp)), 'The transcript stops moving once the nudge turn is shown.').toBe(true)
    await assertSteerFollowsEarlierWork(page, followUp, undefined, 'PARKED HANDLED', 'after the turn ends')
    expect(await assistantBubbles(page, 'PARKED HANDLED').count(), "The woken parent turn's answer is shown once.").toBe(1)
    await attachScreenshot(page, CASE, 'Parked turn finished after the steered follow-up')
  } finally {
    writeFileSync(steeredAnswerRelease, 'Release the steered-answer fixture pause.\n')
    rmSync(steeredAnswerPause, { force: true })
  }
})

// case-contract: test_claude_steer_keeps_answer_written_before_it_above | A Claude turn that answers, then publishes a Playhouse progress report, which leaves that answer open, takes a steer at the report's tool boundary: the answer written before the steer is recorded once, above the steered message, as soon as the steer reaches Claude, rather than after Claude's reply to it, and the reply streams below the steer and stays shown while it is still being written instead of being cleared when the earlier answer is closed. After the turn ends the earlier answer stays above the steer as commentary and the reply is the final answer below it, each once. Only Claude Code keeps an answer open across a progress report, so Claude is the representative provider for this Playhouse-owned transcript order.
test('test_claude_steer_keeps_answer_written_before_it_above', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const CASE = 'test_claude_steer_keeps_answer_written_before_it_above'
  const executable = playhouse.claudeFixture('claude-fixture-reported-steer')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const steerReady = `${executable}.reported-steer-ready`
  const replyPause = `${executable}.steer-reply-pause`
  const replyReady = `${executable}.steer-reply-ready`
  const replyRelease = `${executable}.steer-reply-release`
  for (const path of [steerReady, replyReady, replyRelease]) rmSync(path, { force: true })
  writeFileSync(replyPause, '')
  const fixtureEnvironment = { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable }
  const created = playhouse.cli('task', 'create', '--title', 'Claude reported steer', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude')
  expect(created, 'The CLI should return the created task.').toBeTruthy()
  const taskID: string = created?.id
  expect(taskID, 'The CLI should create the Claude task.').toBeTruthy()
  const { page } = await openApp(playhouse)
  try {
    await openTask(page, 'Claude reported steer')
    await typeInComposer(page, 'Please answer, report progress, await steering.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(steerReady, 15_000, 'The fixture should answer, report progress and wait for a steer.')
    await expect.poll(() => transcriptContains(page, 'REPORTED ANSWER'), { timeout: 10_000 }).toBe(true)

    const steer = 'Also cover the docs.'
    const reply = `STEER REPLY: ${steer}`
    await typeInComposer(page, steer)
    await page.keyboard.press(steerKey)
    await waitForFile(replyReady, 15_000, 'Claude should reply to the steer.')
    // The reply has streamed and its message arrived, but not its result: closing the answer
    // written before the steer must not clear it.
    await expect.poll(() => transcriptContains(page, reply), { timeout: 15_000, message: 'The reply to the steer stays shown while it is still being written.' }).toBe(true)
    expect(await page.getByTestId('pause-response-button').count(), 'The turn is still running.').toBe(1)
    await assertSteerFollowsEarlierWork(page, steer, 'REPORTED ANSWER', reply, 'while the reply is written')
    const running = playhouse.cliWith(fixtureEnvironment, 'conversation', 'history', taskID)
    expect(running, 'History reads while the reply is written.').toBeTruthy()
    const runningTexts: string[] = (running.messages ?? []).map((message: any) => message.text).filter((text: unknown): text is string => typeof text === 'string')
    expect(runningTexts.filter(text => text === 'REPORTED ANSWER').length, 'The answer before the steer is recorded once.').toBe(1)
    expect(runningTexts.filter(text => text === steer).length, 'The steer is recorded once.').toBe(1)
    const answerIndex = runningTexts.indexOf('REPORTED ANSWER'), steeredIndex = runningTexts.indexOf(steer)
    if (answerIndex >= 0 && steeredIndex >= 0) {
      expect(answerIndex < steeredIndex, 'The answer written before the steer is recorded above it.').toBe(true)
    }
    await attachScreenshot(page, CASE, 'Reply to the steer shown below it while being written')

    writeFileSync(replyRelease, 'Release after the reply is visible.\n')
    await expect(page.getByTestId('pause-response-button'), 'The turn ends on the reply.').toHaveCount(0, { timeout: 20_000 })
    // The finished turn folds its commentary into its work, which stays above the steer.
    await assertSteerFollowsEarlierWork(page, steer, undefined, reply, 'after the turn ends')
    expect(await assistantBubbles(page, reply).count(), 'The reply is shown once after the turn ends.').toBe(1)
    const history = playhouse.cliWith(fixtureEnvironment, 'conversation', 'history', taskID)
    expect(history, 'History reads after the turn.').toBeTruthy()
    const turn = (history.messages ?? [])
      .filter((message: any) => ['REPORTED ANSWER', steer, reply].includes(message.text))
      .map((message: any) => `${message.role ?? ''} ${message.phase ?? '-'} ${message.text ?? ''}`)
    expect(turn, 'After the turn the answer before the steer stays above it and the reply is the final answer below it, each once.')
      .toEqual(['assistant commentary REPORTED ANSWER', `user - ${steer}`, `assistant final_answer ${reply}`])
    await attachScreenshot(page, CASE, 'Turn finished with the reply below the steer')
  } finally {
    writeFileSync(replyRelease, 'Release the steer-reply fixture pause.\n')
    rmSync(replyPause, { force: true })
  }
})

// MARK: OpenCode steer and stop

// case-contract: test_opencode_steer_and_stop_running_turn | While an OpenCode turn runs, the runtime lists its session, and a steer reaches the running execution through the session's inbox: the steer shows in the conversation below what OpenCode wrote before it, and OpenCode's answer to it ends the turn. Stopping a later running turn interrupts the session, settles the task in Waiting Response with no failure reason, and leaves the shared server running with no turn recorded for the session. While a turn holds a background job OpenCode started, Stop asks for confirmation and declining keeps the turn and its job running; confirming cancels the job through OpenCode's API, settles the task in Waiting Response, and keeps the shared server running. In the window the steered message and its answer appear in order, and Stop ends the held turn with the composer ready again; with a background job running Stop asks first, Keep Running leaves the turn going and Stop All ends it.
test('test_opencode_steer_and_stop_running_turn', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const CASE = 'test_opencode_steer_and_stop_running_turn'
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-hold')
  const ready = `${executable}.hold-ready`
  const { page } = await openApp(playhouse)
  const taskID = createOpenCodeTask(playhouse, 'OpenCode steering', [playhouse.repository('primary')])
  await openTask(page, 'OpenCode steering')
  await sendFromComposer(page, '[[hold]] [[late-steer-reply]] Work for a while.')
  await waitForFile(ready, 20_000, 'The OpenCode turn holds.')
  await expect(transcriptMessage(page, 'Holding the OpenCode turn.')).toBeAttached({ timeout: 10_000 })
  await steerFromComposer(page, 'Also check the tests.')
  const steerAnswer = transcriptMessage(page, 'OpenCode fixture took the steer: Also check the tests.')
  await expect(steerAnswer, 'OpenCode answers the steer in the same turn.').toBeAttached({ timeout: 20_000 })
  // The settled turn folds what OpenCode wrote before its answer into its work, so wait for that to open it.
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 15_000, message: 'The steered execution settled.' }).toBe(true)
  expect(await expandLatestWorkedFor(page), "The settled turn's work opens.").toBe(true)
  const steered = transcriptMessage(page, 'Also check the tests.')
  await expect(steered, 'The steered message shows in the conversation.').toBeAttached({ timeout: 10_000 })
  await expect.poll(() => transcriptContains(page, 'Holding the OpenCode turn.'), { timeout: 10_000, message: 'What OpenCode wrote before the steer shows in the turn.' }).toBe(true)
  const held = visibleText(page, 'Holding the OpenCode turn.')
  expect(await held.count(), 'What OpenCode wrote before the steer is an element in the transcript.').toBeGreaterThan(0)
  const [before, sent, answered] = await rowEdges(page, [held, steered, steerAnswer], 'after OpenCode answers the steer')
  expect(before.top, 'What OpenCode wrote before the steer stays above it.').toBeLessThan(sent.top)
  expect(sent.top, "OpenCode's answer to the steer follows it.").toBeLessThan(answered.top)
  const texts = historyTexts(playhouse, taskID)
  const steerIndex = texts.indexOf('Also check the tests.')
  expect(steerIndex, 'History records the steer.').toBeGreaterThanOrEqual(0)
  const holdingIndex = texts.indexOf('Holding the OpenCode turn.')
  expect(holdingIndex, 'History records what OpenCode wrote before the steer.').toBeGreaterThanOrEqual(0)
  expect(holdingIndex).toBeLessThan(steerIndex)
  expect(texts.at(-1)).toBe('OpenCode fixture took the steer: Also check the tests.')
  const executed = jsonLines(`${executable}.history`).filter(entry => entry && typeof entry === 'object')
  expect(executed.length, 'The delivered steer never starts a second execution.').toBe(1)
  const steerRequests = jsonLines(`${executable}.methods`).filter(entry => entry?.method === 'POST' && String(entry?.path ?? '').endsWith('/prompt') &&
    entry?.body?.text === 'Also check the tests.')
  expect(steerRequests.map(request => request.body?.delivery), "The steer goes to the running execution's inbox once.").toEqual(['steer'])
  await attachScreenshot(page, CASE, 'opencode-7-steered')

  // A steer sent before OpenCode delivers the turn's prompt joins that turn, never the queue.
  rmSync(ready, { force: true })
  await sendFromComposer(page, '[[hold]] [[late-delivery]] Work again.')
  await waitForFile(`${executable}.delivery-held`, 20_000, 'OpenCode holds the accepted prompt.')
  await steerFromComposer(page, 'Early steer.')
  await expect(transcriptMessage(page, 'OpenCode fixture took the steer: Early steer.'), 'OpenCode answers the early steer in the same turn.')
    .toBeAttached({ timeout: 20_000 })
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 15_000 }).toBe(true)
  expect(playhouse.diagnostics().filter(event => event.event === 'opencode.turn.steer_waiting').length, 'The steer was sent before the delivery.').toBe(1)
  expect(jsonLines(`${executable}.history`).filter(entry => entry && typeof entry === 'object').length,
    'The early steer never waits in the queue for an execution of its own.').toBe(2)
  expect(playhouse.cli<any[]>('conversation', 'queue-list', taskID), 'Nothing is queued.').toEqual([])
  await attachScreenshot(page, CASE, 'opencode-7-early-steer')

  rmSync(ready, { force: true })
  await sendFromComposer(page, '[[hold]] Keep going.')
  await waitForFile(ready, 20_000, 'The second OpenCode turn holds.')
  const stop = page.getByTestId('pause-response-button')
  await expect(stop).toBeVisible({ timeout: 10_000 })
  await clickStop(stop)
  expect(await waitForStatus(playhouse, taskID, 'Waiting Response'), 'Stop settles the OpenCode turn in Waiting Response.').toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 15_000 }).toBe(true)
  const session: string = taskRecord(playhouse, taskID).openCodeSessionID
  expect(session, 'The task keeps its OpenCode session.').toBeTruthy()
  expect(jsonLines(`${executable}.methods`).some(request => request?.method === 'POST' && request?.path === `/api/session/${session}/interrupt`),
    'Stop interrupts the OpenCode session.').toBe(true)
  await expect.poll(() => openCodeServerTurns(playhouse).has(session), { timeout: 10_000, message: 'No turn stays recorded on the server.' }).toBe(false)
  expect(await page.getByTestId('codex-chat-error').count(), 'A stopped turn is not a failed turn.').toBe(0)
  await expect(page.getByTestId('send-message-button'), 'The composer is ready again, offering Send for the stopped turn.').toBeVisible({ timeout: 10_000 })
  expect(await stop.count(), 'Nothing is left to stop.').toBe(0)
  await attachScreenshot(page, CASE, 'opencode-8-stopped')

  // With a background job running, Stop asks first.
  rmSync(ready, { force: true })
  await sendFromComposer(page, 'Explain the result.')
  await expect.poll(() => historyTexts(playhouse, taskID).at(-1)?.startsWith('OpenCode fixture answered') === true,
    { timeout: 20_000, message: 'A typed message resumes the conversation.' }).toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 15_000 }).toBe(true)
  await sendFromComposer(page, '[[background-hold]] Start a background job.')
  await waitForFile(ready, 20_000, 'The background-job turn holds.')
  await expect(stop).toBeVisible({ timeout: 10_000 })
  await expect(stop).toBeEnabled({ timeout: 5_000 })
  await clickStop(stop)
  const confirmation = page.getByRole('alertdialog', { name: 'Stop background work?' })
  await expect(confirmation, "Stop asks before ending OpenCode's background job.").toBeVisible({ timeout: 10_000 })
  await attachElementScreenshot(confirmation, CASE, 'opencode-8-background-confirmation')
  await confirmation.getByRole('button', { name: 'Keep Running', exact: true }).click()
  await expect(confirmation, 'Keep Running closes the sheet.').toHaveCount(0, { timeout: 5_000 })
  expect(await until(() => taskRecord(playhouse, taskID).status !== 'In Progress' || jsonLines(`${executable}.job-cancels`).length > 0, 3_000),
    'Keep Running leaves the turn and its job running.').toBe(false)
  await expect(stop, 'The turn still shows Stop.').toBeVisible()
  await expect(stop, 'The turn still shows Stop.').toBeEnabled()
  expect(await page.getByTestId('continue-response-button').count(), 'Nothing was stopped.').toBe(0)
  await clickStop(stop)
  await expect(confirmation).toBeVisible({ timeout: 10_000 })
  await confirmation.getByRole('button', { name: 'Stop All', exact: true }).click()
  expect(await waitForStatus(playhouse, taskID, 'Waiting Response'), 'Stop All settles the turn in Waiting Response.').toBe(true)
  const job = (await waitForOpenCodeTurn(playhouse, page, executable, '[[background-hold]]')).job
  expect(typeof job === 'string' && job !== '', 'The background-job turn records its job.').toBe(true)
  await expect.poll(() => jsonLines(`${executable}.job-cancels`).map(entry => entry?.id).filter((id: unknown) => typeof id === 'string'),
    { timeout: 10_000, message: "Stop All cancels the background job through OpenCode's API." }).toEqual([job])
  await expect(page.getByTestId('send-message-button'), 'The composer is ready again.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, CASE, 'opencode-8-background-stopped')
})

// MARK: Claude stop leaves a parallel conversation running

// case-contract: test_claude_stop_leaves_parallel_conversation_running | Stopping one Claude turn pauses only that conversation while a second Claude conversation runs in parallel. The parallel conversation answers and keeps its own activity rows and measured durations while the first turn is still thinking; the stopped task moves to Waiting Response with no failure reason, records no answer, and leaves the parallel task's Waiting Response result untouched. A fresh CLI/XPC read confirms both results.
test('test_claude_stop_leaves_parallel_conversation_running', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const CASE = 'test_claude_stop_leaves_parallel_conversation_running'
  const executable = playhouse.claudeFixture('claude-fixture-parallel-stop')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const { page } = await openApp(playhouse)

  const stopped = playhouse.cli('task', 'create', '--title', 'Stopped Claude conversation', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('primary'), '--provider', 'claude')
  expect(stopped, 'The CLI should create the stopped task.').toBeTruthy()
  const stoppedID: string = stopped.id
  expect(stoppedID).toBeTruthy()
  const running = playhouse.cli('task', 'create', '--title', 'Running Claude conversation', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('secondary'), '--provider', 'claude')
  expect(running, 'The CLI should create the running task.').toBeTruthy()
  const runningID: string = running.id
  expect(runningID).toBeTruthy()
  const ready = `${executable}.interrupt-ready`
  const received = `${executable}.interrupt-received`
  const release = `${executable}.interrupt-release`
  // The parallel conversation's steps can take longer than the fixture's default 30-second hold
  // under load; the held turn must still be running when Stop is clicked.
  writeFileSync(`${executable}.interrupt-hold-seconds`, '120')

  const parallelPrompt = 'Inspect the workspace while the other conversation is busy.'
  try {
    await openTask(page, 'Stopped Claude conversation')
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold until stopped.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(ready, 15_000, 'Claude should be actively thinking in the first conversation before the second one starts.')

    // The second conversation runs its own Claude turn in this same process.
    await returnToBoard(page)
    await openTask(page, 'Running Claude conversation')
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, parallelPrompt)
    await page.getByTestId('send-message-button').click()
    const parallelAnswer = page.getByText('Inspection done: the workspace is ready.', { exact: true }).first()
    await expect(parallelAnswer, 'The parallel conversation should answer while the other turn is still thinking.').toBeVisible({ timeout: 30_000 })
    await attachScreenshot(page, CASE, 'Parallel Claude conversation answered while the other turn thinks')
    await expect.poll(() => taskRecord(playhouse, runningID).status, { timeout: 15_000 }).toBe('Waiting Response')
    expect(taskRecord(playhouse, stoppedID).status).toBe('In Progress')

    await returnToBoard(page)
    await openTask(page, 'Stopped Claude conversation')
    const stop = page.getByTestId('pause-response-button')
    await expect(stop, "Stop should be enabled while this conversation's turn is active.").toBeEnabled({ timeout: 10_000 })
    expect(exists(ready), 'The held turn must still be waiting for its interrupt when Stop is clicked.').toBe(true)
    await attachScreenshot(page, CASE, 'Stopping the first Claude conversation')
    await clickStop(stop)
    await expect.poll(() => taskRecord(playhouse, stoppedID).status, { timeout: 10_000 }).toBe('Waiting Response')
    await waitForFile(received, 10_000, 'Claude should receive its native interrupt for the stopped conversation.')
    writeFileSync(release, 'acknowledge interrupt\n')
    await expect(page.getByTestId('send-message-button'), 'The stopped turn should reset its own composer to the resumable state.').toBeVisible({ timeout: 20_000 })
    await attachScreenshot(page, CASE, 'Stopped Claude conversation is resumable')

    // Only the stopped conversation carries the paused result.
    expect(taskRecord(playhouse, stoppedID).status).toBe('Waiting Response')
    expect(taskRecord(playhouse, stoppedID).statusMessage == null, 'A user-requested stop should not leave a failure reason.').toBe(true)
    expect(taskRecord(playhouse, runningID).status).toBe('Waiting Response')
    expect(taskRecord(playhouse, runningID).statusMessage == null, 'Stopping one conversation must not mark the parallel conversation as failed.').toBe(true)

    const stoppedHistory = playhouse.cli('conversation', 'history', stoppedID)
    expect(stoppedHistory, 'The stopped conversation’s history reads.').toBeTruthy()
    const stoppedMessages: any[] = stoppedHistory.messages ?? []
    expect(stoppedMessages.some(message => message.phase === 'final_answer'), 'The stopped conversation must not record an answer.').toBe(false)
    const runningHistory = playhouse.cli('conversation', 'history', runningID)
    expect(runningHistory, 'The parallel conversation’s history reads.').toBeTruthy()
    const runningMessages: any[] = runningHistory.messages ?? []
    expect(runningMessages.some(message => message.role === 'user' && message.text === parallelPrompt)).toBe(true)
    expect(runningMessages.some(message => message.role === 'assistant' && message.text === 'Inspection done: the workspace is ready.')).toBe(true)
    const runningRows = (runningHistory.activities ?? []).filter((activity: any) => activity.id === 'toolu_read')
    expect(runningRows.length, 'The parallel conversation should keep its own activity row.').toBe(1)
    expect(Number(runningRows[0]?.durationMs ?? 0)).toBeGreaterThan(0)
    expect((stoppedHistory.activities ?? []).every((activity: any) => activity.id !== 'toolu_read'),
      "The stopped conversation must not inherit the parallel conversation's activity.").toBe(true)
  } finally {
    if (exists(ready)) writeFileSync(release, 'acknowledge interrupt\n')
  }
})

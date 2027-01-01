import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { randomUUID } from 'node:crypto'
import { dirname, join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { conversationTurnLock } from './support/locks'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { clickStop, openTask } from './support/transcript'
import { transcriptMessage, noTurnIsRunning } from './support/transcript-live'
import {
  agentIsAlive, agentManifest, agentManifests, assistantRows, daemonPID, expectSettledTurnShowsOnce, historyTexts, jsonLines,
  killDaemon, occurrences, processRunning, streamedEvents, streamedText, touch, TurnLockWaiter, waitForStatus
} from './support/transcript-resume'

/**
 * Turns that outlive their daemon: a turn reattached by the next daemon (Claude's file-backed run,
 * Codex's shared app-server), a turn another process still holds when that daemon starts, a send
 * whose daemon dies, and a turn streamed to a window that did not send it.
 *
 * The native cases send from the composer, stop with its Stop button, steer with Command-Return
 * and answer in the question form, and so does the Electron window here; its error banner
 * (codex-chat-error) is read where theirs is. When a send's daemon dies, the window starts the
 * next daemon itself and its send follows the task's turn on it (bridge.ts `runTurn`, as
 * RemoteConversationManager.send does), so the composer shows no error. Only the watcher case's
 * turn is sent by another caller (`conversation send`), as natively.
 */

const cmd = process.platform === 'darwin' ? 'Meta' : 'Control'
async function reopenTask(playhouse: Playhouse, title: string): Promise<Page> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, title)
  return page
}

const composer = (page: Page) => page.getByTestId('message-composer')
/** The composer's Stop control (pause-response-button), shown while the window follows a running turn. */
const stopControl = (page: Page) => page.getByTestId('pause-response-button')
const questionForm = (page: Page) => page.getByTestId('conversation-user-input-request')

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

/** steerFromComposer: Command-Return (Control-Return on Linux) steers the running turn with the composer's text. */
async function steerFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await composer(page).click()
  await page.keyboard.type(text)
  await page.keyboard.press(`${cmd}+Enter`)
}

/** selectQuestionOption (by its label) in the question form, then Submit answers. */
async function answerQuestion(page: Page, label: string) {
  const option = questionForm(page).getByRole('button', { name: label, exact: true }).first()
  await expect(option, `Question option is missing: ${label}`).toBeVisible({ timeout: 5_000 })
  await option.scrollIntoViewIfNeeded()
  await option.click()
  await expect(option, `Clicking the question option should select it: ${label}`).toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
  const submit = page.getByTestId('submit-ai-answers-button')
  await expect(submit).toBeEnabled({ timeout: 5_000 })
  await submit.click()
}

const primaryTask = (playhouse: Playhouse, title: string, provider: 'claude' | 'codex') =>
  playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary'),
    '--provider', provider).id as string

async function waitForFile(path: string, timeout: number, message: string) {
  await expect.poll(() => existsSync(path), { timeout, message }).toBe(true)
}

/** The task's status message, which never carries a restart notice for a reattached turn. */
const statusMessage = (playhouse: Playhouse, taskID: string) => String(playhouse.cli('task', 'get', taskID).statusMessage ?? '')

/** The composer's error banner (codex-chat-error) is not shown. */
async function expectNoChatError(page: Page, message: string) {
  await expect(page.getByTestId('codex-chat-error'), message).toHaveCount(0)
}

// case-contract: test_codex_turn_reattaches_after_daemon_restart | A Codex turn keeps running in its shared socket app-server when the daemon is killed: the next daemon reconnects to the same server (no second server, one connection per daemon), keeps the task In Progress with no restart notice, shows the output written before the restart exactly once, saves the question the server re-sends on resume and answers the re-sent approval exactly once, accepts a steered follow-up, streams the rest of the turn to a watcher, and settles it through the normal outcome path. A turn that finished while no daemon was connected settles from the server's state, which the next daemon reads once to record the output it missed, exactly once and without an outcome command its answer echoed. A question the shared server raises on a thread no conversation owns gets no reply from the connected client, which leaves it for its owner instead of rejecting it.
test('test_codex_turn_reattaches_after_daemon_restart', async ({ playhouse }) => {
  const CASE = 'test_codex_turn_reattaches_after_daemon_restart'
  test.setTimeout(360_000)
  const executable = playhouse.codexFixture('reattach')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CODEX_SERVER_IDLE_SECONDS = '3'
  const taskID = primaryTask(playhouse, 'Codex reattach', 'codex')
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Codex reattach')
  await sendFromComposer(page, 'Keep working across a restart.')
  await waitForFile(executable + '.reattach-ready', 20_000, 'The turn should be running.')
  await expect(transcriptMessage(page, 'Before restart.')).toBeAttached({ timeout: 15_000 })
  const server = agentManifest(playhouse, 'codex')?.manifest.process
  expect(server, 'The turn runs on a shared Codex app-server.').toBeTruthy()
  await attachScreenshot(page, CASE, 'codex-reattach-1-running-before-restart')

  await killDaemon(playhouse)
  expect(agentIsAlive(server), 'The app-server outlives the daemon that started it.').toBe(true)
  touch(executable + '.reattach-raise')
  await waitForFile(executable + '.reattach-raised', 10_000, 'The fixture should raise its requests.')
  page = await reopenTask(playhouse, 'Codex reattach')
  // The window reconnects; the fresh daemon reattaches the turn and re-receives the question.
  await expect(questionForm(page), 'The question raised during the restart appears.').toBeVisible({ timeout: 30_000 })
  await expectNoChatError(page, 'A reattached turn is not a failed turn.')
  await waitForStatus(playhouse, taskID, 'Waiting Response', 30_000, 'The re-sent question should park the reattached turn on the user.')
  expect(statusMessage(playhouse, taskID)).not.toContain('restarting')
  expect(agentManifest(playhouse, 'codex')?.manifest.process, 'The fresh daemon reconnects to the same app-server.').toEqual(server)
  await expect(transcriptMessage(page, 'Before restart.')).toBeAttached({ timeout: 15_000 })
  await attachScreenshot(page, CASE, 'codex-reattach-2-question-after-restart')
  await answerQuestion(page, 'blue')
  await expect(transcriptMessage(page, 'Answer received: blue.')).toBeAttached({ timeout: 15_000 })
  await steerFromComposer(page, 'Also check the README.')
  await expect.poll(() => jsonLines(executable + '.reattach-steers').length > 0, { timeout: 15_000, message: 'The follow-up steers the reattached turn.' }).toBe(true)
  // The steer also makes the server raise a question on a thread no conversation owns; the
  // connected client leaves it for its owner instead of rejecting it.
  await expect.poll(() => playhouse.diagnostics().some(event =>
    event.event === 'codex.user_input.unowned_ignored' && event.threadID === 'thread-owned-by-no-conversation'), {
    timeout: 15_000, message: 'The connected client should leave an unowned question unanswered.'
  }).toBe(true)
  expect(jsonLines(executable + '.reattach-replies').filter(reply => reply?.id === 'question-foreign'),
    'No client should reply to a question it does not own.').toEqual([])
  touch(executable + '.reattach-release')
  await expect.poll(async () => await stopControl(page).count() === 0 && await noTurnIsRunning(playhouse, page), {
    timeout: 20_000, message: 'The window follows the reattached turn to its end.'
  }).toBe(true)
  await waitForStatus(playhouse, taskID, 'Waiting Response')
  await attachScreenshot(page, CASE, 'codex-reattach-3-finished')
  // Each agent message is its own history entry; count within the joined text.
  const texts = historyTexts(playhouse, taskID)
  for (const text of ['Before restart.', 'Answer received: blue.', 'After restart.']) {
    expect(occurrences(texts.join('\n'), text), `${text} appears exactly once: ${JSON.stringify(texts)}`).toBe(1)
  }
  const replies = jsonLines(executable + '.reattach-replies').filter(reply => reply && typeof reply === 'object')
  expect(replies.filter(reply => String(reply.id ?? '').startsWith('approval-')), 'The re-sent approval is answered once.').toHaveLength(1)
  expect(replies.filter(reply => String(reply.id ?? '').startsWith('question-')), 'The question is answered once.').toHaveLength(1)
  const connections = jsonLines(executable + '.socket-log').filter(entry => entry?.event === 'connected')
  expect(connections.length, 'Each daemon reconnects to the same server; the CLI case asserts exactly one per daemon.').toBeGreaterThanOrEqual(2)

  // A turn that finishes while no daemon is connected settles once the window reconnects.
  rmSync(executable + '.reattach-ready', { force: true })
  await sendFromComposer(page, 'Finish while Playhouse is down.')
  await waitForFile(executable + '.reattach-ready', 20_000, 'The second turn should be running.')
  await killDaemon(playhouse)
  // Its answer also echoes the outcome command, which the backfill records without.
  touch(executable + '.reattach-leak-outcome')
  touch(executable + '.reattach-release')
  // The provider's outcome CLI starts Electron. Let it finish restoring the
  // turn before launch() closes that bootstrap instance and opens the window.
  await expect.poll(() => {
    try { return occurrences(historyTexts(playhouse, taskID).join('\n'), 'After restart.') } catch { return -1 }
  }, { timeout: 40_000, message: 'The result written during the restart appears.' }).toBe(2)
  await waitForStatus(playhouse, taskID, 'Waiting Response', 40_000)
  page = await reopenTask(playhouse, 'Codex reattach')
  // The output it missed is recorded exactly once, also once the turn has settled.
  const settledTexts = historyTexts(playhouse, taskID)
  expect(occurrences(settledTexts.join('\n'), 'After restart.'), 'The backfilled reply is recorded exactly once.').toBe(2)
  expect(settledTexts.filter(text => text.includes('After restart.')), 'The backfilled answer is recorded without the outcome command it echoed.')
    .toEqual(['After restart.', 'After restart.'])
  await expect.poll(() => assistantRows(page, 'After restart.').count(), {
    timeout: 15_000, message: 'The window shows the backfilled reply once, after the earlier one.'
  }).toBe(2)
  await attachScreenshot(page, CASE, 'codex-reattach-4-backfilled-while-down')
  await expect(stopControl(page), 'The window ends its send with the turn.').toHaveCount(0, { timeout: 15_000 })
  await expectNoChatError(page, 'A backfilled turn is not a failed turn.')
})

// case-contract: test_claude_turn_reattaches_after_daemon_restart | A Claude Code turn with file-backed stdio keeps running when the daemon is killed: the next daemon replays the handled log without repeating its writes, keeps the task In Progress, shows the output written before the restart once, allows the ordinary tool request once with unchanged input and restores the still unanswered question, ignores a late reply to the old daemon's request and numbers its own requests past the old ones, delivers a steered follow-up, streams the rest of the turn to a watcher, records the turn's usage once, settles it through its outcome, and removes the finished run.
test('test_claude_turn_reattaches_after_daemon_restart', async ({ playhouse }) => {
  const CASE = 'test_claude_turn_reattaches_after_daemon_restart'
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-reattach')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const taskID = primaryTask(playhouse, 'Claude reattach', 'claude')
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Claude reattach')
  await sendFromComposer(page, 'Keep working across a restart.')
  await waitForFile(executable + '.reattach-ready', 20_000, 'The turn should be running before the daemon dies.')
  touch(executable + '.reattach-ask')
  await expect(questionForm(page), 'The question appears before the restart.').toBeVisible({ timeout: 15_000 })
  const run = agentManifest(playhouse, 'claude')
  expect(run, 'The turn runs with file-backed stdio in its own run folder.').toBeTruthy()
  const agent = run!.manifest.process
  await attachScreenshot(page, CASE, 'claude-reattach-1-question-before-restart')

  await killDaemon(playhouse)
  expect(agentIsAlive(agent), 'Claude Code outlives the daemon that started it.').toBe(true)
  touch(executable + '.reattach-late-reply')
  page = await reopenTask(playhouse, 'Claude reattach')
  // The window reconnects; the fresh daemon replays the run and restores the question once.
  await waitForStatus(playhouse, taskID, 'Waiting Response')
  await expectNoChatError(page, 'A reattached turn is not a failed turn.')
  expect(statusMessage(playhouse, taskID), 'No restart notice after reconnecting.').not.toContain('restarting')
  await expect(questionForm(page), 'The still unanswered question is restored.').toBeVisible({ timeout: 15_000 })
  expect(agentIsAlive(agent)).toBe(true)
  await attachScreenshot(page, CASE, 'claude-reattach-2-question-after-restart')
  await answerQuestion(page, 'blue')
  await steerFromComposer(page, 'Also check the README.')
  await expect.poll(() => jsonLines(executable + '.reattach-steers').length > 0, { timeout: 15_000, message: 'The follow-up reaches the running process.' }).toBe(true)
  touch(executable + '.reattach-release')
  await expect(transcriptMessage(page, 'After restart.'), 'The window streams the rest of the reattached turn.').toBeAttached({ timeout: 20_000 })
  await waitForStatus(playhouse, taskID, 'Waiting Response')
  await attachScreenshot(page, CASE, 'claude-reattach-3-finished')
  expect(statusMessage(playhouse, taskID), 'A reattached turn shows no restart notice.').not.toContain('restarting')
  const usage = playhouse.cli('task', 'token-usage', taskID)
  expect((usage.turns ?? []).filter((turn: any) => turn.provider === 'claude'), 'The reattached turn records its usage once.').toHaveLength(1)
  const texts = historyTexts(playhouse, taskID)
  for (const text of ['Before restart.', 'Answer received: blue.', 'After restart.']) {
    expect(texts.filter(candidate => candidate === text), `${text} appears exactly once: ${JSON.stringify(texts)}`).toHaveLength(1)
  }
  expect(jsonLines(executable + '.reattach-replies').find(reply => reply?.id === 'reattach-approval-1')?.response)
    .toEqual({ behavior: 'allow', updatedInput: { command: 'touch reattach.txt' } })
  const replies = jsonLines(executable + '.reattach-replies').map(reply => reply?.id)
  expect(replies.filter(id => id === 'reattach-approval-1'), "An answered request isn't answered again.").toHaveLength(1)
  expect(replies.filter(id => id === 'reattach-question-1')).toHaveLength(1)
  const requestNumbers = jsonLines(executable + '.reattach-stdin')
    .filter((line): line is string => typeof line === 'string')
    .flatMap(line => { try { return [JSON.parse(line)] } catch { return [] } })
    .filter(message => message?.type === 'control_request' && typeof message.request_id === 'string')
    .map(message => Number(String(message.request_id).split('-').pop()))
    .filter(number => Number.isInteger(number))
  // The window's own sessions (title, suggestions) can also log requests 1 and 2; the strict
  // numbering past the old daemon's is asserted by the CLI case and the stop case.
  expect(requestNumbers.every(number => number <= 2 || number >= 1001), `A reattached run never reuses the old daemon's numbers: ${requestNumbers}`).toBe(true)
  await expect.poll(() => agentIsAlive(agent), { timeout: 15_000, message: 'The finished run stops.' }).toBe(false)
  await expect.poll(() => existsSync(dirname(run!.path)), { timeout: 10_000, message: "The finished run's folder is removed." }).toBe(false)
})

// case-contract: test_claude_turn_held_elsewhere_at_restart_is_followed_later | A Claude Code turn whose reservation another process still holds when the next daemon starts (as a previous daemon that hasn't exited yet would) is left running by that daemon's startup scan: its agent and run folder stay and the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. While it is held, a plain `conversation watch` ends at once, but one with --await-held-turn (as the window's send does once its daemon died) keeps waiting, so the window keeps the streamed output with no error. Once the reservation is free, a history read leaves the task In Progress, and the next schedule tick follows the turn, the awaiting watch streams the rest of it, and the turn ends through the normal outcome path with no restart notice, shows the output from before the restart and the rest of the turn exactly once, and removes the finished run; an awaiting watch then ends at once.
test('test_claude_turn_held_elsewhere_at_restart_is_followed_later', async ({ playhouse }) => {
  const CASE = 'test_claude_turn_held_elsewhere_at_restart_is_followed_later'
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-reattach')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const title = 'Claude turn held elsewhere'
  const taskID = primaryTask(playhouse, title, 'claude')
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, title)
  await sendFromComposer(page, 'Keep working while another process holds the turn.')
  await waitForFile(executable + '.reattach-ready', 20_000, 'The turn should be running before the daemon dies.')
  await expect(transcriptMessage(page, 'Before restart.'), 'The window streams the turn it did not send from its first output.').toBeAttached({ timeout: 15_000 })
  const run = agentManifest(playhouse, 'claude')
  expect(run, 'The turn runs in its own run folder.').toBeTruthy()
  const agent = run!.manifest.process

  // Waiting before the kill, the test takes the reservation as the daemon dies, so the daemon
  // the window starts next finds the turn held by another process.
  const holder = await TurnLockWaiter.start(conversationTurnLock(playhouse.dataDirectory, taskID))
  try {
    await killDaemon(playhouse)
    expect(await holder.waitUntilHeld(10_000), "The test holds the turn's reservation once the app is gone.").toBe(true)
    page = await reopenTask(playhouse, title)
    // This request waits for the next daemon's startup scan.
    await waitForStatus(playhouse, taskID, 'In Progress')
    expect(agentIsAlive(agent), 'The scan leaves the agent of a turn another process holds.').toBe(true)
    expect(existsSync(run!.path), "The held turn's run folder stays.").toBe(true)
    playhouse.cli('schedule', 'tick')
    expect(agentIsAlive(agent), "A tick doesn't take a turn another process still holds.").toBe(true)
    await waitForStatus(playhouse, taskID, 'In Progress')
    await expect(transcriptMessage(page, 'Before restart.'), "The window still shows the held turn's output.").toBeAttached({ timeout: 10_000 })
    await expectNoChatError(page, "The window's watch waits for the held turn instead of failing.")
    await attachScreenshot(page, CASE, 'claude-held-elsewhere-1-in-progress-while-held')
  } finally {
    await holder.release()
  }

  // A read between the release and the tick (this window's own, say) leaves the turn to the tick.
  playhouse.cli('conversation', 'history', taskID)
  await waitForStatus(playhouse, taskID, 'In Progress')
  playhouse.cli('schedule', 'tick')
  expect(agentManifest(playhouse, 'claude')?.manifest.process, 'The tick follows the same run.').toEqual(agent)
  touch(executable + '.reattach-release')
  await expect(transcriptMessage(page, 'After restart.'), 'The window streams the rest of the followed turn.').toBeAttached({ timeout: 20_000 })
  await waitForStatus(playhouse, taskID, 'Waiting Response')
  expect(statusMessage(playhouse, taskID), 'A followed turn shows no restart notice.').not.toContain('restarting')
  await expectNoChatError(page, 'A followed turn is not a failed turn.')
  const texts = historyTexts(playhouse, taskID)
  for (const text of ['Before restart.', 'After restart.']) {
    expect(texts.filter(candidate => candidate === text), `${text} appears exactly once: ${JSON.stringify(texts)}`).toHaveLength(1)
  }
  await expectSettledTurnShowsOnce(page, ['Before restart.', 'After restart.'])
  await attachScreenshot(page, CASE, 'claude-held-elsewhere-2-followed-and-settled')
  await expect.poll(() => agentIsAlive(agent), { timeout: 15_000, message: 'The finished run stops.' }).toBe(false)
  await expect.poll(() => existsSync(dirname(run!.path)), { timeout: 10_000, message: "The finished run's folder is removed." }).toBe(false)
})

// case-contract: test_codex_turn_held_elsewhere_at_restart_is_followed_later | A Codex turn whose reservation another process still holds when the next daemon starts is left to that process by the startup scan: the shared app-server keeps running the turn and the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. Once the reservation is free, a history read leaves the task In Progress, and the next schedule tick follows the turn on the same app-server the scan already reconnected to, and the turn ends through the normal outcome path with no restart notice, showing the output from before the restart and the rest of the turn exactly once.
test('test_codex_turn_held_elsewhere_at_restart_is_followed_later', async ({ playhouse }) => {
  const CASE = 'test_codex_turn_held_elsewhere_at_restart_is_followed_later'
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('reattach')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const title = 'Codex turn held elsewhere'
  const taskID = primaryTask(playhouse, title, 'codex')
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, title)
  await sendFromComposer(page, 'Keep working while another process holds the turn.')
  await waitForFile(executable + '.reattach-ready', 20_000, 'The turn should be running before the daemon dies.')
  await expect(transcriptMessage(page, 'Before restart.')).toBeAttached({ timeout: 15_000 })
  const server = agentManifest(playhouse, 'codex')?.manifest.process
  expect(server, 'The turn runs on a shared Codex app-server.').toBeTruthy()

  const holder = await TurnLockWaiter.start(conversationTurnLock(playhouse.dataDirectory, taskID))
  try {
    await killDaemon(playhouse)
    expect(await holder.waitUntilHeld(10_000), "The test holds the turn's reservation once the app is gone.").toBe(true)
    page = await reopenTask(playhouse, title)
    await waitForStatus(playhouse, taskID, 'In Progress')
    expect(agentIsAlive(server), 'The app-server keeps running the held turn.').toBe(true)
    playhouse.cli('schedule', 'tick')
    await waitForStatus(playhouse, taskID, 'In Progress')
    await expect(transcriptMessage(page, 'Before restart.'), "The window still shows the held turn's output.").toBeAttached({ timeout: 10_000 })
    await expectNoChatError(page, "The window's watch waits for the held turn instead of failing.")
    await attachScreenshot(page, CASE, 'codex-held-elsewhere-1-in-progress-while-held')
  } finally {
    await holder.release()
  }

  // A read between the release and the tick (this window's own, say) leaves the turn to the tick.
  playhouse.cli('conversation', 'history', taskID)
  await waitForStatus(playhouse, taskID, 'In Progress')
  playhouse.cli('schedule', 'tick')
  expect(agentManifest(playhouse, 'codex')?.manifest.process, 'The tick follows the turn on the same app-server.').toEqual(server)
  const service = playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME
  expect(agentManifests(playhouse).filter(entry => entry.kind === 'codex' && entry.manifest.serviceName === service),
    'No second app-server is started.').toHaveLength(1)
  touch(executable + '.reattach-release')
  // The fixture writes "After restart." as commentary; with no final answer the turn does not
  // fold, so it stays a visible reply, and the settled transcript below shows it once.
  await waitForStatus(playhouse, taskID, 'Waiting Response')
  expect(statusMessage(playhouse, taskID), 'A followed turn shows no restart notice.').not.toContain('restarting')
  await expectNoChatError(page, 'A followed turn is not a failed turn.')
  const texts = historyTexts(playhouse, taskID)
  for (const text of ['Before restart.', 'After restart.']) {
    expect(texts.filter(candidate => candidate === text), `${text} appears exactly once: ${JSON.stringify(texts)}`).toHaveLength(1)
  }
  // Before Worked for is opened: a folded reply would still count once in the check below.
  for (const text of ['Before restart.', 'After restart.']) {
    await expect.poll(async () => await stopControl(page).count() === 0 && await assistantRows(page, text).count() === 1, {
      timeout: 15_000, message: `A turn with no final answer keeps ${text} as a visible reply once it settles.`
    }).toBe(true)
  }
  await expectSettledTurnShowsOnce(page, ['Before restart.', 'After restart.'])
  await attachScreenshot(page, CASE, 'codex-held-elsewhere-2-followed-and-settled')
})

// case-contract: test_bridge_daemon_death_fails_the_turn_and_recovers_on_next_request | When the bridge daemon dies in the middle of a turn, that turn's send fails with a connection error instead of hanging, but the provider keeps running in its own session. The next request starts a fresh daemon on demand, which reattaches the running turn so the task stays In Progress with no restart notice, stops that reattached turn, and can then run and stop a new turn.
test('test_bridge_daemon_death_fails_the_turn_and_recovers_on_next_request', async ({ playhouse }) => {
  const CASE = 'test_bridge_daemon_death_fails_the_turn_and_recovers_on_next_request'
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('hold-interrupt')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const ready = executable + '.interrupt-ready', received = executable + '.interrupt-received', release = executable + '.interrupt-release'
  const clearMarkers = () => { for (const marker of [ready, received, release]) rmSync(marker, { force: true }) }
  clearMarkers()
  const taskID = primaryTask(playhouse, 'Daemon death', 'codex')
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Daemon death')
  await sendFromComposer(page, 'Hold until the daemon dies.')
  await waitForFile(ready, 30_000, 'The turn should be running before the daemon dies.')
  expect(playhouse.cli('task', 'get', taskID).status).toBe('In Progress')
  const checkout = playhouse.cli('task', 'get', taskID).repositoryWorktrees?.[0]?.worktreePath ?? playhouse.repository('primary')
  const firstPID = daemonPID(playhouse)
  expect(firstPID, 'The daemon runs the turn.').toBeTruthy()
  const server = agentManifest(playhouse, 'codex')?.manifest.process
  expect(server, 'The turn runs on a shared Codex app-server.').toBeTruthy()

  process.kill(firstPID!, 'SIGKILL')
  writeFileSync(join(checkout, 'after-restart.txt'), 'Changed after daemon exit')
  page = await reopenTask(playhouse, 'Daemon death')
  const secondPID = daemonPID(playhouse)
  expect(secondPID).toBeTruthy()
  expect(secondPID).not.toBe(firstPID)
  expect(processRunning(secondPID)).toBe(true)
  const servers = agentManifests(playhouse).map(({ kind, path, manifest }) => ({ kind, path, process: manifest.process, alive: agentIsAlive(manifest.process) }))
  expect(agentIsAlive(server), `The provider outlives the daemon. Ran on ${JSON.stringify(server)}; now recorded: ${JSON.stringify(servers)}`).toBe(true)
  const stop = stopControl(page)
  await expect(stop, 'The window keeps showing the reattached turn as running.').toBeEnabled({ timeout: 20_000 })
  await expectNoChatError(page, 'The turn survives, so the window shows no error.')
  const recovered = playhouse.cli('task', 'get', taskID)
  expect(recovered.status).toBe('In Progress')
  expect(String(recovered.statusMessage ?? '')).not.toContain('closed while')
  await expect(page.getByTestId('workspace-change-unviewed-after-restart.txt')).toBeVisible({ timeout: 15000 })
  await expect(page.getByTestId('workspace-changes-error')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'daemon-death-turn-survives')

  // Stop the reattached turn, then run and stop a new one on the fresh daemon.
  await clickStop(stop)
  await waitForFile(received, 10_000, 'Stop reaches the reattached turn.')
  writeFileSync(release, 'acknowledge interrupt\n')
  await expect(page.getByTestId('send-message-button')).toBeAttached({ timeout: 15_000 })
  await waitForStatus(playhouse, taskID, 'Waiting Response')
  // assertSendOutlastsStoppedReattachedTurn: the stopped reattached turn settles as interrupted,
  // and Send stays, with no Continue (Play) control, once its send ends. (The Electron composer
  // has no continue-response-button at all, so that absence holds trivially there.)
  const threadID = String(playhouse.cli('task', 'get', taskID).codexThreadID ?? '')
  await expect.poll(() => {
    const runtime = playhouse.cli('conversation', 'runtime')
    return !(runtime.activeThreadIDs ?? [threadID]).includes(threadID) && (runtime.interruptedThreadIDs ?? []).includes(threadID)
  }, { timeout: 15_000, message: 'The daemon settles the stopped reattached turn as interrupted.' }).toBe(true)
  for (const deadline = Date.now() + 2_000; Date.now() < deadline;) {
    await expect(page.getByTestId('send-message-button'), "Send stays once the stopped reattached turn's send ends.").toBeAttached()
    await expect(page.getByTestId('continue-response-button'), 'Play stays absent.').toHaveCount(0)
    await page.waitForTimeout(250)
  }
  await attachScreenshot(page, CASE, 'daemon-death-reattached-turn-stopped-continue')
  clearMarkers()
  await sendFromComposer(page, 'Hold again on the fresh daemon.')
  await expect(transcriptMessage(page, 'Hold again on the fresh daemon.'), 'The new message is the one sent.').toBeAttached({ timeout: 10_000 })
  await waitForFile(ready, 20_000, 'The fresh daemon should run a new turn.')
  await expect(stop, 'The window should follow the fresh daemon and offer Stop.').toBeEnabled({ timeout: 20_000 })
  await clickStop(stop)
  await waitForFile(received, 10_000, 'Stop reaches the new turn.')
  writeFileSync(release, 'acknowledge interrupt\n')
  await expect(page.getByTestId('send-message-button')).toBeAttached({ timeout: 15_000 })
  await waitForStatus(playhouse, taskID, 'Waiting Response')
})

// case-contract: test_turn_events_stream_to_a_watcher_that_did_not_send | `conversation watch` (conversation.events.subscribe) on a task with no running turn returns at once with watched=false, and fails for an unknown task. While a turn another caller sent is running, a watcher receives a `watching` event, the turn's live text deltas and its final `completed` history, while the sender still gets its own stream; the window streams such a turn the same way. The early watcher receives the completed first block as progress before the next reply starts, and the window shows those replies separately. A further delta grows that same live reply in place, both to the watcher and in the window, which shows it as one message and never twice, even after the turn's later text arrives. If the task folder disappears, trying to send the same prompt again leaves the original transcript intact and restores the repeated prompt to the durable draft and open composer.
test('test_turn_events_stream_to_a_watcher_that_did_not_send', async ({ playhouse }) => {
  const CASE = 'test_turn_events_stream_to_a_watcher_that_did_not_send'
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-reattach')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const taskFolder = join(playhouse.root, 'fixtures', 'watched-task-folder')
  mkdirSync(taskFolder, { recursive: true })
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Watched turn', '--prompt', fixtureTaskPrompt, '--root', taskFolder,
    '--provider', 'claude').id
  // The creation prompt is the composer's unsent draft; the watched turn is shown with an empty composer.
  playhouse.cli('task', 'draft', taskID, '--text', '')
  expect(playhouse.cli('conversation', 'watch', taskID).watched, 'A watch on a task with no turn ends at once.').toBe(false)
  const missing = playhouse.cliFailure('conversation', 'watch', randomUUID().toUpperCase())
  expect(missing.status).toBe(3)
  expect(missing.code).toBe('not_found')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Watched turn')
  // Another caller starts the turn while the window shows the task.
  const sender = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', 'Stream to a watcher.')
  await waitForFile(executable + '.reattach-ready', 20_000, 'The sent turn should be running.')
  await expect(transcriptMessage(page, 'Stream to a watcher.'), "The window shows the prompt of a turn it didn't send.").toBeAttached({ timeout: 15_000 })
  await expect(stopControl(page), 'The window shows the turn as running.').toBeAttached({ timeout: 15_000 })
  touch(executable + '.reattach-live')
  const liveReply = page.locator('[role="group"][aria-label*="Live before release."]').first()
  await expect(liveReply, 'The watcher shows a live delta while the sender is held.').toBeAttached({ timeout: 15_000 })
  await expect(stopControl(page)).toBeAttached()
  // A second delta grows the same reply in place rather than adding another message.
  touch(executable + '.reattach-live-more')
  const grownReply = page.locator('[role="group"][aria-label*="Live before release. Still streaming."]').first()
  await expect(grownReply, 'The live reply grows with the next delta while the turn runs.').toBeAttached({ timeout: 15_000 })
  await expect(stopControl(page)).toBeAttached()
  const liveRows = page.locator('[data-testid^="assistant-message-"][aria-label*="Live before release."]')
  await expect(liveRows, 'The growing reply stays one message.').toHaveCount(1)
  await attachScreenshot(page, CASE, 'watched-turn-running')
  await expect(page.locator('[data-testid^="assistant-message-"][aria-label="Before restart."]')).toHaveCount(1)
  await expect(liveRows).toHaveText('Live before release. Still streaming.')
  await attachElementScreenshot(grownReply, CASE, 'watched-live-reply')
  touch(executable + '.reattach-release')
  await expect(transcriptMessage(page, 'After restart.'), "The window streams the watched turn's text.").toBeAttached({ timeout: 20_000 })
  expect(await liveRows.count(), "The live reply is not duplicated when the turn's later text arrives.").toBeLessThanOrEqual(1)
  const sent = await sender.finish(60_000)
  expect(sent.response.ok).toBe(true)
  const senderText = streamedText(streamedEvents(sent.stdout))
  expect(senderText, `The sender still gets its own stream: ${senderText}`).toContain('After restart.')
  await expect(stopControl(page), 'The window ends the running state when the turn completes.').toHaveCount(0, { timeout: 20_000 })
  await expect(transcriptMessage(page, 'After restart.'), "The finished turn's answer is shown.").toBeAttached()
  expect(historyTexts(playhouse, taskID).filter(text => text === 'After restart.')).toHaveLength(1)
  await attachScreenshot(page, CASE, 'watched-turn-finished')

  // If the task folder disappears, sending the same prompt again from the composer is rejected.
  const prior = playhouse.cli('conversation', 'history', taskID)
  rmSync(taskFolder, { recursive: true, force: true })
  await composer(page).click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await page.keyboard.type('Stream to a watcher.')
  await expect(page.getByTestId('send-message-button'), 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await page.getByTestId('send-message-button').click()
  await expect(page.getByTestId('codex-chat-error'), 'The repeated send was rejected.').toBeVisible({ timeout: 15_000 })
  await expect.poll(() => {
    const task = playhouse.cli('task', 'get', taskID)
    return task.hasUnsentDraft === true && task.savedPrompt === 'Stream to a watcher.'
  }, { timeout: 15_000, message: 'The repeated submission returns to the durable draft.' }).toBe(true)
  await expect(composer(page), 'The repeated prompt returns to the open composer.').toHaveText('Stream to a watcher.', { timeout: 15_000 })
  await expect(page.getByTestId('send-message-button'), 'The repeated prompt returns to the open composer.').toBeAttached()
  const saved = playhouse.cli('conversation', 'history', taskID)
  expect(saved.messages, 'The rejected repeat did not alter the transcript.').toEqual(prior.messages)
  await attachScreenshot(page, CASE, 'repeated-prompt-restored')
  await attachElementScreenshot(page.getByTestId('message-composer'), CASE, 'repeated-prompt-composer')
})

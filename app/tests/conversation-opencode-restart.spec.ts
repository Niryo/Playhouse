import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachScreenshot, card } from './support/board'
import { expect, test } from './support/playhouse'
import { transcriptMessage, until } from './support/transcript-live'
import { disclosure, expandActivityDetails } from './support/transcript-tools'
import {
  conversationTurnLockWaiter, createOpenCodeTask, historyTexts, killDaemon, openCodeAgentManifest, openCodeLaunches, openCodeServerTurns, openCodeSessions,
  openTaskFromAnywhere, processIsAlive, transcriptMessages, useOpenCodeFixture, waitForStatus
} from './support/transcript-opencode'

/**
 * OpenCode turns that outlive the daemon that started them (PlayhouseUITests+Cases36): the shared
 * `opencode serve` keeps the turn, and the next daemon follows it, either at its startup or, when
 * another process still held the turn's reservation then, at a later schedule tick.
 *
 * The native cases run on a private bridge service so killing its daemon spares the UI runner's;
 * every Electron profile already has its own daemon, so the profile's daemon is the one killed.
 * The window's event subscription reconnects (starting the next daemon) and its open transcript
 * re-reads and follows the conversation when it does. The turns are sent from the composer, as
 * natively; a send whose daemon dies follows the task's turn on the next daemon (bridge.ts `runTurn`).
 */

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

const RETRY = 'test_opencode_retried_request_decides_the_turn'

// case-contract: test_opencode_retried_request_decides_the_turn | An OpenCode turn whose model request fails on a rate limit, is retried by OpenCode, fails again on a lost connection and is retried once more ends as its last request did. When that request answers, the send succeeds, the answer is recorded once with no error, and the task waits for the user with no usage limit or automatic continue. The same holds when the daemon is killed after those failures: the next daemon rebuilds the turn from the session's messages, follows it, and records its answer. When the last request loses its connection too, the turn fails with that connection error and the task is Blocked on it, not on the earlier request's usage limit. A last request that hits the usage limit while no daemon follows the turn is read back by the next daemon, which leaves the task Blocked with an automatic continue a minute after the reset, counted from when the request failed. In the window each recovered answer shows with no error, and the failed turns show the connection error and when the task continues.
test('test_opencode_retried_request_decides_the_turn', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-retry')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createOpenCodeTask(playhouse, 'OpenCode retry', [playhouse.repository('primary')])
  await expect(card(page, 'OpenCode retry')).toBeVisible({ timeout: 10_000 })
  await openTaskFromAnywhere(page, 'OpenCode retry')
  let error = page.getByTestId('codex-chat-error')
  const continueAt = () => playhouse.cli('task', 'get', taskID).limitContinueAt ?? null
  const answered = 'OpenCode fixture answered in build mode with fixture/fast.'
  try {
    await sendFromComposer(page, '[[retry]] Answer me.')
    await expect(transcriptMessage(page, answered), "The window shows the answer OpenCode's retry gave.").toBeAttached({ timeout: 30_000 })
    expect(await waitForStatus(playhouse, taskID, 'Waiting Response'), 'The recovered turn waits for the user.').toBe(true)
    await expect(error, 'A request OpenCode retried shows no error.').toHaveCount(0)
    expect(continueAt(), 'A rate limit OpenCode got past sets no automatic continue.').toBeNull()
    expect(historyTexts(playhouse, taskID).filter(text => text === answered)).toHaveLength(1)
    await attachScreenshot(page, RETRY, 'opencode-retry-1-recovered')

    await sendFromComposer(page, '[[retry]] [[hold]] [[step]] Survive a restart.')
    await expect.poll(() => existsSync(executable + '.hold-ready'), { timeout: 20_000, message: 'The fixture holds the turn.' }).toBe(true)
    await expect(transcriptMessage(page, 'Holding the OpenCode turn.')).toBeAttached({ timeout: 10_000 })
    await killDaemon(playhouse)
    app = await playhouse.launch()
    page = await app.firstWindow()
    await openTaskFromAnywhere(page, 'OpenCode retry')
    error = page.getByTestId('codex-chat-error')
    expect(await waitForStatus(playhouse, taskID, 'In Progress'), 'The next daemon carries the turn on.').toBe(true)
    writeFileSync(executable + '.hold-release', '')
    await expect(transcriptMessage(page, 'Released the OpenCode turn.'), 'The window shows the answer given after the restart.').toBeAttached({ timeout: 30_000 })
    expect(await waitForStatus(playhouse, taskID, 'Waiting Response'), 'The reattached turn ends as its last request did.').toBe(true)
    await expect(error, 'The requests that failed before the restart show no error.').toHaveCount(0)

    await sendFromComposer(page, '[[retry]] [[retry-fails]] Try again.')
    await expect(error, "The failed turn shows its last request's error.").toContainText('Connection lost while reading the response', { timeout: 30_000 })
    expect(await waitForStatus(playhouse, taskID, 'Blocked')).toBe(true)
    expect(continueAt(), "The last failure isn't the earlier request's rate limit.").toBeNull()
    await attachScreenshot(page, RETRY, 'opencode-retry-2-connection-error')

    // The last request fails with no window or daemon following the turn.
    rmSync(executable + '.hold-ready')
    // The failed turn may have returned its prompt to the composer; start from an empty one.
    await page.getByTestId('message-composer').click()
    await page.keyboard.press('ControlOrMeta+a')
    await page.keyboard.press('Backspace')
    await sendFromComposer(page, '[[hold]] [[step]] [[limit-fails]] Hit the limit.')
    await expect.poll(() => existsSync(executable + '.hold-ready'), { timeout: 20_000, message: 'The fixture holds the turn.' }).toBe(true)
    const session: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
    await killDaemon(playhouse)
    writeFileSync(executable + '.hold-release', '')
    const messages = (): any[] => openCodeSessions(executable)[session]?.messages ?? []
    await expect.poll(() => messages().at(-1)?.outcome, { timeout: 20_000, message: 'The turn fails with no daemon running.' }).toBe('failed')
    const failedAt = messages().at(-2).time.completed
    app = await playhouse.launch()
    page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    expect(await waitForStatus(playhouse, taskID, 'Blocked'), 'The next daemon reads the failure back.').toBe(true)
    const limited = playhouse.cli('task', 'get', taskID)
    expect(Math.abs(Date.parse(limited.limitContinueAt) - (failedAt + 7_260_000)),
      'The continue is a minute after the reset, counted from when the request failed.').toBeLessThan(2_000)
    expect(limited.statusMessage).toContain('Usage limit reached. Continues automatically')
    await openTaskFromAnywhere(page, 'OpenCode retry')
    await expect(page.getByTestId('task-status-message'), 'The Blocked header says when the task continues.').toContainText(limited.statusMessage, { timeout: 15_000 })
    await attachScreenshot(page, RETRY, 'opencode-retry-3-usage-limit-after-restart')
  } finally {
    writeFileSync(executable + '.hold-release', '')
  }
})

const RESTART = 'test_opencode_turn_survives_daemon_restart'

// case-contract: test_opencode_turn_survives_daemon_restart | An OpenCode turn runs on a shared server that outlives a daemon killed mid-turn and records the running turn in its manifest; the next daemon reconnects to the same server, rebuilds the turn from the session's messages and follows it live, and records the answer OpenCode gives after the restart exactly once, without repeating what was recorded before. The session's messages reach the token map's log while the turn runs, once a model request ends, and the reattached turn writes the rest when it finishes, so the map holds both of its requests. The finished turn leaves its server with no turn recorded, and the adopted server stops once it has been idle for the idle timeout, removing its manifest. In the window the answer given after the restart appears once in the conversation and the task leaves In Progress.
test('test_opencode_turn_survives_daemon_restart', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-reattach')
  playhouse.env.PLAYHOUSE_E2E_OPENCODE_SERVER_IDLE_SECONDS = '3'
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createOpenCodeTask(playhouse, 'OpenCode restart', [playhouse.repository('primary')])
  await expect(card(page, 'OpenCode restart')).toBeVisible({ timeout: 10_000 })
  await openTaskFromAnywhere(page, 'OpenCode restart')
  await sendFromComposer(page, '[[hold]] [[step]] Survive a restart.')
  try {
    await expect.poll(() => existsSync(executable + '.hold-ready'), { timeout: 20_000, message: 'The fixture holds the turn.' }).toBe(true)
    await expect(transcriptMessage(page, 'Holding the OpenCode turn.')).toBeAttached({ timeout: 10_000 })
    const server = openCodeAgentManifest(playhouse)
    expect(server, "The profile's OpenCode server has its manifest.").toBeTruthy()
    const session: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
    expect(session).toBeTruthy()
    expect(server!.turns?.[session], 'The running turn is recorded on its server.').toBeTruthy()
    const requestLog = join(playhouse.dataDirectory, 'opencode-request-logs', `${session}.jsonl`)
    const logged = (text: string) => existsSync(requestLog) && readFileSync(requestLog, 'utf8').includes(text)
    expect(await until(() => logged('Holding the OpenCode turn.'), 15_000), "The running turn's finished model request reaches the token map's log.").toBe(true)
    const agent = server!.process
    expect(agent, 'The manifest records the server process.').toBeTruthy()
    await attachScreenshot(page, RESTART, 'opencode-11-before-restart')

    const launchesBefore = openCodeLaunches(executable).length
    await killDaemon(playhouse)
    app = await playhouse.launch()
    page = await app.firstWindow()
    await openTaskFromAnywhere(page, 'OpenCode restart')
    expect(processIsAlive(agent), 'The OpenCode server outlives the daemon that started it.').toBe(true)
    expect(await waitForStatus(playhouse, taskID, 'In Progress'), 'The next daemon carries the turn on.').toBe(true)
    writeFileSync(executable + '.hold-release', '')
    await expect(transcriptMessage(page, 'Released the OpenCode turn.'), 'The window shows the answer given after the restart.').toBeAttached({ timeout: 30_000 })
    expect(await until(() => playhouse.cli('task', 'get', taskID).status !== 'In Progress', 30_000, 250), 'The task leaves In Progress.').toBe(true)
    if (await disclosure(page).count()) expect(await expandActivityDetails(page), "The settled turn's work opens.").toBe(true)
    expect(await transcriptMessages(page, 'Released the OpenCode turn.'), 'The answer given after the restart appears once in the window.').toBe(1)
    expect(await transcriptMessages(page, 'Holding the OpenCode turn.'), "What OpenCode wrote before the restart isn't shown again.").toBeLessThanOrEqual(1)
    const texts = historyTexts(playhouse, taskID)
    expect(texts.filter(text => text === 'Released the OpenCode turn.').length, JSON.stringify(texts)).toBe(1)
    expect(texts.filter(text => text === 'Holding the OpenCode turn.').length, JSON.stringify(texts)).toBe(1)
    expect(await until(() => logged('Released the OpenCode turn.'), 15_000), 'The reattached turn writes the rest of its messages when it finishes.').toBe(true)
    const waste = playhouse.cli('task', 'token-waste', taskID)
    expect((waste.agents ?? []).filter((entry: any) => entry.id === 'opencode').map((entry: any) => entry.requests),
      'The map holds the request before the restart and the one after it.').toEqual([2])
    expect(openCodeLaunches(executable).length, 'The next daemon reconnects to the same server instead of starting one.').toBe(launchesBefore)
    expect(await until(() => !openCodeServerTurns(playhouse).has(session), 15_000), 'The finished turn leaves no turn on its server.').toBe(true)
    expect(await until(() => !processIsAlive(agent), 30_000), 'The idle OpenCode server stops.').toBe(true)
    expect(await until(() => openCodeAgentManifest(playhouse) === undefined, 10_000), "The stopped server's manifest is removed.").toBe(true)
    await expect(page.getByTestId('model-picker-menu')).toHaveAttribute('aria-label', /Fixture Fast/, { timeout: 15000 })
    await attachScreenshot(page, RESTART, 'opencode-12-after-restart')
  } finally {
    writeFileSync(executable + '.hold-release', '')
  }
})

const HELD = 'test_opencode_turn_held_elsewhere_at_restart_is_followed_later'

// case-contract: test_opencode_turn_held_elsewhere_at_restart_is_followed_later | An OpenCode turn whose reservation another process still holds when the next daemon starts keeps its turn record on the shared server through that daemon's startup scan, so the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. Once the reservation is free, the next schedule tick follows the turn on the same server, and the answer OpenCode gives afterwards is recorded exactly once, without repeating what was recorded before; the task then leaves In Progress and its turn is no longer recorded on the server.
test('test_opencode_turn_held_elsewhere_at_restart_is_followed_later', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-reattach-held')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createOpenCodeTask(playhouse, 'OpenCode turn held elsewhere', [playhouse.repository('primary')])
  await expect(card(page, 'OpenCode turn held elsewhere')).toBeVisible({ timeout: 10_000 })
  await openTaskFromAnywhere(page, 'OpenCode turn held elsewhere')
  await sendFromComposer(page, '[[hold]] [[step]] [[partial]] Keep working while another process holds the turn.')
  // Taken once the turn runs, as natively: a waiter armed earlier could take the free lock first.
  let holder: ReturnType<typeof conversationTurnLockWaiter> | undefined
  try {
    await expect.poll(() => existsSync(executable + '.hold-ready'), { timeout: 20_000, message: 'The fixture holds the turn.' }).toBe(true)
    await expect(transcriptMessage(page, 'Holding the OpenCode turn.')).toBeAttached({ timeout: 10_000 })
    const session: string = playhouse.cli('task', 'get', taskID).openCodeSessionID
    expect(session).toBeTruthy()
    expect(await until(() => openCodeServerTurns(playhouse).has(session), 15_000), 'The running turn is recorded on its server.').toBe(true)
    const launchesBefore = openCodeLaunches(executable).length

    holder = conversationTurnLockWaiter(playhouse.dataDirectory, taskID)
    await killDaemon(playhouse)
    app = await playhouse.launch()
    page = await app.firstWindow()
    await openTaskFromAnywhere(page, 'OpenCode turn held elsewhere')
    expect(await holder.waitUntilHeld(10_000), "The test holds the turn's reservation once the daemon is gone.").toBe(true)
    expect(await waitForStatus(playhouse, taskID, 'In Progress')).toBe(true)
    expect(openCodeServerTurns(playhouse).has(session), 'The scan keeps the turn record of a turn another process holds.').toBe(true)
    playhouse.cli('schedule', 'tick')
    expect(openCodeServerTurns(playhouse).has(session), "A tick doesn't take a turn another process still holds.").toBe(true)
    expect(await waitForStatus(playhouse, taskID, 'In Progress')).toBe(true)
    await attachScreenshot(page, HELD, 'opencode-held-elsewhere-1-in-progress-while-held')

    await holder.release()
    playhouse.cli('schedule', 'tick')
    writeFileSync(executable + '.hold-release', '')
    await expect(transcriptMessage(page, 'Released the OpenCode turn.'), 'The window shows the answer given after the tick followed the turn.')
      .toBeAttached({ timeout: 30_000 })
    expect(await until(() => playhouse.cli('task', 'get', taskID).status !== 'In Progress', 30_000, 250), 'The task leaves In Progress.').toBe(true)
    if (await disclosure(page).count()) expect(await expandActivityDetails(page), "The settled turn's work opens.").toBe(true)
    expect(await transcriptMessages(page, 'Released the OpenCode turn.'), 'The answer given after the tick appears once in the window.').toBe(1)
    expect(await transcriptMessages(page, 'Holding the OpenCode turn.'), "What OpenCode wrote before the restart isn't shown again.").toBeLessThanOrEqual(1)
    await expect(page.getByTestId('model-picker-menu')).toHaveAttribute('aria-label', /Fixture Fast/, { timeout: 15000 })
    await attachScreenshot(page, HELD, 'opencode-held-elsewhere-2-followed-and-settled')
    const texts = historyTexts(playhouse, taskID)
    expect(texts).not.toContain("Released the")
    expect(texts.filter(text => text === 'Released the OpenCode turn.').length, JSON.stringify(texts)).toBe(1)
    expect(texts.filter(text => text === 'Holding the OpenCode turn.').length, JSON.stringify(texts)).toBe(1)
    expect(openCodeLaunches(executable).length, 'The tick follows the turn on the same server instead of starting one.').toBe(launchesBefore)
    expect(await until(() => !openCodeServerTurns(playhouse).has(session), 15_000), 'The finished turn is no longer recorded on its server.').toBe(true)
  } finally {
    await holder?.release()
    writeFileSync(executable + '.hold-release', '')
    rmSync(executable + '.hold-ready', { force: true })
  }
})

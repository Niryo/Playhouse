import { spawnSync } from 'node:child_process'
import { rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, test } from './support/playhouse'
import { attachSettings, closeSettings, fieldInput, openSettings, replaceFieldText, settingsPage } from './support/settings'
import { clickStop, conversationExecute, conversationRows, openTask, returnToBoard, rowEdges } from './support/transcript'
import { fixtureHistory, transcriptMessage, visibleText } from './support/transcript-live'
import { sqlQuote } from './support/transcript-history'
import { touch, waitForFile } from './support/transcript-tools'
import {
  agentIsAlive, agentManifest, compactionRows, createTask, daemonPID, historyMessages, killDaemon, pidIsRunning, taskStatus
} from './support/transcript-turns'

/**
 * Claude context compaction: Claude Code's native auto-compaction always left on, Playhouse's
 * warm-idle /compact before the cache expires, and each compaction shown as exactly one row
 * where it happened, across a daemon restart, a stop and a lost agent.
 *
 * The window sends from the composer and stops with its Stop button where the native cases do;
 * where they send with runCLI, the CLI sends here too. Compaction details are read in the Token
 * Stats modal and the compaction settings changed on the Settings page, as natively.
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

const rowsSelector = '[data-testid^="context-compaction-row-"]'

const WARM = 'test_claude_native_auto_compaction_and_warm_idle'

// case-contract: test_claude_native_auto_compaction_and_warm_idle | Claude task launches never set CLAUDE_CODE_AUTO_COMPACT_WINDOW or any other value that shrinks or disables Claude Code's native auto-compaction, whether Playhouse's compaction triggers are on or off, and the settings no longer have a threshold: a threshold saved by an earlier build is ignored and settings load with their other values, the CLI rejects --threshold and saved settings stay unchanged. For an In Progress Claude task whose fixture session has 180,000 context tokens and has been idle 51 minutes, a scheduler tick runs one warm-idle /compact before the cache expires, records its trigger and before/after sizes in token usage, and a second tick does not compact again. Maintenance API token usage contributes to the task total. The conversation labels the maintenance activity as automatic without adding an empty assistant turn. Claude Code's own auto-compaction at its native window emits a provider auto-compaction boundary visible in the conversation and labelled Provider auto-compaction in Token Stats. The settings window shows and saves the enabled toggle, idle wait and minimum context with no threshold field, and its invalid-value alert leaves the saved value unchanged; negative and malformed integers are rejected without changing saved settings. Idle checks skip Done and Backlog tasks, contexts below the minimum, pending user-input requests, an active Claude turn, and an outstanding background task; eligible In Progress, Waiting Response, and Review tasks compact.
test('test_claude_native_auto_compaction_and_warm_idle', async ({ playhouse }) => {
  test.setTimeout(420_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-auto-compaction')
  const environment = {
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable,
    CLAUDE_CONFIG_DIR: join(playhouse.dataDirectory, 'claude-config'),
    PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME: '1'
  }
  Object.assign(playhouse.env, environment)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const cli = (...args: string[]) => playhouse.cliWith(environment, ...args)
  const compactions = (taskID: string): any[] => playhouse.cli('task', 'token-usage', taskID).contextCompactions ?? []
  const turns = (): any[] => fixtureHistory(executable).turns

  // Earlier builds saved a threshold; it must not break or leak into the loaded settings. The
  // profile's preferences are the suite PLAYHOUSE_E2E_DEFAULTS_SUITE names, as the native case's are.
  if (process.platform === 'darwin') {
    const legacy = spawnSync('/usr/bin/defaults', ['write', playhouse.env.PLAYHOUSE_E2E_DEFAULTS_SUITE!, 'autoCompactionThresholdTokens', '-int', '100000'], { encoding: 'utf8' })
    expect(legacy.status, `The earlier build's threshold should be saved before settings load: ${legacy.stderr}`).toBe(0)
  }
  expect(playhouse.cli('settings', 'get').autoCompaction, 'A saved threshold from an earlier build is ignored.')
    .toEqual({ enabled: true, idleMinutes: 50, minimumTokens: 150000 })
  const taskID = createTask(playhouse, 'Warm compaction', '--root', playhouse.repository('primary'), '--provider', 'claude')
  await expect(card(page, 'Warm compaction')).toBeVisible({ timeout: 10_000 })
  cli('conversation', 'send', taskID, '--message', 'Hello.')
  const firstTurn = turns()[0]
  expect(firstTurn, 'The fixture recorded the first turn.').toBeTruthy()
  expect(firstTurn.autoCompactWindow ?? null, 'Claude Code must keep its native auto-compact window.').toBeNull()
  expect(firstTurn.autoCompactOverrides, "Nothing at launch may shrink or disable Claude Code's native auto-compaction.").toEqual({})
  const rejected = playhouse.cliFailure('settings', 'set-auto-compaction', '--threshold', '200000')
  expect(rejected.status).toBe(2)
  expect(rejected.code).toBe('invalid_argument')
  const saved = playhouse.cli('settings', 'get').autoCompaction
  expect(saved.thresholdTokens, 'The settings no longer have a threshold.').toBeUndefined()
  expect(saved.idleMinutes).toBe(50)
  cli('conversation', 'send', taskID, '--message', 'fill context to 180000 tokens 51 minutes ago')
  playhouse.cli('task', 'prompt', taskID, '--text', 'Fixture task description.', '--status', 'In Progress')
  expect(taskStatus(playhouse, taskID)).toBe('In Progress')
  const beforeUsage = Number(playhouse.cli('task', 'token-usage', taskID).totalTokens)
  cli('schedule', 'tick')
  const usage = playhouse.cli('task', 'token-usage', taskID)
  expect(Number(usage.totalTokens ?? 0) - beforeUsage).toBe(180060)
  expect(usage.contextCompactions?.length).toBe(1)
  expect(usage.contextCompactions?.[0]?.trigger).toBe('warm-idle')
  expect(usage.contextCompactions?.[0]?.preTokens).toBe(180000)
  expect(usage.contextCompactions?.[0]?.postTokens).toBe(6000)
  expect(historyMessages(playhouse, taskID).some(message => message.role === 'assistant' && !String(message.text ?? '').trim()),
    'A maintenance compaction must not leave an empty assistant turn.').toBe(false)
  cli('schedule', 'tick')
  expect(compactions(taskID).length).toBe(1)

  await openTask(page, 'Warm compaction', { promptCleared: false })
  const automaticActivity = page.locator(`${rowsSelector}[aria-label*="Context compacted automatically"]`).first()
  await expect(automaticActivity, 'The maintenance turn should have a labelled timeline activity.').toBeAttached({ timeout: 10_000 })
  await attachScreenshot(page, WARM, 'Warm idle compaction is labelled in the conversation')
  await attachElementScreenshot(automaticActivity, WARM, 'Automatic compaction timeline row')
  await returnToBoard(page)
  await page.getByTestId(`task-token-usage-counter-${taskID}`).click()
  const compactionStat = page.getByTestId('token-stats-compaction-0')
  await expect(compactionStat, 'Token Stats should expose the warm-idle trigger and context sizes.').toBeVisible({ timeout: 10_000 })
  await expect(compactionStat).toContainText('Idle, before the cache expired')
  await attachScreenshot(page, WARM, 'Token Stats lists the warm-idle compaction')
  await attachElementScreenshot(compactionStat, WARM, 'Token Stats shows the warm-idle compaction trigger')
  await page.getByTestId('close-token-stats-button').click()
  await expect(compactionStat).toHaveCount(0, { timeout: 5_000 })

  // The Settings page's compaction section: the toggle, idle wait and minimum context, no threshold.
  const settings = await openSettings(app, page)
  for (const identifier of ['auto-compaction-enabled-toggle', 'auto-compaction-idle-minutes-field', 'auto-compaction-minimum-field']) {
    await expect(settings.getByTestId(identifier), `Settings should show ${identifier}.`).toBeVisible({ timeout: 5_000 })
  }
  await expect(settings.getByTestId('auto-compaction-threshold-field'),
    "Settings must not offer a compaction threshold; each provider's native auto-compaction decides.").toHaveCount(0)
  const triggersToggle = settings.getByTestId('auto-compaction-enabled-toggle')
  await expect(triggersToggle).toHaveAttribute('aria-checked', 'true')
  await expect(triggersToggle, "The toggle should name only Playhouse's own compaction triggers.").toContainText('Playhouse compaction triggers')
  await expect(fieldInput(settings, 'auto-compaction-idle-minutes-field')).toHaveValue('50')
  await expect(fieldInput(settings, 'auto-compaction-minimum-field')).toHaveValue('150,000')
  const nativeExplanation = settingsPage(settings).getByText('always auto-compact a full context themselves', { exact: false })
  await expect(nativeExplanation, 'Settings should explain that native provider auto-compaction stays on.').toHaveCount(1)
  await fieldInput(settings, 'auto-compaction-minimum-field').scrollIntoViewIfNeeded()
  await expect(nativeExplanation, 'The native auto-compaction explanation should be on screen for its screenshot.').toBeInViewport({ ratio: 1 })
  await nativeExplanation.click({ trial: true, timeout: 5_000 })
  await attachSettings(app, settings, WARM, 'Context compaction settings without a threshold')
  await attachSettings(app, settings, WARM, 'Native auto-compaction stays on explanation', nativeExplanation)
  await closeSettings(app, settings)

  playhouse.cli('settings', 'set-auto-compaction', '--enabled', 'false')
  const disabledTask = createTask(playhouse, 'Compaction disabled', '--root', playhouse.repository('primary'), '--provider', 'claude')
  cli('conversation', 'send', disabledTask, '--message', 'Hello.')
  const disabledTurn = turns().at(-1)
  expect(disabledTurn?.autoCompactWindow ?? null, "Disabling Playhouse's triggers must not set Claude's auto-compact window.").toBeNull()
  expect(disabledTurn?.autoCompactOverrides, "Disabling Playhouse's triggers must not turn off Claude Code's native auto-compaction.").toEqual({})

  playhouse.cli('settings', 'set-auto-compaction', '--enabled', 'true')
  const nativeTask = createTask(playhouse, 'Native compaction', '--root', playhouse.repository('primary'), '--provider', 'claude')
  cli('conversation', 'send', nativeTask, '--message', 'Hello.')
  cli('conversation', 'send', nativeTask, '--message', 'fill context to 210000 tokens')
  const nativeUsage = compactions(nativeTask)
  expect(nativeUsage.at(-1)?.trigger).toBe('threshold')
  expect(nativeUsage.at(-1)?.preTokens).toBe(210000)
  await openTask(page, 'Native compaction')
  const nativeRow = page.locator(`${rowsSelector}[aria-label*="Context compacted automatically"]`).first()
  await expect(nativeRow, "Claude Code's native auto-compaction boundary should be visible as automatic compaction.").toBeAttached({ timeout: 10_000 })
  expect(await nativeRow.getAttribute('aria-label'), "The row should credit the provider's own auto-compaction.").toContain('Provider auto-compaction')
  await attachScreenshot(page, WARM, 'Claude native auto-compaction in the conversation')
  await attachElementScreenshot(nativeRow, WARM, 'Claude native auto-compaction row')
  await returnToBoard(page)
  await page.getByTestId(`task-token-usage-counter-${nativeTask}`).click()
  const nativeStat = page.getByTestId('token-stats-compaction-0')
  await expect(nativeStat).toBeVisible({ timeout: 10_000 })
  await expect(nativeStat, "Token Stats labels the provider's own auto-compaction.").toContainText('Provider auto-compaction')
  await attachScreenshot(page, WARM, 'Token Stats records provider auto-compaction')
  await attachElementScreenshot(nativeStat, WARM, 'Token Stats shows provider auto-compaction')
  await page.getByTestId('close-token-stats-button').click()
  await expect(nativeStat).toHaveCount(0, { timeout: 5_000 })

  // The visible toggle and fields save through the shared settings manager; rejected values don't.
  const compactionSettings = () => playhouse.cli('settings', 'get').autoCompaction
  const compactionPage = await openSettings(app, page)
  const enabled = compactionPage.getByTestId('auto-compaction-enabled-toggle')
  await enabled.click()
  await expect.poll(() => compactionSettings().enabled, { timeout: 10_000, message: 'The visible toggle should disable automatic compaction in persisted settings.' }).toBe(false)
  await enabled.click()
  await expect.poll(() => compactionSettings().enabled, { timeout: 10_000 }).toBe(true)
  await replaceFieldText(compactionPage, 'auto-compaction-idle-minutes-field', '49')
  await compactionPage.keyboard.press('Enter')
  await replaceFieldText(compactionPage, 'auto-compaction-minimum-field', '160000')
  await compactionPage.keyboard.press('Enter')
  await expect.poll(() => {
    const compaction = compactionSettings()
    return compaction.idleMinutes === 49 && compaction.minimumTokens === 160000 && compaction.enabled === true
  }, { timeout: 10_000, message: 'The visible idle and minimum fields should persist through the shared settings manager.' }).toBe(true)
  playhouse.cli('settings', 'set-auto-compaction', '--idle-minutes', '50', '--minimum', '150000')
  await expect(fieldInput(compactionPage, 'auto-compaction-idle-minutes-field')).toHaveValue('50', { timeout: 5_000 })
  await replaceFieldText(compactionPage, 'auto-compaction-idle-minutes-field', '60')
  await compactionPage.keyboard.press('Enter')
  const settingsError = compactionPage.getByRole('alertdialog')
  await expect(settingsError, 'The settings form should report a rejected idle wait.').toBeVisible({ timeout: 5_000 })
  await expect(settingsError, 'The validation alert should identify the failed context compaction setting.').toContainText("Couldn't save")
  expect(compactionSettings().idleMinutes, 'A rejected visible value must leave persisted settings unchanged.').toBe(50)
  await attachSettings(app, compactionPage, WARM, 'Context compaction setting validation alert')
  await attachSettings(app, compactionPage, WARM, 'Invalid context compaction setting shows a save error', settingsError)
  await settingsError.getByRole('button', { name: 'OK' }).click()
  await expect(settingsError).toHaveCount(0, { timeout: 5_000 })
  for (const [identifier, invalid, key, expected] of [
    ['auto-compaction-minimum-field', '-100000', 'minimumTokens', 150000],
    ['auto-compaction-minimum-field', '200000x', 'minimumTokens', 150000],
    ['auto-compaction-idle-minutes-field', '5.5', 'idleMinutes', 50]
  ] as const) {
    await replaceFieldText(compactionPage, identifier, invalid)
    await compactionPage.keyboard.press('Enter')
    await expect(compactionPage.getByRole('alertdialog'), 'Malformed integer must show validation.').toBeVisible({ timeout: 5_000 })
    await compactionPage.getByRole('alertdialog').getByRole('button', { name: 'OK' }).click()
    await expect(compactionPage.getByRole('alertdialog')).toHaveCount(0, { timeout: 5_000 })
    expect(compactionSettings()[key]).toBe(expected)
  }
  await closeSettings(app, compactionPage)

  const makeIdleTask = (title: string, root?: string) =>
    root ? createTask(playhouse, title, '--provider', 'claude', '--root', root) : createTask(playhouse, title, '--provider', 'claude')
  const backlogTask = makeIdleTask('Backlog compaction', playhouse.repository('primary'))
  cli('conversation', 'send', backlogTask, '--message', 'Hello.')
  cli('conversation', 'send', backlogTask, '--message', 'fill context to 180000 tokens 51 minutes ago')
  playhouse.cli('task', 'prompt', backlogTask, '--text', 'Saved in Backlog', '--status', 'Backlog')
  cli('schedule', 'tick')
  expect(taskStatus(playhouse, backlogTask)).toBe('Backlog')
  expect(compactions(backlogTask)).toEqual([])

  const pendingTask = makeIdleTask('Pending question compaction', playhouse.repository('primary'))
  cli('conversation', 'send', pendingTask, '--message', 'finish while a structured question remains pending; fill context to 180000 tokens 51 minutes ago')
  expect(cli('conversation', 'history', pendingTask).pendingUserInputRequest, 'The fixture must leave a real user-input request pending before the idle tick.').toBeTruthy()
  cli('schedule', 'tick')
  expect(cli('conversation', 'history', pendingTask).pendingUserInputRequest, 'The idle tick must preserve the pending user-input request.').toBeTruthy()
  expect(compactions(pendingTask)).toEqual([])

  const waitingTask = makeIdleTask('Waiting response compaction', playhouse.repository('primary'))
  cli('conversation', 'send', waitingTask, '--message', 'Hello.')
  cli('conversation', 'send', waitingTask, '--message', 'fill context to 180000 tokens 51 minutes ago')
  expect(taskStatus(playhouse, waitingTask)).toBe('Waiting Response')
  cli('schedule', 'tick')
  expect(compactions(waitingTask)[0]?.trigger).toBe('warm-idle')

  const reviewTask = makeIdleTask('Review compaction', playhouse.repository('custom'))
  cli('conversation', 'send', reviewTask, '--message', 'Hello.')
  cli('conversation', 'send', reviewTask, '--message', 'fill context to 180000 tokens 51 minutes ago')
  playhouse.cli('task', 'move', reviewTask, 'Review')
  expect(taskStatus(playhouse, reviewTask)).toBe('Review')
  cli('schedule', 'tick')
  expect(compactions(reviewTask)[0]?.trigger).toBe('warm-idle')

  const smallTask = makeIdleTask('Small context compaction', playhouse.repository('primary'))
  cli('conversation', 'send', smallTask, '--message', 'Hello.')
  cli('conversation', 'send', smallTask, '--message', 'fill context to 100000 tokens 51 minutes ago')
  cli('schedule', 'tick')
  expect(compactions(smallTask)).toEqual([])

  const doneTask = makeIdleTask('Done compaction', playhouse.repository('custom'))
  cli('conversation', 'send', doneTask, '--message', 'Hello.')
  cli('conversation', 'send', doneTask, '--message', 'fill context to 180000 tokens 51 minutes ago')
  playhouse.cli('task', 'move', doneTask, 'Review')
  playhouse.cli('task', 'move', doneTask, 'Done')
  cli('schedule', 'tick')
  expect(taskStatus(playhouse, doneTask)).toBe('Done')
  expect(compactions(doneTask)).toEqual([])

  const backgroundTask = makeIdleTask('Background task compaction', playhouse.repository('primary'))
  cli('conversation', 'send', backgroundTask, '--message', 'Hello.')
  const backgroundReady = `${executable}.compaction-background-ready`, backgroundRelease = `${executable}.compaction-background-release`
  rmSync(backgroundReady, { force: true })
  rmSync(backgroundRelease, { force: true })
  const background = playhouse.startCLI(environment, 'conversation', 'send', backgroundTask, '--message', 'hold background task for compaction; fill context to 180000 tokens 51 minutes ago')
  try {
    await waitForFile(backgroundReady, 15_000, 'Claude should report the outstanding background task before the scheduler tick.')
    cli('schedule', 'tick')
    expect(compactions(backgroundTask)).toEqual([])
  } finally {
    writeFileSync(backgroundRelease, '')
  }
  expect((await background.finish(45_000)).status, 'The background turn should finish successfully.').toBe(0)

  const busyTask = makeIdleTask('Busy compaction', playhouse.repository('primary'))
  cli('conversation', 'send', busyTask, '--message', 'Hello.')
  cli('conversation', 'send', busyTask, '--message', 'fill context to 180000 tokens 51 minutes ago')
  const readyPath = `${executable}.concurrent-turn-ready`, releasePath = `${executable}.concurrent-turn-release`
  rmSync(readyPath, { force: true })
  rmSync(releasePath, { force: true })
  const busy = playhouse.startCLI(environment, 'conversation', 'send', busyTask, '--message', 'hold-claude-turn-for-concurrency')
  try {
    await waitForFile(readyPath, 15_000, 'The Claude provider turn should be active before scheduler evaluation.')
    cli('schedule', 'tick')
    expect(compactions(busyTask)).toEqual([])
  } finally {
    writeFileSync(releasePath, '')
  }
  expect((await busy.finish(45_000)).status, 'The held provider turn should finish successfully.').toBe(0)
})

const ONE_ROW = 'test_claude_compaction_shows_one_row'

// case-contract: test_claude_compaction_shows_one_row | A Claude compaction is one conversation row. A provider auto-compaction whose start Claude Code reports twice under different ids before its boundary leaves exactly one completed compaction row in the latest turn's history, with no row still in progress. A compaction that starts before the daemon is killed and ends after it, so its boundary reaches a daemon that never saw the row reported for its start, shows one in-progress row while the turn runs, before and after the restart, then one completed row with its context sizes as soon as the boundary arrives while the turn is still running, and records one compaction event. A long turn that compacts twice shows each compaction where it happened: the first after the text and tool call written before it and before the summary message Claude Code continues from, the second between the messages written after the first and its own summary, never stacked after the turn's last message. Compaction rows stored without the message they follow are placed the same way, by when each compaction finished. The row keeps the compaction's first reported start, across a daemon restart too, so its running time never restarts. A turn that is stopped during its compaction, or whose agent dies with the daemon, leaves one interrupted row titled Context compaction stopped, never a row still in progress.
test('test_claude_compaction_shows_one_row', async ({ playhouse }) => {
  test.setTimeout(420_000)
  const thresholdEnvironment = {
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: playhouse.claudeFixture('claude-fixture-ui-compaction-rows'),
    CLAUDE_CONFIG_DIR: join(playhouse.dataDirectory, 'claude-config')
  }
  // The window and the restart turns run in the reattach fixture, as the native case's private
  // service does; the earlier tasks' turns pass the compaction-rows fixture with each send.
  const executable = playhouse.claudeFixture('claude-fixture-reattach')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const send = (taskID: string, message: string) => playhouse.cliWith(thresholdEnvironment, 'conversation', 'send', taskID, '--message', message)

  const thresholdTaskID = createTask(playhouse, 'Repeated compaction start', '--root', playhouse.repository('primary'), '--provider', 'claude')
  send(thresholdTaskID, 'Hello.')
  send(thresholdTaskID, 'fill context to 210000 tokens')
  const thresholdRows = compactionRows(playhouse, thresholdTaskID)
  expect(thresholdRows.map(row => row.status), `The latest turn's compaction is one row: ${JSON.stringify(thresholdRows)}`).toEqual(['completed'])
  expect(thresholdRows[0]?.compaction?.preTokens).toBe(210000)
  expect(thresholdRows[0]?.compaction?.postTokens).toBe(6000)
  expect(playhouse.cli('task', 'token-usage', thresholdTaskID).contextCompactions?.length).toBe(1)

  // A long turn that compacts twice keeps each row where it happened, not stacked after its last
  // message. The second task's rows are stored the way rows recorded before they kept the message
  // they follow were.
  const longTurns: { title: string; firstRowID: string; secondRowID: string; answer: string }[] = []
  for (const title of ['Compaction mid turn', 'Stored compaction mid turn']) {
    const longTaskID = createTask(playhouse, title, '--root', playhouse.repository('primary'), '--provider', 'claude')
    send(longTaskID, 'compact twice mid turn')
    const longRows = compactionRows(playhouse, longTaskID)
    expect(longRows.map(row => row.status), `Each compaction of the turn is one row: ${JSON.stringify(longRows)}`).toEqual(['completed', 'completed'])
    const rowID = (preTokens: number) => {
      const id = longRows.find(row => row.compaction?.preTokens === preTokens)?.id
      expect(id, `A compaction from ${preTokens} tokens is recorded.`).toBeTruthy()
      return id as string
    }
    const answer = historyMessages(playhouse, longTaskID).filter(message => message.role === 'assistant' && message.phase === 'final_answer').at(-1)?.text
    expect(answer, 'The turn ends with an answer.').toBeTruthy()
    longTurns.push({ title, firstRowID: rowID(170000), secondRowID: rowID(168000), answer })
  }
  const storedTaskID = conversationRows(playhouse, `SELECT DISTINCT task_id FROM conversation_activities WHERE id = ${sqlQuote(longTurns[1].firstRowID)}`)[0]?.[0]
  expect(storedTaskID).toBeTruthy()
  let strippedRows = 0
  for (const [turnID, rowID, payload] of conversationRows(playhouse, `SELECT turn_id, id, payload FROM conversation_activities WHERE task_id = ${sqlQuote(storedTaskID!)}`)) {
    if (!turnID || !rowID || !payload) continue
    const activity = JSON.parse(payload)
    if (activity.isContextCompaction !== true) continue
    expect(activity.afterMessageID, 'A new compaction row records the message it follows.').toBeDefined()
    delete activity.afterMessageID
    strippedRows++
    conversationExecute(playhouse, `UPDATE conversation_activities SET payload = ${sqlQuote(JSON.stringify(activity))}
      WHERE task_id = ${sqlQuote(storedTaskID!)} AND turn_id = ${sqlQuote(turnID)} AND id = ${sqlQuote(rowID)}`)
  }
  expect(strippedRows).toBe(2)

  const taskID = createTask(playhouse, 'Compaction across a restart', '--root', playhouse.repository('primary'), '--provider', 'claude')
  const app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  let visibleRows = page.locator(rowsSelector)
  let spinningRows = page.locator(`${rowsSelector}[aria-label*="In progress"]`)
  let stoppedRows = page.locator(`${rowsSelector}[aria-label*="Context compaction stopped"]`)
  const top = async (locator: ReturnType<typeof page.locator>) => (await locator.first().boundingBox())!.y
  await openTask(page, 'Repeated compaction start')
  await expect(visibleRows.first(), 'The threshold compaction is shown in the conversation.').toBeAttached({ timeout: 10_000 })
  await expect(visibleRows, "The latest turn's compaction is drawn once.").toHaveCount(1)
  await expect(spinningRows, 'No compaction row is left in progress.').toHaveCount(0)
  await attachScreenshot(page, ONE_ROW, 'compaction-rows-1-threshold-compaction-once')
  await attachElementScreenshot(visibleRows.first(), ONE_ROW, 'compaction-rows-1-threshold-row')

  await returnToBoard(page)
  for (const [index, longTurn] of longTurns.entries()) {
    await openTask(page, longTurn.title)
    const firstRow = page.getByTestId(`context-compaction-row-${longTurn.firstRowID}`)
    const secondRow = page.getByTestId(`context-compaction-row-${longTurn.secondRowID}`)
    const firstSummary = visibleText(page, 'Continued after the first compaction.')
    const secondSummary = visibleText(page, 'Continued after the second compaction.')
    await expect(secondSummary, `${longTurn.title}: the turn's messages after its compactions are shown.`).toBeAttached({ timeout: 10_000 })
    await expect(firstRow, `${longTurn.title}: both compactions of the turn are shown.`).toBeAttached({ timeout: 5_000 })
    await expect(secondRow).toBeAttached()
    await expect(visibleRows, `${longTurn.title}: each compaction of the turn is drawn once.`).toHaveCount(2)
    expect(await top(transcriptMessage(page, 'compact twice mid turn')), `${longTurn.title}: the first compaction follows the prompt.`).toBeLessThan(await top(firstRow))
    expect(await top(firstRow), `${longTurn.title}: the first compaction comes before the message it was summarized into.`).toBeLessThan(await top(firstSummary))
    expect(await top(firstSummary), `${longTurn.title}: the second compaction follows the messages written after the first one.`).toBeLessThan(await top(secondRow))
    expect(await top(secondRow), `${longTurn.title}: the second compaction comes before the message it was summarized into.`).toBeLessThan(await top(secondSummary))
    // The text and tool calls written before each compaction are the finished turn's progress,
    // folded into its activity disclosure; the history order the CLI asserts places each row after them.
    await expect(transcriptMessage(page, longTurn.answer), `${longTurn.title}: the turn's answer is shown.`).toBeAttached({ timeout: 5_000 })
    expect(await top(secondSummary), `${longTurn.title}: the turn's answer follows its compactions instead of the compactions stacking after it.`)
      .toBeLessThan(await top(transcriptMessage(page, longTurn.answer)))
    await attachScreenshot(page, ONE_ROW, index === 0 ? 'compaction-rows-2-compactions-in-turn-order' : 'compaction-rows-2-stored-compactions-in-turn-order')
    await returnToBoard(page)
  }

  await openTask(page, 'Compaction across a restart')
  touch(`${executable}.reattach-compact`)
  // The fixture holds the turn; the window's send follows it onto the next daemon when this one dies.
  await sendFromComposer(page, 'Compact across a restart.')
  await waitForFile(`${executable}.reattach-ready`, 20_000, 'The reattach fixture holds the turn.')
  await expect(spinningRows.first(), 'The compaction start shows a compacting row.').toBeAttached({ timeout: 15_000 })
  await expect.poll(() => compactionRows(playhouse, taskID).map(row => row.status), { timeout: 15_000, message: 'The compaction start is recorded once before the restart.' })
    .toEqual(['inProgress'])
  await expect(visibleRows, 'The running compaction is drawn once.').toHaveCount(1)
  // With the compaction the turn's only activity, the turn shows only Thinking (activityList), not an empty Working for.
  await expect(page.getByTestId('codex-activity-thinking'), 'A compacting turn with nothing else to list shows Thinking.').toBeAttached({ timeout: 10_000 })
  await expect(page.getByTestId('codex-working-duration'), 'A compacting turn shows no empty Working for.').toHaveCount(0)
  const originalRow = compactionRows(playhouse, taskID)[0]
  const start = Date.parse(originalRow.startedAt)
  expect(Number.isFinite(start), 'The compaction row records when it started.').toBe(true)
  let elapsed = page.getByTestId(`context-compaction-elapsed-${originalRow.id}`)
  const elapsedSeconds = async (): Promise<number | undefined> => {
    if (!(await elapsed.count())) return undefined
    const parts = ((await elapsed.first().innerText()).match(/\d+/g) ?? []).map(Number)
    if (!parts.length) return undefined
    return parts.length === 2 ? parts[0] * 60 + parts[1] : parts[parts.length - 1]
  }
  await expect.poll(async () => (await elapsedSeconds()) ?? 0, { timeout: 10_000, message: 'The timer advances before the restart.' }).toBeGreaterThanOrEqual(4)
  const before = page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'Before restart.' })
  await expect(before).toBeVisible()
  const [text, compacting] = await rowEdges(page, [before, spinningRows.first()], 'while compacting')
  expect(text.top, 'What Claude wrote before compacting stays above the row.').toBeLessThan(compacting.top)
  await expect(page.getByTestId('codex-activity-thinking').locator('[data-atom="Spinner"]')).toBeVisible()
  await attachScreenshot(page, ONE_ROW, 'compaction-rows-3-compacting-before-restart')
  await attachElementScreenshot(spinningRows.first(), ONE_ROW, 'compaction-rows-3-compacting-row')

  await killDaemon(playhouse)
  async function reopenCompaction() {
    page = await (await playhouse.launch()).firstWindow()
    await openTask(page, 'Compaction across a restart')
    visibleRows = page.locator(rowsSelector)
    spinningRows = page.locator(`${rowsSelector}[aria-label*="In progress"]`)
    stoppedRows = page.locator(`${rowsSelector}[aria-label*="Context compaction stopped"]`)
    elapsed = page.getByTestId(`context-compaction-elapsed-${originalRow.id}`)
  }
  await reopenCompaction()
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 30_000 }).toBe('In Progress')
  expect(compactionRows(playhouse, taskID).map(row => row.status), 'While the turn runs, its compaction is one in-progress row.').toEqual(['inProgress'])
  await returnToBoard(page)
  await openTask(page, 'Compaction across a restart')
  await expect(spinningRows.first(), 'The reopened transcript still shows the compacting row.').toBeAttached({ timeout: 10_000 })
  await expect(visibleRows, 'The reconnected window draws the running compaction once.').toHaveCount(1)
  await expect(spinningRows).toHaveCount(1)
  await expect.poll(async () => {
    const seconds = await elapsedSeconds()
    return seconds !== undefined && seconds >= 4 && Math.abs((Date.now() - start) / 1000 - seconds) < 2
  }, { timeout: 15_000, message: 'The timer still counts from the original start after reconnecting.' }).toBe(true)
  await attachScreenshot(page, ONE_ROW, 'Compaction timer continued after daemon restart')
  await attachElementScreenshot(spinningRows.first(), ONE_ROW, 'Elapsed timer after daemon restart')
  // Only the next daemon reads the boundary; the turn keeps running after it.
  touch(`${executable}.reattach-compact-end`)
  // The turn holds until its release, so only the streamed boundary can end the row here.
  await expect(spinningRows, 'The boundary ends the live compacting row.').toHaveCount(0, { timeout: 20_000 })
  expect(taskStatus(playhouse, taskID), 'The turn is still running after the boundary.').toBe('In Progress')
  await expect(visibleRows, 'The live window shows the compaction as one row after its boundary.').toHaveCount(1)
  await attachScreenshot(page, ONE_ROW, 'compaction-rows-4-completed-while-running')
  await attachElementScreenshot(visibleRows.first(), ONE_ROW, 'compaction-rows-4-completed-row')
  touch(`${executable}.reattach-release`)
  await expect(transcriptMessage(page, 'After restart.'), 'The window streams the end of the reattached turn.').toBeAttached({ timeout: 20_000 })
  // The turn end reloads the transcript, which gives the answer its history id; wait for that id first.
  let answerID: string | undefined
  await expect.poll(() => {
    answerID = historyMessages(playhouse, taskID).filter(message => String(message.text ?? '').includes('After restart.')).at(-1)?.id
    return !!answerID
  }, { timeout: 20_000, message: "The reattached turn's answer should be stored." }).toBe(true)
  await expect(page.locator(`[data-testid^="assistant-message-${answerID}"]`).first(), 'The window should reload the finished turn from history.').toBeAttached({ timeout: 20_000 })
  // The turn end can reload it more than once, so count after the reloads settle.
  await expect.poll(() => visibleRows.count(), { timeout: 10_000, message: 'The finished turn keeps its compaction row.' }).toBeGreaterThanOrEqual(1)
  await page.waitForTimeout(1_000)
  await expect(visibleRows, 'The finished turn still shows the compaction once.').toHaveCount(1, { timeout: 10_000 })
  await expect(spinningRows).toHaveCount(0)
  const rows = compactionRows(playhouse, taskID)
  expect(rows.map(row => row.status), `No compaction row is left spinning: ${JSON.stringify(rows)}`).toEqual(['completed'])
  expect(rows[0]?.compaction?.preTokens).toBe(190000)
  expect(rows[0]?.compaction?.postTokens).toBe(6000)
  expect(playhouse.cli('task', 'token-usage', taskID).contextCompactions?.length, 'The compaction is recorded once.').toBe(1)

  // A turn stopped during its compaction never reports that compaction's end, so the row ends with the turn.
  touch(`${executable}.reattach-compact`)
  await sendFromComposer(page, 'Compact until stopped.')
  await expect(spinningRows.first(), 'The second turn is compacting.').toBeAttached({ timeout: 20_000 })
  await clickStop(page.getByTestId('pause-response-button'))
  await expect(spinningRows, 'No row keeps compacting once its turn stopped.').toHaveCount(0, { timeout: 20_000 })
  await expect(stoppedRows.first(), 'The row says that the compaction stopped.').toBeAttached({ timeout: 10_000 })
  expect(compactionRows(playhouse, taskID).map(row => row.status).at(-1)).toBe('interrupted')
  await attachScreenshot(page, ONE_ROW, 'compaction-rows-5-stopped-during-compaction')
  await attachElementScreenshot(stoppedRows.first(), ONE_ROW, 'Stopped compaction row')

  touch(`${executable}.reattach-compact`)
  await sendFromComposer(page, 'Compact until the agent is lost.')
  await expect(spinningRows.first()).toBeAttached({ timeout: 20_000 })
  const agent = agentManifest(playhouse, 'claude')?.manifest.process
  expect(agent, 'The running Claude agent recorded its manifest.').toBeTruthy()
  const agentPID = Number(agent.pid)
  expect(agentIsAlive(playhouse, agent)).toBe(true)
  const daemon = daemonPID(playhouse)
  process.kill(daemon, 'SIGSTOP')
  let agentKilled = true
  try { process.kill(agentPID, 'SIGKILL') } catch { agentKilled = false }
  process.kill(daemon, 'SIGKILL')
  expect(agentKilled).toBe(true)
  await expect.poll(() => pidIsRunning(daemon), { timeout: 10_000, message: 'The killed app should exit.' }).toBe(false)
  await reopenCompaction()
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 30_000 }).toBe('Waiting Response')
  await expect.poll(async () => (await spinningRows.count()) === 0 && (await stoppedRows.count()) === 2, { timeout: 20_000 }).toBe(true)
  await attachScreenshot(page, ONE_ROW, 'Compaction stopped after losing its agent')
  await attachElementScreenshot(stoppedRows.nth(1), ONE_ROW, 'Compaction row after agent loss')
})

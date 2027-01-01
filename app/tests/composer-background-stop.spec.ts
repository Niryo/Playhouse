import type { Page } from '@playwright/test'
import { readFileSync, rmSync, writeFileSync } from 'node:fs'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { clickStop, openTask } from './support/transcript'
import { exists, waitForFile } from './support/transcript-tools'
import { taskRecord } from './support/transcript-turns'
import { agentIsAlive, agentManifests } from './support/transcript-resume'

/**
 * Stop with background work (Electron 09): a Claude turn whose tool started a child process asks
 * before stopping. Port of PlayhouseUITests+Cases11.test_claude_confirms_stop_of_background_process
 * with the same Claude fixture by executable name (claude-fixture-ui) and the same CLI/process checks.
 */

const composer = (page: Page) => page.getByTestId('message-composer')

/** Types into the composer after focusing it (composer.click(); composer.typeText). */
async function typeInComposer(page: Page, text: string) {
  await composer(page).click()
  await page.keyboard.type(text)
}

/** kill(pid, 0) == 0: the process exists (EPERM still means it exists). */
function processIsAlive(pid: number): boolean {
  try { process.kill(pid, 0); return true } catch (error) { return (error as NodeJS.ErrnoException).code === 'EPERM' }
}

/**
 * app.sheets.containing(.staticText, identifier: "Stop background work?"): the window's alert
 * dialog titled "Stop background work?" (Alert.svelte, a bits-ui AlertDialog labelled by its title).
 */
const backgroundWorkConfirmation = (page: Page) => page.getByRole('alertdialog', { name: 'Stop background work?' })

const CASE = 'test_claude_confirms_stop_of_background_process'

/** assertMenuRowsUnique: every row of the open provider menu has its own identifier and title. */
async function expectMenuRowsUnique(page: Page) {
  const rows = await page.getByRole('menu').locator('[role^="menuitem"]').evaluateAll(items => items.map(item =>
    ({ id: item.getAttribute('data-testid') ?? '', title: item.textContent?.trim() ?? '' })))
  expect(rows.length, 'The menu lists its providers.').toBeGreaterThan(1)
  expect(rows.every(row => row.id && row.title), `Every row is named: ${JSON.stringify(rows)}`).toBe(true)
  expect(new Set(rows.map(row => row.id)).size, `Each row is listed once: ${JSON.stringify(rows)}`).toBe(rows.length)
  expect(new Set(rows.map(row => row.title)).size, `Each row is titled once: ${JSON.stringify(rows)}`).toBe(rows.length)
}

// case-contract: test_claude_confirms_stop_of_background_process | Stopping a Claude turn with a running background process asks for confirmation. Declining keeps the turn and its process alive. Confirming stops the turn and kills its child even when the child is in a separate process group. A provider switch can then be saved, and a fresh task read keeps the selected provider and Waiting Response status.
test('test_claude_confirms_stop_of_background_process', async ({ playhouse }) => {
  test.setTimeout(120_000)
  const title = 'Claude background stop'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  expect(taskID, 'The CLI should create the Claude task.').toBeTruthy()
  const executable = playhouse.claudeFixture('claude-fixture-ui')
  const childMarker = `${executable}.stop-child`
  const ready = `${executable}.interrupt-ready`, release = `${executable}.interrupt-release`
  // Earlier cases share this fixture: a leftover marker would point at another case's child or hold.
  for (const path of [childMarker, ready, `${executable}.interrupt-received`, release, `${executable}.stop-ack-only`]) rmSync(path, { force: true })
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable

  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  let pid = 0
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold until stopped with a background process.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(childMarker, 15_000, 'The Claude turn should start its background child.')
    pid = Number.parseInt(readFileSync(childMarker, 'utf8').trim(), 10)
    expect(Number.isInteger(pid) && pid > 0, 'The fixture should record its child process ID.').toBe(true)

    const stop = page.getByTestId('pause-response-button')
    await expect(stop, 'Stop should be enabled while the turn runs.').toBeEnabled({ timeout: 5_000 })
    await clickStop(stop)
    const confirmation = backgroundWorkConfirmation(page)
    await expect(confirmation, 'Stopping a turn with background work should ask for confirmation.').toBeVisible({ timeout: 5_000 })
    await expect(confirmation.getByText('Stop background work?', { exact: true }), 'The confirmation shows its title.').toBeVisible()
    const keepRunning = confirmation.getByRole('button', { name: 'Keep Running', exact: true })
    const stopAll = confirmation.getByRole('button', { name: 'Stop All', exact: true })
    await expect(keepRunning).toHaveAttribute('data-testid', 'keep-background-work-button')
    await expect(stopAll).toHaveAttribute('data-testid', 'stop-background-work-button')
    await expect(keepRunning).toBeFocused()
    await expect(confirmation).toHaveCSS('text-align', 'start')
    // Opened with the pointer, the safe choice has the focus without a ring; moving with the keyboard draws it.
    await expect(keepRunning).toHaveCSS('outline-style', 'none')
    await page.keyboard.press('Shift+Tab')
    await expect(stopAll).toBeFocused()
    await expect(stopAll).toHaveCSS('outline-style', 'solid')
    await page.keyboard.press('Tab')
    await expect(keepRunning).toBeFocused()
    await expect(keepRunning).toHaveCSS('outline-style', 'solid')
    await expect(stopAll).toHaveCSS('background-color', /0\.24/)
    await expect(stopAll).toHaveCSS('color', 'rgb(255, 69, 58)')
    await expect(confirmation).toHaveCSS('width', '260px')
    await expect(confirmation).toHaveCSS('height', '188px')
    await expect(stopAll).toHaveCSS('border-radius', '20px')
    await page.keyboard.press('Escape')
    await expect(confirmation).toHaveCount(0)
    await clickStop(stop)
    await expect(keepRunning).toBeFocused()
    await page.keyboard.press('Enter')
    await expect(confirmation).toBeVisible()
    expect(processIsAlive(pid)).toBe(true)
    await attachScreenshot(page, CASE, 'Claude background work confirmation')
    await attachElementScreenshot(confirmation, CASE, 'Claude confirmation choices')

    // Declining keeps the turn and its process alive.
    await keepRunning.click()
    await expect(confirmation, 'Keep Running should close the confirmation.').toHaveCount(0, { timeout: 5_000 })
    expect(taskRecord(playhouse, taskID).status, 'Keep Running should leave the task In Progress.').toBe('In Progress')
    expect(processIsAlive(pid), 'Keep Running should leave the background child running.').toBe(true)
    await attachScreenshot(page, CASE, 'Turn still running after Keep Running')

    // Confirming stops the turn and kills its child, which runs in its own process group.
    await clickStop(stop)
    await expect(confirmation, 'Stopping again should ask again.').toBeVisible({ timeout: 5_000 })
    // Acknowledge the control request without sending a terminal result.
    writeFileSync(`${executable}.stop-ack-only`, 'ack only')
    await stopAll.click()
    await waitForFile(`${executable}.interrupt-received`, 5_000, 'Claude should receive the confirmed interrupt.')
    writeFileSync(release, 'acknowledge interrupt\n')

    // switchProviderAfterStop(taskID:provider: "codex")
    const menu = page.getByTestId('conversation-provider-menu')
    await expect(menu).toBeEnabled({ timeout: 5_000 })
    await menu.click()
    const choice = page.getByTestId('conversation-provider-codex')
    await expect(choice).toBeVisible({ timeout: 5_000 })
    await expectMenuRowsUnique(page)
    await choice.click()
    await expect.poll(() => taskRecord(playhouse, taskID).conversationProvider, {
      timeout: 15_000, message: 'Selecting a different provider should save after Stop even without a terminal event.'
    }).toBe('codex')
    await attachScreenshot(page, CASE, 'Switched to codex after Stop')
    await attachElementScreenshot(menu, CASE, 'Provider after Stop')

    await expect.poll(() => processIsAlive(pid), { timeout: 5_000, message: 'Stop All should kill the background child.' }).toBe(false)
    expect(taskRecord(playhouse, taskID).status, 'A fresh task read should keep Waiting Response.').toBe('Waiting Response')
    await attachScreenshot(page, CASE, 'Settled after Stop All')
  } finally {
    rmSync(`${executable}.stop-ack-only`, { force: true })
    if (exists(ready)) writeFileSync(release, 'acknowledge interrupt\n')
    if (pid > 0 && processIsAlive(pid)) { try { process.kill(pid, 'SIGKILL') } catch {} }
  }
})

const CODEX_CASE = 'test_codex_confirms_stop_of_active_background_terminal'

// case-contract: test_codex_confirms_stop_of_active_background_terminal | A running Codex turn with a background terminal requires confirmation before stopping. Declining keeps the terminal running. Confirming terminates that thread's terminal, settles the turn even if the interrupt is unanswered, and allows a switch to Claude while the shared Codex server stays alive.
test('test_codex_confirms_stop_of_active_background_terminal', async ({ playhouse }) => {
  test.setTimeout(120_000)
  const title = 'Codex active background stop'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'codex').id
  expect(taskID, 'The CLI should create the Codex task.').toBeTruthy()
  const executable = playhouse.codexFixture('hold-interrupt')
  for (const suffix of ['interrupt-ready', 'interrupt-received', 'background-state', 'history']) rmSync(`${executable}.${suffix}`, { force: true })
  const terminalState = (): { running?: Record<string, unknown>; terminated?: string[] } => {
    try { return JSON.parse(readFileSync(`${executable}.background-state`, 'utf8')) } catch { return {} }
  }
  const runningCount = () => Object.keys(terminalState().running ?? {}).length
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold until stopped with a Codex background command.')
    await page.getByTestId('send-message-button').click()
    const stop = page.getByTestId('pause-response-button')
    await expect(stop, 'Stop should be enabled while the turn runs.').toBeEnabled({ timeout: 15_000 })
    await expect.poll(runningCount, { timeout: 15_000, message: 'The Codex turn should start one background terminal.' }).toBe(1)
    const server = agentManifests(playhouse).find(entry => entry.kind === 'codex' && agentIsAlive(entry.manifest.process))?.manifest.process
    expect(server, 'A live shared Codex server is recorded.').toBeTruthy()

    await clickStop(stop)
    const confirmation = backgroundWorkConfirmation(page)
    await expect(confirmation, 'Stopping a turn with a background terminal should ask for confirmation.').toBeVisible({ timeout: 5_000 })
    await confirmation.getByRole('button', { name: 'Keep Running', exact: true }).click()
    await expect(confirmation, 'Keep Running should close the confirmation.').toHaveCount(0, { timeout: 5_000 })
    expect(taskRecord(playhouse, taskID).status, 'Keep Running should leave the task In Progress.').toBe('In Progress')
    expect(runningCount(), 'Keep Running should leave the background terminal running.').toBe(1)

    await clickStop(stop)
    await expect(confirmation, 'Stopping again should ask again.').toBeVisible({ timeout: 5_000 })
    await attachScreenshot(page, CODEX_CASE, 'Stop confirmation with a live Codex turn')
    await attachElementScreenshot(confirmation, CODEX_CASE, 'Codex active turn confirmation choices')
    await confirmation.getByRole('button', { name: 'Stop All', exact: true }).click()

    // switchProviderAfterStop(taskID:provider: "claude")
    const menu = page.getByTestId('conversation-provider-menu')
    await expect(menu).toBeEnabled({ timeout: 5_000 })
    await menu.click()
    const choice = page.getByTestId('conversation-provider-claude')
    await expect(choice).toBeVisible({ timeout: 5_000 })
    await expectMenuRowsUnique(page)
    await choice.click()
    await expect.poll(() => taskRecord(playhouse, taskID).conversationProvider, {
      timeout: 15_000, message: 'Selecting Claude should save after Stop even though the interrupt is unanswered.'
    }).toBe('claude')
    await attachScreenshot(page, CODEX_CASE, 'Switched to Claude after Stop All')

    expect(terminalState().terminated, "Stop All should terminate the thread's background terminal.").toEqual(['49264'])
    expect(agentIsAlive(server), 'The same shared Codex server stays alive.').toBe(true)
  } finally {
    if (exists(`${executable}.interrupt-ready`)) writeFileSync(`${executable}.interrupt-release`, 'acknowledge interrupt\n')
  }
})

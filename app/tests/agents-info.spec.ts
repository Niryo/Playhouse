import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { sendFromComposer } from './support/turns'

/**
 * The board sidebar's Agents info section (PlayhouseUITests+Cases01): Claude's and Codex's plan
 * usage and accounts through the daemon's usage store, with the Codex app-server and Claude Code
 * protocol fixtures standing in for the CLIs, as the native cases install them.
 */

/** What a section element reads as: its accessible name (the account's whole text) or its text. */
async function text(page: Page, id: string): Promise<string> {
  const element = page.getByTestId(id)
  if (!(await element.count())) return ''
  return element.first().evaluate(node => node.getAttribute('aria-label') ?? (node as HTMLElement).innerText)
}

const box = async (locator: Locator) => (await locator.boundingBox())!
const contains = (outer: { x: number; y: number; width: number; height: number }, inner: typeof outer) =>
  inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.x + inner.width <= outer.x + outer.width + 0.5 && inner.y + inner.height <= outer.y + outer.height + 0.5

/** The fixtures the native harness passes: an agent without one is not installed ("none"), never the machine's own CLI. */
function installAgents(playhouse: Playhouse, agents: { codex?: string; claude?: string }) {
  Object.assign(playhouse.env, {
    PLAYHOUSE_E2E_CODEX_EXECUTABLE: agents.codex ?? 'none',
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: agents.claude ?? 'none',
    PLAYHOUSE_E2E_OPENCODE_EXECUTABLE: 'none'
  })
}

async function open(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 30_000 })
  return { app, page }
}

const RECOVERS = 'test_agents_info_usage_recovers_when_account_reads_fail'

// case-contract: test_agents_info_usage_recovers_when_account_reads_fail | When either provider account metadata read fails, a usage refresh still reads that provider usage and retains its last known account. Codex and Claude usage changes reach the CLI and open Agents info section, and after both account reads recover another refresh updates both usage values and retains the correct accounts.
test('test_agents_info_usage_recovers_when_account_reads_fail', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const codex = playhouse.codexFixture('ui')
  rmSync(codex + '.account', { force: true })
  const claude = playhouse.claudeFixture('claude-fixture-usage-failure')
  installAgents(playhouse, { codex, claude })
  const { page } = await open(playhouse)
  await expect(page.getByTestId('agents-info-codex-window-primary')).toBeVisible({ timeout: 30_000 })
  await expect(page.getByTestId('agents-info-claude-account')).toBeVisible({ timeout: 30_000 })

  const codexError = codex + '.account-read-error', claudeError = claude + '.auth-status-error'
  const codexAccount = codex + '.account', claudeUsage = claude + '.usage'
  const values = (codexPercent: number, claudePercent: number) => {
    writeFileSync(codexAccount, JSON.stringify({ loggedIn: true, email: 'codex-fixture@example.com', used: [codexPercent, 62] }))
    writeFileSync(claudeUsage, JSON.stringify({ rate_limits_available: true, rate_limits: { five_hour: { utilization: claudePercent, resets_at: '2099-01-01T00:00:00Z' } } }))
  }
  writeFileSync(codexError, ''); writeFileSync(claudeError, '')
  values(47, 24)
  playhouse.cli('usage', 'get', '--refresh')
  await expect.poll(async () => (await text(page, 'agents-info-codex-window-primary')).includes('47%') &&
    (await text(page, 'agents-info-claude-window-five_hour')).includes('24%'), { timeout: 40_000 }).toBe(true)
  expect(await text(page, 'agents-info-codex-account')).toBe('codex-fixture@example.com Plus')
  expect(await text(page, 'agents-info-claude-account')).toBe('claude-fixture@example.com Max')
  await attachScreenshot(page, RECOVERS, 'usage-updated-while-account-reads-fail')
  for (const provider of ['codex', 'claude']) {
    await attachElementScreenshot(page.getByTestId(`agents-info-${provider}`), RECOVERS, `${provider}-usage-while-account-read-fails`)
  }

  rmSync(codexError); rmSync(claudeError)
  values(54, 31)
  writeFileSync(codexAccount, JSON.stringify({ loggedIn: true, email: 'codex-recovered@example.com', used: [54, 62] }))
  writeFileSync(claude + '.auth-state', JSON.stringify({ loggedIn: true, authMethod: 'claude.ai', email: 'claude-recovered@example.com', subscriptionType: 'max' }))
  playhouse.cli('usage', 'get', '--refresh')
  await expect.poll(async () => (await text(page, 'agents-info-codex-window-primary')).includes('54%') &&
    (await text(page, 'agents-info-claude-window-five_hour')).includes('31%'), { timeout: 40_000 }).toBe(true)
  expect(await text(page, 'agents-info-codex-account')).toBe('codex-recovered@example.com Plus')
  expect(await text(page, 'agents-info-claude-account')).toBe('claude-recovered@example.com Max')
  await attachScreenshot(page, RECOVERS, 'usage-after-account-reads-recover')
  for (const provider of ['codex', 'claude']) {
    await attachElementScreenshot(page.getByTestId(`agents-info-${provider}`), RECOVERS, `${provider}-usage-after-account-recovery`)
  }
})

const SHOWS = 'test_agents_info_shows_provider_usage_and_accounts'

// case-contract: test_agents_info_shows_provider_usage_and_accounts | The Agents info section reads Claude and Codex plan usage and accounts through the bridge. A refresh reads both providers: Codex's account, plan, both rolling windows (5h and weekly) with percent used and reset times, and its credits balance come from the app-server, while Claude's usage is read with Claude Code's get_usage control request, which has none for this account yet, so Claude starts with a signed-in account and no usage. While a usage watch remains open, it periodically refreshes both providers; Codex and Claude usage changed without a push reaches the watch and appears in the open window, and the Codex snapshot persists. A Claude turn's rate_limit_event then fills Claude's 5h and weekly windows and its warning status from the stream, a usage watch already open receives that change as a pushed update without asking again, a fresh read returns the same values, and the last-known snapshot is persisted to disk. A later event whose window reset time has already passed reads back as reset (empty, no reset time) and lifts the limit status without any provider call. Because Claude Code streams rate_limit_event only when a limit's status changes, and a usage-based plan's event has no utilization, every finished Claude turn reads the plan's usage again through get_usage (skipping the local transcript scan) without a refresh: the read replaces the windows with the plan's current ones, keeps get_usage percents as percents, shows a usage-based plan's monthly extra usage as a Spend limit row with the reset time from the stream's overage event, and is persisted; a refresh reads it too, a reply without plan usage keeps the last known rows, a reached spend limit reads as the limit reached, and a usage request that is never answered times out, keeping the last known rows, so later reads work again. Switching the Codex account signs out, clears the cached usage, starts a new login that returns its sign-in URL, and shows the new account's account and usage after the login completes; switching the Claude account does the same through the CLI and drops the old account's usage. A signed-out provider reports loggedIn false with no account or usage, a login restores it, and an unknown provider is rejected as invalid_argument. In the visible UI the Agents info section sits at the bottom of the left sidebar, below the Scheduled Tasks button and inside it, titled Agents info, with a separate compact Claude block and Codex block, each showing its account and plan together on the row beneath the provider name (shortened in the middle, keeping both ends, when the row is too narrow for it), its window rows with percentages and reset times, and a switch-account button; Codex's credits show in its block and Claude's warning status shows as Near limit. After a Claude turn whose usage read reports the plan's spend, the open window shows Claude's Spend limit row with its percent and reset time and the updated 5h row without a relaunch. A signed-out provider shows a Log in button instead of usage, which starts the login and brings usage back, and switching the account signs out and in without asking when no task for that provider is running. The section is open by default and its title is a button that minimizes it: the agent blocks go away and the title moves down to rest at the bottom of the sidebar, and expanding brings them back; the choice is remembered, so a section minimized before a relaunch is still minimized afterwards. Every read reports whether each CLI is installed from the same executable lookup Playhouse launches it with; an agent whose CLI is not installed has no block, and with neither installed the section is not shown. While a task for a provider is running, its switch-account button first asks for confirmation naming how many of its tasks are running, and cancelling keeps the account. Claude auth runs from a stable working directory, recognizes real signed-out status (exit 1), and reaches login when already signed out. A failed logout leaves the original account intact and a failed browser sign-in allows retry. Each failure has a safe actionable reason in Claude's card, and successful retry clears it and shows the refreshed account. Codex's failed browser completion also ends the pending state and reports a safe reason in its own card, and a successful retry clears it. Launched again with the usage saved, the window reads it, with the plugins, before it builds the board, so the board's sidebar already shows the agents' blocks when it first appears (board.sidebar.shown lists Agents info among its bottom sections with the usage shown); a freshly started daemon answers usage get from the saved usage.
test('test_agents_info_shows_provider_usage_and_accounts', async ({ playhouse }) => {
  test.setTimeout(900_000)
  const codexExecutable = playhouse.codexFixture('ui')
  const codexAccount = codexExecutable + '.account'
  rmSync(codexAccount, { force: true })
  const claudeExecutable = playhouse.claudeFixture('claude-fixture-agents-info')
  installAgents(playhouse, { codex: codexExecutable, claude: claudeExecutable })
  // The window's periodic usage refresh is idle time here; a short one still runs the same reads.
  playhouse.env.PLAYHOUSE_E2E_USAGE_REFRESH_SECONDS = '3'
  let { app, page } = await open(playhouse)
  const relaunch = async () => {
    await app.close()
    ;({ app, page } = await open(playhouse))
  }
  const shot = (name: string) => attachScreenshot(page, SHOWS, name)
  const element = (id: string) => page.getByTestId(id)
  const exists = async (id: string) => (await element(id).count()) > 0 && await element(id).first().isVisible()

  // The section sits at the bottom of the sidebar, below the Scheduled Tasks button, with one block per agent.
  const sidebar = element('kanban-sidebar')
  const section = element('plugin-section-agents-info')
  await expect(section, 'Agents info should appear once an agent CLI is installed.').toBeVisible({ timeout: 30_000 })
  const toggle = element('plugin-section-agents-info-toggle')
  await expect(toggle, 'The section should be titled Agents info.').toHaveAttribute('aria-label', 'Agents info')
  await expect(toggle).toHaveText('Agents info')
  const sidebarBox = await box(sidebar), sectionBox = await box(section)
  expect(contains(sidebarBox, sectionBox), 'Agents info should be inside the left sidebar.').toBe(true)
  expect((await box(element('plugin-entry-scheduled-tasks'))).y + (await box(element('plugin-entry-scheduled-tasks'))).height,
    'Agents info should sit below the Scheduled Tasks button.').toBeLessThanOrEqual(sectionBox.y)
  expect(sidebarBox.y + sidebarBox.height - (sectionBox.y + sectionBox.height), 'Agents info should be pinned at the bottom of the sidebar.').toBeLessThan(40)
  const claudeBlock = element('agents-info-claude'), codexBlock = element('agents-info-codex')
  await expect(claudeBlock, 'Claude should have its own block.').toBeVisible()
  await expect(codexBlock, 'Codex should have its own block.').toBeVisible()
  const claudeBox = await box(claudeBlock)
  expect(claudeBox.y + claudeBox.height, 'The blocks should be separate, Claude above Codex.').toBeLessThanOrEqual((await box(codexBlock)).y)
  await expect(toggle, 'The section should be open by default.').toHaveAttribute('data-accessibility-value', 'Expanded')
  const expandedTitleY = (await box(toggle)).y

  // Codex shows its account, both windows, and credits from the app-server; Claude has no usage until a task runs.
  await expect(element('agents-info-codex-window-secondary'), 'Codex usage should show soon after launch.').toBeVisible({ timeout: 30_000 })
  expect((await box(section)).height, 'The section should stay a compact sidebar footer.').toBeLessThan(330)
  expect(await text(page, 'agents-info-codex-account'), 'The account and plan should share the row below the provider name.').toBe('codex-fixture@example.com Plus')
  const codexName = codexBlock.getByText('Codex', { exact: true })
  const codexNameBox = await box(codexName)
  expect((await box(element('agents-info-codex-account'))).y, 'Codex account and plan should be below the provider name.')
    .toBeGreaterThanOrEqual(codexNameBox.y + codexNameBox.height - 0.5)
  // Too long for the narrow sidebar, it is shortened in the middle to the room up to the switch button, not cut at a word.
  const accountBox = await box(element('agents-info-codex-account'))
  expect(accountBox.x + accountBox.width, "Codex's account should fill its row up to the switch button.")
    .toBeGreaterThanOrEqual((await box(element('agents-info-switch-codex'))).x - 30)
  // What the row draws (the Text atom's middle cut), while its text stays whole.
  await expect(element('agents-info-codex-account'), 'The account is shortened in the middle, keeping both ends.')
    .toHaveAttribute('data-shown-text', /^codex-fixture.*….*\.com Plus$/)
  const primary = await text(page, 'agents-info-codex-window-primary')
  expect(primary.includes('5h') && primary.includes('30%') && primary.includes('Resets in'), `Codex's 5h window should show its percent and reset time: ${primary}`).toBe(true)
  const secondary = await text(page, 'agents-info-codex-window-secondary')
  expect(secondary.includes('Weekly') && secondary.includes('62%'), `Codex's weekly window should show its percent: ${secondary}`).toBe(true)
  expect(await text(page, 'agents-info-codex-credits')).toBe('Credits: 12.50')
  expect(await text(page, 'agents-info-claude-account'), 'The account and plan should share the row below the provider name.').toBe('claude-fixture@example.com Max')
  const claudeNameBox = await box(claudeBlock.getByText('Claude', { exact: true }))
  expect((await box(element('agents-info-claude-account'))).y, 'Claude account and plan should be below the provider name.')
    .toBeGreaterThanOrEqual(claudeNameBox.y + claudeNameBox.height - 0.5)
  expect(await text(page, 'agents-info-claude-empty'), 'Claude should say it has no data yet.').toBe('No data yet')
  await expect(element('agents-info-switch-claude'), 'Each agent should offer a switch-account button.').toBeVisible()
  await expect(element('agents-info-switch-codex')).toBeVisible()
  await shot('agents-info-with-codex-usage-and-claude-awaiting-data')
  await attachElementScreenshot(codexBlock, SHOWS, 'codex-usage-before-external-change')

  const periodicClaudeUsage = claudeExecutable + '.usage'
  writeFileSync(periodicClaudeUsage, JSON.stringify({ rate_limits_available: true, rate_limits: {
    five_hour: { utilization: 24, resets_at: '2099-01-01T00:00:00Z' }
  } }))
  // An external Codex client can consume usage without sending this server a push.
  writeFileSync(codexAccount, JSON.stringify({ loggedIn: true, email: 'codex-fixture@example.com', used: [47, 68] }))
  await expect.poll(() => text(page, 'agents-info-codex-window-primary'), { timeout: 45_000, message: 'An open window should refresh Codex usage changed elsewhere.' })
    .toContain('47%')
  expect(await text(page, 'agents-info-codex-window-secondary')).toContain('68%')
  await shot('agents-info-after-external-codex-usage-changes')
  await attachElementScreenshot(codexBlock, SHOWS, 'codex-usage-after-external-change')
  await expect.poll(() => text(page, 'agents-info-claude-window-five_hour'), { timeout: 45_000, message: 'The periodic refresh should also read externally changed Claude usage.' })
    .toContain('24%')
  await shot('agents-info-after-external-claude-usage-changes')
  await attachElementScreenshot(claudeBlock, SHOWS, 'claude-usage-after-external-change')
  rmSync(periodicClaudeUsage)

  // A Claude turn's rate-limit event reaches the open window without a relaunch.
  const claudeTaskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Claude usage UI', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const claudeTurn = (info: Record<string, unknown>) => {
    writeFileSync(claudeExecutable + '.rate-limit-event', JSON.stringify({ type: 'rate_limit_event', rate_limit_info: info }))
    playhouse.cli('conversation', 'send', claudeTaskID, '--message', 'Say hello.')
  }
  const now = Math.floor(Date.now() / 1000)
  claudeTurn({
    status: 'allowed_warning', rateLimitType: 'five_hour', utilization: 0.83, resetsAt: now + 3600,
    unifiedWindows: { five_hour: { utilization: 0.83, resetsAt: now + 3600 }, seven_day: { utilization: 0.41, resetsAt: now + 3 * 86400 } }
  })
  await expect.poll(() => text(page, 'agents-info-claude-window-five_hour'), { timeout: 40_000, message: "Claude's 5h usage should update from its rate-limit event." })
    .toContain('83%')
  expect(await text(page, 'agents-info-claude-window-seven_day'), "Claude's weekly usage should update too.").toContain('41%')
  expect(await text(page, 'agents-info-claude-status'), 'A warning status should show on the block.').toBe('Near limit')
  expect(await exists('agents-info-claude-empty')).toBe(false)
  await shot('agents-info-with-claude-usage-near-its-limit')

  // A window past its reset time reads as reset, and the limit lifts with it.
  claudeTurn({ status: 'rejected', rateLimitType: 'five_hour', utilization: 1.0, resetsAt: now - 10 })
  await expect.poll(async () => {
    const row = await text(page, 'agents-info-claude-window-five_hour')
    return row.includes('Reset') && row.includes('0%')
  }, { timeout: 40_000, message: 'A window past its reset time should show as reset.' }).toBe(true)
  expect(await exists('agents-info-claude-status'), 'The limit state should lift once its window has reset.').toBe(false)
  expect(await text(page, 'agents-info-claude-window-seven_day')).toContain('41%')

  // Claude Code streams an event only when a limit's status changes, and a usage-based plan's event has no
  // percent, so every finished turn reads the plan's usage through get_usage and the open window follows it.
  const usageFile = claudeExecutable + '.usage'
  const iso = (seconds: number) => new Date(seconds * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z')
  writeFileSync(usageFile, JSON.stringify({ rate_limits_available: true, rate_limits: {
    five_hour: { utilization: 12.0, resets_at: iso(now + 7200) },
    seven_day: { utilization: 0.5, resets_at: iso(now + 5 * 86400) },
    extra_usage: { is_enabled: true, utilization: 51.7, spend_limit_reached: false }
  } }))
  claudeTurn({ status: 'allowed', rateLimitType: 'overage', resetsAt: now + 20 * 86400, isUsingOverage: false })
  await expect.poll(() => text(page, 'agents-info-claude-window-overage'), { timeout: 40_000, message: "A finished turn should read Claude's spend from get_usage." })
    .toContain('52%')
  const spend = await text(page, 'agents-info-claude-window-overage')
  expect(spend.includes('Spend limit') && spend.includes('Resets in'), `The spend row should be labelled and keep the stream's monthly reset: ${spend}`).toBe(true)
  const fiveHour = await text(page, 'agents-info-claude-window-five_hour')
  expect(fiveHour.includes('12%') && fiveHour.includes('Resets in'), `The read should replace the reset 5h window with the current one: ${fiveHour}`).toBe(true)
  const weekly = await text(page, 'agents-info-claude-window-seven_day')
  expect(weekly.includes('1%') && !weekly.includes('41%') && !weekly.includes('50%'), `get_usage's 0.5 is a percent, shown rounded as 1%: ${weekly}`).toBe(true)
  expect(await exists('agents-info-claude-empty')).toBe(false)
  await shot('agents-info-with-claude-usage-read-after-a-turn')
  // The account switched to below has no usage of its own.
  rmSync(usageFile)

  // While a Codex task runs, switching asks first, and cancelling keeps the account. The held turn
  // is sent from the task's composer.
  const holdMarker = codexExecutable + '.hold-release'
  const turnActive = codexExecutable + '.turn-active', turnRelease = codexExecutable + '.turn-release'
  for (const marker of [turnActive, turnRelease]) rmSync(marker, { force: true })
  writeFileSync(holdMarker, 'hold\n')
  const runningTaskID = playhouse.createTaskFixture('Running Codex task', { roots: [playhouse.repository('primary')] })
  // The UI fixture's task starts with an empty composer (runCLI clears the fixture prompt natively).
  playhouse.cli('task', 'draft', runningTaskID, '--text', '')
  await openTask(page, 'Running Codex task')
  await sendFromComposer(page, 'Hold this turn.')
  await expect.poll(() => existsSync(turnActive), { timeout: 30_000, message: 'The Codex turn should be running.' }).toBe(true)
  await returnToBoard(page)
  await expect.poll(() => playhouse.cli('task', 'get', runningTaskID).status, { timeout: 10_000 }).toBe('In Progress')
  // The confirmation counts the board's own tasks, so wait until the board shows it running.
  await expect(element('column-in-progress').getByTestId(`task-card-${runningTaskID}`), 'The board should show the Codex task running.')
    .toBeVisible({ timeout: 10_000 })
  const codexAccountBeforeCancel = readFileSync(codexAccount, 'utf8')
  await element('agents-info-switch-codex').click()
  const sheet = page.getByRole('alertdialog', { name: 'Switch Codex account?', exact: true })
  await expect(sheet, 'Switching with a running Codex task should ask for confirmation.').toBeVisible({ timeout: 10_000 })
  await expect(sheet.getByRole('button', { name: 'Switch Account', exact: true })).toBeVisible()
  await expect(sheet, 'The confirmation should name the running task.').toContainText('1 Codex task is running')
  await expect(sheet.getByRole('button', { name: 'Cancel' })).toBeFocused()
  await expect(sheet.locator('img')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(sheet).toHaveCount(0)
  await element('agents-info-switch-codex').click()
  await expect(sheet).toBeVisible()
  await page.keyboard.press('Enter')
  await expect(sheet).toBeVisible()
  expect(readFileSync(codexAccount, 'utf8')).toBe(codexAccountBeforeCancel)
  await shot('switching-the-codex-account-asks-first-while-a-codex-task-runs')
  await sheet.getByRole('button', { name: 'Cancel', exact: true }).click()
  await expect(sheet).toHaveCount(0)
  // A switch would sign out through the fixture, which records the change in its account file.
  const deadline = Date.now() + 5000
  while (Date.now() < deadline) {
    expect(readFileSync(codexAccount, 'utf8'), 'Cancelling must not sign the account out.').toBe(codexAccountBeforeCancel)
    expect(await text(page, 'agents-info-codex-account'), 'Cancelling must not sign the account out.').toBe('codex-fixture@example.com Plus')
    await page.waitForTimeout(250)
  }
  rmSync(holdMarker, { force: true })
  writeFileSync(turnRelease, 'release\n')
  await expect.poll(() => playhouse.cli('task', 'get', runningTaskID).status, { timeout: 60_000, message: 'The held turn should finish.' }).not.toBe('In Progress')
  await expect(element('column-in-progress').getByTestId(`task-card-${runningTaskID}`)).toHaveCount(0, { timeout: 15_000 })

  // With nothing running, switching signs out and in again, and the new account's usage replaces the old.
  await element('agents-info-switch-codex').click()
  await expect.poll(() => text(page, 'agents-info-codex-account'), { timeout: 40_000, message: 'The switched Codex account should show.' })
    .toBe('codex-second@example.com Plus')
  await expect.poll(() => text(page, 'agents-info-codex-window-primary'), { timeout: 20_000, message: "The new account's usage should replace the old." })
    .toContain('7%')
  await expect(page.getByRole('alertdialog'), 'Switching with nothing running needs no confirmation.').toHaveCount(0)
  await shot('agents-info-after-switching-the-codex-account')
  const authError = element('agents-info-claude-error')
  const logoutError = claudeExecutable + '.auth-logout-error'
  writeFileSync(logoutError, '')
  await element('agents-info-switch-claude').click()
  await expect(authError, 'Claude should report its logout failure.').toBeVisible({ timeout: 20_000 })
  const logoutReason = await text(page, 'agents-info-claude-error')
  expect(logoutReason).toContain('Check your network connection')
  expect(logoutReason).not.toContain('fixture-private@example.com')
  expect(contains(await box(claudeBlock), await box(authError)), "The error belongs inside Claude's card.").toBe(true)
  expect((await text(page, 'agents-info-claude-account')).startsWith('claude-fixture@example.com')).toBe(true)
  await shot('claude-sign-out-failure')
  await attachElementScreenshot(claudeBlock, SHOWS, 'claude-sign-out-failure-in-claude-card')
  rmSync(logoutError)
  await element('agents-info-switch-claude').click()
  await expect.poll(async () => (await text(page, 'agents-info-claude-account')).startsWith('claude-second@example.com'),
    { timeout: 40_000, message: 'The switched Claude account should show.' }).toBe(true)
  await expect(element('agents-info-claude-empty'), "The old Claude account's usage must not carry over.").toBeVisible({ timeout: 10_000 })

  // A signed-out agent shows Log in instead of usage; logging in brings its usage back.
  writeFileSync(codexAccount, JSON.stringify({ loggedIn: false, email: null, used: [0, 0] }))
  writeFileSync(claudeExecutable + '.auth-state', JSON.stringify({ loggedIn: false }))
  await relaunch()
  await expect(element('agents-info-login-codex'), 'A signed-out Codex should offer Log in.').toBeVisible({ timeout: 40_000 })
  // The daemon reads each agent's account separately and shows the persisted state until its read lands.
  await expect(element('agents-info-login-claude'), 'A signed-out Claude should offer Log in.').toBeVisible({ timeout: 40_000 })
  expect(await exists('agents-info-codex-window-primary'), 'A signed-out agent shows no usage.').toBe(false)
  await shot('agents-info-with-both-agents-signed-out')
  const browserError = claudeExecutable + '.auth-browser-error'
  writeFileSync(browserError, '')
  writeFileSync(logoutError, '')
  await element('agents-info-switch-claude').click()
  await expect(element('agents-info-claude-error'), 'The browser failure should reach the open Agents panel.').toBeVisible({ timeout: 20_000 })
  expect(await text(page, 'agents-info-claude-error')).toContain('The browser could not be opened')
  expect(await text(page, 'agents-info-claude-error')).not.toContain('fixture-oauth-secret')
  expect(contains(await box(element('agents-info-claude')), await box(element('agents-info-claude-error')))).toBe(true)
  await expect(element('agents-info-login-claude'), 'Claude can retry sign-in.').toBeVisible()
  await shot('claude-browser-sign-in-failure')
  await attachElementScreenshot(element('agents-info-claude'), SHOWS, 'claude-browser-sign-in-failure-in-claude-card')
  rmSync(logoutError)
  rmSync(browserError)
  await element('agents-info-login-claude').click()
  await expect.poll(async () => (await text(page, 'agents-info-claude-account')).startsWith('claude-second@example.com'),
    { timeout: 40_000, message: 'Logging in to Claude should restore its account.' }).toBe(true)
  await expect(element('agents-info-login-claude')).toHaveCount(0)
  await expect(element('agents-info-claude-error')).toHaveCount(0)
  await expect(element('agents-info-switch-claude').locator('xpath=ancestor::*[contains(concat(" ",normalize-space(@class)," ")," stack ")][1]')).toHaveCSS('flex-direction', 'row')
  expect((await box(element('agents-info-switch-claude'))).x).toBeGreaterThan((await box(element('agents-info-claude'))).x + 120)
  await shot('claude-account-restored-after-retry')
  await attachElementScreenshot(element('agents-info-claude'), SHOWS, 'claude-account-restored-after-retry-in-claude-card')
  const codexLoginError = codexExecutable + '.account-login-error'
  writeFileSync(codexLoginError, '')
  await element('agents-info-login-codex').click()
  const codexError = element('agents-info-codex-error')
  await expect(codexError, 'Codex should show its browser completion failure.').toBeVisible({ timeout: 20_000 })
  expect(contains(await box(element('agents-info-codex')), await box(codexError))).toBe(true)
  expect(await text(page, 'agents-info-codex-error')).toContain('Codex could not complete browser sign-in')
  expect(await text(page, 'agents-info-codex-error')).not.toContain('fixture-codex-oauth-secret')
  await expect(element('agents-info-switch-codex').locator('xpath=ancestor::*[contains(concat(" ",normalize-space(@class)," ")," stack ")][1]')).toHaveCSS('flex-direction', 'row')
  expect((await box(element('agents-info-switch-codex'))).x).toBeGreaterThan((await box(element('agents-info-codex'))).x + 120)
  await shot('codex-browser-sign-in-failure')
  await attachElementScreenshot(element('agents-info-codex'), SHOWS, 'codex-browser-sign-in-failure-in-codex-card')
  rmSync(codexLoginError)
  await element('agents-info-login-codex').click()
  await expect.poll(() => text(page, 'agents-info-codex-account'), { timeout: 40_000, message: 'Logging in to Codex should restore its account.' })
    .toBe('codex-second@example.com Plus')
  await expect.poll(() => text(page, 'agents-info-codex-window-primary'), { timeout: 20_000, message: 'Logging in should bring Codex usage back.' })
    .toContain('7%')
  await expect(codexError).toHaveCount(0)
  await shot('agents-info-after-logging-in-again')

  // Launched again with the usage saved, the window reads it before it builds the board, so the
  // sidebar already shows the agents' blocks when it first appears: what the sidebar's bottom
  // had when it first appeared (the native board.sidebar.shown record).
  await relaunch()
  const bottom = element('board-sidebar-bottom')
  await expect(bottom, 'The relaunched sidebar has Agents info when it first appears.').toHaveAttribute('data-shown-sections', /(^|,)agents-info(,|$)/)
  await expect(bottom, 'The saved usage is shown when the sidebar first appears.').toHaveAttribute('data-usage-shown', 'true')
  await expect(element('agents-info-codex'), "The relaunched sidebar shows Codex's block.").toBeVisible({ timeout: 10_000 })
  // A freshly started app answers usage get from the saved usage.
  await app.close()
  const saved = playhouse.cli<{ providers: { provider: string; account?: string; snapshot?: unknown }[] }>('usage', 'get')
  expect(saved.providers.find(usage => usage.provider === 'codex')?.account, 'A fresh app reads the saved Codex account.').toBe('codex-second@example.com')
  expect(saved.providers.find(usage => usage.provider === 'codex')?.snapshot, 'A fresh app reads the saved Codex usage.').toBeTruthy()
  // The window and core restart together. Check that the new watch follows external changes.
  ;({ app, page } = await open(playhouse))
  await expect(element('agents-info-codex-window-primary')).toBeVisible()
  writeFileSync(codexAccount, JSON.stringify({ loggedIn: true, email: 'codex-second@example.com', used: [9, 20] }))
  await expect.poll(() => text(page, 'agents-info-codex-window-primary'), { timeout: 45_000, message: 'The restarted window should refresh usage.' })
    .toContain('9%')

  // Minimizing hides the blocks and rests the title at the bottom of the sidebar; the choice is sticky.
  await element('plugin-section-agents-info-toggle').click()
  await expect(element('agents-info-claude'), 'Minimizing should hide the agent blocks.').toHaveCount(0, { timeout: 10_000 })
  await expect(element('agents-info-codex'), 'Minimizing should hide the agent blocks.').toHaveCount(0)
  await expect(element('plugin-section-agents-info-toggle')).toHaveAttribute('data-accessibility-value', 'Collapsed')
  const collapsedToggle = await box(element('plugin-section-agents-info-toggle'))
  expect(collapsedToggle.y, 'The title should move down as the section collapses.').toBeGreaterThan(expandedTitleY)
  const sidebarBottom = await box(element('kanban-sidebar'))
  expect(sidebarBottom.y + sidebarBottom.height - (collapsedToggle.y + collapsedToggle.height), 'The minimized title should rest at the bottom of the sidebar.')
    .toBeLessThan(40)
  await shot('agents-info-minimized-at-the-bottom-of-the-sidebar')
  await relaunch()
  await expect(element('plugin-section-agents-info-toggle'), 'The minimized title should still show after a relaunch.').toBeVisible({ timeout: 40_000 })
  await expect(element('plugin-section-agents-info-toggle'), 'A minimized section should stay minimized after a relaunch.')
    .toHaveAttribute('data-accessibility-value', 'Collapsed')
  expect(await exists('agents-info-claude') || await exists('agents-info-codex')).toBe(false)
  await shot('agents-info-still-minimized-after-relaunch')
  await element('plugin-section-agents-info-toggle').click()
  await expect(element('agents-info-claude'), 'Expanding should bring the agent blocks back.').toBeVisible({ timeout: 10_000 })
  await expect(element('plugin-section-agents-info-toggle')).toHaveAttribute('data-accessibility-value', 'Expanded')

  // An agent whose CLI is not installed has no block; with neither installed the section is gone.
  // Without a fixture the harness passes `none`, so the real CLIs on the machine are never found.
  installAgents(playhouse, { codex: codexExecutable })
  await relaunch()
  await expect(element('agents-info-codex'), 'Codex, still installed, keeps its block.').toBeVisible({ timeout: 40_000 })
  expect(await exists('agents-info-claude'), 'Claude, not installed, should have no block.').toBe(false)
  await shot('agents-info-with-only-codex-installed')
  installAgents(playhouse, {})
  await relaunch()
  const bare = playhouse.cli<{ providers: { installed: boolean }[] }>('usage', 'get')
  expect(bare.providers.map(usage => usage.installed), 'No CLI is installed without the fixtures.').toEqual([false, false, false])
  await expect(element('board-sidebar-bottom')).toBeAttached()
  await page.waitForTimeout(5000)
  await expect(element('plugin-section-agents-info'), 'With neither CLI installed the section should not show.').toHaveCount(0)
  await expect(element('kanban-sidebar')).toBeVisible()
  await shot('sidebar-without-agents-info-when-no-agent-cli-is-installed')
})

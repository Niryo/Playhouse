import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { chmodSync, copyFileSync, mkdirSync, readdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachPopoverScreenshot, attachScreenshot, card, dragToDone } from './support/board'
import { expect, fixtureTaskPrompt, repositoryRoot, test, type Playhouse } from './support/playhouse'
import { killDaemon } from './support/transcript-resume'
import { openTask, returnToBoard } from './support/transcript'
import { completeTaskWithFixtureAnswers } from './support/turns'

/**
 * Monitors (PlayhouseUITests+Cases38): the board sidebar's Monitors entry and popover, the monitor
 * editor and the notification history, ported from the native cases with their identifiers. Every
 * monitor change goes through the daemon's MonitorManager, the CLI's; polls are driven with
 * `schedule tick --now`, as natively. The prompt cases run each provider's monitor fixture
 * (scripts/fixtures/monitor-provider-fixture.py), because their unattended invocations differ.
 */

type Monitor = { id: string; configuration: Record<string, any>; lastRun?: string; nextRun?: string; error?: string
  unreadCount: number; running: boolean; completed: boolean; enabled: boolean }

const el = (page: Page, id: string) => page.getByTestId(id)
const iso = (date: Date) => date.toISOString().replace(/\.\d{3}Z$/, 'Z')

/** The folder the monitors run in, as the native cases use the fixture's parent. */
function workingDirectory(playhouse: Playhouse) {
  const directory = join(playhouse.root, 'fixtures', 'monitor-workspace')
  mkdirSync(directory, { recursive: true })
  return playhouse.stored(directory)
}

function monitorConfig(playhouse: Playhouse, options: {
  name?: string; stop?: string | null; action?: string; kind?: string; provider?: string; timeout?: number; ttl?: number
  deleteWhenDone?: boolean; interval?: number; eventTrigger?: Record<string, unknown>
} = {}): string {
  const kind = options.kind ?? 'script'
  const stop = options.stop === undefined ? 'exit 1' : options.stop
  const config: Record<string, unknown> = {
    name: options.name ?? 'Issue monitor', workingDirectory: workingDirectory(playhouse), intervalSeconds: options.interval ?? 60,
    action: { kind, text: options.action ?? '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll action ran"' },
    timeoutSeconds: options.timeout ?? 60, deleteWhenDone: options.deleteWhenDone ?? false
  }
  if (stop !== null) config.stopCondition = { kind, text: stop }
  if (options.eventTrigger) config.eventTrigger = options.eventTrigger
  if (options.provider) config.provider = options.provider
  if (options.ttl !== undefined) config.ttlSeconds = options.ttl
  const file = join(playhouse.root, 'monitor.json')
  writeFileSync(file, JSON.stringify(config))
  return file
}

const monitor = (playhouse: Playhouse, ...args: string[]) => playhouse.cli<any>('monitor', ...args)
const monitorGet = (playhouse: Playhouse, id: string) => monitor(playhouse, 'get', id) as Monitor
const monitorID = (playhouse: Playhouse, config: string) => (monitor(playhouse, 'create', '--config', config) as Monitor).id
const tick = (playhouse: Playhouse, seconds: number) => playhouse.cli('schedule', 'tick', '--now', iso(new Date(Date.now() + seconds * 1000)))

async function launch(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

/** openMonitors: the sidebar entry opens the popover with its New Monitor button. */
async function openMonitors(page: Page) {
  if (await el(page, 'monitor-new').isVisible()) return
  const sidebar = el(page, 'monitors-sidebar')
  await expect(sidebar, 'The board sidebar shows the Monitors entry.').toBeVisible({ timeout: 10_000 })
  await sidebar.click()
  await expect(el(page, 'monitor-new'), 'The Monitors entry opens its popover.').toBeVisible({ timeout: 5_000 })
}

/** Closes the popover with its entry, as the native cases click the sidebar entry again. */
async function closeMonitors(page: Page) {
  if (!(await el(page, 'monitor-new').isVisible())) return
  await el(page, 'monitors-sidebar').click()
  await expect(el(page, 'monitor-new')).toHaveCount(0, { timeout: 5_000 })
}

/** monitorMenu: a row's More actions menu item (edit, run, toggle or remove). */
async function monitorMenu(page: Page, id: string, item: string) {
  await openMonitors(page)
  const menu = el(page, `monitor-actions-${id}`)
  await expect(menu, 'Each monitor row has a More actions menu.').toBeVisible({ timeout: 10_000 })
  await menu.click()
  const entry = el(page, `monitor-${item}-${id}`)
  await expect(entry).toBeVisible({ timeout: 5_000 })
  await entry.click()
}

/** monitorField: replaces a text field's contents in the editor. */
async function monitorField(page: Page, id: string, value: string) {
  const field = el(page, id).locator('input, textarea').first()
  await field.scrollIntoViewIfNeeded()
  await field.fill(value)
}

/** The sheet scales in as it opens; frames are measured once it has settled. */
const sheetSettled = (page: Page) => page.locator('.ph-modal').evaluate(sheet =>
  Promise.all(sheet.getAnimations({ subtree: true }).map(animation => animation.finished)).then(() => undefined))
const status = (page: Page, id: string) => el(page, `monitor-status-${id}`)
const visibleText = (page: Page, text: string) => page.getByText(text).first()
async function box(locator: Locator) {
  const frame = await locator.boundingBox()
  expect(frame, 'The element has a frame').toBeTruthy()
  return frame!
}
const midY = (frame: { y: number; height: number }) => frame.y + frame.height / 2
const midX = (frame: { x: number; width: number }) => frame.x + frame.width / 2

/** The window's monitor.list requests: GUI requests carry __guiRuntime (DaemonClient's, and the Electron window's). */
const windowMonitorLists = (playhouse: Playhouse) => playhouse.diagnostics().filter(event =>
  event.event === 'bridge.request.started' && event.command === 'monitor.list' && event['argument.__guiRuntime'] === 'true').length

// case-contract: test_monitor_configuration_and_history | Monitors can be created, validated, edited, disabled, enabled and removed. Hovering over the Monitors sidebar entry shows Set up recurring checks and jobs. The sidebar and monitor row count unread notifications without marking them as read, long messages open in full, opening history reads only the loaded messages, and removing the monitor deletes access to its history. While nothing changes, the window asks the bridge for the monitor list no more: for several seconds after the unread counts show, no monitor.list request of the window's reaches the bridge. The trigger can switch between interval and multiple app events, shows only the selected trigger inputs, rejects an empty event selection, keeps the wildcard exclusive, reopens with its saved selections, and retains notification history.
test('test_monitor_configuration_and_history', async ({ playhouse }) => {
  const CASE = 'test_monitor_configuration_and_history'
  test.setTimeout(240_000)
  const directory = workingDirectory(playhouse)
  const { page } = await launch(playhouse)
  const sidebar = el(page, 'monitors-sidebar')
  await expect(sidebar).toBeVisible({ timeout: 5_000 })
  await expect(sidebar, 'Hovering the Monitors entry explains it.').toHaveAttribute('title', 'Set up recurring checks and jobs')
  await sidebar.hover()
  await attachScreenshot(page, CASE, 'Monitors hover help')
  await openMonitors(page)
  await expect(el(page, 'monitors-empty')).toBeVisible()
  // The login item notice shows only while macOS waits for approval; a test build has no login item.
  await expect(el(page, 'monitor-login-items')).toHaveCount(0)
  await el(page, 'monitor-new').click()
  const save = el(page, 'monitor-save')
  await expect(save).toBeVisible({ timeout: 8_000 })
  await sheetSettled(page)
  await expect(save).toHaveText('Save')
  await expect(el(page, 'monitor-modal-title')).toHaveText('New Monitor')
  const triggerTitle = el(page, 'monitor-heading-trigger')
  const actionTitle = el(page, 'monitor-heading-action')
  await expect(triggerTitle).toHaveText('Trigger')
  await expect(actionTitle).toHaveText('Action')
  await expect(el(page, 'monitor-heading-options')).toHaveText('Options')
  const headingLeft = (await box(el(page, 'monitor-heading-name'))).x
  for (const [section, control] of [['name', 'monitor-name'], ['trigger', 'monitor-trigger-type-0'], ['action', 'monitor-action'], ['options', 'monitor-directory']]) {
    expect(Math.abs((await box(el(page, `monitor-heading-${section}`))).x - headingLeft), `${section} heading alignment`).toBeLessThanOrEqual(1)
    expect((await box(el(page, control))).x, `${section} control inset`).toBeGreaterThan(headingLeft + 8)
  }
  expect((await box(el(page, 'monitor-action'))).height).toBeGreaterThan((await box(el(page, 'monitor-name'))).height)
  await expect(el(page, 'monitor-stop')).toHaveCount(0)
  expect(midY(await box(el(page, 'monitor-name')))).toBeLessThan(midY(await box(triggerTitle)))
  await expect(el(page, 'monitor-trigger-type-0')).toHaveAttribute('aria-label', 'On interval')
  await expect(el(page, 'monitor-trigger-type-1')).toHaveAttribute('aria-label', 'On event')
  const actionTabs = el(page, 'monitor-action-type')
  expect(midY(await box(actionTitle))).toBeLessThan(midY(await box(actionTabs)))
  expect(midY(await box(actionTabs))).toBeLessThan(midY(await box(el(page, 'monitor-action'))))

  await save.click()
  await expect(el(page, 'monitor-editor-error'), 'Saving an empty monitor shows the daemon\'s validation error.').toBeVisible({ timeout: 5_000 })
  await monitorField(page, 'monitor-interval', '120')
  await monitorField(page, 'monitor-action', 'echo action')
  await monitorField(page, 'monitor-name', 'Issue monitor')
  await monitorField(page, 'monitor-directory', directory)
  await monitorField(page, 'monitor-timeout', '45')
  await monitorField(page, 'monitor-ttl', '3600')
  const deleteWhenDone = el(page, 'monitor-delete-when-done')
  await deleteWhenDone.scrollIntoViewIfNeeded()
  await deleteWhenDone.click()
  await save.click()
  await expect(el(page, 'monitor-new'), 'Saving returns to the popover.').toBeVisible({ timeout: 8_000 })
  const list = monitor(playhouse, 'list') as Monitor[]
  const id = list[0]?.id
  expect(id).toBeTruthy()
  const configuration = list[0].configuration
  expect(configuration.workingDirectory).toBe(directory)
  expect(configuration.intervalSeconds).toBe(120)
  expect(configuration.timeoutSeconds).toBe(45)
  expect(configuration.ttlSeconds).toBe(3600)
  expect(configuration.deleteWhenDone).toBe(true)
  await expect(el(page, `monitor-name-${id}`)).toBeVisible({ timeout: 5_000 })

  await monitorMenu(page, id, 'edit')
  await expect(el(page, 'monitor-name')).toBeVisible({ timeout: 5_000 })
  await expect(el(page, 'monitor-modal-title')).toHaveText('Edit Monitor')
  await attachScreenshot(page, CASE, 'Monitor editor — Interval')
  await monitorField(page, 'monitor-name', 'Renamed monitor')
  await save.click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  await expect(el(page, `monitor-name-${id}`)).toHaveText('Renamed monitor', { timeout: 5_000 })
  await monitorMenu(page, id, 'toggle')
  await expect(status(page, id)).toContainText('Disabled', { timeout: 5_000 })
  await expect(el(page, `monitor-indicator-idle-${id}`)).toBeVisible()
  await monitorMenu(page, id, 'toggle')
  await expect(status(page, id)).toContainText('Enabled', { timeout: 5_000 })

  const message = 'First notification ' + 'with details '.repeat(20) + 'end of message'
  const otherID = monitorID(playhouse, monitorConfig(playhouse, { name: 'Other monitor' }))
  monitor(playhouse, 'notify', otherID, '--message', 'Other monitor notification')
  monitor(playhouse, 'notify', id, '--message', message)
  monitor(playhouse, 'notify', id, '--message', 'Second notification')
  await exerciseMonitorTriggerEditor(page, playhouse, id, CASE)
  await openMonitors(page)
  const unread = el(page, `monitor-unread-${id}`)
  await expect(unread).toHaveText('2', { timeout: 8_000 })
  const otherUnread = el(page, `monitor-unread-${otherID}`)
  await expect(otherUnread).toHaveText('1', { timeout: 8_000 })
  await expect(sidebar).toHaveAttribute('aria-label', /3 unread/)
  expect(monitorGet(playhouse, id).unreadCount, 'Showing the counts marks nothing read.').toBe(2)
  // The window reads the list again only when a monitor changes, never on a timer. The last
  // notification's own refresh may still be on its way.
  await page.waitForTimeout(2_000)
  const listsBefore = windowMonitorLists(playhouse)
  expect(listsBefore, 'The diagnostics record the window\'s monitor.list reads.').toBeGreaterThan(0)
  await page.waitForTimeout(7_000)
  expect(windowMonitorLists(playhouse), 'With nothing changing, the window should not read the monitor list again.').toBe(listsBefore)
  await expect(page.getByText('First notification')).toHaveCount(0)
  await expect(page.getByText('Second notification')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'Monitors popover with unread progress')
  await attachPopoverScreenshot(page, page.locator('.ph-popover').filter({ has: unread }), CASE, 'Monitors popover with its side arrow and edge')
  const idle = el(page, `monitor-indicator-idle-${id}`)
  const name = el(page, `monitor-name-${id}`)
  expect(midX(await box(idle))).toBeLessThan((await box(name)).x)
  await attachElementScreenshot(el(page, `monitor-row-${id}`), CASE, 'Monitor row with unread count')

  const messages = monitor(playhouse, 'history', id) as { id: number; message: string }[]
  const olderID = messages[messages.length - 1].id
  await el(page, `monitor-open-${id}`).click()
  const older = el(page, `monitor-notification-${olderID}`)
  await expect(older).toBeVisible({ timeout: 8_000 })
  await expect(el(page, 'monitor-modal-title'), 'The history sheet is titled with the monitor\'s name.').toHaveText('Renamed monitor')
  await older.click()
  const full = el(page, 'monitor-notification-full')
  await expect(full).toBeVisible({ timeout: 8_000 })
  await expect(full).toContainText('end of message')
  await attachScreenshot(page, CASE, 'Expanded monitor notification')
  await el(page, 'monitor-history-back').click()
  await expect(visibleText(page, 'First notification')).toBeVisible({ timeout: 5_000 })
  await expect.poll(() => monitorGet(playhouse, id).unreadCount, { timeout: 8_000, message: 'Opening the history marks what it read as read.' }).toBe(0)
  const first = visibleText(page, 'First notification')
  const second = visibleText(page, 'Second notification')
  await expect(second).toBeVisible({ timeout: 8_000 })
  expect((await box(second)).y, 'The history lists the newest notification first.').toBeLessThan((await box(first)).y)
  await attachScreenshot(page, CASE, 'Monitor notification history')
  monitor(playhouse, 'notify', id, '--message', 'Notification received while history is open')
  expect(monitorGet(playhouse, id).unreadCount, 'A notification that arrives while the history is open stays unread.').toBe(1)
  await el(page, 'monitor-modal-close').click()
  await openMonitors(page)
  await expect(unread).toHaveText('1', { timeout: 8_000 })
  await el(page, `monitor-open-${id}`).click()
  await expect(visibleText(page, 'Notification received while history is open')).toBeVisible({ timeout: 8_000 })
  await expect.poll(() => monitorGet(playhouse, id).unreadCount, { timeout: 8_000 }).toBe(0)
  await el(page, 'monitor-modal-close').click()
  await openMonitors(page)
  await expect(unread).toHaveCount(0, { timeout: 8_000 })
  await expect(otherUnread).toHaveText('1')
  monitor(playhouse, 'remove', otherID)
  await monitorMenu(page, id, 'remove')
  await expect(el(page, 'monitor-confirm-remove')).toBeVisible({ timeout: 5_000 })
  await el(page, 'monitor-confirm-remove').click()
  await openMonitors(page)
  await expect(el(page, 'monitors-empty')).toBeVisible({ timeout: 8_000 })
  expect(playhouse.cliFailure('monitor', 'history', id).code, 'A removed monitor\'s history is gone.').toBe('not_found')
})

async function exerciseMonitorTriggerEditor(page: Page, playhouse: Playhouse, id: string, CASE: string) {
  const saved = () => monitorGet(playhouse, id)
  const trigger = () => saved().configuration.eventTrigger as Record<string, any> | undefined
  const save = el(page, 'monitor-save')
  const chooseEvent = async (name: string) => {
    await monitorField(page, 'monitor-events', name === '*' ? 'All app events' : name)
    const item = el(page, `monitor-event-${name === '*' ? 'all' : name}`)
    await expect(item).toBeVisible({ timeout: 5_000 })
    await item.click()
  }
  await monitorMenu(page, id, 'edit')
  await el(page, 'monitor-trigger-type-1').click()
  await expect(el(page, 'monitor-interval'), 'On event hides the interval.').toHaveCount(0)
  await save.click()
  await expect(el(page, 'monitor-editor-error')).toContainText('Choose at least one app event', { timeout: 5_000 })
  await monitorField(page, 'monitor-events', 'no-such-event')
  await expect(page.getByText('No matching app events')).toBeVisible()
  await expect(el(page, 'monitor-event-task.created')).toHaveCount(0)
  await monitorField(page, 'monitor-events', 'task.cre')
  await expect(el(page, 'monitor-event-task.created')).toBeVisible({ timeout: 5_000 })
  await expect(el(page, 'monitor-event-task.updated')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'Monitor event autocomplete')
  await el(page, 'monitor-event-task.created').click()
  await chooseEvent('*')
  await expect(el(page, 'monitor-remove-event-*'), 'All app events stands alone.').toBeVisible()
  await expect(el(page, 'monitor-remove-event-task.created')).toHaveCount(0)
  await chooseEvent('task.created')
  await chooseEvent('task.updated')
  await el(page, 'monitor-trigger-type-0').click()
  await expect(el(page, 'monitor-events'), 'On interval hides the events.').toHaveCount(0)
  await expect(el(page, 'monitor-interval').locator('input')).toHaveValue('120')
  await el(page, 'monitor-trigger-type-1').click()
  await expect(el(page, 'monitor-interval')).toHaveCount(0)
  await expect(el(page, 'monitor-remove-event-task.updated')).toBeVisible()
  await save.click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  expect(trigger()?.names).toEqual(['task.created', 'task.updated'])
  expect(saved().nextRun, 'An event monitor has no next poll.').toBeUndefined()

  await monitorMenu(page, id, 'edit')
  const first = el(page, 'monitor-remove-event-task.created')
  await expect(first, 'The editor reopens with its saved events.').toBeVisible({ timeout: 5_000 })
  const second = el(page, 'monitor-remove-event-task.updated')
  await expect(second).toBeVisible()
  await attachScreenshot(page, CASE, 'Monitor editor — Events')
  await attachElementScreenshot(el(page, 'monitor-events'), CASE, 'App events picker')
  await first.click()
  await expect(first).toHaveCount(0)
  await expect(second).toBeVisible()
  await el(page, 'monitor-modal-close').click()
  expect(trigger()?.names, 'Closing without saving keeps the saved events.').toEqual(['task.created', 'task.updated'])

  monitor(playhouse, 'disable', id)
  await monitorMenu(page, id, 'edit')
  await el(page, 'monitor-trigger-type-0').click()
  await expect(el(page, 'monitor-events')).toHaveCount(0)
  await monitorField(page, 'monitor-interval', '0')
  await save.click()
  await expect(el(page, 'monitor-editor-error')).toContainText('at least 1 second', { timeout: 5_000 })
  await monitorField(page, 'monitor-interval', '1')
  await save.click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  expect(trigger()).toBeUndefined()
  const configuration = saved().configuration
  expect(configuration.intervalSeconds).toBe(1)
  expect(configuration.timeoutSeconds).toBe(45)
  expect(configuration.ttlSeconds).toBe(3600)
  expect(configuration.deleteWhenDone).toBe(true)
  expect(saved().unreadCount, 'Editing the trigger keeps the notification history.').toBe(2)
  await monitorMenu(page, id, 'edit')
  await monitorField(page, 'monitor-interval', '180')
  await save.click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  monitor(playhouse, 'enable', id)
}

// case-contract: test_monitor_poll_lifecycle | The scheduler waits one interval before the first poll. A continuing stop check runs the action and publishes progress. A missed polling interval reports an error and schedules a later retry without running the action. A failed stop check skips the action and reports the error. An action can complete the monitor and preserve its history, disable a one-second monitor on its first scheduled run, or delete a monitor. TTL removes a disabled monitor.
test('test_monitor_poll_lifecycle', async ({ playhouse }) => {
  const CASE = 'test_monitor_poll_lifecycle'
  test.setTimeout(180_000)
  const id = monitorID(playhouse, monitorConfig(playhouse))
  const { page } = await launch(playhouse)
  await openMonitors(page)
  tick(playhouse, 1)
  await expect(status(page, id), 'The scheduler waits one interval before the first poll.').toContainText('Never run', { timeout: 5_000 })
  await expect(el(page, `monitor-indicator-idle-${id}`)).toBeVisible()
  tick(playhouse, 61)
  await expect(el(page, `monitor-unread-${id}`), 'The poll\'s action published progress.').toBeVisible({ timeout: 8_000 })
  await expect(el(page, `monitor-indicator-success-${id}`)).toBeVisible({ timeout: 8_000 })
  const current = monitorGet(playhouse, id)
  const recorded = await page.evaluate(iso => {
    const date = new Date(iso)
    return `${new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' }).format(date)} at ${new Intl.DateTimeFormat(undefined, { timeStyle: 'short' }).format(date)}`
  }, current.lastRun!)
  await expect(status(page, id), 'The row shows when the monitor last ran.').toContainText(recorded, { timeout: 5_000 })

  tick(playhouse, 185)
  await expect(el(page, `monitor-error-${id}`)).toContainText('Missed polling interval', { timeout: 8_000 })
  await expect(el(page, `monitor-indicator-failed-${id}`)).toBeVisible()
  const missed = monitorGet(playhouse, id)
  expect(missed.lastRun, 'A missed interval runs nothing.').toBe(current.lastRun)
  expect(Date.parse(missed.nextRun!)).toBeGreaterThan(Date.parse(current.nextRun!))
  tick(playhouse, 186)
  expect(monitorGet(playhouse, id).error).toBe('Missed polling interval')
  await attachScreenshot(page, CASE, 'Monitor with a missed polling interval')

  monitor(playhouse, 'edit', id, '--config', monitorConfig(playhouse, { stop: 'exit 2' }))
  await monitorMenu(page, id, 'run')
  await expect(el(page, `monitor-error-${id}`)).toContainText('Stop check failed (exit 2)', { timeout: 8_000 })
  await expect(el(page, `monitor-indicator-failed-${id}`)).toBeVisible()
  monitor(playhouse, 'edit', id, '--config', monitorConfig(playhouse, { stop: null, action: '"$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" stop' }))
  await monitorMenu(page, id, 'run')
  await expect(status(page, id)).toContainText('Done ·', { timeout: 8_000 })
  await expect(el(page, `monitor-indicator-success-${id}`)).toBeVisible()
  await el(page, `monitor-open-${id}`).click()
  await expect(visibleText(page, 'Poll action ran'), 'A completed monitor keeps its history.').toBeVisible({ timeout: 8_000 })
  expect((monitor(playhouse, 'history', id) as { message: string }[]).map(item => item.message)).toEqual(['Poll action ran'])
  await el(page, 'monitor-modal-close').click()

  const fast = monitorID(playhouse, monitorConfig(playhouse, { name: 'One-second check', stop: null, action: 'sleep 2' }))
  await monitorMenu(page, fast, 'run')
  monitor(playhouse, 'edit', fast, '--config', monitorConfig(playhouse, { name: 'One-second check', stop: null,
    action: '"$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" disable', interval: 1 }))
  await expect(status(page, fast), 'An action can disable a one-second monitor.').toContainText('Disabled', { timeout: 8_000 })
  const deleted = monitorID(playhouse, monitorConfig(playhouse, { name: 'Delete after action', stop: null,
    action: '"$PLAYHOUSE_CLI" monitor control "$PLAYHOUSE_MONITOR_ID" delete' }))
  await monitorMenu(page, deleted, 'run')
  await expect(el(page, `monitor-name-${deleted}`), 'An action can delete its monitor.').toHaveCount(0, { timeout: 8_000 })
  const expiring = monitorID(playhouse, monitorConfig(playhouse, { name: 'Short-lived monitor', ttl: 30 }))
  await monitorMenu(page, expiring, 'toggle')
  await expect(status(page, expiring)).toContainText('Disabled', { timeout: 5_000 })
  tick(playhouse, 31)
  await expect(el(page, `monitor-name-${expiring}`), 'TTL removes a disabled monitor.').toHaveCount(0, { timeout: 8_000 })
  await expect(el(page, `monitor-name-${id}`)).toBeVisible()
})

// case-contract: test_monitor_resumes_task_on_done_event | An event monitor ignores Done transitions of other tasks and interval ticks, then sends a follow-up to a Waiting Response task once its specified prerequisite moves to Done. Repeating the transition leaves one follow-up, and monitor delivery works with the pull request mode service disabled.
test('test_monitor_resumes_task_on_done_event', async ({ playhouse }) => {
  const CASE = 'test_monitor_resumes_task_on_done_event'
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // launchApp(defaultParent:): the repository suggestions folder, which a send without a repository needs.
  workingDirectory(playhouse)
  playhouse.cli('settings', 'set-parent', join(playhouse.root, 'fixtures'))
  const task = (name: string) => playhouse.cli<{ id: string }>('task', 'create', '--title', name, '--prompt', fixtureTaskPrompt, '--provider', 'codex').id
  const source = task('Prerequisite')
  const other = task('Other task')
  const waiting = task('Waiting task')
  playhouse.seedTaskStatus('Review', [source, other])
  playhouse.cli('plugin', 'disable', '--id', 'pull-request-mode')
  const message = 'Resume after the prerequisite'
  const action = `"$PLAYHOUSE_CLI" conversation send ${waiting} --message "${message}" --answer color=Blue --answer token=fixture-secret`
  const id = monitorID(playhouse, monitorConfig(playhouse, { name: 'Resume Waiting task', action,
    eventTrigger: { name: 'task.statusChanged', fields: { taskID: source, to: 'Done' }, once: true } }))
  const { page } = await launch(playhouse)
  await completeTaskWithFixtureAnswers(playhouse, page, waiting, { reportCompletedOutcome: false })
  playhouse.cli('task', 'move', other, 'Done')
  tick(playhouse, 61)
  await openMonitors(page)
  await expect(status(page, id), 'Another task\'s Done transition and interval ticks leave the monitor waiting.').toContainText('Never run', { timeout: 5_000 })
  await closeMonitors(page)
  // moveTaskToDone: the prerequisite's card dragged to the Done drawer.
  const prerequisite = el(page, `task-card-${source.toUpperCase()}`)
  await expect(prerequisite).toBeVisible({ timeout: 10_000 })
  await dragToDone(page, prerequisite)
  await expect.poll(() => playhouse.cli('task', 'get', source).status, { timeout: 15_000 }).toBe('Done')
  await openMonitors(page)
  await expect(status(page, id), 'The prerequisite\'s Done transition runs the monitor.').toContainText(/^Done ·/, { timeout: 30_000 })
  playhouse.seedTaskStatus('Review', [source])
  playhouse.cli('task', 'move', source, 'Done')
  await closeMonitors(page)
  await openTask(page, 'Waiting task')
  const followUp = page.locator('[data-testid^="user-message-"]').filter({ hasText: message })
  await expect(followUp.first(), 'The follow-up reaches the Waiting Response task.').toBeAttached({ timeout: 10_000 })
  const history = playhouse.cli('conversation', 'history', waiting).messages as { role: string; text: string }[]
  expect(history.filter(item => item.role === 'user' && item.text === message).length, 'Repeating the transition leaves one follow-up.').toBe(1)
  await attachScreenshot(page, CASE, 'The event monitor resumed the Waiting Response task')
  await returnToBoard(page)
})

// case-contract: test_monitor_subscribes_to_app_events | Named and wildcard monitors react to app launch, targeted plugin state changes and committed task creation, edits, status changes and deletion without interval polling. Payload filters ignore unrelated tasks, and actions receive the triggering event and its identifying fields. Legacy payload filters survive edits and can be cleared. A multi-event monitor receives each selected event and its payload, ignores an unselected event, and completes after its next successful action when switched to Run once.
test('test_monitor_subscribes_to_app_events', async ({ playhouse }) => {
  const CASE = 'test_monitor_subscribes_to_app_events'
  test.setTimeout(300_000)
  const subscribe = (name: string, event: string, expected: string, fields?: Record<string, string>, payloadValue?: string) => {
    let action = `grep -Fq '"${expected}"' "$PLAYHOUSE_MONITOR_EVENT_FILE" || exit 1`
    if (payloadValue) action += `\ngrep -Fiq "${payloadValue}" "$PLAYHOUSE_MONITOR_EVENT_FILE"`
    const trigger: Record<string, unknown> = { name: event, once: true }
    if (fields) trigger.fields = fields
    return monitorID(playhouse, monitorConfig(playhouse, { name, action, eventTrigger: trigger }))
  }
  const statusContains = async (page: Page, id: string, text: string) =>
    expect(status(page, id)).toContainText(text, { timeout: 20_000 })

  const launched = subscribe('App launched', 'app.launched', 'app.launched')
  const { page } = await launch(playhouse)
  const created = subscribe('Task created', 'task.created', 'task.created', { title: 'Watched task' })
  playhouse.createTaskFixture('Other task')
  tick(playhouse, 61)
  await openMonitors(page)
  await statusContains(page, launched, 'Done')
  await statusContains(page, created, 'Never run')
  await attachScreenshot(page, CASE, 'App launch delivered and unrelated task ignored')
  await attachElementScreenshot(status(page, created), CASE, 'Task filter waiting for a match')
  await closeMonitors(page)
  const other = playhouse.taskID('Other task')
  playhouse.seedTaskStatus('Review', [other])
  const moved = subscribe('Task status changed', '*', 'task.statusChanged', { taskID: other }, 'Done')
  playhouse.cli('task', 'move', other, 'Done')
  await openMonitors(page)
  await statusContains(page, moved, 'Done')
  await attachScreenshot(page, CASE, 'Wildcard monitor received a status transition')
  await closeMonitors(page)
  monitor(playhouse, 'remove', moved)
  playhouse.createTaskFixture('Watched task')
  const watched = playhouse.taskID('Watched task')
  await openMonitors(page)
  await statusContains(page, created, 'Done')
  await closeMonitors(page)
  const updated = subscribe('Task updated', '*', 'task.updated', { title: 'Renamed task' }, watched)
  playhouse.cli('task', 'rename', watched, '--title', 'Renamed task')
  await openMonitors(page)
  await statusContains(page, updated, 'Done')
  await closeMonitors(page)
  const deleted = subscribe('Task deleted', '*', 'task.deleted', { taskID: watched }, watched)
  // deleteTaskFromContextMenu, then the confirmation.
  const target = card(page, 'Renamed task')
  await expect(target).toBeVisible({ timeout: 10_000 })
  await target.click({ button: 'right' })
  await el(page, 'delete-task-menu-item').click()
  const confirm = el(page, 'confirm-delete-task-button')
  await expect(confirm).toBeVisible({ timeout: 10_000 })
  await confirm.click()
  await openMonitors(page)
  await statusContains(page, deleted, 'Done')
  await attachScreenshot(page, CASE, 'App event monitors completed')
  await attachElementScreenshot(el(page, 'monitors-list'), CASE, 'Completed launch and task event monitor rows')
  await closeMonitors(page)
  const changed = subscribe('Plugin state changed', 'plugin.stateChanged', 'plugin.stateChanged',
    { pluginID: 'pull-request-mode', key: 'monitor-fixture' }, 'value from plugin')
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', 'monitor-fixture', '--value', '"value from plugin"')
  await openMonitors(page)
  await statusContains(page, changed, 'Done')
  await attachScreenshot(page, CASE, 'Targeted plugin state event delivered')
  await monitorMenu(page, changed, 'edit')
  await expect(el(page, 'monitor-unfilter-events'), 'A legacy payload filter is shown with a way to clear it.').toBeVisible({ timeout: 5_000 })
  await expect(el(page, 'monitor-stop')).toHaveCount(0)
  await el(page, 'monitor-save').click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  expect(monitorGet(playhouse, changed).configuration.eventTrigger?.fields?.key, 'Saving keeps the legacy filter.').toBe('monitor-fixture')
  await monitorMenu(page, changed, 'edit')
  await el(page, 'monitor-unfilter-events').click()
  await el(page, 'monitor-save').click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  const unfiltered = monitorGet(playhouse, changed).configuration.eventTrigger
  expect(unfiltered?.names).toEqual(['plugin.stateChanged'])
  expect(unfiltered?.fields).toBeUndefined()
  await closeMonitors(page)

  const action = '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "$(cat "$PLAYHOUSE_MONITOR_EVENT_FILE")"'
  const multi = monitorID(playhouse, monitorConfig(playhouse, { name: 'Multiple events', action, eventTrigger: { names: ['task.created', 'task.updated'] } }))
  const unrelated = subscribe('Unselected event', 'app.launched', 'app.launched')
  playhouse.cli('plugin', 'event', 'app.launched')
  await openMonitors(page)
  await statusContains(page, unrelated, 'Done')
  await statusContains(page, multi, 'Never run')
  await closeMonitors(page)
  // createTaskFixture clears its prompt in a second write, which itself emits task.updated.
  // The first update observed by this subscription must be the explicit rename below.
  const multiTask = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Multi-event task', '--prompt', 'Watch the rename.').id
  const unread = async (count: number) => {
    await openMonitors(page)
    try {
      await expect(el(page, `monitor-unread-${multi}`)).toHaveText(String(count), { timeout: 20_000 })
    } catch (error) {
      const events = (monitor(playhouse, 'history', multi) as { message: string }[]).map(item => item.message)
      throw new Error(`${error}\nEvent history: ${JSON.stringify(events)}`)
    }
    await expect.poll(() => monitorGet(playhouse, multi).running, { timeout: 20_000 }).toBe(false)
    await closeMonitors(page)
  }
  await unread(1)
  playhouse.cli('task', 'rename', multiTask, '--title', 'Multi-event renamed')
  await unread(2)
  const messages = (monitor(playhouse, 'history', multi) as { message: string }[]).map(item => item.message)
  expect(messages.length).toBe(2)
  expect(messages[0].includes('task.updated') && messages[0].includes('Multi-event renamed')).toBe(true)
  expect(messages[1].includes('task.created') && messages[1].includes('Multi-event task')).toBe(true)
  expect(messages.every(text => text.toLowerCase().includes(multiTask.toLowerCase()))).toBe(true)
  await monitorMenu(page, multi, 'edit')
  const runOnce = el(page, 'monitor-run-once')
  await runOnce.scrollIntoViewIfNeeded()
  await runOnce.click()
  await expect(runOnce, 'Run once should toggle before saving').toHaveAttribute('aria-checked', 'true', { timeout: 3_000 })
  await el(page, 'monitor-save').click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  expect(monitorGet(playhouse, multi).configuration.eventTrigger?.once).toBe(true)
  playhouse.cli('task', 'rename', multiTask, '--title', 'Multi-event final')
  await openMonitors(page)
  await statusContains(page, multi, 'Done')
  const afterCompletion = subscribe('Event after completion', 'task.created', 'task.created', { title: 'Ignored after completion' })
  playhouse.createTaskFixture('Ignored after completion')
  await expect.poll(() => monitorGet(playhouse, afterCompletion).completed, { timeout: 20_000 }).toBe(true)
  expect(monitorGet(playhouse, multi).unreadCount, 'A completed Run once monitor ignores later events.').toBe(3)
})

// case-contract: test_monitor_timeout_cancel_and_recover | A poll times out and reports an error, disabling a running monitor cancels it, and a daemon restart records an interrupted poll and waits until the next interval to retry.
test('test_monitor_timeout_cancel_and_recover', async ({ playhouse }) => {
  const CASE = 'test_monitor_timeout_cancel_and_recover'
  test.setTimeout(180_000)
  const script = '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll started"; sleep 30'
  const id = monitorID(playhouse, monitorConfig(playhouse, { action: script, timeout: 2 }))
  let { app, page } = await launch(playhouse)
  await monitorMenu(page, id, 'run')
  await expect(el(page, `monitor-error-${id}`)).toContainText('The monitor poll timed out.', { timeout: 10_000 })

  monitor(playhouse, 'edit', id, '--config', monitorConfig(playhouse, { action: script }))
  await monitorMenu(page, id, 'run')
  await expect(status(page, id)).toContainText('Running', { timeout: 8_000 })
  await expect(el(page, `monitor-indicator-running-${id}`)).toBeVisible()
  await attachScreenshot(page, CASE, 'Monitor polling in progress')
  await expect.poll(() => (monitor(playhouse, 'history', id) as unknown[]).length, { timeout: 8_000 }).toBe(2)
  await monitorMenu(page, id, 'toggle')
  await expect(status(page, id), 'Disabling a running monitor cancels its poll.').toContainText('Disabled', { timeout: 8_000 })
  await monitorMenu(page, id, 'toggle')
  await monitorMenu(page, id, 'run')
  await expect(status(page, id)).toContainText('Running', { timeout: 8_000 })
  await expect.poll(() => (monitor(playhouse, 'history', id) as unknown[]).length, { timeout: 8_000 }).toBe(3)
  await killDaemon(playhouse)
  await app.close();
  ({ app, page } = await launch(playhouse))
  await openMonitors(page)
  await expect(el(page, `monitor-error-${id}`), 'The next daemon records the interrupted poll.').toContainText('Poll interrupted', { timeout: 8_000 })
  const recovered = monitorGet(playhouse, id)
  expect(recovered.error).toBe('Poll interrupted')
  tick(playhouse, 1)
  expect(monitorGet(playhouse, id).lastRun, 'The recovered monitor waits for its next interval.').toBe(recovered.lastRun)
})

/**
 * assertMonitorPrompt: a prompt action on `provider`'s monitor fixture, chosen and configured in
 * the editor (provider menu, catalog model and High effort), then run, then edited through the CLI
 * to legacy stop prompts that request input or finish the monitor.
 */
async function assertMonitorPrompt(playhouse: Playhouse, provider: 'claude' | 'codex' | 'opencode') {
  const CASE = `test_monitor_${provider}_unattended_prompt`
  const sources = join(repositoryRoot, 'scripts/fixtures')
  const directory = join(playhouse.root, 'fixtures', 'monitor-providers')
  mkdirSync(directory, { recursive: true })
  for (const module of readdirSync(sources).filter(name => /_fixture_.*\.py$/.test(name))) copyFileSync(join(sources, module), join(directory, module))
  const executable = join(directory, `${provider}-monitor`)
  if (provider === 'codex') {
    copyFileSync(join(sources, 'codex-app-server-fixture.py'), executable)
    copyFileSync(join(sources, 'monitor-provider-fixture.py'), join(directory, 'codex-monitor-action'))
  } else {
    copyFileSync(join(sources, provider === 'opencode' ? 'opencode-serve-fixture.py' : 'monitor-provider-fixture.py'), executable)
  }
  chmodSync(executable, 0o755)
  const label = provider === 'opencode' ? 'OpenCode protocol' : provider === 'claude' ? 'Claude Code protocol' : 'Codex protocol'
  writeFileSync(join(directory, `.playhouse-${provider}-fixture-owner`), `Playhouse test owns this ${label} fixture (v1).\n`)
  playhouse.env[`PLAYHOUSE_E2E_${provider.toUpperCase()}_EXECUTABLE`] = executable
  const config = (stop: string) => monitorConfig(playhouse, { stop, action: 'Publish progress', kind: 'prompt', provider })

  const { page } = await launch(playhouse)
  await openMonitors(page)
  await el(page, 'monitor-new').click()
  await expect(el(page, 'monitor-save')).toBeVisible({ timeout: 8_000 })
  const modelPicker = el(page, 'monitor-model-picker-menu')
  await expect(modelPicker, 'A Bash action has no model picker.').toHaveCount(0)
  await el(page, 'monitor-action-type').getByRole('radio', { name: 'Prompt' }).click()
  const displayName = provider === 'opencode' ? 'OpenCode' : provider === 'claude' ? 'Claude' : 'Codex'
  const providerMenu = el(page, 'monitor-provider')
  await providerMenu.scrollIntoViewIfNeeded()
  await providerMenu.click()
  await el(page, `monitor-provider-${provider}`).click()
  await expect(providerMenu).toHaveAttribute('data-accessibility-value', displayName)
  await monitorField(page, 'monitor-name', 'Issue monitor')
  await monitorField(page, 'monitor-directory', workingDirectory(playhouse))
  await monitorField(page, 'monitor-action', 'Publish progress with prompt settings')
  const [model, modelName] = provider === 'opencode' ? ['fixture/deep', 'Fixture Deep'] : provider === 'codex' ? ['gpt-6-sol', 'GPT-6 Sol'] : ['monitor-test-model', 'Claude Monitor Model']
  await modelPicker.scrollIntoViewIfNeeded()
  await modelPicker.click()
  const customModel = el(page, 'monitor-custom-model')
  await expect(customModel).toBeVisible({ timeout: 5_000 })
  const effortSlider = el(page, 'monitor-model-effort-slider')
  if (provider === 'opencode') {
    await customModel.locator('input').fill('malformed')
    await page.keyboard.press('Escape')
    await expect(effortSlider).toHaveCount(0, { timeout: 5_000 })
    await el(page, 'monitor-save').click()
    const error = el(page, 'monitor-editor-error')
    await expect(error, 'An invalid OpenCode model ID prevents creation.').toContainText('provider/model', { timeout: 5_000 })
    await attachScreenshot(page, CASE, 'OpenCode monitor model validation')
    expect(monitor(playhouse, 'list')).toEqual([])
    await modelPicker.click()
  }
  const listed = (playhouse.cli<{ id: string }[]>('monitor', 'models', '--provider', provider, '--directory', workingDirectory(playhouse)))
  expect(listed.map(option => option.id), 'The provider catalog lists the model.').toContain(model)
  const catalogOption = el(page, `monitor-model-option-${model}`)
  await expect(catalogOption, 'The picker lists the provider catalog\'s models.').toBeVisible({ timeout: 15_000 })
  await expect(catalogOption).toContainText(modelName)
  await catalogOption.click()
  await expect(catalogOption).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
  const sliderBox = await box(effortSlider)
  await effortSlider.click({ position: { x: sliderBox.width * (provider === 'opencode' ? 0.97 : 0.75), y: sliderBox.height / 2 } })
  await expect(el(page, 'monitor-selected-model-effort')).toHaveText('High', { timeout: 5_000 })
  await attachScreenshot(page, CASE, `${displayName} monitor model picker options`)
  await page.keyboard.press('Escape')
  await expect(effortSlider).toHaveCount(0, { timeout: 5_000 })
  await el(page, 'monitor-save').click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  const list = monitor(playhouse, 'list') as Monitor[]
  const id = list[0].id
  const saved = list[0].configuration
  expect(saved.provider).toBe(provider)
  expect(saved.model).toBe(model)
  expect(saved.effort).toBe('high')
  expect(saved.stopCondition).toBeUndefined()
  expect(saved.action.kind).toBe('prompt')
  await monitorMenu(page, id, 'edit')
  // The button redraws once the catalog names the saved model.
  await expect(modelPicker, 'The editor reopens with the saved model.').toHaveAttribute('data-accessibility-value', modelName, { timeout: 8_000 })
  await modelPicker.scrollIntoViewIfNeeded()
  await expect(modelPicker).toHaveAttribute('aria-label', /effort: High/)
  await attachScreenshot(page, CASE, `${displayName} monitor editor model and effort`)
  await attachElementScreenshot(modelPicker, CASE, `${displayName} monitor model and effort`)
  await el(page, 'monitor-save').click()
  await expect(el(page, 'monitor-new')).toBeVisible({ timeout: 8_000 })
  await monitorMenu(page, id, 'run')
  await expect(el(page, `monitor-unread-${id}`), 'The prompt action published progress.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => monitorGet(playhouse, id).running, { timeout: 8_000 }).toBe(false)

  const cleared = (monitor(playhouse, 'edit', id, '--config', config('Request input')) as Monitor).configuration
  expect(cleared.model, 'A replacement configuration clears the model override.').toBeUndefined()
  expect(cleared.effort).toBeUndefined()
  await monitorMenu(page, id, 'run')
  await expect(el(page, `monitor-error-${id}`)).toContainText('requested user input', { timeout: 8_000 })
  monitor(playhouse, 'edit', id, '--config', config('Finish monitoring'))
  await monitorMenu(page, id, 'run')
  await expect(status(page, id)).toContainText('Done ·', { timeout: 8_000 })
  await el(page, `monitor-open-${id}`).click()
  await expect(visibleText(page, `${provider} action ran`)).toBeVisible({ timeout: 8_000 })
  expect((monitor(playhouse, 'history', id) as { message: string }[]).map(item => item.message)).toEqual([`${provider} action ran`])
}

// case-contract: test_monitor_claude_unattended_prompt | A fresh unattended Claude action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
test('test_monitor_claude_unattended_prompt', async ({ playhouse }) => {
  test.setTimeout(180_000)
  await assertMonitorPrompt(playhouse, 'claude')
})

// case-contract: test_monitor_codex_unattended_prompt | A fresh unattended Codex action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
test('test_monitor_codex_unattended_prompt', async ({ playhouse }) => {
  test.setTimeout(180_000)
  await assertMonitorPrompt(playhouse, 'codex')
})

// case-contract: test_monitor_opencode_unattended_prompt | An invalid OpenCode model ID prevents creation. A fresh unattended OpenCode action prompt uses the provider catalog and saves its model and effort and uses them to publish progress without a stop check. A replacement configuration can clear both overrides. A legacy stop prompt can request input or finish the monitor without repeating the action.
test('test_monitor_opencode_unattended_prompt', async ({ playhouse }) => {
  test.setTimeout(180_000)
  await assertMonitorPrompt(playhouse, 'opencode')
})

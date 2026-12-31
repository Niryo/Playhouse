import type { Locator, Page } from '@playwright/test'
import { alertNamed, attachElementScreenshot, attachScreenshot, card as cardNamed } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { clickPluginMenuItem, pluginMenuItem, pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { box, refocusApp, sleep, taskCardButtonSource, taskCardPluginSource, waitForStableFrame } from './support/pluginServices'
import { settleFixturePrompt } from './support/transcript'

/**
 * The taskItem placement (PlayhouseUITests+Cases31): an inline and a popover plugin on every
 * card, run in the daemon's plugin runtime with the card's task; the card's plugin keeps running
 * as the card moves between columns (PluginRuntimeKeepAlive), hears task.statusChanged and the
 * window's app.focus through Playhouse.throttle; only a card's plugin may move its task or raise
 * the board's alert. The Codex fixture's plan-mode turn and a Claude fixture turn move tasks from
 * the providers' own callbacks, whose moves are published to the services.
 */

const task = (playhouse: Playhouse, id: string) => playhouse.cli<{ status: string; title: string }>('task', 'get', id)

async function openTask(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) await back.click()
  const card = cardNamed(page, title)
  await card.scrollIntoViewIfNeeded()
  await card.click({ position: { x: 24, y: 14 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 15_000 })
  await settleFixturePrompt(page)
}

const overlaps = (a: { y: number; height: number }, b: { y: number; height: number }) => a.y < b.y + b.height && b.y < a.y + a.height
const contains = (outer: { x: number; y: number; width: number; height: number }, inner: { x: number; y: number; width: number; height: number }) =>
  inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.x + inner.width <= outer.x + outer.width + 0.5 && inner.y + inner.height <= outer.y + outer.height + 0.5

const CASE = 'test_plugin_task_card_placement_events_and_throttle'
// case-contract: test_plugin_task_card_placement_events_and_throttle | A plugin installed at the taskItem placement (inline or as a button) is valid and runs with its card's task as `props.task`. Playhouse.on delivers app events to a plugin's listeners: task.statusChanged with {taskID, from, to} when its task moves between columns, app.focus when the app comes to the front, and plugin.stateChanged with {pluginID, key, value} when a saved value changes; `plugin render --event @<name>[:json]` reports how many listeners heard each, and the function Playhouse.on returns stops listening. Playhouse.throttle(fn, seconds) runs the first call at once and collapses the calls made within its cooldown into one trailing call with the latest arguments when the cooldown ends. `plugin event <name> [--payload <json>]` hands an app event to the built-in plugins' services; an unknown name is invalid_argument and a payload that is not a JSON object is a usage error. In the window, an installed task card plugin renders on every card, a Backlog card included, in the bottom row beside the built-in mode pill, which a Backlog card in a repository shows too so its mode can be preset (with no other pull request controls yet; with an installed plugin showing, the Backlog card keeps that row below its time), shows its task's status, hears the task move to Review and probes through its throttle, and probes through it again when the app comes back to the front (the window's app.focus), repeated focuses within its cooldown collapsing into at most two probes; a task card plugin with a button opens a popover showing its card's task. Only a task card's plugin may call ui.moveTask (which moves its task as dragging the card does) and ui.alert (which shows the board's alert); from the conversation sidebar or the board's sidebar they are unavailable, and a task card cannot use the composer, openDiff or refreshWorkspace, the same in `plugin render`, which records each call in hostCalls, and in the window. The Plugins menu lists the card's built-ins, and disabling the built-in Pull request mode removes the card's mode pill while installed task card plugins stay, until it is enabled again. A turn's move of its task, on Codex and on Claude, is published to the services from the provider's own callbacks, and no move is dropped. Plugins have no ui.resolveConflicts any more (Green mode fixes pull request conflicts): `typeof Playhouse.ui.resolveConflicts` is undefined in `plugin render` and in the window.
test('test_plugin_task_card_placement_events_and_throttle', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const claude = playhouse.claudeFixture('claude-fixture-ui-card-move')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  writeInstalledPlugin(playhouse, 'card-probe', taskCardPluginSource, { placement: 'taskItem', presentation: 'inline', name: 'Card Probe', icon: 'eye' })
  writeInstalledPlugin(playhouse, 'card-button', taskCardButtonSource, { placement: 'taskItem', presentation: 'popover', name: 'Card Button', icon: 'tag' })
  writeInstalledPlugin(playhouse, 'sidebar-button', taskCardButtonSource, { placement: 'conversationSidebar', presentation: 'popover', name: 'Sidebar Button', icon: 'tag' })
  writeInstalledPlugin(playhouse, 'board-button', taskCardButtonSource, { placement: 'mainSidebar', presentation: 'popover', name: 'Board Button', icon: 'tag' })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const refreshed = refreshPlugins(playhouse) as Record<string, any>[]
  for (const [pluginID, presentation] of [['card-probe', 'inline'], ['card-button', 'popover']]) {
    const plugin = refreshed.find(candidate => candidate.id === pluginID)
    expect(plugin?.placement).toBe('taskItem')
    expect(plugin?.presentation).toBe(presentation)
    expect(plugin?.valid, JSON.stringify(plugin)).toBe(true)
  }

  // In a repository, so the started card has the built-in pull request controls.
  const primary = playhouse.repository('primary')
  const taskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Task card plugin', '--prompt', fixtureTaskPrompt, '--repo', primary).id
  const card = el(`task-card-${taskID}`)
  await expect(card).toBeVisible({ timeout: 10_000 })
  const cardRow = el(`task-card-plugins-${taskID}`)
  const surface = cardRow.getByTestId('plugin-surface-card-probe')
  const status = cardRow.getByTestId('card-status')
  await expect(surface, 'An installed task card plugin shows on every card, a Backlog one too.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => pluginText(status), { timeout: 10_000, message: "The Backlog card's plugin gets its task." }).toBe('Backlog')
  await expect(cardRow.getByTestId(`task-pr-mode-${taskID}`), 'A Backlog card in a repository shows the mode pill beside the plugin, so its mode can be preset.')
    .toBeAttached({ timeout: 10_000 })
  await expect(el(`task-create-pr-${taskID}`), 'A Backlog card has no other built-in pull request controls yet.').toHaveCount(0)
  // With an installed plugin showing, a Backlog card keeps its plugins on their own row below the time.
  const backlogTime = el(`task-created-time-${taskID}`)
  await expect(backlogTime, 'The Backlog card shows its time.').toBeVisible({ timeout: 5_000 })
  expect((await box(surface)).y, 'A Backlog card with an installed plugin keeps its plugins below the time.')
    .toBeGreaterThanOrEqual((await box(backlogTime)).y + (await box(backlogTime)).height - 0.5)
  await attachElementScreenshot(card, CASE, 'Task card plugin on a Backlog card')
  // Manual mode: the move to Review below opens no pull request.
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', taskID, '--value', '"manual"')

  // Started, the card's bottom row runs the plugin with its task.
  playhouse.cli('conversation', 'send', taskID, '--message', 'Please ask your questions.', '--mode', 'plan',
    '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  expect(task(playhouse, taskID).status).toBe('Waiting Response')
  await expect(surface, "A started task's card renders the task card plugin in its bottom row.").toBeVisible({ timeout: 10_000 })
  await expect(el('plugin-entry-card-probe'), 'An inline task card plugin has no entry button.').toHaveCount(0)
  await expect.poll(() => pluginText(status), { timeout: 10_000, message: "The plugin gets its card's task." }).toBe('Waiting Response')
  const titleRow = el(`task-title-${taskID}`)
  expect((await box(surface)).y, "The plugin row sits below the card's title.").toBeGreaterThanOrEqual((await box(titleRow)).y + (await box(titleRow)).height - 0.5)
  const modePill = cardRow.getByTestId(`task-pr-mode-${taskID}`)
  await expect(modePill, 'The started card shows the built-in mode pill.').toBeVisible({ timeout: 10_000 })
  expect(overlaps(await box(surface), await box(modePill)), 'The plugin sits in the same row as the built-in pull request controls.').toBe(true)
  expect(contains(await box(card), await box(modePill)) && contains(await box(card), await box(surface)), 'Both are inside the card.').toBe(true)
  expect(await card.evaluate(card => card.parentElement!.scrollWidth - card.parentElement!.clientWidth), 'All card content fits horizontally').toBeLessThanOrEqual(0)
  expect((await box(status)).height).toBeGreaterThan(14)
  expect(contains(await box(card), await box(status))).toBe(true)
  expect((await box(card)).height).toBeGreaterThan((await box(status)).height + (await box(titleRow)).height)
  for (const id of ['card-status', 'card-probes', 'card-focus']) {
    const child = await box(cardRow.getByTestId(id))
    expect(child.x + child.width).toBeLessThanOrEqual((await box(card)).x + (await box(card)).width - 12)
    expect(child.width).toBeGreaterThan(0)
  }
  await attachElementScreenshot(card, CASE, "Task card plugin in a Waiting Response card's bottom row")

  // A task card plugin with a button opens with its card's task.
  const entry = cardRow.getByTestId('plugin-entry-card-button')
  await expect(entry, 'A popover task card plugin has an entry button on the card.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(entry, "The card's bottom row settles before opening the popover.")
  await entry.click()
  const buttonTask = el('button-task')
  await expect.poll(async () => (await buttonTask.count()) ? pluginText(buttonTask) : 'absent', { timeout: 10_000, message: "The popover gets its card's task." })
    .toBe('Task card plugin')
  expect(await pluginText(el('button-api')), 'Plugins have no ui.resolveConflicts: Green mode fixes pull request conflicts.').toBe('resolveConflicts: undefined')
  await attachScreenshot(page, CASE, 'Task card plugin opened from its card button')
  // The board answers a card plugin's alert; a task card has no composer.
  const buttonResult = el('button-result')
  const composeButton = el('button-compose')
  await waitForStableFrame(composeButton, 'The popover has stopped moving before its button is clicked.')
  await composeButton.click()
  await expect.poll(async () => (await buttonResult.count()) ? pluginText(buttonResult) : 'popover closed', { timeout: 5_000, message: 'A task card has no composer.' })
    .toBe('composer: unavailable')
  for (const [button, name] of [['button-diff', 'openDiff'], ['button-refresh', 'refreshWorkspace']] as const) {
    await el(button).click()
    await expect.poll(() => pluginText(buttonResult)).toBe(name + ': unavailable')
  }
  expect(task(playhouse, taskID).status, 'The composer click reached no other button, such as moveTask.').toBe('Waiting Response')
  await el('button-alert').click()
  const alert = alertNamed(page, 'Card plugin alert')
  await expect(alert, 'ui.alert from a card plugin shows the board\'s alert.').toBeVisible({ timeout: 10_000 })
  await expect(alert.getByText('Card plugin alert', { exact: true })).toBeVisible()
  await expect(alert.getByText('Raised from the task card.', { exact: true })).toBeVisible()
  await attachScreenshot(page, CASE, "A task card plugin's ui.alert")
  await alert.getByRole('button', { name: 'OK', exact: true }).click()
  await expect(alert, "OK closes the card plugin's alert.").toHaveCount(0, { timeout: 15_000 })
  // The board's alert can close the popover behind it; reopened, the plugin renders afresh.
  const popoverStayed = await buttonTask.count() > 0
  if (!popoverStayed) await entry.click()
  await expect.poll(async () => (await buttonTask.count()) ? pluginText(buttonResult) : 'absent', { timeout: 5_000 }).toBe(popoverStayed ? 'alert: ok' : 'idle')

  // ui.moveTask moves the card's task as dragging it does; the move to Review reaches the inline
  // plugin as task.statusChanged, which probes through its throttle. The plugin keeps running as
  // its card changes columns, so it counts on from the earlier moves' probes.
  const probes = cardRow.getByTestId('card-probes')
  const probeCount = async (locator: Locator) => Number((await pluginText(locator)).split(' ').pop()) ?? -1
  const probesBeforeMove = await probeCount(probes)
  expect(probesBeforeMove, await pluginText(probes)).toBeGreaterThanOrEqual(0)
  await el('button-move').click()
  await expect.poll(() => task(playhouse, taskID).status, { timeout: 10_000, message: "ui.moveTask moves the card's task to Review." }).toBe('Review')
  if (await buttonTask.count()) await page.keyboard.press('Escape')
  await expect(buttonTask).toHaveCount(0, { timeout: 5_000 })
  // The card now sits in the Review column, which may be scrolled off the board.
  await card.scrollIntoViewIfNeeded()
  const log = cardRow.getByTestId('card-log')
  await expect.poll(() => pluginText(log), { timeout: 10_000, message: 'The plugin hears its task move between columns.' }).toContain('Waiting Response to Review')
  await expect.poll(() => pluginText(status), { timeout: 10_000 }).toBe('Review')
  // An earlier move's probe may hold the 10-second cooldown; the move's call then runs when it ends.
  await expect.poll(() => pluginText(log), { timeout: 15_000 }).toContain('Waiting Response to Review, probe move')
  expect(await probeCount(probes), 'The throttled probe ran.').toBeGreaterThan(probesBeforeMove)
  await attachElementScreenshot(card, CASE, 'Task card plugin heard the move to Review')
  // Coming back to the front reaches the card's plugin as app.focus. Three focuses within the
  // throttle's 10-second cooldown probe at most twice.
  const focusCount = cardRow.getByTestId('card-focus')
  const focusesBefore = await probeCount(focusCount)
  const focusStart = Date.now()
  for (let index = 0; index < 3; index++) await refocusApp(app)
  expect(Date.now() - focusStart, 'The three focuses land within one cooldown.').toBeLessThan(10_000)
  await expect.poll(() => probeCount(focusCount), { timeout: 15_000, message: "The window hands app.focus to the card's plugin." }).toBeGreaterThan(focusesBefore)
  await sleep(Math.max(0, 11_000 - (Date.now() - focusStart)))
  expect(await probeCount(focusCount), `The throttle collapses the three focuses: ${await pluginText(log)}`).toBeLessThanOrEqual(focusesBefore + 2)
  expect(await probeCount(focusCount)).toBeGreaterThanOrEqual(focusesBefore + 1)
  await attachElementScreenshot(card, CASE, 'Task card plugin probed on focus through its throttle')
  await attachScreenshot(page, CASE, 'Board with a task card plugin')

  // The card's controls are built-in plugins: disabling the mode pill's removes it, and the installed plugin stays.
  expect((await pluginMenuItem(app, 'plugin-pull-requests'))?.label, "The Plugins menu lists the card's built-ins.").toBe('Pull requests \u2014 Task card')
  expect((await pluginMenuItem(app, 'plugin-pull-request-mode'))?.label).toBe('Pull request mode \u2014 Task card')
  await clickPluginMenuItem(app, 'plugin-pull-request-mode-enable')
  await expect(modePill, "Disabling the built-in Pull request mode removes the card's mode pill.").toHaveCount(0, { timeout: 10_000 })
  await expect(surface, 'The installed task card plugin stays.').toBeVisible()
  await attachElementScreenshot(card, CASE, 'Task card with the Pull request mode built-in disabled')
  playhouse.cli('plugin', 'enable', '--id', 'pull-request-mode')
  await expect(modePill, 'Enabling it brings the mode pill back.').toBeVisible({ timeout: 10_000 })

  // Only a task card's plugin may move a task or raise an alert: from the board's sidebar and
  // the conversation sidebar the window refuses them.
  const assertCardOnlyCallsRefused = async (popover: Locator, context: string) => {
    const result = popover.getByTestId('button-result')
    for (const [button, label] of [['button-move', 'moveTask'], ['button-alert', 'alert']]) {
      await popover.getByTestId(button).click()
      await expect.poll(() => pluginText(result), { timeout: 5_000, message: `${context} refuses ${label}.` }).toBe(`${label}: unavailable`)
    }
    await expect(page.getByRole('alertdialog'), `${context} raises no alert.`).toHaveCount(0)
  }
  const boardEntry = el('plugin-entry-board-button')
  await expect(boardEntry).toBeVisible({ timeout: 10_000 })
  await boardEntry.click()
  const boardPopover = el('plugin-surface-board-button')
  await expect(boardPopover, "The board's sidebar plugin opens in a popover.").toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(boardPopover)
  await assertCardOnlyCallsRefused(boardPopover, "The board's sidebar")
  expect(task(playhouse, taskID).status, 'The refused move moved nothing.').toBe('Review')
  await attachElementScreenshot(boardPopover, CASE, "Card-only calls refused from the board's sidebar")
  await page.keyboard.press('Escape')
  await expect(boardPopover).toHaveCount(0, { timeout: 5_000 })

  await openTask(page, 'Task card plugin')
  const sidebarEntry = el('plugin-entry-sidebar-button')
  await expect(sidebarEntry).toBeVisible({ timeout: 10_000 })
  await sidebarEntry.click()
  const sidebarPopover = el('plugin-surface-sidebar-button')
  await expect(sidebarPopover, 'The conversation sidebar plugin opens in a popover.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(sidebarPopover)
  await expect.poll(() => pluginText(sidebarPopover.getByTestId('button-task'))).toBe('Task card plugin')
  await assertCardOnlyCallsRefused(sidebarPopover, 'The conversation sidebar')
  await attachElementScreenshot(sidebarPopover, CASE, 'Card-only calls refused from the conversation sidebar')
  await page.keyboard.press('Escape')
  await expect(sidebarPopover).toHaveCount(0, { timeout: 5_000 })

  // A turn's end moves its task on whichever provider ran it, from the provider's own
  // callbacks; each move still reaches the services, none dropped.
  const published = (id: string, to: string) => playhouse.diagnostics().some(event =>
    event.event === 'plugin.event.published' && event.name === 'task.statusChanged' && String(event.taskID).toUpperCase() === id.toUpperCase() && event.to === to)
  expect(published(taskID, 'Waiting Response'), "The Codex turn's move is published to the services.").toBe(true)
  const claudeTaskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Task card Claude move', '--prompt', fixtureTaskPrompt, '--root', primary, '--provider', 'claude').id
  playhouse.cli('conversation', 'send', claudeTaskID, '--message', 'Tell me a story.')
  await expect.poll(() => task(playhouse, claudeTaskID).status, { timeout: 30_000 }).toBe('Review')
  expect(published(claudeTaskID, 'Review'), "The Claude turn's move to Review is published to the services.").toBe(true)
  expect(playhouse.diagnostics().filter(event => event.event === 'plugin.event.dropped'), 'No move is dropped for want of its request.').toEqual([])
})

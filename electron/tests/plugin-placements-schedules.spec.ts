import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { pluginText, writeInstalledPlugin } from './support/plugins'
import { schedulesPageSource, waitForStableFrame } from './support/pluginServices'

/**
 * The board's mainSidebar placement and its schedules (PlayhouseUITests+Cases32): props.schedules
 * come from the daemon's plugin context (pluginBaseProps, the same `schedule list`) and follow the
 * store live; ui.newTask and ui.openLoginItems are answered by the board. Provider agnostic: no
 * turn runs, the tasks are only scheduled.
 */

const iso = (date: Date) => date.toISOString().replace(/\.\d{3}Z$/, 'Z')

async function openScheduledTasksPopover(page: Page) {
  const entry = page.getByTestId('plugin-entry-scheduled-tasks')
  await expect(entry, "The board's sidebar shows the Scheduled Tasks button.").toBeVisible({ timeout: 10_000 })
  await entry.click()
  await expect(page.getByTestId('plugin-surface-scheduled-tasks'), 'The Scheduled Tasks button opens its popover.').toBeVisible({ timeout: 10_000 })
}

function createTask(playhouse: Playhouse, title: string): string {
  return playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary'), '--provider', 'claude').id
}

const CASE = 'test_plugin_main_sidebar_schedules_context_and_new_task'
// case-contract: test_plugin_main_sidebar_schedules_context_and_new_task | A plugin at the board's mainSidebar placement gets `props.schedules`: `tasks`, the scheduled tasks exactly as `schedule list` returns them (soonest first, each with its schedule's kind and paused state), and `needsLoginItemsApproval`; with no schedules the list is empty, and a conversation sidebar plugin gets no schedules. ui.newTask (with schedule "recurring", "once" or none) and ui.openLoginItems are host calls only the board answers: a conversation sidebar plugin is refused as unavailable, and any other schedule is invalid_argument. The board's Scheduled Tasks button and popover are the built-in scheduled-tasks popover plugin, which can't be rendered headlessly (invalid_argument). In the window, a mainSidebar page plugin lists the schedules and follows them live as one is paused, and its ui.newTask opens a new task with the schedule picker up; disabling the built-in Scheduled Tasks removes its sidebar button, and enabling it brings back the button, which opens the Scheduled Tasks popover.
test('test_plugin_main_sidebar_schedules_context_and_new_task', async ({ playhouse }) => {
  writeInstalledPlugin(playhouse, 'schedules-probe', schedulesPageSource, { placement: 'mainSidebar', presentation: 'page', name: 'Schedules Probe', icon: 'calendar' })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('plugin', 'refresh')

  // With no schedules, the page plugin's list is there and empty.
  const entry = el('plugin-entry-schedules-probe')
  await expect(entry, "The page plugin's button is in the board's sidebar.").toBeVisible({ timeout: 15_000 })
  await entry.click()
  const surface = el('plugin-surface-schedules-probe')
  await expect(surface, 'The page plugin opens.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(surface, 'The page finishes sliding in.')
  const probe = (name: string) => surface.getByTestId(`schedules-probe-${name}`)
  await expect.poll(() => pluginText(probe('count')), { timeout: 10_000, message: 'No schedules yet.' }).toBe('0 scheduled')
  expect(['approval true', 'approval false'], 'props.schedules says whether Login Items approval is needed.').toContain(await pluginText(probe('approval')))

  // Schedules made elsewhere reach the open page live, in `schedule list`'s order.
  const onceID = createTask(playhouse, 'Plugin one-time schedule')
  playhouse.cli('schedule', 'set', onceID, '--prompt', 'Tell me a story.', '--once', iso(new Date(Date.now() + 3 * 86_400_000)))
  const dailyID = createTask(playhouse, 'Plugin daily schedule')
  playhouse.cli('schedule', 'set', dailyID, '--prompt', 'Summarize the day.', '--repeat', 'daily', '--time', '09:00', '--title', 'Daily summary')
  const listed = playhouse.cli<{ tasks: { id: string }[] }>('schedule', 'list').tasks.map(task => task.id)
  expect(new Set(listed)).toEqual(new Set([onceID, dailyID]))
  await expect.poll(() => pluginText(probe('count')), { timeout: 10_000, message: 'The open page follows new schedules.' }).toBe('2 scheduled')
  expect(await pluginText(probe('ids')), 'props.schedules.tasks is `schedule list` in its order.').toBe(listed.join(','))
  const kinds = (await pluginText(probe('kinds'))).split(',')
  expect(Object.fromEntries(listed.map((id, index) => [id, kinds[index]]))).toEqual({ [onceID]: 'once', [dailyID]: 'recurring' })
  playhouse.cli('schedule', 'pause', dailyID)
  await expect.poll(async () => (await pluginText(probe('kinds'))).split(','), { timeout: 10_000, message: 'Pausing a schedule reaches the open page.' })
    .toContain('recurring paused')
  await attachScreenshot(page, CASE, 'A mainSidebar page plugin lists the schedules, one paused')
  await attachElementScreenshot(surface, CASE, "The page plugin's schedules from props.schedules")

  // ui.newTask opens a new task with the schedule picker up; going back shows the page again.
  await probe('new-weekly').click()
  await expect.poll(() => pluginText(probe('result')), { timeout: 5_000, message: 'Only once, recurring or no schedule.' }).toBe('new-weekly: invalid_argument')
  await probe('new-recurring').click()
  await expect(el('schedule-hint'), 'ui.newTask opens the new task with the schedule hint up.').toBeVisible({ timeout: 10_000 })
  await expect(el('schedule-title-field'), 'It starts on Recurring.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'ui.newTask from a page plugin opens the schedule hint')
  await page.keyboard.press('Escape')
  await expect(el('schedule-hint'), 'Escape dismisses the schedule hint.').toHaveCount(0, { timeout: 5_000 })
  await el('back-to-board-button').click()
  await expect(el('back-to-board-button'), 'Going back leaves the new task.').toHaveCount(0, { timeout: 10_000 })
  await expect(surface, 'Going back shows the page plugin again.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(surface, 'The page finishes sliding back in.')
  await expect.poll(() => pluginText(probe('count')), { timeout: 10_000, message: 'The page plugin still lists the schedules.' }).toBe('2 scheduled')
  await surface.getByTestId('plugin-surface-close').click()
  await expect(surface, 'The page closes.').toHaveCount(0, { timeout: 10_000 })

  // The board's Scheduled Tasks is the built-in plugin: disabling it removes its button.
  const scheduledEntry = el('plugin-entry-scheduled-tasks')
  await expect(scheduledEntry, 'The built-in Scheduled Tasks has its sidebar button.').toBeVisible({ timeout: 5_000 })
  playhouse.cli('plugin', 'disable', '--id', 'scheduled-tasks')
  await expect(scheduledEntry, 'Disabling Scheduled Tasks removes its button.').toHaveCount(0, { timeout: 10_000 })
  await attachElementScreenshot(el('kanban-sidebar'), CASE, "The board's sidebar with Scheduled Tasks disabled")
  playhouse.cli('plugin', 'enable', '--id', 'scheduled-tasks')
  await expect(scheduledEntry, 'Enabling it brings the button back.').toBeVisible({ timeout: 10_000 })
  await openScheduledTasksPopover(page)
  await expect(el(`scheduled-task-row-${onceID}`), 'The popover lists the one-time schedule.').toBeVisible({ timeout: 10_000 })
  await expect(el(`scheduled-task-row-${dailyID}`), 'The popover lists the recurring schedule.').toBeVisible()
  await attachScreenshot(page, CASE, 'The built-in Scheduled Tasks popover, enabled again')
})

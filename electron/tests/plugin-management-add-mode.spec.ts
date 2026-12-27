import type { Locator } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'
import { clickPluginsMenuItem, pluginMode, pluginRow } from './support/pluginMenus'
import { openTask, returnToBoard } from './support/transcript'

/**
 * Add Plugin mode (PlayhouseUITests+Cases31): the Plugins menu's Add Plugin Mode item, the mode's
 * bar and the "Add here" placeholders on the board, the task cards, an open task and the
 * standalone chat. The menu is the app's real menu, clicked through the main process.
 */

const box = async (locator: Locator) => (await locator.boundingBox())!
/** waitForStableFrame: the element stopped moving (its frame held still for 150 ms). */
async function stable(locator: Locator) {
  let last = ''
  await expect.poll(async () => {
    const frame = JSON.stringify(await locator.boundingBox())
    await new Promise(resolve => setTimeout(resolve, 150))
    const settled = frame === JSON.stringify(await locator.boundingBox()) && frame === last
    last = frame
    return settled
  }, { timeout: 10_000 }).toBe(true)
}

const CASE = 'test_plugin_add_mode_toggles_and_shows_placeholders'
// case-contract: test_plugin_add_mode_toggles_and_shows_placeholders | Add Plugin mode is off by default; the Plugins menu's Add Plugin Mode item and `plugin mode --on` turn it on, `plugin mode` reports the saved state to a fresh CLI process, `--off` turns it off, and any other option is refused as invalid_argument. While it is on, a bar across the top of the window explains the mode and its Close button turns it off; the board's sidebar shows a labeled Add here button below Scheduled Tasks and each task card's bottom row shows an Add here icon (on a Backlog card in a repository, on a row of its own below the time with the mode pill, which returns to the time row once the mode is off), which Close removes; an open task shows its sidebar expanded even when the sidebar was collapsed, with a labeled Add here button as the sidebar's first section, above Changes, an Add here icon before the sidebar's Skills and Terminal buttons and an Add here icon at the start of the composer's toolbar, which has no Skills button in a task; and the standalone chat shows only the composer's Add here icon. Turning the mode off from the CLI removes every placeholder live and returns the sidebar to its saved collapsed state.
test('test_plugin_add_mode_toggles_and_shows_placeholders', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('task', 'create', '--title', 'Plugin mode task', '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'))
  // In a repository, so its Backlog card shows the mode pill, which goes on the time row while the mode is off.
  playhouse.cli('task', 'create', '--title', 'Repository card in add mode', '--prompt', 'Fixture task description.', '--repo', playhouse.repository('primary'))
  const scheduled = el('plugin-entry-scheduled-tasks')
  await expect(scheduled).toBeVisible({ timeout: 15_000 })
  expect(pluginMode(playhouse), 'Add Plugin mode starts off.').toBe(false)
  await expect(el('plugin-mode-banner')).toHaveCount(0)
  await expect(el('plugin-add-here-mainSidebar'), 'No placeholder shows while the mode is off.').toHaveCount(0)
  expect((await pluginRow(app, 'Add Plugin Mode'))?.checked, 'The menu item is unchecked.').toBe(false)

  await clickPluginsMenuItem(app, 'Add Plugin Mode')
  await expect(el('plugin-mode-banner'), "The mode's bar appears across the top of the window.").toBeVisible({ timeout: 10_000 })
  expect(await pluginText(el('plugin-mode-banner-text'))).toContain('Add here')
  expect(pluginMode(playhouse), 'The menu item turns the mode on for the CLI too.').toBe(true)
  await expect.poll(async () => (await pluginRow(app, 'Add Plugin Mode'))?.checked, { message: 'The menu item shows the mode on.' }).toBe(true)
  const boardPlaceholder = el('plugin-add-here-mainSidebar')
  await expect(boardPlaceholder, "The board's sidebar shows its placeholder.").toBeVisible({ timeout: 5_000 })
  await expect(boardPlaceholder).toHaveAccessibleName('Add here')
  await stable(boardPlaceholder)
  expect((await box(boardPlaceholder)).width, 'The sidebar placeholder is a labeled button as wide as the sidebar.').toBeGreaterThan(120)
  const scheduledFrame = await box(scheduled)
  expect((await box(boardPlaceholder)).y, 'The placeholder sits below Scheduled Tasks.').toBeGreaterThanOrEqual(scheduledFrame.y + scheduledFrame.height - 1)
  expect(Math.abs((await box(boardPlaceholder)).x - scheduledFrame.x), 'The placeholder lines up with Scheduled Tasks.').toBeLessThan(2)
  const modeTaskID = playhouse.taskID('Plugin mode task')
  const cardPlaceholder = el(`task-card-plugins-${modeTaskID}`).getByTestId('plugin-add-here-taskItem')
  await expect(cardPlaceholder, "Each task card's bottom row shows its placeholder.").toBeVisible({ timeout: 5_000 })
  await expect(cardPlaceholder).toHaveAccessibleName('Add here')
  expect((await box(cardPlaceholder)).width, 'The task card placeholder is only an icon.').toBeLessThan(40)
  // On a Backlog card in a repository, the placeholder and the mode pill keep a row of their own below the time.
  const repoTaskID = playhouse.taskID('Repository card in add mode')
  const repoRow = el(`task-card-plugins-${repoTaskID}`)
  const repoPlaceholder = repoRow.getByTestId('plugin-add-here-taskItem')
  const repoPill = repoRow.getByTestId(`task-pr-mode-${repoTaskID}`)
  const repoTime = el(`task-created-time-${repoTaskID}`)
  await expect(repoPlaceholder, 'The repository card shows its placeholder.').toBeVisible({ timeout: 5_000 })
  await expect(repoPill, 'The repository card shows its pill.').toBeVisible({ timeout: 5_000 })
  await expect(repoTime, 'The repository card shows its time.').toBeVisible({ timeout: 5_000 })
  const timeBottom = (await box(repoTime)).y + (await box(repoTime)).height
  expect((await box(repoPlaceholder)).y, 'On a Backlog card the placeholder keeps a row of its own below the time.').toBeGreaterThanOrEqual(timeBottom - 0.5)
  expect((await box(repoPill)).y, "In Add Plugin mode the Backlog card's pill stays on the placeholder's row, below the time.").toBeGreaterThanOrEqual(timeBottom - 0.5)
  await attachScreenshot(page, CASE, 'add-mode-1-board')
  await attachElementScreenshot(card(page, 'Plugin mode task'), CASE, 'add-mode-2-task-card')

  await el('plugin-mode-close').click()
  await expect(el('plugin-mode-banner'), 'Close leaves the mode.').toHaveCount(0, { timeout: 10_000 })
  await expect(boardPlaceholder).toHaveCount(0, { timeout: 10_000 })
  await expect(cardPlaceholder, "Leaving the mode removes the task card's placeholder.").toHaveCount(0, { timeout: 10_000 })
  expect(pluginMode(playhouse)).toBe(false)
  // Back on the time row, the pill shows only while the pointer is over its card.
  await card(page, 'Repository card in add mode').hover({ position: { x: 16, y: 12 } })
  await expect.poll(async () => {
    const pill = await repoPill.boundingBox(), time = await repoTime.boundingBox()
    return pill && time ? Math.abs(pill.y + pill.height / 2 - time.y - time.height / 2) : 99
  }, { timeout: 5_000, message: "Out of the mode, the repository card's pill returns to its time row." }).toBeLessThan(6)

  // A collapsed task sidebar shows expanded while the mode is on, without changing the saved state.
  await page.mouse.move(4, 4)
  await openTask(page, 'Plugin mode task')
  await el('hide-task-sidebar-button').click()
  await expect(el('task-sidebar-collapsed')).toBeVisible({ timeout: 5_000 })
  playhouse.cli('plugin', 'mode', '--on')
  await expect(el('task-sidebar'), 'Add Plugin mode shows the sidebar expanded.').toBeVisible({ timeout: 10_000 })
  await expect(el('task-sidebar-collapsed')).toHaveCount(0)
  const sidebarPlaceholder = el('plugin-add-here-conversationSidebar')
  const toolbarPlaceholder = el('plugin-add-here-conversationToolbar')
  const composerPlaceholder = el('plugin-add-here-composerActions')
  for (const placeholder of [sidebarPlaceholder, toolbarPlaceholder, composerPlaceholder]) {
    await expect(placeholder, 'The placeholder shows in the open task.').toBeVisible({ timeout: 10_000 })
    await expect(placeholder).toHaveAccessibleName('Add here')
  }
  await stable(composerPlaceholder)
  expect((await box(sidebarPlaceholder)).width, 'The sidebar placeholder is a labeled button.').toBeGreaterThan(120)
  expect((await box(toolbarPlaceholder)).width, 'The toolbar placeholder is only an icon.').toBeLessThan(40)
  expect((await box(composerPlaceholder)).width, 'The composer placeholder is only an icon.').toBeLessThan(40)
  await expect(el('plugin-mode-banner')).toBeVisible()
  const terminal = await box(el('toggle-terminal-button')), toolbar = await box(toolbarPlaceholder)
  expect(toolbar.x + toolbar.width, 'The toolbar placeholder sits beside the Terminal button.').toBeLessThanOrEqual(terminal.x + 1)
  expect(toolbar.x + toolbar.width, 'It sits before the Skills button too.').toBeLessThanOrEqual((await box(el('open-skills-button'))).x + 1)
  expect(Math.abs(toolbar.y + toolbar.height / 2 - terminal.y - terminal.height / 2), "It shares the Terminal button's row.").toBeLessThan(4)
  // A task keeps its Skills button in the sidebar, so the composer's toolbar puts the placeholder right after its attach button.
  const attach = await box(el('composer-attach-button')), composer = await box(composerPlaceholder), plan = await box(el('conversation-plan-button'))
  expect(attach.x + attach.width, 'The composer placeholder follows the attach button.').toBeLessThanOrEqual(composer.x + 1)
  expect(composer.x + composer.width, 'The composer placeholder sits before the Plan button.').toBeLessThanOrEqual(plan.x + 1)
  expect(Math.abs(composer.y + composer.height / 2 - plan.y - plan.height / 2), "It shares the Plan button's row.").toBeLessThan(4)
  const sidebar = await box(sidebarPlaceholder), hide = await box(el('hide-task-sidebar-button'))
  expect(sidebar.y, 'The sidebar placeholder is a section below the header.').toBeGreaterThan(hide.y + hide.height)
  expect(sidebar.y + sidebar.height, 'It sits above the command row.').toBeLessThan(terminal.y)
  const changesTitle = el('workspace-changes-title')
  await expect(changesTitle).toBeVisible({ timeout: 5_000 })
  expect(sidebar.y + sidebar.height, 'The sidebar placeholder is the first section, above Changes.').toBeLessThanOrEqual((await box(changesTitle)).y + 1)
  await attachScreenshot(page, CASE, 'add-mode-3-task-placeholders')

  playhouse.cli('plugin', 'mode', '--off')
  for (const placeholder of [sidebarPlaceholder, toolbarPlaceholder, composerPlaceholder]) {
    await expect(placeholder, 'Turning the mode off from the CLI removes the placeholder.').toHaveCount(0, { timeout: 10_000 })
  }
  await expect(el('task-sidebar-collapsed'), 'The sidebar returns to its saved collapsed state.').toBeVisible({ timeout: 5_000 })
  await expect(el('plugin-mode-banner')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'add-mode-4-sidebar-collapsed-again')
  await el('show-task-sidebar-button').click()
  await expect(el('task-sidebar')).toBeVisible({ timeout: 5_000 })

  // The standalone chat has only the composer's placement.
  await returnToBoard(page)
  playhouse.cli('plugin', 'mode', '--on')
  // The mode's bar slides in above the board, moving the header down; click once it rests.
  await expect(el('plugin-mode-banner')).toBeVisible({ timeout: 10_000 })
  const chatButton = el('chat-sidebar-button')
  await stable(chatButton)
  await chatButton.click()
  const chat = el('chat-sidebar')
  await expect(chat).toBeVisible({ timeout: 10_000 })
  await expect(chat.getByTestId('plugin-add-here-composerActions'), "The chat's composer shows its placeholder.").toBeVisible({ timeout: 10_000 })
  await expect(chat.getByTestId('plugin-add-here-conversationSidebar'), 'The chat has no task sidebar.').toHaveCount(0)
  await expect(chat.getByTestId('plugin-add-here-conversationToolbar')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'add-mode-5-standalone-chat')
  playhouse.cli('plugin', 'mode', '--off')
  await expect(chat.getByTestId('plugin-add-here-composerActions')).toHaveCount(0, { timeout: 10_000 })
})

import type { Locator, Page } from '@playwright/test'
import { basename } from 'node:path'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { pluginContextSource, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { settleFixturePrompt } from './support/transcript'

/**
 * Installed plugin surfaces (PlayhouseUITests+Cases31): each placement's context in
 * Playhouse.props, Playhouse.bridge and Playhouse.ui from the window, and every presentation's
 * chrome. The surfaces run in the daemon's plugin runtime (plugin.surface.subscribe), the same
 * PluginRuntime and host rules `plugin render` uses; the window answers only the ui calls. No
 * provider takes part: the context and host calls are Playhouse's own, for every provider.
 */

const box = async (locator: Locator) => (await locator.boundingBox())!

/** waitForStableFrame: the surface finished sliding or fading in (its frame held still for 150 ms). */
async function waitForStableFrame(locator: Locator, message: string) {
  let last = ''
  await expect.poll(async () => {
    const frame = JSON.stringify(await locator.boundingBox())
    await new Promise(resolve => setTimeout(resolve, 150))
    const stable = frame === JSON.stringify(await locator.boundingBox()) && frame === last
    last = frame
    return stable
  }, { timeout: 10_000, message }).toBe(true)
}

/** assertSurfaceChrome: the standard header, then the plugin's atoms, both inset by the presentation. */
async function assertSurfaceChrome(surface: Locator, name: string, inset: number, presentation: string) {
  const title = surface.getByTestId('plugin-surface-title')
  const placement = surface.getByTestId('plugin-placement')
  await expect(title, `The ${presentation} surface's header shows the plugin's name.`).toHaveText(name)
  await expect(surface.getByTestId('plugin-surface-close'), `The ${presentation} surface's header has its close button.`).toBeVisible()
  const [frame, titleFrame, placementFrame] = [await box(surface), await box(title), await box(placement)]
  expect(Math.abs(placementFrame.x - frame.x - inset), `A ${presentation} pads the plugin's atoms ${inset} points.`).toBeLessThanOrEqual(1.5)
  expect(Math.abs(titleFrame.y - frame.y - inset), `A ${presentation} insets its header ${inset} points.`).toBeLessThanOrEqual(2)
  expect(placementFrame.y, `The ${presentation} surface's atoms start below its header.`).toBeGreaterThan(titleFrame.y + titleFrame.height)
  return title
}

async function openTask(page: Page, title: string) {
  // At the title, clear of the card's pull request mode pill.
  await card(page, title).click({ position: { x: 24, y: 14 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 15_000 })
  await settleFixturePrompt(page)
}

const task = (playhouse: Playhouse, id: string) => playhouse.cli<{ title: string; status: string }>('task', 'get', id)

const CASE = 'test_plugin_surfaces_receive_context_and_host_access'
// case-contract: test_plugin_surfaces_receive_context_and_host_access | An installed plugin receives its placement's context in Playhouse.props: the plugin and the appearance everywhere, the task with its repositories and context folders in the conversation placements, and the composer's draft and selected text in the composer placement, while the board's sidebar gets no task. `plugin render --plugin <id> --task <id>` renders it headlessly with that real context. Playhouse.bridge runs any bridge command but plugin render against the real store (a rename is seen by a fresh CLI process) and rejects a failing one with its code; Playhouse.ui close, openTask and the composer's setDraft, insertText, replaceSelection and focus are recorded headlessly; a composer call from the board's sidebar and a plugin render call are refused the same way in both hosts; and --task without --plugin or an unknown plugin is refused. In the window a page plugin from the board's sidebar covers the board, reads the real board, and its openTask opens that task without sending anything, keeping the page open behind it, so going back from the task returns to the page; a composer popover plugin opens anchored to its button showing the draft and the selected text, and its replaceSelection replaces the selected text in the composer; a sidebar plugin from the conversation sidebar slides in at the trailing edge showing the task's title and repository, inserts text after the selection, replaces the draft, renames the task, and closes with its close button; and a modal plugin beside the Terminal button opens as a sheet with the task's context and closes itself with Playhouse.ui.close. Every presentation starts with the app's standard modal header (the plugin's icon, its name and a close button) above the plugin's atoms, which bring no padding of their own yet sit inside the presentation's inset, as does the header: 24 points in a page or sheet, 20 in a sidebar, and 16 in a popover, whose header title is smaller than a sheet's. A width 380 popover with no height grows and shrinks with wrapped asynchronous lock results.
test('test_plugin_surfaces_receive_context_and_host_access', async ({ playhouse }) => {
  writeInstalledPlugin(playhouse, 'context-composer', pluginContextSource.replace('var props =', 'var locks = React.useState(0); var props =')
    .replace('h(Text, { testID: "plugin-placement"', `h(Button, { testID: "locks", onPress: function () {
      Promise.resolve().then(function () { locks[1]((locks[0]+1)%3); });
    } }, h(Text, null, ["Loading", "Free lock 1\\nFree lock 2\\nFree lock 3", "Multiple waiters queued for the test locks ".repeat(120)][locks[0]])),
    h(Text, { testID: "plugin-placement"`), { extra: { width: 380 }, placement: 'composerActions', presentation: 'popover', name: 'Context Composer', icon: 'textformat' })
  writeInstalledPlugin(playhouse, 'context-sidebar', pluginContextSource, { placement: 'conversationSidebar', presentation: 'sidebar', name: 'Context Sidebar', icon: 'sidebar.right' })
  writeInstalledPlugin(playhouse, 'context-board', pluginContextSource, { placement: 'mainSidebar', presentation: 'page', name: 'Context Board', icon: 'rectangle.stack' })
  writeInstalledPlugin(playhouse, 'context-toolbar', pluginContextSource, { placement: 'conversationToolbar', presentation: 'modal', name: 'Context Toolbar', icon: 'wrench' })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const plugins = refreshPlugins(playhouse)
  expect(plugins.every(plugin => plugin.valid), JSON.stringify(plugins)).toBe(true)
  const primary = playhouse.repository('primary')
  const taskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Plugin context task', '--prompt', 'Fixture task description.', '--repo', primary).id
  const viewport = page.viewportSize() ?? await page.evaluate(() => ({ width: innerWidth, height: innerHeight }))

  // A page plugin from the board's sidebar: no task, real bridge access, the shared refusals, and openTask.
  const boardEntry = el('plugin-entry-context-board')
  await expect(boardEntry).toBeVisible({ timeout: 15_000 })
  await boardEntry.click()
  const surface = el('plugin-surface-context-board')
  await expect(surface, 'The page plugin opens.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(surface, 'The page finishes sliding in before it is measured.')
  await expect.poll(async () => (await box(surface)).width, { message: 'The page covers the board from edge to edge.' }).toBeGreaterThan(viewport.width - 4)
  expect((await box(surface)).height, "The page covers the board's height.").toBeGreaterThan(viewport.height / 2)
  await expect(surface.getByTestId('plugin-task'), "The board's sidebar hands the plugin no task.").toHaveText('no task')
  await surface.getByTestId('plugin-count').click()
  await expect(surface.getByTestId('plugin-status'), 'Playhouse.bridge reads the real board.').toHaveText('tasks: 1', { timeout: 10_000 })
  await assertSurfaceChrome(surface, 'Context Board', 24, 'page')
  await expect(page.getByTestId('kanban-header')).toBeHidden()
  await expect.poll(() => page.evaluate(() => {
    const title = document.querySelector('[data-testid="window-title-bar"]')!
    const sheet = document.querySelector('.board [data-atom="Page"] .clip.presented')!
    return sheet.getBoundingClientRect().top - title.getBoundingClientRect().bottom
  })).toBe(0)
  await attachScreenshot(page, CASE, "A page plugin from the board's sidebar, after a bridge call")
  await surface.getByTestId('plugin-focus').click()
  await expect(surface.getByTestId('plugin-status'), "The board's sidebar has no composer.").toHaveText('focus: unavailable', { timeout: 10_000 })
  await surface.getByTestId('plugin-recursive').click()
  await expect(surface.getByTestId('plugin-status'), "A plugin can't render plugins.").toHaveText('render: invalid_argument', { timeout: 10_000 })
  await surface.getByTestId('plugin-open').click()
  await expect(el('task-view-title'), 'openTask opens the task.').toHaveText('Plugin context task', { timeout: 15_000 })
  await expect(surface, 'The opened task covers the page.').toBeHidden({ timeout: 10_000 })
  const composer = el('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await expect(page.locator('[data-testid^="user-message-"]'), 'openTask sends nothing.').toHaveCount(0)
  expect(task(playhouse, taskID).status, 'The opened task did not start.').toBe('Backlog')
  await el('back-to-board-button').click()
  await expect(surface, 'The page waited behind the task, so going back returns to it.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(surface, 'The page settles over the board again.')
  await surface.getByTestId('plugin-surface-close').click()
  await expect(surface, 'The page closes.').toHaveCount(0, { timeout: 10_000 })
  await openTask(page, 'Plugin context task')
  await expect(composer, "The task's composer is back.").toBeVisible({ timeout: 10_000 })

  // A popover plugin at the start of the composer's toolbar sees the draft and the selection.
  await composer.click()
  await page.keyboard.type('make this loud')
  for (let index = 0; index < 4; index++) await page.keyboard.press('Shift+ArrowLeft')
  const composerEntry = el('plugin-entry-context-composer')
  await expect(composerEntry).toBeVisible({ timeout: 5_000 })
  expect((await box(composerEntry)).x + (await box(composerEntry)).width, "Its button sits before the Plan button in the composer's toolbar.")
    .toBeLessThanOrEqual((await box(el('conversation-plan-button'))).x + 1)
  const skills = await box(el('open-skills-button')), terminal = await box(el('toggle-terminal-button'))
  expect(Math.abs(skills.y + skills.height / 2 - terminal.y - terminal.height / 2), "A task's only Skills button is the sidebar's, beside the terminal button.").toBeLessThanOrEqual(2)
  await expect(page.getByTestId('open-skills-button')).toHaveCount(1)
  await composerEntry.click()
  const popover = el('plugin-surface-context-composer')
  await expect(popover, 'The plugin opens in a popover.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(popover, 'The popover finishes opening before it is measured.')
  const popoverFrame = await box(popover), entryFrame = await box(composerEntry)
  expect(popoverFrame.x <= entryFrame.x + entryFrame.width / 2 && entryFrame.x + entryFrame.width / 2 <= popoverFrame.x + popoverFrame.width,
    'The popover is anchored over its button.').toBe(true)
  expect(Math.min(Math.abs(popoverFrame.y - entryFrame.y - entryFrame.height), Math.abs(entryFrame.y - popoverFrame.y - popoverFrame.height)),
    "The popover's arrow edge meets its button.").toBeLessThan(30)
  await expect(popover.getByTestId('plugin-placement')).toHaveText('composerActions')
  await expect(popover.getByTestId('plugin-version')).toHaveText('0')
  await expect(popover.getByTestId('plugin-task')).toHaveText('Plugin context task')
  await expect(popover.getByTestId('plugin-draft'), 'The plugin sees the draft.').toHaveText('make this loud', { timeout: 5_000 })
  await expect(popover.getByTestId('plugin-selection'), 'The plugin sees the selected text.').toHaveText('loud')
  expect(popoverFrame.width).toBeCloseTo(380, 0)
  const outer = popover.locator('xpath=ancestor::*[contains(concat(" ", normalize-space(@class), " "), " box ")][1]')
  expect((await box(outer)).height).toBeCloseTo(popoverFrame.height, 0)
  const cycle = popover.getByTestId('locks')
  await cycle.click()
  await expect.poll(async () => (await box(popover)).height).toBeGreaterThan(popoverFrame.height)
  await expect.poll(async () => (await box(outer)).height).toBeGreaterThan(popoverFrame.height)
  const freeHeight = (await box(popover)).height
  await cycle.click()
  await expect.poll(async () => (await box(popover)).height).toBeGreaterThan(freeHeight)
  await expect.poll(() => outer.evaluate(el => el.scrollHeight > el.clientHeight && getComputedStyle(el).overflowY === 'auto')).toBe(true)
  expect((await box(outer)).height).toBeLessThan(viewport.height)
  await cycle.click({ position: { x: 5, y: 5 } })
  await expect.poll(async () => (await box(outer)).height).toBeCloseTo(popoverFrame.height, 0)
  const popoverTitle = await assertSurfaceChrome(popover, 'Context Composer', 16, 'popover')
  const popoverHeaderHeight = (await box(popoverTitle)).height
  expect(popoverHeaderHeight, "A popover's header uses the smaller 15-point title.").toBeLessThan(21)
  await attachScreenshot(page, CASE, "A composer plugin's popover showing the draft and the selected text")
  await attachElementScreenshot(popover, CASE, "A popover plugin's compact header over its padded atoms")
  await popover.getByTestId('plugin-question').click()
  const shade = page.locator('.ph-popover .ph-alert-backdrop')
  await expect(shade).toBeVisible()
  await expect(shade).toHaveCSS('background-color', 'rgba(22, 23, 24, 0.61)')
  await expect(el('plugin-confirm-cancel')).toBeFocused()
  const question = await box(page.getByRole('alertdialog'))
  expect(Math.abs(question.y + question.height / 2 - popoverFrame.y - popoverFrame.height / 2)).toBeLessThan(2)
  await attachScreenshot(page, CASE, 'Composer popover confirmation')
  await el('plugin-confirm-cancel').click()
  await expect(shade).toBeHidden()
  await popover.getByTestId('plugin-upper').click()
  await expect(composer, 'replaceSelection replaces the selected text in the composer.').toHaveText('make this LOUD', { timeout: 10_000 })
  await attachScreenshot(page, CASE, 'The composer after the plugin replaced the selection')
  await popover.getByTestId('plugin-close').click()
  await expect(popover, 'Playhouse.ui.close dismisses the popover.').toHaveCount(0, { timeout: 5_000 })

  // A sidebar plugin from the conversation sidebar: the task's context and composer edits.
  const sidebarEntry = el('plugin-entry-context-sidebar')
  await expect(sidebarEntry).toBeVisible({ timeout: 5_000 })
  await expect(sidebarEntry).toHaveAccessibleName('Context Sidebar')
  expect((await box(sidebarEntry)).width, "A sidebar placement's button is labeled.").toBeGreaterThan(120)
  await sidebarEntry.click()
  const panel = el('plugin-surface-context-sidebar')
  await expect(panel, 'The sidebar plugin slides in.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(panel, 'The panel finishes sliding in before it is measured.')
  await expect.poll(async () => Math.abs((await box(panel)).x + (await box(panel)).width - viewport.width), { message: "It sits against the window's trailing edge." }).toBeLessThan(4)
  expect(Math.abs((await box(panel)).width - 360), 'It is a 360-point panel, not a page or a sheet.').toBeLessThan(4)
  await expect(page.getByRole('dialog'), 'No sheet or popover is open.').toHaveCount(0)
  await expect(panel.getByTestId('plugin-task')).toHaveText('Plugin context task')
  await expect(panel.getByTestId('plugin-repositories')).toHaveText(basename(primary))
  await expect(panel.getByTestId('plugin-draft'), 'Only the composer placement gets the draft.').toHaveText('no composer')
  await assertSurfaceChrome(panel, 'Context Sidebar', 20, 'sidebar')
  await panel.getByTestId('plugin-insert').click()
  await expect(composer, 'insertText inserts after the selection.').toHaveText('make this LOUD!', { timeout: 10_000 })
  await panel.getByTestId('plugin-set-draft').click()
  await expect(composer, 'setDraft replaces the draft.').toHaveText('fresh draft', { timeout: 10_000 })
  await expect(panel.getByTestId('plugin-status')).toHaveText('setDraft: ok')
  await panel.getByTestId('plugin-rename').click()
  await expect(panel.getByTestId('plugin-status')).toHaveText('renamed: Renamed by plugin', { timeout: 10_000 })
  expect(task(playhouse, taskID).title, "The plugin's bridge call renamed the task in the store.").toBe('Renamed by plugin')
  await expect(el('task-view-title'), 'The open task shows the new title.').toHaveText('Renamed by plugin', { timeout: 10_000 })
  await attachScreenshot(page, CASE, "A sidebar plugin with the task's context, after editing the draft and renaming the task")
  await attachElementScreenshot(panel, CASE, "A sidebar plugin's inset header and padded atoms")
  await panel.getByTestId('plugin-surface-close').click()
  await expect(panel, 'The sidebar closes with its close button.').toHaveCount(0, { timeout: 5_000 })

  // A modal plugin beside the Terminal button opens as a sheet and closes itself.
  const toolbarEntry = el('plugin-entry-context-toolbar')
  await expect(toolbarEntry).toBeVisible({ timeout: 5_000 })
  const toolbarFrame = await box(toolbarEntry), terminalFrame = await box(el('toggle-terminal-button'))
  expect(toolbarFrame.x + toolbarFrame.width, 'Its icon sits beside the Terminal button.').toBeLessThanOrEqual(terminalFrame.x + 1)
  expect(Math.abs(toolbarFrame.y + toolbarFrame.height / 2 - terminalFrame.y - terminalFrame.height / 2)).toBeLessThan(4)
  expect(toolbarFrame.width, 'A toolbar entry is only an icon.').toBeLessThan(40)
  await toolbarEntry.click()
  const sheet = el('plugin-surface-context-toolbar')
  await expect(sheet, 'The modal plugin opens as a sheet.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(sheet, 'The sheet finishes opening before it is measured.')
  await expect(page.getByRole('dialog').getByTestId('plugin-surface-context-toolbar'), 'The sheet is a dialog over the window.').toBeVisible()
  await expect(sheet.getByTestId('plugin-task'), 'The toolbar placement gets the task.').toHaveText('Renamed by plugin')
  await expect(sheet.getByTestId('plugin-draft')).toHaveText('no composer')
  const surfaceTitle = sheet.getByTestId('plugin-surface-title')
  await expect(surfaceTitle, "The header shows the plugin's name.").toHaveText('Context Toolbar')
  expect((await box(surfaceTitle)).height, "A sheet's header uses the full 19-point title, larger than a popover's.").toBeGreaterThan(popoverHeaderHeight)
  const sheetFrame = await box(sheet), titleFrame = await box(surfaceTitle), closeFrame = await box(sheet.getByTestId('plugin-surface-close'))
  expect(Math.abs(titleFrame.y - sheetFrame.y - 24), "The header is inset 24 points from the sheet's top.").toBeLessThanOrEqual(2)
  expect(titleFrame.x - sheetFrame.x, "The plugin's icon sits before its name, inside the inset.").toBeGreaterThan(24 + 16)
  expect(Math.abs(sheetFrame.x + sheetFrame.width - closeFrame.x - closeFrame.width - 24), 'The close button sits at the trailing inset.').toBeLessThanOrEqual(8)
  const placementFrame = await box(sheet.getByTestId('plugin-placement'))
  expect(Math.abs(placementFrame.x - sheetFrame.x - 24), "The plugin's atoms are inset 24 points.").toBeLessThanOrEqual(1.5)
  expect(placementFrame.y, "The plugin's atoms start below the header.").toBeGreaterThan(titleFrame.y + titleFrame.height + 8)
  await attachScreenshot(page, CASE, 'A modal plugin from the sidebar toolbar')
  await attachElementScreenshot(sheet, CASE, "A modal plugin's standard header over its padded atoms")
  await sheet.getByTestId('plugin-close').click()
  await expect(sheet, 'Playhouse.ui.close dismisses the sheet.').toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByRole('dialog')).toHaveCount(0)

  await el('back-to-board-button').click()
  writeInstalledPlugin(playhouse, 'chat-modal', pluginContextSource, { placement: 'composerActions', presentation: 'modal' })
  refreshPlugins(playhouse)
  await el('chat-sidebar-button').click()
  const chat = el('chat-sidebar')
  const input = chat.getByTestId('message-composer')
  await input.fill('make this loud')
  await input.press('Shift+ArrowLeft')
  for (let i = 0; i < 3; i++) await input.press('Shift+ArrowLeft')
  await chat.getByTestId('plugin-entry-context-composer').click()
  await expect(popover.getByTestId('plugin-selection')).toHaveText('loud')
  await waitForStableFrame(popover, 'Finish positioning the standalone chat popover before clicking Uppercase.')
  await popover.getByTestId('plugin-upper').click()
  await expect(input).toHaveText('make this LOUD')
  await popover.getByTestId('plugin-close').click()
  await attachScreenshot(page, CASE, 'standalone-chat-plugin-selection')
  await chat.getByTestId('plugin-entry-chat-modal').click()
  const chatModal = el('plugin-surface-chat-modal')
  await expect(chatModal).toBeVisible()
  await expect(chatModal.getByTestId('plugin-draft')).toHaveText('make this LOUD')
  await chatModal.getByTestId('plugin-close').click()
  await expect(chatModal).toHaveCount(0)
})

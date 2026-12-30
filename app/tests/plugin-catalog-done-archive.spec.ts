import { captureCatalogFrame } from './support/catalog'
import type { Locator } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { openCatalog, selectExample } from './support/catalog'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's Done Archive example (PlayhouseUITests+Cases31): DoneArchive.js running live
 * above the board's Done archive panel built from the same sample, each in a 340-point SidePanel
 * over a 560 by 460 point stand-in for the board, and each side's controls running its own handlers.
 */

const box = async (locator: Locator) => (await locator.boundingBox())!
/** accessibleLabelOrValue, or what the element shows. */
const shows = async (row: Locator, text: string) =>
  `${(await row.getAttribute('aria-label')) ?? ''} ${(await row.getAttribute('title')) ?? ''} ${await row.innerText()}`.includes(text)

const CASE = 'test_plugin_done_archive_renders_from_atoms_like_native'
// case-contract: test_plugin_done_archive_renders_from_atoms_like_native | The Plugin Catalog's Done Archive page shows the board's Done archive composed in JavaScript from atoms above the native SwiftUI archive the board presents, built from the same atoms and sample model, each opened by the board header's archive button (the bordered Button atom with the archivebox icon, labelled Done tasks) into a 340-point SidePanel over the trailing edge of a 560 by 460 point stand-in for the board, open at first. Both show the Done tasks title and its close button, the search field with its Search tasks and conversations placeholder, and a list of five rows, each a button opening its task with the done checkmark, its title and its date, beside its pull request actions: a #227 link valued merged (its PR's state, which also ends its help), a PR button beside a #228 link, a PRs button, a disabled busy PR button showing a spinner, and nothing for a task without repositories, each at the same size in both and with the board archive's identifiers (done-archive-task, done-archive-create-pr, done-archive-pr-link, done-archive-search, and done-archive-list valued 5 tasks loaded). The JavaScript tree uses only atoms (SidePanel, Stack, Text, Icon, Button, Link, Spinner, Spacer, Divider, TextField, Scroll), its search a plain TextField on a rounded Stack. The list's end is in view, so its onEndReached runs on both sides (End reached). Typing in the JavaScript search runs onChange (Last: search followed by the text), narrows the rows to the matching title and shows the clear button, which clears the search and brings every row back; a search that matches nothing shows No matching tasks instead of the list. A PR button runs its handler with its task (Last: create pr followed by the title), a row runs open (Last: open followed by the title) and slides the panel away, the archive button opens it again (Last: toggle open), and the close button closes it (Last: close), while the native archive keeps its own state. The list raises no onPress, so pressing it is refused as invalid_argument.
test('test_plugin_done_archive_renders_from_atoms_like_native', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-done-archive'), 'Plugins ▸ Plugin Catalog lists the Done Archive example.').toBeVisible()
  await selectExample(catalog, 'done-archive')
  const jsSide = catalog.getByTestId('plugin-catalog-js-done-archive')
  const nativeSide = catalog.getByTestId('plugin-catalog-native-done-archive')
  await expect(jsSide, 'The page shows the JavaScript archive.').toBeVisible()
  await expect(nativeSide, 'The page shows the native archive.').toBeVisible()
  await expect(catalog.getByTestId('plugin-error'), 'The JavaScript archive renders without errors.').toHaveCount(0)

  const js = (id: string) => jsSide.getByTestId(id)
  const native = (id: string) => nativeSide.getByTestId(id)
  // The side panel's controls are reachable: each is visible and enabled before it is clicked.
  async function press(control: Locator) {
    await expect(control, `${control} is shown, so assistive clients reach it.`).toBeVisible({ timeout: 5_000 })
    await control.scrollIntoViewIfNeeded()
    await control.click()
  }
  async function assertSameSize(id: string) {
    const [jsElement, nativeElement] = [js(id), native(`native-${id}`)]
    await expect(jsElement, `The JavaScript archive has ${id}.`).toBeVisible({ timeout: 10_000 })
    await expect(nativeElement, `The native archive has ${id}.`).toBeVisible({ timeout: 10_000 })
    const [a, b] = [await box(jsElement), await box(nativeElement)]
    expect(Math.abs(a.width - b.width), `${id} has the same width in both.`).toBeLessThanOrEqual(1)
    expect(Math.abs(a.height - b.height), `${id} has the same height in both.`).toBeLessThanOrEqual(1)
  }
  const ids = [1, 2, 3, 4, 5].map(n => `4F3A2C10-0000-4000-8000-00000000000${n}`)
  const titles = ['Fix Skills page tab row layout', 'Purple tint for the Waiting Response column', 'Update the clean-mac AMI and monitoring',
    'Investigate and fix a task error', 'Plan the next release notes']
  for (const [side, prefix] of [[js, ''], [native, 'native-']] as const) {
    const panel = side(`${prefix}done-archive-panel`), board = side(`${prefix}done-archive-board`)
    await expect(panel, 'The archive starts open in its side panel.').toBeVisible({ timeout: 10_000 })
    const boardBox = await box(board)
    expect(Math.abs(boardBox.width - 560)).toBeLessThanOrEqual(1)
    expect(Math.abs(boardBox.height - 460)).toBeLessThanOrEqual(1)
    await expect.poll(async () => { const p = await box(panel); return Math.abs(p.x + p.width - (boardBox.x + boardBox.width)) },
      { timeout: 5_000, message: "The panel rests along the board's trailing edge." }).toBeLessThan(1)
    const panelBox = await box(panel)
    expect(Math.abs(panelBox.width - 340), "The archive's side panel is 340 points wide.").toBeLessThanOrEqual(1)
    expect(Math.abs(panelBox.height - boardBox.height), 'The side panel is as tall as the board.').toBeLessThanOrEqual(1)
    await expect(side(`${prefix}done-archive-button`), 'The archive button is labelled Done tasks.').toHaveAttribute('aria-label', 'Done tasks')
  }
  for (const id of ['done-archive-button', 'done-archive-panel', 'done-archive-title', 'close-done-archive-button', 'done-archive-search', 'done-archive-list',
    `done-archive-pr-link-${ids[0]}-227`, `done-archive-create-pr-${ids[1]}`, `done-archive-pr-link-${ids[1]}-228`,
    `done-archive-create-pr-${ids[2]}`, `done-archive-create-pr-${ids[3]}`, ...ids.map(id => `done-archive-task-${id}`)]) {
    await assertSameSize(id)
  }
  expect(await pluginText(js('done-archive-title'))).toBe('Done tasks')
  await expect(js('done-archive-search').locator('input')).toHaveAttribute('placeholder', 'Search tasks and conversations')
  await expect(js('done-archive-list')).toHaveAttribute('data-accessibility-value', '5 tasks loaded')
  await expect(native('native-done-archive-list')).toHaveAttribute('data-accessibility-value', '5 tasks loaded')
  await expect(js(`done-archive-pr-link-${ids[0]}-227`), "A PR link's value is its PR's state.").toHaveAttribute('data-accessibility-value', 'merged')
  await expect(native(`native-done-archive-pr-link-${ids[0]}-227`)).toHaveAttribute('data-accessibility-value', 'merged')
  for (const [index, id] of ids.entries()) {
    expect(await shows(js(`done-archive-task-${id}`), titles[index]), `The JavaScript row shows ${titles[index]}.`).toBe(true)
    expect(await shows(native(`native-done-archive-task-${id}`), titles[index]), `The native row shows ${titles[index]}.`).toBe(true)
  }
  expect(await shows(js(`done-archive-task-${ids[0]}`), '10 November 2026'), "A row shows its task's date.").toBe(true)
  expect(await shows(native(`native-done-archive-task-${ids[0]}`), '10 November 2026')).toBe(true)
  await expect(js(`done-archive-create-pr-${ids[3]}`), 'The busy PR button is disabled.').toBeDisabled()
  await expect(native(`native-done-archive-create-pr-${ids[3]}`)).toBeDisabled()
  await expect(js(`done-archive-create-pr-${ids[4]}`), 'A task without repositories has no pull request actions.').toHaveCount(0)
  await expect(js('clear-archive-search-button'), 'An empty search has no clear button.').toHaveCount(0)
  await expect.poll(() => pluginText(js('js-end-reached')), { timeout: 5_000, message: "The JavaScript list's end is in view, so onEndReached ran." }).toBe('End reached')
  await expect.poll(() => pluginText(native('native-end-reached')), { timeout: 5_000, message: "The native list's end is in view too." }).toBe('End reached')
  await attachScreenshot(catalog, CASE, 'Done archive: JavaScript above native')
  await captureCatalogFrame(app, catalog, CASE, 'framed-done-archive')

  // Searching narrows the rows; clearing brings them back.
  const search = js('done-archive-search').locator('input')
  await press(search)
  await search.pressSequentially('release')
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000, message: 'Typing runs onChange.' }).toBe('Last: search release')
  await expect(js(`done-archive-task-${ids[0]}`), 'The search narrows the rows.').toHaveCount(0, { timeout: 5_000 })
  await expect(js(`done-archive-task-${ids[4]}`)).toBeVisible()
  await expect(native(`native-done-archive-task-${ids[0]}`), 'The native archive keeps its own search.').toBeVisible()
  await expect(js('clear-archive-search-button'), 'A search shows the clear button.').toBeVisible()
  await attachScreenshot(catalog, CASE, 'Done archive: search narrows the JavaScript rows')
  await press(js('clear-archive-search-button'))
  await expect(js(`done-archive-task-${ids[0]}`), 'Clear brings every row back.').toBeVisible({ timeout: 5_000 })
  await expect(search).toHaveValue('')
  await press(search)
  await search.pressSequentially('nothing-matches')
  await expect(js('done-archive-empty-state'), 'A search with no matches shows the empty state.').toBeVisible({ timeout: 5_000 })
  expect(await pluginText(js('done-archive-empty-state'))).toBe('No matching tasks')
  await expect(js('done-archive-list'), 'No list while nothing matches.').toHaveCount(0)
  await attachScreenshot(catalog, CASE, 'Done archive: no matching tasks')
  await press(js('clear-archive-search-button'))
  await expect(js('done-archive-list')).toBeVisible({ timeout: 5_000 })

  // Each control runs its own side's handler.
  await press(js(`done-archive-create-pr-${ids[1]}`))
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000, message: 'A PR button runs its handler with its task.' }).toBe(`Last: create pr ${titles[1]}`)
  await press(js(`done-archive-task-${ids[0]}`))
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000, message: 'A row runs open with its task.' }).toBe(`Last: open ${titles[0]}`)
  await expect(js('done-archive-panel'), 'Opening a task slides the panel away.').toHaveCount(0, { timeout: 5_000 })
  await expect(native('native-done-archive-panel'), 'The native archive stays open.').toBeVisible()
  await attachScreenshot(catalog, CASE, 'Done archive: JavaScript panel closed after opening a task')
  await js('done-archive-button').click()
  await expect(js('done-archive-panel'), 'The archive button opens it again.').toBeVisible({ timeout: 5_000 })
  expect(await pluginText(js('js-last-action'))).toBe('Last: toggle open')
  await press(js('close-done-archive-button'))
  await expect(js('done-archive-panel'), 'The close button closes it.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000 }).toBe('Last: close')
  expect(await pluginText(native('native-last-action')), 'The native archive keeps its own state.').toBe('Last: none')
})

import type { Locator } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { lastCommit, openCatalog, selectExample } from './support/catalog'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's Task Item example (PlayhouseUITests+Cases30): TaskItem.js running live
 * beside the board's own task card (board/model.ts cardTree) built from the same sample task.
 */

const box = async (locator: Locator) => (await locator.boundingBox())!

const CASE = 'test_plugin_task_item_renders_from_atoms_like_native'
// case-contract: test_plugin_task_item_renders_from_atoms_like_native | The Plugin Catalog's Task Item page shows the task item composed in JavaScript from atoms beside the native SwiftUI task item built from the same atoms and sample data: both show the same title, progress report, status message and token counter with the same sizes, and the JavaScript tree uses only atoms with the native card's identifiers and context menu; neither shows a pull-request mode pill, pull-request link, create button or conflicts button, which are task card plugins and not part of the task item. Blocking the JavaScript item changes only its status message and the toggle's label (one commit: text, update, text on three nodes) while the native item keeps its own state, clicking the JavaScript card runs its onPress handler (Opened 1 times, one text op) without re-rendering the title or the card, and right-clicking the JavaScript card offers the native card's menu, whose Move to Done runs onMenu with its id (Last: menu done). The time row is one flat row: the clock, the created time and the token counter are siblings in one stack, so the time shows in full (Nov 8, 2026), as wide in the JavaScript item as in the native one and left of the counter. The sample task is not working and has run 2h 5m, so its time row reads its date followed by that total running time (Nov 8, 2026 · 2h 5m total) in both items, whatever its status.
test('test_plugin_task_item_renders_from_atoms_like_native', async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-task-item'), 'Plugins ▸ Plugin Catalog lists the Task Item example.').toBeVisible()
  await selectExample(catalog, 'task-item')
  const jsSide = catalog.getByTestId('plugin-catalog-js-task-item')
  const nativeSide = catalog.getByTestId('plugin-catalog-native-task-item')
  await expect(jsSide, 'The page shows the JavaScript task item.').toBeVisible()
  await expect(nativeSide, 'The page shows the native task item.').toBeVisible()
  await expect(catalog.getByTestId('plugin-error'), 'The JavaScript task item renders without errors.').toHaveCount(0)

  const id = 'C0FFEE00-0000-4000-8000-000000000001'
  const pair = (prefix: string, suffix = '') => ({ js: catalog.getByTestId(`${prefix}${id}${suffix}`), native: catalog.getByTestId(`${prefix}native-${id}${suffix}`) })
  for (const prefix of ['task-card-', 'task-title-', 'task-progress-report-', 'task-progress-label-', 'task-status-message-', 'task-token-usage-counter-']) {
    const { js, native } = pair(prefix)
    await expect(js, `The JavaScript item has ${prefix}…`).toBeVisible({ timeout: 10_000 })
    await expect(native, `The native item has ${prefix}…`).toBeVisible({ timeout: 10_000 })
    const [a, b] = [await box(js), await box(native)]
    expect(Math.abs(a.width - b.width), `${prefix} has the same width in both.`).toBeLessThanOrEqual(1)
    expect(Math.abs(a.height - b.height), `${prefix} has the same height in both.`).toBeLessThanOrEqual(1)
  }
  expect((await pair('task-title-').js.innerText()).trim()).toBe('Add a React renderer for plugins')
  expect(await pair('task-title-').js.innerText(), 'Both show the same title.').toBe(await pair('task-title-').native.innerText())
  expect(await pluginText(pair('task-progress-label-').js)).toBe('Building')
  for (const prefix of ['task-pr-mode-', 'task-create-pr-']) {
    await expect(pair(prefix).js, `The pull request controls (${prefix}…) are task card plugins, not part of the task item.`).toHaveCount(0)
    await expect(pair(prefix).native).toHaveCount(0)
  }
  await expect(pair('task-pr-link-', '-193').js, "The pull request link is the pull-requests plugin's, not part of the task item.").toHaveCount(0)
  await expect(pair('task-pr-link-', '-193').native).toHaveCount(0)
  const jsStatus = pair('task-status-message-').js, nativeStatus = pair('task-status-message-').native
  expect(await pluginText(jsStatus)).toBe('Waiting on CI checks')
  expect(await pluginText(nativeStatus)).toBe('Waiting on CI checks')
  // Squeezed by the atoms' empty frames, the time wrapped or showed "…"; it must show in full.
  for (const [time, counter] of [[pair('task-created-time-').js, pair('task-token-usage-counter-').js], [pair('task-created-time-').native, pair('task-token-usage-counter-').native]]) {
    await expect(time, 'The item shows its created time.').toBeVisible({ timeout: 5_000 })
    expect(await pluginText(time)).toBe('Nov 8, 2026 · 2h 5m total')
    const truncated = await time.evaluate(element => element.scrollWidth > element.clientWidth + 1 || element.getBoundingClientRect().height > 20)
    expect(truncated, 'The created time shows in full, on one line, not truncated.').toBe(false)
    const [timeBox, counterBox] = [await box(time), await box(counter)]
    expect(timeBox.x + timeBox.width, 'The time sits left of the token counter.').toBeLessThanOrEqual(counterBox.x + counterBox.width / 2)
  }
  expect(Math.abs((await box(pair('task-created-time-').js)).width - (await box(pair('task-created-time-').native)).width),
    'The time is as wide in the JavaScript item as in the native one.').toBeLessThanOrEqual(1)
  await attachScreenshot(catalog, CASE, 'Task item: JavaScript beside native')

  const commit = lastCommit(jsSide)
  await catalog.getByTestId('js-toggle-blocked').click()
  await expect.poll(() => pluginText(jsStatus), { timeout: 5_000, message: 'Block ran the JavaScript handler.' }).toBe('Blocked: 2 checks failing')
  expect(await pluginText(nativeStatus), 'The native item keeps its own state.').toBe('Waiting on CI checks')
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: "Blocking changed only the status message and the toggle's label." })
    .toMatch(/^Commit 2: text, update, text → nodes /)
  expect((await catalog.getByTestId('js-toggle-blocked').innerText()).trim()).toBe('Unblock')
  await attachScreenshot(catalog, CASE, 'Task item: JavaScript item blocked')

  await catalog.getByTestId('native-toggle-blocked').click()
  await expect.poll(() => pluginText(nativeStatus), { timeout: 5_000 }).toBe('Blocked: 2 checks failing')
  expect(Math.abs((await box(jsStatus)).height - (await box(nativeStatus)).height), 'Both blocked messages lay out the same.').toBeLessThanOrEqual(1)

  const jsCard = pair('task-card-').js
  const cardBox = await box(jsCard)
  await jsCard.click({ position: { x: cardBox.width / 2, y: cardBox.height * 0.1 } })
  await expect.poll(() => pluginText(catalog.getByTestId('js-opened-count')), { timeout: 5_000, message: 'Clicking the card ran its onPress handler.' }).toBe('Opened 1 times')
  await expect.poll(() => pluginText(commit), { timeout: 5_000 }).toMatch(/^Commit 3: text → node /)
  await attachScreenshot(catalog, CASE, 'Task item: both blocked')

  await jsCard.click({ button: 'right', position: { x: cardBox.width / 2, y: cardBox.height * 0.1 } })
  const moveToDone = catalog.getByTestId('move-task-to-done-menu-item')
  await expect(moveToDone, "The JavaScript card's context menu lists Move to Done.").toBeVisible({ timeout: 5_000 })
  await expect(catalog.getByTestId('rename-task-menu-item'), "It has the native card's menu items.").toBeVisible()
  await expect(catalog.getByTestId('delete-task-menu-item')).toBeVisible()
  await moveToDone.click()
  await expect.poll(() => pluginText(catalog.getByTestId('js-last-action')), { timeout: 5_000, message: 'The menu item ran onMenu with its id.' }).toBe('Last: menu done')
  await expect.poll(() => pluginText(commit), { timeout: 5_000 }).toMatch(/^Commit 4: text → node /)
})

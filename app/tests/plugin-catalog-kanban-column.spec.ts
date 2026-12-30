import type { Locator } from '@playwright/test'
import { attachScreenshot, columnPurpleness } from './support/board'
import { lastCommit, openCatalog, selectExample } from './support/catalog'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's Kanban Column example (PlayhouseUITests+Cases30): KanbanColumn.js running
 * live beside the board's own column composite (board/model.ts columnTree) built from the same
 * sample models, every element the same size, and each side's Add button running its own handler.
 */

const box = async (locator: Locator) => (await locator.boundingBox())!
const contains = (outer: { x: number; y: number; width: number; height: number }, inner: typeof outer) =>
  inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.x + inner.width <= outer.x + outer.width + 0.5 && inner.y + inner.height <= outer.y + outer.height + 0.5
/** The empty state's accessible text: its label, else what it shows. */
const accessible = async (locator: Locator) => `${(await locator.getAttribute('aria-label')) ?? ''} ${await locator.innerText()}`

const CASE = 'test_plugin_kanban_column_renders_from_atoms_like_native'
// case-contract: test_plugin_kanban_column_renders_from_atoms_like_native | The Plugin Catalog's Kanban Column page shows the board's columns composed in JavaScript from atoms beside the native SwiftUI columns the board uses, built from the same atoms and sample models (a column's cards are native and not part of the page): each side shows an empty Backlog column whose empty state holds its Add button (a prominent New Task button, without a pulsing ring, beside the No tasks yet message, the empty state one container labeled by that message) and whose header has none, an In Progress column with a count of 2 and no empty state, a Blocked column with the Waiting for user intervention notice and its empty state, a Waiting Response column washed in its purple accent (a tint Panel filling the column with a soft fill and hairline border in the accent, its pixels visibly purple beside the other columns, and its count in the accent) and its empty state, and a Done column with its empty state, with the board's identifiers (column-heading, column-count, add-backlog-task-button, empty-state, blocked-waiting-indicator), and every one is the same size in both and reads the same text (the uppercased title, the count, No tasks yet with Create a task to get started or Drop a task here). The JavaScript tree uses only atoms (Panel, Stack, Text, Icon, Label, Button, Spacer): each column is a Panel holding the header (a status dot Panel, the title, a Spacer, the count Panel, and for a Backlog with tasks the Add button), then the notice and the empty state, which is a dashed Panel with centered content (for the empty Backlog its message Stack and the prominent Add Button, which has no pulse prop); only the tinted column nests that content in its tint Panel. Pressing the JavaScript Add button runs its onPress in JavaScript (Last: add) as one commit that changes only the readout, and the native Add button runs its own handler without touching the JavaScript side. Rendered with a Backlog that has tasks, the JavaScript Backlog has no empty state and its header ends with the plain bordered small Add button, whose onPress still runs. On the board itself, every column keeps its column-<status>, column-heading-<status> and empty-state-<status> identifiers, the Backlog its Add button and the Blocked column its notice, now built from the same atoms.
test('test_plugin_kanban_column_renders_from_atoms_like_native', async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-kanban-column'), 'Plugins ▸ Plugin Catalog lists the Kanban Column example.').toBeVisible()
  await selectExample(catalog, 'kanban-column')
  const jsSide = catalog.getByTestId('plugin-catalog-js-kanban-column')
  const nativeSide = catalog.getByTestId('plugin-catalog-native-kanban-column')
  await expect(jsSide, 'The page shows the JavaScript columns.').toBeVisible()
  await expect(nativeSide, 'The page shows the native columns.').toBeVisible()
  await expect(catalog.getByTestId('plugin-error'), 'The JavaScript columns render without errors.').toHaveCount(0)

  const js = (id: string) => jsSide.getByTestId(id)
  const native = (id: string) => nativeSide.getByTestId(id)
  async function assertSameSize(id: string) {
    const [jsElement, nativeElement] = [js(id), native(`native-${id}`)]
    await expect(jsElement, `The JavaScript column has ${id}.`).toBeVisible({ timeout: 10_000 })
    await expect(nativeElement, `The native column has ${id}.`).toBeVisible({ timeout: 10_000 })
    const [a, b] = [await box(jsElement), await box(nativeElement)]
    expect(Math.abs(a.width - b.width), `${id} has the same width in both.`).toBeLessThanOrEqual(1)
    expect(Math.abs(a.height - b.height), `${id} has the same height in both.`).toBeLessThanOrEqual(1)
  }
  for (const key of ['backlog', 'in-progress', 'blocked', 'waiting-response', 'done']) {
    for (const id of [`column-${key}`, `column-heading-${key}`, `column-count-${key}`]) await assertSameSize(id)
  }
  for (const id of ['add-backlog-task-button', 'empty-state-backlog', 'blocked-waiting-indicator', 'empty-state-blocked', 'empty-state-waiting-response', 'empty-state-done']) {
    await assertSameSize(id)
  }
  // Only the Waiting Response column is washed purple, on both sides. It is second in the sample,
  // so its top and its neighbours' sit in the window.
  const detail = catalog.getByTestId('plugin-catalog-scroll')
  for (const [side, prefix] of [[js, ''], [native, 'native-']] as const) {
    const waitingTint = await columnPurpleness(side(`${prefix}column-waiting-response`), detail)
    for (const key of ['backlog', 'in-progress']) {
      const neutral = await columnPurpleness(side(`${prefix}column-${key}`), detail)
      expect(waitingTint, `${prefix}column-waiting-response reads purple beside ${key} (${waitingTint} vs ${neutral}).`).toBeGreaterThan(neutral + 0.012)
    }
  }
  await expect(js('empty-state-in-progress'), 'A column with tasks has no empty state.').toHaveCount(0)
  await expect(native('native-empty-state-in-progress')).toHaveCount(0)
  expect(await pluginText(js('column-heading-in-progress'))).toBe('IN PROGRESS')
  expect(await pluginText(js('column-heading-in-progress')), 'Both show the same title.').toBe(await pluginText(native('native-column-heading-in-progress')))
  for (const key of ['backlog', 'in-progress', 'blocked', 'waiting-response', 'done']) {
    expect(await pluginText(js(`column-count-${key}`)), `Both show the same count for ${key}.`).toBe(await pluginText(native(`native-column-count-${key}`)))
  }
  expect(await pluginText(js('column-count-in-progress'))).toBe('2')
  for (const key of ['backlog', 'blocked', 'waiting-response', 'done']) {
    const label = await accessible(js(`empty-state-${key}`))
    expect(label, `The ${key} empty state reads No tasks yet: ${label}`).toContain('No tasks yet')
  }
  expect(await accessible(js('empty-state-backlog'))).toContain('Create a task to get started')
  expect(await accessible(js('empty-state-done'))).toContain('Drop a task here')
  // The empty Backlog's Add button sits in its empty state, below its header, on both sides.
  for (const [side, prefix] of [[js, ''], [native, 'native-']] as const) {
    const [add, empty, heading] = [await box(side(`${prefix}add-backlog-task-button`)), await box(side(`${prefix}empty-state-backlog`)), await box(side(`${prefix}column-heading-backlog`))]
    expect(contains(empty, add), `${prefix}add-backlog-task-button sits inside the empty state.`).toBe(true)
    expect(add.y, `${prefix}add-backlog-task-button is below the header.`).toBeGreaterThan(heading.y + heading.height)
    expect(await accessible(side(`${prefix}empty-state-backlog`)), `${prefix}empty-state-backlog reads its message.`).toContain('Create a task to get started')
  }
  await expect(jsSide.getByText('Waiting for user intervention', { exact: true }), 'The JavaScript Blocked column shows its notice.').toBeVisible()
  await expect(nativeSide.getByText('Waiting for user intervention', { exact: true }), 'The native Blocked column shows its notice.').toBeVisible()
  const [backlog, inProgress] = [await box(js('column-backlog')), await box(js('column-in-progress'))]
  expect(backlog.y + backlog.height, 'The columns stack in the order of the sample.').toBeLessThanOrEqual(inProgress.y)
  await attachScreenshot(catalog, CASE, 'Kanban columns: JavaScript beside native')

  // Pressing Add runs the pressed side's own handler.
  const commit = lastCommit(jsSide)
  await js('add-backlog-task-button').click()
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000, message: 'Add ran its JavaScript handler.' }).toBe('Last: add')
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: 'Pressing Add changed only the readout.' }).toMatch(/^Commit 2: text → node /)
  expect(await pluginText(native('native-last-action')), 'The native columns keep their own state.').toBe('Last: none')
  await native('native-add-backlog-task-button').click()
  await expect.poll(() => pluginText(native('native-last-action')), { timeout: 5_000, message: 'The native Add button ran its handler.' }).toBe('Last: add')
  await attachScreenshot(catalog, CASE, 'Kanban columns: Add pressed in both')
})

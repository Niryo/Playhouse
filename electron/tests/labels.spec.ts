import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, expectTaskIn } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { colorDistance, decodePNG, inkColor } from './support/pixels'

/**
 * The board's labels (PlayhouseUITests+Cases37: labels): the Labels sheet, label tags beside an
 * epic's tag on a card, and board-wide colors and names. The native case reads a tag's color from
 * its pixels, since macOS exposes no value on a tag; Electron's tag carries its color as its
 * accessibility value, which these checks read, alongside a pixel check of the tinted text.
 */

const cmd = process.platform === 'linux' ? 'Control' : 'Meta'
type Label = { id: string; name: string; colorIndex: number; color: string; tasks: { id: string }[] }

const labelsByName = (playhouse: Playhouse) =>
  Object.fromEntries(playhouse.cli<Label[]>('label', 'list').map(label => [label.name, label])) as Record<string, Label>
const labelIDs = (playhouse: Playhouse, id: string) => playhouse.cli<{ labelIDs: string[] }>('task', 'get', id).labelIDs

/** The colour a tag is drawn in, from its pixels. */
async function ink(tag: Locator) {
  const color = inkColor(decodePNG(await tag.screenshot({ scale: 'css', animations: 'disabled' })))
  expect(color, 'A tag is drawn in its label\'s color.').toBeDefined()
  return color
}

async function clearField(page: Page, field: Locator) {
  await field.click()
  await page.keyboard.press(`${cmd}+KeyA`)
  await page.keyboard.press('Backspace')
}

const TAGS = 'test_task_labels_tag_cards_beside_their_epic'
// case-contract: test_task_labels_tag_cards_beside_their_epic | Labels belong to the board, like epics: label create makes one, trimmed, with its own color, optionally on tasks, and label add and label remove put it on any task or take it off, a task keeping its labels in the order they were added and adding one it has being skipped; every task record (task get and task list) lists its label IDs across fresh CLI reads, an empty list for a task with none, and label get lists the label's tasks. In the window, Labels in a card's right-click menu lists every board label with its task count, creates a new label on the task from its field (by Create or Return), and puts an existing label on another task or takes it off by its row; the card's menu names its items Add to Epic, Labels, Rename, Token Stats and Delete, none ending in an ellipsis; each card shows its labels as tags in the label's color on its epic tag's row, to the right of the epic's tag, or on their own for a task with no epic, so two tasks with one label show the same tag in the same color, and renaming the epic renames its tag on the card while the labels stay to its right (the task keeping its epic and labels across fresh CLI reads). Taking a label off its last task, by label remove or by its row, deletes the label, so the board keeps no empty label. Blank, overlong and duplicate names (in any letter case), taking a label off a task that lacks it, and unknown labels and tasks are rejected without changing anything.
test('test_task_labels_tag_cards_beside_their_epic', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const [labeled, other, plain] = ['Labeled task', 'Other task', 'Plain task']
    .map(title => playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] }))
  const labelID = (name: string) => labelsByName(playhouse)[name]?.id
  const labelEpic = playhouse.cli<{ id: string }>('epic', 'create', '--title', 'Label epic', '--task', labeled).id
  // A started task of the epic carries the epic's tag on its card.
  playhouse.seedTaskStatus('In Progress', [labeled])
  await expectTaskIn(page, 'Labeled task', 'In Progress')
  const card = el(`task-card-${labeled}`)
  const epicTag = el(`task-epic-tag-${labeled}`)
  await expect(epicTag).toBeVisible({ timeout: 10_000 })
  expect(labelIDs(playhouse, labeled), 'A task starts with no labels.').toEqual([])

  // The card's menu names its items without ellipses.
  await card.click({ button: 'right' })
  const menuTitles: Record<string, string> = {
    'move-task-to-epic-menu-item': 'Add to Epic', 'edit-task-labels-menu-item': 'Labels', 'rename-task-menu-item': 'Rename',
    'token-stats-task-menu-item': 'Token Stats', 'delete-task-menu-item': 'Delete'
  }
  for (const [id, title] of Object.entries(menuTitles)) {
    await expect(el(id), `The card's menu offers ${title}.`).toBeVisible({ timeout: 5_000 })
    await expect(el(id)).toHaveText(title)
  }
  const menu = page.getByRole('menu')
  const items = await menu.getByRole('menuitem').allInnerTexts()
  expect(items.some(item => item.trim().endsWith('…')), `No menu item ends in an ellipsis: ${items}`).toBe(false)
  await attachElementScreenshot(menu, TAGS, 'task-card-menu-without-ellipses')

  // On a board with no labels, Labels creates the first from its field, by Create and by Return.
  await el('edit-task-labels-menu-item').click()
  await expect(el('task-labels'), 'Labels opens the labels sheet.').toBeVisible({ timeout: 5_000 })
  await expect(el('task-labels-empty'), 'A board with no labels says so.').toBeVisible()
  const create = el('task-labels-create')
  await expect(create, 'An empty name can\'t be created.').toBeDisabled()
  const field = el('task-labels-new-label')
  await field.click()
  await page.keyboard.type('   ')
  await expect(create, "A blank name can't be created.").toBeDisabled()
  await page.keyboard.press(`${cmd}+KeyA`)
  await page.keyboard.type('tests')
  await create.click()
  await expect.poll(() => labelID('tests') != null && JSON.stringify(labelIDs(playhouse, labeled)) === JSON.stringify([labelID('tests')]),
    { timeout: 5_000, message: 'Create makes the label on the task.' }).toBe(true)
  const tests = labelID('tests')!
  await field.click()
  await page.keyboard.type('frontend')
  await page.keyboard.press('Enter')
  await expect.poll(() => labelID('frontend') != null && JSON.stringify(labelIDs(playhouse, labeled)) === JSON.stringify([tests, labelID('frontend')]),
    { timeout: 5_000, message: 'Return creates the label after the others.' }).toBe(true)
  let frontend = labelID('frontend')!
  const testsChoice = el(`task-labels-choice-${tests}`)
  let frontendChoice = el(`task-labels-choice-${frontend}`)
  await expect(frontendChoice, 'The sheet lists every board label.').toBeVisible({ timeout: 5_000 })
  await expect(testsChoice).toHaveAttribute('aria-label', 'tests')
  await expect(testsChoice, 'A label on the task is checked, with its task count.').toHaveAttribute('data-accessibility-value', 'On, 1 task')
  await field.click()
  await page.keyboard.type('TESTS')
  await expect(create, "A label's name can't be created twice, in any letter case.").toBeDisabled()
  await page.keyboard.press(`${cmd}+KeyA`)
  await page.keyboard.type('x'.repeat(41))
  await expect(create, "An overlong name can't be created.").toBeDisabled()
  await clearField(page, field)
  await attachScreenshot(page, TAGS, 'labels-sheet-with-two-labels-on-the-task')

  // A label's row takes it off the task; off its last task, the label is deleted and leaves the sheet.
  await frontendChoice.click()
  await expect.poll(() => labelIDs(playhouse, labeled), { timeout: 5_000, message: 'A checked row takes the label off.' }).toEqual([tests])
  await expect(frontendChoice, 'A label off its last task is deleted.').toHaveCount(0, { timeout: 5_000 })
  expect(Object.keys(labelsByName(playhouse)), 'The board keeps no empty label.').toEqual(['tests'])
  await expect(el(`task-label-tag-${labeled}-1`), 'The deleted label leaves the card.').toHaveCount(0, { timeout: 5_000 })
  await attachScreenshot(page, TAGS, 'labels-sheet-after-taking-a-label-off-its-last-task')
  await field.click()
  await page.keyboard.type('frontend')
  await page.keyboard.press('Enter')
  await expect.poll(() => labelID('frontend') != null && JSON.stringify(labelIDs(playhouse, labeled)) === JSON.stringify([tests, labelID('frontend')]),
    { timeout: 5_000, message: 'The label is made again.' }).toBe(true)
  frontend = labelID('frontend')!
  frontendChoice = el(`task-labels-choice-${frontend}`)
  await expect(frontendChoice).toBeVisible({ timeout: 5_000 })
  await el('task-labels-close').click()
  await expect(el('task-labels')).toHaveCount(0, { timeout: 5_000 })

  // Another task's Labels offers the board's labels, so one label goes on any task.
  const otherCard = el(`task-card-${other}`)
  await expect(otherCard).toBeVisible({ timeout: 5_000 })
  await otherCard.click({ button: 'right' })
  await el('edit-task-labels-menu-item').click()
  await expect(testsChoice, 'Labels lists the labels other tasks made.').toBeVisible({ timeout: 5_000 })
  await expect(testsChoice, 'A label the task lacks is unchecked, with the other tasks it tags counted.').toHaveAttribute('data-accessibility-value', 'Off, 1 task')
  await attachScreenshot(page, TAGS, 'labels-sheet-offering-the-boards-labels-to-another-task')
  await testsChoice.click()
  await expect.poll(() => labelIDs(playhouse, other), { timeout: 5_000, message: 'Choosing a label puts it on the task.' }).toEqual([tests])
  expect(new Set(playhouse.cli<Label>('label', 'get', tests).tasks.map(task => task.id)), 'label get lists the label\'s tasks.').toEqual(new Set([labeled, other]))
  await expect(testsChoice, "The open sheet recounts the label's tasks.").toHaveAttribute('data-accessibility-value', 'On, 2 tasks', { timeout: 5_000 })
  await el('task-labels-close').click()
  await expect(el('task-labels')).toHaveCount(0, { timeout: 5_000 })

  // The card tags each label on the epic tag's row, to its right, in the label's color.
  const firstLabel = el(`task-label-tag-${labeled}-0`)
  const secondLabel = el(`task-label-tag-${labeled}-1`)
  await expect(secondLabel, "The card shows the task's labels.").toBeVisible({ timeout: 5_000 })
  await expect(firstLabel).toHaveAttribute('aria-label', 'Label: tests')
  await expect(secondLabel).toHaveAttribute('aria-label', 'Label: frontend')
  const box = async (locator: Locator) => (await locator.boundingBox())!
  const epicBox = await box(epicTag), firstBox = await box(firstLabel), secondBox = await box(secondLabel)
  expect(Math.abs((epicBox.y + epicBox.height / 2) - (firstBox.y + firstBox.height / 2)), "A label sits on the epic tag's row.").toBeLessThanOrEqual(3)
  expect(firstBox.x, "A label sits to the right of the epic's tag.").toBeGreaterThanOrEqual(epicBox.x + epicBox.width - 1)
  expect(secondBox.x, 'Labels follow in the order they were added.').toBeGreaterThanOrEqual(firstBox.x + firstBox.width - 1)
  const otherLabel = el(`task-label-tag-${other}-0`)
  await expect(otherLabel).toBeVisible({ timeout: 5_000 })
  await expect(otherLabel, 'Two tasks with one label show the same tag.').toHaveAttribute('aria-label', 'Label: tests')
  await expect(el(`task-epic-tag-${other}`), 'A task with no epic shows its labels on their own.').toHaveCount(0)
  const otherBox = await box(otherLabel), otherTitle = await box(el(`task-title-${other}`))
  expect(otherBox.y + otherBox.height, "The labels' row sits above the title.").toBeLessThanOrEqual(otherTitle.y + 1)
  const labels = labelsByName(playhouse)
  await expect(firstLabel, 'One label has one color on every card.').toHaveAttribute('data-accessibility-value', labels.tests.color)
  await expect(otherLabel).toHaveAttribute('data-accessibility-value', labels.tests.color)
  await expect(secondLabel, 'Different labels have different colors.').toHaveAttribute('data-accessibility-value', labels.frontend.color)
  expect(labels.tests.color).not.toBe(labels.frontend.color)
  expect(colorDistance(await ink(firstLabel), await ink(otherLabel)), 'One label has one color on every card.').toBeLessThanOrEqual(0.08)
  expect(colorDistance(await ink(firstLabel), await ink(secondLabel)), 'Different labels have different colors.').toBeGreaterThan(0.15)
  expect(await card.evaluate(card => card.parentElement!.scrollWidth - card.parentElement!.clientWidth), 'All card content fits horizontally').toBeLessThanOrEqual(0)
  const shortName = firstLabel.locator('[data-atom="Text"]')
  expect(await shortName.evaluate(node => node.scrollWidth <= node.clientWidth), 'Short label stays whole beside longer names').toBe(true)
  for (const tag of [epicTag, firstLabel, secondLabel]) {
    const bounds = (await tag.boundingBox())!, parent = (await card.boundingBox())!
    expect(bounds.x + bounds.width).toBeLessThanOrEqual(parent.x + parent.width - 12)
    expect(bounds.width).toBeGreaterThan(35)
  }
  await attachElementScreenshot(card, TAGS, 'card-with-its-epic-tag-and-two-labels')
  await attachElementScreenshot(otherCard, TAGS, 'other-card-with-the-tests-label-in-its-color')
  // Renaming the epic renames the tag on the card the board keeps, its labels still to its right.
  playhouse.cli('epic', 'rename', labelEpic, '--title', 'Renamed label epic')
  await expect(epicTag, "The card's epic tag follows the epic's rename.").toHaveAttribute('aria-label', 'Epic: Renamed label epic', { timeout: 10_000 })
  await expect(firstLabel).toHaveAttribute('aria-label', 'Label: tests')
  const renamedEpic = await box(epicTag)
  expect((await box(firstLabel)).x, "The labels stay to the right of the renamed epic's tag.").toBeGreaterThanOrEqual(renamedEpic.x + renamedEpic.width - 1)
  await attachElementScreenshot(card, TAGS, 'card-after-its-epic-is-renamed')

  // A label added from the CLI reaches the card.
  playhouse.cli('label', 'add', frontend, '--task', plain)
  const plainLabel = el(`task-label-tag-${plain}-0`)
  await expect(plainLabel, 'A label added from the CLI shows on the card.').toBeVisible({ timeout: 10_000 })
  await expect(plainLabel).toHaveAttribute('aria-label', 'Label: frontend')

  // Rejected changes leave the labels as they were.
  expect(playhouse.cliFailure('label', 'create', '--name', ' ').code).toBe('invalid_argument')
  expect(playhouse.cliFailure('label', 'create', '--name', 'x'.repeat(41)).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('label', 'create', '--name', 'Tests', '--task', plain).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('label', 'remove', tests, '--task', plain).code).toBe('invalid_argument')
  expect(playhouse.cliFailure('label', 'add', crypto.randomUUID().toUpperCase(), '--task', plain).code).toBe('not_found')
  expect(playhouse.cliFailure('label', 'add', tests, '--task', crypto.randomUUID().toUpperCase()).code).toBe('not_found')
  expect(Object.keys(labelsByName(playhouse)).length, 'Rejected creates add no label.').toBe(2)
  expect(labelIDs(playhouse, labeled)).toEqual([tests, frontend])
  expect(labelIDs(playhouse, plain)).toEqual([frontend])
})

const COLORS = 'test_labels_keep_board_wide_colors_and_names'
// case-contract: test_labels_keep_board_wide_colors_and_names | Each new label takes the next of the label palette's colors, so labels differ until the palette runs out and then repeat in order, and a label keeps its color across fresh reads. Renaming a label renames it on every task it tags and keeps its color; renaming it to another label's name is rejected. Deleting a label takes it off every task it tagged, leaving the tasks and their other labels, and the window's cards follow each change; deleting an unknown label is rejected. Deleting a task deletes the labels no other task carries and leaves the ones it shares.
test('test_labels_keep_board_wide_colors_and_names', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const [first, second] = ['Tagged task 1', 'Tagged task 2'].map(title => playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] }))
  const labels: Label[] = [playhouse.cli<Label>('label', 'create', '--name', 'tests', '--task', first, '--task', second)]
  labels.push(playhouse.cli<Label>('label', 'create', '--name', 'docs', '--task', first))
  for (let index = 3; index <= 10; index++) labels.push(playhouse.cli<Label>('label', 'create', '--name', `Label ${index}`))
  expect(labels.map(label => label.colorIndex), 'Each new label takes the next color.').toEqual([...Array(10).keys()])
  const colors = labels.map(label => label.color)
  expect(new Set(colors).size, 'Labels all differ until the palette runs out.').toBe(10)
  const repeated = playhouse.cli<Label>('label', 'create', '--name', 'Label 11')
  expect(repeated.colorIndex, 'With every color taken, colors repeat in order.').toBe(0)
  expect(repeated.color).toBe(colors[0])
  const ids = labels.map(label => label.id)
  expect(playhouse.cli<Label>('label', 'get', ids[0]).color, 'A label keeps its color across fresh reads.').toBe(colors[0])

  // Both cards tag the tests label in one color; the docs label has its own.
  const firstTests = el(`task-label-tag-${first}-0`)
  const firstDocs = el(`task-label-tag-${first}-1`)
  const secondTests = el(`task-label-tag-${second}-0`)
  await expect(firstDocs, 'The cards show their labels.').toBeVisible({ timeout: 10_000 })
  await expect(secondTests).toBeVisible({ timeout: 10_000 })
  await expect(firstTests).toHaveAttribute('aria-label', 'Label: tests')
  await expect(secondTests).toHaveAttribute('aria-label', 'Label: tests')
  await expect(firstDocs).toHaveAttribute('aria-label', 'Label: docs')
  await expect(firstTests, 'One label has one color on every card.').toHaveAttribute('data-accessibility-value', colors[0])
  await expect(secondTests).toHaveAttribute('data-accessibility-value', colors[0])
  await expect(firstDocs, 'Different labels have different colors.').toHaveAttribute('data-accessibility-value', colors[1])
  const testsInk = await ink(firstTests)
  expect(colorDistance(await ink(secondTests), testsInk)).toBeLessThanOrEqual(0.08)
  expect(colorDistance(await ink(firstDocs), testsInk)).toBeGreaterThan(0.15)
  await attachElementScreenshot(el(`task-card-${first}`), COLORS, 'first-task-sharing-a-labels-color')
  await attachElementScreenshot(el(`task-card-${second}`), COLORS, 'second-task-sharing-a-labels-color')

  // Renaming renames the label on every card and keeps its color.
  const renamed = playhouse.cli<Label>('label', 'rename', ids[0], '--name', ' unit tests ')
  expect(renamed.name).toBe('unit tests')
  expect(renamed.color, "Renaming keeps the label's color.").toBe(colors[0])
  await expect(firstTests, 'Every card shows the new name.').toHaveAttribute('aria-label', 'Label: unit tests', { timeout: 5_000 })
  await expect(secondTests).toHaveAttribute('aria-label', 'Label: unit tests', { timeout: 5_000 })
  expect(colorDistance(await ink(secondTests), testsInk), 'The renamed label keeps its color on the cards.').toBeLessThanOrEqual(0.08)
  expect(playhouse.cliFailure('label', 'rename', ids[0], '--name', 'DOCS').code).toBe('invalid_argument')
  expect(playhouse.cli<Label>('label', 'get', ids[0]).name, 'A rejected rename leaves the name.').toBe('unit tests')
  await attachScreenshot(page, COLORS, 'a-renamed-label-on-both-cards')

  // Deleting the label takes it off every card, leaving the tasks and their other labels in their colors.
  const docsInk = await ink(firstDocs)
  const deleted = playhouse.cli<{ untaggedTaskIDs: string[] }>('label', 'delete', ids[0])
  expect(new Set(deleted.untaggedTaskIDs)).toEqual(new Set([first, second]))
  await expect(secondTests, 'The deleted label leaves the card.').toHaveCount(0, { timeout: 5_000 })
  await expect(firstTests, "The task's other label stays.").toHaveAttribute('aria-label', 'Label: docs', { timeout: 5_000 })
  await expect(firstDocs).toHaveCount(0)
  expect(colorDistance(await ink(firstTests), docsInk), 'The remaining label keeps its color.').toBeLessThanOrEqual(0.08)
  await attachScreenshot(page, COLORS, 'cards-after-deleting-a-label')
  expect(labelIDs(playhouse, first)).toEqual([ids[1]])
  expect(labelIDs(playhouse, second)).toEqual([])
  await expectTaskIn(page, 'Tagged task 2', 'Backlog')
  expect(playhouse.cliFailure('label', 'delete', ids[0]).code).toBe('not_found')

  // Deleting a task deletes the labels only it carried and keeps the ones it shared.
  playhouse.cli('label', 'add', ids[2], '--task', first, '--task', second)
  const secondShared = el(`task-label-tag-${second}-0`)
  await expect(secondShared).toHaveAttribute('aria-label', 'Label: Label 3', { timeout: 5_000 })
  expect(playhouse.cli<{ deleted: boolean }>('task', 'delete', first).deleted).toBe(true)
  await expect(el(`task-card-${first}`), 'The deleted task leaves the board.').toHaveCount(0, { timeout: 10_000 })
  expect(labelsByName(playhouse).docs, 'Deleting a task deletes the labels no other task carries.').toBeUndefined()
  expect(labelsByName(playhouse)['Label 3'].tasks.map(task => task.id), 'A label the task shared stays on the others.').toEqual([second])
  await expect(secondShared, 'The other card keeps the shared label.').toHaveAttribute('aria-label', 'Label: Label 3')
  expect(labelIDs(playhouse, second)).toEqual([ids[2]])
})

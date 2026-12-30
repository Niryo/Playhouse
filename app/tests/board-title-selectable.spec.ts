import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'

const CASE = 'test_task_title_is_selectable_and_matches_persisted_title'
const cmd = process.platform === 'linux' ? 'Control' : 'Meta'

// case-contract: test_task_title_is_selectable_and_matches_persisted_title | The conversation title has no copy button and its text is selectable: selecting and copying it places the task's exact persisted title on the pasteboard, including spaces, an ampersand and non-ASCII text, after a rename, and fresh CLI/XPC reads report the same title.
test('test_task_title_is_selectable_and_matches_persisted_title', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.createTaskFixture('Before copy', { roots: [playhouse.repository('primary')] })
  const title = 'Café & tea: ready ✓'
  playhouse.cli('task', 'rename', taskID, '--title', title)
  const card = page.getByTestId(`task-card-${taskID.toUpperCase()}`)
  await expect(card, 'The renamed task should appear on the board.').toBeVisible({ timeout: 15_000 })
  // clickTaskCardTitle: the title lies inside the card and a click on it opens the task.
  const cardTitle = page.getByTestId(`task-title-${taskID.toUpperCase()}`)
  const titleBox = (await cardTitle.boundingBox())!, cardBox = (await card.boundingBox())!
  const center = { x: titleBox.x + titleBox.width / 2, y: titleBox.y + titleBox.height / 2 }
  expect(center.x > cardBox.x && center.x < cardBox.x + cardBox.width && center.y > cardBox.y && center.y < cardBox.y + cardBox.height,
    'Task card title must lie inside the visible card.').toBe(true)
  const hit = await page.evaluate(({ x, y }) => {
    const element = document.elementFromPoint(x, y)
    return { testID: element?.getAttribute('data-testid') ?? null, html: element?.outerHTML.slice(0, 300) ?? 'nothing' }
  }, center)
  expect(hit.testID, `A click on the card title should press the card, not ${hit.html}`).toBe(`task-card-${taskID.toUpperCase()}`)
  await page.mouse.click(center.x, center.y)
  const header = page.getByTestId('task-view-title')
  await expect(header, 'Opening the renamed task should show its conversation.').toBeVisible({ timeout: 10_000 })

  await expect(page.getByTestId('task-view-title-copy-button'), 'The conversation title should not have a copy button.').toHaveCount(0)
  await expect(header, 'The header should show the persisted title.').toHaveText(title)
  await app.evaluate(({ clipboard }) => clipboard.clear())
  const box = (await header.boundingBox())!
  await page.mouse.dblclick(box.x + box.width * 0.01 + 1, box.y + box.height / 2)
  await page.keyboard.press(`${cmd}+KeyC`)
  await expect.poll(async () => String(await app.evaluate(async ({ clipboard }) => clipboard.readText())).trim(), {
    timeout: 5_000, message: 'Double-clicking the title\'s first word and copying should place that selected text on the pasteboard.'
  }).toBe('Café')
  await attachScreenshot(page, CASE, 'conversation-title-selected')
  const text = await header.evaluate(element => {
    const range = document.createRange()
    range.selectNodeContents(element)
    const rect = range.getBoundingClientRect()
    return { left: rect.left + 1, right: rect.right - 1, y: rect.top + rect.height / 2 }
  })
  await page.mouse.click(text.left, text.y)
  await page.mouse.down()
  await page.mouse.move(text.right, text.y, { steps: 16 })
  await page.mouse.up()
  await page.keyboard.press(`${cmd}+KeyC`)
  await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toBe(title)
  await attachScreenshot(page, CASE, 'conversation-full-title-selected')
  await attachElementScreenshot(header, CASE, 'selected-title-detail')
  expect(playhouse.cli('task', 'get', taskID).title, 'The copied title should match the persisted title.').toBe(title)
})

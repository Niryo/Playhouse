import type { Locator } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  anchors, anchorsHandle, box, chatScroll, chatValue, exists, midY, openChat, pagesByTitle, sendAnchorPages, separatorTop, shownTitles,
  until, valueOf, type Box
} from './support/chatPages'

/**
 * The search above the standalone chat's page labels (PageAnchors.svelte). As the native case,
 * the chat's 45 pages are built through the CLI before the window opens; every step in the window
 * (hovering the handle, typing, a match's jump, the clear button and Escape) is driven there.
 */

const CASE = 'test_standalone_chat_page_labels_search'

// case-contract: test_standalone_chat_page_labels_search | Above the standalone chat's page labels, a small search field narrows them to the pages whose titles contain its text, read from the whole chat rather than only the newest ten labels, matching case-insensitively and literally: `chat page list --title <text>` returns those pages newest first, its --limit counting matches, surrounding spaces ignored, message text not searched, % and _ matching only themselves, no match an empty list, blank text the same as no filter, and --title without a value invalid_argument. In the chat, the field sits just above the labels the handle slides out, inside their hovered area; typing filters the labels, including a page older than the labels first read, and clicking a match jumps to that page; while the field has the keyboard, unlocked labels stay out after the pointer leaves them. Text that matches nothing shows No matching pages, and the clear button, or Escape, restores every label. The search is Playhouse-owned and shared by Claude and Codex, so one representative provider (Claude) covers the case.
test('test_standalone_chat_page_labels_search', async ({ playhouse }) => {
  test.setTimeout(400_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-chat-page-search')
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const chatID: string = playhouse.cli('chat', 'open').id

  // The oldest page lies beyond the newest ten the labels read at first.
  const topics = ['Kyoto temples', ...Array.from({ length: 42 }, (_, index) => `Topic ${String(index + 1).padStart(2, '0')}`), 'Kyoto ramen', 'Harbor']
  sendAnchorPages(playhouse, chatID, topics.map(title => [title, 1]))
  const pageIDs = pagesByTitle(playhouse)
  expect(Object.keys(pageIDs).length, 'Each turn opens its own titled page.').toBe(topics.length)

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChat(page)

  const column = anchors(page)
  const handle = anchorsHandle(page)
  const search = page.getByTestId('chat-page-anchors-search')
  const clear = page.getByTestId('chat-page-anchors-search-clear')
  const noMatches = page.getByTestId('chat-page-anchors-no-matches')
  const label = (title: string) => page.getByTestId(`chat-page-anchor-${pageIDs[title] ?? 'missing'}`)
  const frameOf = async (locator: Locator) => (await box(locator))!
  const moveOffLabels = async () => {
    const frame = await frameOf(chatScroll(page))
    await page.mouse.move(frame.x + frame.width * 0.85, midY(frame))
  }
  /** Clicks the middle of the search field, as the native case clicks its coordinate. */
  const clickSearch = async () => {
    const frame = await frameOf(search)
    await page.mouse.click(frame.x + frame.width / 2, midY(frame))
  }

  // The search sits just above the labels the handle slides out.
  await expect(handle).toBeVisible({ timeout: 10_000 })
  expect(await exists(search), 'The search folds away with the labels.').toBe(false)
  await handle.hover()
  expect(await until(async () => await exists(column) && await exists(search), 5_000), 'Hovering the handle shows the labels and their search.').toBe(true)
  // Read both frames once they settle: the labels slide in as they come out.
  let frames: [Box, Box] | undefined
  expect(await until(async () => {
    const next: [Box, Box] = [await frameOf(search), await frameOf(column)]
    const settled = !!frames && JSON.stringify(frames) === JSON.stringify(next)
    frames = next
    return settled
  }, 5_000, 120), 'The search and the labels settle.').toBe(true)
  const [searchFrame, anchorsFrame] = frames!
  expect(searchFrame.y + searchFrame.height, 'The search sits above the labels.').toBeLessThanOrEqual(anchorsFrame.y + 1)
  expect(searchFrame.y + searchFrame.height, 'The search sits just above the labels.').toBeGreaterThan(anchorsFrame.y - 12)
  // The field's text starts after the magnifying glass at the labels' leading edge.
  expect(searchFrame.x, "The search starts within the labels' column.").toBeGreaterThanOrEqual(anchorsFrame.x - 1)
  expect(searchFrame.x, "The search starts at the labels' leading edge.").toBeLessThanOrEqual(anchorsFrame.x + 20)
  expect(searchFrame.x + searchFrame.width, 'The search is no wider than the labels.').toBeLessThanOrEqual(anchorsFrame.x + anchorsFrame.width + 1)
  expect(await exists(label('Kyoto temples')), 'The oldest page is not among the labels read first.').toBe(false)
  expect(await exists(label('Harbor'))).toBe(true)
  // The search is inside the labels' hovered area: resting on it keeps unlocked labels out.
  await search.hover()
  await page.waitForTimeout(800)
  expect(await exists(column) && await valueOf(handle) === 'open', 'Hovering the search keeps the labels out.').toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-labels-search-empty')
  await attachElementScreenshot(column.locator('..'), CASE, 'chat-page-labels-search-empty-closeup')

  // Typing narrows the labels to matching titles from the whole chat.
  await clickSearch()
  await page.keyboard.type('kyoto')
  expect(await until(async () => JSON.stringify(await shownTitles(page)) === JSON.stringify(['Kyoto temples', 'Kyoto ramen']), 5_000),
    `The search shows only matching pages, oldest at the top; shown ${JSON.stringify(await shownTitles(page))}.`).toBe(true)
  expect(await exists(clear), 'Typed text offers a clear button.').toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-labels-search-matches')
  await attachElementScreenshot(column.locator('..'), CASE, 'chat-page-labels-search-matches-closeup')

  // While the search has the keyboard, unlocked labels stay out after the pointer leaves.
  await moveOffLabels()
  await page.waitForTimeout(800)
  expect(await exists(column) && await valueOf(handle) === 'open', 'Labels stay out while their search has the keyboard.').toBe(true)

  // A match jumps to its page, even one older than the labels first read.
  await label('Kyoto temples').click()
  expect(await until(async () => ((await separatorTop(page, 'Kyoto temples')) ?? 1_000) < 80, 15_000),
    'Clicking a match shows its page from its first message.').toBe(true)
  const value = await chatValue(page)
  expect(value.startsWith('Showing earlier'), value).toBe(true)

  // Text that matches nothing says so; clearing shows every label again.
  await handle.hover()
  expect(await until(() => exists(search), 5_000)).toBe(true)
  await clickSearch()
  await page.keyboard.type(' zzz')
  expect(await until(async () => await exists(noMatches) && (await shownTitles(page)).length === 0, 5_000),
    `Text matching no title shows No matching pages; shown ${JSON.stringify(await shownTitles(page))}.`).toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-labels-search-no-matches')
  await attachElementScreenshot(column.locator('..'), CASE, 'chat-page-labels-search-no-matches-closeup')
  await clear.click()
  expect(await until(async () => !(await exists(noMatches)) && await exists(label('Harbor')) && !(await exists(clear)), 5_000), 'Clearing restores every label.').toBe(true)
  expect(await search.inputValue(), 'Clearing empties the search.').toBe('')

  // Escape clears too.
  await clickSearch()
  await page.keyboard.type('ramen')
  expect(await until(async () => JSON.stringify(await shownTitles(page)) === JSON.stringify(['Kyoto ramen']), 5_000),
    `shown ${JSON.stringify(await shownTitles(page))}`).toBe(true)
  await search.press('Escape')
  expect(await until(async () => await exists(label('Harbor')) && await exists(label('Topic 42')), 5_000), 'Escape restores every label.').toBe(true)
  expect(await search.inputValue(), 'Escape empties the search.').toBe('')
  expect(await exists(clear), 'An empty search offers no clear button.').toBe(false)
})

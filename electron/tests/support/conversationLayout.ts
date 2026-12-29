import type { Page } from '@playwright/test'
import { expect } from './playhouse'

/** The transcript's and the composer's column with its 28-point sides (native TranscriptLayout: 764 points of content). */
const columnCap = 820
const columnPadding = 28
/** The room an open todo list takes from the transcript's leading edge (native TaskTodosOverlay). */
const todosClearance = 284

/** What the conversation shows: its empty state, messages, or messages moved right by an open todo list. */
type Shown = 'empty' | 'messages' | 'messages beside todos'

/**
 * The task conversation fills its panel, as native's does: the conversation spans the header's
 * width, so its scroller sits on the window's edge, the one-point line above the composer crosses
 * the whole panel, and the message and composer columns are centered in it at their full width.
 * For a conversation with no artifacts pane, terminal or workspace error showing.
 */
export async function expectConversationFillsPanel(page: Page, state: string, shown: Shown) {
  // Retried while the view is still sliding in.
  await expect(() => checkConversationLayout(page, state, shown)).toPass({ timeout: 10_000 })
}

async function checkConversationLayout(page: Page, state: string, shown: Shown) {
  const box = async (id: string) => {
    const found = await page.getByTestId(id).boundingBox({ timeout: 2_000 })
    expect(found, `${state}: ${id} shows.`).toBeTruthy()
    return found!
  }
  const near = (actual: number, expected: number, what: string, tolerance = 1) =>
    expect(Math.abs(actual - expected), `${state}: ${what} is ${actual}, expected ${expected}.`).toBeLessThanOrEqual(tolerance)
  const panel = await box('conversation-header')
  const history = await box('conversation-history')
  const rule = await box('conversation-composer-rule')
  const composer = await box('chat-composer')
  const scroller = await box('conversation-scroll-view')
  near(panel.x + panel.width, await page.evaluate(() => window.innerWidth), "the panel's trailing edge")
  for (const [name, frame] of [['the conversation', history], ['the scroller', scroller], ['the line above the composer', rule]] as const) {
    near(frame.x, panel.x, `${name}'s leading edge`)
    near(frame.width, panel.width, `${name}'s width`)
  }
  near(rule.height, 1, "the line's height", 0.1)
  near(rule.y, history.y + history.height, "the line's place under the conversation")
  near(composer.y, rule.y + rule.height, "the composer's place under the line")
  // The line is drawn: 7% of the primary color, itself 85% opaque.
  const alpha = await page.getByTestId('conversation-composer-rule').evaluate(line => {
    const context = document.createElement('canvas').getContext('2d')!
    context.fillStyle = getComputedStyle(line).backgroundColor
    context.fillRect(0, 0, 1, 1)
    return context.getImageData(0, 0, 1, 1).data[3] / 255
  })
  near(alpha, 0.06, "the line's opacity", 0.015)
  const column = Math.min(columnCap, panel.width)
  const middle = panel.x + panel.width / 2
  near(composer.width, column, "the composer column's width")
  near(composer.x + composer.width / 2, middle, "the composer column's center")

  const empty = page.getByTestId('empty-conversation')
  expect(await empty.count(), `${state}: the empty state ${shown === 'empty' ? 'shows' : 'is gone'}.`).toBe(shown === 'empty' ? 1 : 0)
  if (shown === 'empty') {
    const frame = await box('empty-conversation')
    near(frame.x + frame.width / 2, middle, "the empty state's center")
    // Nothing sits between the header and an empty conversation but the header's one-point line.
    near(history.y, panel.y + panel.height + 1, "the conversation's place under the header's line", 0.1)
    // emptyConversationPlaceholder: 62 points under the header, at least 280 high, its prompt midway below the title.
    const title = await box('empty-conversation-repository-title')
    const prompt = (await empty.locator('.empty-prompt').boundingBox({ timeout: 2_000 }))!
    near(title.y, history.y + 62, "the empty state's title")
    near(frame.height, 280, "the empty state's height")
    near(prompt.y - title.y - title.height, frame.y + frame.height - prompt.y - prompt.height, "the room above the empty state's prompt")
    // The provider's prompt starts 14 points below its icon, the add-repository caption 12 below its button.
    const adds = await page.getByTestId('empty-conversation-add-repository-button').count() > 0
    const mark = adds ? await box('empty-conversation-add-repository-button') : (await empty.locator('[data-icon="bubble.left.and.bubble.right"]').boundingBox({ timeout: 2_000 }))!
    const caption = await box(adds ? 'empty-conversation-add-repository-caption' : 'model-prompt')
    near(caption.y - mark.y - mark.height, adds ? 12 : 14, "the room between the prompt's icon and text", 0.6)
    return
  }
  const messages = (await page.getByTestId('conversation-scroll-view').locator('.column').boundingBox({ timeout: 2_000 }))!
  // An open todo list moves the messages right only as far as they must to clear it (TaskTodosOverlay.transcriptInset).
  const inset = shown === 'messages' ? 0 : Math.max(0, Math.min(todosClearance - columnPadding, 2 * todosClearance + columnCap - panel.width))
  if (shown === 'messages beside todos') {
    const todos = await box('conversation-todos')
    expect(messages.x + columnPadding, `${state}: the messages start past the todo list.`).toBeGreaterThanOrEqual(todos.x + todos.width)
  }
  near(messages.width, Math.min(columnCap, panel.width - inset), "the message column's width")
  near(messages.x + messages.width / 2, middle + inset / 2, "the message column's center")
}

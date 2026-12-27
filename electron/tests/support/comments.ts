import type { Locator, Page } from '@playwright/test'
import type { Annotation } from '../../src/api'
import { commentPrompt } from '../../src/renderer/conversation/comments'
import { decodePNG, pixel, type Bitmap } from './pixels'
import { expect, type Playhouse, type RunningCLI } from './playhouse'
import { revealInConversation } from './transcript-history'

/**
 * The native comment and side chat helpers (PlayhouseUITestSupport01/03/04: addCommentFromSelection,
 * waitForSelectionActionsPill, clickHighlightedText, sendSideChatMessage, orangePixelCount,
 * purplePixelCount) for the Electron transcript, plus the composer's comment serialization, which
 * the CLI sends until the Electron composer can (Electron 09).
 */

/** The element a message's comment sources are measured in: the reply itself or the user bubble inside its row. */
export function commentText(message: Locator): Locator {
  return message.locator(':scope[data-comment-message], [data-comment-message]').first()
}

/** How many orange comment ranges and purple side chat ranges the message paints (data-comment-ranges, data-side-chat-ranges). */
export async function paintedRanges(message: Locator): Promise<{ comments: number; chats: number }> {
  const text = commentText(message)
  if (!(await text.count())) return { comments: 0, chats: 0 }
  return {
    comments: Number(await text.getAttribute('data-comment-ranges') ?? 0),
    chats: Number(await text.getAttribute('data-side-chat-ranges') ?? 0)
  }
}

type Point = { x: number; y: number }
type Span = { start: Point; end: Point; text: string; visible: boolean }

/**
 * The phrase's first and last glyph inside the message's text (list markers left out, as the
 * comment offsets count it), in page coordinates; without a phrase, all of its text, as a click
 * and Command-A selects a native text view's whole text.
 */
async function span(message: Locator, phrase?: string): Promise<Span> {
  return commentText(message).evaluate((root, phrase) => {
    const nodes: Text[] = []
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      // List markers aren't counted; a reply's comment hover card is laid over its text, not part of it.
      acceptNode: node => node.parentElement?.closest('[data-md-marker], [data-testid="response-comment-hover-card"]')
        ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    })
    for (let node = walker.nextNode(); node; node = walker.nextNode()) nodes.push(node as Text)
    const full = nodes.map(node => node.data).join('')
    let from: number, to: number
    if (phrase) {
      from = full.indexOf(phrase)
      if (from < 0) throw Error(`"${phrase}" is not in the message's text: ${full}`)
      to = from + phrase.length
    } else {
      from = full.search(/\S/)
      to = full.length - (full.length - full.trimEnd().length)
    }
    // A start that falls on a node's end begins the next node instead, so it lies inside the
    // text it selects rather than after the whitespace before it (outside any block).
    const locate = (offset: number, start = false) => {
      let remaining = offset
      for (const node of nodes) {
        if (start ? remaining < node.length : remaining <= node.length) return { node, offset: remaining }
        remaining -= node.length
      }
      const last = nodes[nodes.length - 1]
      return { node: last, offset: last.length }
    }
    const glyph = (offset: number) => {
      // The text node holding this character (a boundary offset belongs to the next node).
      let remaining = offset
      for (const node of nodes) {
        if (remaining < node.length) {
          const range = document.createRange()
          range.setStart(node, remaining)
          range.setEnd(node, remaining + 1)
          const rects = Array.from(range.getClientRects())
          return rects[rects.length - 1] ?? range.getBoundingClientRect()
        }
        remaining -= node.length
      }
      throw Error('No glyph at the offset')
    }
    const first = glyph(from), last = glyph(to - 1)
    const start = locate(from, true), end = locate(to)
    const range = document.createRange()
    range.setStart(start.node, start.offset)
    range.setEnd(end.node, end.offset)
    const view = root.closest('[data-testid="conversation-scroll-view"]')?.getBoundingClientRect()
    const inside = (rect: DOMRect) => !view || (rect.top >= view.top && rect.bottom <= view.bottom)
    return {
      start: { x: first.left + 1, y: first.top + first.height / 2 },
      end: { x: last.right - 1, y: last.top + last.height / 2 },
      text: range.toString().trim(),
      visible: inside(first) && inside(last)
    }
  }, phrase)
}

/** Sets the reader's selection over the phrase (or the whole text) and ends it as a mouse up would. */
async function setSelection(message: Locator, phrase?: string) {
  await commentText(message).evaluate((root, phrase) => {
    const nodes: Text[] = []
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      // List markers aren't counted; a reply's comment hover card is laid over its text, not part of it.
      acceptNode: node => node.parentElement?.closest('[data-md-marker], [data-testid="response-comment-hover-card"]')
        ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    })
    for (let node = walker.nextNode(); node; node = walker.nextNode()) nodes.push(node as Text)
    const full = nodes.map(node => node.data).join('')
    const from = phrase ? full.indexOf(phrase) : full.search(/\S/)
    const to = phrase ? from + phrase.length : full.trimEnd().length
    // A start that falls on a node's end begins the next node instead, so it lies inside the
    // text it selects rather than after the whitespace before it (outside any block).
    const locate = (offset: number, start = false) => {
      let remaining = offset
      for (const node of nodes) {
        if (start ? remaining < node.length : remaining <= node.length) return { node, offset: remaining }
        remaining -= node.length
      }
      const last = nodes[nodes.length - 1]
      return { node: last, offset: last.length }
    }
    const start = locate(from, true), end = locate(to)
    const range = document.createRange()
    range.setStart(start.node, start.offset)
    range.setEnd(end.node, end.offset)
    const selection = window.getSelection()!
    selection.removeAllRanges()
    selection.addRange(range)
    root.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, button: 0 }))
  }, phrase)
}

/**
 * Selects the phrase in a message's text, or all of it without one, as the reader does: a real
 * mouse drag from its first glyph to its last (a double click with `doubleClick`, which selects
 * one word), ending on mouse up, which shows the selection pill. Where the drag can't make the
 * exact selection (an endpoint outside the visible transcript, or a drag that lands a glyph off),
 * the same range is set directly and ended with a mouse up. Returns the selected text.
 */
export async function selectText(page: Page, message: Locator, phrase?: string, options: { doubleClick?: boolean; scroll?: boolean } = {}): Promise<string> {
  if (options.scroll !== false) await revealInConversation(page, message)
  const target = await span(message, phrase)
  const selected = () => page.evaluate(() => window.getSelection()?.toString().trim() ?? '')
  if (target.visible) {
    if (options.doubleClick) {
      await page.mouse.dblclick((target.start.x + target.end.x) / 2, (target.start.y + target.end.y) / 2)
    } else {
      await page.mouse.move(target.start.x, target.start.y)
      await page.mouse.down()
      await page.mouse.move(target.end.x, target.end.y, { steps: 12 })
      await page.mouse.up()
    }
    await page.waitForTimeout(100)
  }
  // The selection's text breaks lines between paragraphs, which the range's text nodes don't hold.
  const exact = async () => (await selected()).replace(/\s+/g, '') === target.text.replace(/\s+/g, '')
  if (!target.visible || !(await exact())) {
    await setSelection(message, phrase)
    await page.waitForTimeout(100)
  }
  expect(await exact(), `The selection should cover exactly the chosen text: ${target.text}`).toBe(true)
  return selected()
}

/**
 * The divided pill that selected (or comment-and-side-chat highlighted) conversation text shows:
 * Comment on its left, Side chat on its right (waitForSelectionActionsPill).
 */
export async function waitForSelectionActionsPill(page: Page) {
  const pill = page.getByTestId('selection-actions-pill')
  const comment = page.getByTestId('selection-comment-button')
  const sideChat = page.getByTestId('side-chat-hint-button')
  await expect(sideChat, 'The selection pill should show its Side chat button.').toBeVisible({ timeout: 8_000 })
  await expect(comment, 'The selection pill should show its Comment button beside Side chat.').toBeVisible({ timeout: 3_000 })
  await expect(sideChat).toHaveAttribute('aria-label', 'Side chat')
  await expect(comment).toHaveAttribute('aria-label', 'Comment')
  const [commentBox, sideChatBox] = [(await comment.boundingBox())!, (await sideChat.boundingBox())!]
  expect(commentBox.x, `Comment is the pill's left half and Side chat its right (comment ${JSON.stringify(commentBox)}, side chat ${JSON.stringify(sideChatBox)}).`)
    .toBeLessThan(sideChatBox.x)
  return { pill, comment, sideChat }
}

/**
 * With conversation text selected, adds `comment` on it through the selection pill's Comment
 * button and the comment popover it opens, submitting with the popover's arrow or Return
 * (addCommentFromSelection).
 */
export async function addCommentFromSelection(page: Page, comment: string, options: { submitWithReturn?: boolean; screenshot?: () => Promise<void> } = {}) {
  const pill = await waitForSelectionActionsPill(page)
  const popover = page.getByTestId('comment-popover')
  await expect(popover, 'A selection alone must not open the comment popover.').toHaveCount(0)
  await pill.comment.click()
  await expect(popover, "The pill's Comment button should open the comment popover.").toBeVisible({ timeout: 8_000 })
  await expect(page.getByTestId('side-chat-bubble'), 'Comment must not open the side chat bubble.').toHaveCount(0)
  const field = page.getByTestId('comment-input-field')
  await expect(field, 'The comment popover should show its comment field.').toBeVisible({ timeout: 5_000 })
  await expect(field).toHaveAttribute('placeholder', 'Add an optional comment…')
  await expect(field, "A new comment's field starts empty.").toHaveValue('')
  const submit = page.getByTestId('add-comment-button')
  await expect(submit, 'The comment popover should show its submit arrow.').toBeVisible()
  await expect(submit).toHaveAttribute('aria-label', 'Add comment')
  await expect(page.getByTestId('discard-comment-button'), 'A new comment has nothing to discard.').toHaveCount(0)
  await field.click()
  // Typing a long comment would take most of a case's time budget.
  if (comment.length > 100) await field.fill(comment)
  else if (comment) await field.pressSequentially(comment)
  if (options.screenshot) await options.screenshot()
  if (options.submitWithReturn) await field.press('Enter')
  else await submit.click()
  await expect(popover, 'Adding the comment should close the comment popover.').toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId('side-chat-user-message-0'), 'A comment is never sent to a side chat.').toHaveCount(0)
}

/**
 * Clicks a few points into the first characters of highlighted text, selecting nothing; what it
 * holds reopens once the double-click interval passes, so callers wait for it (clickHighlightedText).
 * The text is scrolled into view first.
 */
export async function clickHighlightedText(page: Page, message: Locator) {
  await revealInConversation(page, message)
  const target = await span(message)
  expect(target.visible, 'The highlighted text should scroll into view.').toBe(true)
  await page.mouse.click(target.start.x + 3, target.start.y)
}

/** Sends `message` from the open side chat bubble and returns the answer at `index` (sendSideChatMessage). */
export async function sendSideChatMessage(page: Page, message: string, index: number, expected: string): Promise<Locator> {
  const input = page.getByTestId('side-chat-input')
  await expect(input).toBeVisible({ timeout: 5_000 })
  await input.click()
  await input.pressSequentially(message)
  await input.press('Enter')
  const question = page.getByTestId(`side-chat-user-message-${index - 1}`)
  await expect(question, 'The side chat should show the question it sent.').toBeVisible({ timeout: 10_000 })
  await expect(question).toHaveText(message)
  const answer = page.getByTestId(`side-chat-assistant-message-${index}`)
  await expect(answer, `The side chat should answer with ${expected}.`).toContainText(expected, { timeout: 30_000 })
  await expect(input, 'Sending should clear the side chat composer.').toHaveValue('')
  return answer
}

// The native screenshot colors (PlayhouseUITestSupport03.isOrangePixel and purplePixelCount), 0–255.
const isOrange = ([red, green, blue]: number[]) => red > 0.45 * 255 && red > green + 0.08 * 255 && green > blue + 0.08 * 255
const isPurple = ([red, green, blue]: number[]) => blue > 0.5 * 255 && red > green + 0.15 * 255 && blue > green + 0.25 * 255

async function bitmap(element: Locator): Promise<Bitmap> {
  return decodePNG(await element.screenshot({ animations: 'disabled', caret: 'hide' }))
}

function count(image: Bitmap, matches: (color: number[]) => boolean): number {
  let total = 0
  for (let y = 0; y < image.height; y++) for (let x = 0; x < image.width; x++) if (matches(pixel(image, x, y))) total++
  return total
}

/** orangePixelCount: glyphs a comment colors in the element's screenshot. */
export const orangePixels = async (element: Locator) => count(await bitmap(element), isOrange)
/** purplePixelCount: glyphs a side chat colors in the element's screenshot. */
export const purplePixels = async (element: Locator) => count(await bitmap(element), isPurple)

/** orangePixelFillRatio: the orange pixels' share of their bounding box (glyphs, not a filled marker). */
export async function orangeFillRatio(element: Locator): Promise<number> {
  const image = await bitmap(element)
  let total = 0, minX = image.width, maxX = 0, minY = image.height, maxY = 0
  for (let y = 0; y < image.height; y++) for (let x = 0; x < image.width; x++) {
    if (!isOrange(pixel(image, x, y))) continue
    total++
    minX = Math.min(minX, x); maxX = Math.max(maxX, x); minY = Math.min(minY, y); maxY = Math.max(maxY, y)
  }
  return total ? total / Math.max(1, (maxX - minX + 1) * (maxY - minY + 1)) : 0
}

/**
 * assertGrayBorderedUserBubble: a neutral gray fill lighter than the transcript behind it, light
 * text, no blue accent, and a thin light border on both sides.
 */
export async function expectGrayBorderedUserBubble(bubble: Locator) {
  const image = await bitmap(bubble)
  const neutral = ([red, green, blue]: number[]) => Math.max(red, green, blue) - Math.min(red, green, blue) < 0.04 * 255
    ? (red + green + blue) / 3 / 255 : undefined
  const buckets = new Map<number, number>()
  let sampled = 0, blue = 0
  for (let x = 0; x < image.width; x += 2) for (let y = 0; y < image.height; y += 2) {
    const color = pixel(image, x, y)
    sampled++
    if (color[2] > color[0] + 0.25 * 255 && color[2] > color[1] + 0.1 * 255) blue++
    const luminance = neutral(color)
    if (luminance !== undefined && luminance < 0.5) buckets.set(Math.floor(luminance * 50), (buckets.get(Math.floor(luminance * 50)) ?? 0) + 1)
  }
  expect(blue, 'User messages should no longer render a blue accent bubble.').toBe(0)
  const [fillBucket, fillCount] = [...buckets.entries()].sort((a, b) => b[1] - a[1])[0] ?? [undefined, 0]
  const background = neutral(pixel(image, 2, image.height - 2))
  expect(fillBucket !== undefined && background !== undefined, 'The user bubble should have a neutral gray fill over a neutral background.').toBe(true)
  const fill = (fillBucket! + 0.5) / 50
  expect(fillCount / Math.max(sampled, 1), 'The gray fill should dominate the user bubble.').toBeGreaterThan(0.3)
  expect(fill, `The bubble fill (${fill}) should be a lighter gray than the transcript background (${background}).`).toBeGreaterThan(background! + 0.05)
  let light = 0
  for (let x = 0; x < image.width; x += 2) for (let y = 0; y < image.height; y += 2) {
    const luminance = neutral(pixel(image, x, y))
    if (luminance !== undefined && luminance > fill + 0.4) light++
  }
  expect(light, 'User message text should stay light on the gray bubble.').toBeGreaterThan(20)
  const stroked = (y: number, xs: number[]) => xs.some(x => {
    const luminance = neutral(pixel(image, x, y))
    return luminance !== undefined && luminance > fill + 0.05 && luminance < fill + 0.3
  })
  const edge = Array.from({ length: Math.min(6, image.width) }, (_, index) => index)
  let bordered = false
  for (let y = Math.floor(image.height * 0.15); y < Math.floor(image.height * 0.65); y += Math.max(1, Math.floor(image.height / 20))) {
    if (stroked(y, edge) && stroked(y, edge.map(x => image.width - 1 - x))) { bordered = true; break }
  }
  expect(bordered, 'The user bubble should have a thin light border on both sides of its gray fill.').toBe(true)
}

/** The unsent comments saved with a task's draft (task comments <id> list). */
export function savedComments(playhouse: Playhouse, taskID: string): Annotation[] {
  return playhouse.cli<{ comments: Annotation[] }>('task', 'comments', taskID, 'list').comments ?? []
}

/**
 * The composer's send of its unsent comments, through the CLI until the Electron composer sends
 * (Electron 09): the saved comments, in the order they were added, serialized with the freeform
 * text as the composer does, taken off the draft (`task comments --json []`, as the composer's
 * send takes them from the chip) and sent. Returns the message and, with `background`, the
 * running send.
 */
export function sendPendingComments(playhouse: Playhouse, taskID: string, freeform = '', options: { background?: boolean } = {}):
  { message: string; comments: Annotation[]; running?: RunningCLI } {
  const comments = savedComments(playhouse, taskID)
  expect(comments.length, 'There should be unsent comments to send.').toBeGreaterThan(0)
  const message = commentPrompt(freeform, comments)
  playhouse.cli('task', 'comments', taskID, '--json', '[]')
  if (options.background) return { message, comments, running: playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', message) }
  playhouse.cli('conversation', 'send', taskID, '--message', message)
  return { message, comments }
}

import { existsSync, readFileSync } from 'node:fs'
import type { Locator, Page } from '@playwright/test'
import { attachScreenshot } from './board'
import { selectText } from './comments'
import { expect, type Playhouse } from './playhouse'
import { decodePNG, pixel } from './pixels'
import { openTask, ordinaryMessages, scrollView } from './transcript'
import { revealInConversation, scrollTranscriptUntilExists } from './transcript-history'
import { waitForStableFrame } from './transcript-live'

/**
 * The native side chat helpers (openSideChatOnReply, waitForSelectionActionsPill,
 * waitForSideChatBubble, sendSideChatMessage, clickHighlightedText, purplePixelCount) for the
 * Electron transcript's comment layer (CommentLayer, SideChatBubble).
 */

export type Box = { x: number; y: number; width: number; height: number }
type Geometry = { text: string; bounds: Box; first: Box; last: Box }

/**
 * The geometry of `phrase` (by default the whole shown text) inside a message's text element,
 * list markers left out as comments.ts measures them.
 */
async function phrase(element: Locator, text: string | undefined): Promise<Geometry | undefined> {
  return element.evaluate((root, phrase) => {
    const nodes: Text[] = []
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode: node => (node.parentElement?.closest('[data-md-marker]') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT)
    })
    for (let node = walker.nextNode(); node; node = walker.nextNode()) nodes.push(node as Text)
    const whole = nodes.map(node => node.data).join('')
    let start: number, end: number
    if (phrase) {
      start = whole.indexOf(phrase)
      if (start < 0) return undefined
      end = start + phrase.length
    } else {
      start = whole.search(/\S/)
      if (start < 0) return undefined
      end = whole.trimEnd().length
    }
    // A start lies inside a node's characters; an end may sit just after a node's last one.
    const locate = (offset: number, isEnd: boolean) => {
      let rest = offset
      for (const node of nodes) {
        if (isEnd ? rest <= node.length : rest < node.length) return { node, offset: rest }
        rest -= node.length
      }
      return undefined
    }
    const from = locate(start, false), to = locate(end, true)
    const before = locate(end - 1, false)
    if (!from || !to || !before) return undefined
    const box = (rect: DOMRect) => ({ x: rect.left, y: rect.top, width: rect.width, height: rect.height })
    const range = document.createRange()
    range.setStart(from.node, from.offset)
    range.setEnd(to.node, to.offset)
    const firstCharacter = document.createRange()
    firstCharacter.setStart(from.node, from.offset)
    firstCharacter.setEnd(from.node, from.offset + 1)
    const lastCharacter = document.createRange()
    lastCharacter.setStart(before.node, before.offset)
    lastCharacter.setEnd(before.node, before.offset + 1)
    const firstRects = firstCharacter.getClientRects(), lastRects = lastCharacter.getClientRects()
    if (!firstRects.length || !lastRects.length) return undefined
    return {
      text: range.toString(), bounds: box(range.getBoundingClientRect()),
      first: box(firstRects[0]), last: box(lastRects[lastRects.length - 1])
    }
  }, text)
}

/**
 * Selects `text` in a message with a mouse drag from its first character to its last, as a reader
 * selects it, or without it all of the message's text with a click in it and Select All
 * (comments.ts selectText); returns the selection's text and bounds.
 */
export async function selectMessageText(page: Page, element: Locator, text?: string): Promise<{ text: string; bounds: Box }> {
  expect(await revealInConversation(page, element), 'The text to select should be in view.').toBe(true)
  expect(await waitForStableFrame(element), 'The text should settle before it is selected.').toBe(true)
  await selectText(page, element, text)
  const geometry = await phrase(element, text)
  expect(geometry, `The message should show ${text ?? 'its text'}.`).toBeTruthy()
  return { text: geometry!.text, bounds: geometry!.bounds }
}

/**
 * clickHighlightedText: a single click on the first characters of highlighted text, selecting
 * nothing; the bubble reopens once the double-click interval passes, so callers wait for it. The
 * text is brought into view first, as the transcript follows the newest turn.
 */
export async function clickHighlightedText(page: Page, element: Locator) {
  expect(await scrollTranscriptUntilExists(page, element), 'The highlighted text should scroll into view.').toBe(true)
  expect(await revealInConversation(page, element)).toBe(true)
  await waitForStableFrame(element)
  const geometry = await phrase(element, undefined)
  expect(geometry, 'The highlighted text should be shown.').toBeTruthy()
  const { first } = geometry!
  await page.mouse.click(first.x + first.width / 2, first.y + first.height / 2)
}

/**
 * waitForSelectionActionsPill: the divided pill a selection shows, Comment on its left and Side
 * chat on its right.
 */
export async function waitForSelectionActionsPill(page: Page): Promise<{ pill: Locator; comment: Locator; sideChat: Locator }> {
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
 * waitForSideChatBubble: with text selected, the pill shows above it and no bubble opens until its
 * Side chat is clicked; clicking it hides the pill and opens the bubble at the selection.
 */
export async function waitForSideChatBubble(page: Page, caseID: string, selection: Box, hintScreenshot?: string,
  { userMessage = false, centered = false } = {}): Promise<Locator> {
  const { pill, comment, sideChat } = await waitForSelectionActionsPill(page)
  const bubble = page.getByTestId('side-chat-bubble')
  const hint = (await sideChat.boundingBox())!
  const transcript = (await scrollView(page).boundingBox())!
  expect(hint.y >= transcript.y && hint.y + hint.height <= transcript.y + transcript.height,
    `The Side chat hint should be inside the transcript (hint ${JSON.stringify(hint)}, transcript ${JSON.stringify(transcript)}).`).toBe(true)
  const where = `(hint ${JSON.stringify(hint)}, selection ${JSON.stringify(selection)}, transcript ${JSON.stringify(transcript)})`
  if (userMessage && selection.y - transcript.y < 57) {
    // No room above a message at the transcript's top edge: the hint is pinned just inside that edge.
    expect(hint.y, `The Side chat hint should be pinned inside the transcript's top edge ${where}.`).toBeLessThanOrEqual(transcript.y + 12)
    expect(hint.height, `The pinned Side chat hint should not be clipped by the transcript's top edge ${where}.`).toBeGreaterThanOrEqual(28)
    await sideChat.click({ trial: true, timeout: 2_000 })
  } else if (userMessage) {
    expect(hint.y + hint.height, `The Side chat hint should sit above the selected text ${where}.`).toBeLessThanOrEqual(selection.y + 8)
  } else {
    // A reply's hint starts above its text, or just inside the transcript's top edge when the reply is scrolled above it.
    expect(hint.y, `The Side chat hint should start above the selected text ${where}.`).toBeLessThanOrEqual(Math.max(selection.y + 4, transcript.y + 12))
  }
  expect(hint.x + hint.width > selection.x - 60 && hint.x < selection.x + selection.width + 60,
    `The Side chat hint should be over the selected text's columns (hint ${JSON.stringify(hint)}, selection ${JSON.stringify(selection)}).`).toBe(true)
  if (centered) {
    const comments = (await comment.boundingBox())!
    const middle = (comments.x + hint.x + hint.width) / 2
    expect(Math.abs(middle - selection.x - selection.width / 2), `The selection pill should be centred over the selection; its centre is ${middle} ${where}.`).toBeLessThan(70)
    expect(hint.y >= selection.y - 60 && hint.y + hint.height <= selection.y + selection.height + 60,
      `The Side chat hint should sit just above the selection or at its start ${where}.`).toBe(true)
  }
  await page.waitForTimeout(800)
  await expect(bubble, 'A selection alone must not open the side chat bubble.').toHaveCount(0)
  await expect(page.getByTestId('comment-popover'), 'A selection alone must not open the comment popover.').toHaveCount(0)
  if (hintScreenshot) await attachScreenshot(page, caseID, hintScreenshot)
  await sideChat.click()
  await expect(bubble, 'Clicking the Side chat hint should open the side chat bubble.').toBeVisible({ timeout: 8_000 })
  await expect(pill, 'The selection pill should go away once its bubble is open.').toHaveCount(0, { timeout: 3_000 })
  await expect(comment).toHaveCount(0)
  await expect(page.getByTestId('comment-popover'), 'Side chat must not open the comment popover.').toHaveCount(0)
  await expect(bubble.getByTestId('add-comment-button'), 'The side chat bubble has no Comment button.').toHaveCount(0)
  expect(await waitForStableFrame(bubble), 'The side chat bubble should settle before it is measured.').toBe(true)
  const frame = (await bubble.boundingBox())!
  // 480 to 660 points wide with its padding (the native accessibility frame is its content, 28 narrower).
  expect(frame.width >= 470 && frame.width <= 670, `The side chat bubble should be 480 to 660 points wide with its padding (${JSON.stringify(frame)}).`).toBe(true)
  expect(frame.height >= 100 && frame.height <= 630, `The side chat bubble should fit its chat, up to its maximum height (${JSON.stringify(frame)}).`).toBe(true)
  expect(frame.x + frame.width > selection.x && frame.x < selection.x + selection.width,
    `The bubble should open over the selected text's columns (bubble ${JSON.stringify(frame)}, selection ${JSON.stringify(selection)}).`).toBe(true)
  const gap = Math.min(Math.abs(frame.y - (selection.y + selection.height)), Math.abs(frame.y + frame.height - selection.y), Math.abs(frame.y - selection.y))
  expect(gap, `The bubble should open right at the selection (bubble ${JSON.stringify(frame)}, selection ${JSON.stringify(selection)}).`).toBeLessThan(60)
  return bubble
}

export type OpenedSideChat = { taskID: string; replyID: string; reply: Locator; selection: { text: string; bounds: Box }; bubble: Locator }

/**
 * openSideChatOnReply: creates `title` with the primary fixture as its root, runs its first turn
 * through the CLI (as the native helper does), opens its conversation, selects all of the reply's
 * text and opens the side chat bubble on it from the pill.
 */
export async function openSideChatOnReply(
  playhouse: Playhouse, page: Page, caseID: string, title: string, root: string, beforeOpening: (taskID: string) => void = () => {}
): Promise<OpenedSideChat> {
  const taskID = playhouse.createTaskFixture(title, { roots: [root] })
  playhouse.cli('conversation', 'send', taskID, '--message', 'Explain the design of the parser.')
  beforeOpening(taskID)
  const reply = ordinaryMessages(playhouse.cli('conversation', 'history', taskID).messages as any[])
    .filter(message => message.role === 'assistant').at(-1)
  expect(reply?.id, "The task's first turn should have a reply.").toBeTruthy()
  const replyID = String(reply.id)
  await openTask(page, title)
  const replyText = page.getByTestId(`assistant-message-${replyID}`)
  expect(await scrollTranscriptUntilExists(page, replyText), "The task's reply should be visible.").toBe(true)
  expect(await waitForStableFrame(replyText), 'The reply should settle before its text is selected.').toBe(true)
  const selection = await selectMessageText(page, replyText)
  const bubble = await waitForSideChatBubble(page, caseID, selection.bounds, 'Comment and Side chat pill above the selected reply')
  return { taskID, replyID, reply: replyText, selection, bubble }
}

/** sendSideChatMessage: sends `message` from the open bubble with Return and returns the answer at `index`. */
export async function sendSideChatMessage(page: Page, message: string, index: number, expected: string): Promise<Locator> {
  const input = page.getByTestId('side-chat-input')
  await expect(input).toBeVisible({ timeout: 5_000 })
  await input.click()
  await page.keyboard.type(message)
  await page.keyboard.press('Enter')
  const question = page.getByTestId(`side-chat-user-message-${index - 1}`)
  await expect(question, 'The side chat should show the question it sent.').toBeVisible({ timeout: 10_000 })
  await expect(question).toHaveText(message)
  const answer = page.getByTestId(`side-chat-assistant-message-${index}`)
  await expect(answer, `The side chat should answer with ${expected}.`).toContainText(expected, { timeout: 30_000 })
  await expect(input, 'Sending should clear the side chat composer.').toHaveValue('')
  return answer
}

/** The answer's shown text, its Markdown rendered. */
export const shownText = async (element: Locator) => (await element.innerText()).trim()

/** purplePixelCount: pixels of the side-chat purple (#AF52DE / #BF5AF2) in an element's screenshot. */
export async function purplePixelCount(element: Locator): Promise<number> {
  const bitmap = decodePNG(await element.screenshot({ animations: 'disabled', caret: 'hide' }))
  let count = 0
  for (let y = 0; y < bitmap.height; y++)
    for (let x = 0; x < bitmap.width; x++) {
      const [red, green, blue] = pixel(bitmap, x, y)
      if (blue > 127 && red > green + 38 && blue > green + 64) count++
    }
  return count
}

/** The side-chatted ranges a message's text paints (Message.svelte's data-side-chat-ranges). */
export const sideChatRanges = async (element: Locator) => Number((await element.getAttribute('data-side-chat-ranges')) ?? 0)

/** The turns a Claude fixture recorded, with the side chat's tool decisions. */
export function claudeHistoryTurns(executable: string): Record<string, any>[] {
  const path = executable + '.history'
  if (!existsSync(path)) return []
  try { return JSON.parse(readFileSync(path, 'utf8')).turns ?? [] } catch { return [] }
}

/** Test actual hit targets, including clipping by ancestors and overlays. */
export async function expectChatControls(page: Page, focused = false) {
  const bubble = page.getByTestId('side-chat-bubble')
  if (focused) await expect(bubble.getByTestId('side-chat-input')).toBeFocused()
  expect(await waitForStableFrame(bubble)).toBe(true)
  await expect(bubble).toBeInViewport({ ratio: 1 })
  for (const id of ['side-chat-send-button', 'side-chat-copy-selection', 'side-chat-model-picker-menu']) {
    const target = bubble.getByTestId(id)
    await expect(target).toBeInViewport({ ratio: 1 })
    expect(await target.evaluate(node => {
      const r = node.getBoundingClientRect()
      return node.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2))
    })).toBe(true)
  }
  expect(await bubble.evaluate(node => {
    const frame = node.getBoundingClientRect(), copy = node.querySelector('button')!.getBoundingClientRect()
    const arrow = getComputedStyle(node.parentElement!, '::before')
    return frame.right - copy.right < 24 && parseFloat(arrow.width) > 0 && parseFloat(arrow.left) > 0 &&
      parseFloat(arrow.left) < frame.width && !!node.querySelector('.header > [data-icon]')
  })).toBe(true)
}

import { existsSync, readFileSync } from 'node:fs'
import type { Locator, Page } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'

/**
 * The standalone chat helpers the native chat and parallel-page cases share
 * (PlayhouseUITests+Cases35 and PlayhouseUITestSupport03): the chat sidebar's own controls and
 * transcript, apart from a parallel page's panel or a task conversation drawn over the board;
 * the parallel bubbles, their placeholders and panel; the page labels and separators; and the
 * CLI reads (`chat bubble list`, `chat page list`, `conversation history`) the cases poll.
 */

export const chatSidebar = (page: Page) => page.getByTestId('chat-sidebar')

/** chatSidebarElement: one of the chat sidebar's own controls, apart from an opened bubble's conversation. */
export const chatElement = (page: Page, testID: string) => chatSidebar(page).getByTestId(testID).first()

/** The chat's transcript scroll view (never a parallel page's or a task's). */
export const chatScroll = (page: Page) => chatSidebar(page).getByTestId('conversation-scroll-view')

/** The chat transcript's accessibility value ("Showing latest 80 of 100 messages"). */
export const chatScrollValue = async (page: Page) => (await chatScroll(page).getAttribute('data-accessibility-value')) ?? ''

/** parallelPanelElement: a control inside the opened parallel page's panel. */
export const panelElement = (page: Page, testID: string) => page.getByTestId('parallel-chat-panel').getByTestId(testID).first()

/** parallelBubbleButton: the bubble showing `prompt`, found by its open button's label. */
export const bubbleButton = (page: Page, prompt: string) =>
  page.getByTestId('parallel-chat-bubble-open').and(page.getByRole('button', { name: prompt, exact: true })).first()

/** The bubble card that shows `prompt` (a stored bubble, which has a close button). */
export const bubbleCard = (page: Page, prompt: string) =>
  page.getByTestId('parallel-chat-bubble').filter({ has: page.getByRole('button', { name: prompt, exact: true }) })
    .filter({ has: page.getByTestId('parallel-chat-bubble-close') }).first()

/** parallelBubbleClose: the close button in the same bubble as `prompt`. */
export const bubbleClose = (page: Page, prompt: string) => bubbleCard(page, prompt).getByTestId('parallel-chat-bubble-close')

/** parallelPlaceholder: the chat's placeholder row for the bubble asking `prompt`. */
export const placeholder = (page: Page, prompt: string) =>
  chatScroll(page).locator(`[data-testid="parallel-chat-placeholder"][aria-label=${JSON.stringify(prompt)}]`).first()

/** The chat's messages with exactly this text, top to bottom (rendered ones only, as the transcript is virtualized). */
export async function chatMessages(page: Page, text: string): Promise<Locator[]> {
  const rows = chatScroll(page).locator(`:is([data-testid^="user-message-"], [data-testid^="assistant-message-"])[aria-label=${JSON.stringify(text)}]`)
  const found: { row: Locator; y: number }[] = []
  for (const row of await rows.all()) {
    const box = await row.boundingBox().catch(() => null)
    if (box) found.push({ row, y: box.y })
  }
  return found.sort((a, b) => a.y - b.y).map(item => item.row)
}

export async function box(locator: Locator) {
  return (await locator.count()) ? (await locator.first().boundingBox()) ?? undefined : undefined
}

/** Whether the element is rendered and intersects the chat's scroll view. */
export async function intersectsChat(page: Page, element: Locator): Promise<boolean> {
  const [frame, viewport] = await Promise.all([box(element), box(chatScroll(page))])
  return !!frame && !!viewport && frame.y < viewport.y + viewport.height && frame.y + frame.height > viewport.y && frame.height > 0
}

/** Whether the element lies fully inside the chat's scroll view. */
export async function insideChat(page: Page, element: Locator): Promise<boolean> {
  const [frame, viewport] = await Promise.all([box(element), box(chatScroll(page))])
  return !!frame && !!viewport && frame.y >= viewport.y - 1 && frame.y + frame.height <= viewport.y + viewport.height + 1
}

/** Wheels the chat's transcript like a reader (negative is up), then lets a frame pass. */
export async function chatWheel(page: Page, deltaY: number) {
  const viewport = await box(chatScroll(page))
  if (!viewport) return
  await page.mouse.move(viewport.x + viewport.width / 2, viewport.y + viewport.height / 2)
  await page.mouse.wheel(0, deltaY)
  await page.waitForTimeout(60)
}

/** bringIntoTranscriptViewport: wheels the chat until `target` lies inside it, in steps toward it. */
export async function revealInChat(page: Page, target: Locator): Promise<boolean> {
  let previous: number | undefined
  let still = 0
  for (let attempt = 0; attempt < 40; attempt++) {
    const [frame, viewport] = await Promise.all([box(target), box(chatScroll(page))])
    if (!frame || !viewport) return false
    if (frame.y >= viewport.y - 1 && frame.y + frame.height <= viewport.y + viewport.height + 1) return true
    if (previous !== undefined && Math.abs(previous - frame.y) < 1) {
      if (++still >= 2) break
    } else still = 0
    previous = frame.y
    if (frame.y < viewport.y) await chatWheel(page, -Math.min(200, viewport.y - frame.y + 24))
    else await chatWheel(page, Math.min(200, frame.y + frame.height - (viewport.y + viewport.height) + 24))
    await page.waitForTimeout(100)
  }
  return insideChat(page, target)
}

/**
 * scrollTranscriptUntilExists for the chat: scrolls up (loading earlier pages on the way), then
 * down, until the virtualized transcript renders `target`, then brings it into view.
 */
export async function scrollChatUntilExists(page: Page, target: Locator): Promise<boolean> {
  const found = async () => {
    if (!(await target.count())) return false
    await revealInChat(page, target)
    return (await target.count()) > 0
  }
  if (await found()) return true
  for (const delta of [-300, 300]) {
    for (let step = 0; step < 60; step++) {
      await chatWheel(page, delta)
      if (await found()) return true
      const counts = (await chatScrollValue(page)).match(/(\d+) of (\d+)/)
      if (!counts || counts[1] !== counts[2]) continue
      const metrics = await chatScroll(page).evaluate(element => ({ top: element.scrollTop, height: element.clientHeight, extent: element.scrollHeight }))
      if (delta < 0 ? metrics.top <= 1 : metrics.top + metrics.height >= metrics.extent - 1) break
    }
  }
  return found()
}

/** chatPageSeparatorIsVisible: the chat shows the separator titling `title`'s page in its viewport. */
export async function chatPageSeparatorIsVisible(page: Page, title: string): Promise<boolean> {
  const separator = chatScroll(page).locator(`[data-testid="chat-page-separator"][aria-label=${JSON.stringify(title)}]`)
  return intersectsChat(page, separator)
}

/** The page labels' handle and one page's label. */
export const anchorsHandle = (page: Page) => page.getByTestId('chat-page-anchors-handle')
export const pageLabel = (page: Page, pageID: string) => page.getByTestId(`chat-page-anchor-${pageID}`)
export const valueOf = async (locator: Locator) => (await locator.getAttribute('data-accessibility-value')) ?? ''

/** openReturnedParallelPage: slides the labels out, jumps to the page and waits for its separator. */
export async function openReturnedParallelPage(page: Page, pageID: string, title: string) {
  const handle = anchorsHandle(page)
  await expect(handle).toBeVisible({ timeout: 10_000 })
  await handle.hover()
  const label = pageLabel(page, pageID)
  await expect(label, `The returned page ${title} has a label.`).toBeVisible({ timeout: 10_000 })
  await label.click()
  await expect.poll(() => chatPageSeparatorIsVisible(page, title), {
    timeout: 15_000, message: 'Selecting the returned page shows its transcript separator.'
  }).toBe(true)
}

/**
 * sendInParallelFromChat: types `prompt` into the chat's composer and presses Send in parallel.
 * (The native helper also measures the button against Send beside it; the chat composer's Send
 * is Electron 09's.)
 */
export async function sendInParallelFromChat(page: Page, prompt: string, capture?: (button: Locator) => Promise<void>) {
  const composer = chatElement(page, 'message-composer')
  await expect(composer).toBeVisible({ timeout: 15_000 })
  await composer.click()
  await composer.pressSequentially(prompt)
  const button = chatElement(page, 'composer-send-in-parallel-button')
  await expect(button, 'The chat offers Send in parallel.').toBeVisible({ timeout: 5_000 })
  await expect(button).toBeEnabled({ timeout: 5_000 })
  // Send in parallel sits on Send's line, just after it, and is the smaller of the two.
  const send = chatElement(page, 'send-message-button')
  await expect(send, 'Send shows beside Send in parallel.').toBeVisible()
  const [parallelFrame, sendFrame] = [(await button.boundingBox())!, (await send.boundingBox())!]
  expect(Math.abs((parallelFrame.y + parallelFrame.height / 2) - (sendFrame.y + sendFrame.height / 2)), 'Send in parallel is centered on Send.').toBeLessThanOrEqual(2)
  const gap = parallelFrame.x - (sendFrame.x + sendFrame.width)
  expect(gap, 'Send in parallel follows Send.').toBeGreaterThanOrEqual(0)
  expect(gap, 'Send in parallel sits close to Send.').toBeLessThanOrEqual(8)
  expect(parallelFrame.width, 'Send in parallel is smaller than Send.').toBeLessThan(sendFrame.width)
  await capture?.(button)
  await button.click()
}

export type ChatBubbleRecord = { id: string; prompt: string; isRunning: boolean; anchorTurnID?: string; [key: string]: unknown }

/** parallelBubbles: `chat bubble list`. */
export const parallelBubbles = (playhouse: Playhouse): ChatBubbleRecord[] => playhouse.cli('chat', 'bubble', 'list').bubbles ?? []

/** parallelHistoryTexts: the texts of a conversation's history (the chat's, or a bubble's). */
export const historyTexts = (playhouse: Playhouse, id: string): string[] =>
  ((playhouse.cli('conversation', 'history', id).messages ?? []) as any[]).map(message => message.text).filter((text): text is string => typeof text === 'string')

/** parallelChatPages: `chat page list`, newest first. */
export const chatPages = (playhouse: Playhouse): Record<string, any>[] => playhouse.cli('chat', 'page', 'list').pages ?? []

/** restartChatStatus: `chat status`. */
export const chatStatus = (playhouse: Playhouse): Record<string, any> => playhouse.cli('chat', 'status')

/** restartChatPageTexts: the texts of one page's messages (`chat page read`). */
export const chatPageTexts = (playhouse: Playhouse, pageID: string): string[] =>
  ((playhouse.cli('chat', 'page', 'read', pageID).messages ?? []) as any[]).map(message => message.text).filter((text): text is string => typeof text === 'string')

/** The Claude fixture's recorded turns ending with `prompt`, apart from Playhouse's page classifier. */
export function fixtureTurns(executable: string, prompt: string): Record<string, any>[] {
  const path = executable + '.history'
  if (!existsSync(path)) return []
  let turns: Record<string, any>[] = []
  try { turns = JSON.parse(readFileSync(path, 'utf8')).turns ?? [] } catch {}
  return turns.filter(turn => {
    const text = String(turn.userText ?? '')
    return text.endsWith(prompt) && !text.startsWith('Classify the latest user message')
  })
}

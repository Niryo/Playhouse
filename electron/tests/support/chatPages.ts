import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { decodePNG, pixel } from './pixels'
import { captureDirectory, expect, type Playhouse } from './playhouse'
import { relaunch } from './transcript-resume'

/**
 * The standalone chat page helpers the native page-label, recall and New page cases share
 * (PlayhouseUITestSupport02/03 and the closures of PlayhouseUITests+Cases10/13/34): the chat's
 * own transcript and its "Showing latest N of M" value, the page labels (PageAnchors.svelte) and
 * their handle, the page separators, jumping to a page from its label, the fixture's recorded
 * turns and the chat relaunch (refreshStandaloneChatSidebar).
 *
 * The chat composer's Send is Electron 09's, so the cases send chat messages through
 * `conversation send <chat-id>`, the daemon path the composer uses, and the open chat follows the
 * turn through the daemon's conversation watch.
 */

export type Box = { x: number; y: number; width: number; height: number }

export const chatSidebar = (page: Page) => page.getByTestId('chat-sidebar')
/** The chat's transcript scroll view (never a task's). */
export const chatScroll = (page: Page) => chatSidebar(page).getByTestId('conversation-scroll-view')
/** The transcript's accessibility value ("Showing latest 80 of 144 messages"). */
export const chatValue = async (page: Page) =>
  (await chatScroll(page).count()) ? (await chatScroll(page).getAttribute('data-accessibility-value')) ?? '' : ''
/** How many messages the chat's transcript has loaded, from its value. */
export const renderedCount = async (page: Page) => Number((await chatValue(page)).match(/(\d+) of/)?.[1] ?? 0)

export const anchors = (page: Page) => page.getByTestId('chat-page-anchors')
export const anchorsHandle = (page: Page) => page.getByTestId('chat-page-anchors-handle')
export const anchorsLock = (page: Page) => page.getByTestId('chat-page-anchors-lock')

/** XCUIElement.exists. */
export const exists = async (locator: Locator) => (await locator.count()) > 0
/** The element's box, or undefined while it is not rendered. */
export async function box(locator: Locator): Promise<Box | undefined> {
  return (await locator.count()) ? (await locator.first().boundingBox()) ?? undefined : undefined
}
/** XCUIElement.value: the element's accessibility value, or undefined when it doesn't exist. */
export async function valueOf(locator: Locator): Promise<string | undefined> {
  return (await locator.count()) ? (await locator.first().getAttribute('data-accessibility-value')) ?? undefined : undefined
}
/** XCUIElement.label: the accessible name (aria-label), or the text without one. */
export async function labelOf(locator: Locator): Promise<string> {
  if (!(await locator.count())) return ''
  return (await locator.first().getAttribute('aria-label')) ?? (await locator.first().innerText()).trim()
}
export const contains = (outer: Box, inner: Box, slack = 0.5) =>
  inner.x >= outer.x - slack && inner.y >= outer.y - slack &&
  inner.x + inner.width <= outer.x + outer.width + slack && inner.y + inner.height <= outer.y + outer.height + slack
export const intersects = (a: Box, b: Box) => a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
export const midX = (frame: Box) => frame.x + frame.width / 2
export const midY = (frame: Box) => frame.y + frame.height / 2

/** waitUntil: polls `condition` until it holds or `timeout` passes. */
export async function until(condition: () => boolean | Promise<boolean>, timeout: number, interval = 50): Promise<boolean> {
  const deadline = Date.now() + timeout
  for (;;) {
    if (await condition()) return true
    if (Date.now() >= deadline) return false
    await new Promise(resolve => setTimeout(resolve, interval))
  }
}

/** Opens the standalone chat from the board sidebar's Chat entry and waits for its history (waitForConversationLoad). */
export async function openChat(page: Page) {
  const entry = page.getByTestId('chat-sidebar-button')
  await expect(entry, 'The board sidebar offers a Chat entry.').toBeVisible({ timeout: 20_000 })
  await entry.click()
  await expect(chatSidebar(page), 'Clicking Chat opens the standalone chat.').toBeVisible({ timeout: 10_000 })
  await waitForChatLoad(page)
}

/** waitForConversationLoad: the chat's transcript has read its history. */
export async function waitForChatLoad(page: Page) {
  await expect.poll(async () => await exists(chatScroll(page)) && await chatValue(page) !== 'Loading conversation history', {
    timeout: 15_000, message: "The opened chat's history should finish loading."
  }).toBe(true)
}

/**
 * refreshStandaloneChatSidebar: the board sidebar's Chat entry hides the chat, the app relaunches
 * on the same profile and daemon, and the same entry shows the chat again.
 */
export async function refreshStandaloneChatSidebar(playhouse: Playhouse, app: ElectronApplication): Promise<{ app: ElectronApplication; page: Page }> {
  const current = app.windows()[0]
  const entry = current.getByTestId('chat-sidebar-button')
  await expect(entry, 'The board sidebar\'s Chat entry should be a visible way to hide the chat.').toBeVisible({ timeout: 5_000 })
  await entry.click()
  await expect(chatSidebar(current), 'Pressing the Chat entry should slide the chat sidebar away.').toHaveCount(0, { timeout: 5_000 })
  const next = await relaunch(playhouse, app)
  await openChat(next.page)
  return next
}

/** The chat's page separators titled `title`, top to bottom (chatPageSeparators). */
export const separators = (page: Page, title: string) =>
  chatScroll(page).locator(`[data-testid="chat-page-separator"][aria-label=${JSON.stringify(title)}]`)

/** The top of the first separator titled `title`, relative to the transcript's top. */
export async function separatorTop(page: Page, title: string): Promise<number | undefined> {
  const [frame, viewport] = await Promise.all([box(separators(page, title)), box(chatScroll(page))])
  return frame && viewport ? frame.y - viewport.y : undefined
}

/** chatPageSeparatorIsVisible: the chat's transcript renders a separator titled `title`. */
export const chatPageSeparatorIsVisible = async (page: Page, title: string) => exists(separators(page, title))

/** A rendered message of the chat whose accessible label contains `text` (transcriptContains). */
export const chatMessageContaining = (page: Page, text: string) =>
  chatScroll(page).locator(`[role="group"][aria-label*=${JSON.stringify(text)}]`)
export const chatContains = async (page: Page, text: string) => exists(chatMessageContaining(page, text))

/**
 * chatTranscriptShows(_:belowPage:): a message containing `text` shows below the newest separator
 * titled `title`, so an identical message of an earlier page can't stand in for it.
 */
export async function chatShowsBelowPage(page: Page, text: string, title: string): Promise<boolean> {
  const separator = (await separators(page, title).all()).at(-1)
  const top = separator ? (await separator.boundingBox())?.y : undefined
  if (top === undefined) return false
  for (const row of await chatMessageContaining(page, text).all()) {
    const frame = await row.boundingBox()
    if (frame && frame.y > top) return true
  }
  return false
}

/** Wheels the chat's transcript like a reader (negative is up), then lets a frame pass. */
export async function chatWheel(page: Page, deltaY: number) {
  const viewport = await box(chatScroll(page))
  if (!viewport) return
  await page.mouse.move(viewport.x + viewport.width / 2, viewport.y + viewport.height / 2)
  await page.mouse.wheel(0, deltaY)
  await page.waitForTimeout(60)
}

/** Whether `element` is rendered and intersects the chat's transcript. */
export async function inChatView(page: Page, element: Locator): Promise<boolean> {
  const [frame, viewport] = await Promise.all([box(element), box(chatScroll(page))])
  return !!frame && !!viewport && frame.height > 0 && intersects(frame, viewport)
}

/**
 * scrollTranscriptUntilExists for the chat: a row the virtualized transcript renders only near the
 * viewport, found by scrolling up (loading earlier messages on the way) and then down, then
 * brought into view.
 */
export async function scrollChatUntilExists(page: Page, target: Locator): Promise<boolean> {
  const inside = async () => {
    const [frame, viewport] = await Promise.all([box(target), box(chatScroll(page))])
    return !!frame && !!viewport && frame.y >= viewport.y - 1 && frame.y + frame.height <= viewport.y + viewport.height + 1
  }
  const reveal = async () => {
    for (let attempt = 0; attempt < 40; attempt++) {
      const [frame, viewport] = await Promise.all([box(target), box(chatScroll(page))])
      if (!frame || !viewport) return false
      if (await inside()) return true
      if (frame.y < viewport.y) await chatWheel(page, -Math.min(200, viewport.y - frame.y + 24))
      else await chatWheel(page, Math.min(200, frame.y + frame.height - (viewport.y + viewport.height) + 24))
      await page.waitForTimeout(80)
    }
    return inside()
  }
  if (await exists(target) && await reveal()) return true
  for (const delta of [-300, 300]) {
    for (let step = 0; step < 80; step++) {
      await chatWheel(page, delta)
      if (await exists(target) && await reveal()) return true
      const counts = (await chatValue(page)).match(/(\d+) of (\d+)/)
      if (!counts || counts[1] !== counts[2]) continue
      const { top, height, extent } = await chatScroll(page).evaluate(pane => ({ top: pane.scrollTop, height: pane.clientHeight, extent: pane.scrollHeight }))
      if (delta < 0 ? top <= 1 : top + height >= extent - 1) break
    }
  }
  return exists(target)
}

/** revealWholeTranscript for the chat: scrolls up until every message is loaded. */
export async function revealWholeChat(page: Page, timeout = 90_000): Promise<boolean> {
  const deadline = Date.now() + timeout
  while (Date.now() < deadline) {
    const counts = (await chatValue(page)).match(/(\d+) of (\d+)/)
    if (counts && counts[1] === counts[2]) return true
    await chatScroll(page).evaluate(pane => { pane.scrollTop = 0 })
    await chatWheel(page, -400)
  }
  return false
}

/** The chat's pages with messages, by title (`chat page list --limit 100`). */
export function pagesByTitle(playhouse: Playhouse): Record<string, string> {
  const pages: any[] = playhouse.cli('chat', 'page', 'list', '--limit', '100').pages ?? []
  const ids: Record<string, string> = {}
  for (const page of pages) if ((page.messageCount ?? 0) > 0) ids[String(page.title)] = String(page.id)
  return ids
}

/** Builds a chat of titled pages: each `anchor-page:<Title>:<replies>` turn opens its own page. */
export function sendAnchorPages(playhouse: Playhouse, chatID: string, pages: [string, number][]) {
  for (const [title, replies] of pages) {
    playhouse.cli('conversation', 'send', chatID, '--message', `anchor-page:${title.replaceAll(' ', '-')}:${replies}`)
  }
}

/** The Claude fixture's recorded turns, apart from Playhouse's page classifier (`<executable>.history`). */
export function fixtureTurns(executable: string, endingWith?: string): Record<string, any>[] {
  const path = executable + '.history'
  if (!existsSync(path)) return []
  let turns: Record<string, any>[] = []
  try { turns = JSON.parse(readFileSync(path, 'utf8')).turns ?? [] } catch {}
  return turns.filter(turn => {
    const text = String(turn.userText ?? '')
    return !text.startsWith('Classify the latest user message') && (endingWith === undefined || text.endsWith(endingWith))
  })
}

export type NewestTurnLayout = { questionTop: number; spaceBelow: number; viewHeight: number; text: string; fits: boolean; holds: boolean }

/**
 * The chat's newest turn at the transcript's end, against TranscriptLayout's rule: a turn that fits
 * the view keeps its question at the top (12 points down) with filler under it, and a taller one
 * ends at its last row with only the end padding (24) below. `fits` says which one applies.
 */
export async function newestTurnAtEnd(page: Page): Promise<NewestTurnLayout | undefined> {
  const measured = await chatScroll(page).evaluate(async pane => {
    pane.scrollTop = pane.scrollHeight
    for (let frame = 0; frame < 3; frame++) await new Promise(resolve => requestAnimationFrame(resolve))
    const questions = [...pane.querySelectorAll<HTMLElement>('[data-testid^="user-message-"]')]
    const rows = [...pane.querySelectorAll<HTMLElement>('[data-row]')]
    if (!questions.length || !rows.length) return undefined
    const view = pane.getBoundingClientRect()
    const question = questions.reduce((a, b) => (b.getBoundingClientRect().top > a.getBoundingClientRect().top ? b : a))
    const lastRow = rows.reduce((a, b) => (b.getBoundingClientRect().bottom > a.getBoundingClientRect().bottom ? b : a))
    return {
      questionTop: Math.round(question.getBoundingClientRect().top - view.top),
      spaceBelow: Math.round(view.bottom - lastRow.getBoundingClientRect().bottom),
      viewHeight: Math.round(view.height),
      text: (question.textContent ?? '').trim().slice(0, 60),
    }
  })
  if (!measured) return undefined
  const turnHeight = measured.viewHeight - measured.spaceBelow - measured.questionTop
  const fits = turnHeight <= measured.viewHeight - 24 - 12 - 2
  const holds = fits
    ? measured.questionTop >= 6 && measured.questionTop <= 30 && measured.spaceBelow > 24 + 4
    : measured.spaceBelow <= 24 + 4 && measured.questionTop < 12
  return { ...measured, fits, holds }
}

/**
 * The space the chat's transcript leaves under the last row it has loaded, read at the end of what
 * is loaded (the row with the highest index). An earlier page shown on its own holds no latest-turn
 * filler, so only the transcript's end padding (24) is left.
 */
export async function spaceUnderLoadedEnd(page: Page): Promise<{ space?: number; count: number; loadedNewer: boolean; frames: number }> {
  // Reaching the end reads the following messages, so the space is read on each frame until two
  // frames agree, before those messages arrive (loadedNewer when they come first).
  return chatScroll(page).evaluate(async pane => {
    const column = () => pane.querySelector<HTMLElement>('[data-count]')
    const count = Number(column()?.dataset.count ?? 0)
    pane.scrollTop = pane.scrollHeight
    let previous: number | undefined
    for (let frame = 1; frame <= 60; frame++) {
      await new Promise(resolve => requestAnimationFrame(resolve))
      const current = column()
      if (!current || Number(current.dataset.count) !== count) return { count, loadedNewer: true, frames: frame }
      const last = current.querySelector<HTMLElement>(`[data-index="${count - 1}"]`)
      if (pane.scrollTop + pane.clientHeight < pane.scrollHeight - 2) pane.scrollTop = pane.scrollHeight
      const space = last ? Math.round(current.getBoundingClientRect().bottom - last.getBoundingClientRect().bottom) : undefined
      if (space !== undefined && previous !== undefined && Math.abs(space - previous) <= 1) return { space, count, loadedNewer: false, frames: frame }
      previous = space
    }
    return { space: previous, count, loadedNewer: false, frames: 60 }
  })
}

/** The label of the page marked current, when exactly one is (currentLabelTitle). */
export async function currentLabelTitle(page: Page): Promise<string | undefined> {
  const current = anchors(page).locator('[data-testid^="chat-page-anchor-"][data-accessibility-value="current"]')
  return (await current.count()) === 1 ? (await current.getAttribute('aria-label')) ?? undefined : undefined
}

/** How many labels have their middle inside the labels' column. */
export async function labelsInView(page: Page): Promise<number> {
  const column = await box(anchors(page))
  if (!column) return 0
  let count = 0
  for (const label of await anchors(page).locator('[data-testid^="chat-page-anchor-"]').all()) {
    const frame = await label.boundingBox()
    if (frame && contains(column, { x: midX(frame), y: midY(frame), width: 0, height: 0 })) count++
  }
  return count
}

/** The labels' titles as they show, top to bottom (shownTitles). */
export async function shownTitles(page: Page): Promise<string[]> {
  if (!(await exists(anchors(page)))) return []
  return anchors(page).locator('[data-testid^="chat-page-anchor-"]').evaluateAll(labels => labels.map(label => label.getAttribute('aria-label') ?? ''))
}

/**
 * Scrolls the labels with the pointer resting at their middle (scrollLabels); positive `up`
 * scrolls toward older labels, as the native case's positive delta does.
 */
export async function scrollLabels(page: Page, up: number) {
  const column = await box(anchors(page))
  if (!column) return
  await page.mouse.move(midX(column), midY(column))
  await page.mouse.wheel(0, -up)
  await page.waitForTimeout(60)
}

/** The most saturated pixel across the middle of an element's picture (lineSaturation): near 0 for gray. */
export async function lineSaturation(element: Locator): Promise<number> {
  const bitmap = decodePNG(await element.screenshot({ scale: 'css', animations: 'disabled' }))
  let saturation = 0
  const middle = Math.floor(bitmap.height / 2)
  for (let x = 0; x < bitmap.width; x++) {
    for (let y = Math.max(0, middle - 4); y <= Math.min(bitmap.height - 1, middle + 4); y++) {
      const channels = pixel(bitmap, x, y)
      saturation = Math.max(saturation, (Math.max(...channels) - Math.min(...channels)) / 255)
    }
  }
  return saturation
}

/** Grows the window's height by `delta` points, within the screen (the native case drags its bottom edge). */
export async function growWindow(app: ElectronApplication, delta: number) {
  await app.evaluate(({ BrowserWindow, screen }, grow) => {
    const window = BrowserWindow.getAllWindows()[0]
    const bounds = window.getBounds()
    const area = screen.getDisplayMatching(bounds).workArea
    const y = Math.max(area.y, Math.min(bounds.y, area.y + area.height - bounds.height - grow))
    window.setBounds({ x: bounds.x, y, width: bounds.width, height: Math.min(area.height, bounds.height + grow) })
  }, delta)
}

/** attachRegionScreenshot: the window region that holds every given element, for the case's evidence. */
export async function attachRegionScreenshot(page: Page, caseID: string, elements: Locator[], name: string) {
  const frames = (await Promise.all(elements.map(box))).filter((frame): frame is Box => !!frame)
  if (!frames.length) return
  const left = Math.max(0, Math.min(...frames.map(frame => frame.x)) - 8)
  const top = Math.max(0, Math.min(...frames.map(frame => frame.y)) - 8)
  const right = Math.max(...frames.map(frame => frame.x + frame.width)) + 8
  const bottom = Math.max(...frames.map(frame => frame.y + frame.height)) + 8
  await page.screenshot({ path: join(captureDirectory(caseID), `${name}.png`), clip: { x: left, y: top, width: right - left, height: bottom - top } })
}

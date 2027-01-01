import { spawnSync } from 'node:child_process'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { card } from './board'
import { expect, fixtureTaskPrompt, type Playhouse } from './playhouse'

/**
 * The native transcript helpers (PlayhouseUITestSupport01/02) for the Electron transcript: opening
 * a task, the scroll view's "Showing latest N of M messages" value, the daemon's history-read
 * diagnostics, the conversation store's rows, scrolling like a reader and checking what is in view.
 */

/** The transcript being read: a chat left open on the board stays mounted, hidden, under a task. */
export const scrollView = (page: Page) => page.locator('[data-testid="conversation-scroll-view"]:not([aria-hidden="true"] *)')

/** The scroll view's accessibility value (TaskConversationTranscriptView). */
export const scrollValue = async (page: Page) => (await scrollView(page).getAttribute('data-accessibility-value')) ?? ''

/** How many messages the transcript has loaded, from its value. */
export async function renderedCount(page: Page): Promise<number> {
  return Number((await scrollValue(page)).match(/(\d+) of/)?.[1] ?? 0)
}

/**
 * Opens a task's conversation from its board card and waits for its transcript. A task whose case
 * saved the fixture prompt on purpose keeps it in the composer (`promptCleared: false`).
 */
export async function openTask(page: Page, title: string, { promptCleared = true } = {}) {
  const target = card(page, title)
  await expect(target, `The card ${title} is on the board.`).toBeVisible({ timeout: 20_000 })
  // Near the title, as a reader clicks a card: its center can hold a control (the pull request mode pill).
  await target.click({ position: { x: 16, y: 12 } })
  await expect(page.getByTestId('task-conversation')).toBeVisible()
  await expect(page.getByTestId('task-view-title')).toHaveText(title)
  if (promptCleared) await settleFixturePrompt(page)
  await expect(scrollView(page), `${title} loads its conversation history.`)
    .not.toHaveAttribute('data-accessibility-value', 'Loading conversation history', { timeout: 15_000 })
}

/**
 * A fixture task's prompt is cleared right after it is created (Playhouse.cli), and a loaded
 * machine can show its composer before that reaches the window: typing then would join the old text.
 */
export async function settleFixturePrompt(page: Page) {
  // The task's editor, not the chat sidebar's text field.
  const composer = page.getByTestId('task-conversation').getByTestId('message-composer')
  if (await composer.count()) await expect(composer, "The fixture's cleared prompt leaves the composer.")
    .not.toHaveAttribute('data-accessibility-value', fixtureTaskPrompt, { timeout: 15_000 })
}

export async function returnToBoard(page: Page) {
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('task-conversation')).toHaveCount(0)
}

/** The daemon's conversation.history.read diagnostics for a task (its key is upper case). */
export function historyReads(playhouse: Playhouse, taskID: string): Record<string, any>[] {
  const key = taskID.toUpperCase()
  return playhouse.diagnostics().filter(event => event.event === 'conversation.history.read' && event.taskID === key)
}

/** Rows of the conversation store (Conversations-v1.sqlite), as text, through Python's sqlite3. */
export function conversationRows(playhouse: Playhouse, sql: string): (string | null)[][] {
  const result = spawnSync('python3', ['-I', '-c', `
import json, sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
rows = [[None if v is None else str(v) for v in row] for row in db.execute(sys.argv[2])]
db.commit()
print(json.dumps(rows))
`, join(playhouse.dataDirectory, 'Conversations-v1.sqlite'), sql], { encoding: 'utf8' })
  if (result.status !== 0) throw Error(`sqlite: ${result.stderr}`)
  return JSON.parse(result.stdout)
}

/** Runs statements against the conversation store; they go on stdin, as a long seed outgrows an argument. */
export function conversationExecute(playhouse: Playhouse, sql: string) {
  const result = spawnSync('python3', ['-I', '-c', `
import sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
db.executescript(sys.stdin.read())
db.commit()
`, join(playhouse.dataDirectory, 'Conversations-v1.sqlite')], { encoding: 'utf8', input: sql, maxBuffer: 256 * 1024 * 1024 })
  if (result.error || result.status !== 0) throw Error(`sqlite: ${result.error?.message ?? result.stderr}`)
}

/** Messages without Playhouse's outcome nudges and their replies (ordinaryMessages). */
export function ordinaryMessages(messages: any[]): any[] {
  let inNudge = false
  return messages.filter(message => {
    if (message.role === 'user') inNudge = String(message.text ?? '').includes('Playhouse internal outcome nudge:')
    return !inNudge
  })
}

/** The transcript row that shows a history message (transcriptRow). */
export function transcriptRow(page: Page, message: { id: string; role: string; text?: string }): Locator {
  if (message.role === 'assistant') return page.getByTestId(`assistant-message-${message.id}`)
  return page.getByTestId(`user-message-${message.id}`).or(page.getByTestId(`playhouse-message-${message.id}`))
}

/** Whether an element is rendered and intersects the scroll view's frame. */
export async function isVisibleIn(page: Page, element: Locator): Promise<boolean> {
  if (!(await element.count())) return false
  const [box, viewport] = await Promise.all([element.first().boundingBox(), scrollView(page).boundingBox()])
  return !!box && !!viewport && box.y < viewport.y + viewport.height && box.y + box.height > viewport.y && box.height > 0
}

/** Scrolls the transcript like a reader's wheel (negative is up), then lets a frame pass. */
export async function wheel(page: Page, deltaY: number) {
  const box = await scrollView(page).boundingBox()
  if (!box) return
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.wheel(0, deltaY)
  await page.waitForTimeout(60)
}

/** Scrolls up a step at a time until `condition` holds (scrollUp(until:)). */
export async function scrollUntil(page: Page, condition: () => Promise<boolean>, step = -400, attempts = 60) {
  for (let attempt = 0; attempt < attempts; attempt++) {
    if (await condition()) return true
    await wheel(page, step)
  }
  return condition()
}

/** The scroll view's scroll position and extent. */
export async function scrollMetrics(page: Page) {
  return scrollView(page).evaluate(element => ({ top: element.scrollTop, height: element.clientHeight, extent: element.scrollHeight }))
}

/**
 * assertTranscriptEndsWithoutOverscroll: scrolled to the bottom, the last row is in view and,
 * for a turn that fits, its question stays near the top; a taller turn ends at its last row.
 */
export async function expectTranscriptEndsWithoutOverscroll(page: Page, question: Locator, lastRow: Locator, turnFitsViewport: boolean) {
  for (let step = 0; step < 5; step++) await wheel(page, 600)
  await page.waitForTimeout(300)
  const viewport = (await scrollView(page).boundingBox())!
  const row = await lastRow.boundingBox()
  expect(row, 'The bottom of the transcript should show its last row.').toBeTruthy()
  expect(row!.y >= viewport.y - 2 && row!.y + row!.height <= viewport.y + viewport.height + 2,
    `The last row is in view; row=${JSON.stringify(row)}, viewport=${JSON.stringify(viewport)}`).toBe(true)
  if (turnFitsViewport) {
    const top = (await question.boundingBox())?.y ?? -1
    expect(top >= viewport.y - 2 && top <= viewport.y + 120, 'A newest turn that fits keeps its question pinned near the top.').toBe(true)
  } else {
    // What sits below the last row, so a failure says which element opened the space.
    const below = await scrollView(page).evaluate((pane, rowBottom) => {
      const items = [...pane.querySelectorAll<HTMLElement>('[data-testid]')]
        .map(element => ({ id: element.dataset.testid, box: element.getBoundingClientRect() }))
        .filter(item => item.box.bottom > rowBottom + 1 && item.box.height > 0 && item.id !== 'conversation-scroll-view')
        .map(item => `${item.id}@${Math.round(item.box.top)}-${Math.round(item.box.bottom)}`)
      return { items, top: pane.scrollTop, height: pane.clientHeight, extent: pane.scrollHeight }
    }, row!.y + row!.height)
    expect(viewport.y + viewport.height - (row!.y + row!.height),
      `A taller turn ends at its last row instead of opening blank space; row=${JSON.stringify(row)}, viewport=${JSON.stringify(viewport)}, below=${JSON.stringify(below)}`).toBeLessThanOrEqual(100)
  }
}

/** Scrolls until every page is loaded (revealWholeTranscript). */
export async function revealWholeTranscript(page: Page, timeout = 90_000) {
  const deadline = Date.now() + timeout
  while (Date.now() < deadline) {
    const value = await scrollValue(page)
    const match = value.match(/(\d+) of (\d+)/)
    if (match && match[1] === match[2]) return
    await wheel(page, -40_000)
  }
  throw Error(`The whole transcript should load; it shows ${await scrollValue(page)}`)
}

/**
 * Clicks Stop as a separate gesture from the Send before it. The composer ignores a Stop that
 * lands within the double-click interval of Send (ComposerStopProtection: the same click landing
 * twice), so a Stop clicked faster than a person can is held back until that interval has passed.
 */
export async function clickStop(stop: Locator) {
  await stop.page().waitForTimeout(600)
  await stop.click()
}

/**
 * The agent's question form is a transcript row, as native renders ConversationUserInputForm
 * inline: inside the conversation's scroll view, below the message that asked for it (when
 * named), and scrolled with the rest of the content.
 */
export async function expectInlineQuestionForm(page: Page, below?: string) {
  const form = scrollView(page).getByTestId('conversation-user-input-request')
  await expect(form, 'The question form should be a row of the transcript.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-user-input-request'), 'There is one question form, in the transcript.').toHaveCount(1)
  if (!below) return
  const message = scrollView(page).getByRole('group', { name: below, exact: true }).last()
  await expect.poll(async () => {
    const [formBox, messageBox] = await Promise.all([form.boundingBox(), message.boundingBox()])
    return !!formBox && !!messageBox && formBox.y >= messageBox.y + messageBox.height - 1
  }, { timeout: 5_000, message: `The question form should follow "${below}" in the transcript.` }).toBe(true)
}

/**
 * rowEdges: the transcript rows' top and bottom, all read in one frame, as the transcript can scroll
 * between Playwright calls. A streamed row can be replaced by its settled one between finding and
 * measuring it; only then are they measured again.
 */
export async function rowEdges(page: Page, rows: Locator[], state: string) {
  let edges: { top: number; bottom: number }[] | undefined
  await expect.poll(async () => {
    const handles = await Promise.all(rows.map(row => row.elementHandle()))
    edges = await page.evaluate(found => found.every(row => row?.isConnected && row.getClientRects().length)
      ? found.map(row => { const { top, bottom } = row!.getBoundingClientRect(); return { top, bottom } }) : undefined, handles)
    return edges !== undefined
  }, { timeout: 10_000, message: `The transcript's rows stay attached to be measured ${state}.` }).toBe(true)
  return edges!
}

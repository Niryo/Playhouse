import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'
import { scrollView, transcriptRow } from './transcript'

/**
 * The native helpers the live-turn transcript cases share (PlayhouseUITestSupport01/02/03):
 * transcript messages by their text, what is in or out of the scroll view's frame, the daemon's
 * runtime revision and turns, the provider fixtures' recorded history and the long stored
 * history the paging cases seed into the conversation store.
 */

/** transcriptMessage: a message exposed as a group labelled with its exact text. */
export const transcriptMessage = (page: Page, text: string) => page.getByRole('group', { name: text, exact: true }).first()

/**
 * A transcript text shown in any message (a reply, a folded progress message, a prompt or an
 * automatic message): as the native visibleTexts, a group whose label contains it.
 */
export const visibleText = (page: Page, text: string) =>
  page.locator(`[role="group"][aria-label*=${JSON.stringify(text)}]`).first()

/** A reply whose text contains `text` (identifier BEGINSWITH assistant-message- AND label CONTAINS). */
export const replyContaining = (page: Page, text: string) =>
  page.locator('[data-testid^="assistant-message-"]').filter({ hasText: text }).first()

/** transcriptContains: any message, label or text in the transcript shows this text. */
export async function transcriptContains(page: Page, text: string): Promise<boolean> {
  const byLabel = await page.locator(`[aria-label*=${JSON.stringify(text)}]`).count()
  return byLabel > 0 || await scrollView(page).getByText(text).count() > 0
}

/** The element's frame while it is rendered (renderedFrame). */
export async function renderedFrame(element: Locator) {
  if (!(await element.count())) return null
  return element.first().boundingBox()
}

/** isInView: rendered and inside the scroll view's frame (2 points of slack). */
export async function isInView(page: Page, element: Locator): Promise<boolean> {
  const [frame, viewport] = await Promise.all([renderedFrame(element), scrollView(page).boundingBox()])
  if (!frame || !viewport) return false
  return frame.y >= viewport.y - 2 && frame.y + frame.height <= viewport.y + viewport.height + 2
}

/** isOutOfView: not rendered, or not intersecting the scroll view's frame. */
export async function isOutOfView(page: Page, element: Locator): Promise<boolean> {
  const [frame, viewport] = await Promise.all([renderedFrame(element), scrollView(page).boundingBox()])
  if (!frame || !viewport) return true
  return !(frame.y < viewport.y + viewport.height && frame.y + frame.height > viewport.y)
}

/** waitForStableFrame: the element's frame is the same across consecutive reads. */
export async function waitForStableFrame(element: Locator, timeout = 5_000): Promise<boolean> {
  const deadline = Date.now() + timeout
  let previous = ''
  while (Date.now() < deadline) {
    const frame = JSON.stringify(await renderedFrame(element))
    if (frame !== 'null' && frame === previous) return true
    previous = frame
    await new Promise(resolve => setTimeout(resolve, 100))
  }
  return false
}

/** The task's conversation revision in the daemon's runtime snapshot. */
export function conversationRevision(playhouse: Playhouse, taskID: string): number {
  return playhouse.cli('conversation', 'runtime').conversationRevisions?.[taskID] ?? 0
}

/** noTurnIsRunning: the daemon runs no provider thread and the composer shows no Stop button. */
export async function noTurnIsRunning(playhouse: Playhouse, page: Page): Promise<boolean> {
  const runtime = playhouse.cli('conversation', 'runtime')
  return (runtime.activeThreadIDs ?? []).length === 0 && await page.getByTestId('pause-response-button').count() === 0
}

/** A provider fixture's recorded history (`<executable>.history`). */
export function fixtureHistory(executable: string): Record<string, any> {
  const path = executable + '.history'
  if (!existsSync(path)) return {}
  try { return JSON.parse(readFileSync(path, 'utf8')) } catch { return {} }
}

/** fixtureTurnCount: turns whose prompt contains `text`, not counting page classifier calls. */
export function fixtureTurnCount(executable: string, text: string): number {
  return (fixtureHistory(executable).turns ?? []).filter((turn: any) => {
    const prompt = String(turn.userText ?? turn.userMessage ?? '')
    return prompt.includes(text) && !prompt.startsWith('Classify the latest user message')
  }).length
}

/** The window's reads of the newest page (messageLimit 80), which the test's unlimited reads don't match. */
export function windowPageReads(playhouse: Playhouse, taskID: string): number {
  const key = taskID.toUpperCase()
  return playhouse.diagnostics().filter(event =>
    event.event === 'conversation.history.read' && event.taskID === key && event.messageLimit === '80').length
}

/** latestMessageRow: the transcript row of the newest history message. */
export function latestMessageRow(playhouse: Playhouse, page: Page, taskID: string): Locator {
  const messages = playhouse.cli('conversation', 'history', taskID).messages
  expect(messages.length, 'The conversation has a newest message.').toBeGreaterThan(0)
  const last = messages[messages.length - 1]
  if (last.role === 'user' && String(last.text ?? '').includes('Playhouse internal outcome nudge:')) return page.getByTestId(`playhouse-message-${last.id}`)
  return transcriptRow(page, last)
}

/** The number of loaded messages and the total, from the scroll view's value. */
export function counts(value: string): number[] {
  return (value.match(/\d+/g) ?? []).map(Number)
}

/**
 * seedLongHistory (tallLatestAnswer): replaces the task's stored turns with sixty user/answer
 * turns in the newest conversation segment, as earlier sessions would have stored them. With
 * `tallLatestAnswer`, the newest answer is taller than the viewport and answers 21–58 carry
 * five paragraphs each, keeping ten viewport heights shorter than the newest page.
 */
export function seedLongHistory(playhouse: Playhouse, taskID: string, options: { tallLatestAnswer?: boolean } = {}) {
  const turns: { id: string; messages: { id: string; role: string; text: string }[] }[] = []
  for (let index = 1; index <= 60; index++) {
    const number = String(index).padStart(2, '0')
    let answer = `Long history assistant ${number}.`
    if (index === 60 && options.tallLatestAnswer) {
      answer = [answer, ...Array.from({ length: 30 }, (_, n) => `Long history closing paragraph ${String(n + 1).padStart(2, '0')}.`)].join('\n\n')
    } else if (options.tallLatestAnswer && index >= 21 && index <= 58) {
      answer = [answer, ...Array.from({ length: 5 }, (_, n) => `Earlier answer paragraph ${n + 1}.`)].join('\n\n')
    }
    turns.push({ id: `turn_long_history_${index}`, messages: [
      { id: `item_long_history_user_${index}`, role: 'user', text: `Long history user ${number}.` },
      { id: `item_long_history_assistant_${index}`, role: 'assistant', text: answer }
    ] })
  }
  const result = spawnSync('python3', ['-I', '-c', `
import json, sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
key, turns = sys.argv[2], json.loads(sys.argv[3])
row = db.execute("SELECT payload FROM conversation_state WHERE task_id = ?", (key,)).fetchone()
if row is None: raise SystemExit("The task has no conversation state to seed.")
segment = json.loads(row[0])["segments"][-1]
for table in ("conversation_turns", "conversation_messages", "conversation_activities"):
    db.execute(f"DELETE FROM {table} WHERE task_id = ?", (key,))
for offset, turn in enumerate(turns):
    db.execute("INSERT INTO conversation_turns (task_id, id, segment_id, seq) VALUES (?, ?, ?, ?)", (key, turn["id"], segment["id"], offset + 1))
    for position, message in enumerate(turn["messages"]):
        payload = {"id": message["id"], "role": message["role"], "text": message["text"], "turnID": turn["id"],
                   "imageDataURLs": [], "provider": segment["provider"]}
        if message["role"] != "user": payload["phase"] = "final_answer"
        db.execute("INSERT INTO conversation_messages (task_id, turn_id, id, position, payload) VALUES (?, ?, ?, ?, ?)",
                   (key, turn["id"], message["id"], position, json.dumps(payload)))
db.commit()
`, join(playhouse.dataDirectory, 'Conversations-v1.sqlite'), taskID.toUpperCase(), JSON.stringify(turns)], { encoding: 'utf8' })
  if (result.status !== 0) throw Error(`seedLongHistory: ${result.stderr}${result.stdout}`)
}

/** waitUntil: polls `condition` until it holds or `timeout` passes, returning whether it held. */
export async function until(condition: () => boolean | Promise<boolean>, timeout: number, interval = 100): Promise<boolean> {
  const deadline = Date.now() + timeout
  for (;;) {
    if (await condition()) return true
    if (Date.now() >= deadline) return false
    await new Promise(resolve => setTimeout(resolve, interval))
  }
}

/**
 * scrollTranscript(by:until:limit:settle:): wheels by `deltaY` (negative is up, as Playwright's
 * wheel; the native XCUITest delta has the opposite sign) until `condition` holds, waiting up to
 * `settle` milliseconds after each step for revealed rows to land.
 */
export async function scrollTranscript(page: Page, deltaY: number, condition: () => Promise<boolean>, limit = 40, settle = 0) {
  for (let step = 0; step < limit; step++) {
    if (await condition()) return
    const box = await scrollView(page).boundingBox()
    if (!box) return
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
    await page.mouse.wheel(0, deltaY)
    await page.waitForTimeout(60)
    if (settle > 0) await until(condition, settle)
  }
}

/** A CLI call's exit status and whole JSON response (runCLI with an expected status), for a failure's absent result. */
export function rawCLI(playhouse: Playhouse, ...args: string[]): { status: number | null; response: Record<string, any> } {
  const result = spawnSync(join(playhouse.bin, 'playhouse-cli'), args, { env: playhouse.env, encoding: 'utf8', timeout: 60_000 })
  let response: Record<string, any> = {}
  try { response = JSON.parse(result.stdout.trim().split('\n').pop() ?? '') } catch {}
  return { status: result.status, response }
}

/** XCTAssertFalse(waitUntil(exists)): the element stays absent for the whole period, not just at its end. */
export async function expectStaysAbsent(element: Locator, ms: number, message: string) {
  expect(await until(async () => await element.count() > 0, ms), message).toBe(false)
}

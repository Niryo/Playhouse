import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'
import { conversationRows, scrollMetrics, scrollValue, scrollView, wheel } from './transcript'

/**
 * More of the native transcript helpers (PlayhouseUITestSupport02/03) for the Electron
 * transcript cases: the provider runtime and fixture turn reads, the long seeded history
 * (seedLongHistory), and the scrolls a reader makes to find a row a virtualized transcript
 * renders only near the viewport (scrollTranscriptUntilExists, revealInConversation).
 */

/** noTurnIsRunning, from the daemon alone (transcript-live's also reads the composer's Stop button). */
export function noTurnIsRunning(playhouse: Playhouse): boolean {
  try {
    return (playhouse.cli('conversation', 'runtime').activeThreadIDs ?? []).length === 0
  } catch {
    return false
  }
}

/** fixtureTurnCount: the turns a provider fixture recorded whose prompt contains `text`. */
export function fixtureTurnCount(executable: string, text: string): number {
  const history = executable + '.history'
  if (!existsSync(history)) return 0
  try {
    const turns: any[] = JSON.parse(readFileSync(history, 'utf8')).turns ?? []
    return turns.filter(turn => {
      const prompt = String(turn.userText ?? turn.userMessage ?? '')
      return prompt.includes(text) && !prompt.startsWith('Classify the latest user message')
    }).length
  } catch {
    return 0
  }
}

/** The conversation's history events of one kind from the daemon's diagnostics (its task key is upper case). */
export function conversationEvents(playhouse: Playhouse, taskID: string, event: string): Record<string, any>[] {
  const key = taskID.toUpperCase()
  return playhouse.diagnostics().filter(entry => entry.event === event && entry.taskID === key)
}

export const sqlQuote = (text: string) => `'${text.replaceAll("'", "''")}'`

/**
 * Runs statements against the conversation store with the SQL on standard input, so a script
 * larger than the argument limit (the seeded 900 KB outputs) still goes through.
 */
export function conversationScript(playhouse: Playhouse, sql: string) {
  const result = spawnSync('python3', ['-I', '-c', `
import sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
db.executescript(sys.stdin.read())
db.commit()
`, join(playhouse.dataDirectory, 'Conversations-v1.sqlite')], { encoding: 'utf8', input: sql, maxBuffer: 64 * 1024 * 1024 })
  if (result.status !== 0) throw Error(`sqlite: ${result.stderr}`)
}

/** The task's stored conversation state (conversation_state), or undefined before anything is recorded. */
export function conversationState(playhouse: Playhouse, taskID: string): any {
  const rows = conversationRows(playhouse, `SELECT payload FROM conversation_state WHERE task_id = ${sqlQuote(taskID.toUpperCase())}`)
  return rows[0]?.[0] ? JSON.parse(rows[0][0]) : undefined
}

export function writeConversationState(playhouse: Playhouse, taskID: string, state: unknown) {
  conversationScript(playhouse, `INSERT INTO conversation_state (task_id, payload) VALUES (${sqlQuote(taskID.toUpperCase())}, ${sqlQuote(JSON.stringify(state))})
    ON CONFLICT(task_id) DO UPDATE SET payload = excluded.payload;`)
}

export type LongHistoryOptions = {
  sentPrompt?: boolean; midHistoryCommand?: boolean; tallLatestAnswer?: boolean; switchAfterTurn?: number; latestCommentary?: boolean
}

/**
 * seedLongHistory: replaces the task's stored turns with 60 settled question-and-answer turns in
 * its newest provider segment, as earlier sessions would have recorded them (the CLI suite's
 * seed_long_history writes the same rows). With `switchAfterTurn`, the turns up to it belong to
 * the previous segment, with an undone switch to the newest provider and back stored between
 * them; `latestCommentary` gives the newest turn a commentary message before its answer;
 * `midHistoryCommand` adds the inline command of turn 21 and the three long scripts of turn 20.
 * Stop Playhouse (the app and its daemon) before calling it.
 */
export function seedLongHistory(playhouse: Playhouse, taskID: string, options: LongHistoryOptions = {}) {
  const key = taskID.toUpperCase()
  const state = conversationState(playhouse, key)
  expect(state, 'The task has a stored conversation state to seed.').toBeTruthy()
  const segments: any[] = [...state.segments]
  const segment = segments[segments.length - 1]
  let earlierSegment = segment
  if (options.switchAfterTurn !== undefined) {
    earlierSegment = segments[segments.length - 2]
    expect(earlierSegment, 'A switch needs the earlier provider segment.').toBeTruthy()
    const undone = ([[segment, 'segment_undone_switch'], [earlierSegment, 'segment_undone_switch_back']] as const)
      .map(([source, id]) => ({ ...source, id, codexTurnIDs: [], codexTurnModelIDs: {} }))
    segments.splice(segments.length - 1, 0, ...undone)
    writeConversationState(playhouse, key, { ...state, segments })
  }
  type Turn = { id: string; messages: { id: string; role: 'user' | 'assistant' | 'commentary'; text: string }[]; activities: Record<string, unknown>[] }
  const turns: Turn[] = []
  if (options.sentPrompt) turns.push({ id: 'turn_sent_prompt', messages: [{ id: 'item_sent_prompt', role: 'user', text: 'Create a long history.' }], activities: [] })
  const two = (value: number) => String(value).padStart(2, '0')
  for (let index = 1; index <= 60; index++) {
    const number = two(index)
    let answer = `Long history assistant ${number}.`
    if (index === 60 && options.tallLatestAnswer) {
      answer = [answer, ...Array.from({ length: 30 }, (_, n) => `Long history closing paragraph ${two(n + 1)}.`)].join('\n\n')
    } else if (options.tallLatestAnswer && index >= 21 && index <= 58) {
      answer = [answer, ...Array.from({ length: 5 }, (_, n) => `Earlier answer paragraph ${n + 1}.`)].join('\n\n')
    }
    const activities: Record<string, unknown>[] = []
    if (index === 21 && options.midHistoryCommand) {
      activities.push({
        id: 'item_long_history_command_21', tool: 'Bash', title: 'Running ls fixture-history',
        input: 'ls fixture-history', detail: 'ls fixture-history', summary: 'in /tmp/playhouse-fixture', status: 'completed',
        durationMs: 5, isContextCompaction: false, afterMessageID: 'item_long_history_user_21',
        output: Array.from({ length: 6 }, (_, n) => `history-file-${n + 1}.txt\n`).join('')
      })
    }
    if (index === 20 && options.midHistoryCommand) {
      for (let script = 1; script <= 3; script++) {
        activities.push({
          id: `item_long_history_script_${script}`, tool: 'Bash', title: `Running script ${script}`,
          input: `script ${script}`, output: 'x'.repeat(900_000),
          detail: '', status: 'completed', isContextCompaction: false, afterMessageID: 'item_long_history_user_20'
        })
      }
    }
    const messages: Turn['messages'] = [{ id: `item_long_history_user_${index}`, role: 'user', text: `Long history user ${number}.` }]
    if (index === 60 && options.latestCommentary) messages.push({ id: 'item_long_history_commentary_60', role: 'commentary', text: 'Long history commentary 60.' })
    messages.push({ id: `item_long_history_assistant_${index}`, role: 'assistant', text: answer })
    turns.push({ id: `turn_long_history_${index}`, messages, activities })
  }
  const statements = ['conversation_turns', 'conversation_messages', 'conversation_activities']
    .map(table => `DELETE FROM ${table} WHERE task_id = ${sqlQuote(key)};`)
  turns.forEach((turn, offset) => {
    const turnSegment = options.switchAfterTurn !== undefined && offset + 1 <= options.switchAfterTurn ? earlierSegment : segment
    statements.push(`INSERT INTO conversation_turns (task_id, id, segment_id, seq) VALUES (${sqlQuote(key)}, ${sqlQuote(turn.id)}, ${sqlQuote(turnSegment.id)}, ${offset + 1});`)
    turn.messages.forEach((message, position) => {
      const payload: Record<string, unknown> = {
        id: message.id, role: message.role === 'commentary' ? 'assistant' : message.role, text: message.text,
        turnID: turn.id, imageDataURLs: [], provider: turnSegment.provider
      }
      if (message.role !== 'user') payload.phase = message.role === 'commentary' ? 'commentary' : 'final_answer'
      statements.push(`INSERT INTO conversation_messages (task_id, turn_id, id, position, payload) VALUES (${sqlQuote(key)}, ${sqlQuote(turn.id)}, ${sqlQuote(message.id)}, ${position}, ${sqlQuote(JSON.stringify(payload))});`)
    })
    turn.activities.forEach((activity, position) => {
      const payload = { ...activity, turnID: turn.id }
      statements.push(`INSERT INTO conversation_activities (task_id, turn_id, id, position, payload) VALUES (${sqlQuote(key)}, ${sqlQuote(turn.id)}, ${sqlQuote(String(activity.id))}, ${position}, ${sqlQuote(JSON.stringify(payload))});`)
    })
  })
  conversationScript(playhouse, statements.join('\n'))
}

/** The element's box, or undefined while it is not rendered (renderedFrame). */
export async function frame(element: Locator) {
  return (await element.count()) ? (await element.first().boundingBox()) ?? undefined : undefined
}

/** The element's top relative to the scroll view's (topInViewport). */
export async function topInViewport(page: Page, element: Locator): Promise<number> {
  const [box, viewport] = await Promise.all([frame(element), scrollView(page).boundingBox()])
  return (box?.y ?? Number.NaN) - (viewport?.y ?? 0)
}

/** Whether the element lies fully inside the scroll view (revealInConversation's goal). */
export async function isFullyVisibleIn(page: Page, element: Locator): Promise<boolean> {
  const [box, viewport] = await Promise.all([frame(element), scrollView(page).boundingBox()])
  return !!box && !!viewport && box.y >= viewport.y - 1 && box.y + box.height <= viewport.y + viewport.height + 1
}

/**
 * revealInConversation / reveal(_:in:): wheels the transcript until `target` lies inside its
 * visible area, in steps of at most 200 points toward it; stops after two steps that leave it
 * where it was. True once it is fully visible (or its top is, for a row taller than the view).
 */
export async function revealInConversation(page: Page, target: Locator): Promise<boolean> {
  let previous: number | undefined
  let still = 0
  for (let attempt = 0; attempt < 40; attempt++) {
    const [box, viewport] = await Promise.all([frame(target), scrollView(page).boundingBox()])
    if (!box || !viewport) return false
    if (box.y >= viewport.y - 1 && box.y + box.height <= viewport.y + viewport.height + 1) return true
    if (box.height > viewport.height && Math.abs(box.y - viewport.y) <= 4) return true
    if (previous !== undefined && Math.abs(previous - box.y) < 1) {
      if (++still >= 2) break
    } else still = 0
    previous = box.y
    // The margin past the edge stays within the room the target leaves, so a target nearly as
    // tall as the view settles inside it instead of overshooting one edge and then the other.
    const margin = Math.min(24, Math.max(0, (viewport.height - box.height) / 2))
    if (box.y < viewport.y) await wheel(page, -Math.min(200, viewport.y - box.y + margin))
    else await wheel(page, Math.min(200, box.y + box.height - (viewport.y + viewport.height) + margin))
    await page.waitForTimeout(100)
  }
  return isFullyVisibleIn(page, target)
}

/**
 * scrollTranscriptUntilExists: a row a virtualized transcript renders only near the viewport,
 * found by scrolling up (loading older pages on the way) and then down, as a reader looking for
 * it would, then brought into view. Turns around once the whole transcript is loaded and the
 * scroller is at its top.
 */
export async function scrollTranscriptUntilExists(page: Page, target: Locator): Promise<boolean> {
  const found = async () => {
    if (!(await target.count())) return false
    await revealInConversation(page, target)
    return (await target.count()) > 0
  }
  if (await found()) return true
  for (const delta of [-300, 300]) {
    for (let step = 0; step < 60; step++) {
      await wheel(page, delta)
      if (await found()) return true
      const counts = (await scrollValue(page)).match(/(\d+) of (\d+)/)
      if (!counts || counts[1] !== counts[2]) continue
      const { top, height, extent } = await scrollMetrics(page)
      if (delta < 0 ? top <= 1 : top + height >= extent - 1) break
    }
  }
  return found()
}

/** Wheels the transcript by `delta` until `condition` holds, at most `limit` steps (scrollTranscript(by:until:)). */
export async function scrollTranscript(page: Page, delta: number, condition: () => Promise<boolean>, limit = 40, settle = 0) {
  for (let step = 0; step < limit; step++) {
    if (await condition()) return true
    await wheel(page, delta)
    if (settle > 0) {
      const deadline = Date.now() + settle
      while (Date.now() < deadline && !(await condition())) await page.waitForTimeout(50)
    }
  }
  return condition()
}

import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { sendChatFromComposer, turnsHolding } from './support/chatTurns'
import { captureDirectory, expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { sendFromComposer } from './support/turns'
import { expectText, revealRawInputRow } from './support/usage'
import {
  activityDetails, disclosure, disclosureValue, expandActivityDetails, frame, labelOf, openToolCallGroup,
  revealAllMessages, reveal, scrollTranscriptUntilExists, textOf
} from './support/transcript-tools'
import { noTurnIsRunning } from './support/transcript-live'

/**
 * What each turn and each model call cost (PlayhouseUITests+Cases32): the turn's counter under its
 * last reply, with the native tooltip naming its parts and the slash, and each item's call line, beside a
 * reply's time, at the bottom of a Worked for row or progress message, and under an inline call.
 * A task's turns and the standalone chat's are sent from their composer, as the native cases type
 * them. A turn's counter opens the window's Token Stats for that turn.
 */

type Marked = { id: string; turnID: string; usage: Record<string, number> }

/** fixtureTurnCount: the fixture's recorded turns whose prompt contains `prompt`. */
const turnCount = (playhouse: Playhouse, executable: string, prompt: string) =>
  playhouse.claudePrompts(executable).filter(text => text.includes(prompt)).length

/** Starts a turn, then waits for the fixture to record it and the daemon to settle. */
async function runTurn(playhouse: Playhouse, page: Page, executable: string, prompt: string, start: () => Promise<unknown> | unknown) {
  const earlier = turnCount(playhouse, executable, prompt)
  await start()
  await expect.poll(async () => turnCount(playhouse, executable, prompt) > earlier && await noTurnIsRunning(playhouse, page),
    { timeout: 30_000, message: `The turn ${prompt} should finish.` }).toBe(true)
}

/** send(): sendFromComposer in the open task, then waits for the turn to finish. */
const send = (playhouse: Playhouse, page: Page, executable: string, prompt: string) =>
  runTurn(playhouse, page, executable, prompt, () => sendFromComposer(page, prompt))

const history = (playhouse: Playhouse, id: string): Record<string, any> => playhouse.cli('conversation', 'history', id)

/** The history's messages that carry their turn's usage. */
const markedReplies = (playhouse: Playhouse, id: string): Marked[] => (history(playhouse, id).messages ?? [])
  .filter((message: any) => message.turnTokenUsage && message.id && message.turnID)
  .map((message: any) => ({ id: message.id, turnID: message.turnID, usage: message.turnTokenUsage }))

/** The counters on screen (app.buttons matching message-token-usage-). */
const counters = (page: Page) => page.locator('button[data-testid^="message-token-usage-"]')

/** Matches TURN_USAGE in scripts/fixtures/claude-code-fixture.py: 1,000 + 200 + 300 + 100. */
const claudeTurnDescription = 'This turn used 1,600 tokens: input 1,100 / 300, output 200. In input, the number before the slash ' +
  'was sent fresh (1,000 new, 100 written to the cache) and the number after the slash was read from the cache'

/** A counter sits directly beneath its reply: below the reply's bubble, within 30 points. */
async function expectUnder(page: Page, counter: Locator, replyID: string) {
  const reply = page.getByTestId(`assistant-message-${replyID}`)
  await reveal(counter)
  await expect(reply, 'The marked reply is on screen.').toBeVisible()
  const replyBox = (await frame(reply))!, counterBox = (await frame(counter))!
  expect(counterBox.y, 'The counter sits under its reply.').toBeGreaterThanOrEqual(replyBox.y + replyBox.height - 2)
  expect(counterBox.y - (replyBox.y + replyBox.height), 'The counter sits right under its reply.').toBeLessThan(30)
}

/** assertCallLineBesideTime: a reply's own call line, on the line with its time, above the reply's bubble. */
async function expectCallLineBesideTime(page: Page, messageID: string, label?: string): Promise<Locator> {
  const line = page.getByTestId(`conversation-item-token-usage-${messageID}`)
  await expect(line, "The reply shows its own call's tokens.").toBeAttached({ timeout: 10_000 })
  await reveal(line)
  if (label) expect(await labelOf(line)).toBe(label)
  const time = page.getByTestId(`message-time-${messageID}`)
  await expect(time, 'The reply shows its time.').toBeVisible()
  // A wrapped line's first row sits on the time's line. The frames are read together, again while
  // the transcript is still settling (a chat that just opened scrolls its newest reply into view).
  const offset = async () => {
    const [timeBox, lineBox] = await Promise.all([frame(time), frame(line)])
    return Math.abs((timeBox!.y + timeBox!.height / 2) - (lineBox!.y + Math.min(lineBox!.height, 14) / 2))
  }
  await expect.poll(offset, { timeout: 5_000, message: 'The call line sits on the time\'s line.' }).toBeLessThan(4)
  const [lineBox, answer] = await Promise.all([frame(line), frame(page.getByTestId(`assistant-message-${messageID}`))])
  expect(lineBox!.y + lineBox!.height, 'The call line sits above the reply.').toBeLessThanOrEqual(answer!.y + 2)
  return line
}

/** attachRegionScreenshot: the union of the elements' frames, padded. */
async function attachRegion(page: Page, locators: Locator[], caseID: string, name: string) {
  const boxes = (await Promise.all(locators.map(frame))).filter((box): box is NonNullable<typeof box> => !!box)
  const left = Math.max(0, Math.min(...boxes.map(box => box.x)) - 8), top = Math.max(0, Math.min(...boxes.map(box => box.y)) - 8)
  const right = Math.max(...boxes.map(box => box.x + box.width)) + 8, bottom = Math.max(...boxes.map(box => box.y + box.height)) + 8
  await page.screenshot({ path: join(captureDirectory(caseID), `${name}.png`), clip: { x: left, y: top, width: right - left, height: bottom - top } })
}

/** The counter's native help (TokenCounterButton): its description, then the offer to open Token Stats. */
async function expectCounterTooltip(counter: Locator, description: string) {
  expect(await counter.getAttribute('aria-label'), 'The counter\'s label names the turn\'s total, its parts and the slash.').toBe(description)
  expect(await counter.getAttribute('title'), 'Hovering the line explains its slash in its tooltip, which ends by offering Token Stats.')
    .toBe(`${description}. Click for Token Stats`)
}

/** Token Stats opened from a turn's counter: that turn's total (1,600) and row alone, and its model calls. */
async function expectTurnTokenStats(page: Page, turnID: string, otherTurnID: string, calls?: string) {
  await expect(page.getByTestId('token-stats'), 'Clicking the counter opens Token Stats.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('token-stats-total')).toHaveText('1,600', { timeout: 10_000 })
  await expect(page.getByTestId(`token-stats-turn-${turnID}`), 'Token Stats lists the clicked turn.').toBeAttached({ timeout: 5_000 })
  await expect(page.getByTestId(`token-stats-turn-${otherTurnID}`), 'Token Stats lists no other turn of the conversation.').toHaveCount(0)
  await expect(page.locator('[data-testid^="token-stats-turn-"]'), 'Token Stats lists only the clicked turn.').toHaveCount(1)
  // Its model calls are only its own requests in the session it ran in, not the later turn's.
  if (calls) await expect(page.getByTestId('token-stats-total-calls'), 'The turn counts only its own requests.').toHaveText(calls, { timeout: 10_000 })
}

/** Done closes Token Stats. */
async function closeTokenStats(page: Page) {
  await page.getByTestId('close-token-stats-button').click()
  await expect(page.getByTestId('token-stats'), 'Done closes Token Stats.').toHaveCount(0, { timeout: 5_000 })
}

/** callTokensTurn: the items of one call-tokens turn, read from the conversation's history. */
function callTokensTurn(playhouse: Playhouse, conversationID: string, prompt: string, index: number) {
  const read = history(playhouse, conversationID)
  const messages: any[] = read.messages ?? []
  const activities: any[] = read.timelineActivities ?? []
  const turnIDs: string[] = []
  for (const message of messages) {
    if (message.role === 'user' && message.text === prompt && message.turnID && !turnIDs.includes(message.turnID)) turnIDs.push(message.turnID)
  }
  const turnID = turnIDs[index]
  expect(turnID, 'The conversation has the turn.').toBeTruthy()
  const message = (phase: string) => {
    const found = messages.find(entry => entry.turnID === turnID && entry.phase === phase)?.id
    expect(found, `The turn has its ${phase}.`).toBeTruthy()
    return found as string
  }
  const activity = (prefix: string) => {
    const found = activities.find(entry => entry.turnID === turnID && String(entry.id ?? '').startsWith(prefix))?.id
    expect(found, `The turn has its ${prefix} call.`).toBeTruthy()
    return found as string
  }
  return {
    answer: message('final_answer'), commentary: message('commentary'), read: activity('toolu_call_tokens_read_'),
    glob: activity('toolu_call_tokens_glob_'), report: activity('toolu_call_tokens_report_')
  }
}

/** The fixture logs each turn's requests in its session file here (which a turn's Token Stats read). */
function useClaudeConfig(playhouse: Playhouse) {
  const config = join(playhouse.dataDirectory, 'claude-config')
  playhouse.env.CLAUDE_CONFIG_DIR = config
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR = config
}

const TASK_TURN = 'test_task_reply_shows_turn_token_usage'
// case-contract: test_task_reply_shows_turn_token_usage | An ordinary task's conversation shows what each turn cost under the turn's last reply, as the standalone chat does. Before any turn the task's history marks no message; after two Claude fixture turns (Tell me a story.) the history marks only each turn's last assistant reply, with that turn's recorded usage exactly as its Token Stats row (1,000 input, 200 output, 300 cache read, 100 cache write), leaving the prompts and the turns' earlier replies unmarked. `task token-usage --turn` for each task turn lists only that turn's row (1,600 tokens) with the model calls only its own requests made in the task's one session (3 model calls, all main agent), and an unknown turn is not_found. In the open task, each turn sent from the composer shows a token line (1.6K tokens (input 1.1K / 300, output 200)) directly beneath its last reply, below the reply's own call line on the line with its time, whose tooltip names the turn's total and its parts and explains that the number after the slash is the cached input, while the prompts show none, and each turn keeps its own counter after the next turn; clicking the first turn's counter opens the window's Token Stats modal for that turn alone, with its total (1,600, not the task's 3,200), only its own turn row and its 3 model calls, which Done closes, leaving the task open, and the second turn's counter opens its own row. The history marking and the counter are Playhouse-owned and read the turn rows that the shared recording path writes for both Claude and Codex, so one representative provider (Claude) covers the case.
test('test_task_reply_shows_turn_token_usage', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-task-turn-token-usage')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  useClaudeConfig(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Task turn tokens'
  playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'), '--provider', 'claude')
  const taskID = playhouse.taskID(title)
  playhouse.cli('task', 'draft', taskID, '--text', '')
  await openTask(page, title)
  expect(markedReplies(playhouse, taskID), 'Before any turn the history marks no message.').toEqual([])
  await expect(counters(page), 'A task with no turn has no reply to show tokens under.').toHaveCount(0)

  // "Tell me a story." reports its outcome, so each send is exactly one Claude turn.
  const prompt = 'Tell me a story.'
  const counterText = '1.6K tokens (input 1.1K / 300, output 200)'
  async function expectCounter(counter: Locator, replyID: string) {
    // The reply's own call line sits on its time's line above it; the story's answer carries its two calls.
    await expectCallLineBesideTime(page, replyID, '1.3K tokens in 2 calls (input 300 / 900, output 60)')
    await expectUnder(page, counter, replyID)
  }

  await send(playhouse, page, executable, prompt)
  const first = markedReplies(playhouse, taskID)[0]
  expect(first, "History marks the turn's last reply.").toBeTruthy()
  expect(first.usage).toEqual({ inputTokens: 1_000, outputTokens: 200, cacheReadTokens: 300, cacheCreationTokens: 100 })
  const unmarked = (history(playhouse, taskID).messages ?? []).filter((message: any) => message.id !== first.id && message.turnTokenUsage)
  expect(unmarked, "The prompt and the turn's earlier replies carry no usage.").toEqual([])
  const firstCounter = page.getByTestId(`message-token-usage-${first.id}`)
  await expect(firstCounter, "The task's reply shows its turn's tokens beneath it.").toBeAttached({ timeout: 15_000 })
  await expectCounterTooltip(firstCounter, claudeTurnDescription)
  await expect(firstCounter, "The counter reads the turn's total and its parts.").toHaveText(counterText)
  await expect(counters(page), "Only the turn's last reply shows tokens; the prompt shows none.").toHaveCount(1)
  await expectCounter(firstCounter, first.id)
  await firstCounter.hover()
  await attachScreenshot(page, TASK_TURN, 'the-turn-line-under-its-reply-with-its-tooltip')

  await send(playhouse, page, executable, prompt)
  const marked = markedReplies(playhouse, taskID)
  expect(marked, 'Each turn marks its own last reply.').toHaveLength(2)
  expect(marked[0].id, "The first turn's reply keeps its mark.").toBe(first.id)
  expect(marked[0].turnID).not.toBe(marked[1].turnID)
  const secondCounter = page.getByTestId(`message-token-usage-${marked[1].id}`)
  await expect(secondCounter, "The second reply shows its own turn's tokens.").toBeAttached({ timeout: 15_000 })
  await expect(secondCounter).toHaveText(counterText)
  await expect.poll(() => counters(page).count(), { timeout: 10_000, message: 'Each reply keeps its own counter.' }).toBe(2)
  await expectCounter(secondCounter, marked[1].id)
  await attachScreenshot(page, TASK_TURN, 'a-tasks-replies-show-their-turns-tokens')
  await attachRegion(page, [page.getByTestId(`message-time-${marked[1].id}`), page.getByTestId(`assistant-message-${marked[1].id}`), secondCounter],
    TASK_TURN, 'the-task-replys-call-line-beside-its-time-and-its-turns-counter-beneath-it')

  // On the CLI each turn lists only its own row; an unknown turn is not_found.
  for (const turn of marked) {
    const usage = JSON.stringify(playhouse.cli('task', 'token-usage', taskID, '--turn', turn.turnID))
    expect(usage).toContain(turn.turnID)
    expect(usage, 'A turn lists only its own row.').not.toContain(marked.find(other => other.turnID !== turn.turnID)!.turnID)
  }
  expect(playhouse.cliFailure('task', 'token-usage', taskID, '--turn', 'unknown-turn').code).toBe('not_found')

  // The first turn's counter opens Token Stats for that turn alone, not the whole task (3,200).
  await reveal(firstCounter)
  await firstCounter.click()
  await expectTurnTokenStats(page, first.turnID, marked[1].turnID, '3 model calls · 3 main, 0 across 0 subagents')
  await attachScreenshot(page, TASK_TURN, 'the-task-replys-counter-opens-token-stats-for-that-turn-alone')
  await closeTokenStats(page)
  await expect(page.getByTestId('task-view-title'), 'The task stays open after Token Stats closes.').toHaveText(title)

  await reveal(secondCounter)
  await secondCounter.click()
  await expectTurnTokenStats(page, marked[1].turnID, first.turnID)
  await closeTokenStats(page)
})

const CLAUDE_CALLS = 'test_claude_items_show_call_token_usage'
// case-contract: test_claude_items_show_call_token_usage | Each message and tool call a Claude model call produced shows what that call cost: its new input, cached input, cache writes and output. After a Claude task turn (Show call tokens.) that writes commentary and reads README.md with a shell command in one call, runs Glob in a second, runs Playhouse's own outcome report in a third and answers in a fourth, the history marks each call once, on the last item it produced that the conversation shows: the shell call carries the first call's final usage (12 input, 1,000 cached, 0 cache write, 30 output), which arrives once the call's stream ends and replaces the 2 output tokens its content blocks streamed with, the Glob call the second's (20, 1,100, 50, 15), the report call, a timeline row with its command and place like any other tool call, the third's (9, 1,300, 0, 4) and the final answer, stored under its own final ID, the fourth's (5, 1,200, 0, 8), each as one call, while the commentary and the prompt carry none, a second read returns the same marks, and a second such turn marks its own items the same way. An earlier story turn (Tell me a story.), whose answer joins the text of its two calls, marks only that answer, with both calls summed (2 calls: 220 input, 900 cached, 80 cache write, 60 output). A paged read (--limit) that splits these turns gives every item it holds the same marks as the full read. A standalone chat turn with the same prompt, whose report is its chat page close-turn, marks its shell call, Glob call, report call and answer the same way, through the same history read. Each line reads its calls' total, then the input sent fresh (cache writes included), a slash and the cached input, then the output, so its parts add up to the total. In the open task an answer shows its own calls' line on the line with its time, above the answer: the story answer's 1.3K tokens in 2 calls (input 300 / 900, output 60) and the call-tokens answer's 1.2K tokens (input 5 / 1.2K, output 8), and an answer that ends its turn also shows the whole turn's token counter directly beneath it; in the turn's Worked for the commentary shows no line, and the shell call's, the Glob call's and the report call's rows, which are collapsed, show none until expanded, when each shows its call's line at its bottom, beside its duration (1K tokens (input 12 / 1K, output 30); 1.2K tokens (input 70 / 1.1K, output 15); 1.3K tokens (input 9 / 1.3K, output 4)), hidden again once collapsed, and hovering the Glob call's line shows a tooltip with its exact counts that explains the number after the slash is the cached input. After the second turn the first turn's calls, loaded on an earlier page as the reader scrolls up, render inline with the same marks: the Glob call, which does not collapse, shows its line at its bottom, while the shell call, which collapses, shows none until expanded, and the outcome report renders inline as a shell call showing its task outcome command and, once shown, its own call's line (1.3K tokens (input 9 / 1.3K, output 4)). The standalone chat shows its answer's call line beside its time, wrapped in its narrow column rather than cut off, and its turn's counter beneath the answer the same way. Claude reports each call's usage on the events of its content blocks with the call's message ID, a Claude-specific path, so Codex has its own case.
test('test_claude_items_show_call_token_usage', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-call-tokens')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const title = 'Call tokens'
  playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'), '--provider', 'claude')
  const taskID = playhouse.taskID(title)
  playhouse.cli('task', 'draft', taskID, '--text', '')
  await openTask(page, title)
  const prompt = 'Show call tokens.'

  // The story's answer joins the text of its two calls, so its line names both.
  await send(playhouse, page, executable, 'Tell me a story.')
  const storyAnswer = [...(history(playhouse, taskID).messages ?? [])].reverse()
    .find((message: any) => message.role === 'assistant' && message.callTokenUsage)?.id as string
  expect(storyAnswer, "History marks the story's answer with its calls.").toBeTruthy()
  const storyCounter = el(`message-token-usage-${storyAnswer}`)
  await expect(storyCounter, "The story's answer shows its turn's tokens.").toBeAttached({ timeout: 15_000 })
  const storyLine = await expectCallLineBesideTime(page, storyAnswer, '1.3K tokens in 2 calls (input 300 / 900, output 60)')
  expect(await storyLine.getAttribute('title'), "The story line's tooltip names both calls.").toContain('The 2 model calls that produced this used 1,260 tokens')
  await attachRegion(page, [storyLine, el(`assistant-message-${storyAnswer}`), storyCounter], CLAUDE_CALLS, 'an-answer-two-calls-wrote-names-both-beside-its-time')

  await send(playhouse, page, executable, prompt)
  const turn = callTokensTurn(playhouse, taskID, prompt, 0)
  // The answer ends its turn: its own call sits on its time's line, the turn's counter under it.
  const turnCounter = el(`message-token-usage-${turn.answer}`)
  await expect(turnCounter, "The answer shows its turn's tokens.").toBeAttached({ timeout: 15_000 })
  expect(await labelOf(turnCounter), "The turn's counter names only the turn.").not.toContain('own call')
  const answerLine = await expectCallLineBesideTime(page, turn.answer, '1.2K tokens (input 5 / 1.2K, output 8)')
  await expectUnder(page, turnCounter, turn.answer)
  await attachRegion(page, [answerLine, el(`assistant-message-${turn.answer}`), turnCounter], CLAUDE_CALLS, 'the-answers-call-tokens-beside-its-time-and-the-turns-beneath-it')

  // The finished turn folds its commentary and calls into Worked for, where each row is collapsed.
  await expect(disclosure(page)).toBeAttached({ timeout: 10_000 })
  expect(await expandActivityDetails(page), 'Worked for expands.').toBe(true)
  await expect(activityDetails(page), 'Worked for expands.').toBeAttached({ timeout: 5_000 })
  await openToolCallGroup(page, `codex-activity-tool-group-${turn.read}`)
  await expect(el(`conversation-item-token-usage-${turn.commentary}`), "The commentary's call is shown on its Read call.").toHaveCount(0)
  // The shell call's output is its call's final 30, not the 2 its blocks streamed with, and
  // Playhouse's own outcome report is a row like any other, with its own call's tokens.
  for (const [call, label] of [
    [turn.read, '1K tokens (input 12 / 1K, output 30)'], [turn.glob, '1.2K tokens (input 70 / 1.1K, output 15)'],
    [turn.report, '1.3K tokens (input 9 / 1.3K, output 4)']
  ] as const) {
    const line = el(`conversation-item-token-usage-${call}`)
    const row = el(`codex-activity-row-${call}`)
    await expect(row, 'Worked for lists the call.').toBeAttached({ timeout: 5_000 })
    await expect(line, 'A collapsed row shows no tokens.').toHaveCount(0)
    await reveal(row)
    await el(`codex-activity-toggle-${call}`).click()
    await expect(line, "An expanded row shows its call's tokens.").toBeAttached({ timeout: 5_000 })
    expect(await labelOf(line)).toBe(label)
    await reveal(row)
    const rowBox = (await frame(row))!, lineBox = (await frame(line))!, durationBox = (await frame(el(`codex-activity-duration-${call}`)))!
    expect(rowBox.y + rowBox.height - (lineBox.y + lineBox.height), 'The line sits at the bottom of the expanded row.').toBeLessThan(16)
    expect(Math.abs(durationBox.y + durationBox.height / 2 - (lineBox.y + lineBox.height / 2)), "The line sits beside the row's duration.").toBeLessThan(4)
    if (call === turn.glob) {
      // Hovering the line explains its slash; the Glob call wrote 50 tokens to the cache.
      const help = (await line.getAttribute('title')) ?? ''
      expect(help, 'Hovering the line shows its tooltip with its exact counts.').toContain('produced this used 1,185')
      expect(help, 'The tooltip explains the slash.').toContain('the slash was read from the cache')
      expect(help).toContain('(20 new, 50 written to the cache)')
      await line.hover()
      await attachRegion(page, [row, line], CLAUDE_CALLS, 'an-expanded-worked-for-row-with-its-call-tokens-at-the-bottom')
    }
    if (call === turn.report) await attachRegion(page, [row, line], CLAUDE_CALLS, 'playhouses-outcome-report-is-a-worked-for-row-with-its-own-call-tokens')
    await el(`codex-activity-toggle-${call}`).click()
    await expect(line, 'Collapsing the row hides its tokens again.').toHaveCount(0, { timeout: 5_000 })
  }
  await reveal(disclosure(page))
  await disclosure(page).click()

  // A later turn leaves the first one's calls inline, where only a call that collapses hides its tokens.
  await send(playhouse, page, executable, prompt)
  expect(await revealAllMessages(page), 'The earlier turn should load as the reader scrolls up.').toBe(true)
  await openToolCallGroup(page, `conversation-tool-group-${turn.read}`)
  const globRow = el(`conversation-tool-call-${turn.glob}`)
  expect(await scrollTranscriptUntilExists(page, globRow), "The first turn's Glob call renders inline.").toBe(true)
  const globLine = el(`conversation-item-token-usage-${turn.glob}`)
  await expect(globLine, 'A call that does not collapse shows its tokens.').toBeAttached({ timeout: 5_000 })
  expect(await labelOf(globLine)).toBe('1.2K tokens (input 70 / 1.1K, output 15)')
  let rowBox = (await frame(globRow))!, lineBox = (await frame(globLine))!
  expect(rowBox.y + rowBox.height - (lineBox.y + lineBox.height), 'The line sits at the bottom of the call.').toBeLessThan(12)
  const readRow = el(`conversation-tool-call-${turn.read}`)
  expect(await scrollTranscriptUntilExists(page, readRow), "The first turn's Read call renders inline.").toBe(true)
  const readLine = el(`conversation-item-token-usage-${turn.read}`)
  await expect(readLine, 'A collapsed call shows no tokens.').toHaveCount(0)
  await el(`conversation-tool-call-toggle-${turn.read}`).click()
  await expect(readLine, 'Expanding the call shows its tokens.').toBeAttached({ timeout: 5_000 })
  expect(await labelOf(readLine)).toBe('1K tokens (input 12 / 1K, output 30)')
  await reveal(readRow)
  rowBox = (await frame(readRow))!; lineBox = (await frame(readLine))!
  expect(rowBox.y + rowBox.height - (lineBox.y + lineBox.height), 'The line sits at the bottom of the expanded call.').toBeLessThan(12)
  await attachScreenshot(page, CLAUDE_CALLS, 'inline-tool-calls-show-their-call-tokens')
  await attachRegion(page, [readRow, globRow], CLAUDE_CALLS, 'the-expanded-read-call-and-the-glob-call-with-their-tokens')
  await el(`conversation-tool-call-toggle-${turn.read}`).click()
  await expect(readLine, 'Collapsing the call hides its tokens again.').toHaveCount(0, { timeout: 5_000 })
  // Playhouse's own outcome report renders inline like any other shell call, with its command and its own tokens.
  const reportRow = el(`conversation-tool-call-${turn.report}`)
  expect(await scrollTranscriptUntilExists(page, reportRow), "The first turn's outcome report renders inline.").toBe(true)
  expect(await textOf(el(`conversation-tool-call-command-${turn.report}`)), 'The report row shows its command.').toContain('task outcome')
  const reportLine = el(`conversation-item-token-usage-${turn.report}`)
  if (!(await reportLine.count())) await el(`conversation-tool-call-toggle-${turn.report}`).click()
  await expect(reportLine, 'The report call shows its own tokens.').toBeAttached({ timeout: 5_000 })
  expect(await labelOf(reportLine)).toBe('1.3K tokens (input 9 / 1.3K, output 4)')
  await reveal(reportRow)
  await attachRegion(page, [reportRow, reportLine], CLAUDE_CALLS, 'playhouses-outcome-report-renders-inline-with-its-own-call-tokens')

  // The standalone chat draws its messages with the same rows; its entry is on the board.
  await returnToBoard(page)
  await el('chat-sidebar-button').click()
  await expect(el('chat-sidebar')).toBeVisible({ timeout: 10_000 })
  const chatID: string = playhouse.cli('chat', 'open').id
  await sendChatFromComposer(page, playhouse, prompt, () => turnsHolding(executable, prompt))
  const chatTurn = callTokensTurn(playhouse, chatID, prompt, 0)
  const chatCounter = el(`message-token-usage-${chatTurn.answer}`)
  await expect(chatCounter, "The chat's answer shows its turn's tokens.").toBeAttached({ timeout: 15_000 })
  const chatCallLine = await expectCallLineBesideTime(page, chatTurn.answer, '1.2K tokens (input 5 / 1.2K, output 8)')
  // The chat's column is narrow: the line wraps rather than cutting off its output.
  await expect(chatCallLine, "The chat's call line shows all its numbers.").toHaveText('1.2K tokens (input 5 / 1.2K, output 8)')
  const chatLineBox = (await frame(chatCallLine))!, sidebarBox = (await frame(el('chat-sidebar')))!
  expect(chatLineBox.x + chatLineBox.width, "The chat's call line stays inside its column.").toBeLessThanOrEqual(sidebarBox.x + sidebarBox.width)
  expect(await chatCallLine.evaluate(element => element.scrollWidth <= element.clientWidth + 1), 'The call line is not cut off.').toBe(true)
  await expectUnder(page, chatCounter, chatTurn.answer)
  await attachScreenshot(page, CLAUDE_CALLS, 'the-standalone-chats-answer-shows-its-call-tokens')
  await attachRegion(page, [chatCallLine, el(`assistant-message-${chatTurn.answer}`), chatCounter], CLAUDE_CALLS,
    'the-chat-answers-call-tokens-beside-its-time-and-the-turns-beneath-it')
})

const CODEX_CALLS = 'test_codex_items_show_call_token_usage'
// case-contract: test_codex_items_show_call_token_usage | Each message and tool call a Codex model call produced shows what that call cost. After a Codex task turn whose app-server streams commentary and reports a first call's usage, streams a command and reports a second call's, then streams the answer and reports a third call's, the history marks the commentary with the first call (100 input, 700 cached, 0 cache write, 10 output; Codex's input count includes its cached part), the command with the second (200, 1,000, 0, 30) and the final answer, stored under its own final ID, with the third (100, 1,400, 0, 12), each as one call, while the prompt carries none, and a second such turn marks its own items the same way. In the open task the answer, which ends its turn, shows its own call's line on the line with its time, above the answer (1.5K tokens (input 100 / 1.4K, output 12)), and the turn's token counter directly beneath it (1,050 tokens: input 650 / 250, output 150); in the turn's Worked for, which the final answer folds closed and the reader opens, the commentary's progress panel shows 810 tokens (input 100 / 700, output 10) at its bottom, and the command row shows no line until expanded, when it shows 1.2K tokens (input 200 / 1K, output 30) at its bottom, beside its duration. Codex reports a call's usage once its items have started, without naming the call, so its items are attributed by order, a Codex-specific path.
test('test_codex_items_show_call_token_usage', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('call-tokens-unique-turns-success')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const title = 'Codex call tokens'
  const prompt = 'Check the workspace.'
  playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'), '--provider', 'codex')
  const taskID = playhouse.taskID(title)
  playhouse.cli('task', 'draft', taskID, '--text', '')
  await openTask(page, title)
  // openTaskAndSend
  await sendFromComposer(page, prompt)
  await expect.poll(async () => (history(playhouse, taskID).messages ?? []).some((message: any) => message.phase === 'final_answer') && await noTurnIsRunning(playhouse, page),
    { timeout: 30_000, message: 'The Codex turn should finish with an answer.' }).toBe(true)
  const read = history(playhouse, taskID)
  const messages: any[] = read.messages ?? []
  const turnID = messages.find(message => message.role === 'user' && message.text === prompt)?.turnID
  expect(turnID).toBeTruthy()
  const answerID = messages.find(message => message.turnID === turnID && message.phase === 'final_answer')?.id as string
  const commentaryID = messages.find(message => message.turnID === turnID && message.phase === 'commentary')?.id as string
  const commandID = (read.timelineActivities ?? []).find((activity: any) => String(activity.id ?? '').startsWith('item_command_fixture_'))?.id as string
  expect(answerID && commentaryID && commandID, 'The turn has its answer, commentary and command.').toBeTruthy()

  // The answer ends its turn: its own call sits on its time's line, and the turn's line under it
  // (TURN_USAGE in the Codex fixture: 900 input, 250 of it cached, 150 output).
  const answerLine = el(`message-token-usage-${answerID}`)
  await expect(answerLine, "The answer shows its turn's tokens.").toBeAttached({ timeout: 15_000 })
  const counterLabel = await labelOf(answerLine)
  expect(counterLabel.startsWith('This turn used 1,050 tokens: input 650 / 250, output 150.'), counterLabel).toBe(true)
  expect(counterLabel, "The turn's counter names only the turn.").not.toContain('own call')
  const answerCallLine = await expectCallLineBesideTime(page, answerID, '1.5K tokens (input 100 / 1.4K, output 12)')
  await expectUnder(page, answerLine, answerID)
  await attachRegion(page, [answerCallLine, el(`assistant-message-${answerID}`), answerLine], CODEX_CALLS, 'the-codex-answers-call-tokens-beside-its-time-and-the-turns-beneath-it')

  // The final answer folds Worked for closed: the commentary's line shows only once it is expanded.
  const commentaryLine = el(`conversation-item-token-usage-${commentaryID}`)
  await expect(commentaryLine, 'Collapsed Worked for shows no progress tokens.').toHaveCount(0)
  await expect(disclosure(page)).toBeAttached({ timeout: 10_000 })
  await expect.poll(() => disclosureValue(page), { timeout: 5_000, message: 'The final answer folds Worked for closed.' }).toMatch(/^Collapsed/)
  expect(await expandActivityDetails(page), 'Worked for expands.').toBe(true)
  await expect(activityDetails(page), 'Worked for expands.').toBeAttached({ timeout: 5_000 })
  await expect(commentaryLine, "The expanded progress message shows its call's tokens.").toBeAttached({ timeout: 5_000 })
  expect(await labelOf(commentaryLine)).toBe('810 tokens (input 100 / 700, output 10)')
  const progress = el(`codex-progress-message-${commentaryID}`)
  await expect(progress, "The commentary is in Worked for's progress.").toBeAttached()
  await reveal(commentaryLine)
  const progressBox = (await frame(progress))!, commentaryBox = (await frame(commentaryLine))!
  expect(commentaryBox.y, 'The line sits at the bottom of the progress message.').toBeGreaterThanOrEqual(progressBox.y + progressBox.height - 2)
  expect(commentaryBox.y - (progressBox.y + progressBox.height), 'The line sits right under the progress text.').toBeLessThan(20)
  await attachRegion(page, [progress, commentaryLine], CODEX_CALLS, 'a-codex-progress-message-with-its-call-tokens')
  const commandLine = el(`conversation-item-token-usage-${commandID}`)
  const row = el(`codex-activity-row-${commandID}`)
  await expect(row, 'Worked for lists the command.').toBeAttached({ timeout: 5_000 })
  await expect(commandLine, 'A collapsed row shows no tokens.').toHaveCount(0)
  await reveal(row)
  await el(`codex-activity-toggle-${commandID}`).click()
  await expect(commandLine, "The expanded command shows its call's tokens.").toBeAttached({ timeout: 5_000 })
  expect(await labelOf(commandLine)).toBe('1.2K tokens (input 200 / 1K, output 30)')
  await reveal(row)
  const rowBox = (await frame(row))!, lineBox = (await frame(commandLine))!, durationBox = (await frame(el(`codex-activity-duration-${commandID}`)))!
  expect(rowBox.y + rowBox.height - (lineBox.y + lineBox.height), 'The line sits at the bottom of the expanded row.').toBeLessThan(16)
  expect(Math.abs(durationBox.y + durationBox.height / 2 - (lineBox.y + lineBox.height / 2)), "The line sits beside the row's duration.").toBeLessThan(4)
  await attachScreenshot(page, CODEX_CALLS, 'a-codex-turns-answer-and-expanded-command-show-their-call-tokens')
  await attachRegion(page, [row, commandLine], CODEX_CALLS, 'the-expanded-codex-command-with-its-call-tokens')
})

const CHAT_TURN = 'test_standalone_chat_reply_shows_turn_token_usage'
// case-contract: test_standalone_chat_reply_shows_turn_token_usage | A standalone chat shows what each turn cost under the turn's last reply. Providers report usage once per turn, so a history read marks only the last assistant reply of each turn with that turn's recorded usage (input, output, cache read and cache write exactly as the turn's Token Stats row), leaving the user's message and earlier commentary unmarked, and an empty chat has nothing marked. A second turn that replies twice (Claude Code's no-visible-output notice between its answer and a later reply) marks only its last reply, with its own row, while the first reply keeps the first turn's. A history page that ends inside a turn marks none of that turn's messages, because its last reply is on a later page, while an earlier turn whose reply is in the page stays marked, including a reply that ends the page when the next page starts another turn. In the chat, the marked reply shows a token line (1.6K tokens (input 1.1K / 300, output 200)) directly beneath it, whose tooltip names the turn's total and its parts and explains that the number after the slash is the cached input, while prompts and a turn's earlier replies show none, and clicking it opens the window's usual Token Stats modal for that turn alone, which Done closes. A turn's Token Stats read only the session the turn ran in, its page's own session rather than the page the chat is on now, and only the requests sent from the turn's first message until the next turn's: after a third turn (Saturn again) on a new page, the chat's own map reads the new page's session (3 requests) and its own summary still covers every turn (4,800 tokens), while with --turn the first turn's map reads its 2 requests and each Saturn turn's its 3, each holding the prompt that turn sent and listing, by what it says, the injected reminder that turn was sent and no other turn's, every listed item's preview is the start of the text Show reads for it, the second turn's summary lists only its row (1,600 tokens) with its 3 model calls, Raw Input numbers its requests from 1 to 3 and exports its first request with its prompt, a request past its last is not_found, and an unknown turn is not_found. In the window, after that third turn the second turn's counter opens Token Stats with its total (1,600), only its own turn row and 3 model calls, and the first turn's counter opens Token Stats with its 2 model calls, whose Raw Input single-request scope shows Request 2 of 2 and where Show reads that turn's injected reminder and not the other turn's, and its prompt row the Jupiter prompt and not the Saturn one (on the CLI, the first turn's summary has 2 model calls and its latest request's third and fourth items are that reminder and that Jupiter prompt). A fourth turn (Jupiter again) that switches topic with close-turn --continues false is filed on the new page it opens, which has no session yet, but ran in the third turn's page session: with --turn its map reads its own 2 requests with the close_first reminder and its summary lists 2 model calls, and in the window its counter opens Token Stats with 2 model calls and Wasters listing that turn's items rather than the request log's empty state. Every turn's usage row records the session it ran in; with those removed, as in rows recorded before, each turn reads its page's session and the topic-switching turn, which began before its page existed, the previous page's, so the four turns still read 2, 3, 3 and 2 requests. Usage is attributed to Playhouse's local turn on the shared recording path for both Claude and Codex, so one representative provider (Claude) covers the case.
test('test_standalone_chat_reply_shows_turn_token_usage', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-chat-token-usage')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  useClaudeConfig(playhouse)
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  await el('chat-sidebar-button').click()
  await expect(el('chat-sidebar')).toBeVisible({ timeout: 10_000 })
  const chatID: string = playhouse.cli('chat', 'open').id
  expect(markedReplies(playhouse, chatID), 'An empty chat has nothing marked.').toEqual([])
  await expect(counters(page), 'An empty chat has no reply to show tokens under.').toHaveCount(0)
  const assistantMessageID = (text: string) => {
    const id = (history(playhouse, chatID).messages ?? []).find((message: any) => message.role === 'assistant' && message.text === text)?.id
    expect(id, `The chat has the reply ${text}.`).toBeTruthy()
    return id as string
  }
  // A counter sits directly beneath its reply; the reply's own call line, when history gives it one, sits on its time's line.
  async function expectCounter(counter: Locator, replyID: string) {
    const entry = (history(playhouse, chatID).messages ?? []).find((message: any) => message.id === replyID)
    if (entry?.callTokenUsage) await expectCallLineBesideTime(page, replyID)
    else await expect(el(`conversation-item-token-usage-${replyID}`), 'A reply without call usage shows no call line.').toHaveCount(0)
    await expectUnder(page, counter, replyID)
  }
  // send(_:): the chat's composer types the prompt and Send starts the turn, as natively.
  const composer = el('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  const sendInChat = (prompt: string) => runTurn(playhouse, page, executable, prompt, async () => {
    await composer.click()
    await page.keyboard.type(prompt)
    await expect(composer).toHaveValue(prompt, { timeout: 5_000 })
    const send = el('send-message-button')
    await expect(send, 'Send is enabled for the typed message.').toBeEnabled({ timeout: 10_000 })
    await send.click()
  })

  // The fixture's close-turn-first chat turn answers once; its Saturn turn answers, gets Claude
  // Code's no-visible-output notice, and replies again, so that turn has two replies.
  await sendInChat('Name the largest moon of Jupiter.')
  const first = markedReplies(playhouse, chatID)[0]
  expect(first, "History marks the turn's last reply.").toBeTruthy()
  expect(first.usage).toEqual({ inputTokens: 1_000, outputTokens: 200, cacheReadTokens: 300, cacheCreationTokens: 100 })
  const firstCounter = el(`message-token-usage-${first.id}`)
  await expect(firstCounter, "The reply shows its turn's tokens beneath it.").toBeAttached({ timeout: 15_000 })
  await expectCounterTooltip(firstCounter, claudeTurnDescription)
  await expect(firstCounter, "The counter reads the turn's total and its parts.").toHaveText('1.6K tokens (input 1.1K / 300, output 200)')
  await expect(counters(page), "Only the turn's last reply shows tokens; the prompt shows none.").toHaveCount(1)
  await expectCounter(firstCounter, first.id)

  await sendInChat('Name the largest moon of Saturn.')
  const marked = markedReplies(playhouse, chatID)
  expect(marked, 'Each turn marks its own last reply.').toHaveLength(2)
  expect(marked[0].turnID).not.toBe(marked[1].turnID)
  const secondCounter = el(`message-token-usage-${marked[1].id}`)
  await expect(secondCounter, "The second reply shows its own turn's tokens.").toBeAttached({ timeout: 15_000 })
  await expect.poll(() => counters(page).count(), { timeout: 10_000, message: 'Each reply keeps its own counter.' }).toBe(2)
  expect(marked[1].id, "The turn's last reply carries its tokens.").toBe(assistantMessageID('I already answered above.'))
  const earlierReplyID = assistantMessageID('Titan is the largest moon of Saturn.')
  await expect(el(`message-token-usage-${earlierReplyID}`), "The turn's earlier reply shows no counter.").toHaveCount(0)
  await expectCounter(firstCounter, first.id)
  await expectCounter(secondCounter, marked[1].id)
  await attachScreenshot(page, CHAT_TURN, 'standalone-chat-replies-show-their-turns-tokens')
  await attachRegion(page, [el(`assistant-message-${marked[1].id}`), secondCounter], CHAT_TURN, 'a-replys-small-token-counter-beneath-it')

  // On the CLI each turn lists only its own row, and an unknown turn is not_found.
  const secondUsage = JSON.stringify(playhouse.cli('task', 'token-usage', chatID, '--turn', marked[1].turnID))
  expect(secondUsage).toContain(marked[1].turnID)
  expect(secondUsage, 'The second turn lists only its own row.').not.toContain(first.turnID)
  expect(playhouse.cliFailure('task', 'token-usage', chatID, '--turn', 'unknown-turn').code).toBe('not_found')

  // A third turn (Saturn again) on a new page runs in a session of its own, which becomes the
  // chat's current one. The fixture logs 2 requests for the Jupiter turn and 3 for each Saturn turn.
  playhouse.cli('chat', 'page', 'new', '--title', 'Another topic')
  await sendInChat('Name the largest moon of Saturn.')
  // Native counts three counters at once; this transcript mounts only the rows near the viewport,
  // so each of the three is brought into view in turn.
  const allMarked = markedReplies(playhouse, chatID)
  expect(allMarked, 'The new page\'s turn marks its own last reply.').toHaveLength(3)
  await expect(el(`message-token-usage-${allMarked[2].id}`), "The new page's turn shows its own counter.").toBeAttached({ timeout: 15_000 })
  await expectCounter(el(`message-token-usage-${allMarked[2].id}`), allMarked[2].id)
  const counterIDs = await page.locator('[data-testid^="message-token-usage-"]').evaluateAll(items => items.map(item => item.getAttribute('data-testid')!))
  expect(counterIDs.filter(id => !allMarked.some(message => id === `message-token-usage-${message.id}`)), 'No other reply shows a counter.').toEqual([])

  // Each counter opens the window's Token Stats for its turn alone: the Saturn turn's 3 model calls, the Jupiter turn's 2.
  expect(await scrollTranscriptUntilExists(page, secondCounter), 'The second reply keeps its counter.').toBe(true)
  await secondCounter.click()
  await expectTurnTokenStats(page, marked[1].turnID, first.turnID, '3 model calls · 3 main, 0 across 0 subagents')
  await attachScreenshot(page, CHAT_TURN, 'the-chat-replys-counter-opens-token-stats-for-that-turn-alone')
  await closeTokenStats(page)
  expect(await scrollTranscriptUntilExists(page, firstCounter), 'The first reply keeps its counter.').toBe(true)
  await firstCounter.click()
  await expectTurnTokenStats(page, first.turnID, marked[1].turnID, '2 model calls · 2 main, 0 across 0 subagents')
  // Raw Input and Show opened from the first turn's Token Stats read that turn too: its latest
  // request is its second, which sent the turn's injected reminder and then the Jupiter prompt.
  const rawInputButton = el('token-stats-raw-input-button')
  await expect(rawInputButton, 'The raw input opens once the map has loaded.').toBeEnabled({ timeout: 10_000 })
  await rawInputButton.click()
  const requestScope = el('raw-input-scope-request')
  await expect(requestScope, 'The raw input offers a single-request scope.').toBeVisible({ timeout: 10_000 })
  await requestScope.click()
  await expectText(page, 'raw-input-request-number', 'Request 2 of 2')
  const textLines = (text: string) => page.locator('[data-testid^="raw-input-text-line-"]').filter({ hasText: text })
  await revealRawInputRow(page, 'raw-input-request-row-2')
  await el('raw-input-request-row-2').click()
  await expect(textLines('Chat fixture reminder sent with the close_first turn.').first(), 'Show reads the reminder the first turn was sent.').toBeAttached({ timeout: 10_000 })
  await expect(textLines('sent with the notice turn'), "Show reads no other turn's reminder.").toHaveCount(0)
  await attachScreenshot(page, CHAT_TURN, 'show-reads-the-injected-reminder-this-turn-sent')
  await revealRawInputRow(page, 'raw-input-request-row-3')
  await el('raw-input-request-row-3').click()
  await expect(textLines('Name the largest moon of Jupiter.').first(), 'Show reads the prompt the first turn sent.').toBeAttached({ timeout: 10_000 })
  await expect(textLines('Name the largest moon of Saturn.'), "Show reads no other turn's prompt.").toHaveCount(0)
  await attachScreenshot(page, CHAT_TURN, 'raw-input-from-a-turns-token-stats-shows-only-that-turns-requests')
  await el('close-raw-input-button').click()
  await closeTokenStats(page)
  await expect(el('chat-sidebar'), 'The chat stays open after Token Stats closes.').toBeVisible()

  // A fourth turn switches topic: its close-turn opens a new page the turn is filed on, but the
  // turn ran in the third turn's page session, so its Token Stats read its requests there.
  writeFileSync(`${executable}.close-first-new-page`, '')
  await sendInChat('Name the largest moon of Jupiter.')
  await expect.poll(() => markedReplies(playhouse, chatID).length, { timeout: 15_000, message: "History marks the topic-switching turn's reply." }).toBe(4)
  const switched = markedReplies(playhouse, chatID).at(-1)!
  const pages: any[] = playhouse.cli('chat', 'page', 'list').pages ?? []
  const switchedPage = pages.find(entry => entry.title === 'Jupiter moons')
  expect(switchedPage, 'The turn opened a new page.').toBeTruthy()
  expect(switchedPage.providerSessionID, 'The new page has no session of its own until its next turn.').toBeUndefined()
  const switchedCounter = el(`message-token-usage-${switched.id}`)
  await expect(switchedCounter).toBeAttached({ timeout: 15_000 })
  await reveal(switchedCounter)
  await switchedCounter.click()
  const calls = el('token-stats-total-calls')
  await expect(calls, "The topic-switching turn's Token Stats open.").toBeVisible({ timeout: 10_000 })
  await expect(calls, 'The turn\'s model calls are read from the session it ran in.').toHaveText('2 model calls · 2 main, 0 across 0 subagents', { timeout: 10_000 })
  await el('token-stats-section-wasters').click()
  await expect(el('token-stats-waster-0'), "Wasters lists the turn's items.").toBeVisible({ timeout: 10_000 })
  await expect(el('token-stats-map-unavailable'), "The turn's map is not the empty request log.").toHaveCount(0)
  await attachScreenshot(page, CHAT_TURN, 'a-topic-switching-turns-token-stats-list-its-wasters')
  await closeTokenStats(page)
})

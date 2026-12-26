import { readFileSync } from 'node:fs'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  answerTurns, chatID, chatStatus, expectAutomaticMessageBubble, nudgeTurns, openChatSidebar, pageTexts, separatorShows, topOf
} from './support/chatTurns'
import { noTurnIsRunning } from './support/transcript-history'
import { transcriptContains, visibleText } from './support/transcript-live'

const CASE = 'test_standalone_chat_missed_close_turn_gets_visible_nudge'

// case-contract: test_standalone_chat_missed_close_turn_gets_visible_nudge | When a standalone chat turn ends without its chat page close-turn signal, Playhouse sends exactly one follow-up turn through the same unsettled-turn recovery loop task conversations use. Its prompt starts with the Playhouse nudge marker, asks for close-turn on the previous reply and never for a task outcome, and stays in the chat transcript as an automatic message from Playhouse, followed by the agent's reply. A close-turn run in that nudge settles the turn and classifies the user's turn, which moves to the new titled page without the fallback classifier; the nudge turn and its reply are never filed into a chat page or replayed into a page's seeded context. A nudge that goes unanswered is not retried, the background classifier then decides the page, the chat never gets a board status such as Blocked, and task outcome is rejected for the chat. The nudge loop, the close-turn CLI and the turn outcome store are shared by Claude and Codex, so one representative provider (Claude) covers this case, and the round-trip case shows a Codex chat turn reaching the same nudge.
test('test_standalone_chat_missed_close_turn_gets_visible_nudge', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-chat-close-turn-nudge')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  const chat = chatID(playhouse)
  const prompt = 'Plan a weekend hiking trip.'
  const answer = 'Pick a loop trail under 15 km and start early.'
  const chatState = () => String(playhouse.cli('chat', 'open').status ?? '')

  // The turn answers but never runs close-turn: one visible nudge follows, which the
  // agent answers by running close-turn for that reply.
  // Electron 09 composer: sent through the CLI.
  const first = playhouse.startCLI({}, 'conversation', 'send', chat, '--message', prompt)
  await expect.poll(() => nudgeTurns(executable).length === 1 && noTurnIsRunning(playhouse), {
    timeout: 30_000, message: 'A chat turn that skipped close-turn gets exactly one nudge, and the chat settles.'
  }).toBe(true)
  await first.finish(30_000)
  const nudge = nudgeTurns(executable)[0]
  const nudgeText = String(nudge.userText ?? '')
  expect(nudgeText, 'The chat nudge asks for close-turn on the previous reply.').toContain(`chat page close-turn ${chat}`)
  expect(nudgeText, 'A chat is never asked for a task outcome.').not.toContain('task outcome')
  expect(String(nudge.reportCommands?.[0]?.output ?? '')).toContain('"ok":true')
  await expect(visibleText(page, answer), 'The answer stays visible above the nudge.').toBeAttached({ timeout: 10_000 })
  const nudgeBubble = await expectAutomaticMessageBubble(page, playhouse, chat, 'This is the only reminder for that reply.')
  const replyBubble = visibleText(page, 'Filed.')
  await expect(replyBubble, "The agent's reply to the nudge is visible.").toBeAttached({ timeout: 5_000 })
  await nudgeBubble.scrollIntoViewIfNeeded()
  expect(await topOf(visibleText(page, answer)), 'The nudge follows the answer it is about.').toBeLessThan(await topOf(nudgeBubble))
  expect(await topOf(nudgeBubble), "The agent's reply follows the nudge.").toBeLessThan(await topOf(replyBubble))
  expect(await transcriptContains(page, 'Playhouse internal outcome nudge:'), "The nudge's internal marker line is never shown.").toBe(false)
  await expect.poll(() => separatorShows(page, 'Hiking trip'), {
    timeout: 10_000, message: "The nudge's close-turn moves the user's turn to its new titled page."
  }).toBe(true)
  // The turn is filed after the nudge loop, so its page contents can land just after the turn settles.
  let texts: string[] = []
  await expect.poll(() => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Hiking trip') return false
    texts = pageTexts(playhouse, status.activePage.id)
    return JSON.stringify(texts) === JSON.stringify([prompt, answer])
  }, { timeout: 15_000, message: `Only the user's turn is filed on its page, never the nudge or its reply: ${texts}` }).toBe(true)
  expect(readFileSync(executable + '.history', 'utf8'), 'A nudge that got close-turn run leaves nothing for the fallback classifier.')
    .not.toContain('Classify the latest user message')
  expect(['In Progress', 'Waiting Response'], 'A chat nudge never sets a board status such as Blocked.').toContain(chatState())
  expect(playhouse.cliFailure('task', 'outcome', chat, 'completed').code).toBe('invalid_argument')
  await attachScreenshot(page, CASE, 'standalone-chat-close-turn-nudge-is-visible')

  // A second missed turn whose nudge goes unanswered: one nudge, no Blocked, and the
  // background classifier decides the page. The new page's session is seeded with its own
  // turn, never with the nudge or its reply.
  // Electron 09 composer: sent through the CLI.
  const second = playhouse.startCLI({}, 'conversation', 'send', chat, '--message', 'Tell me about volcanoes')
  await expect.poll(() => {
    if (nudgeTurns(executable).length !== 2 || !noTurnIsRunning(playhouse)) return false
    const status = chatStatus(playhouse)
    return status?.missedPreviousPageSignal === false && status.activePage?.title === 'Volcanoes'
  }, { timeout: 45_000, message: 'An unanswered nudge leaves the page to the fallback classifier.' }).toBe(true)
  await second.finish(30_000)
  expect(nudgeTurns(executable).at(-1)?.reportCommands?.length, 'This nudge goes unanswered.').toBe(0)
  const seeded = String(answerTurns(executable).find(turn => String(turn.userText ?? '').endsWith('Tell me about volcanoes'))?.userText ?? '')
  expect(seeded.includes(prompt) && seeded.includes(answer), "The new page's session is seeded with its own turn.").toBe(true)
  expect(seeded, 'A nudge is never replayed into page context.').not.toContain('Playhouse internal outcome nudge:')
  expect(seeded, "A nudge's reply is never replayed into page context.").not.toContain('Filed.')
  await expect.poll(() => separatorShows(page, 'Volcanoes'), { timeout: 10_000 }).toBe(true)
  await expectAutomaticMessageBubble(page, playhouse, chat, 'This is the only reminder for that reply.')
  expect(nudgeTurns(executable).length, 'An unanswered chat nudge is not retried.').toBe(2)
  expect(['In Progress', 'Waiting Response'], 'An unanswered chat nudge never marks the chat Blocked.').toContain(chatState())
  await attachScreenshot(page, CASE, 'standalone-chat-unanswered-nudge-falls-back')
})

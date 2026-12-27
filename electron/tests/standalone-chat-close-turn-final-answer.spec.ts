import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  activePage, answerTurns, appendedSystemPrompt, chatID, chatStatus, expectAutomaticMessageBubble, nudgeTurns, openChatSidebar, pageTexts,
  sendChat, topOf
} from './support/chatTurns'
import { transcriptContains, visibleText } from './support/transcript-live'
import { activityDetails, disclosure, expandActivityDetails } from './support/transcript-tools'

const CASE = 'test_standalone_chat_answer_stays_final_around_close_turn'

// case-contract: test_standalone_chat_answer_stays_final_around_close_turn | A standalone chat reports no task outcome, so it ends every turn with Playhouse's own chat page close-turn signal. When Claude runs that signal after its answer and before its closing line, the answer and closing line form one final answer, not commentary, in the streamed final answer, fresh CLI/XPC history, and the visible transcript, so the response is never left buried inside the Worked for disclosure; text written before an ordinary tool earlier in the same turn still stays commentary there, and the close-turn command really runs and succeeds. The chat instructions ask for close-turn before the final reply, which must end the turn, keep exactly one real close-turn per turn and no page bookkeeping in the answer, and carry no hidden escalation. A turn that runs close-turn first and answers after it shows exactly one final answer, filed onto the active page, with no nudge. When the turn ends on close-turn and Claude Code adds its own no-visible-output notice to the same turn, the notice streams once as a user-side message and stays in fresh history between the answer and what Claude writes after it, rendering as an automatic message from Claude Code rather than the user's bubble; that later text is a separate final message, so no bubble holds the answer twice, and the notice is never filed into a chat page. This classification is Claude-specific because Playhouse derives each message's phase from Claude's tool stream and only Claude Code adds such a notice inside a turn, while Codex reports the phase in its own protocol and never injects a hidden message into a turn.
test('test_standalone_chat_answer_stays_final_around_close_turn', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-chat-close-turn')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  const chat = chatID(playhouse)

  const intent = 'Let me check the newer release first.'
  const answer = 'Confirmed: 2.1.309 registers the new model and 2.1.308 does not.'
  const closing = 'Tell me if you want the upgrade command.'
  const prompt = 'Summarize the release notes.'

  // Electron 09 composer: sent through the CLI.
  await sendChat(playhouse, executable, chat, prompt)
  await expect(page.getByTestId('codex-worked-duration'), 'The settled chat turn should show its Worked for summary.').toBeAttached({ timeout: 20_000 })
  await expect(disclosure(page).first()).toContainText('Worked for')

  // Settling re-renders the transcript (commentary folds into Worked for), so the answer can briefly be mid-layout.
  await expect(visibleText(page, answer), 'The answer written before the close-turn signal must be the visible response, not collapsed commentary.')
    .toBeAttached({ timeout: 10_000 })
  await expect(visibleText(page, closing), 'The closing line Claude adds after the signal belongs to the same answer.').toBeAttached({ timeout: 5_000 })
  await expect(page.locator(`[role="group"][aria-label*=${JSON.stringify(intent)}]`), 'Text written before an ordinary tool stays collapsed commentary.')
    .toHaveCount(0)
  await attachScreenshot(page, CASE, 'standalone-chat-answer-is-the-response')

  expect(await expandActivityDetails(page), 'Worked for should expand.').toBe(true)
  const details = activityDetails(page)
  await expect(details, 'Worked for should expand.').toBeAttached({ timeout: 5_000 })
  // A progress entry is a group labelled with the commentary it was built from.
  const progress = (text: string) => details.locator(`[data-testid^="codex-progress-message-"][aria-label*=${JSON.stringify(text)}]`)
  await expect(progress(answer), 'The answer must never be demoted into a Worked for progress entry.').toHaveCount(0)
  await expect(progress(intent).first(), 'The Worked for progress entry should carry the commentary Claude wrote before its tool call.').toBeAttached()
  await attachScreenshot(page, CASE, 'standalone-chat-worked-for-holds-only-commentary')
  await disclosure(page).first().click()

  expect(chatStatus(playhouse)?.missedPreviousPageSignal,
    'A close-turn signal that really ran must satisfy the page signal instead of falling back to the classifier.').toBe(false)

  const turnMessages = (text: string): string[] => {
    const messages: any[] = playhouse.cli('conversation', 'history', chat).messages ?? []
    const turnID = messages.find(message => message.role === 'user' && message.text === text)?.turnID
    expect(turnID, `The turn ${text} is in history.`).toBeTruthy()
    return messages.filter(message => message.turnID === turnID).map(message => `${message.role ?? ''}|${message.phase ?? ''}|${message.text ?? ''}`)
  }
  const instructions = appendedSystemPrompt(answerTurns(executable).at(-1)!)
  expect(instructions, 'The instructions must put close-turn before the final reply.').toContain('before you write your final reply')
  expect(instructions).toContain('never end a turn on a tool call')
  expect(instructions).toContain('Run exactly one close-turn per turn')
  expect(instructions).toContain('never just write it as text in your reply')
  expect(instructions).toContain('never write the page name')
  expect(instructions).toContain('previous response had no visible output but you already answered in this turn, do not repeat the answer')
  expect(instructions).not.toContain('At the end of every single turn')
  expect(instructions, 'No hidden escalation is prepended to the chat instructions.').not.toContain('CRITICAL, READ FIRST')

  // close-turn first, then the reply: one visible final answer, filed, and no nudge.
  const closeFirstPrompt = 'Name the largest moon of Jupiter.'
  const closeFirstAnswer = 'Ganymede is the largest moon of Jupiter.'
  // Electron 09 composer: sent through the CLI.
  await sendChat(playhouse, executable, chat, closeFirstPrompt)
  await expect(visibleText(page, closeFirstAnswer), 'The reply written after close-turn is the visible response.').toBeAttached({ timeout: 10_000 })
  expect(turnMessages(closeFirstPrompt), 'The close-turn-first turn holds exactly one final answer.')
    .toEqual([`user||${closeFirstPrompt}`, `assistant|final_answer|${closeFirstAnswer}`])
  expect(nudgeTurns(executable).length, 'A turn whose close-turn ran is settled, so Playhouse sends it no nudge.').toBe(0)
  const activePageID: string = activePage(playhouse)?.id
  expect(activePageID).toBeTruthy()
  expect(pageTexts(playhouse, activePageID), 'The close-turn-first turn is filed onto the active page.').toContain(closeFirstAnswer)
  await attachScreenshot(page, CASE, 'standalone-chat-close-turn-first-single-answer')

  // Claude Code's own no-visible-output notice: an automatic message from Claude Code,
  // between the answer and a separate reply, never merged into one bubble.
  const noticePrompt = 'Name the largest moon of Saturn.'
  const noticeAnswer = 'Titan is the largest moon of Saturn.'
  const noticeReply = 'I already answered above.'
  const noticeText = '[Your previous response had no visible output. Please continue and produce a user-visible response.]'
  // Electron 09 composer: sent through the CLI.
  await sendChat(playhouse, executable, chat, noticePrompt)
  await expect(visibleText(page, noticeAnswer), 'The answer stays visible.').toBeAttached({ timeout: 10_000 })
  await expect(visibleText(page, noticeReply), 'The reply after the notice is visible as its own message.').toBeAttached({ timeout: 5_000 })
  const noticeBubble = await expectAutomaticMessageBubble(page, playhouse, chat, noticeText, 'Claude Code')
  await noticeBubble.scrollIntoViewIfNeeded()
  expect(await topOf(visibleText(page, noticeAnswer)), 'The notice follows the answer.').toBeLessThan(await topOf(noticeBubble))
  expect(await topOf(noticeBubble), 'The reply follows the notice.').toBeLessThan(await topOf(visibleText(page, noticeReply)))
  expect(await transcriptContains(page, 'Claude Code automatic notice:'), "The notice's internal marker line is never shown.").toBe(false)
  await expect(page.locator(`[role="group"][aria-label*=${JSON.stringify(noticeAnswer)}][aria-label*=${JSON.stringify(noticeReply)}]`),
    'No bubble may hold the answer together with what Claude wrote after the notice.').toHaveCount(0)
  expect(turnMessages(noticePrompt), 'Fresh history keeps the answer, the notice and the reply apart, in turn order.').toEqual([
    `user||${noticePrompt}`,
    `assistant|final_answer|${noticeAnswer}`,
    `user||Claude Code automatic notice:\n${noticeText}`,
    `assistant|final_answer|${noticeReply}`
  ])
  expect(pageTexts(playhouse, activePageID).some(text => text.includes(noticeText)), "Claude Code's notice is never filed into a chat page.").toBe(false)
  expect(pageTexts(playhouse, activePageID)).toContain(noticeReply)
  expect(nudgeTurns(executable).length, 'The notice turn ran close-turn, so it gets no Playhouse nudge.').toBe(0)
  await attachScreenshot(page, CASE, 'standalone-chat-claude-code-notice-is-automatic')
})

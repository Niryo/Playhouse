import { existsSync, writeFileSync } from 'node:fs'
import { randomUUID } from 'node:crypto'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import {
  bubbleButton, bubbleCard, bubbleClose, chatElement, chatPages, chatPageTexts, chatSidebar, historyTexts, parallelBubbles, placeholder,
  sendInParallelFromChat, valueOf
} from './support/chat'
import { expect, test } from './support/playhouse'

/**
 * A parallel bubble can't close while it answers (ParallelChatBubblesView's disabled close and
 * `chat bubble close`'s invalid_transition), then closes once answered.
 *
 * Every step is the native one: Send in parallel is the chat composer's in Electron as natively,
 * and the refusals are the CLI's. The native case reads the returned page through a private
 * restart service's CLI; here the profile's own daemon reads it.
 */

const CASE = 'test_parallel_chat_bubble_close_refused_while_generating'
const saladPrompt = 'Suggest a quick salad lunch.'
const saladAnswer = 'A Greek salad takes ten minutes.'

// case-contract: test_parallel_chat_bubble_close_refused_while_generating | A parallel bubble cannot close while it is still answering: chat bubble close is invalid_transition, and in the app the bubble's close button is disabled while its spinner shows, so the bubble, its placeholder and its unfinished page stay where they are, and the chat lists no new page; once the answer arrives the same close succeeds. An unknown bubble is not_found, and a parallel send without a message is invalid_argument and opens no bubble. The close check reads Playhouse's own turn reservation, so one representative provider (Claude) covers the case.
test('test_parallel_chat_bubble_close_refused_while_generating', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-parallel-refused')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await page.getByTestId('chat-sidebar-button').click()
  await expect(chatSidebar(page)).toBeVisible({ timeout: 10_000 })
  const chatID: string = playhouse.cli('chat', 'open').id

  // An empty composer offers no parallel send, and the CLI refuses an empty one.
  const parallel = chatElement(page, 'composer-send-in-parallel-button')
  await expect(parallel).toBeVisible({ timeout: 10_000 })
  await expect(parallel, 'Send in parallel needs a message.').toBeDisabled()
  const empty = playhouse.cliFailure('chat', 'bubble', 'send', '--message', '   ')
  expect(empty.status).toBe(2)
  expect(empty.code).toBe('invalid_argument')
  const unknown = playhouse.cliFailure('chat', 'bubble', 'close', randomUUID().toUpperCase())
  expect(unknown.status).toBe(3)
  expect(unknown.code).toBe('not_found')
  expect(parallelBubbles(playhouse)).toEqual([])
  await expect(page.getByTestId('parallel-chat-bubble'), 'No bubble opens.').toHaveCount(0)

  writeFileSync(executable + '.hold-parallel-salad-lunch', 'Hold the salad bubble.\n')
  await sendInParallelFromChat(page, saladPrompt)
  await expect.poll(() => existsSync(executable + '.parallel-salad-lunch-active'), { timeout: 30_000 }).toBe(true)
  const salad = bubbleButton(page, saladPrompt)
  await expect(salad).toBeVisible({ timeout: 10_000 })
  // The real bubble, with its close button, replaces the one shown while the send starts.
  const close = bubbleClose(page, saladPrompt)
  await expect(close).toBeAttached({ timeout: 15_000 })
  await expect(page.getByTestId('parallel-chat-bubble-progress').first()).toBeVisible()
  expect(await valueOf(salad)).toBe('Answering')
  await expect(close, 'The close button is disabled while the bubble answers.').toBeDisabled()
  await expect(salad, "A bubble that is still answering doesn't open yet.").toBeDisabled()
  // Clicking the disabled close does nothing (a disabled button takes no click).
  await close.click({ force: true })
  const bubbleID = parallelBubbles(playhouse)[0]?.id
  expect(bubbleID).toBeTruthy()
  const refused = playhouse.cliFailure('chat', 'bubble', 'close', bubbleID)
  expect(refused.status).toBe(1)
  expect(refused.code).toBe('invalid_transition')
  await expect(salad, 'The bubble stays.').toBeVisible()
  await expect(placeholder(page, saladPrompt), 'Its placeholder stays.').toBeAttached()
  await expect(page.getByRole('alertdialog', { name: 'Parallel page', exact: true }), 'The disabled close raises no refusal alert.').toHaveCount(0)
  expect(parallelBubbles(playhouse).map(bubble => bubble.id)).toEqual([bubbleID])
  expect(chatPages(playhouse), 'The chat lists no new page.').toEqual([])
  const prompt = await chatElement(page, 'model-prompt').boundingBox()
  const card = await placeholder(page, saladPrompt).boundingBox()
  expect(card!.y + card!.height).toBeLessThan(prompt!.y)
  await attachScreenshot(page, CASE, 'parallel-bubble-close-disabled-while-answering')
  await attachElementScreenshot(bubbleCard(page, saladPrompt), CASE, 'parallel-bubble-close-disabled-close-up')

  writeFileSync(executable + '.parallel-salad-lunch-release', '')
  await expect(close, 'The close button turns on once the bubble answers.').toBeEnabled({ timeout: 30_000 })
  await close.click()
  await expect(salad, 'The answered bubble closes.').toHaveCount(0, { timeout: 20_000 })
  await expect.poll(() => parallelBubbles(playhouse).length, { timeout: 20_000 }).toBe(0)
  await expect.poll(() => historyTexts(playhouse, chatID), { timeout: 20_000 }).toEqual([saladPrompt, saladAnswer])
  const returnedPages = chatPages(playhouse)
  expect(returnedPages.length).toBe(1)
  expect(chatPageTexts(playhouse, returnedPages[0].id)).toEqual([saladPrompt, saladAnswer])
})

import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { useDefaultParent } from './support/panels'
import { expect, test } from './support/playhouse'
import { selectMessageText, sendSideChatMessage, waitForSideChatBubble } from './support/sideChats'
import { openTask, ordinaryMessages, scrollView } from './support/transcript'
import { transcriptContains, transcriptMessage, waitForStableFrame } from './support/transcript-live'
import { scrollTranscriptUntilExists } from './support/transcript-tools'
import { createOpenCodeTask, openCodeTurns, useOpenCodeFixture, waitForOpenCodeTurn } from './support/transcript-opencode'
import { taskRecord } from './support/transcript-turns'

/**
 * OpenCode's question form, its code-mode permissions and its read-only side chat
 * (PlayhouseUITests+Cases36), with the same OpenCode fixture by name and the same fixture records.
 */

const composer = (page: Page) => page.getByTestId('message-composer')

/** sendFromComposer: types the message, then presses an enabled Send. */
async function sendFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await expect(scrollView(page), "The conversation's history has loaded.").not.toHaveAttribute('data-accessibility-value', 'Loading conversation history', { timeout: 15_000 })
  await composer(page).click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

const CASE = 'test_opencode_answers_questions_and_side_chat_stays_read_only'

// case-contract: test_opencode_answers_questions_and_side_chat_stays_read_only | A question OpenCode's question tool asks through its form is shown as a structured question and answered through the form with the chosen option or with the user's own text, and OpenCode answers with what it received. In code mode every permission OpenCode asks for is allowed once. A side chat forks the task's OpenCode session into its own session and runs read-only: its session denies edits and asks before every command, so an edit is refused by the rule and shell commands are rejected except the Playhouse CLI's board commands, and the task's own session, status and prompt are left unchanged. In the window the question appears with its choices, the chosen answer and OpenCode's reply show in the conversation, and the side chat's reply reports the read-only decisions.
test('test_opencode_answers_questions_and_side_chat_stays_read_only', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = useOpenCodeFixture(playhouse, 'opencode-fixture-ui-questions')
  useDefaultParent(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = createOpenCodeTask(playhouse, 'OpenCode questions', [playhouse.repository('primary')])
  await openTask(page, 'OpenCode questions')
  await sendFromComposer(page, '[[question]] Pick a color.')
  await expect(page.getByTestId('conversation-user-input-request'), "OpenCode's question appears in the conversation.").toBeVisible({ timeout: 20_000 })
  await expect(page.getByText('Which color should the fixture use?', { exact: true }).first()).toBeVisible({ timeout: 5_000 })
  expect(await transcriptContains(page, 'Playhouse denied it'), 'A question is not an approval Playhouse denied.').toBe(false)
  await expect(page.getByTestId('model-picker-menu')).toHaveAttribute('aria-label', /Fixture Fast/, { timeout: 15000 })
  await attachScreenshot(page, CASE, 'opencode-4-question')
  await page.getByTestId('ai-question-option-question-1-Blue').click()
  await expect(page.getByTestId('ai-question-option-question-1-Blue'), 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
  await page.getByTestId('submit-ai-answers-button').click()
  const asked = await waitForOpenCodeTurn(playhouse, page, executable, '[[question]]')
  expect(asked.formReply, 'The answer goes through OpenCode\'s form.').toEqual({ q0: 'Blue' })
  await expect(transcriptMessage(page, 'OpenCode fixture got the color Blue.'), "OpenCode's reply to the answer shows.").toBeVisible({ timeout: 15_000 })
  await attachScreenshot(page, CASE, 'opencode-5-question-answered')

  await sendFromComposer(page, '[[permissions]] Check permissions.')
  const allowed = await waitForOpenCodeTurn(playhouse, page, executable, 'Check permissions.')
  expect(allowed.permissionDecisions, 'In code mode every permission is allowed once.').toEqual({ shell: 'once', cli: 'once', edit: 'once' })

  // The side chat opens on the reply and runs in its own read-only OpenCode session.
  const before = taskRecord(playhouse, taskID)
  expect(before, 'The task reads before the side chat.').toBeTruthy()
  const history = playhouse.cli('conversation', 'history', taskID)
  expect(history, 'The history reads.').toBeTruthy()
  const reply = ordinaryMessages(history.messages as any[]).filter(message => message.role === 'assistant').at(-1)
  expect(reply?.id, 'The permissions turn has a reply.').toBeTruthy()
  const replyText = page.getByTestId(`assistant-message-${reply.id}`)
  expect(await scrollTranscriptUntilExists(page, replyText), 'The reply shows.').toBe(true)
  expect(await waitForStableFrame(replyText), 'The reply settles before its text is selected.').toBe(true)
  const selection = await selectMessageText(page, replyText)
  await waitForSideChatBubble(page, CASE, selection.bounds, 'opencode-side-chat-pill')
  const answer = await sendSideChatMessage(page, '[[permissions]] Can you edit?', 1, 'Permissions: shell=reject, cli=once, edit=reject.')
  await attachElementScreenshot(answer, CASE, 'opencode-6-side-chat-read-only')
  const side = openCodeTurns(executable).at(-1)
  expect(side, 'The side chat runs an OpenCode turn.').toBeTruthy()
  expect(side!.sessionId, "The side chat forks the task's session into its own.").not.toBe(before.openCodeSessionID)
  const sideRules: Record<string, string>[] = side!.permissions ?? []
  expect(sideRules, `The side chat's session denies edits: ${JSON.stringify(sideRules)}`).toContainEqual({ action: 'edit', resource: '*', effect: 'deny' })
  expect(sideRules, "The side chat's session asks before commands.").toContainEqual({ action: 'shell', resource: '*', effect: 'ask' })
  const after = taskRecord(playhouse, taskID)
  expect(after, 'The task reads after the side chat.').toBeTruthy()
  for (const field of ['status', 'openCodeSessionID', 'savedPrompt']) {
    expect(after[field], `The side chat leaves the task's ${field} alone.`).toEqual(before[field])
  }
})

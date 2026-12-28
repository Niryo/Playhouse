import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { chatID, chatScroll, chatSidebar, openChatSidebar } from './support/chatTurns'
import { useDefaultParent } from './support/panels'
import { expect, test, type Playhouse } from './support/playhouse'
import { clickStop } from './support/transcript'
import { relaunch } from './support/transcript-resume'
import { transcriptMessage } from './support/transcript-live'

/**
 * The standalone chat's question form and its Stop (PlayhouseUITests+Cases22): the chat's composer
 * (StandaloneChat.svelte, the task composer's ComposerState) sends, answers the saved question
 * the chat's transcript shows as its last row, and stops the turn that waits on it.
 */

const chatEl = (page: Page, testID: string) => chatSidebar(page).getByTestId(testID)

/** sendFromComposer in the chat: types the message once the history has loaded and presses Send. */
async function sendFromChat(page: Page, text: string) {
  const composer = chatEl(page, 'message-composer')
  await expect(composer, 'The chat shows its composer.').toBeVisible({ timeout: 15_000 })
  await expect(chatScroll(page), "The chat's history has loaded.").not.toHaveAttribute('data-accessibility-value', 'Loading conversation history', { timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(text)
  await expect(composer, 'The composer holds the typed message.').toHaveValue(text, { timeout: 5_000 })
  const send = chatEl(page, 'send-message-button')
  await expect(send, 'Send is enabled for the typed message.').toBeEnabled({ timeout: 5_000 })
  await send.click()
}

/** The chat runs on the named Codex fixture (codexFixtureExecutable) with the default parent set. */
function useCodexChat(playhouse: Playhouse, behavior: string): string {
  const executable = playhouse.codexFixture(behavior)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'codex')
  useDefaultParent(playhouse)
  return executable
}

const SAVED = 'test_standalone_chat_saved_question_controls'

// case-contract: test_standalone_chat_saved_question_controls | After the provider exits, a standalone chat accepts a saved answer. Pause dismisses a second saved question even with a draft, and sending the draft reaches the provider.
test('test_standalone_chat_saved_question_controls', async ({ playhouse }) => {
  test.setTimeout(180_000)
  useCodexChat(playhouse, 'restart-question-no-secret')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  await sendFromChat(page, 'Ask a restart-safe non-secret question.')
  await expect(chatEl(page, 'conversation-user-input-request'), "The provider's question shows in the chat.").toBeVisible({ timeout: 15_000 })

  // app.terminate(); relaunchApp(): the chat opens again on the same profile and daemon.
  ;({ app, page } = await relaunch(playhouse, app))
  await openChatSidebar(page)
  const form = chatEl(page, 'conversation-user-input-request')
  await expect(form, 'The saved question shows again after the relaunch.').toBeVisible({ timeout: 15_000 })
  const submit = chatEl(page, 'submit-ai-answers-button')
  await expect(submit, 'Blank answers must not be submitted.').toBeDisabled()
  await chatEl(page, 'ai-question-option-color-Blue').click()
  await expect(chatEl(page, 'ai-question-option-color-Blue'), 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
  await expect(submit, 'A chosen option enables Submit.').toBeEnabled({ timeout: 5_000 })
  await attachScreenshot(page, SAVED, 'Answer restored question')
  await submit.click()
  await expect(transcriptMessage(page, 'Recovered answer: Blue; no secret was required.'),
    'The saved answer reaches the provider, which answers with it.').toBeVisible({ timeout: 20_000 })
  await expect(form, 'The answered question leaves the chat.').toHaveCount(0, { timeout: 10_000 })
  await attachScreenshot(page, SAVED, 'Saved answer applied')

  await sendFromChat(page, 'Ask a second restart-safe structured question.')
  await expect(chatEl(page, 'ai-question-answer-token'), 'The second question asks for its token.').toBeVisible({ timeout: 15_000 })
  const editor = chatEl(page, 'message-composer')
  await editor.click()
  await page.keyboard.type('Proceed without it.')
  const pause = chatEl(page, 'pause-response-button')
  await expect(pause, 'Pause stays available with a draft while a question waits.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, SAVED, 'Pause with draft and saved question')
  await attachElementScreenshot(pause, SAVED, 'Pause remains available')
  await pause.click()
  await expect(form, 'Pause dismisses the saved question.').toHaveCount(0, { timeout: 10_000 })
  const send = chatEl(page, 'send-message-button')
  await expect(send, 'Send replaces Pause for the draft.').toBeEnabled({ timeout: 5_000 })
  await send.click()
  await expect(transcriptMessage(page, 'Proceed without it.'), 'The draft is sent as the next message.').toBeVisible({ timeout: 10_000 })
  await expect(transcriptMessage(page, 'Follow-up after private recovery.'), 'The draft reaches the provider.').toBeVisible({ timeout: 15_000 })
  await attachScreenshot(page, SAVED, 'Draft delivered after dismissal')
})

const STOPPED = 'test_standalone_chat_stop_dismisses_question'

// case-contract: test_standalone_chat_stop_dismisses_question | Stopping a standalone chat while a question waits dismisses the saved question. Send replaces Stop without Play and the exact typed follow-up reaches a new provider turn.
test('test_standalone_chat_stop_dismisses_question', async ({ playhouse }) => {
  test.setTimeout(150_000)
  useCodexChat(playhouse, 'question-isolation-plan-slow')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  await expect(chatSidebar(page), 'The Chat entry opens the standalone chat.').toBeVisible({ timeout: 10_000 })
  const chat = chatID(playhouse)
  expect(chat, 'chat open returns the chat.').toBeTruthy()
  await sendFromChat(page, 'Ask before proceeding.')
  const title = chatEl(page, 'ai-question-form-title')
  await expect(title, "The provider's question shows in the chat.").toBeVisible({ timeout: 15_000 })
  const stop = chatEl(page, 'pause-response-button')
  await expect(stop, 'Stop is offered while the question waits.').toBeEnabled({ timeout: 5_000 })
  await clickStop(stop)
  await expect(title, 'Stop dismisses the saved question.').toHaveCount(0, { timeout: 15_000 })
  await expect(chatEl(page, 'continue-response-button'), 'Stop leaves no Play button.').toHaveCount(0)
  const editor = chatEl(page, 'message-composer')
  await editor.click()
  await page.keyboard.type('Use a different approach.')
  const send = chatEl(page, 'send-message-button')
  await expect(send, 'Send replaces Stop for the typed follow-up.').toBeEnabled({ timeout: 5_000 })
  await attachScreenshot(page, STOPPED, 'Standalone chat after stopping a question')
  await attachElementScreenshot(send, STOPPED, 'Send available after stopping a question')
  await send.click()
  await expect(chatScroll(page).locator('[data-testid^="user-message-"][aria-label="Use a different approach."]'), 'The exact typed follow-up is sent.').toBeVisible({ timeout: 10_000 })
  await expect(title, 'The follow-up starts a new provider turn, which asks again.').toBeVisible({ timeout: 15_000 })
  await attachScreenshot(page, STOPPED, 'Standalone follow-up delivered')
  playhouse.cli('conversation', 'stop', chat)
  await expect(title, "The CLI's stop dismisses the new question too.").toHaveCount(0, { timeout: 15_000 })
})

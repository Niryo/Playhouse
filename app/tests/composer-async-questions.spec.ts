import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card, dragToDone, expectTaskIn } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { clickStop, expectInlineQuestionForm, openTask, returnToBoard, revealWholeTranscript } from './support/transcript'
import { conversationState, revealInConversation, scrollTranscriptUntilExists, writeConversationState } from './support/transcript-history'
import { noTurnIsRunning, replyContaining, transcriptContains, transcriptMessage } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'
import { activityDetails, disclosure, expandActivityDetails } from './support/transcript-tools'
import { taskRecord, taskStatus, userMessageContaining } from './support/transcript-turns'

/**
 * Questions, Codex's asynchronous questions and outcome reports (PlayhouseUITests+Cases13/22/23/37):
 * a Claude question raised during a private outcome nudge, a Codex non-blocking question, Codex
 * async agentMessage questions answered as follow-ups (live, queued and retried, skipped by a later
 * message, handed to Claude after a provider switch), a Claude answer around its outcome report, a
 * misplaced pending question repaired into its owner, and a Codex-started Goal turn.
 *
 * The question form (ConversationUserInputForm) renders inline, as the transcript's last row. Codex's async questions answer through their transcript card
 * (AsyncQuestionCard: async-question-<id>, its options, answer fields and Send answers), with the
 * native identifiers.
 */

const el = (page: Page, id: string) => page.getByTestId(id)
const questionForm = (page: Page) => el(page, 'conversation-user-input-request')
const composer = (page: Page) => el(page, 'message-composer')
/** The composer's whole text: its accessibility value (CodeMirror renders only nearby lines). */
const composerText = async (page: Page) => (await composer(page).getAttribute('data-accessibility-value')) ?? ''
const providerMenu = (page: Page) => el(page, 'conversation-provider-menu')
/** An element's label and value together (the native label/value reads). */
const labelAndValue = async (locator: Locator) =>
  (await locator.count()) ? `${(await locator.first().getAttribute('aria-label')) ?? ''} ${(await locator.first().getAttribute('data-accessibility-value')) ?? ''} ${(await locator.first().textContent()) ?? ''}` : ''
const sleep = (milliseconds: number) => new Promise(resolve => setTimeout(resolve, milliseconds))

/** Sends from the composer once Send reads Send message (no turn running), as sendFromComposer. */
async function sendFromComposer(page: Page, text: string) {
  const box = composer(page)
  await expect(box).toBeVisible({ timeout: 15_000 })
  const send = el(page, 'send-message-button')
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 15_000 })
  await box.click()
  await page.keyboard.type(text)
  await expect(box).toHaveText(text)
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await send.click()
}

/** setPlanMode: the Plan button turns plan mode on or off. */
async function setPlanMode(page: Page, on: boolean) {
  const plan = el(page, 'conversation-plan-button')
  await expect(plan, 'The composer should show its Plan button.').toBeVisible({ timeout: 10_000 })
  const wanted = on ? 'On' : 'Off'
  if ((await plan.getAttribute('data-accessibility-value')) !== wanted) await plan.click()
  await expect(plan, `The Plan button should turn plan mode ${on ? 'on' : 'off'}.`).toHaveAttribute('data-accessibility-value', wanted, { timeout: 5_000 })
}

/** selectQuestionOption: the option settles in view, is clicked and reports itself selected. */
async function selectQuestionOption(option: Locator, name: string) {
  await expect(option, `Question option is missing: ${name}`).toBeVisible({ timeout: 5_000 })
  await option.scrollIntoViewIfNeeded()
  await option.click()
  await expect(option, `Clicking the question option should select it: ${name}`).toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
}

/** typeIntoField: focuses a question's text field (TextField wraps its input) and types. */
async function typeIntoField(page: Page, id: string, text: string) {
  const input = el(page, id).locator('input')
  await expect(input, 'Text field is missing.').toBeVisible({ timeout: 5_000 })
  await input.click()
  await expect(input, 'Clicking the text field should focus it.').toBeFocused({ timeout: 2_000 })
  await page.keyboard.type(text)
}

/** A question's text shown in the window, as the native `app.staticTexts[text]`. */
const shownText = (page: Page, text: string) => page.getByText(text, { exact: true })

async function waitForStatus(playhouse: Playhouse, taskID: string, status: string, timeout = 30_000, message?: string) {
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout, message }).toBe(status)
}

async function back(page: Page) {
  await el(page, 'back-to-board-button').click()
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
}

const readJSON = (path: string): Record<string, any> => JSON.parse(readFileSync(path, 'utf8'))
const historyOf = (playhouse: Playhouse, taskID: string): Record<string, any> => playhouse.cli('conversation', 'history', taskID)
const messagesOf = (playhouse: Playhouse, taskID: string): Record<string, any>[] => historyOf(playhouse, taskID).messages ?? []
const answeredAsync = (playhouse: Playhouse, taskID: string): string[] => playhouse.cli('conversation', 'answered-async', taskID).itemIDs ?? []

const ASYNC_ID = 'item_playhouse_async_question'
const LATER_ID = 'item_playhouse_async_later_question'
const YES = 'Yes, update paired tests and run required verification'
const NO = 'No, leave tests and verification for later'

// MARK: Claude outcome reminder

const REMINDER = 'test_claude_outcome_reminder_rejects_user_questions'

// case-contract: test_claude_outcome_reminder_rejects_user_questions | A successful Claude turn with an unanswered AskUserQuestion stays In Progress without outcome nudges; after the user answers, the next successful turn receives a hidden CLI status nudge. The nudge cannot authorize a shell command. A question raised during that nudge is rejected through Claude's control protocol with completed, waiting-response, and keep-working instructions, which fails the private turn; the rejected question and the private rejection instructions stay out of the transcript, while a prompt that applied the user's answer is stored and shown as sent. Playhouse then stops driving the work and marks the task Blocked naming that reason.
test('test_claude_outcome_reminder_rejects_user_questions', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-outcome-reminder-question')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Claude reminder question', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Claude reminder question')
  await sendFromComposer(page, 'Finish while a structured question remains pending.')
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  // The question flips the task to Waiting Response at once; the turn then ends with no
  // outcome and restores In Progress so the outcome reminder decides. Read the settled state.
  await waitForStatus(playhouse, taskID, 'In Progress', 10_000, 'A successful turn with a pending question should settle back in In Progress.')
  expect(historyOf(playhouse, taskID).pendingUserInputRequest).toBeTruthy()
  const pendingTurns: Record<string, any>[] = readJSON(executable + '.history').turns
  expect(pendingTurns).toHaveLength(1)
  expect(pendingTurns.some(turn => String(turn.userText ?? '').includes('Playhouse internal outcome nudge:')),
    'A successful turn with a pending question must not receive outcome nudges.').toBe(false)
  await selectQuestionOption(el(page, 'ai-question-option-question-1-Blue'), 'ai-question-option-question-1-Blue')
  await el(page, 'submit-ai-answers-button').click()
  // The answered turn already settled, so the answer arrives as a recovery turn.
  await expect(transcriptMessage(page, 'Recovered answer: Blue.')).toBeAttached({ timeout: 10_000 })
  await expect(questionForm(page)).toHaveCount(0, { timeout: 5_000 })
  await sendFromComposer(page, 'Continue after answering.')
  await expect.poll(() => taskStatus(playhouse, taskID), {
    timeout: 60_000, message: 'A failed private nudge should stop Playhouse driving and settle the task in Blocked.'
  }).toBe('Blocked')
  expect(String(taskRecord(playhouse, taskID).statusMessage ?? '').includes("couldn't run the private turn"),
    'The Blocked reason must name why Playhouse stopped driving the work.').toBe(true)

  const turns: Record<string, any>[] = readJSON(executable + '.history').turns
  const nudges = turns.filter(turn => String(turn.userText ?? '').includes('Playhouse internal outcome nudge:'))
  expect(nudges, 'Rejecting the question fails the private turn, so Playhouse stops driving the task.').toHaveLength(1)
  expect(nudges.every(turn => String(turn.userText ?? '').includes('task outcome command'))).toBe(true)
  expect(readFileSync(executable + '.private-tool', 'utf8')).toBe('deny')
  const rejections = readFileSync(executable + '.private-reminder-question-rejection', 'utf8').split('\n').filter(Boolean)
  expect(rejections).toHaveLength(1)
  expect(rejections.every(line => line.includes('completed') && line.includes('waiting-response') && line.includes('keep working in this turn'))).toBe(true)
  await expect(questionForm(page), 'Nudge questions must not become visible answer cards.').toHaveCount(0)
  await expect(shownText(page, 'Which color should I use?')).toHaveCount(0)
  // The recovery turn shows the prompt that carried the answer, as sent, and stores it once.
  expect(await transcriptContains(page, 'Question: Which color should I use?'), "The answer's prompt is shown as sent.").toBe(true)
  const reminderPrompts = messagesOf(playhouse, taskID).filter(message => message.role === 'user')
    .map(message => String(message.text ?? '')).filter(text => text.includes('Answer: Blue'))
  expect(reminderPrompts, 'The prompt that applied the answer is stored once.').toHaveLength(1)
  expect(reminderPrompts[0]?.includes('Question: Which color should I use?'), "The answer's prompt is stored as sent.").toBe(true)
  expect(await transcriptContains(page, 'This is a private Playhouse status nudge.'),
    "Claude's private rejection instructions must not appear in the visible transcript.").toBe(false)
  expect(await transcriptContains(page, 'Playhouse internal outcome nudge:')).toBe(false)
  await back(page)
  await expectTaskIn(page, 'Claude reminder question', 'Blocked')
  await attachScreenshot(page, REMINDER, 'Claude task Blocked after its private nudge question was rejected')
})

// MARK: Codex non-blocking question

const NONBLOCKING = 'test_codex_nonblocking_question_keeps_task_in_progress'

// case-contract: test_codex_nonblocking_question_keeps_task_in_progress | Non-blocking structured questions render inline, remain pending after switching to another conversation, and keep the task In Progress through fresh CLI/XPC history reconciliation after provider exit until answered. Free-text questions expose a selectable Other choice, select it when text is entered, keep it exclusive of listed answers, and deliver the free-text answer through CLI/XPC and visible UI. Answering resumes the provider turn without status nudges while its own pending question is still being resolved; the resumed turn returns to Waiting Response once the pending question clears, and the recovery prompt and response, including the secret answer, are stored and shown as sent.
test('test_codex_nonblocking_question_keeps_task_in_progress', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const primary = playhouse.repository('primary')
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Non-blocking question', '--prompt', fixtureTaskPrompt, '--root', primary).id
  playhouse.cli('task', 'create', '--title', 'Another non-blocking conversation', '--prompt', fixtureTaskPrompt, '--root', primary)
  const executable = playhouse.codexFixture('nonblocking-restart-question')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Non-blocking question')
  await sendFromComposer(page, 'Ask non-blocking questions.')
  await expect(el(page, 'ai-question-form-title')).toBeVisible({ timeout: 10_000 })
  await expect(questionForm(page), 'The non-blocking question should be inline, not presented in a modal.').toBeVisible()
  await expectInlineQuestionForm(page)
  expect(taskStatus(playhouse, taskID)).toBe('In Progress')
  await back(page)
  await expectTaskIn(page, 'Non-blocking question', 'In Progress')
  await openTask(page, 'Another non-blocking conversation')
  await expect(composer(page)).toBeVisible({ timeout: 5_000 })
  await back(page)
  await expectTaskIn(page, 'Non-blocking question', 'In Progress')
  await openTask(page, 'Non-blocking question')
  await expect(questionForm(page), 'Returning should restore the pending question inline.').toBeVisible({ timeout: 5_000 })
  expect(taskStatus(playhouse, taskID)).toBe('In Progress')
  await back(page)
  await expectTaskIn(page, 'Non-blocking question', 'In Progress')
  await openTask(page, 'Non-blocking question')
  await expect(questionForm(page)).toBeVisible({ timeout: 5_000 })
  const otherOption = el(page, 'ai-question-option-color-Other')
  await expect(otherOption, 'An allowed free-text answer must have an explicit Other radio choice.').toBeVisible()
  await expect(otherOption).toHaveAttribute('aria-label', 'Other')
  await otherOption.click()
  await expect(otherOption).toHaveAttribute('data-accessibility-value', 'selected')
  const blueOption = el(page, 'ai-question-option-color-Blue')
  await blueOption.click()
  await expect(blueOption, 'Selecting a listed choice must replace Other.').toHaveAttribute('data-accessibility-value', 'selected')
  await expect(otherOption).toHaveAttribute('data-accessibility-value', 'not selected')
  await typeIntoField(page, 'ai-question-other-color', 'Custom approach')
  await expect(otherOption, 'Typing an Other answer must select the Other choice.').toHaveAttribute('data-accessibility-value', 'selected')
  await expect(blueOption, 'Typing an Other answer must clear listed choices.').toHaveAttribute('data-accessibility-value', 'not selected')
  await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
  await attachElementScreenshot(questionForm(page), NONBLOCKING, 'Non-blocking question with an Other answer')
  writeFileSync(executable + '.turn-start-pause', '30')
  try {
    await el(page, 'submit-ai-answers-button').click()
    await expect.poll(() => existsSync(executable + '.turn-start-ready'), { timeout: 10_000 }).toBe(true)
    expect(taskStatus(playhouse, taskID), 'The resumed turn stays active until Codex finishes.').toBe('In Progress')
  } finally {
    rmSync(executable + '.turn-start-pause', { force: true })
    writeFileSync(executable + '.turn-start-release', '')
  }
  // The recovered turn and the prompt that carried its answers are shown as sent, as in CLI/XPC history.
  await expect(transcriptMessage(page, 'Answers received: Custom approach / fixture-secret.')).toBeAttached({ timeout: 10_000 })
  // The answer can render before the transcript reload that follows the turn brings in its prompt.
  await expect.poll(() => transcriptContains(page, 'Answer: Custom approach'), {
    timeout: 10_000, message: 'The prompt that carried the answers is shown as sent.'
  }).toBe(true)
  await waitForStatus(playhouse, taskID, 'Waiting Response', 20_000)
  const fixtureTurns: Record<string, any>[] = readJSON(executable + '.history').turns
  const reminders = fixtureTurns.filter(turn => String(turn.userMessage ?? '').includes('Playhouse internal outcome nudge:'))
  expect(reminders, 'A pending question still being resolved during the recovered turn must suppress private outcome reminders.').toHaveLength(0)
  expect(await transcriptContains(page, 'Playhouse internal outcome nudge:')).toBe(false)
  await expect(questionForm(page)).toHaveCount(0)
  await attachScreenshot(page, NONBLOCKING, 'Recovered non-blocking answer and its prompt shown as sent')
  await back(page)
  await expectTaskIn(page, 'Non-blocking question', 'Waiting Response')
})

// MARK: Codex async questions

/** An async question card (async-question-<id>) and its parts. */
const asyncCard = (page: Page, id: string) => el(page, `async-question-${id}`)
const asyncSubmit = (page: Page, id: string) => el(page, `submit-async-questions-${id}`)
/** A card's state text (Answered, Pending or Skipped), as the native `card.staticTexts[state]`. */
const cardState = (card: Locator, state: string) => card.getByText(state, { exact: true })
/** transcriptScan { card.exists && card.staticTexts[state].exists }: scrolls to the card and reads its state. */
async function cardShows(page: Page, card: Locator, state: string): Promise<boolean> {
  if (!(await scrollTranscriptUntilExists(page, card))) return false
  return (await cardState(card, state).count()) > 0
}
/** Focuses a card's text field (a TextField atom wraps its input) and types. */
async function typeIntoCardField(page: Page, field: Locator, text: string) {
  const input = field.locator('input')
  expect(await revealInConversation(page, field), "The card's field should scroll into view.").toBe(true)
  await input.click()
  await expect(input, 'Clicking the text field should focus it.').toBeFocused({ timeout: 2_000 })
  await page.keyboard.type(text)
}

const ASYNC = 'test_codex_async_questions_render_and_reply_as_followup'

// case-contract: test_codex_async_questions_render_and_reply_as_followup | Async agentMessage questions retain choices and a free-text prompt in live updates and fresh CLI/XPC history, retain accepted-turn model attribution during an active history reload, stay separate from later assistant text, and receive validated answers through the shared manager during and after an active turn. The UI shows inline answer cards instead of raw bullet text, blocks incomplete answers, preserves answered cards across reopening, and displays both submitted answers and responses. History and answers remain available before the goal reply. An answer explicitly submitted in Code after its Plan turn ends starts a fresh Codex turn in default mode.
test('test_codex_async_questions_render_and_reply_as_followup', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.cli('task', 'create', '--title', 'Async Codex question', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary'))
  const executable = playhouse.codexFixture('async-question')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Async Codex question')
  await setPlanMode(page, true)
  await sendFromComposer(page, 'Ask an async question.')

  const card = asyncCard(page, ASYNC_ID)
  await expect(card).toBeAttached({ timeout: 10_000 })
  const yesOption = el(page, `async-question-option-${ASYNC_ID}-0-0`)
  const noOption = el(page, `async-question-option-${ASYNC_ID}-0-1`)
  await expect(yesOption).toHaveAttribute('aria-label', YES)
  await expect(noOption).toHaveAttribute('aria-label', NO)
  await expect(el(page, `async-question-answer-${ASYNC_ID}-1`)).toBeAttached()
  await expect(el(page, `assistant-message-${ASYNC_ID}`), 'Structured choices should appear in an answer card instead of a Markdown bubble.').toHaveCount(0)
  await expect(asyncSubmit(page, ASYNC_ID)).toBeDisabled()
  await expect(transcriptMessage(page, 'I can continue while you decide.'),
    'The assistant message after the question must remain separate.').toBeAttached({ timeout: 10_000 })
  expect(existsSync(executable + '.question-ready'), 'The question fixture must still have an active turn.').toBe(true)
  await back(page)
  await openTask(page, 'Async Codex question')
  await expect(transcriptMessage(page, 'I can continue while you decide.'),
    'Reopening during the active turn must load Codex history, not only restore the pending question request.').toBeAttached({ timeout: 10_000 })
  await expect(page.locator('[data-testid^="assistant-provider-"]').filter({ hasText: /^\s*Codex · Luna\s*$/ }).first(),
    'The reopened active history message must retain its accepted-turn model label.').toBeAttached()
  await expect(card, 'The pending question remains visible after the active history reload.').toBeAttached()
  await expect(yesOption, 'No async option is chosen before the click.').toHaveAttribute('data-accessibility-value', 'not selected')
  await selectQuestionOption(yesOption, 'async Yes option')
  await expect(noOption, 'Choosing one async option leaves the other unselected.').toHaveAttribute('data-accessibility-value', 'not selected')
  await expect(asyncSubmit(page, ASYNC_ID), 'Every async question needs an answer before submission.').toBeDisabled()
  await typeIntoCardField(page, el(page, `async-question-answer-${ASYNC_ID}-1`), 'Keep the draft intact.')
  await composer(page).click()
  await page.keyboard.type('An unsent draft stays here.')
  await expect.poll(() => existsSync(executable + '.goal-held'), { timeout: 10_000, message: 'The goal reply must still be pending.' }).toBe(true)
  await expect(asyncSubmit(page, ASYNC_ID), 'Answers must be sendable before the goal reply.').toBeEnabled({ timeout: 10_000 })
  await asyncSubmit(page, ASYNC_ID).click()

  await expect.poll(() => transcriptContains(page, 'Additional detail: Keep the draft intact.'), {
    timeout: 10_000, message: 'The full two-answer reply must be sent.'
  }).toBe(true)
  // Playhouse names stored messages after its own turns, so find the steered answer by content.
  const response = replyContaining(page, `Answers received: Test and verify: ${YES}`)
  // Playhouse's outcome nudge can follow at once and push the reply out of the rendered rows.
  expect(await expect(response).toBeAttached({ timeout: 10_000 }).then(() => true, () => scrollTranscriptUntilExists(page, response)),
    'The steered answer should be in the transcript.').toBe(true)
  expect((await response.textContent()) ?? '').toContain(`Answers received: Test and verify: ${YES}`)
  expect((await response.textContent()) ?? '').toContain('Additional detail: Keep the draft intact.')
  expect(await cardShows(page, card, 'Answered'), 'The answered card should stay in the transcript.').toBe(true)
  expect(await composerText(page)).toBe('An unsent draft stays here.')
  const laterCard = asyncCard(page, LATER_ID)
  expect(await expect(laterCard).toBeAttached({ timeout: 10_000 }).then(() => true, () => scrollTranscriptUntilExists(page, laterCard)),
    'The later question should be in the transcript.').toBe(true)
  // The unsent draft shows Send in Stop's place while the turn runs, so wait on the runtime.
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000, message: 'The later answer must be submitted after the first turn completes.' }).toBe(true)
  // Later replies below the card can carry its field out of view; bring it back before typing.
  await typeIntoCardField(page, el(page, `async-question-answer-${LATER_ID}-0`), 'Finish after the turn.')
  await setPlanMode(page, false)
  await asyncSubmit(page, LATER_ID).click()
  // Stored replies carry Playhouse's own turn IDs, so match the reply by its answer.
  const completedResponse = replyContaining(page, 'Answers received: One more check: Finish after the turn.')
  await expect(completedResponse, 'A question answered after its original turn must refresh the visible conversation.').toBeAttached({ timeout: 10_000 })
  expect((await completedResponse.textContent()) ?? '').toContain('Answers received: One more check: Finish after the turn.')
  const turns: Record<string, any>[] = readJSON(executable + '.history').messages
  expect(turns.find(turn => turn.userMessage === 'Ask an async question.')?.conversationMode).toBe('plan')
  expect(turns.find(turn => turn.userMessage === 'One more check: Finish after the turn.')?.conversationMode).toBe('default')
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000 }).toBe(true)
  expect(await scrollTranscriptUntilExists(page, completedResponse) && await revealInConversation(page, completedResponse),
    'The Code-mode reply should be fully visible in the capture.').toBe(true)
  await attachScreenshot(page, ASYNC, 'Async question answered after switching to Code')
  expect(await composerText(page)).toBe('An unsent draft stays here.')
  await back(page)
  await openTask(page, 'Async Codex question')
  await revealWholeTranscript(page)
  // Earlier rows render only near the viewport, so each card is found by scanning the transcript.
  expect(await cardShows(page, card, 'Answered'), 'The first question must stay answered after reopening.').toBe(true)
  expect(await cardShows(page, laterCard, 'Answered'), 'The later question must stay answered after reopening.').toBe(true)
  await expect.poll(() => composerText(page), { timeout: 5_000 }).toBe('An unsent draft stays here.')
})

// MARK: Queued async answer

const QUEUED = 'test_codex_async_question_queued_answer_retries'

// case-contract: test_codex_async_question_queued_answer_retries | An async question answered after its turn ends stays Pending when the first follow-up fails, rejects duplicate answers across fresh CLI/XPC connections, and becomes Answered only after an explicit queued retry succeeds. The paired UI keeps the card and queue action visible across reopening and then displays the delivered response. A fresh `conversation answered-async` read lists no answered questions while the answer is pending and lists the question once it is delivered. The failed answer is not kept in the conversation as a sent message, and the retry sends it exactly once. The first attempt and retry both start in Plan, and the queued answer retains Plan across reopening and a subsequent composer mode change. When a legacy queue entry lacks the mode, retry recovers Plan from the originating question's turn.
test('test_codex_async_question_queued_answer_retries', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Queued async question', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary')).id
  const executable = playhouse.codexFixture('async-question-queued')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Queued async question')
  await setPlanMode(page, true)
  await sendFromComposer(page, 'Ask a queued async question.')
  const card = asyncCard(page, ASYNC_ID)
  await expect(card).toBeAttached({ timeout: 10_000 })
  await waitForStatus(playhouse, taskID, 'Waiting Response', 10_000, 'The first turn must finish before queueing the answer.')
  writeFileSync(executable + '.fail-next-turn-start', '')
  // The transcript reloads as the turn ends, so wait for the option to settle and confirm the
  // click chose it; a click that lands on the neighbouring option would queue the wrong answer.
  await selectQuestionOption(el(page, `async-question-option-${ASYNC_ID}-0-0`), `async-question-option-${ASYNC_ID}-0-0`)
  await typeIntoCardField(page, el(page, `async-question-answer-${ASYNC_ID}-1`), 'Retry this answer.')
  await asyncSubmit(page, ASYNC_ID).click()
  await expect(cardState(card, 'Pending')).toBeAttached({ timeout: 10_000 })
  const queueItem = (): Record<string, any> | undefined => (playhouse.cli('conversation', 'queue-list', taskID) as Record<string, any>[])[0]
  // The queued answer is dispatched at once; the failed turn start leaves it needing action.
  await expect.poll(() => queueItem()?.state, { timeout: 10_000, message: 'The failed dispatch leaves the answer needing action.' }).toBe('needsAction')
  const queued = queueItem()
  expect(queued?.asyncQuestionItemID).toBe(ASYNC_ID)
  const queuedID: string = queued!.id
  expect(queued!.asyncAnswerMode).toBe('plan')
  expect(readFileSync(executable + '.rejected-turn-mode', 'utf8')).toBe('plan')
  expect(answeredAsync(playhouse, taskID), 'A pending async answer is not answered yet.').toEqual([])
  const queuedReply = `Test and verify: ${YES}\nAdditional detail: Retry this answer.`
  expect(messagesOf(playhouse, taskID).some(message => message.role === 'user' && message.text === queuedReply),
    "The answer stays in the queue as needs-action, so the conversation doesn't show it as sent.").toBe(false)
  await back(page)
  await openTask(page, 'Queued async question')
  await expect.poll(() => cardShows(page, card, 'Pending'), { timeout: 10_000, message: 'The answered question stays Pending after reopening.' }).toBe(true)
  // The answer's text stays on its card and queued row; only a sent bubble would claim it reached Codex.
  const sentAnswerBubbles = page.locator('[data-testid^="user-message-"]').filter({ hasText: 'Additional detail: Retry this answer.' })
  await expect(sentAnswerBubbles, 'The pending answer is not shown as a sent message.').toHaveCount(0)
  const retry = el(page, `retry-queued-message-${queuedID}`)
  await expect(retry).toBeVisible({ timeout: 5_000 })
  // The scans end at the bottom; bring the Pending card back into view for the screenshot.
  expect(await scrollTranscriptUntilExists(page, card) && await card.isVisible(), 'The Pending card can be shown beside its retry action.').toBe(true)
  await attachScreenshot(page, QUEUED, 'Queued async answer pending with its retry action')
  await setPlanMode(page, false)
  const rejectedMode = executable + '.rejected-turn-mode'
  rmSync(rejectedMode)
  writeFileSync(executable + '.fail-next-turn-start', '')
  await retry.click()
  await expect.poll(() => existsSync(rejectedMode), { timeout: 10_000 }).toBe(true)
  expect(readFileSync(rejectedMode, 'utf8')).toBe('plan')
  await expect.poll(() => queueItem()?.state, { timeout: 10_000 }).toBe('needsAction')

  const state = conversationState(playhouse, taskID)
  const entry = state.queuedMessages[0]
  expect(entry.id).toBe(queuedID)
  expect(entry.asyncAnswerMode).toBe('plan')
  delete entry.asyncAnswerMode
  writeConversationState(playhouse, taskID, state)
  await expect(retry).toBeVisible({ timeout: 5_000 })
  await retry.click()
  // Playhouse names stored messages after its own turns, so find the answer by content.
  const response = replyContaining(page, 'Answers received: Test and verify')
  await expect(response).toBeAttached({ timeout: 10_000 })
  expect((await response.textContent()) ?? '').toContain(`Answers received: Test and verify: ${YES}`)
  expect((await response.textContent()) ?? '').toContain('Additional detail: Retry this answer.')
  // The response and the outcome nudge can push the card out of the lazy viewport, so scan for it.
  await expect.poll(() => cardShows(page, card, 'Answered'), {
    timeout: 10_000, message: 'The queued answer should settle as Answered after its response appears.'
  }).toBe(true)
  expect(answeredAsync(playhouse, taskID), 'The delivered async answer should be recorded as answered.').toEqual([ASYNC_ID])
  expect(await scrollTranscriptUntilExists(page, sentAnswerBubbles.first()), 'The retried answer shows as sent.').toBe(true)
  expect(await sentAnswerBubbles.count(), 'The retried answer shows as sent once, not twice.').toBeLessThanOrEqual(1)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000 }).toBe(true)
  expect(await scrollTranscriptUntilExists(page, card) && await revealInConversation(page, card),
    'The Answered card should be fully visible in the capture.').toBe(true)
  await attachScreenshot(page, QUEUED, 'Queued async answer delivered once and answered')
  const turns: Record<string, any>[] = readJSON(executable + '.history').messages
  expect(turns.find(turn => turn.userMessage === queuedReply)?.conversationMode).toBe('plan')
  expect(messagesOf(playhouse, taskID).filter(message => message.role === 'user' && message.text === queuedReply),
    'The retried answer is sent once.').toHaveLength(1)
})

// MARK: Skipped async question

const SKIPPED = 'test_codex_async_question_skipped_after_later_message'

// case-contract: test_codex_async_question_skipped_after_later_message | When Codex leaves two separate async questions open, answering one through CLI/XPC leaves the other open: it is not marked skipped and still takes an answer (a blank answer is refused only as blank). Once the user sends a later message of their own, the remaining question is skipped: the transcript keeps its question text, answering it is rejected as an invalid transition naming it skipped, it is not recorded as answered, and the refused answer adds no message and never reaches Codex. The window keeps the remaining card answerable after the first answer, then shows it marked Skipped with no answer choices, answer fields or Send answers button, also after reopening the task, while the answered card stays Answered.
test('test_codex_async_question_skipped_after_later_message', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Skipped async question', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary')).id
  const executable = playhouse.codexFixture('async-question-pair')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Skipped async question')
  await sendFromComposer(page, 'Ask two async questions.')
  const card = asyncCard(page, ASYNC_ID)
  const submit = asyncSubmit(page, ASYNC_ID)
  const laterCard = asyncCard(page, LATER_ID)
  await expect(card).toBeAttached({ timeout: 10_000 })
  expect(await expect(laterCard).toBeAttached({ timeout: 10_000 }).then(() => true, () => scrollTranscriptUntilExists(page, laterCard))).toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000, message: "The questions' turn ends." }).toBe(true)

  await typeIntoCardField(page, el(page, `async-question-answer-${LATER_ID}-0`), 'Finish later.')
  await asyncSubmit(page, LATER_ID).click()
  const laterResponse = replyContaining(page, 'Answers received: One more check: Finish later.')
  expect(await expect(laterResponse).toBeAttached({ timeout: 15_000 }).then(() => true, () => scrollTranscriptUntilExists(page, laterResponse)),
    'The first answer gets its reply.').toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000 }).toBe(true)
  expect(await cardShows(page, laterCard, 'Answered'), 'The answered card is marked Answered.').toBe(true)
  // The reply and the outcome nudge that follows it can push the first card far enough up
  // that it no longer renders, so find it as a reader scrolling back would.
  expect(await scrollTranscriptUntilExists(page, submit) && await revealInConversation(page, submit), 'Answering one question leaves the other answerable.').toBe(true)
  await expect(cardState(card, 'Skipped'), "Answering one question doesn't skip the other.").toHaveCount(0)
  const blank = playhouse.cliFailure('conversation', 'answer-async', taskID, ASYNC_ID, '--answer', ' ', '--answer', ' ')
  expect(blank.status).toBe(2)
  expect(blank.code).toBe('invalid_argument')
  expect(String(blank.message ?? '').includes('blank'), JSON.stringify(blank)).toBe(true)
  await attachElementScreenshot(card, SKIPPED, 'The other question stays open after one is answered')

  await expect(composer(page)).toBeVisible({ timeout: 10_000 })
  await sendFromComposer(page, 'Move on without that answer.')
  const response = replyContaining(page, 'Answers received: Move on without that answer.')
  expect(await expect(response).toBeAttached({ timeout: 15_000 }).then(() => true, () => scrollTranscriptUntilExists(page, response)),
    'The later message gets its reply.').toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000 }).toBe(true)

  const assertSkipped = async (context: string) => {
    expect(await cardShows(page, card, 'Skipped'), `The card is marked Skipped ${context}.`).toBe(true)
    await expect(card.getByText('Test and verify', { exact: true }), `A skipped card keeps its question ${context}.`).toBeAttached()
    await expect(submit, `A skipped card offers no Send answers button ${context}.`).toHaveCount(0)
    await expect(el(page, `async-question-option-${ASYNC_ID}-0-0`), `A skipped card offers no choices ${context}.`).toHaveCount(0)
    await expect(el(page, `async-question-other-${ASYNC_ID}-0`), `A skipped card offers no Other field ${context}.`).toHaveCount(0)
    await expect(el(page, `async-question-answer-${ASYNC_ID}-1`), `A skipped card offers no answer field ${context}.`).toHaveCount(0)
    expect(await cardShows(page, laterCard, 'Answered'), `The answered card stays Answered ${context}.`).toBe(true)
  }
  await assertSkipped('after the later message')
  await attachScreenshot(page, SKIPPED, 'A question skipped by a later message')
  expect(await scrollTranscriptUntilExists(page, card)).toBe(true)
  await attachElementScreenshot(card, SKIPPED, 'The skipped question card')

  const refused = playhouse.cliFailure('conversation', 'answer-async', taskID, ASYNC_ID, '--answer', YES, '--answer', 'Too late.')
  expect(refused.status).toBe(1)
  expect(refused.code).toBe('invalid_transition')
  expect(String(refused.message ?? '').includes('skipped'), JSON.stringify(refused)).toBe(true)
  expect(answeredAsync(playhouse, taskID), 'A skipped question is not recorded as answered.').toEqual([LATER_ID])
  const codexTurns: Record<string, any>[] = readJSON(executable + '.history').messages ?? []
  expect(codexTurns.some(turn => String(turn.userMessage ?? '').includes('Too late.')), 'A refused answer never reaches Codex.').toBe(false)
  expect(await transcriptContains(page, 'Too late.'), 'A refused answer adds no message.').toBe(false)

  await back(page)
  await openTask(page, 'Skipped async question')
  await revealWholeTranscript(page)
  await assertSkipped('after reopening')
})

// MARK: Provider switch with a pending async question

const SWITCH = 'test_conversation_provider_switch_hands_pending_async_answer_to_new_provider'

// case-contract: test_conversation_provider_switch_hands_pending_async_answer_to_new_provider | With a Codex fixture turn ended on an unanswered non-blocking question and the task Waiting Response, switching to Claude succeeds, records a Claude divider and leaves the question unanswered and its card answerable. Answering it afterwards sends exactly one Claude turn whose prompt carries the Codex handoff with the question Codex asked and ends with a reply that names each question beside its answer; fresh history lists the question as answered, keeps the reply as a Claude user message without the handoff block, followed by Claude's response, and a second answer is rejected. The window shows the divider, then the card marked Answered with the reply and Claude's response.
test('test_conversation_provider_switch_hands_pending_async_answer_to_new_provider', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Switch with a pending question', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary')).id
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('async-question-queued')
  // Claude is installed, so the menu offers it as a provider rather than as Add Claude.
  const claude = playhouse.claudeFixture('claude-fixture-async-answer')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Switch with a pending question')
  await sendFromComposer(page, 'Ask a queued async question.')
  const card = asyncCard(page, ASYNC_ID)
  await expect(card).toBeAttached({ timeout: 10_000 })
  await waitForStatus(playhouse, taskID, 'Waiting Response', 10_000, 'The turn ends with its question unanswered.')
  await expect.poll(async () => await providerMenu(page).isEnabled() && (await labelAndValue(providerMenu(page))).includes('Codex'), {
    timeout: 10_000, message: 'The window offers the switch while the question waits.'
  }).toBe(true)
  await providerMenu(page).click()
  const claudeChoice = el(page, 'conversation-provider-claude')
  await expect(claudeChoice).toBeVisible({ timeout: 5_000 })
  await claudeChoice.click()
  await expect(el(page, 'provider-boundary-claude'), 'The switch goes through and shows its divider.').toBeAttached({ timeout: 10_000 })
  await expect.poll(() => labelAndValue(providerMenu(page)), { timeout: 10_000 }).toContain('Claude')
  await expect(el(page, 'codex-chat-error'), 'The switch is not refused.').toHaveCount(0)
  expect(taskRecord(playhouse, taskID).conversationProvider).toBe('claude')
  const noOption = el(page, `async-question-option-${ASYNC_ID}-0-1`)
  const detail = el(page, `async-question-answer-${ASYNC_ID}-1`)
  const submit = asyncSubmit(page, ASYNC_ID)
  expect(await scrollTranscriptUntilExists(page, submit) && await revealInConversation(page, submit), 'The question card stays answerable after the switch.').toBe(true)
  expect(await noOption.count() > 0 && await detail.count() > 0, 'The card keeps its choices and answer field.').toBe(true)
  await attachScreenshot(page, SWITCH, 'Switched to Claude with the Codex question still open')
  await attachElementScreenshot(card, SWITCH, 'The open question card after the switch')

  await selectQuestionOption(noOption, 'async No option')
  await typeIntoCardField(page, detail, 'Hand it to Claude.')
  await submit.click()
  const reply = `Test and verify: ${NO}\nAdditional detail: Hand it to Claude.`
  await expect.poll(() => transcriptContains(page, 'Additional detail: Hand it to Claude.'), { timeout: 15_000, message: 'The reply is sent.' }).toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 20_000, message: "Claude's turn finishes." }).toBe(true)
  expect(await cardShows(page, card, 'Answered'), 'The card is marked Answered.').toBe(true)
  await expect(submit, 'An answered card takes no second answer.').toHaveCount(0)
  const answerTurns = playhouse.claudeTurns(claude).map(turn => turn.userText).filter((text): text is string => !!text && text.endsWith(reply))
  expect(answerTurns, 'The answer is sent to Claude exactly once.').toHaveLength(1)
  const handoff = answerTurns[0]?.split('</playhouse-handoff-context>')[0] ?? ''
  expect(handoff.includes('<playhouse-handoff-context>') && handoff.includes('Test and verify'),
    'Claude receives the question Codex asked with the answer.').toBe(true)
  const history = historyOf(playhouse, taskID)
  expect(history.answeredAsyncQuestionIDs).toEqual([ASYNC_ID])
  const messages: Record<string, any>[] = history.messages ?? []
  const sentIndex = messages.findIndex(message => message.role === 'user' && message.text === reply)
  expect(sentIndex).toBeGreaterThanOrEqual(0)
  expect(messages[sentIndex]!.provider).toBe('claude')
  const claudeReply = messages.slice(sentIndex + 1).find(message => message.role === 'assistant' && message.provider === 'claude')
  expect(claudeReply, 'Claude answers after the reply.').toBeTruthy()
  const replyBubble = el(page, `assistant-message-${claudeReply!.id}`)
  expect(await expect(replyBubble).toBeAttached({ timeout: 10_000 }).then(() => true, () => scrollTranscriptUntilExists(page, replyBubble)),
    "Claude's response is shown.").toBe(true)
  expect(await transcriptContains(page, 'playhouse-handoff-context')).toBe(false)
  await attachScreenshot(page, SWITCH, "The answered question and Claude's response")
  // around: [card, replyBubble]: the card and the response both lie inside the transcript's scroll view.
  await attachElementScreenshot(el(page, 'conversation-scroll-view'), SWITCH, "The answered card beside Claude's response")
})

// MARK: Claude answer around its outcome report

const OUTCOME_RECOVERY_PROMPTS = 1

// case-contract: test_claude_answer_stays_final_around_outcome_report | Against the Claude Code protocol fixture, the answer Claude writes before running its Playhouse progress and outcome commands and the closing line it adds afterward form one final answer, not commentary, in the streamed final answer, fresh history, and transcript, and the reported outcome moves the task to Review. Text Claude writes before an ordinary tool stays commentary, and a turn that leaves every status nudge unanswered ends in Blocked. The fixture records the single private recovery prompt for each unreported turn; fresh history shows the nudge prompts and their replies. Switching to Codex hands off the whole Claude answer, excludes answered-turn commentary and private nudge prompts and replies including their redacted placeholders, and hands off only the last commentary from the turn that recorded no answer. A new Claude conversation with no explicit model pick dispatches to Sonnet and shows Sonnet as the picker default. The first Codex turn after switching receives the current todo snapshot outside the handoff history, which omits the old todo state.
test('test_claude_answer_stays_final_around_outcome_report', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const claudeExecutable = playhouse.claudeFixture('claude-fixture-ui')
  const codexExecutable = playhouse.codexFixture('success')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claudeExecutable
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codexExecutable
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Claude answer UI', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await openTask(page, 'Claude answer UI')
  await expect.poll(() => labelAndValue(el(page, 'model-picker-menu')), {
    timeout: 10_000, message: 'A new Claude conversation defaults the picker to the listed Sonnet release without an explicit pick.'
  }).toContain('Sonnet 5.5')
  const story = 'BISCUIT-7 waited by the gate every evening. One night the boy finally came home.'
  // Transcript messages are labeled groups.
  const visibleTexts = (text: string) => page.locator(`[role="group"][aria-label*=${JSON.stringify(text)}]`)
  // The live turn shows every message inline; only once the turn settles does
  // the transcript collapse commentary into Worked for.
  const waitForSettledTurn = async () => {
    await expect.poll(async () => await el(page, 'codex-worked-duration').count() > 0
      && ((await disclosure(page).last().textContent()) ?? '').trim().startsWith('Worked for')
      && await el(page, 'pause-response-button').count() === 0, {
      timeout: 20_000, message: 'The turn should settle into its Worked for summary.'
    }).toBe(true)
  }

  await sendFromComposer(page, 'Tell me a very short dog story.')
  await waitForStatus(playhouse, taskID, 'Review', 20_000, "Claude's reported outcome should move the task to Review.")
  await waitForSettledTurn()
  const firstTurnArguments = playhouse.claudeTurns(claudeExecutable)[0]?.arguments ?? []
  const modelIndex = firstTurnArguments.indexOf('--model')
  expect(modelIndex).toBeGreaterThanOrEqual(0)
  expect(firstTurnArguments[modelIndex + 1], 'Sending without an explicit pick should dispatch to the Sonnet release the picker shows.').toBe('claude-sonnet-5-5')
  // Settling re-renders the transcript (commentary folds into Worked for), so the answer can briefly be mid-layout.
  await expect(visibleTexts(story).first(), 'The story should be the visible answer, not collapsed commentary.').toBeAttached({ timeout: 5_000 })
  await expect(visibleTexts('The story is above.').first(), 'The closing line belongs to the same answer.').toBeAttached({ timeout: 5_000 })
  expect(await expandActivityDetails(page), 'Worked for should expand.').toBe(true)
  await expect(activityDetails(page), 'Worked for should expand.').toBeVisible({ timeout: 5_000 })
  expect(await activityDetails(page).getByText(story).count() + await activityDetails(page).locator(`[aria-label*=${JSON.stringify(story)}]`).count(),
    'The story must not be inside Worked for.').toBe(0)
  await disclosure(page).last().click()

  playhouse.cli('task', 'todo', 'add', taskID, '--title', 'Review before switch')
  await sendFromComposer(page, 'Please inspect the workspace.')
  await expect(visibleTexts('Inspection done: the workspace is ready.').first()).toBeAttached({ timeout: 20_000 })
  await waitForStatus(playhouse, taskID, 'Blocked', 60_000, 'A turn that leaves every status nudge unanswered should settle in Blocked.')
  await waitForSettledTurn()
  await expect(visibleTexts("I'll inspect the workspace first."), 'Text before an ordinary tool stays collapsed commentary.').toHaveCount(0)

  await sendFromComposer(page, 'Start the checks.')
  await expect(visibleTexts('Start the checks.').first()).toBeAttached({ timeout: 10_000 })
  await expect(el(page, 'pause-response-button'), 'The commentary-only turn should finish.').toHaveCount(0, { timeout: 20_000 })

  playhouse.cli('task', 'todo', 'start', taskID, '1')
  await expect(providerMenu(page), 'The provider menu is enabled once the turn settles.').toBeEnabled({ timeout: 10_000 })
  await providerMenu(page).click()
  const codexChoice = el(page, 'conversation-provider-codex')
  await expect(codexChoice).toBeVisible({ timeout: 5_000 })
  await codexChoice.click()
  await expect(el(page, 'provider-boundary-codex'), 'The switch shows a provider boundary.').toBeAttached({ timeout: 10_000 })
  await sendFromComposer(page, 'Continue the story.')
  await expect.poll(() => transcriptContains(page, 'Answers received: Blue / fixture-secret.'), {
    timeout: 20_000, message: 'The Codex turn should complete.'
  }).toBe(true)
  const claudeTurns = playhouse.claudeTurns(claudeExecutable)
  const nudgeTurns = claudeTurns.filter(turn => String(turn.userText ?? '').toLowerCase().includes('playhouse internal outcome nudge:'))
  expect(nudgeTurns, 'Each no-outcome turn should receive exactly one private recovery prompt.').toHaveLength(2 * OUTCOME_RECOVERY_PROMPTS)
  const visibleMessages = messagesOf(playhouse, taskID)
  expect(visibleMessages.some(message => message.role === 'user' && String(message.text ?? '').toLowerCase().includes('playhouse internal outcome nudge:')),
    'Nudges Playhouse sent are shown in history.').toBe(true)
  expect(visibleMessages.some(message => String(message.text ?? '').toLowerCase().includes('private outcome reminder hidden'))).toBe(false)
  expect(visibleMessages.some(message => String(message.text ?? '').toLowerCase().includes('private outcome response hidden'))).toBe(false)
  const codexTurns: Record<string, any>[] = readJSON(codexExecutable + '.history').turns ?? []
  const handoff = codexTurns.map(turn => turn.userMessage).filter((text): text is string => typeof text === 'string')
    .filter(text => text.endsWith('Continue the story.')).pop()
  expect(handoff, "The Codex fixture should record this task's handoff turn.").toBeTruthy()
  const todoParts = handoff!.split('</playhouse-handoff-context>')
  expect(todoParts[0]?.includes('Review before switch') ?? true).toBe(false)
  expect(todoParts[todoParts.length - 1]?.includes('#1 [in_progress] "Review before switch"')).toBe(true)
  await expect(transcriptMessage(page, 'Continue the story.')).toBeAttached()
  expect(await transcriptContains(page, 'playhouse-todo-state')).toBe(false)
  expect(handoff!.includes(`Claude: ${story}\n\nThe story is above.`), `Codex must receive the whole Claude answer: ${handoff}`).toBe(true)
  expect(handoff!.includes('Claude: Inspection done: the workspace is ready.')).toBe(true)
  expect(handoff!.includes("I'll inspect the workspace first."), 'Commentary of an answered turn stays with the provider that produced it.').toBe(false)
  expect(handoff!.includes('Claude: Checks are running; results will follow.'), 'A turn without an answer hands off its last commentary.').toBe(true)
  expect(handoff!.includes('Starting the checks.'), "Only the unanswered turn's last commentary is handed off.").toBe(false)
  expect(handoff!.includes('Playhouse internal outcome nudge:'), 'Private status nudges must not cross provider boundaries.').toBe(false)
  expect(handoff!.includes('[Playhouse private outcome reminder hidden]'), 'Redacted reminder prompts must not cross provider boundaries.').toBe(false)
  expect(handoff!.includes('private outcome response hidden'), 'Redacted reminder replies must not enter handoff context.').toBe(false)
  await expect(visibleTexts('playhouse-handoff-context'), 'The handoff block stays hidden in the transcript.').toHaveCount(0)
  await attachScreenshot(page, 'test_claude_answer_stays_final_around_outcome_report', 'Claude answer handed off to Codex')

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Claude answer UI')
  await revealWholeTranscript(page)
  // Earlier turns render only near the viewport, so scroll to each row as a reader would.
  expect(await scrollTranscriptUntilExists(page, visibleTexts(story).first()), 'The saved Claude answer should persist across a relaunch.').toBe(true)
  expect(await scrollTranscriptUntilExists(page, el(page, 'provider-boundary-codex'))).toBe(true)
})

// MARK: Pending question repair

const REPAIR = 'test_pending_question_repair_restores_thread_owner'

// case-contract: test_pending_question_repair_restores_thread_owner | A misplaced pending question can be repaired through CLI/XPC only into its owning conversation. Repair rejects a wrong owner and a conflicting destination without mutation, applies both tasks' state atomically, preserves request identity and mode, clears only the misplaced source, and is retryable. Fresh history and the visible UI restore the question only on the original task; answering it clears pending state, and the recovery prompt and response are stored and shown as sent and survive reopening. Retrying an interrupted repair after the destination question was answered rejects the stale source without resurrecting the question.
test('test_pending_question_repair_restores_thread_owner', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const restartFixture = playhouse.codexFixture('restart-question')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = restartFixture
  const target: string = playhouse.cli('task', 'create', '--title', 'Repair original question', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary')).id
  const source: string = playhouse.cli('task', 'create', '--title', 'Repair misplaced question', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('secondary')).id
  const stranger: string = playhouse.cli('task', 'create', '--title', 'Repair wrong destination', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('alternate')).id
  expect(playhouse.cliFailure('conversation', 'send', target, '--message', 'Ask a restart-safe question.', '--mode', 'plan').status).toBe(1)
  const strangerFixture = playhouse.codexFixture('title-success')
  playhouse.cliWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: strangerFixture }, 'conversation', 'send', stranger, '--message', 'Start another real conversation.')
  const original: Record<string, any> = conversationState(playhouse, target)
  expect(original).toBeTruthy()
  const request: Record<string, any> = original.pendingUserInputRequest
  expect(request).toBeTruthy()
  delete original.pendingUserInputRequest
  writeConversationState(playhouse, target, original)
  const displaced = { version: 1, segments: [], turns: [], pendingUserInputRequest: request }
  writeConversationState(playhouse, source, displaced)
  const originalState = conversationState(playhouse, target)
  const misplacedState = conversationState(playhouse, source)
  const wrong = playhouse.cliFailure('conversation', 'repair-user-input', stranger, '--from-task', source)
  expect(wrong.status).toBe(1)
  expect(wrong.code).toBe('invalid_transition')
  expect(conversationState(playhouse, target)).toEqual(originalState)
  expect(conversationState(playhouse, source)).toEqual(misplacedState)
  original.pendingUserInputRequest = { ...request, id: 'a-different-pending-request' }
  writeConversationState(playhouse, target, original)
  const conflictState = conversationState(playhouse, target)
  expect(playhouse.cliFailure('conversation', 'repair-user-input', target, '--from-task', source).status).toBe(1)
  expect(conversationState(playhouse, target)).toEqual(conflictState)
  expect(conversationState(playhouse, source), "A rejected repair leaves both tasks' state untouched.").toEqual(misplacedState)
  delete original.pendingUserInputRequest
  writeConversationState(playhouse, target, original)
  const repaired = playhouse.cli('conversation', 'repair-user-input', target, '--from-task', source)
  expect(repaired.id).toBe(request.id)
  expect(repaired.mode).toBe('plan')
  expect(conversationState(playhouse, source)?.pendingUserInputRequest).toBeUndefined()
  const repairedTarget = conversationState(playhouse, target)
  expect(repairedTarget.pendingUserInputRequest?.id).toBe(request.id)
  const receipts: Record<string, any>[] = repairedTarget.userInputRepairs ?? []
  expect(receipts, 'The destination records a receipt of the repair in the same transaction.').toHaveLength(1)
  expect(receipts[0]?.sourceTaskID).toBe(source.toUpperCase())
  expect(existsSync(join(playhouse.dataDirectory, 'conversation-transcripts')),
    'Repairs no longer write JSON transcript backups; SQLite applies both tasks atomically.').toBe(false)
  playhouse.cli('conversation', 'repair-user-input', target, '--from-task', source)
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Repair misplaced question')
  await expect(questionForm(page)).toHaveCount(0)
  await returnToBoard(page)
  await openTask(page, 'Repair original question')
  await expect(el(page, 'ai-question-form-title')).toBeVisible({ timeout: 10_000 })
  await expect(questionForm(page).getByText('Which color should I use?', { exact: true })).toBeVisible()
  await attachElementScreenshot(questionForm(page), REPAIR, 'Repaired question restored on its original task')
  await selectQuestionOption(el(page, 'ai-question-option-color-Green'), 'ai-question-option-color-Green')
  await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
  await el(page, 'submit-ai-answers-button').click()
  const recoveryAnswer = 'Recovered answer: Green; private token fixture-secret was applied.'
  await expect(transcriptMessage(page, recoveryAnswer)).toBeAttached({ timeout: 15_000 })
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Repair original question')
  await expect(el(page, 'ai-question-form-title')).toHaveCount(0)
  await expect(transcriptMessage(page, recoveryAnswer), 'The recovery response is stored and shown as sent.').toBeAttached({ timeout: 10_000 })
  expect(await transcriptContains(page, 'Continue this conversation by applying'), 'The prompt that carried the answers is shown as sent.').toBe(true)
  await attachScreenshot(page, REPAIR, 'Recovery prompt and response shown after reopening')
  expect(JSON.stringify(historyOf(playhouse, target))).toContain('Answer: fixture-secret')
  writeConversationState(playhouse, source, displaced)
  expect(playhouse.cliFailure('conversation', 'repair-user-input', target, '--from-task', source).status).toBe(1)
  expect(conversationState(playhouse, target)?.pendingUserInputRequest).toBeUndefined()
})

// MARK: Codex-started Goal turn

const GOAL = 'test_codex_self_started_goal_turn_runs_as_the_tasks_turn'

/** moveTaskToDone: drags the card to the Done drawer and waits for the stored Done. */
async function moveTaskToDone(page: Page, playhouse: Playhouse, title: string, taskID: string) {
  const source = card(page, title)
  await expect(source).toBeVisible({ timeout: 5_000 })
  await source.scrollIntoViewIfNeeded()
  await dragToDone(page, source)
  await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 15_000, message: `Dropping ${title} on the Done target should persist its Done status.` }).toBe('Done')
}

// Only Codex starts turns of its own: a Claude goal continues inside the turn Playhouse
// sent, so this case covers the Codex path alone (see ConversationSelfStartedTurns.swift).
// The window is open on the task throughout; the CLI case covers the same with no window.
// case-contract: test_codex_self_started_goal_turn_runs_as_the_tasks_turn | When a Codex turn reports waiting-response and ends and Codex at once starts the thread's next turn on its own (a Goal's work turn, which no send asked for), the earlier turn's outcome is superseded: the send returns with the task still In Progress and no status message, and no private outcome nudge is sent. While that turn runs the task stays In Progress across fresh CLI reads, a progress report is accepted and shows on the task (and on its board card, which shows the agent running), and the turn's commentary is in the conversation history. When it ends, the task follows the outcome reported during it (completed moves it to Review, which persists across fresh reads). A Codex-started turn that ends with no outcome as Codex starts the next one gets no recovery prompt, and the newer turn's outcome settles the task (blocked, with its reason); a Codex-started turn that ends with no outcome and no newer turn gets the one private recovery prompt a sent turn gets, whose waiting-response report leaves the task in Waiting Response. Stop during such a turn interrupts it and leaves the task in Waiting Response with no status message, the Stop control goes away, and a progress report afterwards is rejected because the task is no longer In Progress. A Done task stays Done while Codex runs a turn of its own on its thread, with no recovery prompt. All of it works from the CLI alone, with no window open.
test('test_codex_self_started_goal_turn_runs_as_the_tasks_turn', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.codexFixture('unique-turns-goal-continuation')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const turnsLog = executable + '.goal-continuation-turns'
  const finish = executable + '.goal-continuation-finish'
  const startsLog = executable + '.turn-starts'
  for (const marker of [turnsLog, finish, startsLog]) rmSync(marker, { force: true })
  const read = (path: string) => existsSync(path) ? readFileSync(path, 'utf8') : ''
  const continuationCount = () => read(turnsLog).split('\n').filter(Boolean).length
  const nudgeCount = () => read(startsLog).toLowerCase().split('playhouse internal outcome nudge:').length - 1
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Find the Contrail app source'
  // openTaskAndSend
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'codex').id
  playhouse.cli('task', 'draft', taskID, '--text', '')
  await openTask(page, title)
  await sendFromComposer(page, 'Find the Contrail app source.')
  const status = () => taskStatus(playhouse, taskID)
  const statusMessage = () => taskRecord(playhouse, taskID).statusMessage ?? undefined
  const assistantMessages = (text: string) =>
    page.locator('[data-testid^="assistant-message-"]').and(page.getByRole('group', { name: text, exact: true }))

  // The sent turn reports waiting-response and ends; Codex starts its next turn at once.
  await expect.poll(continuationCount, { timeout: 30_000, message: 'Codex should start one turn of its own after the sent turn.' }).toBe(1)
  await expect(assistantMessages('Continuing toward the goal on my own.').first(),
    "The Codex-started turn's commentary should show in the open conversation.").toBeAttached({ timeout: 15_000 })
  await expect(assistantMessages('Waiting for your review of the first step.').first()).toBeAttached()
  const watchUntil = Date.now() + 2_000
  while (Date.now() < watchUntil) {
    expect(status(), "The sent turn's waiting-response outcome must not win over the turn Codex started after it.").toBe('In Progress')
  }
  expect(statusMessage()).toBeUndefined()
  await expect(el(page, 'pause-response-button'), 'Stop shows while Codex runs its own turn.').toBeVisible({ timeout: 10_000 })
  const progress = playhouse.cli('task', 'progress', 'publish', taskID, '--type', 'testing', '--detail', 'Goal turn checks the build')
  expect(progress.progressLabel).toBe('Testing')
  await expectTaskIn(page, title, 'In Progress')
  const report = el(page, `task-progress-report-${taskID.toUpperCase()}`)
  await expect.poll(async () => {
    const label = await labelAndValue(report)
    return label.includes('Testing') && label.includes('Goal turn checks the build')
  }, { timeout: 10_000, message: "The card shows the agent running with the Codex-started turn's progress." }).toBe(true)
  await attachScreenshot(page, GOAL, 'goal-turn-board-in-progress')
  await attachElementScreenshot(el(page, `task-card-${taskID.toUpperCase()}`), GOAL, 'goal-turn-card-progress')
  expect(status(), 'A fresh read keeps the task In Progress while Codex works.').toBe('In Progress')

  // The turn ends with the outcome it reported.
  writeFileSync(finish, 'completed')
  playhouse.cli('conversation', 'goal', taskID, 'get')
  await expect.poll(status, { timeout: 30_000, message: "The Codex-started turn's completed outcome moves the task to Review." }).toBe('Review')
  await expectTaskIn(page, title, 'Review')
  expect(status(), 'The Review status persists across fresh reads.').toBe('Review')
  expect(nudgeCount(), 'A superseded turn and a turn that reported its outcome get no recovery prompt.').toBe(0)

  // A Codex-started turn that ends with no outcome as Codex starts the next one is superseded
  // by it: no recovery prompt, and the newer turn's outcome settles the task.
  const start = executable + '.goal-continuation-start'
  await openTask(page, title)
  await sendFromComposer(page, 'Continue with the lexer.')
  await expect.poll(continuationCount, { timeout: 30_000 }).toBe(2)
  // One trigger ends the turn and starts the next, so the window's own Goal reads can't split them.
  writeFileSync(finish, '\nstart-next')
  playhouse.cli('conversation', 'goal', taskID, 'get')
  await expect.poll(continuationCount, { timeout: 10_000, message: 'Codex chained its next turn right after the last one ended.' }).toBe(3)
  await sleep(1_000)
  expect(status(), 'The chained turn keeps the task In Progress.').toBe('In Progress')
  expect(nudgeCount(), 'A Codex-started turn superseded by the next one gets no recovery prompt.').toBe(0)
  writeFileSync(finish, 'blocked|Needs the staging credentials')
  playhouse.cli('conversation', 'goal', taskID, 'get')
  await expect.poll(status, { timeout: 30_000, message: "The newer turn's blocked outcome settles the task." }).toBe('Blocked')
  expect(statusMessage()).toBe('Needs the staging credentials')
  await expectTaskIn(page, title, 'Blocked')

  // A Codex-started turn that ends without an outcome gets the recovery prompt a sent turn gets.
  await openTask(page, title)
  await sendFromComposer(page, 'Continue with the parser.')
  await expect.poll(continuationCount, { timeout: 30_000 }).toBe(4)
  await expect.poll(status, { timeout: 10_000 }).toBe('In Progress')
  writeFileSync(finish, '')
  playhouse.cli('conversation', 'goal', taskID, 'get')
  await expect.poll(status, { timeout: 30_000, message: "The recovery prompt's waiting-response report settles the task." }).toBe('Waiting Response')
  expect(nudgeCount(), 'The Codex-started turn that reported nothing gets exactly one recovery prompt.').toBe(1)

  // Stop interrupts the Codex-started turn and the task waits for the user.
  await sendFromComposer(page, 'Now check the tests.')
  await expect.poll(continuationCount, { timeout: 30_000 }).toBe(5)
  await expect.poll(status, { timeout: 10_000 }).toBe('In Progress')
  const stop = el(page, 'pause-response-button')
  await expect(stop, 'Stop shows while Codex runs its own turn.').toBeVisible({ timeout: 10_000 })
  const lastTurn = read(turnsLog).split('\n').filter(Boolean).pop()
  const runningTurnID: string | undefined = lastTurn ? JSON.parse(lastTurn).turnId : undefined
  expect(runningTurnID).toBeTruthy()
  const runningCommentary = el(page, `assistant-message-${runningTurnID}-commentary`)
  await expect(runningCommentary, "The open conversation shows the running Codex-started turn's commentary.").toBeAttached({ timeout: 15_000 })
  await attachScreenshot(page, GOAL, 'goal-turn-conversation-running')
  await attachElementScreenshot(stop, GOAL, 'goal-turn-stop-button')
  await clickStop(stop)
  await expect(stop, 'Stop goes away once the Codex-started turn is stopped.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(status, { timeout: 20_000, message: "Stop leaves the Codex-started turn's task waiting for the user." }).toBe('Waiting Response')
  expect(statusMessage(), 'A stopped turn leaves no failure message.').toBeUndefined()
  await sleep(1_000)
  expect(status(), 'Nothing moves the stopped task back afterwards.').toBe('Waiting Response')
  expect(playhouse.cliFailure('task', 'progress', 'publish', taskID, '--type', 'testing').code).toBe('invalid_transition')
  await expectTaskIn(page, title, 'Waiting Response')
  await attachScreenshot(page, GOAL, 'goal-turn-stopped-waiting-response')
  await attachElementScreenshot(card(page, title), GOAL, 'goal-turn-stopped-card')

  // An archived task stays Done while Codex runs a turn of its own on its thread.
  await moveTaskToDone(page, playhouse, title, taskID)
  writeFileSync(start, '')
  playhouse.cli('conversation', 'goal', taskID, 'get')
  expect(continuationCount()).toBe(6)
  await sleep(1_000)
  expect(status(), "A Codex-started turn doesn't reopen a Done task.").toBe('Done')
  writeFileSync(finish, '')
  playhouse.cli('conversation', 'goal', taskID, 'get')
  await sleep(1_000)
  expect(status()).toBe('Done')
  expect(nudgeCount(), "The Done task's Codex-started turn gets no recovery prompt.").toBe(1)
  // assertTaskArchived
  await el(page, 'done-archive-button').click()
  await expect(el(page, `done-archive-task-${taskID}`), `${title} should appear in the completed task archive.`).toBeVisible({ timeout: 10_000 })
  await el(page, 'close-done-archive-button').click()
})

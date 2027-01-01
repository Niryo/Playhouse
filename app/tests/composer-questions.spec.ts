import { existsSync, rmSync, writeFileSync } from 'node:fs'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, expectTaskIn } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { expectInlineQuestionForm, openTask, returnToBoard } from './support/transcript'
import { conversationState } from './support/transcript-history'
import { transcriptContains, transcriptMessage } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'
import { taskRecord, taskStatus } from './support/transcript-turns'

/**
 * The agent's blocking questions (ConversationUserInputForm) answered from the composer's question
 * form: a Claude AskUserQuestion kept across conversation switching, Codex MCP requestUserInput
 * questions in parallel conversations, and a Claude question that survives its provider process
 * ending and a recovery turn that dies mid-turn.
 *
 * The question form is a transcript row below the newest turn, as natively; its identifiers match
 * the native ones (conversation-user-input-request, ai-question-*).
 */

const el = (page: Page, id: string) => page.getByTestId(id)
const questionForm = (page: Page) => el(page, 'conversation-user-input-request')

/** Sends from the composer (the CodeMirror editor), as the native case types and clicks Send. */
async function sendFromComposer(page: Page, text: string) {
  const composer = el(page, 'message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type(text)
  await expect(composer).toHaveText(text)
  const send = el(page, 'send-message-button')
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

/** A question's text shown in the open question form, as the native `app.staticTexts[text]`. */
const shownQuestion = (page: Page, text: string) => questionForm(page).getByText(text, { exact: true })

async function waitForStatus(playhouse: Playhouse, taskID: string, status: string, timeout = 30_000, message?: string) {
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout, message }).toBe(status)
}

const SWITCHING = 'test_claude_questions_can_be_answered_after_switching_conversations'

// case-contract: test_claude_questions_can_be_answered_after_switching_conversations | Claude AskUserQuestion requests are delivered through the control path and move the task to Waiting Response while pending; the question's Markdown, including a long paragraph, header, and option descriptions reach the client unchanged, and the UI renders the question inline with its Markdown formatted at the reply text size and its long paragraph wrapped in full across several lines without truncation, its header, and each option's description, preserves it across conversation switching, and sends a later answer to Claude before the turn ends in Waiting Response.
test('test_claude_questions_can_be_answered_after_switching_conversations', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-question')
  const primary = playhouse.repository('primary')
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Claude question', '--prompt', fixtureTaskPrompt,
    '--root', primary, '--provider', 'claude').id
  playhouse.cli('task', 'create', '--title', 'Other provider conversation', '--prompt', fixtureTaskPrompt, '--root', primary)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const pageErrors: Error[] = []
  page.on('pageerror', error => pageErrors.push(error))

  await openTask(page, 'Claude question')
  await sendFromComposer(page, 'Ask a structured question.')
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  await expectInlineQuestionForm(page, 'Ask a structured question.')
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, 'Claude question', 'Waiting Response')
  await openTask(page, 'Other provider conversation')
  await expect(el(page, 'message-composer')).toBeVisible({ timeout: 5_000 })
  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, 'Claude question', 'Waiting Response')
  await openTask(page, 'Claude question')
  await expect(questionForm(page)).toBeVisible({ timeout: 5_000 })

  // The question renders its Markdown at the reply size, under its header, with each option's description.
  const questionContainer = el(page, 'ai-question-text-question-1')
  await expect(questionContainer, 'The question text should render in its own container.').toBeVisible()
  const paragraphs = questionContainer.locator('p')
  const questionText = paragraphs.filter({ hasText: 'Which color should I use for' }).first()
  await expect(questionText, "The question's bold Markdown should render without its markers.")
    .toHaveText('Which color should I use for the primary button?')
  await expect(questionText.locator('strong, b'), 'The bold run renders as bold.').toHaveText('the primary button')
  const secondParagraph = paragraphs.filter({ hasText: 'It also tints' }).first()
  await expect(secondParagraph, "The question's second paragraph and inline code should render.").toHaveText('It also tints LinkText.')
  await expect(secondParagraph.locator('code')).toHaveText('LinkText')
  const containerText = (await questionContainer.textContent()) ?? ''
  expect(containerText.includes('**') || containerText.includes('`'), 'Raw Markdown markers must not show in the question.').toBe(false)
  // The native case measures the line's width to tell the 16-point reply size from the 13-point
  // default; here the paragraph's own computed size says the same thing.
  const replySize = await questionText.evaluate(element => getComputedStyle(element).fontSize)
  expect(replySize, "The question's plain text should use the 16-point reply size.").toBe('16px')

  const longQuestion = 'When the user clicks an "Add here" placeholder, which conversation should open: the task\'s active '
    + 'conversation, a new conversation started just for that placeholder, or the conversation the placeholder '
    + 'was originally added from?'
  const longQuestionText = paragraphs.filter({ hasText: 'When the user clicks' }).first()
  await expect(longQuestionText, "The question's long paragraph should render.").toBeVisible()
  await expect(longQuestionText, 'The long paragraph should carry its full text.').toHaveText(longQuestion)
  const questionBox = (await questionText.boundingBox())!
  const longBox = (await longQuestionText.boundingBox())!
  expect(longBox.height, 'The long paragraph should wrap across several lines instead of truncating to one.')
    .toBeGreaterThanOrEqual(questionBox.height * 2)
  const clipped = await longQuestionText.evaluate(element => element.scrollHeight > element.clientHeight + 1 || element.scrollWidth > element.clientWidth + 1)
  expect(clipped, 'The long paragraph is shown in full, not clipped or ellipsized.').toBe(false)
  expect(longBox.y, 'The long paragraph should sit below the first one.').toBeGreaterThan(questionBox.y + questionBox.height)
  const blueBox = (await el(page, 'ai-question-option-question-1-Blue').boundingBox())!
  expect(blueBox.y, 'The options should lay out below the whole multi-line question.').toBeGreaterThan(longBox.y + longBox.height)
  expect(((await el(page, 'ai-question-header-question-1').textContent()) ?? '').toUpperCase()).toBe('COLOR')
  await expect(el(page, 'ai-question-option-description-question-1-Blue')).toHaveText('Use blue.')
  await expect(el(page, 'ai-question-option-description-question-1-Green')).toHaveText('Use green.')
  await attachScreenshot(page, SWITCHING, 'Claude question with Markdown, a long wrapped paragraph, header, and option descriptions')
  await attachElementScreenshot(questionForm(page), SWITCHING, 'Claude question form')

  await selectQuestionOption(el(page, 'ai-question-option-question-1-Blue'), 'ai-question-option-question-1-Blue')
  if (process.platform === 'darwin') await expect(el(page, 'submit-ai-answers-button')).toHaveCSS('background-color', 'rgb(0, 122, 204)')
  await el(page, 'submit-ai-answers-button').click()
  await expect(transcriptMessage(page, 'Answer received: Blue.')).toBeAttached({ timeout: 10_000 })
  // The answer renders as it streams; the status moves once the turn ends.
  await waitForStatus(playhouse, taskID, 'Waiting Response', 30_000, 'The answered turn should end in Waiting Response.')
  await attachScreenshot(page, SWITCHING, 'Answer delivered to Claude')
  expect(pageErrors, 'Switching tasks while the previous composer is opening must leave no page errors.').toEqual([])
})

const CODEX = 'test_codex_questions_can_be_answered_over_cli_xpc'

// case-contract: test_codex_questions_can_be_answered_over_cli_xpc | MCP tool/requestUserInput structured questions raised in Plan mode remain in the conversation and move the task to Waiting Response while unanswered; leaving and reopening the conversation preserves the pending question, keyed answers resume the provider turn in In Progress, and the answered turn reports no outcome, so Playhouse drives a private status nudge; when that private turn cannot complete, the task settles in Blocked naming that reason instead of Waiting Response. A parallel conversation retains its own question and thread; the original conversation receives and answers a second question in its original Plan mode, and completing either conversation preserves the other pending request.
test('test_codex_questions_can_be_answered_over_cli_xpc', async ({ playhouse }) => {
  test.setTimeout(360_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('question-isolation-plan-slow')
  const taskID = playhouse.createTaskFixture('Codex questions', { roots: [playhouse.repository('primary')] })
  const parallelID = playhouse.createTaskFixture('Another conversation', { roots: [playhouse.repository('secondary')] })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  await openTask(page, 'Codex questions')
  await setPlanMode(page, true)
  await sendFromComposer(page, 'Please share your plan.')

  await expect(el(page, 'ai-question-form-title')).toBeVisible({ timeout: 10_000 })
  await expect(shownQuestion(page, 'Which color should I use?')).toBeVisible()
  await expect(questionForm(page), 'The question form should be shown with its question.').toBeVisible()
  await expectInlineQuestionForm(page)
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await page.keyboard.press('Escape')
  await expect(el(page, 'ai-question-confirmation-sheet')).toHaveCount(0, { timeout: 5_000 })
  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await expectTaskIn(page, 'Codex questions', 'Waiting Response')
  await attachScreenshot(page, CODEX, 'Pending question remains part of its active conversation')

  await openTask(page, 'Another conversation')
  await expect(el(page, 'message-composer'), 'A different conversation should open while the question is pending.').toBeVisible({ timeout: 5_000 })
  await sendFromComposer(page, 'Please ask parallel questions.')
  await expect(el(page, 'ai-question-form-title')).toBeVisible({ timeout: 10_000 })
  const parallelThread = taskRecord(playhouse, parallelID).codexThreadID as string
  const originalThread = taskRecord(playhouse, taskID).codexThreadID as string
  expect(parallelThread).toBeTruthy()
  expect(originalThread).toBeTruthy()
  expect(parallelThread).not.toBe(originalThread)
  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })

  await openTask(page, 'Codex questions')
  await expect(el(page, 'ai-question-form-title'), 'Returning should restore the pending question inline.').toBeVisible({ timeout: 5_000 })
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await expect(el(page, 'submit-ai-answers-button'), 'Blank answers must not be submitted.').toBeDisabled()
  const greenOption = el(page, 'ai-question-option-color-Green')
  const blueOption = el(page, 'ai-question-option-color-Blue')
  await greenOption.click()
  await expect(greenOption).toHaveAttribute('data-accessibility-value', 'selected')
  await expect(blueOption).toHaveAttribute('data-accessibility-value', 'not selected')
  await blueOption.click()
  await expect(blueOption, 'Selecting another option must switch the answer like a radio button instead of adding to it.')
    .toHaveAttribute('data-accessibility-value', 'selected')
  await expect(greenOption, 'Options must behave as a single-select radio group, not independently toggled checkboxes.')
    .toHaveAttribute('data-accessibility-value', 'not selected')
  await expect(el(page, 'ai-question-answer-token')).toBeVisible()
  await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
  await attachScreenshot(page, CODEX, 'Codex structured questions with option and private answer fields')
  await attachElementScreenshot(questionForm(page), CODEX, 'Codex question form')
  await el(page, 'submit-ai-answers-button').click()

  await waitForStatus(playhouse, taskID, 'In Progress', 5_000, 'The unanswered question must not move the active task out of In Progress.')

  await expect(shownQuestion(page, 'Which color should I use next?'),
    'A second question must return to the original task after the other task replaced the shared callback.').toBeVisible({ timeout: 10_000 })
  const pending = (owner: string) => {
    const request = conversationState(playhouse, owner)?.pendingUserInputRequest
    expect(request, `The task ${owner} has a pending question.`).toBeTruthy()
    return request as Record<string, any>
  }
  expect(pending(taskID).threadID).toBe(originalThread)
  expect(pending(taskID).mode).toBe('plan')
  expect(pending(parallelID).threadID).toBe(parallelThread)
  expect(pending(parallelID).mode).toBe('default')
  await attachScreenshot(page, CODEX, 'Second question returns to the original conversation')
  await selectQuestionOption(questionForm(page).getByRole('button', { name: 'Blue', exact: true }).first(), 'Blue')
  await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
  await el(page, 'submit-ai-answers-button').click()

  await waitForStatus(playhouse, taskID, 'Blocked', 90_000, 'Without any reported outcome, the submitted answer settles the task in Blocked.')
  expect(String(taskRecord(playhouse, taskID).statusMessage ?? ''), 'The Blocked reason must name why Playhouse stopped driving the work.')
    .toContain("couldn't run the private turn")
  await expect(transcriptMessage(page, 'Answers received: Blue / fixture-secret.'),
    "Wait for A's completed provider response before checking B still owns its question.").toBeAttached({ timeout: 10_000 })
  expect(conversationState(playhouse, taskID)?.pendingUserInputRequest ?? undefined).toBeUndefined()
  await expect(el(page, 'ai-question-form-title')).toHaveCount(0)
  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, 'Codex questions', 'Blocked')

  await openTask(page, 'Another conversation')
  await expect(el(page, 'ai-question-form-title'), 'Finishing the first task must preserve the parallel question.').toBeVisible({ timeout: 5_000 })
  await selectQuestionOption(el(page, 'ai-question-option-color-Blue'), 'ai-question-option-color-Blue')
  await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
  await el(page, 'submit-ai-answers-button').click()
  await waitForStatus(playhouse, parallelID, 'Blocked', 90_000)
  expect(String(taskRecord(playhouse, parallelID).statusMessage ?? ''), 'The parallel conversation records the same Blocked reason.')
    .toContain("couldn't run the private turn")
  await expect(el(page, 'ai-question-form-title')).toHaveCount(0, { timeout: 10_000 })
  expect(conversationState(playhouse, parallelID)?.pendingUserInputRequest ?? undefined).toBeUndefined()
  await expect(transcriptMessage(page, 'Answers received: Blue / fixture-secret.')).toBeAttached({ timeout: 10_000 })
  await attachScreenshot(page, CODEX, 'Parallel conversation answered and settled in Blocked')
  await returnToBoard(page)
  await openTask(page, 'Another conversation')
  await expect(el(page, 'ai-question-form-title')).toHaveCount(0)
  await expect(transcriptMessage(page, 'Answers received: Blue / fixture-secret.')).toBeAttached({ timeout: 10_000 })
})

const RESTART = 'test_claude_pending_question_recovers_after_provider_process_restarts'

// case-contract: test_claude_pending_question_recovers_after_provider_process_restarts | Claude's pending AskUserQuestion is persisted and restored from fresh CLI/XPC history after the provider turn ends; the task remains Waiting Response while unanswered, and answering resumes the saved Claude session in In Progress, delivers the answer, stores and shows the prompt that carried it as sent, clears pending state, and returns to Waiting Response. While the recovery turn applying the answer runs, the answered question is no longer pending in history or shown in the reopened conversation, which still shows the question that started it, and the task is In Progress; if that recovery dies mid-turn, the question returns for retry with the task in Waiting Response, and answering again succeeds.
test('test_claude_pending_question_recovers_after_provider_process_restarts', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-restart-question')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const title = 'Restart-safe Claude question'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  await openTask(page, title)
  await sendFromComposer(page, 'Ask a restart-safe structured question.')
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')

  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, title, 'Waiting Response')
  await openTask(page, title)
  await expect(questionForm(page), 'Reopening should restore the pending question.').toBeVisible({ timeout: 10_000 })
  await expectInlineQuestionForm(page, 'Ask a restart-safe structured question.')

  // relaunchApp: the window closes and opens again on the same profile and daemon.
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  await expect(questionForm(page), 'The saved question should return after the app and provider process restart.').toBeVisible({ timeout: 10_000 })
  await expect(shownQuestion(page, 'Which color should I use?')).toBeVisible()
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await attachScreenshot(page, RESTART, 'Saved question restored after relaunch')
  await returnToBoard(page)
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, title, 'Waiting Response')
  await openTask(page, title)

  const recoveryPause = `${executable}.recovery-pause`
  const recoveryReady = `${executable}.recovery-ready`
  const recoveryRelease = `${executable}.recovery-release`
  writeFileSync(recoveryPause, 'Hold the recovery turn open.\n')
  try {
    await selectQuestionOption(el(page, 'ai-question-option-question-1-Green'), 'ai-question-option-question-1-Green')
    await el(page, 'submit-ai-answers-button').click()
    await expect.poll(() => existsSync(recoveryReady), { timeout: 15_000, message: 'The fixture should hold the recovery turn open.' }).toBe(true)
    await expect(questionForm(page), 'The answered question card should leave while its recovery turn runs.').toHaveCount(0, { timeout: 5_000 })
    expect(taskStatus(playhouse, taskID)).toBe('In Progress')
    await attachScreenshot(page, RESTART, 'Answered question card hidden while its recovery turn runs')
    await returnToBoard(page)
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
    await openTask(page, title)
    // The prompt that carries the answer is stored and shown as sent.
    await expect.poll(() => transcriptContains(page, 'Answer: Green'), {
      timeout: 10_000, message: "The reopened conversation should load its saved history, with the answer's prompt as sent."
    }).toBe(true)
    expect(await transcriptContains(page, 'Ask a restart-safe structured question.'),
      'Reopening mid-recovery must still show the conversation the recovery continues.').toBe(true)
    expect(await transcriptContains(page, '[Private answer sent after restart]'),
      'The prompt shown as sent is not repeated as a pending stand-in bubble.').toBe(false)
    await page.waitForTimeout(2_000)
    await expect(questionForm(page), 'Reopening the task mid-recovery must not bring back the answered question.').toHaveCount(0)
    const applyingHistory = playhouse.cli('conversation', 'history', taskID)
    expect(applyingHistory.pendingUserInputRequest ?? undefined).toBeUndefined()
    expect(await transcriptContains(page, 'Recovered answer: Green.')).toBe(false)
    await attachScreenshot(page, RESTART, 'Reopened task mid-recovery keeps the answered question hidden')

    // The recovery's Claude Code process dies mid-turn (agents outlive a daemon restart, so
    // killing the daemon would not end it); the question must come back for retry.
    const recoveryTurn = playhouse.diagnostics().filter(event => event.event === 'claude.turn.started').pop()
    const recoveryPID = Number(recoveryTurn?.claudePID)
    expect(recoveryPID, 'The recovery turn records its Claude Code process.').toBeGreaterThan(0)
    process.kill(recoveryPID, 'SIGKILL')
    const alive = () => { try { process.kill(recoveryPID, 0); return true } catch { return false } }
    await expect.poll(alive, { timeout: 5_000, message: 'The killed recovery process should exit.' }).toBe(false)
    for (const marker of [recoveryPause, recoveryReady]) rmSync(marker, { force: true })
    await expect(questionForm(page), 'A failed recovery should restore its question card in the open window.').toBeVisible({ timeout: 15_000 })
    await returnToBoard(page)
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
    await openTask(page, title)
    await expect(questionForm(page), 'A recovery interrupted mid-turn should show its question again after reopening.').toBeVisible({ timeout: 10_000 })
    expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
    await attachScreenshot(page, RESTART, 'Question returns for retry after the recovery dies mid-turn')

    await selectQuestionOption(el(page, 'ai-question-option-question-1-Green'), 'ai-question-option-question-1-Green')
    await el(page, 'submit-ai-answers-button').click()
    await expect.poll(() => transcriptContains(page, 'Recovered answer: Green.'), { timeout: 15_000 }).toBe(true)
    await expect(questionForm(page)).toHaveCount(0)
    expect(await transcriptContains(page, 'Question: Which color should I use?'), "The retried answer's prompt is shown as sent.").toBe(true)
    await waitForStatus(playhouse, taskID, 'Waiting Response', 10_000, 'The retried answer returns the task to Waiting Response.')
    await attachScreenshot(page, RESTART, 'Retried answer applied and the question cleared')
  } finally {
    writeFileSync(recoveryRelease, 'Release after assertion failure.\n')
  }
})

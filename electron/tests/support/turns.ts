import { existsSync, rmSync, writeFileSync } from 'node:fs'
import type { Page } from '@playwright/test'
import { conversationTurnLock, isLockHeld } from './locks'
import { expect, type Playhouse } from './playhouse'
import { returnToBoard } from './transcript'

/**
 * completeCurrentTaskWithFixtureAnswers: sends the prompt to the Codex fixture (the profile's
 * PLAYHOUSE_E2E_CODEX_EXECUTABLE) from the task's composer, answers its questions in the question
 * form (Blue, and fixture-secret in its token field), reports the completed outcome through the
 * CLI while the fixture holds the turn, then waits for the answer in the transcript, the task in
 * Review and the turn's reservation released. The native helper runs in the open task; when the
 * board is showing, this opens the task from its card and goes back to the board afterwards, so a
 * case that drives the board around the turn keeps its place.
 */
export type FixtureTurnOptions = {
  prompt?: string
  /** Runs while the fixture holds the answered turn (whileTurnHeld); the board shows meanwhile when the helper opened the task. */
  whileHeld?: () => Promise<void> | void
  expectedFinalStatus?: string
  settleTimeout?: number
  /** False leaves the outcome unreported, so the turn settles in Waiting Response. */
  reportCompletedOutcome?: boolean
}

export async function completeTaskWithFixtureAnswers(playhouse: Playhouse, page: Page, taskID: string, promptOrOptions: string | FixtureTurnOptions = {}) {
  const options = typeof promptOrOptions === 'string' ? { prompt: promptOrOptions } : promptOrOptions
  const prompt = options.prompt ?? 'Complete this task.'
  const report = options.reportCompletedOutcome ?? true
  const expected = options.expectedFinalStatus ?? (report ? 'Review' : 'Waiting Response')
  const settle = options.settleTimeout ?? 10_000
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE!
  const hold = `${executable}.outcome-hold`, active = `${executable}.outcome-active`, release = `${executable}.outcome-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  // The case releases the held turn itself; the hold is how long the fixture waits for that.
  writeFileSync(hold, '120')
  let opened = await openTaskByID(playhouse, page, taskID)
  try {
    const composer = page.getByTestId('message-composer')
    await expect(composer, 'The task shows its composer.').toBeVisible({ timeout: 15_000 })
    await composer.click()
    await page.keyboard.type(prompt)
    const send = page.getByTestId('send-message-button')
    await expect(send).toBeEnabled({ timeout: 10_000 })
    await send.click()
    await expect(page.getByTestId('ai-question-form-title'), 'The fixture turn asks its questions; a loaded VM can take over 10 seconds to start it.').toBeVisible({ timeout: 30_000 })
    // selectQuestionOption("Blue")
    const blue = page.locator('[data-testid^="ai-question-option-"]').filter({ hasText: 'Blue' }).first()
    await expect(blue, 'The color question offers Blue.').toBeVisible({ timeout: 5_000 })
    await blue.scrollIntoViewIfNeeded()
    await blue.click()
    await expect(blue, 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
    // typeIntoField(element("ai-question-answer-token"), text: "fixture-secret")
    const token = page.getByTestId('ai-question-answer-token').locator('input')
    await expect(token).toBeVisible({ timeout: 5_000 })
    await token.click()
    await expect(token).toBeFocused({ timeout: 2_000 })
    await page.keyboard.type('fixture-secret')
    await page.getByTestId('submit-ai-answers-button').click()
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The fixture should hold after receiving answers so the task outcome can be reported.' }).toBe(true)
    if (options.whileHeld) {
      if (opened) { await returnToBoard(page); opened = false }
      await options.whileHeld()
      expect(existsSync(active), 'The fixture turn must still be held when the case releases it.').toBe(true)
    }
    if (report) {
      await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 10_000, message: 'The task should be In Progress before reporting the fixture outcome.' }).toBe('In Progress')
      expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    }
    writeFileSync(release, 'Release the answered fixture turn.\n')
    if (options.whileHeld) opened = await openTaskByID(playhouse, page, taskID)
    const answer = page.locator('[data-testid^="assistant-message-"]').getByText('Answers received: Blue / fixture-secret.', { exact: true }).first()
    await expect(answer, 'The transcript shows the answered turn\'s reply.').toBeAttached({ timeout: 10_000 })
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: settle, message: `The completed turn should settle in ${expected}.` }).toBe(expected)
    // Review is written before the turn finishes; other statuses can hand straight on to a follow-up turn.
    if (expected === 'Review') {
      await expect.poll(() => isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), {
        timeout: settle, message: 'The completed turn should release its conversation-turn reservation.'
      }).toBe(false)
    }
  } finally {
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect.poll(() => existsSync(active), { timeout: 10_000 }).toBe(false).catch(() => {})
    for (const file of [hold, active, release]) rmSync(file, { force: true })
  }
  if (opened) await returnToBoard(page)
}

/** Opens the task from its board card unless its conversation is already showing; answers whether it opened it. */
async function openTaskByID(playhouse: Playhouse, page: Page, taskID: string): Promise<boolean> {
  const conversation = page.getByTestId('task-conversation')
  const title = String(playhouse.cli('task', 'get', taskID).title ?? '')
  if (await conversation.count() && (await page.getByTestId('task-view-title').textContent())?.trim() === title) return false
  if (await conversation.count()) await returnToBoard(page)
  if (playhouse.cli('task', 'get', taskID).status === 'Done') {
    // A Done task opens from the Done archive.
    await page.getByTestId('done-archive-button').click()
    const archived = page.getByTestId(`done-archive-task-${taskID}`)
    await expect(archived, 'The Done task is listed in the Done archive.').toBeVisible({ timeout: 10_000 })
    await archived.click()
    await expect(conversation).toBeVisible({ timeout: 10_000 })
    return true
  }
  const card = page.getByTestId(`task-card-${taskID.toUpperCase()}`)
  await expect(card, 'The task\'s card is on the board.').toBeVisible({ timeout: 20_000 })
  // Near the title, as a reader clicks a card: its center can hold a control (the pull request mode pill).
  await card.click({ position: { x: 16, y: 12 } })
  await expect(conversation).toBeVisible({ timeout: 10_000 })
  return true
}

/**
 * sendFromComposer (PlayhouseUITestSupport03): once the open conversation's history has loaded,
 * types the message in its composer and presses Send once it is enabled.
 */
export async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'The conversation shows its composer.').toBeVisible({ timeout: 15_000 })
  // waitForConversationLoad: the transcript's accessibility value leaves its loading state.
  await expect(page.getByTestId('conversation-scroll-view'), 'The conversation\'s history has loaded.')
    .not.toHaveAttribute('data-accessibility-value', 'Loading conversation history', { timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(text)
  await expect(composer, 'The composer holds the typed message.').toHaveText(text, { timeout: 5_000 })
  const send = page.getByTestId('send-message-button')
  await expect(send, 'Send is enabled for the typed message.').toBeEnabled({ timeout: 5_000 })
  await send.click()
}

/** setPlanMode: the Plan button turns plan mode on or off. */
export async function setPlanMode(page: Page, on: boolean) {
  const plan = page.getByTestId('conversation-plan-button')
  await expect(plan, 'The composer should show its Plan button.').toBeVisible({ timeout: 10_000 })
  const wanted = on ? 'On' : 'Off'
  if ((await plan.getAttribute('data-accessibility-value')) !== wanted) await plan.click()
  await expect(plan, `The Plan button should turn plan mode ${on ? 'on' : 'off'}.`).toHaveAttribute('data-accessibility-value', wanted, { timeout: 5_000 })
}

/** Sends a Plan mode message from the open task's composer and waits for the question it asks. */
export async function sendPlanModeQuestion(page: Page, message = 'Please share your plan.') {
  await setPlanMode(page, true)
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type(message)
  await page.getByTestId('send-message-button').click()
  await expect(page.getByTestId('ai-question-form-title'), 'The Plan mode question holds the turn open.').toBeVisible({ timeout: 30_000 })
}

/** Answers the fixture's questions in the open task's question form (selectQuestionOption("Blue"), the token field). */
export async function answerFixtureQuestions(page: Page) {
  await expect(page.getByTestId('ai-question-form-title')).toBeVisible({ timeout: 10_000 })
  const blue = page.locator('[data-testid^="ai-question-option-"]').filter({ hasText: 'Blue' }).first()
  await expect(blue, 'The color question offers Blue.').toBeVisible({ timeout: 5_000 })
  await blue.scrollIntoViewIfNeeded()
  await blue.click()
  await expect(blue, 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
  const token = page.getByTestId('ai-question-answer-token').locator('input')
  await expect(token).toBeVisible({ timeout: 5_000 })
  await token.click()
  await expect(token).toBeFocused({ timeout: 2_000 })
  await page.keyboard.type('fixture-secret')
  const replies = page.locator('[data-testid^="assistant-message-"]').getByText('Answers received: Blue / fixture-secret.', { exact: true })
  const previous = await replies.count()
  await page.getByTestId('submit-ai-answers-button').click()
  await expect(replies.nth(previous), 'The answered turn replies in the conversation.').toBeVisible({ timeout: 10_000 })
}

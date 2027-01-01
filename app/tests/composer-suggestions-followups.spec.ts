import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { alertNamed, attachElementScreenshot, attachScreenshot, dragToDone, expectTaskIn } from './support/board'
import { git } from './support/git'
import { attachRegionScreenshot } from './support/chatPages'
import { addCommentFromSelection, selectText } from './support/comments'
import { conversationTurnLock, isLockHeld } from './support/locks'
import { attachSettings, closeSettings, openSettings, settingsPage } from './support/settings'
import { decodePNG, pixel } from './support/pixels'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { openTask, scrollValue } from './support/transcript'
import { fixtureHistory, transcriptContains, transcriptMessage } from './support/transcript-live'
import { historyTexts, taskRecord } from './support/transcript-turns'

/**
 * Suggested next prompts and follow-ups that start or reopen turns (PlayhouseUITests+Cases04 and
 * +Cases37): Claude's and Codex's native, inline and generated suggestions shown as the composer's
 * chip, dismissing and turning them off, a follow-up sent from a Done task (and its reopen and
 * setup failures), and the CLI's `task start` and submitted `task prompt` starting turns while the
 * window is open. Each case drives the Electron composer (src/renderer/shell/composer) and board
 * with the native identifiers and the same provider fixtures, by executable name, as the native case.
 *
 * Suggestions, sends and Done-task reopening are Playhouse-owned: the daemon's ConversationManager
 * runs them for every provider, so each case keeps the provider its native case uses.
 */

const nativePromptSuggestion = 'Run the fixture tests next'
const inlinePromptSuggestion = 'Add a regression test for this'
const generatedPromptSuggestion = 'Show me the generated diff'
/** Wider than the composer's column, so its chip takes two lines. */
const longPromptSuggestion = 'Investigate why the new instances failed their health checks after the rollout, compare them with the ones that passed, and suggest the smallest change that would let the next rollout finish.'
const promptSuggestionDraft = 'My own follow-up'
const promptSuggestionComment = 'Unsent note'
/** PlayhouseUITests.dependentTaskPrompt. */
const dependentTaskPrompt = 'Start the next step.'
/** PlayhouseUITests.settledAfterTurn. */
const settledAfterTurn = ['Review', 'Waiting Response']
const fixtureAnswer = 'Answers received: Blue / fixture-secret.'

/** launchApp(defaultParent:): the suggestion folder is saved before the window opens. */
async function launch(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  playhouse.cli('settings', 'set-parent', dirname(playhouse.repository('primary')))
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

/** relaunchApp: the window closes and opens again on the same profile and daemon. */
async function relaunch(playhouse: Playhouse, app: ElectronApplication) {
  await app.close()
  const next = await playhouse.launch()
  const page = await next.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app: next, page }
}

const composer = (page: Page) => page.getByTestId('message-composer')
/** The composer's whole text (its `value`): its accessibility value (CodeMirror renders only nearby lines). */
const composerText = async (page: Page) => {
  if (!(await composer(page).count())) return ''
  return (await composer(page).first().getAttribute('data-accessibility-value')) ?? ''
}
const chipOf = (page: Page) => page.getByTestId('prompt-suggestion-chip')

/** waitForConversationLoad: the transcript has finished its opening read. */
async function waitForConversationLoad(page: Page) {
  await expect.poll(async () => await page.getByTestId('conversation-scroll-view').count() > 0 && await scrollValue(page) !== 'Loading conversation history',
    { timeout: 15_000, message: "The opened conversation's history should finish loading." }).toBe(true)
}

/** sendFromComposer: once the history has loaded, types the message, then presses an enabled Send. */
async function sendFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await waitForConversationLoad(page)
  await composer(page).click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await send.click()
}

/** replaceComposerText: Command-A in the composer, then the new text. */
async function replaceComposerText(page: Page, text: string) {
  await composer(page).click()
  await page.keyboard.press('ControlOrMeta+a')
  if (text) await page.keyboard.type(text)
  else await page.keyboard.press('Backspace')
}

/** XCTAssertFalse(waitUntil(condition)): the condition stays false for the whole period. */
async function staysFalse(condition: () => Promise<boolean> | boolean, milliseconds: number): Promise<boolean> {
  const end = Date.now() + milliseconds
  while (Date.now() < end) {
    if (await condition()) return false
    await new Promise(resolve => setTimeout(resolve, 100))
  }
  return !(await condition())
}

const sleep = (milliseconds: number) => new Promise(resolve => setTimeout(resolve, milliseconds))

/** openTaskAndSend: creates a task on `provider`, opens it, and sends `message` from the composer. */
async function openTaskAndSend(playhouse: Playhouse, page: Page, title: string, provider: string, message: string): Promise<string> {
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', provider).id
  playhouse.cli('task', 'draft', taskID, '--text', '')
  await openTask(page, title)
  await sendFromComposer(page, message)
  return taskID
}

/** storedPromptSuggestion: `conversation suggestion`, or null when the task has none. */
const storedSuggestion = (playhouse: Playhouse, taskID: string): Record<string, any> | null =>
  playhouse.cli('conversation', 'suggestion', taskID) ?? null

/** waitForPromptSuggestionChip: the chip once it shows `text`, after the turn that suggested it ended. */
async function waitForSuggestionChip(page: Page, text: string, timeout = 40_000): Promise<Locator> {
  const chip = chipOf(page)
  await expect.poll(async () => await chip.count() > 0 && ((await chip.getAttribute('aria-label')) ?? '').concat(await chip.textContent() ?? '').includes(text),
    { timeout, message: `The suggestion ${text} should show above the composer.` }).toBe(true)
  return chip
}

// Sample the icon itself, so the chip's own accent tint isn't counted.
async function accentPixels(locator: Locator): Promise<number> {
  const bitmap = decodePNG(await locator.screenshot({ animations: 'disabled' }))
  const { width, height } = bitmap
  let count = 0
  for (let x = 0; x < width; x++) {
    for (let y = 0; y < height; y++) {
      const [r, , b] = pixel(bitmap, x, y)
      if ((b - r) / 255 > 0.3) count++
    }
  }
  return count
}

/**
 * completeCurrentTaskWithFixtureAnswers through the window: sends the prompt from the composer,
 * answers the Codex fixture's questions in the question form, runs `whileTurnHeld` while the
 * fixture holds the turn, reports the completed outcome, releases the turn and waits for Review
 * and the released turn reservation.
 */
async function completeWithQuestionForm(playhouse: Playhouse, page: Page, title: string, taskID: string, options: {
  prompt?: string; whileTurnHeld?: () => Promise<void>; reloadConversationAfterTurn?: boolean
} = {}) {
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE!
  const hold = `${executable}.outcome-hold`, active = `${executable}.outcome-active`, release = `${executable}.outcome-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  writeFileSync(hold, '120')
  try {
    await expect(composer(page)).toBeVisible({ timeout: 15_000 })
    await composer(page).click()
    await page.keyboard.type(options.prompt ?? 'Complete this task.')
    await page.getByTestId('send-message-button').click()
    await expect(page.getByTestId('ai-question-form-title'), 'The fixture turn asks its questions.').toBeVisible({ timeout: 30_000 })
    await page.getByTestId('ai-question-option-color-Blue').click()
    await expect(page.getByTestId('ai-question-option-color-Blue'), 'Clicking Blue selects it.').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
    // The TextField atom carries its identifier on the label around its input.
    await page.getByTestId('ai-question-answer-token').locator('input').fill('fixture-secret')
    await page.getByTestId('submit-ai-answers-button').click()
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The fixture should hold after receiving answers so the task outcome can be reported.' }).toBe(true)
    await options.whileTurnHeld?.()
    expect(existsSync(active), 'The fixture turn must still be held when the case releases it.').toBe(true)
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 10_000, message: 'The task should be In Progress before reporting the fixture outcome.' }).toBe('In Progress')
    expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    writeFileSync(release, 'Release the answered fixture turn.\n')
    if (options.reloadConversationAfterTurn) await openTask(page, title)
    await expect(page.locator('[data-testid^="assistant-message-"]').and(page.getByRole('group', { name: fixtureAnswer, exact: true })).first())
      .toBeAttached({ timeout: 10_000 })
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 10_000, message: 'The completed turn should settle in Review.' }).toBe('Review')
    await expect.poll(() => isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), {
      timeout: 10_000, message: 'The completed turn should release its conversation-turn reservation.'
    }).toBe(false)
  } finally {
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect.poll(() => existsSync(active), { timeout: 10_000 }).toBe(false).catch(() => {})
    for (const file of [hold, active, release]) rmSync(file, { force: true })
  }
}

async function back(page: Page) {
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
}

/** moveTaskToDone(taskID:): drags the card to the Done drawer and waits for the stored Done. */
async function moveTaskToDone(page: Page, playhouse: Playhouse, taskID: string) {
  const source = page.getByTestId(`task-card-${taskID}`)
  await expect(source, 'The reviewed task card should remain available by its stable task identifier.').toBeVisible({ timeout: 5_000 })
  await source.scrollIntoViewIfNeeded()
  await dragToDone(page, source)
  await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 15_000, message: `Dropping task ${taskID} on the Done target should persist its Done status.` })
    .toBe('Done')
}

/** The Done archive's search field (a TextField atom: its identifier is on the label around the input). */
const archiveSearch = (page: Page) => page.getByTestId('done-archive-search').locator('input')

/** Opens a Done task from the archive by clicking the middle of its row. */
async function openArchivedTask(page: Page, taskID: string) {
  await page.getByTestId('done-archive-button').click()
  const archived = page.getByTestId(`done-archive-task-${taskID}`)
  await expect(archived).toBeVisible({ timeout: 10_000 })
  await archived.click()
}

const archivedHint = (page: Page) => page.getByTestId('archived-conversation-follow-up-hint')

/** createClaudeTask: a Claude task in the primary repository with the dependent task's description. */
const createClaudeTask = (playhouse: Playhouse, title: string): string =>
  playhouse.cli('task', 'create', '--title', title, '--prompt', dependentTaskPrompt, '--root', playhouse.repository('primary'), '--provider', 'claude').id

/** Hovers a point of an element given as a fraction of its size, as XCUICoordinate's normalized offset. */
async function hoverAt(locator: Locator, dx: number, dy: number) {
  const box = (await locator.boundingBox())!
  await locator.hover({ position: { x: box.width * dx, y: box.height * dy }, force: true })
}

/** hoverBoardCard: moves the pointer across a card, as a person would. */
async function hoverBoardCard(card: Locator) {
  await hoverAt(card, 0.3, 0.4)
  await hoverAt(card, 0.5, 0.5)
  await hoverAt(card, 0.6, 0.45)
}

const frameOf = async (locator: Locator) => {
  const box = (await locator.boundingBox())!
  return { x: Math.round(box.x * 2) / 2, y: Math.round(box.y * 2) / 2, width: Math.round(box.width * 2) / 2, height: Math.round(box.height * 2) / 2 }
}

const pendingCommentCount = (playhouse: Playhouse, taskID: string) => taskRecord(playhouse, taskID).pendingCommentCount

// MARK: - Suggested next prompts

const CLAUDE_NATIVE = 'test_prompt_suggestion_claude_native'
// case-contract: test_prompt_suggestion_claude_native | A Claude task's turn launches Claude Code with --prompt-suggestions, and the prompt_suggestion Claude Code reports a moment after the turn's result becomes the task's suggested next prompt, with source native and the finished turn's ID, without any fallback call. `conversation suggestion --send` sends exactly that text as the next user message through the normal send path, and the next turn's own suggestion replaces it under the new turn's ID. A draft and an unsent comment saved before `--send` stay the task's saved prompt and pending comment and are not sent with the suggestion, and a typed `conversation send` replaces the suggestion it answered with its own turn's. In the visible UI the suggestion shows as a chip above the composer once the turn ends and stays while the user types and leaves an unsent comment; clicking it sends only the suggestion as the user's message and leaves the typed text in the composer and the comment unsent, the chip is gone while that turn runs, and sending the typed text afterwards sends the comment with it and clears the next chip too.
test('test_prompt_suggestion_claude_native', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-suggestions')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const { page } = await launch(playhouse)
  const taskID = await openTaskAndSend(playhouse, page, 'Claude suggestion', 'claude', 'Tell me a very short dog story.')
  const chip = await waitForSuggestionChip(page, nativePromptSuggestion)
  const stored = storedSuggestion(playhouse, taskID)
  expect(stored).toBeTruthy()
  expect(stored?.source, "The chip shows Claude's own suggestion.").toBe('native')
  await attachScreenshot(page, CLAUDE_NATIVE, "Claude's suggested next prompt above the composer")
  await attachElementScreenshot(chip, CLAUDE_NATIVE, 'Suggested next prompt chip')

  // The chip stays while the user types, and clicking it sends only the suggestion.
  await replaceComposerText(page, promptSuggestionDraft)
  await sleep(1_000)
  expect(await chip.count(), 'The chip stays while the user has typed text.').toBe(1)
  await attachScreenshot(page, CLAUDE_NATIVE, "The chip stays above the user's typed text")

  // An unsent comment on the answer waits for the typed send too.
  const answer = page.locator('[data-testid^="assistant-message-"]').last()
  await expect(answer, "The agent's answer shows.").toBeVisible({ timeout: 10_000 })
  // answerText.click(); typeKey("a", .command): the answer's whole text, then the selection pill's Comment.
  await selectText(page, answer)
  await addCommentFromSelection(page, promptSuggestionComment)
  await expect.poll(() => pendingCommentCount(playhouse, taskID), { timeout: 10_000, message: 'The comment is saved as unsent.' }).toBe(1)
  expect(await chip.count(), 'The chip stays while a comment is unsent.').toBe(1)
  await attachScreenshot(page, CLAUDE_NATIVE, 'The chip stays with typed text and an unsent comment')

  const promptsBefore = playhouse.claudePrompts(executable).length
  // The fixture holds the sent turn as it starts, so the chip is checked while that turn runs.
  writeFileSync(executable + '.launch-pause', '')
  try {
    await chip.click()
    await expect.poll(() => existsSync(executable + '.launch-ready'), { timeout: 15_000, message: 'The sent turn starts.' }).toBe(true)
    await expect(chip, 'The chip goes away once its suggestion is sent.').toHaveCount(0, { timeout: 5_000 })
    await sleep(1_000)
    expect(await chip.count(), 'No chip shows while the sent turn runs.').toBe(0)
    expect(await composerText(page), 'The typed text stays in the composer.').toBe(promptSuggestionDraft)
    await attachScreenshot(page, CLAUDE_NATIVE, "The suggestion's turn runs with the typed text still in the composer")
  } finally {
    rmSync(executable + '.launch-pause', { force: true })
  }
  writeFileSync(executable + '.launch-release', '')
  const sentSince = () => playhouse.claudePrompts(executable).slice(promptsBefore)
  await expect.poll(() => sentSince().some(prompt => prompt.endsWith(nativePromptSuggestion)),
    { timeout: 30_000, message: 'Clicking the chip sends the suggestion to Claude.' }).toBe(true)
  expect(sentSince().some(prompt => prompt.includes(promptSuggestionDraft)), 'The typed text is not sent with the suggestion.').toBe(false)
  expect(sentSince().some(prompt => prompt.includes(promptSuggestionComment) || prompt.includes('playhouse-comment-context')),
    'The unsent comment is not sent with the suggestion.').toBe(false)
  expect(pendingCommentCount(playhouse, taskID), 'The comment stays unsent after the suggestion goes.').toBe(1)
  await expect.poll(() => historyTexts(playhouse, taskID).includes(nativePromptSuggestion),
    { timeout: 30_000, message: "The suggestion is the user's next message in the transcript." }).toBe(true)
  const sent = page.locator('[data-testid^="user-message-"]').filter({ hasText: nativePromptSuggestion }).first()
  await expect(sent, "The sent suggestion shows as the user's message bubble.").toBeVisible({ timeout: 15_000 })
  await attachScreenshot(page, CLAUDE_NATIVE, "The suggestion sent as the user's message")
  await attachElementScreenshot(sent, CLAUDE_NATIVE, "The sent suggestion as the user's message")

  // The suggestion's turn suggests again; sending the typed text clears that chip too.
  const next = await waitForSuggestionChip(page, nativePromptSuggestion)
  expect(await composerText(page), 'The typed text is still in the composer.').toBe(promptSuggestionDraft)
  for (const marker of ['.launch-ready', '.launch-release']) rmSync(executable + marker, { force: true })
  writeFileSync(executable + '.launch-pause', '')
  try {
    await page.getByTestId('send-message-button').click()
    await expect.poll(() => existsSync(executable + '.launch-ready'), { timeout: 15_000, message: 'The typed turn starts.' }).toBe(true)
    await expect(next, 'A typed send clears the suggestion.').toHaveCount(0, { timeout: 5_000 })
    expect(await composerText(page), 'The typed text is sent from the composer.').toBe('')
    await attachScreenshot(page, CLAUDE_NATIVE, "No chip while the typed message's turn runs")
  } finally {
    rmSync(executable + '.launch-pause', { force: true })
  }
  writeFileSync(executable + '.launch-release', '')
  await expect.poll(() => playhouse.claudePrompts(executable).some(prompt => prompt.includes(promptSuggestionDraft)),
    { timeout: 30_000, message: 'The typed send reaches Claude.' }).toBe(true)
  await expect.poll(() => playhouse.claudePrompts(executable).some(prompt => prompt.includes(promptSuggestionDraft) && prompt.includes(promptSuggestionComment)),
    { timeout: 30_000, message: 'The typed send carries the comment the suggestion left unsent.' }).toBe(true)
  await expect.poll(() => pendingCommentCount(playhouse, taskID), { timeout: 10_000, message: 'The typed send sends the comment.' }).toBe(0)
})

const EDIT = 'test_prompt_suggestion_edit_into_draft'
// case-contract: test_prompt_suggestion_edit_into_draft | `conversation suggestion --edit` puts the task's suggested next prompt in the composer draft without sending it: with no draft the task's saved prompt becomes the suggestion's text as an unsent draft, no turn starts and the suggestion stays. With a typed draft `--edit` fails with draft_exists and leaves the draft as it was, and `--edit --replace-draft` replaces the draft's text with the suggestion and keeps its image. With no suggestion `--edit` fails with no_suggestion, and an unknown task is rejected. Editing is Playhouse-owned and provider neutral (the suggestion and the draft are stored the same way for every provider), so one representative provider (Claude) covers it. In the visible UI the chip has an edit button beside its send arrow. With an empty composer clicking it puts the suggestion in the composer without sending it, and the draft is saved. With typed text it first asks whether to replace the draft: Keep Draft leaves the typed text, and Replace puts the suggestion in the composer and saves it as the draft. Nothing is sent until the user changes the text and sends it, which sends the edited text as the user's message.
test('test_prompt_suggestion_edit_into_draft', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-suggestion-edit')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const { page } = await launch(playhouse)
  const taskID = await openTaskAndSend(playhouse, page, 'Edit a suggestion', 'claude', 'Tell me a very short dog story.')
  const chip = await waitForSuggestionChip(page, nativePromptSuggestion)
  const edit = page.getByTestId('prompt-suggestion-edit-button')
  await expect(edit, 'The chip has an edit button beside its send arrow.').toBeVisible({ timeout: 5_000 })
  await expect(edit).toHaveAttribute('aria-label', 'Edit suggested prompt')
  const [chipFrame, editFrame] = [(await chip.boundingBox())!, (await edit.boundingBox())!]
  expect(Math.abs((editFrame.y + editFrame.height / 2) - (chipFrame.y + chipFrame.height / 2)), 'The edit button sits in the chip\'s row.').toBeLessThan(4)
  expect(editFrame.x, 'The edit button follows the send arrow.').toBeGreaterThanOrEqual(chipFrame.x + chipFrame.width - 2)
  await attachScreenshot(page, EDIT, 'Suggestion chip with its edit button')
  await attachRegionScreenshot(page, EDIT, [chip, edit], 'Send arrow and edit button in the suggestion chip')

  // With an empty composer, editing puts the suggestion there at once and sends nothing.
  const savedPrompt = () => taskRecord(playhouse, taskID).savedPrompt
  const confirmation = alertNamed(page, 'Replace your draft?')
  const promptsBefore = playhouse.claudePrompts(executable).length
  await edit.click()
  await expect.poll(() => composerText(page), { timeout: 5_000, message: 'Editing puts the suggestion in the empty composer.' }).toBe(nativePromptSuggestion)
  expect(await confirmation.count(), 'An empty composer is filled without asking.').toBe(0)
  await expect.poll(savedPrompt, { timeout: 10_000, message: 'The edited suggestion is saved as the draft.' }).toBe(nativePromptSuggestion)
  expect(await chip.count(), 'The chip stays until the next send.').toBe(1)
  expect(playhouse.claudePrompts(executable).length, 'Editing the suggestion sends nothing.').toBe(promptsBefore)
  await attachScreenshot(page, EDIT, 'The suggestion in the composer, ready to edit')

  // Typed text is replaced only after the user confirms.
  await replaceComposerText(page, promptSuggestionDraft)
  await expect.poll(savedPrompt, { timeout: 10_000, message: 'The typed text is saved as the draft before the edit.' }).toBe(promptSuggestionDraft)
  await edit.click()
  await expect(confirmation, 'Editing over typed text asks before replacing it.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, EDIT, 'Replace your draft? confirmation')
  await attachElementScreenshot(confirmation, EDIT, 'Replace draft confirmation choices')
  await page.getByTestId('keep-draft-for-suggestion-button').click()
  await expect(confirmation).toHaveCount(0, { timeout: 5_000 })
  expect(await composerText(page), 'Keep Draft leaves the typed text.').toBe(promptSuggestionDraft)
  await sleep(1_000)
  expect(savedPrompt(), 'Keep Draft leaves the saved draft.').toBe(promptSuggestionDraft)
  await edit.click()
  await expect(confirmation).toBeVisible({ timeout: 5_000 })
  await page.getByTestId('replace-draft-with-suggestion-button').click()
  await expect.poll(() => composerText(page), { timeout: 5_000, message: 'Replace puts the suggestion in the composer.' }).toBe(nativePromptSuggestion)
  await expect.poll(savedPrompt, { timeout: 10_000, message: 'The replaced draft is saved.' }).toBe(nativePromptSuggestion)
  await attachScreenshot(page, EDIT, 'Replace puts the suggestion in the composer')
  expect(playhouse.claudePrompts(executable).length, 'Replacing the draft sends nothing.').toBe(promptsBefore)

  // The user changes the suggestion and sends it themselves.
  const edited = nativePromptSuggestion + ' and report any failures'
  await replaceComposerText(page, edited)
  await page.getByTestId('send-message-button').click()
  await expect.poll(() => playhouse.claudePrompts(executable).slice(promptsBefore).some(prompt => prompt.endsWith(edited)),
    { timeout: 30_000, message: 'Sending sends the edited suggestion.' }).toBe(true)
  await expect.poll(() => historyTexts(playhouse, taskID).includes(edited), { timeout: 30_000, message: "The edited text is the user's next message." }).toBe(true)
  const sent = page.locator('[data-testid^="user-message-"]').filter({ hasText: edited }).first()
  await expect(sent, "The edited suggestion shows as the user's message bubble.").toBeVisible({ timeout: 15_000 })
  await attachScreenshot(page, EDIT, "The edited suggestion sent as the user's message")
})

const MISSING = 'test_prompt_suggestion_codex_missing_updates'
// case-contract: test_prompt_suggestion_codex_missing_updates | A Codex update after dismissal leaves no chip. Failed, null and absent updates each yield one generated suggestion for the new turn.
test('test_prompt_suggestion_codex_missing_updates', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const base = playhouse.codexFixture('ui-missing-updates-unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = base
  const control = base + '.prediction-mode'
  writeFileSync(control, 'hold')
  const { page } = await launch(playhouse)
  const taskID = await openTaskAndSend(playhouse, page, 'Missing updates', 'codex', 'Check hold')
  await expect.poll(() => existsSync(base + '.held'), { timeout: 30_000 }).toBe(true)
  playhouse.cli('conversation', 'suggestion', taskID, '--dismiss')
  rmSync(control)
  await expect.poll(() => existsSync(base + '.released'), { timeout: 10_000 }).toBe(true)
  await sleep(2_000) // several resolver polls, so a late store would show
  expect(storedSuggestion(playhouse, taskID)).toBeNull()
  expect(await chipOf(page).count()).toBe(0)
  await attachScreenshot(page, MISSING, 'Late prediction dismissed')
  const turns = new Set<string>()
  for (const mode of ['failed', 'null', 'absent']) {
    writeFileSync(control, mode)
    await sendFromComposer(page, 'Check ' + mode)
    await expect.poll(() => {
      const current = storedSuggestion(playhouse, taskID)
      const turn = current?.turnID
      if (current?.source !== 'generated' || typeof turn !== 'string' || turns.has(turn)) return false
      turns.add(turn)
      return true
    }, { timeout: 30_000 }).toBe(true)
    await waitForSuggestionChip(page, generatedPromptSuggestion)
  }
  await attachScreenshot(page, MISSING, 'Generated after absent prediction')
  const calls = readFileSync(base + '.minimal-calls', 'utf8').split('\n').filter(Boolean)
  expect(calls).toHaveLength(3)
})

const INLINE = 'test_prompt_suggestion_codex_inline'
// case-contract: test_prompt_suggestion_codex_inline | A legacy Codex answer carries a <next-prompt> tag without an instruction. When the server rejects prediction requests, Playhouse hides the tag from the stream and transcript and shows its text as an inline suggestion above the composer.
test('test_prompt_suggestion_codex_inline', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui-inline-suggestion-unique-turns-success')
  const { page } = await launch(playhouse)
  const taskID = await openTaskAndSend(playhouse, page, 'Codex suggestion', 'codex', 'Summarize the workspace.')
  const chip = await waitForSuggestionChip(page, inlinePromptSuggestion)
  expect(storedSuggestion(playhouse, taskID)?.source).toBe('inline')
  const answers = page.locator('[data-testid^="assistant-message-"]')
  await expect(answers.first(), "The agent's answer shows.").toBeAttached({ timeout: 15_000 })
  for (const answer of await answers.all()) {
    const text = `${(await answer.getAttribute('aria-label')) ?? ''} ${(await answer.textContent()) ?? ''}`
    for (const hidden of ['<next-prompt>', '</next-prompt>', inlinePromptSuggestion]) {
      expect(text.includes(hidden), `The shown answer leaves out the suggestion line (${hidden}): ${text}`).toBe(false)
    }
  }
  const stored = historyTexts(playhouse, taskID)
  expect(stored.some(text => text.includes('<next-prompt>') || text.includes('</next-prompt>') || text.includes(inlinePromptSuggestion)),
    'The stored answer has no suggestion line.').toBe(false)
  await attachScreenshot(page, INLINE, 'Codex answer without its tag and the inline suggestion chip')
  await attachElementScreenshot(chip, INLINE, 'Codex inline suggestion chip')
})

const GENERATED = 'test_prompt_suggestion_generated_fallback_minimal_context'
// case-contract: test_prompt_suggestion_generated_fallback_minimal_context | When a turn ends without its provider's own suggestion (a Codex answer with no tag, a Claude turn with no prompt_suggestion), Playhouse asks the provider's cheapest model once, and its answer becomes the suggestion with source generated. The call sends only the prompt-suggestion system prompt (a changed prompt-suggestion prompt is what it sends) and the agent's last message: on Codex an ephemeral, read-only thread in an empty folder whose base instructions are that prompt, on Codex's small model with no developer instructions, low effort, and the bare helper config an untitled task's title thread also uses: project docs, skill and app instructions, web search and the multi-agent, app, plugin and shell features turned off; on Claude Code a run on Haiku whose --system-prompt replaces Claude Code's own, with no tools, slash commands, setting sources or MCP servers, no appended instructions, settings or added folders, in an empty folder. The suggestion persists across a daemon restart. In the visible UI the generated suggestion shows as a chip above the composer.
test('test_prompt_suggestion_generated_fallback_minimal_context', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.codexFixture('ui-generated-suggestion-unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  writeFileSync(executable + '.no-inline', '')
  const { page } = await launch(playhouse)
  const taskID = await openTaskAndSend(playhouse, page, 'Generated suggestion', 'codex', 'Summarize the workspace.')
  const chip = await waitForSuggestionChip(page, generatedPromptSuggestion)
  expect(storedSuggestion(playhouse, taskID)?.source).toBe('generated')
  const calls = (existsSync(executable + '.minimal-calls') ? readFileSync(executable + '.minimal-calls', 'utf8') : '').split('\n').filter(Boolean)
    .flatMap(line => { try { return [JSON.parse(line)] } catch { return [] } })
  expect(calls, 'One minimal call generated the suggestion.').toHaveLength(1)
  const start = calls[0]?.threadStart
  expect(start).toBeTruthy()
  expect(typeof start.baseInstructions, "Playhouse's prompt replaces Codex's own.").toBe('string')
  expect(typeof start.developerInstructions === 'string', 'No task instructions reach the call.').toBe(false)
  await attachScreenshot(page, GENERATED, 'Playhouse-generated suggestion above the composer')
  await attachElementScreenshot(chip, GENERATED, 'Generated suggestion chip')
})

const DISABLED = 'test_prompt_suggestion_disabled_dismiss_and_failures'
// case-contract: test_prompt_suggestion_disabled_dismiss_and_failures | `settings get` reports prompt suggestions on by default, and `settings set-prompt-suggestions off` turns them off: a Claude turn then launches without --prompt-suggestions, a Codex thread's instructions carry no suggestion rule, no fallback call runs and no suggestion is shown; turning them on again restores them. `conversation suggestion --dismiss` clears a suggestion, after which `--send` fails with no_suggestion; an unknown task is rejected. A fallback call that fails (on Claude an error result, on Codex a failed turn) leaves no suggestion and records a diagnostic, and an OpenCode task never gets a suggestion. In the visible UI the chip hugs a short suggestion, ending in its send arrow, wraps a long one onto two lines within the composer's column, and has no dismiss button, and a CLI dismiss removes the shown chip, and the Settings toggle turns suggestions off (no chip after the next turn) and back on (the chip returns after the next turn). Reopening an unanswered conversation recovers a missing suggestion as generated without a send. Recovery respects dismissal and the off switch.
test('test_prompt_suggestion_disabled_dismiss_and_failures', async ({ playhouse }) => {
  test.setTimeout(420_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui-suggestions-off')
  let { app, page } = await launch(playhouse)
  const storedSetting = (): boolean | undefined => playhouse.cli('settings', 'get')?.promptSuggestions
  expect(storedSetting(), 'Suggestions are on by default.').toBe(true)
  const taskID = await openTaskAndSend(playhouse, page, 'Dismissed suggestion', 'claude', 'Tell me a very short dog story.')
  const chip = await waitForSuggestionChip(page, nativePromptSuggestion)
  const arrow = chip.getByTestId('prompt-suggestion-send-icon')
  await expect(arrow).toBeVisible()
  const textBox = (await chip.getByTestId('prompt-suggestion-text').boundingBox())!
  expect((await arrow.boundingBox())!.x).toBeGreaterThanOrEqual(textBox.x + textBox.width)
  await expect.poll(() => accentPixels(arrow), { timeout: 5_000, message: 'The chip ends in a send arrow.' }).toBeGreaterThan(10)
  await expect(page.getByTestId('prompt-suggestion-dismiss'), 'The chip has no dismiss button: clicking it sends.').toHaveCount(0)
  await attachElementScreenshot(chip, DISABLED, 'Suggestion chip with its send arrow')
  playhouse.cli('conversation', 'suggestion', taskID, '--dismiss')
  await expect(chip, 'A CLI dismiss removes the shown chip.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(() => storedSuggestion(playhouse, taskID), { timeout: 10_000, message: 'Dismissing clears the stored suggestion.' }).toBeNull()
  const noSuggestion = playhouse.cliFailure('conversation', 'suggestion', taskID, '--send')
  expect(noSuggestion.status).toBe(1)
  expect(noSuggestion.code).toBe('no_suggestion')
  await back(page)
  await openTask(page, 'Dismissed suggestion')
  await waitForConversationLoad(page)
  expect(await staysFalse(async () => await chipOf(page).count() > 0, 3_000)).toBe(true)
  expect(storedSuggestion(playhouse, taskID)).toBeNull()
  await attachScreenshot(page, DISABLED, 'Dismissed suggestion stays hidden after reopen')

  // Command-comma opens Workspace Settings over the conversation (the app menu's Settings item).
  const settings = await openSettings(app, page)
  const toggle = settingsPage(settings).getByTestId('prompt-suggestions-toggle')
  await expect(toggle, 'Settings should expose the prompt suggestions toggle.').toBeVisible({ timeout: 5_000 })
  await expect(toggle).toHaveAttribute('aria-checked', 'true')
  await toggle.click()
  await expect.poll(() => storedSetting(), { timeout: 10_000, message: 'The toggle turns suggestions off in the settings the CLI reads.' }).toBe(false)
  await expect(toggle).toHaveAttribute('aria-checked', 'false', { timeout: 5_000 })
  await attachSettings(app, settings, DISABLED, 'Workspace Settings with suggested next prompts turned off')
  await attachSettings(app, settings, DISABLED, 'Suggested next prompt toggle turned off', toggle)
  await closeSettings(app, settings)

  await sendFromComposer(page, 'Another short story.')
  await expect.poll(() => historyTexts(playhouse, taskID).some(text => text.includes('Another short story.')), { timeout: 30_000 }).toBe(true)
  await expect.poll(() => settledAfterTurn.includes(taskRecord(playhouse, taskID).status), { timeout: 60_000 }).toBe(true)
  await sleep(3_000)
  expect(await chip.count(), 'No chip shows while suggestions are off.').toBe(0)
  expect(storedSuggestion(playhouse, taskID)).toBeNull()
  await attachScreenshot(page, DISABLED, 'No suggestion chip while suggestions are off')
  // Reopening while suggestions are off must not recover one either.
  await back(page)
  await openTask(page, 'Dismissed suggestion')
  await waitForConversationLoad(page)
  expect(await staysFalse(async () => await chipOf(page).count() > 0, 3_000), 'Reopening while suggestions are off recovers no chip.').toBe(true)
  expect(storedSuggestion(playhouse, taskID), 'Recovery respects the off switch.').toBeNull()
  await attachScreenshot(page, DISABLED, 'No recovered suggestion while suggestions are off')

  // Back on through the same toggle: the next turn's suggestion shows again.
  const reopenedSettings = await openSettings(app, page)
  const reopened = settingsPage(reopenedSettings).getByTestId('prompt-suggestions-toggle')
  await expect(reopened).toBeVisible({ timeout: 5_000 })
  await expect(reopened, 'The toggle reopens showing suggestions off.').toHaveAttribute('aria-checked', 'false')
  await reopened.click()
  await expect.poll(() => storedSetting(), { timeout: 10_000, message: 'The toggle turns suggestions back on in the settings the CLI reads.' }).toBe(true)
  await expect(reopened).toHaveAttribute('aria-checked', 'true', { timeout: 5_000 })
  await attachSettings(app, reopenedSettings, DISABLED, 'Suggested next prompt toggle turned back on', reopened)
  await closeSettings(app, reopenedSettings)
  await back(page)
  await openTask(page, 'Dismissed suggestion')
  const recovered = await waitForSuggestionChip(page, generatedPromptSuggestion)
  expect(storedSuggestion(playhouse, taskID)?.source).toBe('generated')
  expect(historyTexts(playhouse, taskID)).not.toContain(generatedPromptSuggestion)
  await attachScreenshot(page, DISABLED, 'Conversation with recovered suggestion')
  await attachElementScreenshot(recovered, DISABLED, 'Recovered suggestion after reopen')
  await sendFromComposer(page, 'One more story.')
  const returned = await waitForSuggestionChip(page, nativePromptSuggestion)
  await attachElementScreenshot(returned, DISABLED, 'The chip returns after turning suggestions back on')
  // The chip hugs a short suggestion and wraps a long one inside the composer's column.
  const chipPanel = returned.locator('xpath=ancestor::*[@data-atom="Panel"][1]')
  const lines = () => page.getByTestId('prompt-suggestion-text').evaluate(element => Math.round(element.clientHeight / parseFloat(getComputedStyle(element).lineHeight)))
  const frame = async (locator: Locator) => (await locator.boundingBox())!
  const composerFrame = await frame(page.getByTestId('chat-composer'))
  // The column's 28-point side padding.
  const column = { x: composerFrame.x + 28, width: composerFrame.width - 56 }
  expect((await frame(chipPanel)).width, 'A short suggestion takes only the width it needs.').toBeLessThan(column.width / 2)
  expect(await lines()).toBe(1)
  const longSuggestion = `${playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE}.suggestion`
  writeFileSync(longSuggestion, longPromptSuggestion)
  await sendFromComposer(page, 'A longer story.')
  await waitForSuggestionChip(page, longPromptSuggestion)
  expect(await lines(), 'A long suggestion wraps onto two lines.').toBe(2)
  const [panel, sendArrow, edit] = [await frame(chipPanel), await frame(page.getByTestId('prompt-suggestion-send-icon')), await frame(page.getByTestId('prompt-suggestion-edit-button'))]
  expect(panel.x).toBeGreaterThanOrEqual(column.x - 1)
  expect(panel.x + panel.width, 'The wrapped chip stays within the composer.').toBeLessThanOrEqual(column.x + column.width + 1)
  expect(sendArrow.x + sendArrow.width, 'The send arrow ends the suggestion, before the edit button.').toBeLessThanOrEqual(edit.x)
  expect(edit.x + edit.width).toBeLessThanOrEqual(panel.x + panel.width + 1)
  await attachElementScreenshot(chipPanel, DISABLED, 'A long suggestion wraps within the composer')
  rmSync(longSuggestion)

  // A fresh view recovers too: an answer left without a suggestion, then a relaunch, so the
  // conversation opens through its first load rather than a kept-alive panel.
  playhouse.cli('settings', 'set-prompt-suggestions', 'off')
  await sendFromComposer(page, 'A last story.')
  await expect.poll(() => historyTexts(playhouse, taskID).some(text => text.includes('A last story.')), { timeout: 30_000 }).toBe(true)
  await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 60_000 }).toBe('Waiting Response')
  await expect.poll(() => storedSuggestion(playhouse, taskID), { timeout: 10_000, message: 'The last answer has no suggestion.' }).toBeNull()
  playhouse.cli('settings', 'set-prompt-suggestions', 'on')
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Dismissed suggestion')
  const fresh = await waitForSuggestionChip(page, generatedPromptSuggestion)
  expect(storedSuggestion(playhouse, taskID)?.source, 'A fresh open recovers the suggestion.').toBe('generated')
  expect(historyTexts(playhouse, taskID).includes(generatedPromptSuggestion), 'Recovery never sends.').toBe(false)
  await attachElementScreenshot(fresh, DISABLED, 'Recovered suggestion after a relaunch')
})

// MARK: - Done task follow-ups

const FOLLOW_UP = 'test_done_task_accepts_follow_up_conversation'
// case-contract: test_done_task_accepts_follow_up_conversation | A Done task keeps its conversation open: the UI shows the composer with an archived hint saying a follow-up reopens the task in a fresh worktree from the merge target, instead of a read-only notice; its changes read reports no changes rather than a Git error for the removed worktree, and switching its provider is rejected. A follow-up sent from a Done task moves it back to In Progress before the turn starts, so it shows in the board's In Progress column while the agent works, with a fresh worktree renewed for the removed one. The real provider turn runs in that fresh worktree and is told it as an active task worktree rather than that the task is archived; its completed outcome moves the task to Review, the removed worktree stays removed, and the follow-up and its reply persist in the history across fresh reads. A Done task with no worktree to renew (one with only a context root) reopens to In Progress for its follow-up the same way, keeps that root, and its completed outcome moves it to Review. Archive search excludes the task after it reopens and finds its follow-up message once the task is archived again.
test('test_done_task_accepts_follow_up_conversation', async ({ playhouse }) => {
  test.setTimeout(420_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const primary = playhouse.repository('primary')
  const { page } = await launch(playhouse)
  const title = 'Archived follow-up UI'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--repo', primary, '--merge-target', `${primary}=main`).id
  await openTask(page, title)
  await completeWithQuestionForm(playhouse, page, title, taskID)
  const record = taskRecord(playhouse, taskID).repositoryWorktrees?.[0]
  expect(record).toBeTruthy()
  const worktreePath: string = record.worktreePath
  const repositoryPath: string = record.repositoryPath
  expect(worktreePath).toBeTruthy()
  expect(repositoryPath).toBeTruthy()
  await back(page)
  await moveTaskToDone(page, playhouse, taskID)
  expect(existsSync(worktreePath), 'Moving to Done removes the managed worktree before the follow-up.').toBe(false)
  await page.getByTestId('done-archive-button').click()
  const archived = page.getByTestId(`done-archive-task-${taskID}`)
  await archiveSearch(page).click()
  await archiveSearch(page).fill('fixture-secret')
  await expect(archived).toBeVisible({ timeout: 10_000 })
  await archived.click()
  const hint = archivedHint(page)
  await expect(hint.first(), 'A Done task shows the archived follow-up hint above its composer.').toBeVisible({ timeout: 10_000 })
  await expect(hint, 'The icon and text form a single accessible hint.').toHaveCount(1)
  const hintText = `${(await hint.getAttribute('aria-label')) ?? ''} ${(await hint.textContent()) ?? ''}`
  expect(hintText.includes('a follow-up reopens this task in a fresh worktree from main'), `The hint names the merge target: ${hintText}`).toBe(true)
  await expect(page.getByTestId('workspace-changes-empty'), "A Done task's changes load as no changes.").toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('workspace-changes-error'), 'A Done task shows no Git error for its removed worktree.').toHaveCount(0)
  await expect(page.getByTestId('archived-conversation-read-only'), "A Done task's conversation is no longer read only.").toHaveCount(0)
  await expect(composer(page), 'A Done task keeps its composer for follow-up questions.').toBeVisible({ timeout: 10_000 })
  const providerMenu = page.getByTestId('conversation-provider-menu')
  await expect(providerMenu).toBeVisible({ timeout: 10_000 })
  await expect(providerMenu, 'A Done task still offers no provider switch.').toBeDisabled()
  const doneSwitch = playhouse.cliFailure('conversation', 'provider', taskID, 'set', 'claude')
  expect(doneSwitch.status).toBe(2)
  expect(doneSwitch.message ?? '').toContain('Done tasks are closed')
  await attachScreenshot(page, FOLLOW_UP, 'Done task keeps its composer with the archived follow-up hint')
  await attachElementScreenshot(hint, FOLLOW_UP, 'Archived hint says a follow-up reopens the task')

  const question = 'Which files did this archived task change?'
  let freshWorktreePath: string | undefined
  await completeWithQuestionForm(playhouse, page, title, taskID, {
    prompt: question,
    whileTurnHeld: async () => {
      // While the agent works on the follow-up, the task is back on the board.
      const running = taskRecord(playhouse, taskID)
      expect(running.status, 'A follow-up moves the Done task back to In Progress.').toBe('In Progress')
      const fresh: string | undefined = running.repositoryWorktrees?.[0]?.worktreePath
      expect(fresh).toBeTruthy()
      expect(fresh, 'The reopened task works in a fresh worktree.').not.toBe(worktreePath)
      expect(existsSync(fresh!), 'The fresh worktree exists while the follow-up runs.').toBe(true)
      freshWorktreePath = fresh
      await expect(archivedHint(page), 'The reopened task is no longer archived.').toHaveCount(0, { timeout: 10_000 })
      await expectTaskIn(page, title, 'In Progress')
      await attachScreenshot(page, FOLLOW_UP, 'Follow-up moves the Done task back to In Progress')
      await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), FOLLOW_UP, 'Reopened task card in the In Progress column')
      await openTask(page, title)
    }
  })
  const sentQuestion = transcriptMessage(page, question)
  await expect(sentQuestion, "The follow-up question stays in the task's conversation.").toBeAttached({ timeout: 10_000 })
  const replies = page.locator('[data-testid^="assistant-message-"]').and(page.getByRole('group', { name: fixtureAnswer, exact: true }))
  // The transcript renders lazily, so the first turn's reply may be scrolled out; the follow-up's
  // own reply is the one below the follow-up question.
  const followUpReplyBelowQuestion = async () => {
    const asked = await sentQuestion.boundingBox()
    if (!asked) return false
    for (const reply of await replies.all()) {
      const frame = await reply.boundingBox()
      if (frame && frame.y > asked.y + asked.height) return true
    }
    return false
  }
  await expect.poll(followUpReplyBelowQuestion, { timeout: 10_000, message: "The follow-up's reply appears below the follow-up question." }).toBe(true)
  const freshWorktree = freshWorktreePath
  expect(freshWorktree).toBeTruthy()
  const history = fixtureHistory(playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE!)
  const followUp = (history.turns ?? []).at(-1)
  expect(followUp).toBeTruthy()
  expect(String(followUp.userMessage ?? '').includes(question)).toBe(true)
  // macOS reaches /tmp through /private/tmp; the turn and the CLI may report either spelling.
  const samePath = (path: unknown) => String(path).replace(/^\/private\/tmp\//, '/tmp/')
  expect(samePath(followUp.cwd), 'The follow-up runs in the fresh worktree.').toBe(samePath(freshWorktree))
  const instructions = (history.threadResumeDeveloperInstructions ?? []).at(-1)
  expect(typeof instructions).toBe('string')
  expect(instructions.includes('This task is Done (archived)'), 'The follow-up runs as an active task.').toBe(false)
  expect(samePath(instructions).replaceAll('/private/tmp/', '/tmp/').includes(`Active task worktrees for edits: ${samePath(repositoryPath)} -> ${samePath(freshWorktree)}`)).toBe(true)
  expect(await archivedHint(page).count()).toBe(0)
  await attachScreenshot(page, FOLLOW_UP, 'Reopened task answers the follow-up in Review')
  await expectTaskIn(page, title, 'Review')
  const current = taskRecord(playhouse, taskID)
  expect(current.status, "The follow-up's completed outcome moves the reopened task to Review.").toBe('Review')
  expect(current.repositoryWorktrees?.[0]?.worktreePath).toBe(freshWorktree)
  expect(existsSync(worktreePath), 'The removed worktree stays removed.').toBe(false)
  // A fresh history load keeps the follow-up and both replies.
  await openTask(page, title)
  await expect(sentQuestion, 'The follow-up persists in the reopened conversation.').toBeAttached({ timeout: 10_000 })
  await expect.poll(followUpReplyBelowQuestion, { timeout: 10_000, message: "The follow-up's reply persists below it in the reopened conversation." }).toBe(true)
  await attachScreenshot(page, FOLLOW_UP, 'Reopened task keeps the follow-up and its reply')
  await back(page)

  await page.getByTestId('done-archive-button').click()
  await archiveSearch(page).fill('fixture-secret')
  await expect(page.getByTestId('done-archive-empty-state')).toBeVisible({ timeout: 10_000 })
  await page.getByTestId('clear-archive-search-button').click()
  await page.getByTestId('close-done-archive-button').click()
  await moveTaskToDone(page, playhouse, taskID)
  await page.getByTestId('done-archive-button').click()
  await archiveSearch(page).fill('files did this archived')
  await expect(archived).toBeVisible({ timeout: 10_000 })
  await page.getByTestId('clear-archive-search-button').click()
  await page.getByTestId('close-done-archive-button').click()

  // A task with only a context root has no worktree to renew; its follow-up still reopens it.
  const rootedTitle = 'Archived rooted follow-up UI'
  const rootedID: string = playhouse.cli('task', 'create', '--title', rootedTitle, '--prompt', fixtureTaskPrompt, '--root', primary).id
  await openTask(page, rootedTitle)
  await completeWithQuestionForm(playhouse, page, rootedTitle, rootedID)
  await back(page)
  await moveTaskToDone(page, playhouse, rootedID)
  await openArchivedTask(page, rootedID)
  await expect(archivedHint(page)).toBeVisible({ timeout: 10_000 })
  await completeWithQuestionForm(playhouse, page, rootedTitle, rootedID, {
    prompt: 'One more question.',
    whileTurnHeld: async () => {
      const running = taskRecord(playhouse, rootedID)
      expect(running.status, 'A follow-up reopens a Done task that has no worktree to renew.').toBe('In Progress')
      expect(running.repositoryWorktrees ?? []).toHaveLength(0)
      expect(running.workspaceRoots).toEqual([playhouse.stored(primary)])
      await expectTaskIn(page, rootedTitle, 'In Progress')
    },
    reloadConversationAfterTurn: true
  })
  await expectTaskIn(page, rootedTitle, 'Review')
  expect(taskRecord(playhouse, rootedID).status).toBe('Review')
})

const REOPEN_FAILURE = 'test_done_task_follow_up_reopen_failure_keeps_task_done'
// case-contract: test_done_task_follow_up_reopen_failure_keeps_task_done | A follow-up to a Done task whose merge target no longer exists cannot renew its removed worktree: the send fails with the missing merge target error, the task stays Done with no new worktree and no provider turn, and the follow-up is not left pending as a submitted prompt, so the UI composer keeps its text.
test('test_done_task_follow_up_reopen_failure_keeps_task_done', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const primary = playhouse.repository('primary')
  const target = 'reopen-failure-target'
  // Git in the profile's own fixture repository, which close() removes with the profile.
  git(primary, 'branch', target, 'main')
  try {
    const { page } = await launch(playhouse)
    const title = 'Reopen failure UI'
    const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
      '--repo', primary, '--merge-target', `${primary}=${target}`).id
    await openTask(page, title)
    await completeWithQuestionForm(playhouse, page, title, taskID)
    const record = taskRecord(playhouse, taskID).repositoryWorktrees?.[0]
    expect(record).toBeTruthy()
    const worktreePath: string = record.worktreePath
    expect(worktreePath).toBeTruthy()
    await back(page)
    await moveTaskToDone(page, playhouse, taskID)
    expect(existsSync(worktreePath)).toBe(false)
    git(primary, 'branch', '-D', target)
    const turnsBefore = (fixtureHistory(executable).turns ?? []).length
    await openArchivedTask(page, taskID)
    await expect(archivedHint(page)).toBeVisible({ timeout: 10_000 })
    const followUp = 'Can you follow up on this?'
    await composer(page).click()
    await page.keyboard.type(followUp)
    await page.getByTestId('send-message-button').click()
    const error = page.getByTestId('codex-chat-error')
    await expect(error, 'The failed reopen shows its error.').toBeVisible({ timeout: 15_000 })
    await expect(error).toContainText(`The merge target '${target}' doesn't exist`)
    await expect.poll(() => composerText(page), { timeout: 10_000, message: 'The composer keeps the failed follow-up.' }).toBe(followUp)
    expect(await archivedHint(page).count(), 'The task stays archived.').toBe(1)
    await attachScreenshot(page, REOPEN_FAILURE, 'Failed reopen keeps the Done task and the follow-up')
    await attachElementScreenshot(error, REOPEN_FAILURE, 'Missing merge target error')
    const current = taskRecord(playhouse, taskID)
    expect(current.status, 'A follow-up that cannot reopen the task leaves it Done.').toBe('Done')
    expect(current.repositoryWorktrees?.[0]?.worktreePath, 'A failed reopen creates no worktree.').toBe(worktreePath)
    expect(current.pendingSubmittedPrompt ?? null, 'The failed follow-up is not left pending.').toBeNull()
    expect((fixtureHistory(executable).turns ?? []).length, 'No provider turn runs.').toBe(turnsBefore)
    await back(page)
  } finally {
    if (git(primary, 'branch', '--list', target).trim()) git(primary, 'branch', '-D', target)
  }
})

const SETUP_FAILURE = 'test_done_task_follow_up_setup_failure_restores_draft'
// case-contract: test_done_task_follow_up_setup_failure_restores_draft | A Done task with only a context folder reopens without creating a worktree, but if that folder disappears and no default parent is configured, a bridge follow-up send fails before a provider turn starts; the task moves to Waiting Response, and the submitted prompt returns to its draft. The test then restores the folder so the UI can reopen the task and display the returned draft.
test('test_done_task_follow_up_setup_failure_restores_draft', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const contextRoot = join(playhouse.dataDirectory, 'removed-follow-up-context')
  mkdirSync(contextRoot, { recursive: true })
  const { page } = await launch(playhouse)
  const title = 'Missing follow-up root UI'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', contextRoot).id
  await openTask(page, title)
  await completeWithQuestionForm(playhouse, page, title, taskID)
  await back(page)
  await moveTaskToDone(page, playhouse, taskID)
  await openArchivedTask(page, taskID)
  await expect(composer(page)).toBeVisible({ timeout: 10_000 })
  rmSync(contextRoot, { recursive: true })
  playhouse.cli('settings', 'clear-parent')
  const followUp = 'Follow up after the context folder vanished.'
  const failure = playhouse.cliFailure('conversation', 'send', taskID, '--message', followUp)
  expect(failure.status).toBe(1)
  expect((failure.message ?? '').toLowerCase()).toContain('suggests repositories from')
  const current = taskRecord(playhouse, taskID)
  expect(current.status).toBe('Waiting Response')
  expect(current.pendingSubmittedPrompt ?? null).toBeNull()
  expect(current.hasUnsentDraft).toBe(true)
  expect(current.savedPrompt).toBe(followUp)
  expect(current.repositoryWorktrees ?? []).toHaveLength(0)
  mkdirSync(contextRoot, { recursive: true })
  await back(page)
  await expectTaskIn(page, title, 'Waiting Response')
  await attachScreenshot(page, SETUP_FAILURE, 'Failed archived follow-up moves to Waiting Response')
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), SETUP_FAILURE, 'Task card in Waiting Response after setup fails')
  await openTask(page, title)
  await expect.poll(() => composerText(page), { timeout: 10_000, message: 'The UI restores the submitted follow-up in the composer.' }).toBe(followUp)
  await attachScreenshot(page, SETUP_FAILURE, 'Failed setup restores the follow-up in the composer')
  await attachElementScreenshot(composer(page), SETUP_FAILURE, 'Restored follow-up draft in the composer')
})

// MARK: - Turns the CLI starts

const START = 'test_task_start_sends_backlog_task_with_its_description'
// The start sends through the shared ConversationManager.send as a dependency start does, so one
// representative provider (Claude) covers it.
// case-contract: test_task_start_sends_backlog_task_with_its_description | task start <task-id> starts a Backlog task at once with its saved description: it answers with the task In Progress, its description as the submitted prompt and no unsent draft, the turn runs with the task's provider and the task follows the ordinary lifecycle, keeping its description. Starting it again is refused as invalid_transition and sends nothing; a Backlog task with no description is refused as invalid_argument and stays in Backlog with no turn; an unknown task is not_found. In the window every Backlog card whose task hasn't started shows a Send arrow on its time row only while the pointer is over the card, anywhere on it (its padding and the arrow included), hiding it when the pointer moves away; the arrow's place in the row is kept while it is hidden, so showing it moves neither the card nor its time row, and clicking the middle of the card (its title) still opens the task without starting it. Clicking it on a card with no description raises the Couldn't start task alert saying the task has no description, and the task stays in Backlog with no turn; clicking it on a card with a description, also near its edge, anywhere in its target of at least 24 points each way around the 10-point arrow, starts the task without opening it: the card leaves Backlog with no Send arrow and the turn sends the description once. A start whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, which its card shows, and its description back as the unsent draft. The task and chat agents' help lists task start.
test('test_task_start_sends_backlog_task_with_its_description', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-backlog-start')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const prompts = () => playhouse.claudePrompts(executable)
  const status = (id: string) => taskRecord(playhouse, id).status
  const { page } = await launch(playhouse)
  const ready = createClaudeTask(playhouse, 'Ready step')
  const blank = createClaudeTask(playhouse, 'Blank step')
  playhouse.cli('task', 'prompt', blank, '--text', '')

  // Every unstarted Backlog card shows the Send arrow on its time row.
  const backlog = page.getByTestId('column-backlog')
  const readyCard = page.getByTestId(`task-card-${ready}`)
  const blankCard = page.getByTestId(`task-card-${blank}`)
  const send = page.getByTestId(`task-start-button-${ready}`)
  await expect(backlog).toBeVisible({ timeout: 10_000 })
  await expect(readyCard).toBeVisible({ timeout: 10_000 })
  await expect(blankCard).toBeVisible({ timeout: 10_000 })
  await expect(backlog.getByTestId(`task-card-${ready}`), 'Both tasks wait in Backlog.').toBeVisible({ timeout: 10_000 })
  const away = async () => {
    const [width, height] = await page.evaluate(() => [innerWidth, innerHeight])
    await page.mouse.move(width * 0.5, height * 0.98)
  }
  await away()
  await expect(send, 'Send stays hidden until the pointer is over the card.').toHaveCount(0, { timeout: 5_000 })

  // Clicking the middle of the card, its title, opens the task: nothing over the card's open
  // button takes the click.
  const title = page.getByTestId(`task-title-${ready}`)
  await expect(title).toBeVisible({ timeout: 5_000 })
  await title.click({ force: true })
  await expect(page.getByTestId('back-to-board-button'), "Clicking the card's title opens the task.").toBeVisible({ timeout: 10_000 })
  expect(status(ready), "Opening the task doesn't start it.").toBe('Backlog')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await expect(readyCard).toBeVisible({ timeout: 10_000 })
  await away()
  await expect(send).toHaveCount(0, { timeout: 5_000 })

  // The pointer anywhere on the card, its padding included, shows Send, and Send keeps its place
  // in the row reserved, so the card doesn't move.
  const createdTime = page.getByTestId(`task-created-time-${ready}`)
  await expect(createdTime).toBeVisible()
  const cardFrameBefore = await frameOf(readyCard)
  const timeFrameBefore = await frameOf(createdTime)
  await hoverAt(readyCard, 0.02, 0.5)
  await expect(send, "The pointer in the card's padding shows Send.").toBeVisible({ timeout: 10_000 })
  await expect(send).toHaveAttribute('aria-label', 'Send')
  expect(await frameOf(readyCard), "Showing Send doesn't resize the card.").toEqual(cardFrameBefore)
  expect(await frameOf(createdTime), "Showing Send doesn't move the time row.").toEqual(timeFrameBefore)
  const sendFrame = (await send.boundingBox())!, timeFrame = (await createdTime.boundingBox())!
  expect(Math.abs((sendFrame.y + sendFrame.height / 2) - (timeFrame.y + timeFrame.height / 2)), "Send sits on the card's time row.").toBeLessThan(12)
  expect(sendFrame.x, 'Send follows the time, on the right.').toBeGreaterThan(timeFrame.x + timeFrame.width)
  const cardBounds = (await readyCard.boundingBox())!
  expect(cardBounds.x + cardBounds.width - sendFrame.x - sendFrame.width).toBeLessThanOrEqual(18)
  expect(sendFrame.width, `Send's target is wider than its 10-point arrow: ${JSON.stringify(sendFrame)}.`).toBeGreaterThanOrEqual(24)
  expect(sendFrame.height, `Send's target is taller than its 10-point arrow: ${JSON.stringify(sendFrame)}.`).toBeGreaterThanOrEqual(24)
  for (const [dx, dy] of [[0.3, 0.3], [0.5, 0.5], [0.9, 0.15], [0.5, 0.95]]) {
    await hoverAt(readyCard, dx, dy)
    expect(await staysFalse(async () => await send.count() === 0, 500), `Send stays while the pointer moves over the card (${dx}, ${dy}).`).toBe(true)
  }
  await hoverBoardCard(readyCard)
  await attachElementScreenshot(readyCard, START, 'Hovered Backlog card with its Send arrow')
  // A capture can lay the page out again under the still pointer; a person's pointer keeps moving.
  await hoverBoardCard(readyCard)
  await expect(send, 'The hovered card shows Send.').toBeVisible({ timeout: 5_000 })
  await hoverAt(send, 0.5, 0.5)
  expect(await staysFalse(async () => await send.count() === 0, 500), 'Send stays while the pointer is over it.').toBe(true)
  await attachElementScreenshot(readyCard, START, 'Pointer over the Send arrow')
  const blankSend = page.getByTestId(`task-start-button-${blank}`)
  await hoverBoardCard(blankCard)
  await expect(blankSend, 'A card with no description shows Send too while hovered.').toBeVisible({ timeout: 10_000 })
  await expect(send, "Moving the pointer to another card hides the first card's Send.").toHaveCount(0, { timeout: 5_000 })
  await attachElementScreenshot(blankCard, START, 'Hovered Backlog card with no description, also with its Send arrow')
  await attachScreenshot(page, START, 'Board with sendable Backlog tasks')

  // Send on a task with no description says so and starts nothing. (The captures above can lay the
  // page out again under the still pointer, so the pointer moves over the card again first.)
  const promptsBeforeBlank = prompts()
  await hoverBoardCard(blankCard)
  await expect(blankSend).toBeVisible({ timeout: 5_000 })
  await blankSend.click()
  const alert = alertNamed(page, "Couldn't start task")
  await expect(alert, "Send on a task with no description raises the board's alert.").toBeVisible({ timeout: 15_000 })
  await expect(alert.getByText("Couldn't start task", { exact: true })).toBeVisible()
  await expect(alert, 'The alert says the task has no description.').toContainText('no description')
  await attachScreenshot(page, START, 'Send on a task with no description raises the alert')
  await alert.getByRole('button', { name: 'OK', exact: true }).click()
  await expect(alert).toHaveCount(0, { timeout: 5_000 })
  expect(status(blank), 'The task stays in Backlog.').toBe('Backlog')
  expect(prompts(), 'No turn starts for it.').toEqual(promptsBeforeBlank)
  await hoverBoardCard(blankCard)
  await expect(blankSend, 'Its card keeps the Send arrow.').toBeVisible({ timeout: 5_000 })

  // Send starts the task without opening it, with its saved description, once. A click near the
  // arrow's edge, inside its padded target, still presses Send.
  await hoverBoardCard(readyCard)
  await expect(send).toBeVisible({ timeout: 5_000 })
  const target = (await send.boundingBox())!
  await send.click({ position: { x: target.width / 2 + 9, y: target.height / 2 - 6 } })
  await expect.poll(() => status(ready), { timeout: 15_000, message: 'Send moves the task out of Backlog.' }).not.toBe('Backlog')
  expect(await page.getByTestId('board-title').count(), "Send doesn't open the task.").toBe(1)
  await expect(backlog.getByTestId(`task-card-${ready}`), 'The card leaves Backlog.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(() => settledAfterTurn.includes(status(ready)), { timeout: 60_000, message: 'The started task follows the ordinary lifecycle.' }).toBe(true)
  expect(prompts().filter(prompt => prompt === dependentTaskPrompt), 'The turn sends the saved description once.').toHaveLength(1)
  const finished = taskRecord(playhouse, ready)
  expect(finished.conversationProvider).toBe('claude')
  expect(finished.savedPrompt, 'The task keeps its description.').toBe(dependentTaskPrompt)
  await expect(readyCard).toBeVisible({ timeout: 10_000 })
  await hoverBoardCard(readyCard)
  expect(await staysFalse(async () => await send.count() > 0, 2_000), "A started task's card shows no Send.").toBe(true)
  await attachElementScreenshot(readyCard, START, 'Started card without its Send button')
  await attachScreenshot(page, START, 'Board after Send started the task')

  // The CLI refuses a second start, a task with no description and an unknown task.
  const again = playhouse.cliFailure('task', 'start', ready)
  expect(again.status).toBe(1)
  expect(again.code).toBe('invalid_transition')
  expect(prompts().filter(prompt => prompt === dependentTaskPrompt), "A started task isn't sent twice.").toHaveLength(1)
  const promptsBefore = prompts()
  const empty = playhouse.cliFailure('task', 'start', blank)
  expect(empty.status).toBe(2)
  expect(empty.code).toBe('invalid_argument')
  expect((empty.message ?? '').includes('no description')).toBe(true)
  expect(status(blank), 'A task with no description stays in Backlog.').toBe('Backlog')
  expect(prompts(), 'No turn starts for it.').toEqual(promptsBefore)
  const unknown = playhouse.cliFailure('task', 'start', randomUUID().toUpperCase())
  expect(unknown.status).toBe(3)
  expect(unknown.code).toBe('not_found')

  // A start whose turn can't begin leaves the task Blocked, its card saying why, with its
  // description back as the draft.
  const failing = createClaudeTask(playhouse, 'Missing provider step')
  const failingCard = page.getByTestId(`task-card-${failing}`)
  await expect(failingCard).toBeVisible({ timeout: 10_000 })
  await hoverBoardCard(failingCard)
  await expect(page.getByTestId(`task-start-button-${failing}`)).toBeVisible({ timeout: 10_000 })
  const claimed = playhouse.cliWith({ PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: 'none' }, 'task', 'start', failing)
  expect(claimed?.status, `task start failed: ${JSON.stringify(claimed)}`).toBe('In Progress')
  // The send's own failure handling can show Blocked first; the start's message follows it.
  await expect.poll(() => {
    const record = taskRecord(playhouse, failing)
    return record.status === 'Blocked' && String(record.statusMessage ?? '').startsWith("It couldn't start")
  }, { timeout: 30_000, message: "A start whose turn can't begin leaves the task Blocked saying so." }).toBe(true)
  const failed = taskRecord(playhouse, failing)
  expect(String(failed.statusMessage ?? '').includes("Claude Code wasn't found"), "The message names why it couldn't start.").toBe(true)
  expect(failed.savedPrompt).toBe(dependentTaskPrompt)
  expect(failed.hasUnsentDraft, 'The description waits as the draft for a retry.').toBe(true)
  expect(failed.pendingSubmittedPrompt ?? null).toBeNull()
  const failureMessage = page.getByTestId(`task-status-message-${failing}`)
  await expect.poll(async () => await failureMessage.count() > 0 && ((await failureMessage.textContent()) ?? '').trim().startsWith("It couldn't start"),
    { timeout: 15_000, message: "The card shows why it couldn't start." }).toBe(true)
  await hoverBoardCard(failingCard)
  expect(await staysFalse(async () => await page.getByTestId(`task-start-button-${failing}`).count() > 0, 2_000), 'A Blocked card shows no Send.').toBe(true)
  await attachElementScreenshot(failingCard, START, "Blocked card saying it couldn't start")

  // The task and chat agents' help lists it.
  for (const audience of ['task', 'chat']) {
    const help = playhouse.cliText('help', '--for', audience)
    expect(help.includes('playhouse task start <task-id>'), `The ${audience} agent's help lists task start.`).toBe(true)
  }
})

const SUBMITTED = 'test_task_prompt_submitted_starts_its_turn'
// The submitted prompt starts through the shared ConversationManager.send, as task start does, so
// one representative provider (Claude) covers it.
// case-contract: test_task_prompt_submitted_starts_its_turn | task prompt <task-id> --text <prompt> --status "In Progress" --submitted true starts the task's turn at once: it answers with the task In Progress and the prompt as its submitted prompt, and the turn sends that prompt once with the task's provider. A history read while the turn launches never takes it for a prompt a restart left behind. Prompts submitted this way to several tasks one after another each run their turn to its end (Review or Waiting Response) with a thread and no restart notice, and none is left In Progress. In the window, a task started this way while the app is open shows its prompt in the transcript and finishes its turn, and its board card leaves In Progress. A submission whose turn can't begin (its provider isn't installed) leaves the task Blocked with a status message saying it couldn't start and why, and the prompt back as the unsent draft, not In Progress.
test('test_task_prompt_submitted_starts_its_turn', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-submitted-prompt')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const status = (id: string) => taskRecord(playhouse, id).status
  const { page } = await launch(playhouse)
  const restartNotice = 'Playhouse restarted before'
  const taskIDs = [1, 2, 3].map(index => createClaudeTask(playhouse, `Submitted step ${index}`))
  await expect(page.getByTestId('column-backlog')).toBeVisible({ timeout: 10_000 })
  for (const [index, taskID] of taskIDs.entries()) {
    const started = playhouse.cli('task', 'prompt', taskID, '--text', `Submitted prompt ${index + 1}`, '--status', 'In Progress', '--submitted', 'true')
    expect(started.status, 'The submitted prompt answers with the task In Progress.').toBe('In Progress')
    expect(started.pendingSubmittedPrompt).toBe(`Submitted prompt ${index + 1}`)
  }
  // Opening the first task right away reconciles it while its turn launches.
  await openTask(page, 'Submitted step 1')
  await expect(transcriptMessage(page, 'Submitted prompt 1'), 'The task shows the prompt the CLI submitted.').toBeAttached({ timeout: 20_000 })
  await expect.poll(() => settledAfterTurn.includes(status(taskIDs[0])), { timeout: 60_000, message: "The submitted prompt's turn runs to its end." }).toBe(true)
  expect(await transcriptContains(page, restartNotice), "A launching turn isn't taken for one a restart left behind.").toBe(false)
  expect(await transcriptMessage(page, 'Submitted prompt 1').count(), 'The sent prompt stays in the transcript.').toBe(1)
  await attachScreenshot(page, SUBMITTED, 'Task started by the CLI shows its turn')
  await back(page)
  for (const [index, taskID] of taskIDs.entries()) {
    await expect.poll(() => settledAfterTurn.includes(status(taskID)), { timeout: 60_000, message: `Submitted step ${index + 1} runs its turn to its end.` }).toBe(true)
    const record = taskRecord(playhouse, taskID)
    expect(typeof record.claudeSessionID, "The submitted prompt's turn started a thread.").toBe('string')
    expect(String(record.statusMessage ?? '').includes(restartNotice)).toBe(false)
    await expect(page.getByTestId('column-in-progress').getByTestId(`task-card-${taskID}`), 'The card leaves In Progress.').toHaveCount(0, { timeout: 10_000 })
  }
  for (const index of [1, 2, 3]) {
    expect(playhouse.claudePrompts(executable).filter(prompt => prompt === `Submitted prompt ${index}`), 'Each submitted prompt is sent once.').toHaveLength(1)
  }
  await attachScreenshot(page, SUBMITTED, 'Board after the CLI-started turns finished')

  // A submission whose turn can't begin leaves the task Blocked, its card saying why, with its
  // prompt back as the draft.
  const failing = createClaudeTask(playhouse, 'Missing provider submission')
  playhouse.cli('task', 'draft', failing, '--text', '')
  const claimed = playhouse.cliWith({ PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: 'none' },
    'task', 'prompt', failing, '--text', 'Never runs', '--status', 'In Progress', '--submitted', 'true')
  expect(claimed?.status, `task prompt failed: ${JSON.stringify(claimed)}`).toBe('In Progress')
  await expect.poll(() => String(taskRecord(playhouse, failing).statusMessage ?? '').startsWith("It couldn't start"),
    { timeout: 30_000, message: "A submission whose turn can't begin says it couldn't start." }).toBe(true)
  const failed = taskRecord(playhouse, failing)
  expect(failed.status).toBe('Blocked')
  expect(String(failed.statusMessage ?? '').includes("Claude Code wasn't found"), "The message names why it couldn't start.").toBe(true)
  expect(failed.savedPrompt).toBe('Never runs')
  expect(failed.hasUnsentDraft, 'The prompt waits as the draft for a retry.').toBe(true)
  expect(failed.pendingSubmittedPrompt ?? null).toBeNull()
  await expect(page.getByTestId(`task-status-message-${failing}`), 'The card shows why the task couldn\'t start.').toBeVisible({ timeout: 10_000 })
  await attachElementScreenshot(page.getByTestId(`task-card-${failing}`), SUBMITTED, "Card of a submission whose turn couldn't start")
})

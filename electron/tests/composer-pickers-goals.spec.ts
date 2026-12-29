import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, card, dragToDone, expectTaskIn } from './support/board'
import { conversationTurnLock, isLockHeld } from './support/locks'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { openTask, ordinaryMessages, returnToBoard } from './support/transcript'
import { scrollTranscriptUntilExists } from './support/transcript-history'
import { fixtureHistory, transcriptMessage } from './support/transcript-live'
import { restartProvider } from './support/transcript-resume'
import { useOpenCodeFixture } from './support/transcript-opencode'
import { historyTexts, taskRecord } from './support/transcript-turns'

/**
 * The composer's pickers and goals (PlayhouseUITests+Cases11/12/19/20/37): the provider menu and
 * its sticky default, the model picker and its effort slider reaching Codex and Claude, Goal
 * entry keeping the draft, the active goal's row, and a native Codex prompt suggestion chip.
 * Each case drives the Electron composer (src/renderer/shell/composer) with the same identifiers
 * and the same provider fixtures, by executable name, as the native case.
 */

const mod = process.platform === 'linux' ? 'Control' : 'Meta'

/** relaunchApp: the window closes and opens again on the same profile and daemon. */
async function relaunch(playhouse: Playhouse, app: ElectronApplication) {
  await app.close()
  const next = await playhouse.launch()
  const page = await next.firstWindow()
  page.on('pageerror', error => console.error(error))
  return { app: next, page }
}

async function start(playhouse: Playhouse) {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  return { app, page }
}

const composer = (page: Page) => page.getByTestId('message-composer')
/** The composer's whole text: its accessibility value (CodeMirror renders only nearby lines and drops newlines). */
const composerText = async (page: Page) => (await composer(page).getAttribute('data-accessibility-value')) ?? ''
const providerMenu = (page: Page) => page.getByTestId('conversation-provider-menu')
const picker = (page: Page) => page.getByTestId('model-picker-menu')
/** isModeOn: the Plan or Goal toggle reports itself on. */
const isModeOn = async (page: Page, testID: string) => (await page.getByTestId(testID).getAttribute('data-accessibility-value')) === 'On'
/** The provider and model label above a reply (app.staticTexts["Codex · Sol"]). */
const replyLabel = (page: Page, text: string) =>
  page.locator('[data-testid^="assistant-provider-"]').filter({ hasText: new RegExp(`^\\s*${text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`) })

/** Types into the CodeMirror composer once it is shown. */
async function typeInComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await composer(page).click()
  await page.keyboard.type(text)
}

/** sendFromComposer: types the message, then presses an enabled Send. */
async function sendFromComposer(page: Page, text: string) {
  await typeInComposer(page, text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  // A new turn, not a steer: a turn the daemon briefly reserved (a refused CLI send) has settled.
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

/** Picks a provider from the composer's provider menu. */
async function chooseProvider(page: Page, provider: string) {
  await expect(providerMenu(page)).toBeEnabled({ timeout: 10_000 })
  await providerMenu(page).click()
  const item = page.getByTestId(`conversation-provider-${provider}`)
  await expect(item).toBeVisible({ timeout: 5_000 })
  await item.click()
}

/** chooseModelOption: clicks a row of the open model popover and checks it is the one now checked. */
async function chooseModelOption(page: Page, id: string) {
  const option = page.getByTestId(`model-option-${id}`)
  await expect(option, `The model popover lists model-option-${id}.`).toBeVisible({ timeout: 5_000 })
  await option.click()
  await expect(option, `The click checks model-option-${id}, not a row beside it.`).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
}

/** Clicks the effort slider near its trailing end, as the native case does (Extra High). */
async function chooseHighestEffort(page: Page) {
  const slider = page.getByTestId('model-effort-slider')
  await expect(slider).toBeVisible({ timeout: 5_000 })
  const box = (await slider.boundingBox())!
  await slider.click({ position: { x: box.width * 0.95, y: box.height / 2 } })
  await expect(page.getByTestId('selected-model-effort')).toHaveText('Extra High', { timeout: 5_000 })
}

/** The empty conversation's prompt naming the provider ("Send a message to Codex."). */
const emptyPrompt = (page: Page) => page.getByTestId('empty-conversation')
const modelPrompt = (page: Page) => page.getByTestId('model-prompt')

/**
 * completeCurrentTaskWithFixtureAnswers through the window: sends the prompt from the composer,
 * answers the Codex fixture's questions in the question form, reports the completed outcome
 * while the fixture holds the turn, and waits for Review and the released turn reservation.
 */
async function completeWithQuestionForm(playhouse: Playhouse, page: Page, taskID: string, prompt = 'Complete this task.') {
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE!
  const hold = `${executable}.outcome-hold`, active = `${executable}.outcome-active`, release = `${executable}.outcome-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  writeFileSync(hold, '120')
  try {
    await sendFromComposer(page, prompt)
    await expect(page.getByTestId('ai-question-form-title'), 'The fixture turn asks its questions.').toBeVisible({ timeout: 30_000 })
    await page.getByTestId('ai-question-option-color-Blue').click()
    // The TextField atom carries its identifier on the label around its input.
    await page.getByTestId('ai-question-answer-token').locator('input').fill('fixture-secret')
    await page.getByTestId('submit-ai-answers-button').click()
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The fixture should hold after receiving answers so the task outcome can be reported.' }).toBe(true)
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 10_000 }).toBe('In Progress')
    expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect(page.locator('[data-testid^="assistant-message-"][aria-label="Answers received: Blue / fixture-secret."]').first()).toBeVisible({ timeout: 10_000 })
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

const PROVIDER = 'test_conversation_provider_selection_persists_and_validates'

// case-contract: test_conversation_provider_selection_persists_and_validates | New tasks use the default provider from settings, which starts as Codex and rejects unknown providers, and task create can choose a provider explicitly and saves a --prompt description without starting the task, rejecting a blank or missing prompt; the UI shows that task in Backlog with the description unsent in its composer. A task without a conversation switches providers immediately; provider choice persists across fresh CLI/XPC reads and an app relaunch. Each provider's selected model becomes the default for conversations without an override; conversation-specific selections persist across provider switches and fresh CLI/XPC reads without reusing the other provider's model. Unknown providers and Done-task switches are rejected, and history has no provider boundary. A Claude task names Claude in the empty conversation and offers Goal mode, while an OpenCode task hides Goal mode and rejects Goal changes through CLI/XPC. Switching a task's provider also updates the sticky default provider for new tasks and chats.
test('test_conversation_provider_selection_persists_and_validates', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-provider-selection')
  // Installed so the window shows the OpenCode task as OpenCode's rather than falling back.
  useOpenCodeFixture(playhouse, 'opencode-fixture-provider-selection')
  const primary = playhouse.repository('primary')
  let { app, page } = await start(playhouse)

  expect(playhouse.cli('settings', 'get').defaultProvider, 'Existing installs keep Codex as the default provider.').toBe('codex')
  const unknownDefault = playhouse.cliFailure('settings', 'set-default-provider', 'gemini')
  expect(unknownDefault.status).toBe(2)
  expect(unknownDefault.code).toBe('invalid_argument')
  expect(playhouse.cliFailure('task', 'create', '--title', 'Unknown provider UI', '--prompt', fixtureTaskPrompt, '--root', primary, '--provider', 'gemini').status).toBe(2)

  const taskID = playhouse.createTaskFixture('Provider choice UI', { roots: [primary] })
  expect(taskRecord(playhouse, taskID).conversationProvider).toBe('codex')
  await openTask(page, 'Provider choice UI')
  await expect(providerMenu(page), 'The composer should offer a provider picker.').toBeVisible({ timeout: 10_000 })
  await expect(providerMenu(page)).toHaveAttribute('aria-label', /Codex/, { timeout: 10_000 })
  await expect(providerMenu(page)).toBeEnabled({ timeout: 10_000 })
  await expect(modelPrompt(page), "The empty conversation names Codex and its model's short name.").toHaveText('Send a message to Codex · Luna.', { timeout: 10_000 })
  playhouse.cli('conversation', 'model', taskID, 'set', 'codex-choice')

  await chooseProvider(page, 'claude')
  await expect(providerMenu(page), 'A task without a conversation switches immediately.').toHaveAttribute('aria-label', /Claude/, { timeout: 10_000 })
  await expect.poll(() => taskRecord(playhouse, taskID).conversationProvider, { timeout: 10_000 }).toBe('claude')
  await expect.poll(() => playhouse.cli('settings', 'get').defaultProvider, {
    timeout: 10_000, message: "Switching a task's provider updates the sticky default for new tasks and chats."
  }).toBe('claude')
  const followsID = playhouse.createTaskFixture('Provider follows switch UI', { roots: [primary] })
  expect(taskRecord(playhouse, followsID).conversationProvider, 'A new task defaults to the provider last chosen in any conversation, not Codex.').toBe('claude')
  // With none of its own Claude runs its default Sonnet: the built-in alias, or the listed release once the window has read Claude's list.
  const claudeModelID = playhouse.cli('conversation', 'model', taskID).modelID
  expect(['sonnet', 'claude-sonnet-5-5'], `Claude must not inherit the Codex model selection: ${claudeModelID}`).toContain(claudeModelID)
  playhouse.cli('conversation', 'model', taskID, 'set', 'claude-choice')
  await expect(emptyPrompt(page), 'The empty conversation names Claude.').toContainText('Send a message to Claude', { timeout: 10_000 })
  await expect(page.getByTestId('provider-boundary-claude'), 'Switching before any conversation records no boundary.').toHaveCount(0)

  await chooseProvider(page, 'codex')
  await expect(providerMenu(page)).toHaveAttribute('aria-label', /Codex/, { timeout: 10_000 })
  await expect(picker(page), 'Switching back to Codex should restore its visible model selection.').toHaveAttribute('aria-label', /codex-choice/, { timeout: 10_000 })
  expect(playhouse.cli('conversation', 'model', taskID).modelID).toBe('codex-choice')
  await chooseProvider(page, 'claude')
  await expect(providerMenu(page)).toHaveAttribute('aria-label', /Claude/, { timeout: 10_000 })
  await expect(picker(page), 'Switching back to Claude should restore its visible model selection.').toHaveAttribute('aria-label', /claude-choice/, { timeout: 10_000 })
  expect(playhouse.cli('conversation', 'model', taskID).modelID).toBe('claude-choice')
  expect(playhouse.cli('conversation', 'history', taskID).providerBoundaries ?? []).toHaveLength(0)

  await expect(page.getByTestId('conversation-plan-button'), 'Claude tasks show the Plan button.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId('conversation-goal-button'), 'Claude tasks offer Goal mode.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, PROVIDER, 'Claude task offers Plan and Goal with its own model')
  const openCodeID = playhouse.cli('task', 'create', '--title', 'OpenCode goal UI', '--prompt', fixtureTaskPrompt, '--provider', 'opencode').id as string
  expect(playhouse.cli('conversation', 'provider', openCodeID).supportsGoals).toBe(false)
  const goal = playhouse.cliFailure('conversation', 'goal', openCodeID, 'set', '--text', 'Ship it')
  expect(goal.status).toBe(1)
  expect(goal.code).toBe('invalid_transition')
  expect(goal.message ?? '').toContain('Goals are available only in Codex and Claude conversations')
  await returnToBoard(page)
  await openTask(page, 'OpenCode goal UI')
  await expect(composer(page), "The OpenCode task's composer loads.").toBeVisible({ timeout: 10_000 })
  await expect(providerMenu(page), "The window shows the task's OpenCode provider.").toHaveAttribute('aria-label', /OpenCode/, { timeout: 10_000 })
  await expect(page.getByTestId('conversation-goal-button'), 'OpenCode tasks hide the Goal button.').toHaveCount(0)
  await attachScreenshot(page, PROVIDER, 'OpenCode task hides Goal mode')

  await returnToBoard(page)
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Provider choice UI')
  await expect(providerMenu(page), 'The provider choice persists across an app relaunch.').toHaveAttribute('aria-label', /Claude/, { timeout: 10_000 })
  await expect(page.getByText('Send a message to Claude.', { exact: true })).toBeVisible({ timeout: 10_000 })
  await returnToBoard(page)

  playhouse.cli('settings', 'set-default-provider', 'claude')
  const explicit = playhouse.cli('task', 'create', '--title', 'Explicit Codex UI', '--prompt', fixtureTaskPrompt, '--root', primary, '--provider', 'codex')
  expect(explicit.conversationProvider, 'task create can choose a provider explicitly.').toBe('codex')
  const prompted = playhouse.cli('task', 'create', '--title', 'Prompted UI', '--root', primary, '--prompt', 'Full description of the work')
  expect(prompted.savedPrompt, 'task create --prompt saves the description.').toBe('Full description of the work')
  expect(prompted.status, 'A prompt on create must not start the task.').toBe('Backlog')
  expect(prompted.pendingSubmittedPrompt, 'A prompt on create must not be submitted.').toBeUndefined()
  await expectTaskIn(page, 'Prompted UI', 'Backlog')
  await openTask(page, 'Prompted UI')
  await expect(composer(page), "The created task's composer should hold its saved description.").toHaveText('Full description of the work', { timeout: 10_000 })
  await expect(page.getByTestId('empty-conversation'), 'A description saved on create must not have been sent.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, PROVIDER, 'Task created with a prompt shows its description unsent in the composer')
  await returnToBoard(page)
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 5_000 })
  expect(taskRecord(playhouse, prompted.id).status, 'Opening the task must not start it.').toBe('Backlog')
  const blankPrompt = playhouse.cliFailure('task', 'create', '--title', 'Blank prompt UI', '--root', primary, '--prompt', '   ')
  expect(blankPrompt.status).toBe(2)
  expect(blankPrompt.code, 'A blank --prompt is rejected.').toBe('invalid_argument')
  const missingPrompt = playhouse.cliFailure('task', 'create', '--title', 'Missing prompt UI', '--root', primary)
  expect(missingPrompt.status).toBe(2)
  expect(missingPrompt.code, 'A missing --prompt is rejected.').toBe('invalid_argument')

  // openNewTaskConversation
  await page.getByTestId('new-task-button').click()
  await expect(page.getByTestId('empty-conversation'), 'New Task should create and open an empty conversation.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-repository-search'), 'A new conversation should keep its repository picker closed.').toHaveCount(0)
  await expect(composer(page), 'A new conversation should focus the chat composer.').toBeVisible({ timeout: 10_000 })
  await expect(composer(page)).toBeFocused({ timeout: 5_000 })
  await page.keyboard.type('x')
  await expect(composer(page), 'The chat composer should receive keyboard input immediately.').toHaveText('x')
  await page.keyboard.press('Backspace')
  await expect(composer(page), 'The focus check should leave the new composer empty.').toHaveText('')
  await expect(page.getByTestId('create-task-button'), 'Direct creation should not show the New Task sheet.').toHaveCount(0)
  await expect(providerMenu(page), 'New tasks use the default provider from settings.').toHaveAttribute('aria-label', /Claude/, { timeout: 10_000 })
  // closeConversationRepositoryPicker
  if (await page.getByTestId('conversation-repository-search').count()) {
    await page.getByTestId('add-conversation-repository-button').click()
    await expect(page.getByTestId('conversation-repository-search'), 'The conversation repository picker should close.').toHaveCount(0, { timeout: 5_000 })
  }
  await returnToBoard(page)

  const doneTaskID = playhouse.createTaskFixture('Provider done UI', { roots: [playhouse.repository('secondary')] })
  playhouse.cli('conversation', 'provider', doneTaskID, 'set', 'codex')
  await openTask(page, 'Provider done UI')
  await completeWithQuestionForm(playhouse, page, doneTaskID)
  await returnToBoard(page)
  await dragToDone(page, card(page, 'Provider done UI'))
  await expect.poll(() => taskRecord(playhouse, doneTaskID).status, {
    timeout: 15_000, message: 'Dropping Provider done UI on the Done target should persist its Done status.'
  }).toBe('Done')
  await page.getByTestId('done-archive-button').click()
  const archived = page.getByTestId(`done-archive-task-${doneTaskID}`)
  await expect(archived).toBeVisible({ timeout: 10_000 })
  await archived.click()
  await expect(page.getByTestId('archived-conversation-follow-up-hint')).toBeVisible({ timeout: 10_000 })
  await expect(providerMenu(page)).toBeVisible({ timeout: 10_000 })
  await expect(providerMenu(page), "A Done task's conversation offers no provider switch.").toBeDisabled()
  await attachScreenshot(page, PROVIDER, 'Done task conversation offers no provider switch')
  const doneSwitch = playhouse.cliFailure('conversation', 'provider', doneTaskID, 'set', 'claude')
  expect(doneSwitch.status).toBe(2)
  expect(doneSwitch.message ?? '').toContain('Done tasks are closed')
  expect(taskRecord(playhouse, doneTaskID).conversationProvider).toBe('codex')
})

const CODEX_EFFORT = 'test_conversation_effort_dispatches_to_codex'

// case-contract: test_conversation_effort_dispatches_to_codex | The selected effort persists through CLI/XPC reads and reaches Codex turn/start collaborationMode.settings.reasoningEffort; a model's advertised effort limit rejects unsupported requests before history is created. The UI selects Extra High and sends a Sol turn, then sends a Luna turn; each stored reply stays attributed to the model its own turn ran on, and both replies show their stored timestamps after an app reload.
test('test_conversation_effort_dispatches_to_codex', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  let { app, page } = await start(playhouse)
  const taskID = playhouse.createTaskFixture('Codex effort UI', { roots: [playhouse.repository('primary')] })
  await openTask(page, 'Codex effort UI')
  await expect(modelPrompt(page), 'The empty conversation names Codex and its default model.').toHaveText('Send a message to Codex · Luna.', { timeout: 10_000 })
  await expect(picker(page)).toBeVisible({ timeout: 10_000 })
  await picker(page).click()
  await expect(page.getByTestId('model-picker-popover'), 'The model picker opens its popover.').toBeVisible({ timeout: 5_000 })
  await chooseHighestEffort(page)
  await chooseModelOption(page, 'gpt-6-sol')
  await picker(page).click()
  await expect(picker(page), 'Selecting another model updates its name instead of staying on the default.').toHaveAttribute('aria-label', /GPT-6 Sol/, { timeout: 10_000 })
  await expect(modelPrompt(page), 'The empty conversation follows the chosen model.').toHaveText('Send a message to Codex · Sol.', { timeout: 10_000 })
  await expect.poll(() => playhouse.cli('conversation', 'model', taskID).modelID, { timeout: 10_000 }).toBe('gpt-6-sol')
  await attachElementScreenshot(picker(page), CODEX_EFFORT, 'Model picker shows Sol at Extra High')
  const unsupported = playhouse.cliFailure('conversation', 'send', taskID, '--message', 'Unsupported effort.', '--model', 'gpt-6-mini')
  expect(unsupported.status).toBe(2)
  expect(unsupported.code).toBe('invalid_argument')
  expect(playhouse.cli('conversation', 'history', taskID).messages ?? []).toHaveLength(0)

  await sendFromComposer(page, 'Check Codex effort dispatch.')
  await expect(transcriptMessage(page, 'Answers received: Blue / fixture-secret.'), "The Codex fixture's reply should arrive.").toBeVisible({ timeout: 15_000 })
  await expect(replyLabel(page, 'Codex · Sol').first(), "The sent reply's label reflects the model actually selected for the turn.").toBeVisible({ timeout: 10_000 })
  await picker(page).click()
  await chooseModelOption(page, 'gpt-6-luna')
  await picker(page).click()
  // With a transcript the empty-state prompt is gone; the picker names the model.
  await expect(picker(page)).toHaveAttribute('aria-label', /GPT-6 Luna/, { timeout: 10_000 })
  await sendFromComposer(page, 'Check the next model.')
  const answers = page.locator('[data-testid^="assistant-message-"][aria-label="Answers received: Blue / fixture-secret."]')
  await expect.poll(() => answers.count(), { timeout: 15_000 }).toBeGreaterThanOrEqual(2)
  await expect(replyLabel(page, 'Codex · Sol').first(), 'The earlier reply keeps the model its own turn ran on.').toBeAttached()
  await expect(replyLabel(page, 'Codex · Luna').first(), 'The new turn is attributed to the model selected for that send.').toBeAttached({ timeout: 10_000 })
  await attachScreenshot(page, CODEX_EFFORT, 'Replies keep the model each turn ran on')
  // The latest ordinary reply is the one the user's turn got, not a reply to a status nudge.
  const replies = ordinaryMessages(playhouse.cli('conversation', 'history', taskID).messages ?? []).filter(message => message.role === 'assistant')
  const firstReplyID: string = replies[0]?.id
  const latestReplyID: string = replies.at(-1)?.id
  expect(firstReplyID).toBeTruthy()
  expect(latestReplyID).not.toBe(firstReplyID)
  expect(replies[0]?.modelID).toBe('gpt-6-sol')
  expect(replies.at(-1)?.modelID).toBe('gpt-6-luna')

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Codex effort UI')
  const timestamp = page.getByTestId(`message-time-${latestReplyID}`).first()
  await expect(timestamp, 'The stored timestamp survives an app reload.').toBeAttached({ timeout: 10_000 })
  await attachScreenshot(page, CODEX_EFFORT, 'Codex message timestamp')
  await attachElementScreenshot(timestamp, CODEX_EFFORT, 'Codex message timestamp detail')
  const firstReply = page.getByTestId(`assistant-message-${firstReplyID}`)
  expect(await scrollTranscriptUntilExists(page, firstReply), 'Scrolling up loads the earlier reply.').toBe(true)
  await expect(page.getByTestId(`message-time-${firstReplyID}`).first(), 'The earlier reply also shows its stored time after a reload.').toBeAttached()
  await expect(replyLabel(page, 'Codex · Sol').first(), "The earlier reply's model survives a reload.").toBeAttached()
  const turns: any[] = fixtureHistory(executable).turns ?? []
  expect(turns.at(-1)?.reasoningEffort).toBe('xhigh')
  expect(playhouse.cli('conversation', 'effort', taskID).effort).toBe('xhigh')
})

const CLAUDE_EFFORT = 'test_conversation_effort_dispatches_to_claude'

// case-contract: test_conversation_effort_dispatches_to_claude | Claude's model picker omits Default and aliases, showing Opus 5.5 resolved from Claude Code's bare alias entry as the concrete latest choice in place of the older Opus 5. Selecting it changes the prompt and reply label to Claude · Opus 5.5, and later model changes preserve the old reply's model attribution. The selected effort persists through CLI/XPC reads and reaches Claude Code as CLAUDE_CODE_EFFORT_LEVEL; the UI selects Extra High and sends a Claude fixture turn whose recorded environment value is xhigh.
test('test_conversation_effort_dispatches_to_claude', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const { page } = await start(playhouse)
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Claude effort UI', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await openTask(page, 'Claude effort UI')
  await expect(picker(page)).toBeVisible({ timeout: 10_000 })
  await picker(page).click()
  await expect(page.getByTestId('model-picker-popover'), 'The model picker opens its popover.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId('model-option-claude-opus-5-5'), 'The model popover should list the latest concrete Opus model.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId('model-option-default'), 'The Claude Default pseudo-model should not appear in the menu.').toHaveCount(0)
  await expect(page.getByTestId('model-option-opus'), 'The versioned Opus model should replace its alias.').toHaveCount(0)
  await expect(page.getByTestId('model-option-claude-opus-5'), 'The alias resolving to Opus 5.5 should supersede the older concrete Opus 5 entry.').toHaveCount(0)
  await expect(page.getByTestId('model-option-claude-opus-5-5'), 'The latest concrete Opus model should remain selectable.').toBeVisible()
  await attachScreenshot(page, CLAUDE_EFFORT, 'Claude model list shows the newest version of each family')
  await chooseModelOption(page, 'claude-opus-5-5')
  await picker(page).click()
  await expect(modelPrompt(page), 'The empty conversation names Claude and the selected model.').toHaveText('Send a message to Claude · Opus 5.5.', { timeout: 10_000 })
  await expect(picker(page)).toHaveAttribute('aria-label', /Opus 5\.5/, { timeout: 10_000 })
  await attachScreenshot(page, CLAUDE_EFFORT, 'Composer shows the selected Claude Opus 5.5 model')
  await picker(page).click()
  await chooseHighestEffort(page)
  await picker(page).click()
  await expect.poll(() => playhouse.cli('conversation', 'effort', taskID).effort, { timeout: 10_000 }).toBe('xhigh')
  await sendFromComposer(page, 'Check Claude effort dispatch.')
  await expect(transcriptMessage(page, 'OK.')).toBeVisible({ timeout: 15_000 })
  await expect(replyLabel(page, 'Claude · Opus 5.5').first()).toBeVisible({ timeout: 5_000 })
  await picker(page).click()
  await chooseModelOption(page, 'claude-sonnet-5-5')
  await picker(page).click()
  // With a transcript the empty-state prompt is gone; the picker names the model.
  await expect(picker(page)).toHaveAttribute('aria-label', /Sonnet 5\.5/, { timeout: 10_000 })
  await expect(replyLabel(page, 'Claude · Opus 5.5').first(), 'Changing the selected model must not relabel the earlier reply.').toBeVisible()
  await attachScreenshot(page, CLAUDE_EFFORT, 'Earlier reply keeps Opus 5.5 after switching to Sonnet')
  const turns: any[] = fixtureHistory(executable).turns ?? []
  expect(turns.at(-1)?.effort).toBe('xhigh')
  const args: string[] = turns.at(-1)?.arguments ?? []
  const modelIndex = args.indexOf('--model')
  expect(modelIndex).toBeGreaterThanOrEqual(0)
  expect(args[modelIndex + 1], 'The selected Claude model should reach Claude Code.').toBe('claude-opus-5-5')
  expect(playhouse.cli('conversation', 'effort', taskID).effort).toBe('xhigh')
})

const GOAL_DRAFT = 'test_entering_goal_mode_keeps_composer_draft'

// case-contract: test_entering_goal_mode_keeps_composer_draft | Entering and leaving Goal mode never discards the composer draft, on both providers that support goals (Codex and Claude). Through the CLI, a saved draft with its image stays the task's unsent draft after /goal runs through slash-commands, whose only effect is turning goal mode on and removing the typed command, and after reading the task's goal, and setting a goal from the kept draft makes it the objective (Codex reads it back; Claude receives it as its /goal command). In the window, a typed draft stays in the composer with its exact text and stays the saved task draft while the Goal button turns goal entry on, after it turns goal entry off again, after typing /goal after the draft, which removes only the typed command, when plan mode takes over from goal entry, and after reopening the task; sending it from goal entry makes it the goal's objective and clears the composer and the saved draft.
test('test_entering_goal_mode_keeps_composer_draft', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const claude = playhouse.claudeFixture('claude-fixture-goal-draft')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('goal-success')
  mkdirSync(join(playhouse.dataDirectory, 'codex-home'), { recursive: true })
  const { page } = await start(playhouse)
  /** The objectives of the /goal commands the Claude fixture received. */
  const claudeGoalCommands = (): string[] => (fixtureHistory(claude).turns ?? []).map((turn: any) => turn.goalCommand).filter((text: unknown) => typeof text === 'string')
  const draft = 'Keep this unsent draft: refactor the parser and cover its edge cases.'
  const primary = playhouse.repository('primary')

  for (const [provider, label] of [['codex', 'Codex'], ['claude', 'Claude']] as const) {
    const title = `${label} goal draft`
    const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', primary, '--provider', provider).id
    await openTask(page, title)
    const goalButton = page.getByTestId('conversation-goal-button')
    await expect(composer(page), `${label}: the composer loads.`).toBeVisible({ timeout: 15_000 })
    await expect(providerMenu(page), `The window shows the ${label} task.`).toHaveAttribute('aria-label', new RegExp(label), { timeout: 10_000 })
    await expect(goalButton, `${label} offers Goal mode.`).toBeVisible({ timeout: 10_000 })
    await composer(page).click()
    await page.keyboard.press(`${mod}+a`)
    await page.keyboard.press('Backspace')
    await page.keyboard.type(draft)
    const savedDraft = () => taskRecord(playhouse, taskID).savedPrompt as string | undefined
    const hasUnsentDraft = () => taskRecord(playhouse, taskID).hasUnsentDraft === true
    await expect.poll(() => savedDraft() === draft && hasUnsentDraft(), { timeout: 10_000, message: `${label}: the typed draft is autosaved.` }).toBe(true)
    /** The composer shows `text` and the saved draft holds it, and both stay so past the autosave delay. */
    const expectDraftKept = async (text: string, step: string) => {
      await expect.poll(() => composerText(page), { timeout: 5_000, message: `${label}: ${step} keeps the draft in the composer.` }).toBe(text)
      const deadline = Date.now() + 2_000
      while (Date.now() < deadline) {
        expect(await composerText(page), `${label}: ${step} keeps the draft in the composer.`).toBe(text)
        expect(savedDraft()?.trim(), `${label}: ${step} keeps the saved draft.`).toBe(draft)
        expect(hasUnsentDraft(), `${label}: ${step} keeps the saved draft unsent.`).toBe(true)
        await page.waitForTimeout(250)
      }
    }

    await goalButton.click()
    await expect.poll(() => isModeOn(page, 'conversation-goal-button'), { timeout: 5_000, message: `${label}: the Goal button turns goal entry on.` }).toBe(true)
    await expectDraftKept(draft, 'Turning goal entry on')
    await expect(page.getByTestId('send-message-button'), `${label}: the kept draft can be sent as the goal.`).toBeEnabled()
    await attachScreenshot(page, GOAL_DRAFT, `${label}: Goal entry on keeps the typed draft`)
    await goalButton.click()
    await expect.poll(() => isModeOn(page, 'conversation-goal-button'), { timeout: 5_000, message: `${label}: the Goal button turns goal entry off.` }).toBe(false)
    await expectDraftKept(draft, 'Turning goal entry off')
    await attachScreenshot(page, GOAL_DRAFT, `${label}: Goal entry off still shows the draft`)

    await composer(page).click()
    await page.keyboard.press(`${mod}+End`)
    await page.keyboard.type(' /go')
    await expect(page.getByTestId('slash-command-goal'), `${label}: typing /go offers /goal.`).toBeVisible({ timeout: 10_000 })
    await page.keyboard.press('Enter')
    await expect.poll(() => isModeOn(page, 'conversation-goal-button'), { timeout: 5_000, message: `${label}: choosing /goal turns goal entry on.` }).toBe(true)
    await expectDraftKept(draft + ' ', 'Choosing /goal')
    await attachScreenshot(page, GOAL_DRAFT, `${label}: /goal removes only the typed command`)

    await page.getByTestId('conversation-plan-button').click()
    await expect.poll(async () => await isModeOn(page, 'conversation-plan-button') && !(await isModeOn(page, 'conversation-goal-button')), {
      timeout: 5_000, message: `${label}: plan mode takes over from goal entry.`
    }).toBe(true)
    await expectDraftKept(draft + ' ', 'Plan mode taking over')
    await page.getByTestId('conversation-plan-button').click()
    await expect.poll(() => isModeOn(page, 'conversation-plan-button'), { timeout: 5_000 }).toBe(false)

    await returnToBoard(page)
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
    await openTask(page, title)
    await expect.poll(async () => (await composerText(page)).trim(), { timeout: 15_000, message: `${label}: reopening the task restores the kept draft.` }).toBe(draft)
    expect(savedDraft()?.trim()).toBe(draft)
    expect(hasUnsentDraft()).toBe(true)

    // Sent from goal entry, the kept draft is the goal's objective and leaves the composer.
    await goalButton.click()
    await expect.poll(() => isModeOn(page, 'conversation-goal-button'), { timeout: 5_000, message: `${label}: goal entry turns on again.` }).toBe(true)
    await page.getByTestId('send-message-button').click()
    if (provider === 'codex') {
      await expect.poll(() => { try { return playhouse.cli('conversation', 'goal', taskID, 'get')?.objective } catch { return undefined } }, {
        timeout: 20_000, message: "Codex: the kept draft becomes the goal's objective."
      }).toBe(draft)
    } else {
      await expect.poll(() => claudeGoalCommands().includes(draft), { timeout: 30_000, message: 'Claude: the kept draft is sent as /goal with it as the objective.' }).toBe(true)
    }
    await expect.poll(async () => (await composerText(page)) === '' && !hasUnsentDraft(), {
      timeout: 15_000, message: `${label}: the sent goal leaves the composer and the saved draft.`
    }).toBe(true)
    await attachScreenshot(page, GOAL_DRAFT, `${label}: the kept draft was sent as the goal`)
    await returnToBoard(page)
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  }
})

const GOAL_LIFECYCLE = 'test_thread_goal_lifecycle_persists_through_cli_xpc'

// case-contract: test_thread_goal_lifecycle_persists_through_cli_xpc | CLI/XPC Goal set/get/pause/resume/clear persist the objective and lifecycle state across fresh connections and enable the Goals app-server feature; setting a first Goal on an Untitled task generates and persists its title from the objective before the Goal starts, while title failure uses the first eight objective words as fallback; setting the same active Goal preserves its timer generation, clearing then setting another Goal creates a new generation with a fresh baseline, setting a Goal moves the task to In Progress, and invalid blank objectives preserve the current Goal. The UI shows the generated title after reopening the task and restores saved Goals; the opt-in live Codex integration confirms native startup, verifies the first Goal retains its elapsed duration, restores a legacy completion without timing metadata, and confirms a second Goal timer begins near zero; renders each achieved summary as a conversation item that visibly moves with scrolling and is anchored to its completing turn, verifies a later user follow-up appears after the prior achievement through turn completion, and preserves both items and their ordering in the read-only Done archive. Native turn activation is owned by the retained GUI runtime. Resuming a paused Goal in a fresh Codex provider loads the thread with the task's instructions and model.
test('test_thread_goal_lifecycle_persists_through_cli_xpc', async ({ playhouse }) => {
  test.setTimeout(240_000)
  // The fixture path of the native case; its live Codex path is live_codex_goal_lifecycle (live-providers.spec.ts).
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('goal-success')
  mkdirSync(join(playhouse.dataDirectory, 'codex-home'), { recursive: true })
  let { app, page } = await start(playhouse)
  const displayedTitle = 'Generated fixture title'
  const taskID = playhouse.createTaskFixture('Untitled task', { roots: [playhouse.repository('primary')] })
  const objective = 'Write a short two-line song about a dog, mark this Goal complete, and finish the task with no follow-up needed.'
  playhouse.cli('conversation', 'goal', taskID, 'set', '--text', objective)
  playhouse.cli('conversation', 'goal', taskID, 'pause')
  await openTask(page, displayedTitle)
  const title = page.getByTestId('task-view-title')
  await expect(title, 'The first Goal should generate and display the task title.').toHaveText(displayedTitle, { timeout: 10_000 })
  await attachScreenshot(page, GOAL_LIFECYCLE, 'First Codex Goal generates the task title')
  await attachElementScreenshot(title, GOAL_LIFECYCLE, 'Generated task title close up')

  const row = page.getByTestId('active-goal-progress-row')
  const goalTitle = page.getByTestId('active-goal-title')
  await expect(row).toBeVisible({ timeout: 10_000 })
  await expect(goalTitle).toContainText('Paused goal')
  await expect(goalTitle).toContainText(objective)
  const expandButton = page.getByTestId('goal-expand-button')
  await expect(expandButton, 'The goal row starts collapsed.').toHaveAttribute('aria-label', 'Expand goal')
  await expect(page.getByTestId('active-goal-details')).toHaveCount(0)
  await expandButton.click()
  await expect(page.getByTestId('active-goal-details'), 'Expanding the goal shows its objective in full.').toContainText(objective)
  await expect(expandButton).toHaveAttribute('aria-label', 'Collapse goal')
  await attachElementScreenshot(row.locator('xpath=..'), GOAL_LIFECYCLE, 'Expanded goal details')
  await expandButton.click()
  await expect(page.getByTestId('active-goal-details'), 'Collapsing the goal hides the details.').toHaveCount(0)
  await attachElementScreenshot(row, GOAL_LIFECYCLE, 'Paused goal row')

  // enterGoalMode
  const goalButton = page.getByTestId('conversation-goal-button')
  await expect(goalButton).toBeVisible({ timeout: 10_000 })
  if (!(await isModeOn(page, 'conversation-goal-button'))) await goalButton.click()
  await expect.poll(() => isModeOn(page, 'conversation-goal-button'), { timeout: 5_000, message: 'The Goal button should open the goal entry.' }).toBe(true)
  await page.getByTestId('send-message-button').click()
  await expect(page.getByTestId('codex-chat-error'), 'Sending a blank Goal shows the length error.').toContainText('4,000 characters', { timeout: 5_000 })
  const blank = playhouse.cliFailure('conversation', 'goal', taskID, 'set', '--text', '   ')
  expect(blank.status).toBe(2)
  expect(blank.code).toBe('invalid_argument')
  expect(blank.message ?? '').toContain('4,000 characters')
  expect(playhouse.cli('conversation', 'goal', taskID, 'get')?.objective, 'A blank objective preserves the current Goal.').toBe(objective)
  await expect(goalTitle).toContainText(objective)
  await expect(goalTitle).toContainText('Paused goal')

  if (process.platform === 'darwin') for (const action of ['clear', 'pause-resume']) {
    const button = page.getByTestId('goal-' + action + '-button')
    await expect(button.locator('[data-atom="Icon"]')).toHaveCSS('color', /rgba?\((255, 255, 255|0, 0, 0)/)
    await expect(button.locator('.emphasis')).toHaveCount(0)
  }
  await page.getByTestId('goal-clear-button').click()
  await expect(row).toHaveCount(0, { timeout: 5_000 })
  await app.close()
  const replacement = 'Write a short rhyme about a cat.'
  playhouse.cli('conversation', 'goal', taskID, 'set', '--text', replacement)
  playhouse.cli('conversation', 'goal', taskID, 'pause')
  ;({ app, page } = await start(playhouse))
  await openTask(page, displayedTitle)
  await expect(page.getByTestId('active-goal-progress-row'), 'A replacement Goal should be restored after a CLI/XPC set.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('active-goal-title')).toContainText(replacement)
  const replacementTimer = page.getByTestId('goal-elapsed-time')
  await expect(replacementTimer, 'The replacement Goal shows its elapsed time.').toBeVisible({ timeout: 10_000 })
  const replacementTimerText = (await replacementTimer.textContent())?.trim() ?? ''
  expect(replacementTimerText, `Expected a replacement Goal timer in seconds, got: ${replacementTimerText}`).toMatch(/^\d+s$/)
  expect(Number(replacementTimerText.slice(0, -1)), "A Goal created after clearing should not inherit the cleared Goal's time.").toBeLessThanOrEqual(5)
  await attachScreenshot(page, GOAL_LIFECYCLE, 'Replacement Goal restored after relaunch')
  await page.getByTestId('goal-clear-button').click()
  await expect(page.getByTestId('active-goal-progress-row')).toHaveCount(0, { timeout: 5_000 })
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, displayedTitle)
  await expect(composer(page)).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('active-goal-progress-row'), 'A cleared Goal must stay cleared after reopening the task.').toHaveCount(0, { timeout: 10_000 })
  await attachScreenshot(page, GOAL_LIFECYCLE, 'Cleared Goal stays cleared after relaunch')

  // Resuming a paused Goal in a fresh provider is what loads the thread, and the turns the Goal
  // then runs on its own use what it was loaded with: the task's instructions and model.
  playhouse.cli('conversation', 'goal', taskID, 'set', '--text', replacement)
  playhouse.cli('conversation', 'goal', taskID, 'pause')
  playhouse.cli('conversation', 'model', taskID, 'set', 'gpt-6-sol')
  // Unlike Codex, this fixture doesn't announce a Goal change, so the task is opened again to read it.
  await returnToBoard(page)
  await openTask(page, displayedTitle)
  const resumedTitle = page.getByTestId('active-goal-title')
  await expect(resumedTitle, 'The reopened task shows the Goal the CLI set and paused.').toContainText('Paused goal', { timeout: 10_000 })
  await restartProvider(playhouse, executable)
  const resumedModels = (): unknown[] => fixtureHistory(executable).threadResumeModels ?? []
  const resumesBefore = resumedModels().length
  await page.getByTestId('goal-pause-resume-button').click()
  await expect.poll(() => resumedModels().length, { timeout: 15_000, message: 'Resuming the Goal in a fresh provider loads the thread.' }).toBeGreaterThan(resumesBefore)
  expect(resumedModels().at(-1), "A resumed Goal's thread loads with the task's model.").toBe('gpt-6-sol')
  expect(String(fixtureHistory(executable).threadResumeDeveloperInstructions?.at(-1) ?? ''), "A resumed Goal's thread loads with the task's instructions.").toContain('task outcome')
  await expect(resumedTitle.filter({ hasText: 'Paused goal' }), 'The Goal is no longer paused.').toHaveCount(0, { timeout: 10_000 })
  await attachScreenshot(page, GOAL_LIFECYCLE, 'Goal resumed in a fresh provider')
})

const SUGGESTION = 'test_prompt_suggestion_codex_native'
const nativePromptSuggestion = 'Run the fixture tests next'

/** waitForPromptSuggestionChip: the chip once it shows `text`, after the turn that suggested it ended. */
async function waitForSuggestionChip(page: Page, text: string, timeout = 40_000): Promise<Locator> {
  const chip = page.getByTestId('prompt-suggestion-chip')
  await expect(chip, `The suggestion ${text} should show above the composer.`).toBeVisible({ timeout })
  await expect(chip).toContainText(text, { timeout })
  return chip
}

// case-contract: test_prompt_suggestion_codex_native | Codex receives one prediction request for the completed thread and turn without an inline rule. Only the first matching update becomes a native suggestion. The chip waits for a click before it sends the suggested text.
test('test_prompt_suggestion_codex_native', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.codexFixture('ui-native-suggestion-unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const { page } = await start(playhouse)
  // openTaskAndSend
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Codex suggestion', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'codex').id
  playhouse.cli('task', 'draft', taskID, '--text', '')
  await openTask(page, 'Codex suggestion')
  await sendFromComposer(page, 'Summarize the workspace.')

  const chip = await waitForSuggestionChip(page, nativePromptSuggestion)
  expect(playhouse.cli('conversation', 'suggestion', taskID)?.source).toBe('native')
  expect(historyTexts(playhouse, taskID)).not.toContain(nativePromptSuggestion)
  const methods = readFileSync(executable + '.methods', 'utf8').split('\n')
  expect(methods.filter(method => method === 'thread/prediction/request')).toHaveLength(1)
  const instructions = String(fixtureHistory(executable).threadStartDeveloperInstructions ?? '')
  expect(instructions).not.toContain('<next-prompt>')
  await attachElementScreenshot(chip, SUGGESTION, 'Native prediction')
  await attachScreenshot(page, SUGGESTION, 'Codex native suggestion')
  await chip.click()
  await expect.poll(() => historyTexts(playhouse, taskID).includes(nativePromptSuggestion), { timeout: 30_000 }).toBe(true)
  const sent = page.locator('[data-testid^="user-message-"]').filter({ hasText: nativePromptSuggestion }).first()
  await expect(sent).toBeVisible({ timeout: 15_000 })
  await attachElementScreenshot(sent, SUGGESTION, 'Sent prediction')
  await attachScreenshot(page, SUGGESTION, 'Codex suggestion sent')
})

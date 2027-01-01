import type { Locator, Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, expectTaskIn } from './support/board'
import { addCommentFromSelection, selectText } from './support/comments'
import { conversationTurnLock, isLockHeld } from './support/locks'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { expectInlineQuestionForm, openTask, ordinaryMessages, returnToBoard, revealWholeTranscript } from './support/transcript'
import { revealInConversation, scrollTranscriptUntilExists } from './support/transcript-history'
import { fixtureHistory, noTurnIsRunning, transcriptContains, transcriptMessage, waitForStableFrame } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'
import { expandActivityDetails } from './support/transcript-tools'
import { cliResponse, taskRecord, taskStatus } from './support/transcript-turns'

/**
 * The composer's questions, provider switch, model picker and Claude goal cases
 * (PlayhouseUITests+Cases13/20/21/22/35): empty Claude and Codex question requests, a Claude
 * Plan-mode question and a Codex secret question recovered after their provider processes end,
 * the settled provider switch and its boundary, the filtered model list, the model a Codex
 * conversation keeps, the model shown being the model sent, the model cache's refreshes, and
 * Claude's native /goal command. Each case drives the Electron composer
 * (src/renderer/shell/composer) with the native identifiers and the native provider fixtures, by
 * executable name. The question form renders inline, as the transcript's last row.
 */

const mod = process.platform === 'linux' ? 'Control' : 'Meta'
const el = (page: Page, id: string) => page.getByTestId(id)
const questionForm = (page: Page) => el(page, 'conversation-user-input-request')
const composer = (page: Page) => el(page, 'message-composer')
/** The composer's whole text: its accessibility value (CodeMirror renders only nearby lines). */
const composerText = async (page: Page) => (await composer(page).getAttribute('data-accessibility-value')) ?? ''
const providerMenu = (page: Page) => el(page, 'conversation-provider-menu')
const picker = (page: Page) => el(page, 'model-picker-menu')
const pickerLabel = async (page: Page) => (await picker(page).getAttribute('aria-label')) ?? ''
const modelPrompt = (page: Page) => el(page, 'model-prompt')
const isModeOn = async (page: Page, testID: string) => (await el(page, testID).getAttribute('data-accessibility-value')) === 'On'
/** A question's text shown in the open question form, as the native `app.staticTexts[text]`. */
const shownQuestion = (page: Page, text: string) => questionForm(page).getByText(text, { exact: true })
/** The provider and model label above a reply (app.staticTexts["Codex · Sol"]). */
const replyLabel = (page: Page, text: string) =>
  page.locator('[data-testid^="assistant-provider-"]').filter({ hasText: new RegExp(`^\\s*${text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`) })
/** transcriptMessages(role, text): messages of one role whose label is exactly `text`. */
const roleMessages = (page: Page, role: 'user' | 'assistant', text: string) =>
  page.locator(`[data-testid^="${role}-message-"]`).and(page.getByRole('group', { name: text, exact: true }))
const sameTask = (value: unknown, taskID: string) => String(value ?? '').toUpperCase() === taskID.toUpperCase()

async function start(playhouse: Playhouse) {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  return { app, page }
}

/** Types into the CodeMirror composer and presses an enabled Send, as the native case types and clicks Send. */
async function sendFromComposer(page: Page, text: string) {
  await expect(composer(page)).toBeVisible({ timeout: 15_000 })
  await composer(page).click()
  await page.keyboard.type(text)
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

/** enterGoalMode: the Goal button opens the goal entry. */
async function enterGoalMode(page: Page) {
  const goal = el(page, 'conversation-goal-button')
  await expect(goal, 'The composer should show its Goal button.').toBeVisible({ timeout: 10_000 })
  if (!(await isModeOn(page, 'conversation-goal-button'))) await goal.click()
  await expect.poll(() => isModeOn(page, 'conversation-goal-button'), { timeout: 5_000, message: 'The Goal button should open the goal entry.' }).toBe(true)
}

/** selectQuestionOption: the option settles in view, is clicked and reports itself selected. */
async function selectQuestionOption(option: Locator, name: string) {
  await expect(option, `Question option is missing: ${name}`).toBeVisible({ timeout: 5_000 })
  expect(await waitForStableFrame(option), `Question option should settle in place: ${name}`).toBe(true)
  await option.scrollIntoViewIfNeeded()
  await option.click()
  await expect(option, `Clicking the question option should select it: ${name}`).toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
}

/** selectQuestionOption(label): the form's option button named `label`. */
const optionNamed = (page: Page, label: string) => questionForm(page).getByRole('button', { name: label, exact: true }).first()

/** typeIntoField: focuses a question's text field (TextField wraps its input) and types. */
async function typeIntoField(page: Page, id: string, text: string) {
  const input = el(page, id).locator('input')
  await expect(input, 'Text field is missing.').toBeVisible({ timeout: 5_000 })
  await input.click()
  await expect(input, 'Clicking the text field should focus it.').toBeFocused({ timeout: 2_000 })
  await page.keyboard.type(text)
}

/** Picks a provider from the composer's provider menu. */
async function chooseProvider(page: Page, provider: string) {
  await providerMenu(page).click()
  const item = page.getByTestId(`conversation-provider-${provider}`)
  await expect(item).toBeVisible({ timeout: 5_000 })
  await item.click()
}

/** chooseModelOption: clicks a row of the open model popover once it stops moving and checks it is the one now checked. */
async function chooseModelOption(page: Page, id: string) {
  const option = page.getByTestId(`model-option-${id}`)
  await expect(option, `The model popover lists model-option-${id}.`).toBeVisible({ timeout: 5_000 })
  expect(await waitForStableFrame(option), `model-option-${id} stops moving.`).toBe(true)
  await option.click()
  await expect(option, `The click checks model-option-${id}, not a row beside it.`).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
}

/** Holds `condition` false for `duration` ms (the native XCTAssertFalse(waitUntil(...))). */
async function staysFalse(condition: () => boolean | Promise<boolean>, duration: number): Promise<boolean> {
  const deadline = Date.now() + duration
  while (Date.now() < deadline) {
    if (await condition()) return false
    await new Promise(resolve => setTimeout(resolve, 100))
  }
  return !(await condition())
}

/** The model IDs a `conversation models` read returns. */
const modelIDs = (result: any): string[] => ((result?.models ?? []) as any[]).map(model => model.id)

/**
 * A key of this profile's preferences suite (PLAYHOUSE_E2E_DEFAULTS_SUITE, the native case's
 * preferencesSuiteName): absent, or its value with data decoded as UTF-8 text.
 */
function readPreference(playhouse: Playhouse, key: string): { present: boolean; value?: any } {
  const result = spawnSync('python3', ['-I', '-c', `
import json, plistlib, subprocess, sys
suite, key = sys.argv[1], sys.argv[2]
if sys.platform == "darwin":
    exported = subprocess.run(["/usr/bin/defaults", "export", suite, "-"], capture_output=True)
    preferences = plistlib.loads(exported.stdout) if exported.returncode == 0 and exported.stdout else {}
else:
    try:
        with open(suite + ".plist", "rb") as source:
            preferences = plistlib.load(source)
    except FileNotFoundError:
        preferences = {}
if key not in preferences:
    print(json.dumps({"present": False}))
else:
    value = preferences[key]
    if isinstance(value, bytes):
        value = value.decode("utf-8")
    print(json.dumps({"present": True, "value": value}))
`, playhouse.env.PLAYHOUSE_E2E_DEFAULTS_SUITE!, key], { encoding: 'utf8' })
  expect(result.status, result.stderr).toBe(0)
  return JSON.parse(result.stdout)
}

/** Writes a string into this profile's preferences suite, as the native case runs `defaults write`. */
function writePreference(playhouse: Playhouse, key: string, value: string) {
  const suite = playhouse.env.PLAYHOUSE_E2E_DEFAULTS_SUITE!
  if (process.platform === 'darwin') {
    const written = spawnSync('/usr/bin/defaults', ['write', suite, key, value], { encoding: 'utf8' })
    expect(written.status, written.stderr).toBe(0)
    return
  }
  const result = spawnSync('python3', ['-I', '-c', `
import os, plistlib, sys, tempfile
path = sys.argv[1] + ".plist"
try:
    with open(path, "rb") as source:
        preferences = plistlib.load(source)
except FileNotFoundError:
    preferences = {}
preferences[sys.argv[2]] = sys.argv[3]
staging = tempfile.NamedTemporaryFile(dir=os.path.dirname(path), delete=False)
plistlib.dump(preferences, staging)
staging.close()
os.replace(staging.name, path)
`, suite, key, value], { encoding: 'utf8' })
  expect(result.status, result.stderr).toBe(0)
}

/** Runs one statement against the task store (Playhouse-v3.sqlite), as the native case runs sqlite3. */
function taskStore(playhouse: Playhouse, sql: string, parameter?: string): { status: number | null; rows: (string | null)[][] } {
  const result = spawnSync('python3', ['-I', '-c', `
import json, sqlite3, sys
with sqlite3.connect(sys.argv[1], timeout=30) as database:
    parameters = (bytes.fromhex(sys.argv[3]),) if len(sys.argv) > 3 else ()
    rows = [[None if value is None else str(value) for value in row] for row in database.execute(sys.argv[2], parameters)]
print(json.dumps(rows))
`, join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'), sql, ...(parameter === undefined ? [] : [parameter])], { encoding: 'utf8' })
  return { status: result.status, rows: result.status === 0 ? JSON.parse(result.stdout) : [] }
}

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
    await expect(el(page, 'ai-question-form-title'), 'The fixture turn asks its questions.').toBeVisible({ timeout: 30_000 })
    await selectQuestionOption(optionNamed(page, 'Blue'), 'Blue')
    await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
    await el(page, 'submit-ai-answers-button').click()
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The fixture should hold after receiving answers so the task outcome can be reported.' }).toBe(true)
    await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 10_000 }).toBe('In Progress')
    expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect(page.locator('[data-testid^="assistant-message-"][aria-label="Answers received: Blue / fixture-secret."]').last()).toBeVisible({ timeout: 10_000 })
    await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 10_000, message: 'The completed turn should settle in Review.' }).toBe('Review')
    await expect.poll(() => isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), {
      timeout: 10_000, message: 'The completed turn should release its conversation-turn reservation.'
    }).toBe(false)
  } finally {
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect.poll(() => existsSync(active), { timeout: 10_000 }).toBe(false).catch(() => {})
    for (const file of [hold, active, release]) rmSync(file, { force: true })
  }
}

// MARK: Questions

const EMPTY_CLAUDE = 'test_claude_empty_question_request_is_rejected'

// case-contract: test_claude_empty_question_request_is_rejected | Claude AskUserQuestion requests with no questions are rejected through the control protocol, fail the turn, and mark the task Blocked; the UI shows the blocked task and its intervention indicator.
test('test_claude_empty_question_request_is_rejected', async ({ playhouse }) => {
  test.setTimeout(120_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-empty-question')
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Empty Claude question', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const { page } = await start(playhouse)
  await openTask(page, 'Empty Claude question')
  await sendFromComposer(page, 'Ask an empty structured question.')
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 15_000 }).toBe('Blocked')
  await attachScreenshot(page, EMPTY_CLAUDE, 'Empty Claude question fails the turn')
  await el(page, 'back-to-board-button').click()
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 15_000 })
  expect(taskStatus(playhouse, taskID)).toBe('Blocked')
  await expect(el(page, 'blocked-waiting-indicator')).toBeVisible()
  await expectTaskIn(page, 'Empty Claude question', 'Blocked')
  await attachScreenshot(page, EMPTY_CLAUDE, 'Blocked Claude task with its intervention indicator')
})

const PLAN_QUESTION = 'test_claude_pending_plan_mode_question_recovers_in_plan_mode'

// case-contract: test_claude_pending_plan_mode_question_recovers_in_plan_mode | A Claude AskUserQuestion asked during a Plan mode turn persists its mode; after its provider process ends, answering resumes the saved Claude session in Plan mode rather than silently downgrading to Code mode, relaunching the recovery turn with --permission-mode plan. ExitPlanMode presents the plan as the answer and waits for the user to start implementation.
test('test_claude_pending_plan_mode_question_recovers_in_plan_mode', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const executable = playhouse.claudeFixture('claude-fixture-restart-plan-question')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const title = 'Restart-safe Claude plan question'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  let { app, page } = await start(playhouse)
  await openTask(page, title)
  await setPlanMode(page, true)
  await sendFromComposer(page, 'Ask a restart-safe structured question.')
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  await expectInlineQuestionForm(page, 'Ask a restart-safe structured question.')
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await attachScreenshot(page, PLAN_QUESTION, 'Plan mode question pending')

  // relaunchApp: the window closes (Playhouse's bounded shutdown) and opens again on the same daemon.
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  await expect(questionForm(page), 'The saved question should return after the app and provider process restart.').toBeVisible({ timeout: 10_000 })
  await expect(shownQuestion(page, 'Which color should I use?')).toBeVisible()
  await attachScreenshot(page, PLAN_QUESTION, 'Saved Plan mode question restored after relaunch')
  await selectQuestionOption(el(page, 'ai-question-option-question-1-Green'), 'ai-question-option-question-1-Green')
  await el(page, 'submit-ai-answers-button').click()
  await expect(questionForm(page)).toHaveCount(0)
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 15_000 }).toBe('Waiting Response')
  await expect(transcriptMessage(page, 'Use the selected color for the new control.')).toHaveCount(1)
  // ExitPlanMode makes the plan the final answer. The earlier acknowledgement
  // is commentary, folded under Worked for when the turn settles.
  expect(await expandActivityDetails(page), 'Open the recovered turn’s activity.').toBe(true)
  await expect.poll(() => transcriptContains(page, 'Recovered answer: Green.'), { timeout: 15_000 }).toBe(true)
  await attachScreenshot(page, PLAN_QUESTION, 'Answer recovered in Plan mode')

  const recoveryArguments: string[] = (fixtureHistory(executable).turns ?? []).at(-1)?.arguments ?? []
  const permissionModeIndex = recoveryArguments.indexOf('--permission-mode')
  expect(permissionModeIndex, 'The recovered turn must relaunch Claude with an explicit permission mode.').toBeGreaterThanOrEqual(0)
  expect(recoveryArguments[permissionModeIndex + 1], 'The recovered turn must continue in Plan mode, not silently downgrade to Code mode.').toBe('plan')
})

const CODEX_RESTART = 'test_codex_pending_question_recovers_after_provider_process_restarts'

// case-contract: test_codex_pending_question_recovers_after_provider_process_restarts | Codex's pending structured question persists after its provider process exits and leaves the task in Waiting Response while unanswered; Playhouse restores it from fresh CLI/XPC history, keeps provider switching blocked, requires the user to re-enter the secret once, and applies the answers in one recovery turn. The live recovery stream and the stored transcript carry the recovery prompt, assistant response, activities, and diffs exactly as sent, including the re-entered secret with its surrounding whitespace, and the visible UI shows them immediately and after app restart; saved task state stays free of the secret. A later Codex turn keeps its own diff and response visible in refreshed CLI/UI history alongside the earlier recovery response. In one task, a no-secret recovery response remains visible after a later secret recovery. The first prompt, delivered before the provider exited although its send reported failure, is in history, never returns to the composer, and is not saved as an unsent draft.
test('test_codex_pending_question_recovers_after_provider_process_restarts', async ({ playhouse }) => {
  test.setTimeout(420_000)
  const executable = playhouse.codexFixture('restart-question')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const title = 'Restart-safe Codex question'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary')).id
  let { app, page } = await start(playhouse)
  await openTask(page, title)
  await sendFromComposer(page, 'Ask a restart-safe structured question.')
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  await expectInlineQuestionForm(page, 'Ask a restart-safe structured question.')
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  // The fixture exits right after asking, so the send reports failure; wait until the window has handled it.
  await expect(el(page, 'codex-chat-error'), 'The provider exit should be reported in the conversation.').toBeVisible({ timeout: 10_000 })
  await expect(transcriptMessage(page, 'Ask a restart-safe structured question.'),
    'The prompt Codex received stays in the conversation after its send reports failure.').toBeAttached()
  expect(await composerText(page), 'The prompt Codex received must not return to the composer.').toBe('')
  await attachScreenshot(page, CODEX_RESTART, 'Delivered prompt stays in the conversation while the composer is empty')

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  await expect(shownQuestion(page, 'Which color should I use?')).toBeVisible()
  expect(taskRecord(playhouse, taskID).hasUnsentDraft, 'A prompt the provider received before it exited must not be saved as an unsent draft.').toBe(false)
  await expect(transcriptMessage(page, 'Ask a restart-safe structured question.'), 'After restart the delivered prompt is still in the conversation.').toBeAttached()
  await attachScreenshot(page, CODEX_RESTART, 'After restart the pending question shows with the delivered prompt')
  await expect(providerMenu(page), 'A saved structured question must block provider switching after restart.').toBeDisabled()
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await el(page, 'back-to-board-button').click()
  await expect(el(page, 'board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, title, 'Waiting Response')
  await openTask(page, title)
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })

  await selectQuestionOption(el(page, 'ai-question-option-color-Green'), 'ai-question-option-color-Green')
  await typeIntoField(page, 'ai-question-answer-token', ' fixture-secret ')
  await attachElementScreenshot(questionForm(page), CODEX_RESTART, 'Re-entered secret in the restored question form')
  await el(page, 'submit-ai-answers-button').click()
  const recoveryAnswer = 'Recovered answer: Green; private token fixture-secret was applied.'
  await expect(transcriptMessage(page, recoveryAnswer), 'The recovery response is shown as Codex sent it.').toBeAttached({ timeout: 15_000 })
  await expect.poll(() => transcriptContains(page, 'Question: What is the private token?'), {
    timeout: 5_000, message: 'The prompt that carried the re-entered answers is shown as sent.'
  }).toBe(true)
  const shownPrompt = page.locator('[aria-label*="Question: What is the private token?"][aria-label*="fixture-secret"]')
    .or(page.locator('[data-testid^="user-message-"]').filter({ hasText: 'Question: What is the private token?' }).filter({ hasText: 'fixture-secret' }))
  await expect(shownPrompt.first(), 'The shown recovery prompt carries the re-entered answer as sent.').toBeAttached({ timeout: 5_000 })
  const storedPrompts = ((playhouse.cli('conversation', 'history', taskID).messages ?? []) as any[])
    .filter(message => message.role === 'user').map(message => String(message.text ?? ''))
    .filter(text => text.includes('Question: What is the private token?'))
  expect(storedPrompts, 'The recovery prompt is stored once.').toHaveLength(1)
  expect(storedPrompts[0]?.includes('Answer:  fixture-secret'), 'The re-entered answer is stored exactly as sent.').toBe(true)
  expect(String(taskRecord(playhouse, taskID).savedPrompt ?? ''), 'Saved task state stays free of the secret.').not.toContain('fixture-secret')
  await expect(questionForm(page)).toHaveCount(0)
  const providerHistory = readFileSync(executable + '.history', 'utf8')
  expect(providerHistory).toContain('Green')
  expect(providerHistory).toContain('fixture-secret')
  await attachScreenshot(page, CODEX_RESTART, 'Recovery prompt and response are shown as sent')
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  await expect(transcriptMessage(page, recoveryAnswer), 'After restart, the stored transcript shows the recovery response as sent.').toBeAttached({ timeout: 15_000 })
  expect(await transcriptContains(page, 'Question: What is the private token?'), 'After restart, the stored transcript shows the recovery prompt as sent.').toBe(true)
  expect(await expandActivityDetails(page), 'The reloaded check must inspect expanded activity details.').toBe(true)
  await expect(page.locator('[aria-label*="printf fixture-secret"]').or(el(page, 'conversation-scroll-view').getByText('printf fixture-secret')).first(),
    'Recovery activities are stored and shown as Codex sent them.').toBeAttached({ timeout: 5_000 })
  await attachScreenshot(page, CODEX_RESTART, 'After restart the stored recovery turn and its activity are shown as sent')

  expect(await composerText(page), 'The delivered first prompt must not come back to the composer after restarts.').toBe('')
  await sendFromComposer(page, 'Follow up after private recovery.')
  await expect(transcriptMessage(page, 'Follow-up after private recovery complete.'),
    'A normal follow-up after recovery should remain visible in the refreshed conversation.').toBeAttached({ timeout: 15_000 })
  await expect.poll(() => taskStatus(playhouse, taskID), {
    timeout: 30_000, message: 'The follow-up with no reported outcome should finish after two hidden reminders.'
  }).toBe('Waiting Response')
  const followUpMessages = (playhouse.cli('conversation', 'history', taskID).messages ?? []) as any[]
  expect(followUpMessages.some(message => message.text === 'Follow-up after private recovery complete.'), 'Fresh UI-backed history should retain the follow-up response.').toBe(true)
  expect(followUpMessages.some(message => message.text === recoveryAnswer), 'Fresh history after a later turn keeps the earlier recovery response.').toBe(true)
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  await expect(transcriptMessage(page, 'Follow-up after private recovery complete.'),
    'The follow-up response should remain visible after reopening the stored transcript.').toBeAttached({ timeout: 15_000 })
  await attachScreenshot(page, CODEX_RESTART, 'Follow-up after private recovery survives a restart')

  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('restart-question-no-secret')
  ;({ app, page } = await relaunch(playhouse, app))
  const noSecretTitle = 'Codex recovery without a secret'
  const noSecretTaskID = playhouse.createTaskFixture(noSecretTitle, { roots: [playhouse.repository('primary')] })
  await openTask(page, noSecretTitle)
  await sendFromComposer(page, 'Ask a restart-safe non-secret question.')
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  await expect(shownQuestion(page, 'Which color should I use?')).toBeVisible()
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, noSecretTitle)
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  await expect(page.locator('[aria-label*="private token"]')).toHaveCount(0)
  await expect(questionForm(page).getByText('private token')).toHaveCount(0)
  await attachElementScreenshot(questionForm(page), CODEX_RESTART, 'Restored question without a secret field')
  await selectQuestionOption(el(page, 'ai-question-option-color-Blue'), 'ai-question-option-color-Blue')
  await el(page, 'submit-ai-answers-button').click()
  await expect(transcriptMessage(page, 'Recovered answer: Blue; no secret was required.'),
    'Codex recovery without secret answers should preserve its response.').toBeAttached({ timeout: 15_000 })
  await expect.poll(() => taskStatus(playhouse, noSecretTaskID), { timeout: 10_000 }).toBe('Waiting Response')
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, noSecretTitle)
  await expect(transcriptMessage(page, 'Recovered answer: Blue; no secret was required.'),
    'The safe answer should remain visible after reopening a non-secret recovery conversation.').toBeAttached({ timeout: 15_000 })

  // The fixture's provider process ends right after asking; the answer goes in once the daemon
  // has seen it end, so it arrives as a new turn rather than on the dying process's pipe.
  const exits = () => playhouse.diagnostics().filter(event => event.event === 'codex.app_server.exited').length
  const exitsBefore = exits()
  await sendFromComposer(page, 'Ask a second restart-safe structured question.')
  await expect(questionForm(page)).toBeVisible({ timeout: 10_000 })
  await expect(shownQuestion(page, 'What is the private token?')).toBeVisible()
  await expect.poll(exits, { timeout: 10_000, message: 'The provider process should end with the question pending.' }).toBeGreaterThan(exitsBefore)
  await selectQuestionOption(el(page, 'ai-question-option-color-Green'), 'ai-question-option-color-Green')
  await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
  await el(page, 'submit-ai-answers-button').click()
  await expect(transcriptMessage(page, 'Recovered answer: Green; private token fixture-secret was applied.')).toBeAttached({ timeout: 15_000 })
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, noSecretTitle)
  await revealWholeTranscript(page)
  // Earlier rows render only near the viewport, so these checks scan the whole transcript.
  expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, 'Recovered answer: Blue; no secret was required.')),
    'A later secret recovery must leave the earlier no-secret response visible after restart.').toBe(true)
  expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, 'Recovered answer: Green; private token fixture-secret was applied.')),
    'The later recovery response stays stored as sent after restart.').toBe(true)
  await attachScreenshot(page, CODEX_RESTART, 'No-secret and secret recovery responses both stay after restart')
})

const EMPTY_CODEX = 'test_codex_empty_question_request_is_rejected'

// case-contract: test_codex_empty_question_request_is_rejected | A failed turn preserves its blocked reason and appears in the compact Blocked section above Backlog with a user-intervention indication; retrying clears that section, and the successful retry returns to Waiting Response without an explicit completed outcome.
test('test_codex_empty_question_request_is_rejected', async ({ playhouse }) => {
  test.setTimeout(120_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const title = 'Empty Codex questions'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary')).id
  const emptyFixture = playhouse.codexFixture('empty')
  const failedTurn = cliResponse(playhouse, { PLAYHOUSE_E2E_CODEX_EXECUTABLE: emptyFixture }, 'conversation', 'send', taskID, '--message', 'Please ask your questions.')
  expect(failedTurn.status).toBe(1)
  expect(failedTurn.response.ok ?? true).toBe(false)
  expect(taskStatus(playhouse, taskID)).toBe('Blocked')
  const { page } = await start(playhouse)
  await expect(el(page, 'column-heading-blocked')).toBeVisible({ timeout: 5_000 })
  await expect(el(page, 'blocked-waiting-indicator')).toBeVisible()
  await expectTaskIn(page, title, 'Blocked')
  const box = async (id: string) => (await el(page, id).boundingBox())!
  const viewport = await box('board-columns-scroll-view')
  const blocked = await box('column-blocked')
  const backlog = await box('column-backlog')
  expect(blocked.y + blocked.height).toBeLessThan(backlog.y)
  expect(blocked.y).toBeGreaterThanOrEqual(viewport.y)
  expect(backlog.y + backlog.height).toBeLessThanOrEqual(viewport.y + viewport.height)
  await attachScreenshot(page, EMPTY_CODEX, 'Blocked task appears above Backlog while waiting for user intervention')
  playhouse.cliWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: playhouse.codexFixture('ui') }, 'conversation', 'send', taskID,
    '--message', 'Retry this task.', '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  expect(taskStatus(playhouse, taskID)).toBe('Waiting Response')
  await expect(el(page, 'column-heading-blocked'), 'The blocked section should disappear after the task is unblocked.').toHaveCount(0, { timeout: 10_000 })
  await expect(el(page, 'blocked-waiting-indicator')).toHaveCount(0)
  await expectTaskIn(page, title, 'Waiting Response')
  await attachScreenshot(page, EMPTY_CODEX, 'Retried task returns to Waiting Response without the Blocked section')
})

// MARK: Provider switch

const SWITCH = 'test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary'

// case-contract: test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary | After a completed Codex fixture turn, switching providers is rejected while a follow-up is queued or a turn is active, and the provider menu is disabled during the turn. A settled switch to Claude records a boundary after the last Codex reply that persists across fresh reads and an app relaunch, keeps the Codex thread, and keeps earlier replies labeled Codex; switching back before any Claude turn removes the empty boundary, and the next Codex turn completes in the same thread. The switch is shown at once from what is cached, and its settled check reads only the newest page of history instead of composing the whole transcript: while Claude's live model list and capabilities are still loading, the switched task already reads Claude's cached models and the remembered Claude model, and the window shows the divider, that model and an enabled provider menu, with Claude's notice following once its capabilities load. A rejected switch leaves the provider unchanged. A saved switch returns the dividers it recorded, and switching back returns none.
test('test_conversation_provider_switch_waits_for_settled_turn_and_records_boundary', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const claudeExecutable = playhouse.claudeFixture('claude-fixture-provider-switch')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claudeExecutable
  let { app, page } = await start(playhouse)
  const title = 'Provider switch UI'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  await openTask(page, title)
  await expect(providerMenu(page)).toBeVisible({ timeout: 10_000 })

  const hold = `${executable}.outcome-hold`, active = `${executable}.outcome-active`, release = `${executable}.outcome-release`
  const metadataPause = `${claudeExecutable}.metadata-pause`
  const metadataReady = `${claudeExecutable}.metadata-ready`
  const metadataRelease = `${claudeExecutable}.metadata-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  writeFileSync(hold, '')
  try {
    await sendFromComposer(page, 'Start with Codex.')
    await expect(el(page, 'ai-question-form-title')).toBeVisible({ timeout: 10_000 })
    await selectQuestionOption(optionNamed(page, 'Blue'), 'Blue')
    await typeIntoField(page, 'ai-question-answer-token', 'fixture-secret')
    await el(page, 'submit-ai-answers-button').click()
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The fixture turn should stay active.' }).toBe(true)
    await expect(providerMenu(page), 'The provider menu is disabled during an active turn.').toBeDisabled()
    const blockedByTurn = playhouse.cliFailure('conversation', 'provider', taskID, 'set', 'claude')
    expect(blockedByTurn.status).toBe(1)
    expect(blockedByTurn.code).toBe('invalid_transition')
    expect(blockedByTurn.message ?? '').toContain('current turn')
    playhouse.cli('task', 'outcome', taskID, 'completed')
    writeFileSync(release, 'Release the held fixture turn.\n')
    const codexReply = transcriptMessage(page, 'Answers received: Blue / fixture-secret.')
    await expect(codexReply).toBeAttached({ timeout: 10_000 })
    await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 10_000 }).toBe('Review')
    const codexThread = taskRecord(playhouse, taskID).codexThreadID as string
    expect(codexThread).toBeTruthy()

    const queued = playhouse.cli('conversation', 'queue', taskID, '--message', 'Queued before switching.')
    const blockedByQueue = playhouse.cliFailure('conversation', 'provider', taskID, 'set', 'claude')
    expect(blockedByQueue.status).toBe(1)
    expect(blockedByQueue.message ?? '').toContain('queued follow-ups')
    expect(taskRecord(playhouse, taskID).conversationProvider, 'A rejected switch leaves the provider unchanged.').toBe('codex')
    expect(queued?.id).toBeTruthy()
    playhouse.cli('conversation', 'queue-remove', taskID, queued.id)

    // Claude's model list and a remembered Claude model, cached by an earlier Claude task.
    const claudeEnvironment = { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: claudeExecutable }
    const claudeSeedID: string = playhouse.cli('task', 'create', '--title', 'Claude models seed', '--prompt', fixtureTaskPrompt,
      '--root', playhouse.repository('primary'), '--provider', 'claude').id
    const claudeModels: any[] = playhouse.cliWith(claudeEnvironment, 'conversation', 'models', claudeSeedID).models ?? []
    const remembered = claudeModels.find(model => model.isDefault === false)
    expect(remembered, 'Claude lists a model that is not its default.').toBeTruthy()
    const rememberedName: string = remembered.name
    expect(rememberedName).toBeTruthy()
    playhouse.cliWith(claudeEnvironment, 'conversation', 'model', claudeSeedID, 'set', remembered.id)
    // Claude's live model list and capabilities stay loading until the test releases them.
    writeFileSync(metadataPause, '')

    await expect(providerMenu(page), 'The provider menu is enabled once the turn settles.').toBeEnabled({ timeout: 10_000 })
    await chooseProvider(page, 'claude')
    const boundary = el(page, 'provider-boundary-claude')
    await expect(boundary, 'A settled switch shows a provider boundary.').toBeAttached({ timeout: 10_000 })
    await expect.poll(() => existsSync(metadataReady), { timeout: 10_000, message: "Claude's live model list starts loading after the switch." }).toBe(true)
    await expect.poll(() => pickerLabel(page), {
      timeout: 3_000, message: 'While Claude\'s models still load, the composer shows the remembered Claude model from the cached list.'
    }).toMatch(new RegExp(`^Model: ${rememberedName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')},`))
    await expect.poll(async () => await providerMenu(page).isEnabled() && /Claude/.test((await providerMenu(page).getAttribute('aria-label')) ?? ''), {
      timeout: 3_000, message: "The switch is done without waiting for Claude's models or capabilities."
    }).toBe(true)
    await expect(el(page, 'provider-capabilities-notice'), "Claude's notice waits for its capabilities.").toHaveCount(0)
    await attachScreenshot(page, SWITCH, 'Switched to Claude while its models and capabilities still load')
    await attachElementScreenshot(el(page, 'message-composer-scroll-view').locator('xpath=..'), SWITCH, 'Composer controls switched to Claude while loading')
    writeFileSync(metadataRelease, '')
    const notice = el(page, 'provider-capabilities-notice')
    await expect(notice, "Claude's notice arrives once its capabilities load.").toBeVisible({ timeout: 15_000 })
    await expect.poll(async () => ((await notice.textContent()) ?? '').trim(), { timeout: 5_000, message: "The notice is Claude's." })
      .toMatch(/^Claude uses its own settings/)
    rmSync(metadataPause, { force: true })
    await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'conversation.models.read.succeeded' && sameTask(event.taskID, taskID) && event.provider === 'claude'), {
      timeout: 15_000, message: "Claude's live model list loads after the release."
    }).toBe(true)
    // The window applies the live list just after the daemon returns it, so a reset would show within a moment.
    expect(await staysFalse(async () => !(await pickerLabel(page)).startsWith(`Model: ${rememberedName},`), 1_500),
      `Claude's live model list keeps the remembered model: ${await pickerLabel(page)}`).toBe(true)
    await attachScreenshot(page, SWITCH, "Claude's notice after its capabilities load")
    await attachElementScreenshot(el(page, 'message-composer-scroll-view').locator('xpath=..'), SWITCH, "Composer controls with Claude's notice")
    const cachedModels = playhouse.cliWith(claudeEnvironment, 'conversation', 'models', taskID, '--cached')
    expect(modelIDs(cachedModels), 'The switched task reads Claude\'s cached models.').toEqual(claudeModels.map(model => model.id))
    const events = playhouse.diagnostics()
    let started = -1
    events.forEach((event, index) => { if (event.event === 'conversation.provider.switch.started' && sameTask(event.taskID, taskID)) started = index })
    expect(started, 'The switch recorded its start.').toBeGreaterThanOrEqual(0)
    const succeeded = events.findIndex((event, index) => index >= started && event.event === 'conversation.provider.switch.succeeded' && sameTask(event.taskID, taskID))
    expect(succeeded, 'The switch recorded its success.').toBeGreaterThanOrEqual(0)
    const settledReads = events.slice(started, succeeded).filter(event => event.event === 'conversation.history.read' && sameTask(event.taskID, taskID))
    expect(settledReads.map(event => `${event.source ?? ''}/${event.messageLimit ?? ''}`),
      'The switch checks that the conversation settled from its newest page, without composing the whole transcript.').toEqual(['stored-page/80'])
    await expect(boundary).toHaveAttribute('aria-label', 'Conversation switched to Claude')
    const boundaryBox = (await boundary.boundingBox())!
    const replyBox = (await codexReply.boundingBox())!
    expect(boundaryBox.y, 'The boundary follows the last Codex reply.').toBeGreaterThan(replyBox.y + replyBox.height)
    await expect(replyLabel(page, 'Codex · Luna').first(), 'Earlier replies stay labeled Codex.').toBeAttached()
    const switched = taskRecord(playhouse, taskID)
    expect(switched.conversationProvider).toBe('claude')
    expect(switched.codexThreadID, 'Switching keeps the Codex thread.').toBe(codexThread)

    await el(page, 'back-to-board-button').click()
    ;({ app, page } = await relaunch(playhouse, app))
    await openTask(page, title)
    await expect(el(page, 'provider-boundary-claude'), 'The boundary persists across an app relaunch.').toBeAttached({ timeout: 10_000 })
    await expect(transcriptMessage(page, 'Answers received: Blue / fixture-secret.')).toBeAttached()
    await attachScreenshot(page, SWITCH, 'Boundary persists after relaunch')

    await expect(providerMenu(page)).toBeEnabled({ timeout: 10_000 })
    await chooseProvider(page, 'codex')
    await expect(el(page, 'provider-boundary-claude'), 'Returning before any Claude turn removes the empty boundary.').toHaveCount(0, { timeout: 10_000 })
    await completeWithQuestionForm(playhouse, page, taskID, 'Continue with Codex.')
    expect(taskRecord(playhouse, taskID).codexThreadID, 'The next Codex turn completes in the same thread.').toBe(codexThread)
    await expect(el(page, 'provider-boundary-claude')).toHaveCount(0)
    expect(await transcriptContains(page, 'playhouse-handoff-context')).toBe(false)
    await attachScreenshot(page, SWITCH, 'Switching back to Codex continues in the same thread')

    // A switch another client saves while the conversation is open brings that provider's model, so
    // the window's next send doesn't ask Claude for the Codex model it showed before.
    await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000 }).toBe(true)
    playhouse.cli('conversation', 'provider', taskID, 'set', 'claude')
    await expect.poll(async () => (await providerMenu(page).getAttribute('aria-label')) ?? '', {
      timeout: 10_000, message: 'The open window follows the provider the CLI saved.'
    }).toContain('Claude')
    await expect.poll(() => pickerLabel(page), { timeout: 10_000, message: "The composer shows Claude's remembered model, not the Codex one." })
      .toMatch(new RegExp(`^Model: ${rememberedName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')},`))
    await attachScreenshot(page, SWITCH, 'The open conversation follows a switch made by the CLI')
    const turnsBefore = playhouse.claudeTurns(claudeExecutable).length
    await sendFromComposer(page, 'Continue with Claude.')
    await expect.poll(() => playhouse.claudeTurns(claudeExecutable).length, { timeout: 20_000, message: 'The message runs on Claude.' }).toBeGreaterThan(turnsBefore)
    const claudeArguments = playhouse.claudeTurns(claudeExecutable).at(-1)!.arguments
    expect(claudeArguments[claudeArguments.indexOf('--model') + 1], "The send runs Claude's model.").toBe(remembered.id)
    await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000 }).toBe(true)
  } finally {
    writeFileSync(release, 'Release the held fixture turn.\n')
    await expect.poll(() => existsSync(active), { timeout: 10_000 }).toBe(false).catch(() => {})
    for (const file of [hold, active, release, metadataPause]) rmSync(file, { force: true })
    writeFileSync(metadataRelease, '')
  }
})

// MARK: Models

const NEWEST = 'test_conversation_models_keep_newest_version_per_family'

// case-contract: test_conversation_models_keep_newest_version_per_family | The model picker removes the Default entry, superseded aliases, older versions, and duplicate snapshots, keeping only the newest concrete version in each family. GPT-6 Luna replaces GPT-5.6 Luna, and Claude Opus 5.5 replaces the Opus alias and older snapshots. Claude Code names its newest release only through an alias entry's resolved model, so that resolved version supersedes the older concrete Opus 5 and keeps Claude Code's own display name. Alias entries with no resolved model are omitted. A remembered selection the filtered list no longer offers moves to its family's newest offered model and is written back, surviving a later refresh whose list no longer offers that family, while a still-offered selection is left alone. A cached intermediate version advances again when live discovery returns a newer version, and the picker and persisted selection converge. A remembered bare alias migrates to its family's offered release, but a dated snapshot pinned through the CLI is left in place because its family's undated release is not a higher version. The shared CLI/XPC list applies the same filtering to Codex and Claude, and the visible picker matches the Codex list. The model popover opens above its composer control. The refreshed and cached Claude lists and reopened picker show four families with only Fable 5.2, then advertised Opus 5.6 replaces 5.5 and reaches Claude Code. Recent Opus 5.6 success unlocks the fallback only for the matching account and organization, and discovery takes precedence.
test('test_conversation_models_keep_newest_version_per_family', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const codexFixturePath = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codexFixturePath
  let { app, page } = await start(playhouse)
  const taskID = playhouse.createTaskFixture('Model versions', { roots: [playhouse.repository('primary')] })
  await openTask(page, 'Model versions')

  await expect.poll(() => {
    try { return modelIDs(playhouse.cli('conversation', 'models', taskID, '--cached')).includes('gpt-6-luna') } catch { return false }
  }, { timeout: 15_000, message: 'Startup warms Codex models' }).toBe(true)
  const cliModelIDs = modelIDs(playhouse.cli('conversation', 'models', taskID))
  expect(cliModelIDs, 'The CLI model list should omit the superseded GPT-5.6 Luna model.').not.toContain('gpt-5.6-luna')
  expect(cliModelIDs, 'The default pseudo-model should not appear in the selectable list.').not.toContain('default')

  await expect(picker(page), 'The composer should expose the model picker.').toBeVisible({ timeout: 5_000 })
  await picker(page).click()
  const optionIDs = async () => (await page.locator('[data-testid^="model-option-"]').evaluateAll(nodes =>
    nodes.map(node => node.getAttribute('data-testid')!).filter(id => !id.endsWith('-checked')))).sort()
  await expect.poll(optionIDs, { timeout: 5_000, message: `The picker should list exactly the CLI model list: ${cliModelIDs}.` })
    .toEqual(cliModelIDs.map(id => `model-option-${id}`).sort())
  const lunaBox = (await page.getByTestId('model-option-gpt-6-luna').boundingBox())!
  const pickerBox = (await picker(page).boundingBox())!
  expect(lunaBox.y + lunaBox.height / 2, 'The model popover should appear above the composer control.').toBeLessThan(pickerBox.y)
  await expect(page.getByTestId('model-option-gpt-6-luna'), 'The newer GPT-6 Luna model should remain in the picker.').toBeAttached()
  await expect(page.getByTestId('model-option-gpt-6-sol'), 'Other families should remain in the picker.').toBeAttached()
  await expect(page.getByTestId('model-option-gpt-6-mini'), 'Other families should remain in the picker.').toBeAttached()
  await expect(page.getByTestId('model-option-gpt-5.6-luna'), 'The older GPT-5.6 Luna model should be hidden from the picker.').toHaveCount(0)
  await expect(page.getByTestId('model-option-default'), 'The default pseudo-model should not appear in the picker.').toHaveCount(0)
  await attachScreenshot(page, NEWEST, 'Codex picker keeps the newest version per family')
  await picker(page).click()

  // A remembered model the filtered list no longer offers follows its family forward. The Sol
  // family is used deliberately: GPT-6 Luna is the fixture's default model.
  expect(playhouse.cli('conversation', 'model', taskID, 'set', 'gpt-5.6-sol'), 'Seeding the superseded selection should succeed.').toBeTruthy()
  const liveModelsOverride = codexFixturePath + '.models-override'
  const liveModelsDelay = codexFixturePath + '.models-delay'
  writeFileSync(liveModelsOverride, JSON.stringify([
    { id: 'gpt-6-luna', displayName: 'GPT-6 Luna', isDefault: true, supportedReasoningEfforts: ['low', 'medium', 'high', 'xhigh'] },
    { id: 'gpt-7-sol', displayName: 'GPT-7 Sol', isDefault: false, supportedReasoningEfforts: ['low', 'medium', 'high', 'xhigh'] },
    { id: 'gpt-6-mini', displayName: 'GPT-6 Mini', isDefault: false, supportedReasoningEfforts: ['low', 'medium'] }
  ]))
  writeFileSync(liveModelsDelay, '')
  try {
    // openTask: the native helper reopens the task from the board.
    await returnToBoard(page)
    await openTask(page, 'Model versions')
    await expect.poll(() => pickerLabel(page), { timeout: 5_000, message: 'The cached catalog should first advance the superseded selection to GPT-6 Sol.' }).toContain('GPT-6 Sol')
    await picker(page).click()
    rmSync(liveModelsDelay, { force: true })
    await expect.poll(() => pickerLabel(page), { timeout: 10_000, message: 'The composer should follow the live catalog from cached GPT-6 Sol to newer GPT-7 Sol.' }).toContain('GPT-7 Sol')
    await picker(page).click()
    await attachElementScreenshot(picker(page), NEWEST, 'Composer advances from cached GPT-6 Sol to live GPT-7 Sol')
    await attachScreenshot(page, NEWEST, 'Composer follows the live catalog to GPT-7 Sol')
    expect(playhouse.cli('conversation', 'model', taskID).modelID, 'The bridge should report the same forwarded model the composer shows.').toBe('gpt-7-sol')
  } finally {
    rmSync(liveModelsDelay, { force: true })
    rmSync(liveModelsOverride, { force: true })
  }

  await app.close()
  const executable = playhouse.claudeFixture('claude-fixture-ui-families')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const access = join(playhouse.dataDirectory, 'opus-access')
  mkdirSync(join(access, 'telemetry'), { recursive: true })
  Object.assign(playhouse.env, { CLAUDE_CONFIG_DIR: access, PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR: access })
  const login = (accountUuid: string, organizationUuid: string) =>
    writeFileSync(join(access, '.claude.json'), JSON.stringify({ oauthAccount: { accountUuid, organizationUuid } }))
  login('a', 'org')
  const sample = ['claude-opus-5-5', 'claude-fable-5-2', 'claude-sonnet-5-5', 'claude-haiku-5-5']
  const entries = [...sample, 'claude-fable-5-1', 'claude-fable-5', 'opus-5-4'].map(value => ({ value }))
  writeFileSync(executable + '.models-override', JSON.stringify(entries))
  ;({ app, page } = await start(playhouse))
  const familyID = playhouse.cli('task', 'create', '--title', 'Claude families', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const checkPicker = async (expected: string[]) => {
    expect(modelIDs(playhouse.cli('conversation', 'models', familyID))).toEqual(expected)
    expect(modelIDs(playhouse.cli('conversation', 'models', familyID, '--cached'))).toEqual(expected)
    await openTask(page, 'Claude families')
    await picker(page).click()
    await expect.poll(optionIDs).toEqual(expected.map(id => 'model-option-' + id).sort())
  }
  await checkPicker(sample)
  await attachScreenshot(page, NEWEST, 'Four Claude families with Fable 5.2')
  await picker(page).click()
  await returnToBoard(page)
  writeFileSync(join(access, 'telemetry/1p_failed_events.fixture.json'), JSON.stringify({ event_data: {
    client_timestamp: new Date().toISOString(), model: 'claude-opus-5-6', event_name: 'tengu_api_success',
    auth: { account_uuid: 'a', organization_uuid: 'org' }
  } }))
  for (const [account, org] of [['a', 'org'], ['b', 'org'], ['a', 'other']]) {
    login(account, org)
    const matches = account === 'a' && org === 'org'
    const expected = matches ? ['claude-opus-5-6', ...sample.slice(1)] : sample
    expect(modelIDs(playhouse.cli('conversation', 'models', familyID, '--cached'))).toEqual(expected)
    await checkPicker(expected)
    if (matches) await attachScreenshot(page, NEWEST, 'Opus 5.6 available for the matching Claude account')
    await picker(page).click()
    await returnToBoard(page)
  }
  login('a', 'org')
  await checkPicker(['claude-opus-5-6', ...sample.slice(1)])
  await chooseModelOption(page, 'claude-opus-5-6')
  await picker(page).click()
  const dispatchedModel = (message: string) => {
    const argv = playhouse.claudeTurns(executable).find(turn => turn.userText === message)?.arguments ?? []
    return argv[argv.indexOf('--model') + 1]
  }
  await sendFromComposer(page, 'Fallback Opus.')
  await expect.poll(() => dispatchedModel('Fallback Opus.'), { timeout: 20_000 }).toBe('claude-opus-5-6')
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000 }).toBe(true)
  await returnToBoard(page)
  writeFileSync(executable + '.models-override', JSON.stringify([...entries,
    { value: 'opus', resolvedModel: 'claude-opus-5-6', displayName: 'Official Opus' }]))
  await checkPicker(['claude-opus-5-6', ...sample.slice(1)])
  await expect(page.getByText('Official Opus', { exact: true }).first()).toBeVisible()
  await chooseModelOption(page, 'claude-opus-5-6')
  await picker(page).click()
  await sendFromComposer(page, 'Check Opus.')
  await expect.poll(() => dispatchedModel('Check Opus.'), { timeout: 20_000 }).toBe('claude-opus-5-6')
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000 }).toBe(true)

  const aliasesExecutable = playhouse.claudeFixture('claude-fixture-ui-aliases-only')
  expect(existsSync(aliasesExecutable)).toBe(true)
  await app.close()
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = aliasesExecutable
  ;({ app, page } = await start(playhouse))
  const claudeTaskID: string = playhouse.cli('task', 'create', '--title', 'Alias-only Claude models', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await openTask(page, 'Alias-only Claude models')
  const claudeModels = playhouse.cliWith({ PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: aliasesExecutable }, 'conversation', 'models', claudeTaskID)
  expect(modelIDs(claudeModels), 'The alias-only Claude fixture should not expose unversioned aliases.').toEqual([])
  await expect(picker(page)).toBeVisible({ timeout: 10_000 })
  await picker(page).click()
  await expect(page.getByTestId('model-picker-popover')).toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId('model-option-default')).toHaveCount(0)
  await expect(page.getByTestId('model-option-opus')).toHaveCount(0)
  await expect(page.getByTestId('model-option-sonnet')).toHaveCount(0)
  await expect(page.getByTestId('model-option-haiku')).toHaveCount(0)
  await attachScreenshot(page, NEWEST, 'Alias-only Claude list offers no alias entries')
  await picker(page).click()
})

const KEPT = 'test_codex_history_keeps_loaded_thread_model'

// case-contract: test_codex_history_keeps_loaded_thread_model | After a Codex turn on a non-default model (Sol) ends, loading history never resumes the Codex thread, with Sol still selected or after the selection moves to another non-default model (Mini), and the stored reply stays attributed to Sol. A subsequent send on Luna also resumes despite Codex reporting Sol, starts the turn with Luna, shows its reply without an error, and records Luna for that turn. The selected model remains associated with the conversation. A second Codex conversation that never chose a model keeps the model its own turn ran on, in CLI/XPC reads and in the reopened composer’s picker, after the provider-wide remembered selection moves to another model.
test('test_codex_history_keeps_loaded_thread_model', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const historyPath = executable + '.history'
  const keptModel = executable + '.resume-keeps-model'
  rmSync(historyPath, { force: true })
  rmSync(keptModel, { force: true })
  try {
    const { page } = await start(playhouse)
    const title = 'Codex kept model UI'
    const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
    await openTask(page, title)
    await expect(picker(page)).toBeVisible({ timeout: 10_000 })
    await picker(page).click()
    await chooseModelOption(page, 'gpt-6-sol')
    await picker(page).click()
    await expect(modelPrompt(page)).toHaveText('Send a message to Codex · Sol.', { timeout: 10_000 })
    await sendFromComposer(page, 'Run on Sol.')
    const reply = 'Answers received: Blue / fixture-secret.'
    await expect(transcriptMessage(page, reply), "The Sol turn's reply should arrive.").toBeAttached({ timeout: 15_000 })
    await expect(replyLabel(page, 'Codex · Sol').first(), 'The reply should be labeled with the model it ran on.').toBeAttached({ timeout: 5_000 })
    // History is read from Playhouse's store, so reopening never resumes the Codex thread.
    expect(playhouse.cli('conversation', 'model', taskID).modelID).toBe('gpt-6-sol')
    writeFileSync(keptModel, 'gpt-6-sol\n')
    const recordedResumes = (): any[] => fixtureHistory(executable).threadResumeKeptModels ?? []
    const resumesBefore = recordedResumes()
    await returnToBoard(page)
    await openTask(page, title)
    await expect(transcriptMessage(page, reply)).toBeAttached({ timeout: 10_000 })
    await expect.poll(() => pickerLabel(page), { timeout: 10_000, message: 'Opening the conversation should restore its saved model selection.' }).toContain('GPT-6 Sol')
    await attachElementScreenshot(picker(page), KEPT, 'Reopening the Codex conversation restores Sol')
    await expect(el(page, 'codex-chat-error')).toHaveCount(0)
    await picker(page).click()
    await chooseModelOption(page, 'gpt-6-mini')
    await picker(page).click()
    await expect.poll(() => pickerLabel(page), { timeout: 10_000 }).toContain('GPT-6 Mini')
    await expect.poll(() => playhouse.cli('conversation', 'model', taskID).modelID, { timeout: 10_000 }).toBe('gpt-6-mini')
    await returnToBoard(page)
    await openTask(page, title)
    await expect(transcriptMessage(page, reply), 'History still shows the Sol reply.').toBeAttached({ timeout: 10_000 })
    await expect(replyLabel(page, 'Codex · Sol').first(), 'The stored reply keeps the model its turn ran on.').toBeAttached()
    expect(await staysFalse(() => !existsSync(keptModel), 3_000), 'Reopening must not resume the Codex thread.').toBe(true)
    expect(recordedResumes(), 'Reopening must not resume the Codex thread.').toEqual(resumesBefore)
    await expect(el(page, 'codex-chat-error'), "Loading history never depends on the Codex thread's model.").toHaveCount(0)
    await attachScreenshot(page, KEPT, 'Stored history loads with Mini selected and no Codex resume')
    // The thread still reports Sol, but a new turn should switch to the model selected in this conversation.
    await picker(page).click()
    await chooseModelOption(page, 'gpt-6-luna')
    await picker(page).click()
    await expect.poll(() => pickerLabel(page), { timeout: 10_000 }).toContain('GPT-6 Luna')
    await expect.poll(() => playhouse.cli('conversation', 'model', taskID).modelID, { timeout: 10_000 }).toBe('gpt-6-luna')
    writeFileSync(keptModel, 'gpt-6-sol\n')
    await sendFromComposer(page, 'Run on Luna.')
    await expect(replyLabel(page, 'Codex · Luna').first(), 'The resumed thread should switch to Luna for this turn.').toBeAttached({ timeout: 15_000 })
    await expect(el(page, 'codex-chat-error'), 'A model change inside an existing thread should not show a mismatch error.').toHaveCount(0)
    expect(existsSync(keptModel)).toBe(false)
    const turns: any[] = fixtureHistory(executable).turns ?? []
    expect([...turns].reverse().find(turn => String(turn.userMessage ?? '').endsWith('Run on Luna.'))?.modelID,
      'The resumed Codex thread should run the newly selected model.').toBe('gpt-6-luna')
    await expect.poll(() => playhouse.cli('conversation', 'model', taskID).modelID, {
      timeout: 10_000, message: 'The selected model should remain persisted for this conversation.'
    }).toBe('gpt-6-luna')
    // A conversation that never chose a model keeps the one its own turns ran on.
    await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000 }).toBe(true)
    await returnToBoard(page)
    const unselectedTaskID = playhouse.createTaskFixture('Codex history model', { roots: [playhouse.repository('primary')] })
    playhouse.cli('conversation', 'send', unselectedTaskID, '--message', 'Run on the remembered model.')
    playhouse.cli('conversation', 'model', taskID, 'set', 'gpt-6-mini')
    for (let read = 0; read < 2; read++) {
      expect(playhouse.cli('conversation', 'model', unselectedTaskID).modelID,
        "The model comes from the conversation's own latest Codex turn, not the remembered selection.").toBe('gpt-6-luna')
    }
    await openTask(page, 'Codex history model')
    await expect.poll(() => pickerLabel(page), { timeout: 10_000, message: 'Opening the conversation shows the model its own turns ran on.' }).toContain('GPT-6 Luna')
    await attachElementScreenshot(picker(page), KEPT, "Codex model resolved from the conversation's own turns")
    await attachElementScreenshot(picker(page), KEPT, 'The Codex conversation model picker shows Luna')
    await attachScreenshot(page, KEPT, 'The existing Codex thread switches to Luna')
  } finally {
    rmSync(keptModel, { force: true })
  }
})

const SHOWN = 'test_conversation_model_shown_is_the_model_sent'

// case-contract: test_conversation_model_shown_is_the_model_sent | A conversation's model is always a concrete model ID: with nothing chosen it is the provider's built-in model (GPT-6 Luna, Claude's Sonnet) before any list was read and then the model the provider's list marks default, here GPT-6 Sol and Claude Sonnet 5.5, and a send with no model runs exactly that ID and records it on the reply, while a send naming that same model saves no choice, so the conversation keeps following the provider's default. An empty model ID is rejected and saves nothing, neither on the task nor as the provider-wide choice. An empty ID older releases saved on a task and as the provider-wide choice reads as the list's default, the empty preference is removed, and the next send succeeds on that model and replaces the task's empty ID with it. In the UI, on a fresh profile, opening the model picker, changing only the effort and closing it keeps GPT-6 Sol shown and checked, saves no model, and the send replies as Codex · Sol; a task opened with the empty IDs shows GPT-6 Sol and its send succeeds as Codex · Sol.
test('test_conversation_model_shown_is_the_model_sent', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  rmSync(executable + '.history', { force: true })
  // The list marks Sol default, so the default the composer resolves is told apart from Playhouse's built-in Luna fallback.
  const modelsOverride = executable + '.models-override'
  writeFileSync(modelsOverride, JSON.stringify([
    { id: 'gpt-6-luna', displayName: 'GPT-6 Luna', isDefault: false, supportedReasoningEfforts: ['low', 'medium', 'high', 'xhigh'] },
    { id: 'gpt-6-sol', displayName: 'GPT-6 Sol', isDefault: true, supportedReasoningEfforts: ['low', 'medium', 'high', 'xhigh'] }
  ]))
  const selectedKey = 'conversation.model.selected.codex'
  /** rememberedModel: the provider-wide choice, or undefined when none is saved. */
  const rememberedModel = (): string | undefined => {
    const read = readPreference(playhouse, selectedKey)
    return read.present ? String(read.value) : undefined
  }
  try {
    let { app, page } = await start(playhouse)
    const shownID = playhouse.createTaskFixture('Shown model', { roots: [playhouse.repository('primary')] })
    await openTask(page, 'Shown model')
    await expect(picker(page)).toBeVisible({ timeout: 10_000 })
    await expect.poll(() => pickerLabel(page), { timeout: 10_000, message: "On a fresh profile the composer shows the model the provider's list marks default." })
      .toMatch(/^Model: GPT-6 Sol,/)
    await picker(page).click()
    const sol = page.getByTestId('model-option-gpt-6-sol')
    await expect(sol).toBeVisible({ timeout: 5_000 })
    await expect(sol, 'The shown model is the checked row.').toHaveAttribute('data-accessibility-value', 'Selected')
    await expect(page.getByTestId('model-option-gpt-6-luna')).toHaveAttribute('data-accessibility-value', 'Not selected')
    const slider = page.getByTestId('model-effort-slider')
    await expect(slider).toBeVisible({ timeout: 5_000 })
    const sliderBox = (await slider.boundingBox())!
    await slider.click({ position: { x: sliderBox.width * 0.95, y: sliderBox.height / 2 } })
    await expect(page.getByTestId('selected-model-effort')).toHaveText('Extra High', { timeout: 5_000 })
    await attachScreenshot(page, SHOWN, 'Fresh profile picker with the default model checked')
    // Closing the picker without clicking a model row.
    await picker(page).click()
    await expect(sol).toHaveCount(0, { timeout: 5_000 })
    await expect.poll(() => { try { return playhouse.cli('conversation', 'effort', shownID).effort } catch { return undefined } }, { timeout: 5_000 }).toBe('xhigh')
    expect(await pickerLabel(page), 'Changing only the effort keeps the shown model.').toMatch(/^Model: GPT-6 Sol,/)
    expect(rememberedModel(), 'Closing the picker without choosing a model saves no model.').toBeUndefined()
    expect(playhouse.cli('conversation', 'model', shownID).modelID, 'The bridge reports the model the composer shows.').toBe('gpt-6-sol')
    await sendFromComposer(page, 'Run on the shown model.')
    await expect(replyLabel(page, 'Codex · Sol').first(), 'The send runs, and replies as, the model the composer shows.').toBeAttached({ timeout: 15_000 })
    await attachScreenshot(page, SHOWN, 'Reply on the shown default model')
    const reply = [...ordinaryMessages(playhouse.cli('conversation', 'history', shownID).messages ?? [])].reverse().find(message => message.role === 'assistant')
    expect(reply?.modelID).toBe('gpt-6-sol')
    expect(rememberedModel(), "A send on the shown default saves no choice, as the CLI's send doesn't, so the conversation keeps following the provider's default.").toBeUndefined()

    // Older releases saved an empty ID for "the default model", on the task and provider-wide.
    const repairedID = playhouse.createTaskFixture('Shown model repaired', { roots: [playhouse.repository('primary')] })
    await app.close()
    const emptyModelHex = Buffer.from(JSON.stringify({ codex: '' })).toString('hex')
    const seed = taskStore(playhouse, "UPDATE board_tasks SET conversationModelIDsData = ? WHERE title = 'Shown model repaired'", emptyModelHex)
    expect(seed.status, 'Seed the real task row with an empty model ID.').toBe(0)
    writePreference(playhouse, selectedKey, '')
    expect(rememberedModel(), 'Seed the empty provider-wide choice.').toBe('')
    ;({ app, page } = await start(playhouse))
    await expect(el(page, 'board-title')).toBeVisible({ timeout: 20_000 })
    await openTask(page, 'Shown model repaired')
    await expect.poll(() => pickerLabel(page), { timeout: 10_000, message: "A task holding an empty model shows the list's default." }).toMatch(/^Model: GPT-6 Sol,/)
    await sendFromComposer(page, 'Run after repair.')
    await expect(replyLabel(page, 'Codex · Sol').first(), "The repaired task's send succeeds on the shown model.").toBeAttached({ timeout: 15_000 })
    await attachScreenshot(page, SHOWN, 'Repaired empty model replies on the shown model')
    expect(rememberedModel(), 'The empty provider-wide choice is removed, not replaced by a choice nobody made.').toBeUndefined()
    expect(playhouse.cli('conversation', 'model', repairedID).modelID).toBe('gpt-6-sol')
    const repairedReply = [...ordinaryMessages(playhouse.cli('conversation', 'history', repairedID).messages ?? [])].reverse().find(message => message.role === 'assistant')
    expect(repairedReply?.modelID).toBe('gpt-6-sol')
    const stored = taskStore(playhouse, "SELECT CAST(conversationModelIDsData AS TEXT) FROM board_tasks WHERE title = 'Shown model repaired'")
    expect(stored.status).toBe(0)
    expect(JSON.parse(stored.rows[0]?.[0] ?? 'null'), "The send replaces the task's empty ID with the model it ran.").toEqual({ codex: 'gpt-6-sol' })
  } finally {
    rmSync(modelsOverride, { force: true })
  }
})

const CACHE = 'test_conversation_models_cache_and_refresh'

// case-contract: test_conversation_models_cache_and_refresh | Startup warms the Claude cache, unchanged navigation avoids discovery, binary replacement refreshes it and the picker requests live models. Codex and Claude filtered model lists persist across fresh CLI/XPC requests; an unavailable workspace fails refresh without clearing the previous cache. The visible Claude picker shows the seeded cached option before replacing it with the filtered versioned provider list, and, when the installed provider executable fails to launch, stays on Claude and retains the cached option. Refresh models retries failed discovery in place and disables itself during discovery.
test('test_conversation_models_cache_and_refresh', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const claudeExecutable = playhouse.claudeFixture('claude-fixture-model-cache')
  const claudeOwnerMarker = join(claudeExecutable, '..', '.playhouse-claude-fixture-owner')
  const claudeOwnerValue = 'Playhouse test owns this Claude Code protocol fixture (v1).\n'
  writeFileSync(claudeOwnerMarker, claudeOwnerValue)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claudeExecutable
  const { page } = await start(playhouse)
  const claudeTaskID: string = playhouse.cli('task', 'create', '--title', 'Claude cached models', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const cached = (taskID: string): any[] => { try { return playhouse.cli('conversation', 'models', taskID, '--cached').models ?? [] } catch { return [] } }
  const cachedFirstID = () => cached(claudeTaskID)[0]?.id
  await expect.poll(cachedFirstID, { timeout: 15_000, message: 'Startup should populate the Claude cache' }).toBe('claude-opus-5-5')
  const seededClaudeModels: any[] = playhouse.cli('conversation', 'models', claudeTaskID).models ?? []
  expect(seededClaudeModels.map(model => model.id)).toEqual(['claude-opus-5-5', 'claude-sonnet-5-5', 'claude-haiku-4-6'])
  expect(seededClaudeModels.some(model => model.id === 'default')).toBe(false)
  // Seed the real cache through a discovery that reports a stale list.
  const modelsOverride = claudeExecutable + '.models-override'
  const seedClaudeModelCache = (models: Record<string, string>[]) => {
    writeFileSync(modelsOverride, JSON.stringify(models))
    playhouse.cli('conversation', 'models', claudeTaskID)
    rmSync(modelsOverride)
  }
  seedClaudeModelCache([{ value: 'cached-model', displayName: 'Cached Claude Model' }])
  const modelsDelay = claudeExecutable + '.models-delay'
  writeFileSync(modelsDelay, '')
  try {
    expect(cached(claudeTaskID)[0]?.name, 'A fresh XPC request should read the seeded real preferences cache.').toBe('Cached Claude Model')
    writeFileSync(claudeExecutable + '.track-models', '')
    await openTask(page, 'Claude cached models')
    await expect(picker(page)).toBeVisible({ timeout: 5_000 })
    const probe = claudeExecutable + '.models-requested'
    expect(existsSync(probe), 'Navigation requested Claude discovery').toBe(false)
    await picker(page).click()
    await expect(page.getByTestId('model-option-cached-model'), 'The distinct cached Claude option should render before server discovery completes.').toBeVisible({ timeout: 5_000 })
    await attachScreenshot(page, CACHE, 'Cached Claude option before discovery completes')
    rmSync(modelsDelay, { force: true })
    await expect(page.getByTestId('model-option-claude-opus-5-5'), 'Real Claude discovery should replace the seeded cache with its filtered versioned models.').toBeAttached({ timeout: 15_000 })
    await expect(page.getByTestId('model-option-cached-model'), 'The stale cached option should disappear after provider refresh.').toHaveCount(0, { timeout: 5_000 })
    await expect(page.getByTestId('model-option-default')).toHaveCount(0)
    await attachScreenshot(page, CACHE, 'Live Claude list replaces the cached option')
    const reload = page.getByTestId('refresh-models')
    await page.getByTestId('model-option-claude-haiku-4-6').click()
    writeFileSync(modelsDelay, '')
    await reload.click()
    await expect(reload).toBeDisabled()
    rmSync(modelsDelay, { force: true })
    await expect(reload).toBeEnabled({ timeout: 15_000 })
    await expect(page.getByTestId('model-option-claude-haiku-4-6-checked')).toBeVisible()
    await picker(page).click()
    expect(cached(claudeTaskID).map(model => model.id), 'The real provider refresh should replace the stale persisted cache.')
      .toEqual(['claude-opus-5-5', 'claude-sonnet-5-5', 'claude-haiku-4-6'])

    expect(readFileSync(claudeOwnerMarker, 'utf8'), 'Only replace the test-owned executable after verifying its ownership marker.').toBe(claudeOwnerValue)
    expect(existsSync(probe), 'Picker should request discovery').toBe(true)
    utimesSync(claudeExecutable, new Date(), new Date(1_700_000_000 * 1000))
    writeFileSync(modelsOverride, JSON.stringify([{ value: 'upgraded-model', displayName: 'Upgraded Claude' }]))
    playhouse.cli('task', 'create', '--title', 'Claude upgraded', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary'), '--provider', 'claude')
    await returnToBoard(page)
    await openTask(page, 'Claude upgraded')
    await expect.poll(cachedFirstID, { timeout: 15_000, message: 'Binary replacement should refresh the cache' }).toBe('upgraded-model')
    seedClaudeModelCache([{ value: 'offline-cached-model', displayName: 'Offline Cached Claude' }])
    // Claude stays installed but can't start: a missing executable would instead move the unstarted conversation to an installed provider.
    const workingClaude = readFileSync(claudeExecutable)
    writeFileSync(claudeExecutable, '#!/bin/sh\nexit 1\n')
    const offlineTaskID: string = playhouse.cli('task', 'create', '--title', 'Claude cached offline', '--prompt', fixtureTaskPrompt,
      '--root', playhouse.repository('primary'), '--provider', 'claude').id
    await returnToBoard(page)
    await openTask(page, 'Claude cached offline')
    await expect(providerMenu(page), 'A Claude launch failure keeps the conversation on Claude.').toHaveAttribute('aria-label', /Claude/, { timeout: 10_000 })
    expect(taskRecord(playhouse, offlineTaskID).conversationProvider).toBe('claude')
    await expect(picker(page)).toBeVisible({ timeout: 5_000 })
    await picker(page).click()
    await expect(page.getByTestId('model-option-offline-cached-model'), 'A failed provider launch should leave the cached Claude choice visible.').toBeVisible({ timeout: 5_000 })
    await attachScreenshot(page, CACHE, 'Failed Claude launch keeps the cached option')
    expect(cached(offlineTaskID)[0]?.name).toBe('Offline Cached Claude')
    const refresh = page.getByTestId('refresh-models')
    await expect(refresh).toBeEnabled()
    await refresh.click()
    await expect(refresh).toBeEnabled()
    await expect(page.getByTestId('model-option-offline-cached-model')).toBeVisible()
    writeFileSync(claudeExecutable, workingClaude)
    writeFileSync(modelsDelay, '')
    await refresh.click()
    await expect(refresh).toBeDisabled()
    rmSync(modelsDelay, { force: true })
    await expect(page.getByTestId('model-option-claude-opus-5-5')).toBeVisible({ timeout: 15_000 })
    await expect(refresh).toBeEnabled()
  } finally {
    rmSync(modelsDelay, { force: true })
    rmSync(modelsOverride, { force: true })
  }
})

// MARK: Claude goal

const CLAUDE_GOAL = 'test_claude_goal_runs_native_goal_command'


// case-contract: test_claude_goal_runs_native_goal_command | A Claude task runs goals through Claude Code's own /goal command: Claude reports goal support and its composer shows the Goal button. Without a session a Claude task has no goal, a blank objective is rejected, and pausing or resuming with no such goal is rejected, none of them reaching Claude. Setting a goal, from the CLI or by submitting goal entry in the composer, sends exactly /goal followed by the objective as the turn's whole prompt and returns when that turn ends; the task title is generated from the objective without the command, and the transcript shows the command and the turn's answer. The goal is read back from Claude Code's session transcript: once a check finds it met it reads as complete, with the check's duration and tokens, across fresh reads, and the window shows a Goal achieved row after the completing turn. While a held goal turn runs the goal reads as active and the window shows it as a pursued goal that is working; pausing stops that turn and clears the goal in the session with /goal clear, keeping the objective as a paused goal across fresh reads, and pausing again is rejected; resuming sends only the objective's /goal command again, leaving an unsent comment pending in the composer, and the goal completes. Clearing an active goal stops its turn and sends /goal clear, clearing a paused goal sends nothing, and either way the goal then reads as none and the window hides it. While the /goal clear that finishes a pause or a clear of an active goal runs, the session lists no running turn and the window offers neither Stop nor Continue. A message sent while that /goal clear runs waits for it and then runs as the next turn. A goal set in a fresh session, such as an optimized-context follow-up's, carries the turn's handoff context in the instructions Claude launches with, never ahead of the command. Clearing a met goal also makes it read as none, and an objective over 4,000 characters is rejected. While a goal is active, Stop leaves it set and an optimized-context follow-up keeps the goal's session instead of starting a fresh one. A goal whose resumed session Claude Code no longer has starts a new session with the recovered conversation in its launch instructions and the bare command as its prompt. The fresh optimized goal sends the bare command even when the task has a todo.
test('test_claude_goal_runs_native_goal_command', async ({ playhouse }) => {
  test.setTimeout(600_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const executable = playhouse.claudeFixture('claude-fixture-ui-goal')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const claudeConfig = join(playhouse.dataDirectory, 'claude-config')
  mkdirSync(claudeConfig, { recursive: true })
  // The CLI's requests read Claude Code's sessions from the same configuration folder.
  playhouse.env.CLAUDE_CONFIG_DIR = claudeConfig
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR = claudeConfig
  const environment = { PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable, CLAUDE_CONFIG_DIR: claudeConfig, PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR: claudeConfig }
  const { page } = await start(playhouse)
  const cli = (...args: string[]) => playhouse.cliWith(environment, ...args)
  const hold = executable + '.goal-hold'
  const working = executable + '.goal-working'
  const clearHold = executable + '.goal-clear-hold'
  const clearing = executable + '.goal-clearing'
  const fixtureTurns = (): any[] => fixtureHistory(executable).turns ?? []
  const goalCommands = (): string[] => fixtureTurns().map(turn => turn.goalCommand).filter((command): command is string => typeof command === 'string')
  const goal = (id: string): any => cli('conversation', 'goal', id, 'get') ?? undefined
  const holdGoal = () => { rmSync(working, { force: true }); writeFileSync(hold, '') }
  const releaseGoal = () => rmSync(hold, { force: true })
  const waitForWorkingGoal = (objective: string) =>
    expect.poll(() => existsSync(working), { timeout: 30_000, message: `The goal turn for ${objective} should be working.` }).toBe(true)
  const submitGoal = async (objective: string) => {
    await enterGoalMode(page)
    await expect(composer(page), 'The composer should accept the goal.').toBeVisible({ timeout: 15_000 })
    await composer(page).click()
    await page.keyboard.press(`${mod}+a`)
    await page.keyboard.press('Backspace')
    await page.keyboard.type(objective)
    await el(page, 'send-message-button').click()
  }
  const row = el(page, 'active-goal-progress-row')
  const turnIdle = () => noTurnIsRunning(playhouse, page)
  /** A goal pause or clear stops the goal's turn on purpose: no error, and no stopped response to continue. */
  const assertStoppedQuietly = async (action: string) => {
    expect(await staysFalse(async () => (await el(page, 'codex-chat-error').count()) > 0 || (await el(page, 'continue-response-button').count()) > 0, 2_000),
      `${action} a goal ends its turn without an error or a Continue response.`).toBe(true)
  }
  const holdGoalClear = () => { rmSync(clearing, { force: true }); writeFileSync(clearHold, '') }
  const assertQuietWhileClearing = async (action: string, whileHeld: () => Promise<void> = async () => {}) => {
    await expect.poll(() => existsSync(clearing), { timeout: 20_000, message: `${action} stops the goal turn and starts /goal clear.` }).toBe(true)
    await expect(el(page, 'pause-response-button'), `${action} stops the goal's turn before /goal clear finishes.`).toHaveCount(0, { timeout: 10_000 })
    await assertStoppedQuietly(`${action} (while /goal clear runs)`)
    await expect(el(page, 'pause-response-button'), `The /goal clear that finishes ${action.toLowerCase()} is no turn to stop.`).toHaveCount(0)
    await attachScreenshot(page, CLAUDE_GOAL, `${action} a Claude goal while goal clear runs`)
    await attachElementScreenshot(el(page, 'message-composer-scroll-view').locator('xpath=..'), CLAUDE_GOAL, `${action} a Claude goal while goal clear runs - composer close up`)
    await whileHeld()
    rmSync(clearHold, { force: true })
  }
  const goalTitle = async () => {
    const title = el(page, 'active-goal-title')
    if (!(await title.count())) return ''
    return (await title.getAttribute('aria-label')) ?? (await title.getAttribute('data-accessibility-value')) ?? ((await title.textContent()) ?? '').trim()
  }

  try {
    const goalTaskID = playhouse.createTaskFixture('Untitled task', { roots: [playhouse.repository('primary')] })
    cli('conversation', 'provider', goalTaskID, 'set', 'claude')
    expect(cli('conversation', 'provider', goalTaskID).supportsGoals).toBe(true)
    expect(goal(goalTaskID), 'A Claude task with no session has no goal.').toBeUndefined()
    const noPause = playhouse.cliFailureWith(environment, 'conversation', 'goal', goalTaskID, 'pause')
    expect(noPause.status).toBe(1)
    expect(noPause.code).toBe('invalid_transition')
    const noResume = playhouse.cliFailureWith(environment, 'conversation', 'goal', goalTaskID, 'resume')
    expect(noResume.status).toBe(1)
    expect(noResume.code).toBe('invalid_transition')
    await openTask(page, 'Untitled task')
    await enterGoalMode(page)
    await el(page, 'send-message-button').click()
    await expect(el(page, 'codex-chat-error'), 'A blank goal is rejected.').toBeVisible({ timeout: 5_000 })
    await expect(el(page, 'codex-chat-error')).toContainText('4,000 characters')
    expect(goalCommands(), 'Rejected goal changes reach no Claude turn.').toEqual([])
    await attachScreenshot(page, CLAUDE_GOAL, 'Blank Claude goal rejected')

    // The composer's goal entry sends Claude Code's own /goal command as the turn's prompt.
    const objective = 'Write done.txt containing ok'
    await submitGoal(objective)
    await expect.poll(async () => goalCommands().includes(objective) && await turnIdle(), { timeout: 30_000, message: 'The goal turn should run and end.' }).toBe(true)
    const goalTurn = fixtureTurns().find(turn => turn.goalCommand === objective)
    expect(goalTurn).toBeTruthy()
    expect(goalTurn.userText, 'The prompt is exactly the /goal command.').toBe(`/goal ${objective}`)
    const titleTurn = [...fixtureTurns()].reverse().find(turn => String(turn.userText ?? '').startsWith('Write a concise task title'))
    expect(titleTurn).toBeTruthy()
    expect(String(titleTurn.userText), 'The title is generated from the objective.').toContain(objective)
    expect(String(titleTurn.userText), 'The title request leaves out the command.').not.toContain('/goal')
    await expect(el(page, 'task-view-title')).toHaveText('Generated Claude title', { timeout: 10_000 })
    await expect(roleMessages(page, 'user', `/goal ${objective}`).first(), 'The transcript shows the goal command.').toBeAttached({ timeout: 10_000 })
    const firstAnswer = roleMessages(page, 'assistant', `The goal is met: ${objective}`).first()
    await expect(firstAnswer, "The transcript shows the turn's answer.").toBeAttached({ timeout: 10_000 })
    const achievements = page.getByTestId('conversation-scroll-view').getByTestId('goal-achieved-banner')
    await expect(achievements.first(), 'A met Claude goal shows its achievement.').toBeVisible({ timeout: 10_000 })
    await expect(achievements.first()).toContainText('Goal achieved')
    await expect.poll(async () => {
      const [banner, answer] = await Promise.all([achievements.first().boundingBox(), firstAnswer.boundingBox()])
      return !!banner && !!answer && banner.y > answer.y + answer.height
    }, { timeout: 10_000, message: 'The achievement follows the turn that met the goal.' }).toBe(true)
    await expect(row, 'A met goal is no longer pursued.').toHaveCount(0)
    const met = goal(goalTaskID)
    expect(met?.status).toBe('complete')
    expect(met?.tokensUsed).toBe(1234)
    expect(met?.timeUsedSeconds).toBe(4)
    await attachScreenshot(page, CLAUDE_GOAL, 'Claude goal met - the goal turn and its answer')
    await attachElementScreenshot(achievements.first(), CLAUDE_GOAL, 'Claude goal achievement close up')

    // A held goal turn is a pursued goal that is working; pausing stops it and clears the goal.
    const second = 'Keep the build green'
    holdGoal()
    await submitGoal(second)
    await waitForWorkingGoal(second)
    await expect(row, 'A pursued Claude goal shows its row.').toBeVisible({ timeout: 10_000 })
    await expect.poll(async () => { const text = await goalTitle(); return text.includes('Pursuing goal') && text.includes(second) }, {
      timeout: 10_000, message: 'The goal title names the pursued goal.'
    }).toBe(true)
    await expect(el(page, 'pause-response-button'), "The window follows the goal's working turn with its stop control.").toBeVisible({ timeout: 10_000 })
    expect(goal(goalTaskID)?.status).toBe('active')
    await attachScreenshot(page, CLAUDE_GOAL, 'Pursuing a Claude goal while its turn works')
    await attachElementScreenshot(row, CLAUDE_GOAL, 'Pursued Claude goal row close up')
    holdGoalClear()
    await el(page, 'goal-pause-resume-button').click()
    await assertQuietWhileClearing('Pausing')
    await expect.poll(async () => (await goalTitle()).includes('Paused goal'), { timeout: 20_000, message: 'Pausing shows the paused goal.' }).toBe(true)
    await expect.poll(async () => JSON.stringify(goalCommands().slice(-2)) === JSON.stringify([second, 'clear']) && await turnIdle(), {
      timeout: 20_000, message: 'Pausing stops the goal turn and sends /goal clear.'
    }).toBe(true)
    releaseGoal()
    await expect(el(page, 'pause-response-button'), 'A paused goal has no turn working.').toHaveCount(0, { timeout: 10_000 })
    await assertStoppedQuietly('Pausing')
    expect(goal(goalTaskID)?.status, 'The paused goal persists.').toBe('paused')
    await attachScreenshot(page, CLAUDE_GOAL, 'Paused Claude goal')
    const pauseAgain = playhouse.cliFailureWith(environment, 'conversation', 'goal', goalTaskID, 'pause')
    expect(pauseAgain.status).toBe(1)
    expect(pauseAgain.code).toBe('invalid_transition')
    await attachElementScreenshot(row, CLAUDE_GOAL, 'Paused Claude goal row close up')
    await el(page, 'back-to-board-button').click()
    await openTask(page, 'Generated Claude title')
    await expect(row, 'Reopening the task restores the paused goal.').toBeVisible({ timeout: 10_000 })
    await expect.poll(async () => { const text = await goalTitle(); return text.includes('Paused goal') && text.includes(second) }, { timeout: 10_000 }).toBe(true)
    await expect(el(page, 'continue-response-button'), 'A reopened paused goal resumes from its row, not as a stopped response.').toHaveCount(0)

    // Resuming sends only the objective's /goal command again, never an unsent comment, and the goal completes.
    const goalAnswer = [...(playhouse.cli('conversation', 'history', goalTaskID)?.messages ?? [])].reverse()
      .find((message: any) => message.role === 'assistant' && typeof message.text === 'string' && message.text)
    expect(goalAnswer, "The goal's answer can be commented on.").toBeTruthy()
    // The comment is added in the window: the answer's text selected, then the selection pill's
    // Comment button and the comment popover (addCommentFromSelection).
    const commented = () => page.getByTestId(`assistant-message-${goalAnswer.id}`)
    expect(await scrollTranscriptUntilExists(page, commented()), "The goal's answer exposes its text.").toBe(true)
    expect(await revealInConversation(page, commented())).toBe(true)
    expect(await waitForStableFrame(commented())).toBe(true)
    await selectText(page, commented())
    await addCommentFromSelection(page, 'Unsent note before resuming')
    await expect.poll(() => taskRecord(playhouse, goalTaskID).pendingCommentCount, { timeout: 10_000 }).toBe(1)
    await expect(el(page, 'pending-comment-count'), 'The composer shows the unsent comment.').toContainText('1 comment', { timeout: 5_000 })
    await el(page, 'goal-pause-resume-button').click()
    await expect.poll(async () => goalCommands().filter(command => command === second).length === 2 && await turnIdle(), {
      timeout: 30_000, message: "Resuming sends the goal's command again, without the unsent comment."
    }).toBe(true)
    expect(taskRecord(playhouse, goalTaskID).pendingCommentCount, 'The comment stays unsent after resuming.').toBe(1)
    await expect(el(page, 'pending-comment-count'), 'The composer still shows the unsent comment.').toBeVisible()
    await attachScreenshot(page, CLAUDE_GOAL, 'Resumed Claude goal with the comment still unsent')
    await expect.poll(async () => (await row.count()) === 0 && (await el(page, 'prompt-suggestion-chip').count()) > 0, {
      timeout: 20_000, message: 'The resumed goal settles: its row closes and its suggestion shows.'
    }).toBe(true)
    // The comment chip's Discard comments badge discards it.
    const discardComments = el(page, 'discard-pending-comments-button')
    await expect(discardComments).toBeVisible({ timeout: 5_000 })
    expect(await waitForStableFrame(discardComments), 'The comment chip stops moving before it is discarded.').toBe(true)
    await discardComments.click()
    await expect(el(page, 'pending-comment-count'), 'Discarding removes the comment chip.').toHaveCount(0, { timeout: 5_000 })
    await expect.poll(() => taskRecord(playhouse, goalTaskID).pendingCommentCount, { timeout: 10_000 }).toBe(0)
    await expect.poll(() => roleMessages(page, 'assistant', `The goal is met: ${second}`).count(), {
      timeout: 15_000, message: "The resumed goal's answer is shown."
    }).toBeGreaterThan(0)
    // The first achievement may have scrolled out of the virtualized transcript; both stay recorded.
    const secondAnswers = roleMessages(page, 'assistant', `The goal is met: ${second}`)
    await expect.poll(async () => {
      const answer = await secondAnswers.last().boundingBox()
      if (!answer) return false
      const banners = await Promise.all((await achievements.all()).map(banner => banner.boundingBox()))
      return banners.some(banner => !!banner && banner.y > answer.y + answer.height)
    }, { timeout: 15_000, message: "The resumed goal's achievement follows its own answer." }).toBe(true)
    const timeline = await page.evaluate(id => localStorage.getItem(`playhouse.codex.goal-achievement-timeline.${id}`), goalTaskID.toUpperCase())
    expect((JSON.parse(timeline ?? '[]') as unknown[]).length, 'Both met goals keep their achievement.').toBe(2)
    await expect(row).toHaveCount(0, { timeout: 10_000 })
    expect(goal(goalTaskID)?.status).toBe('complete')
    await attachScreenshot(page, CLAUDE_GOAL, 'Resumed Claude goal met')

    // Clearing an active goal stops its turn and clears it in the session.
    const third = 'Document the release'
    holdGoal()
    await submitGoal(third)
    await waitForWorkingGoal(third)
    await expect.poll(async () => (await goalTitle()).includes(third), { timeout: 10_000 }).toBe(true)
    holdGoalClear()
    await el(page, 'goal-clear-button').click()
    // A message sent while /goal clear runs waits for it and then runs as the next turn.
    const note = 'Note the release date.'
    await assertQuietWhileClearing('Clearing', async () => {
      // A plain message, not a new goal.
      if (await isModeOn(page, 'conversation-goal-button')) await el(page, 'conversation-goal-button').click()
      await expect.poll(() => isModeOn(page, 'conversation-goal-button'), { timeout: 5_000 }).toBe(false)
      await composer(page).click()
      await page.keyboard.type(note)
      await el(page, 'send-message-button').click()
      await expect.poll(() => taskRecord(playhouse, goalTaskID).pendingSubmittedPrompt, {
        timeout: 10_000, message: 'The message sent during /goal clear is accepted.'
      }).toBe(note)
    })
    await expect(row, 'Clearing hides the goal.').toHaveCount(0, { timeout: 20_000 })
    const ranAfterLastClear = (text: string) => {
      const turns = fixtureTurns()
      const clear = turns.map(turn => turn.goalCommand).lastIndexOf('clear')
      return clear >= 0 && turns.slice(clear + 1).some(turn => turn.userText === text)
    }
    await expect.poll(async () => JSON.stringify(goalCommands().slice(-2)) === JSON.stringify([third, 'clear']) && ranAfterLastClear(note) && await turnIdle(), {
      timeout: 20_000, message: 'The message runs after /goal clear.'
    }).toBe(true)
    await expect(roleMessages(page, 'user', note).first(), 'The transcript shows the message sent during /goal clear.').toBeAttached({ timeout: 10_000 })
    releaseGoal()
    await assertStoppedQuietly('Clearing')
    expect(goal(goalTaskID), 'A cleared goal reads as none.').toBeUndefined()
    await attachScreenshot(page, CLAUDE_GOAL, 'Cleared Claude goal with the message sent during goal clear')

    // Clearing a paused goal sends nothing to Claude Code.
    const fourth = 'Tidy the changelog'
    holdGoal()
    await submitGoal(fourth)
    await waitForWorkingGoal(fourth)
    await expect.poll(async () => (await goalTitle()).includes(fourth), { timeout: 10_000 }).toBe(true)
    await el(page, 'goal-pause-resume-button').click()
    await expect.poll(async () => (await goalTitle()).includes('Paused goal') && await turnIdle(), { timeout: 20_000 }).toBe(true)
    releaseGoal()
    const sent = goalCommands().length
    await el(page, 'goal-clear-button').click()
    await expect(row).toHaveCount(0, { timeout: 10_000 })
    expect(goal(goalTaskID)).toBeUndefined()
    expect(goalCommands().length, 'Clearing a paused goal sends no command.').toBe(sent)

    // A goal set in a fresh optimized-context session carries its context in the launch instructions.
    const seededID = playhouse.createTaskFixture('Seeded goal task', { roots: [playhouse.repository('primary')] })
    cli('conversation', 'provider', seededID, 'set', 'claude')
    cli('conversation', 'context-mode', seededID, 'set', 'optimized')
    cli('conversation', 'send', seededID, '--message', 'Survey the repository.')
    cli('task', 'todo', 'add', seededID, '--title', 'Review survey')
    await returnToBoard(page)
    await openTask(page, 'Seeded goal task')
    await submitGoal('Summarize the survey')
    await expect.poll(async () => goalCommands().includes('Summarize the survey') && await turnIdle(), { timeout: 30_000 }).toBe(true)
    const seededGoal = goal(seededID)
    expect(seededGoal).toBeTruthy()
    await expect(roleMessages(page, 'user', '/goal Summarize the survey').first()).toBeAttached({ timeout: 10_000 })
    expect(seededGoal.status).toBe('complete')
    await attachScreenshot(page, CLAUDE_GOAL, 'Goal set in a fresh optimized-context session')
    const seededTurn = fixtureTurns().find(turn => turn.goalCommand === 'Summarize the survey')
    expect(seededTurn).toBeTruthy()
    expect(seededTurn.userText, 'No context goes ahead of the command.').toBe('/goal Summarize the survey')
    const seededArguments: string[] = seededTurn.arguments ?? []
    const appendIndex = seededArguments.indexOf('--append-system-prompt')
    expect(appendIndex).toBeGreaterThanOrEqual(0)
    const instructions = seededArguments[appendIndex + 1] ?? ''
    expect(instructions).toContain('<playhouse-handoff-context>')
    expect(instructions, 'The seed reaches Claude in its launch instructions.').toContain('Survey the repository.')

    // Clearing a met goal makes it read as none, and an over-long goal is rejected.
    cli('conversation', 'goal', seededID, 'clear')
    expect(goal(seededID), 'A cleared met goal reads as none.').toBeUndefined()
    const tooLong = playhouse.cliFailureWith(environment, 'conversation', 'goal', seededID, 'set', '--text', 'x'.repeat(4001))
    expect(tooLong.status).toBe(2)
    expect(tooLong.code).toBe('invalid_argument')

    // While a goal is active, an optimized follow-up keeps the goal's session.
    holdGoal()
    const heldSet = playhouse.startCLI(environment, 'conversation', 'goal', seededID, 'set', '--text', 'Hold the survey goal')
    await waitForWorkingGoal('Hold the survey goal')
    const heldSession = taskRecord(playhouse, seededID).claudeSessionID as string
    expect(heldSession).toBeTruthy()
    cli('conversation', 'stop', seededID)
    releaseGoal()
    const stopped = (await heldSet.finish()).response.result
    expect(stopped?.status, 'Stop leaves the goal set.').toBe('active')
    cli('conversation', 'send', seededID, '--message', 'Status update?')
    const followUp = [...fixtureTurns()].reverse().find(turn => String(turn.userText ?? '').endsWith('Status update?'))
    expect(followUp?.sessionID, "The goal's session is kept.").toBe(heldSession)
    expect(followUp?.resumed).toBe(true)
    cli('conversation', 'goal', seededID, 'clear')

    // A goal whose resumed session is missing gets the recovered conversation in its launch instructions.
    cli('conversation', 'context-mode', seededID, 'set', 'full')
    writeFileSync(executable + '.missing-resume', 'Playhouse test owns this missing-session trigger.\n')
    const recoveredGoal = cli('conversation', 'goal', seededID, 'set', '--text', 'Recheck the survey')
    expect(recoveredGoal?.status).toBe('complete')
    const recovered = fixtureTurns().find(turn => turn.goalCommand === 'Recheck the survey')
    expect(recovered).toBeTruthy()
    expect(recovered.userText, 'No recovered context goes ahead of the command.').toBe('/goal Recheck the survey')
    const recoveredArguments: string[] = recovered.arguments ?? []
    const recoveredIndex = recoveredArguments.indexOf('--append-system-prompt')
    expect(recoveredIndex).toBeGreaterThanOrEqual(0)
    expect(recoveredArguments[recoveredIndex + 1] ?? '', 'The recovered conversation reaches Claude in its launch instructions.').toContain('Survey the repository.')
  } finally {
    rmSync(hold, { force: true })
    rmSync(clearHold, { force: true })
  }
})

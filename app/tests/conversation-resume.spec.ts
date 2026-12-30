import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { openTask, ordinaryMessages, returnToBoard } from './support/transcript'
import { scrollTranscriptUntilExists } from './support/transcript-history'
import { selectMessageText, sendSideChatMessage, waitForSideChatBubble } from './support/sideChats'
import { waitForStableFrame, noTurnIsRunning } from './support/transcript-live'
import { fixtureHistory, transcriptContains, transcriptMessage, visibleText } from './support/transcript-live'
import { revealAllMessages } from './support/transcript-tools'
import { conversationTurnLock, isLockHeld } from './support/locks'
import { assistantRows, daemonPID, processRunning, relaunch, resolved, restartProvider } from './support/transcript-resume'

/**
 * New, resumed and reopened conversations: a new task's empty history, Claude and Codex sessions
 * resumed (or rebuilt from Playhouse's own transcript) across restarts, and a transcript a fresh
 * daemon serves from the local store.
 *
 * The native cases type into the composer and click Send, answer the Codex fixture's questions in
 * the question form and switch providers from the composer's menu, and ask in the side chat bubble
 * opened on a reply's selected text, and so do these.
 */

const story = 'BISCUIT-7 waited by the gate every evening. One night the boy finally came home.'

/** The fixture's recorded turns (`<executable>.history`). */
const fixtureTurns = (executable: string): Record<string, any>[] => fixtureHistory(executable).turns ?? []

/**
 * sendFromComposer: types the message and presses an enabled Send that starts a new turn. With
 * `replace`, the composer's text is selected first, so a draft a failed turn restored is replaced.
 */
async function sendFromComposer(page: Page, text: string, replace = false) {
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'The composer should accept a message.').toBeVisible({ timeout: 15_000 })
  await composer.click()
  if (replace) await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

/**
 * completeCurrentTaskWithFixtureAnswers through the window: sends the prompt from the composer,
 * answers the Codex fixture's questions in the question form (Blue, then the secret token),
 * reports the completed outcome while the fixture holds the turn, then waits until the task
 * settles in Review and the turn releases its reservation.
 */
async function completeWithQuestionForm(playhouse: Playhouse, page: Page, taskID: string, prompt: string) {
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE!
  const hold = `${executable}.outcome-hold`, active = `${executable}.outcome-active`, release = `${executable}.outcome-release`
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  writeFileSync(hold, '120')
  try {
    await sendFromComposer(page, prompt)
    await expect(page.getByTestId('ai-question-form-title'), 'The fixture turn asks its questions; a loaded VM can take over 10 seconds to start it.').toBeVisible({ timeout: 30_000 })
    const blue = page.getByTestId('conversation-user-input-request').getByRole('button', { name: 'Blue', exact: true }).first()
    await expect(blue, 'Question option is missing: Blue').toBeVisible({ timeout: 5_000 })
    await blue.scrollIntoViewIfNeeded()
    await blue.click()
    await expect(blue, 'Clicking the question option should select it: Blue').toHaveAttribute('data-accessibility-value', 'selected', { timeout: 3_000 })
    // The TextField atom carries its identifier on the label around its input.
    const token = page.getByTestId('ai-question-answer-token').locator('input')
    await token.click()
    await page.keyboard.type('fixture-secret')
    await page.getByTestId('submit-ai-answers-button').click()
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The fixture should hold after receiving answers so the task outcome can be reported.' }).toBe(true)
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 10_000 }).toBe('In Progress')
    expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 10_000, message: 'The completed turn should settle in Review.' }).toBe('Review')
    await expect.poll(() => isLockHeld(conversationTurnLock(playhouse.dataDirectory, taskID)), {
      timeout: 10_000, message: 'The completed turn should release its conversation-turn reservation.'
    }).toBe(false)
    await expect(page.getByTestId('pause-response-button'), 'The answered turn ends.').toHaveCount(0, { timeout: 10_000 })
  } finally {
    writeFileSync(release, 'Release the answered fixture turn.\n')
    await expect.poll(() => existsSync(active), { timeout: 10_000 }).toBe(false).catch(() => {})
    for (const file of [hold, active, release]) rmSync(file, { force: true })
  }
}

// case-contract: test_new_task_has_empty_conversation_history | The CLI creates an Untitled task with no roots, logs task.create.succeeded for its ID, verifies empty history, and deletes it cleanly. New Task logs start and completion events with the same attempt ID and created task ID, then opens one empty conversation, the board never showing the new task's card on the way, with the repository picker closed, the composer focused, and no create sheet. With no selected repositories, the empty conversation, centered over the composer, prominently says no repository is selected and, in place of the send-a-message prompt, shows a standalone round + button with its explanation, Add repositories to the task's context, as separate text centered below it; the + opens the header's Add repository picker and keeps the typed draft; typing starts immediately and, with a configured repository root, the UI enables standalone Send. Adding folder-only context leaves history empty, and backing out deletes the pending task without confirmation. Backlog's Add opens the same pending conversation. An externally written draft preserves that new task when going Back, and a guarded CLI delete refuses a pending task with a draft until it is cleared.
test('test_new_task_has_empty_conversation_history', async ({ playhouse }) => {
  const CASE = 'test_new_task_has_empty_conversation_history'
  test.setTimeout(180_000)
  // The native fixture's custom folder: a plain folder used as folder-only context.
  const custom = join(playhouse.root, 'fixtures', 'custom-folder')
  mkdirSync(custom, { recursive: true })
  writeFileSync(join(custom, 'notes.txt'), 'Folder-only context.\n')
  playhouse.cli('settings', 'set-parent', join(playhouse.root, 'fixtures'))
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('new-task-button')).toBeEnabled({ timeout: 15_000 })

  // openNewTaskConversation(watchingBoard: true): the board, which has no cards, never shows the
  // new task's card on the way to its conversation.
  await page.getByTestId('new-task-button').click()
  const composer = page.getByTestId('message-composer')
  const anyCard = page.locator('[data-testid^="task-card-"]')
  let cardShownOnBoard = false
  const deadline = Date.now() + 10_000
  while (Date.now() < deadline && await composer.count() === 0) {
    if (await page.getByTestId('board-title').isVisible() && await anyCard.count() > 0) { cardShownOnBoard = true; break }
  }
  expect(cardShownOnBoard, "New Task opens the conversation without first showing the new task's card on the board.").toBe(false)
  await expect(page.getByTestId('empty-conversation'), 'New Task should create and open an empty conversation.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-repository-search'), 'A new conversation should keep its repository picker closed.').toHaveCount(0)
  await expect(composer, 'A new conversation should focus the chat composer.').toBeFocused({ timeout: 10_000 })
  await page.keyboard.type('x')
  await expect(composer, 'The chat composer should receive keyboard input immediately.').toHaveText('x')
  await page.keyboard.press('Backspace')
  await expect(composer, 'The focus check should leave the new composer empty.').toHaveText('')
  await expect(page.getByTestId('create-task-button'), 'Direct creation should not show the New Task sheet.').toHaveCount(0)

  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'ui.new_task.started'), {
    timeout: 2_000, message: 'The New Task start event should reach the diagnostics file promptly after the click.'
  }).toBe(true)
  expect(app.windows().length, 'New Task should open one conversation window.').toBe(1)
  await expect(page.getByTestId('empty-conversation')).toBeVisible({ timeout: 10_000 })
  const repositoryTitle = page.getByTestId('empty-conversation-repository-title')
  await expect(repositoryTitle).toHaveAttribute('aria-label', 'No repository selected')
  const repositorySearch = page.getByTestId('conversation-repository-search')
  await expect(repositorySearch, 'The new conversation should keep the repository picker closed by default.').toHaveCount(0)
  await composer.click()
  await page.keyboard.type('Standalone draft')
  await expect(composer, 'The composer should receive typing immediately.').toHaveText('Standalone draft')
  await expect(page.getByTestId('create-task-button'), 'Direct task creation should not present a create sheet.').toHaveCount(0)
  await expect(page.getByTestId('workspace-repository-search'), 'The sheet repository search should not appear.').toHaveCount(0)
  await expect(page.getByTestId('send-message-button'), 'A configured root allows a standalone message even when no repository is selected.').toBeEnabled({ timeout: 5_000 })
  // With no repository, the empty state's + replaces the send-a-message prompt and opens the header's picker.
  const addRepositoryPrompt = page.getByTestId('empty-conversation-add-repository-button')
  await expect(addRepositoryPrompt, 'A task with no repository should show the add-repository + in its empty state.').toBeVisible({ timeout: 10_000 })
  await expect(addRepositoryPrompt).toHaveAttribute('aria-label', 'Add repository')
  await expect(page.getByTestId('model-prompt'), 'The add-repository prompt replaces the send-a-message prompt.').toHaveCount(0)
  const plusFrame = (await addRepositoryPrompt.boundingBox())!
  expect(Math.abs(plusFrame.width - plusFrame.height), 'The add-repository + should be a standalone round button, not a capsule with its caption.').toBeLessThan(2)
  expect(plusFrame.width, 'The + should hold only its icon, not the explanation.').toBeLessThan(60)
  const addRepositoryCaption = page.getByTestId('empty-conversation-add-repository-caption')
  await expect(addRepositoryCaption, 'The + should be explained by a caption.').toBeVisible({ timeout: 5_000 })
  await expect(addRepositoryCaption).toHaveText("Add repositories to the task's context")
  const captionFrame = (await addRepositoryCaption.boundingBox())!
  expect(captionFrame.y, 'The explanation should sit below the +, not beside it.').toBeGreaterThanOrEqual(plusFrame.y + plusFrame.height)
  const midX = (frame: { x: number; width: number }) => frame.x + frame.width / 2
  expect(Math.abs(midX(captionFrame) - midX(plusFrame)), 'The explanation should be centered under the +.').toBeLessThan(2)
  const composerMidX = midX((await composer.boundingBox())!)
  expect(Math.abs(midX((await repositoryTitle.boundingBox())!) - composerMidX),
    "The empty state's title should be centered over the composer, not pushed to the transcript's leading edge.").toBeLessThan(4)
  expect(Math.abs(midX(plusFrame) - composerMidX), "The empty state's + should be centered over the composer.").toBeLessThan(4)
  await attachScreenshot(page, CASE, 'Empty task shows the add-repository plus')
  await attachElementScreenshot(page.getByTestId('empty-conversation'), CASE, 'Add-repository plus and explanation close-up')
  await addRepositoryPrompt.click()
  await expect(repositorySearch, "Clicking the empty state's + should open the header's Add repository picker.").toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Add-repository plus opens the Add repository picker')
  await page.keyboard.press('Escape')
  await expect(repositorySearch, "Escape should close the picker the empty state's + opened.").toHaveCount(0, { timeout: 5_000 })
  await expect(composer, 'Opening the picker from the empty state keeps the typed draft.').toHaveText('Standalone draft')
  const shell = playhouse.cli('board', 'list').tasks[0]
  expect(shell, 'New Task should persist a pending task.').toBeTruthy()
  expect(shell.workspaceRoots ?? [], 'New Task should persist an empty pending task before repository selection.').toEqual([])
  const shellID: string = shell.id

  playhouse.cli('task', 'roots', 'set', shellID, '--root', custom)
  await expect(page.getByTestId('empty-conversation')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('task-view-title'), 'An empty conversation should keep its untitled title until the first prompt is added.').toHaveText('Untitled task')
  // The Electron task header draws no title-generation loader and the composer no Continue
  // control (continue-response-button) at all, so these two absences hold trivially there.
  await expect(page.getByTestId('task-title-generating-loader'), 'Title generation should not start before the first prompt.').toHaveCount(0)
  await expect(page.getByTestId('pause-response-button')).toHaveCount(0)
  await expect(page.getByTestId('continue-response-button')).toHaveCount(0)

  const createdTask = playhouse.cli('board', 'list').tasks[0]
  const createdTaskID: string = createdTask.id
  const newTaskEvents = playhouse.diagnostics().filter(event => ['ui.new_task.started', 'ui.new_task.succeeded'].includes(event.event))
  const started = newTaskEvents.find(event => event.event === 'ui.new_task.started')
  const succeeded = newTaskEvents.find(event => event.event === 'ui.new_task.succeeded')
  expect(started, 'New Task logs its start.').toBeTruthy()
  expect(succeeded, 'New Task logs its completion.').toBeTruthy()
  const attemptID = started!.attemptID as string
  expect(attemptID).toBeTruthy()
  expect(succeeded!.attemptID).toBe(attemptID)
  expect(String(succeeded!.taskID).toUpperCase()).toBe(createdTaskID.toUpperCase())
  expect(typeof succeeded!.durationMilliseconds).toBe('string')
  expect(createdTask.contextFolders).toEqual([playhouse.stored(custom)])
  expect(createdTask.workspaceRoots).toEqual([playhouse.stored(custom)])
  const history = playhouse.cli('conversation', 'history', createdTaskID)
  expect(history.activities ?? []).toHaveLength(0)
  expect(history.messages ?? []).toHaveLength(0)
  expect(history.diff).toBeUndefined()

  // Confirm the local draft really was saved before clearing it and leaving immediately.
  await expect.poll(() => playhouse.cli('task', 'get', createdTaskID).savedPrompt, { timeout: 10_000 }).toBe('Standalone draft')
  await composer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('confirm-discard-empty-task-button'), 'An empty new conversation should return to the board without a discard confirmation.').toHaveCount(0)
  const deleted = playhouse.cliFailure('task', 'get', createdTaskID)
  expect(deleted.status).toBe(3)
  expect(deleted.code).toBe('not_found')
  await attachScreenshot(page, CASE, 'New conversation shows its empty state')

  await page.getByTestId('add-backlog-task-button').click()
  await expect(page.getByTestId('empty-conversation'), "Backlog's Add opens the same pending conversation.").toBeVisible({ timeout: 10_000 })
  const other: string = playhouse.cli('board', 'list').tasks[0]?.id
  expect(other, "Backlog's Add persists a pending task.").toBeTruthy()
  const externalDraft = 'Draft written in another window.'
  playhouse.cli('task', 'draft', other, '--text', externalDraft)
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  const retained = playhouse.cli('task', 'get', other)
  expect(retained.savedPrompt).toBe(externalDraft)
  expect(retained.hasUnsentDraft).toBe(true)
  const card = page.getByTestId(`task-card-${other}`)
  await expect(card).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, CASE, 'Back keeps the pending task with its external draft')
  await attachElementScreenshot(card, CASE, 'Pending task kept on the board')
})

// case-contract: test_rootless_claude_resume_keeps_session_working_folder | A Claude task with no repository or folder starts its session in the configured repository root, and a later turn resumes that native session, without handoff context, in the folder its session recorded even after the repository root setting changes; a side chat forks and continues that session in the same recorded folder. A new rootless task follows the changed root, and when a session's recorded folder no longer exists the resumed turn runs in the current repository root.
test('test_rootless_claude_resume_keeps_session_working_folder', async ({ playhouse }) => {
  const CASE = 'test_rootless_claude_resume_keeps_session_working_folder'
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-session-cwd')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const claudeConfig = join(playhouse.dataDirectory, 'claude-config')
  playhouse.env.CLAUDE_CONFIG_DIR = claudeConfig
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR = claudeConfig
  // The native case launches with fixture.parent as the configured repository root, and later
  // changes it to fixture.alternateParent.
  const parent = join(playhouse.root, 'fixtures')
  playhouse.repository('primary')
  const alternateParent = join(playhouse.root, 'alternate-parent')
  mkdirSync(alternateParent, { recursive: true })
  playhouse.cli('settings', 'set-parent', parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })

  /** The fixture's latest recorded turn that matches, once recorded. */
  /** The newest recorded turn that matches, once more than `earlier` turns match (a repeated prompt matches its earlier turns too). */
  async function historyTurn(matches: (turn: Record<string, any>) => boolean, message: string, earlier = 0, timeout = 30_000) {
    let turn: Record<string, any> | undefined
    await expect.poll(() => {
      const found = fixtureTurns(executable).filter(matches)
      turn = found.length > earlier ? found.at(-1) : undefined
      return turn !== undefined
    }, { timeout, message }).toBe(true)
    return turn!
  }
  async function sendIn(title: string, text: string) {
    if (await page.getByTestId('back-to-board-button').isVisible()) await returnToBoard(page)
    await openTask(page, title)
    const sent = (candidate: Record<string, any>) => candidate.userText === text
    const earlier = fixtureTurns(executable).filter(sent).length
    await sendFromComposer(page, text)
    const turn = await historyTurn(sent, `The Claude turn "${text}" should run.`, earlier)
    await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000, message: `The Claude turn "${text}" should run and finish.` }).toBe(true)
    return turn
  }
  function createRootlessClaudeTask(title: string) {
    const created = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--provider', 'claude')
    expect(created.workspaceRoots).toEqual([])
  }

  createRootlessClaudeTask('Rootless Claude resume')
  const first = await sendIn('Rootless Claude resume', 'Tell me a very short dog story.')
  expect(first.resumed).toBe(false)
  expect(resolved(first.cwd), 'A rootless Claude task starts in the configured repository root.').toBe(resolved(parent))
  playhouse.cli('settings', 'set-parent', alternateParent)
  const taskID = playhouse.taskID('Rootless Claude resume')
  const replies = ordinaryMessages(playhouse.cli('conversation', 'history', taskID).messages ?? []).filter(message => message.role === 'assistant')
  const reply = replies.at(-1)
  expect(reply, 'The story turn stored a reply.').toBeTruthy()
  const replyText = page.getByTestId(`assistant-message-${reply.id}`)
  await expect(replyText, 'The story reply should be visible.').toBeAttached({ timeout: 10_000 })
  expect(await scrollTranscriptUntilExists(page, replyText)).toBe(true)
  expect(await waitForStableFrame(replyText), 'The reply should settle before its text is selected.').toBe(true)
  // A side chat forks the session from, and keeps, the folder the session recorded: the reply's
  // text is selected and asked about in the side chat bubble, twice, then Escape closes it.
  const selection = await selectMessageText(page, replyText, story)
  await waitForSideChatBubble(page, CASE, selection.bounds)
  await sendSideChatMessage(page, 'Why a dog?', 1, 'Side chat about')
  const fork = await historyTurn(turn => turn.forkedFrom === first.sessionID, 'The side chat turn should be recorded.', 0, 10_000)
  expect(resolved(fork.cwd), 'A side chat forks a rootless session in its recorded folder.').toBe(resolved(parent))
  await sendSideChatMessage(page, 'And then?', 3, 'Side chat follow-up 2 on')
  const followUp = await historyTurn(turn => String(turn.userText ?? '').includes('And then?'), 'The side chat follow-up should be recorded.', 0, 10_000)
  expect(followUp.sessionID).toBe(fork.sessionID)
  expect(followUp.resumed).toBe(true)
  expect(resolved(followUp.cwd), "A continued side chat resumes in its fork's recorded folder.").toBe(resolved(parent))
  await attachScreenshot(page, CASE, 'Side chat on a rootless Claude task continued in its recorded folder')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('side-chat-bubble'), 'Escape should close the side chat bubble.').toHaveCount(0, { timeout: 5_000 })
  const resumed = await sendIn('Rootless Claude resume', 'Please inspect the workspace.')
  expect(resumed.resumed).toBe(true)
  expect(resumed.sessionID).toBe(first.sessionID)
  expect(resolved(resumed.cwd), 'A resumed rootless session keeps the folder its session recorded.').toBe(resolved(parent))
  expect(String(resumed.userText ?? '')).not.toContain('<playhouse-handoff-context>')
  await expect.poll(() => transcriptContains(page, 'Inspection done: the workspace is ready.'), { timeout: 10_000 }).toBe(true)
  await attachScreenshot(page, CASE, 'Rootless Claude task resumed its native session after the root changed')

  // A recorded folder that is gone falls back to the current repository root.
  const vanishingRoot = join(playhouse.dataDirectory, 'vanishing-root')
  mkdirSync(vanishingRoot, { recursive: true })
  const vanishingResolved = resolved(vanishingRoot)
  playhouse.cli('settings', 'set-parent', vanishingRoot)
  createRootlessClaudeTask('Rootless Claude moved root')
  const started = await sendIn('Rootless Claude moved root', 'Tell me a very short dog story.')
  expect(resolved(started.cwd), 'A new rootless task follows the changed repository root.').toBe(vanishingResolved)
  playhouse.cli('settings', 'set-parent', alternateParent)
  rmSync(vanishingRoot, { recursive: true, force: true })
  const moved = await sendIn('Rootless Claude moved root', 'Please inspect the workspace.')
  expect(moved.resumed).toBe(true)
  expect(resolved(moved.cwd), 'A session whose recorded folder is gone resumes in the current root.').toBe(resolved(alternateParent))
  await attachScreenshot(page, CASE, 'Rootless Claude session resumed in the current root after its folder was removed')
})

// case-contract: test_claude_resume_recovers_visible_history | A Claude turn that fails after Claude Code created its session leaves that session in place, and the next turn resumes it instead of claiming the same session ID again. After a Claude turn and Playhouse restart, if Claude cannot find its native resumed session, the retried fresh session receives the prior visible conversation from Playhouse's persisted transcript together with the new prompt. Claude completes the turn, and fresh CLI/XPC history and the visible UI retain both turns. A normal Claude resume continues using the native session without receiving duplicate handoff context. If a task has todos, the retry carries its current snapshot and the recovered history carries no old snapshot.
test('test_claude_resume_recovers_visible_history', async ({ playhouse }) => {
  const CASE = 'test_claude_resume_recovers_visible_history'
  test.setTimeout(360_000)
  const executable = playhouse.claudeFixture('claude-fixture-resume-recovery')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Claude resume recovery UI'
  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await openTask(page, title)
  const task = () => playhouse.cli('task', 'get', taskID)

  // A first turn that fails after Claude Code created the session must not leave the
  // conversation unresumable: the retry resumes that session instead of claiming its ID again.
  // A prior failed turn restores its text as a pending draft so the user can retry it; each send
  // selects that first, so the typed message replaces it.
  await sendFromComposer(page, 'Please fail-this-claude-turn.', true)
  await expect.poll(() => task().status, { timeout: 20_000, message: 'A failed Claude turn should move the task to Blocked.' }).toBe('Blocked')
  expect(String(task().statusMessage ?? ''), 'The Blocked reason should name the provider failure.').toContain('Claude Code stopped unexpectedly')
  await attachScreenshot(page, CASE, 'Claude turn failed after its session was created')
  const sessionAfterFailure = task().claudeSessionID
  expect(typeof sessionAfterFailure).toBe('string')

  await sendFromComposer(page, 'Tell me a very short dog story.', true)
  await expect.poll(() => transcriptContains(page, story), { timeout: 20_000 }).toBe(true)
  await attachScreenshot(page, CASE, 'The next turn resumes the session the failed turn left behind')
  const afterFailureTurn = fixtureTurns(executable).filter(turn => turn.userText === 'Tell me a very short dog story.').at(-1)
  expect(afterFailureTurn?.resumed, 'A session left behind by a failed turn must be resumed, not claimed again.').toBe(true)
  expect(afterFailureTurn?.sessionID).toBe(sessionAfterFailure)
  await expect.poll(() => task().status, { timeout: 20_000 }).toBe('Review')
  playhouse.cli('task', 'todo', 'add', taskID, '--title', 'Review recovery')
  await sendFromComposer(page, 'Please inspect the workspace.', true)
  await expect.poll(() => transcriptContains(page, 'Inspection done: the workspace is ready.'), { timeout: 20_000 }).toBe(true)
  await expect(page.getByTestId('pause-response-button'), 'The normal resumed Claude turn should finish.').toHaveCount(0, { timeout: 20_000 })
  const normalResume = fixtureTurns(executable).find(turn => String(turn.userText ?? '').endsWith('Please inspect the workspace.'))
  expect(normalResume?.resumed).toBe(true)
  expect(String(normalResume?.userText ?? '')).not.toContain('<playhouse-handoff-context>')

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  expect(await revealAllMessages(page), 'The reopened conversation should load its earlier turns as the reader scrolls up.').toBe(true)
  // A virtualized transcript renders rows only near the viewport, so each row is scrolled to.
  expect(await scrollTranscriptUntilExists(page, visibleText(page, story)), "The first Claude answer should restore from Playhouse's persisted transcript.").toBe(true)
  expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, 'Please inspect the workspace.')), 'The previous user prompt should remain in the reopened transcript.').toBe(true)
  expect(await scrollTranscriptUntilExists(page, visibleText(page, 'Inspection done: the workspace is ready.')), "The second Claude answer should also restore from Playhouse's persisted transcript.").toBe(true)
  const missingResume = executable + '.missing-resume'
  expect(existsSync(missingResume)).toBe(false)
  writeFileSync(missingResume, 'Playhouse test owns this missing-session trigger.\n')

  playhouse.cli('task', 'todo', 'start', taskID, '1')
  await sendFromComposer(page, 'What happened earlier?', true)
  // Earlier status nudges already show "OK." replies, so wait for the recovered turn itself.
  await expect.poll(() => fixtureTurns(executable).some(turn => String(turn.userText ?? '').endsWith('What happened earlier?')), {
    timeout: 20_000, message: 'Claude should complete after rebuilding its session from saved history.'
  }).toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000, message: 'The recovered turn and its status nudges should finish.' }).toBe(true)
  // No turn runs for a moment between the recovered turn and its nudge, so wait for where the
  // nudges leave the task: neither reply reports an outcome.
  await expect.poll(() => String(task().statusMessage ?? ''), { timeout: 30_000, message: 'The unanswered status nudges should leave the task Blocked.' })
    .toContain('one recovery prompt went unanswered')
  const recoveredTurn = fixtureTurns(executable).filter(turn => !String(turn.userText ?? '').toLowerCase().includes('playhouse internal outcome nudge:')).at(-1)
  expect(recoveredTurn?.resumed ?? true, 'A missing native session should retry as a new Claude session.').toBe(false)
  const recoveryPrompt = String(recoveredTurn?.userText ?? '')
  expect(recoveryPrompt).toContain('<playhouse-handoff-context>')
  expect(recoveryPrompt).toContain('User: Tell me a very short dog story.')
  expect(recoveryPrompt).toContain(`Claude: ${story}`)
  expect(recoveryPrompt).toContain('User: Please inspect the workspace.')
  expect(recoveryPrompt).toContain('Claude: Inspection done: the workspace is ready.')
  const todoParts = recoveryPrompt.split('</playhouse-handoff-context>')
  expect(todoParts[0]).not.toContain('Review recovery')
  expect(todoParts.at(-1)).toContain('#1 [in_progress] "Review recovery"')
  // The nudge and its reply push the user's message above the lazily rendered rows.
  expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, 'What happened earlier?')), "The recovered turn's prompt stays in the transcript.").toBe(true)
  expect(await transcriptContains(page, 'playhouse-todo-state')).toBe(false)
  expect(recoveryPrompt.endsWith('What happened earlier?')).toBe(true)

  const texts = (playhouse.cli('conversation', 'history', taskID).messages as any[]).map(message => message.text)
  expect(texts).toContain('Tell me a very short dog story.')
  expect(texts).toContain('What happened earlier?')
  expect(texts).toContain('OK.')
})

// case-contract: test_codex_resume_recovers_visible_history | After a Codex turn and a provider restart, a normal Codex send resumes the saved thread without handoff context. If Codex then reports that it no longer has the thread, Playhouse starts a new Codex thread, saves its ID on the task, and sends the prior visible conversation from Playhouse's persisted transcript together with the new prompt; Codex completes the turn, the replacement is recorded in diagnostics, the next send continues on the new thread without handoff context, and fresh CLI/XPC history and the visible UI retain every turn.
test('test_codex_resume_recovers_visible_history', async ({ playhouse }) => {
  const CASE = 'test_codex_resume_recovers_visible_history'
  test.setTimeout(420_000)
  // The native case copies the codex-fixture-ui fixture to this name.
  const executable = playhouse.codexFixture('resume-recovery')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Codex resume recovery UI'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  const reply = 'Answers received: Blue / fixture-secret.'
  const lastTurnStart = (message: string): Record<string, any> => {
    const start = readFileSync(executable + '.turn-starts', 'utf8').split('\n').filter(Boolean)
      .map(line => JSON.parse(line)).filter(record => String(record.text ?? '').endsWith(message)).at(-1)
    expect(start, `Codex never started a turn for ${message}.`).toBeTruthy()
    return start
  }
  const codexThreadID = (): string => {
    const thread = playhouse.cli('task', 'get', taskID).codexThreadID
    expect(typeof thread).toBe('string')
    return thread
  }
  /** completeCurrentTaskWithFixtureAnswers from the window, then the turn's answer is shown. */
  async function complete(prompt: string) {
    await completeWithQuestionForm(playhouse, page, taskID, prompt)
    await expect(assistantRows(page, reply).first(), `The answer to ${prompt} should be shown.`).toBeAttached({ timeout: 10_000 })
  }

  await openTask(page, title)
  await complete('Start with Codex.')
  const originalThread = codexThreadID()

  // A working resume after a restart keeps the thread and sends no transcript.
  await restartProvider(playhouse, executable)
  await complete('Continue normally.')
  const normal = lastTurnStart('Continue normally.')
  expect(normal.threadId).toBe(originalThread)
  expect(normal.text, 'A working resume must not receive duplicate transcript context.').toBe('Continue normally.')

  // Codex loses the thread while Playhouse is closed; the reopened conversation still shows it.
  const missing = executable + '.missing-thread'
  expect(existsSync(missing)).toBe(false)
  await restartProvider(playhouse, executable)
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  expect(await revealAllMessages(page), 'The reopened conversation should load its earlier turns as the reader scrolls up.').toBe(true)
  expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, 'Start with Codex.')), "The first prompt should restore from Playhouse's persisted transcript.").toBe(true)
  expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, 'Continue normally.')), "The second prompt should restore from Playhouse's persisted transcript.").toBe(true)
  await attachScreenshot(page, CASE, 'Codex conversation reopened before its thread went missing')
  // Armed only now, so the send's resume is the one that finds the thread gone.
  writeFileSync(missing, 'Playhouse test owns this missing-thread trigger.\n')

  await complete('What happened earlier?')
  expect(existsSync(missing), 'Codex should have been asked to resume the missing thread.').toBe(false)
  const replacement = codexThreadID()
  expect(replacement, 'A missing thread is replaced by a new one saved on the task.').not.toBe(originalThread)
  const recovered = lastTurnStart('What happened earlier?')
  expect(recovered.threadId).toBe(replacement)
  const recoveryPrompt = String(recovered.text)
  expect(recoveryPrompt).toContain('<playhouse-handoff-context>')
  expect(recoveryPrompt).toContain('User: Start with Codex.')
  expect(recoveryPrompt).toContain('User: Continue normally.')
  expect(recoveryPrompt).toContain(`Codex: ${reply}`)
  expect(recoveryPrompt, 'The new prompt is not repeated inside its own context.').not.toContain('User: What happened earlier?')
  expect(recoveryPrompt.endsWith('What happened earlier?')).toBe(true)
  const replaced = playhouse.diagnostics().filter(event =>
    event.event === 'conversation.thread.replaced_missing' && String(event.taskID).toUpperCase() === taskID.toUpperCase())
  expect(replaced.map(event => [event.provider, event.missingThreadID, event.threadID])).toEqual([['codex', originalThread, replacement]])
  await expect(transcriptMessage(page, 'What happened earlier?'), "The transcript shows the user's own prompt.").toBeAttached({ timeout: 10_000 })
  expect(await transcriptContains(page, '<playhouse-handoff-context>'), 'The transcript does not show the context sent with it.').toBe(false)
  await attachScreenshot(page, CASE, 'Codex thread replaced after it went missing')

  await complete('And after that?')
  const following = lastTurnStart('And after that?')
  expect(following.threadId).toBe(replacement)
  expect(following.text, 'The replacement thread already has the conversation.').toBe('And after that?')

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  expect(await revealAllMessages(page), 'The reopened conversation should load its earlier turns as the reader scrolls up.').toBe(true)
  const prompts = ['Start with Codex.', 'Continue normally.', 'What happened earlier?', 'And after that?']
  for (const prompt of prompts) {
    expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, prompt)), `${prompt} should remain in the reopened transcript.`).toBe(true)
  }
  await attachScreenshot(page, CASE, 'Every turn remains after the replaced thread continues')
  const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const userTexts = messages.filter(message => message.role === 'user').map(message => String(message.text ?? ''))
  for (const prompt of prompts) expect(userTexts, `${prompt} should persist in fresh CLI/XPC history.`).toContain(prompt)
  expect(userTexts.some(text => text.includes('<playhouse-handoff-context>'))).toBe(false)
  expect(messages.filter(message => message.role === 'assistant' && message.text === reply)).toHaveLength(4)
})

// case-contract: test_conversation_transcript_reopens_from_local_store | Playhouse stores every conversation turn in its own transcript store, for Codex and Claude alike. After a Codex turn and, following a provider switch, a Claude turn, a fresh daemon serves the same messages, roles, texts, providers and order without asking Codex for its thread history: Codex replies stay labeled Codex with the model that wrote them, Claude replies stay labeled Claude, and a limited read returns only the latest page with the count of earlier messages and keeps the Codex-to-Claude boundary after the last Codex message.
test('test_conversation_transcript_reopens_from_local_store', async ({ playhouse }) => {
  const CASE = 'test_conversation_transcript_reopens_from_local_store'
  test.setTimeout(300_000)
  const executable = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-local-store')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Local transcript UI'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  await openTask(page, title)
  // The native composer's model picker loads Codex's live model list as the task opens, which saves
  // the names replies are labelled with; the Electron composer reads only the cached list until its
  // picker opens, so the CLI loads the live list here.
  expect((playhouse.cli('conversation', 'models', taskID).models ?? []).map((model: any) => model.name)).toContain('GPT-6 Luna')
  await completeWithQuestionForm(playhouse, page, taskID, 'Start with Codex.')
  const codexReply = transcriptMessage(page, 'Answers received: Blue / fixture-secret.')
  await expect(codexReply).toBeAttached({ timeout: 10_000 })

  const providerMenu = page.getByTestId('conversation-provider-menu')
  await expect(providerMenu).toBeEnabled({ timeout: 10_000 })
  await providerMenu.click()
  const claudeChoice = page.getByTestId('conversation-provider-claude')
  await expect(claudeChoice).toBeVisible({ timeout: 5_000 })
  await claudeChoice.click()
  await expect(page.getByTestId('provider-boundary-claude')).toBeAttached({ timeout: 10_000 })
  await sendFromComposer(page, 'Tell me a very short dog story.')
  const storyStart = 'BISCUIT-7 waited by the gate every evening.'
  // A message's group carries its whole text as the label.
  const storyText = () => page.locator(`[role="group"][aria-label^=${JSON.stringify(storyStart)}]`).first()
  await expect(storyText(), 'The Claude reply streams into the transcript.').toBeAttached({ timeout: 20_000 })
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 20_000, message: 'The Claude turn settles.' }).toBe(true)
  await attachScreenshot(page, CASE, 'Codex and Claude turns in one transcript')
  const beforeMessages: any[] = playhouse.cli('conversation', 'history', taskID).messages

  // Reopening must come from Playhouse's own store, never from Codex's thread, even in a fresh
  // daemon that has no turn of this conversation in memory.
  const methods = executable + '.methods'
  const loggedTurns = existsSync(methods) ? readFileSync(methods, 'utf8') : ''
  expect(loggedTurns.split('\n'), "The method log records this case's Codex requests.").toContain('turn/start')
  writeFileSync(methods, '')
  await page.getByTestId('back-to-board-button').click()
  const firstPID = daemonPID(playhouse)
  expect(firstPID).toBeTruthy()
  await app.close()
  process.kill(firstPID!, 'SIGKILL')
  await expect.poll(() => processRunning(firstPID), { timeout: 10_000, message: 'The daemon that recorded the turns is gone.' }).toBe(false)
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  await openTask(page, title)
  // A reopened conversation renders from its latest turn; earlier turns render as it scrolls up.
  const reopenedCodexReply = transcriptMessage(page, 'Answers received: Blue / fixture-secret.')
  await expect(storyText(), 'The Claude reply reopens from the local store.').toBeAttached({ timeout: 10_000 })
  const claudeReplyID = beforeMessages.filter(message => message.role === 'assistant' && message.provider === 'claude').at(-1)?.id
  expect(claudeReplyID).toBeTruthy()
  const claudeLabel = page.getByTestId(`assistant-provider-${claudeReplyID}`)
  await expect(claudeLabel).toBeAttached({ timeout: 5_000 })
  await expect(claudeLabel, 'The Claude reply keeps its provider label.').toHaveText(/^Claude/)
  await attachElementScreenshot(claudeLabel, CASE, 'Reopened Claude reply keeps its provider label')
  expect(await scrollTranscriptUntilExists(page, reopenedCodexReply), 'The Codex reply reopens from the local store.').toBe(true)
  const codexReplyID = beforeMessages.filter(message => message.role === 'assistant' && message.provider === 'codex').at(-1)?.id
  expect(codexReplyID).toBeTruthy()
  const codexLabel = page.getByTestId(`assistant-provider-${codexReplyID}`)
  await expect(codexLabel, 'The Codex reply keeps its provider and model label.').toHaveText('Codex · Luna')
  const boundary = page.getByTestId('provider-boundary-claude')
  await expect(boundary, 'The provider boundary reopens between the turns.').toBeAttached()
  const [codexBox, boundaryBox] = [await reopenedCodexReply.boundingBox(), await boundary.boundingBox()]
  expect(codexBox && boundaryBox, 'The Codex reply and the boundary are laid out.').toBeTruthy()
  expect(codexBox!.y + codexBox!.height, 'The boundary follows the Codex turn.').toBeLessThan(boundaryBox!.y)
  await expect(storyText(), 'Scrolling up keeps the Claude turn rendered below.').toBeAttached()
  const storyBox = await storyText().boundingBox()
  expect(storyBox, 'The Claude reply is laid out.').toBeTruthy()
  expect(boundaryBox!.y + boundaryBox!.height, 'The Codex turn stays before the Claude turn.').toBeLessThan(storyBox!.y)
  await attachScreenshot(page, CASE, 'Transcript reopened from the local store after relaunch')
  await attachElementScreenshot(codexLabel, CASE, 'Reopened Codex reply keeps its model label')

  const secondPID = daemonPID(playhouse)
  expect(secondPID, 'A fresh daemon serves the reopened conversation.').not.toBe(firstPID)
  const after = playhouse.cli('conversation', 'history', taskID)
  const summary = (messages: any[]) => messages.map(message =>
    `${message.id ?? ''}|${message.role ?? ''}|${message.provider ?? ''}|${message.modelID ?? ''}|${message.text ?? ''}`)
  expect(summary(after.messages), 'The reopened transcript is unchanged.').toEqual(summary(beforeMessages))
  expect(beforeMessages.some(message => message.role === 'assistant' && message.provider === 'codex' && !!message.modelID)).toBe(true)
  const pageRead = playhouse.cli('conversation', 'history', taskID, '--limit', '2')
  expect(summary(pageRead.messages)).toEqual(summary(beforeMessages).slice(-2))
  expect(pageRead.earlierMessageCount).toBe(beforeMessages.length - 2)
  const lastCodexMessageID = beforeMessages.filter(message => message.provider === 'codex').at(-1)?.id
  expect(lastCodexMessageID).toBeTruthy()
  const boundaries = (history: any): string[] => (history.providerBoundaries ?? []).map((entry: any) => `${entry.provider ?? ''}|${entry.afterMessageID ?? ''}`)
  expect(boundaries(after)).toEqual([`claude|${lastCodexMessageID}`])
  expect(boundaries(pageRead), 'A limited read keeps the Codex-to-Claude boundary after the last Codex message.').toEqual([`claude|${lastCodexMessageID}`])
  const requested = (existsSync(methods) ? readFileSync(methods, 'utf8') : '').split('\n')
  for (const method of ['thread/read', 'thread/turns/list', 'thread/items/list']) {
    expect(requested, 'Reopening never asks Codex for its thread history.').not.toContain(method)
  }
})

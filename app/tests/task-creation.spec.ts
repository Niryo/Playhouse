import { randomUUID } from 'node:crypto'
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachScreenshot, card, expectTaskIn } from './support/board'
import { chooseInPanel, folderPanel } from './support/systemPanels'
import { git } from './support/git'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import {
  holdRepositoryAllocationLock, newestBoardTask, openNewTaskConversation, replaceText, repositoryFixture, searchInput
} from './support/repositories'
import { completeTaskWithFixtureAnswers } from './support/turns'
import { settleFixturePrompt } from './support/transcript'

/**
 * Task creation (PlayhouseUITests+Cases01 and +Cases02): New Task's empty conversation and its
 * header picker, the pending repository settings it saves without Git, the existing-branch
 * worktree a start reuses, an assigned branch refused in the window, and concurrent creates of
 * one branch serialized through the repository allocation lock. Every change goes through the
 * daemon's task and task repository operations, the CLI's; turns run the Codex fixture, one
 * representative provider, since creation and repository settings are shared Playhouse logic.
 */

type Row = Record<string, any>

/** launchApp(defaultParent:): the suggestion folder is saved before the window opens (none for `null`). */
async function launch(playhouse: Playhouse, parent: string | null): Promise<{ app: ElectronApplication; page: Page }> {
  if (parent) playhouse.cli('settings', 'set-parent', parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  return { app, page }
}

/** openTask(named:): back to the board if a task is open, then the card's title opens it. */
async function openTask(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  }
  const target = card(page, title)
  await expect(target, `Task card is missing: ${title}`).toBeVisible({ timeout: 10_000 })
  await target.click({ position: { x: 16, y: 12 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  // waitForConversationLoad
  await expect(page.getByTestId('conversation-scroll-view').or(page.getByTestId('empty-conversation')).first()).toBeVisible({ timeout: 15_000 })
  await settleFixturePrompt(page)
}

/** chooseRepositorySuggestion: the header picker (opened if needed) filtered to the repository, which is chosen. */
async function chooseRepositorySuggestion(page: Page, name: string) {
  if (await page.getByTestId('conversation-repository-search').count() === 0) await page.getByTestId('add-conversation-repository-button').click()
  await expect(page.getByTestId('conversation-repository-search'), 'The conversation picker should be open before choosing a repository.').toBeVisible({ timeout: 5_000 })
  await replaceText(page, searchInput(page), name)
  const suggestion = page.getByTestId(`conversation-repository-suggestion-${name}`)
  await expect(suggestion, `No repository suggestion for ${name}.`).toBeVisible({ timeout: 10_000 })
  await suggestion.click()
  await expect(page.getByTestId(`conversation-repository-badge-${name}`), 'The selected repository should appear in the conversation header.').toBeVisible({ timeout: 10_000 })
}

const fieldKey: Record<string, string> = { branch: 'branch', 'branch-from': 'branchFrom', 'merge-target': 'mergeTarget' }

/**
 * setConversationRepositoryField: the chip's settings, the field's pencil, the value typed and its
 * checkmark; the newest board task saves it, then Escape closes the settings.
 */
async function setRepositoryField(page: Page, playhouse: Playhouse, repository: string, field: string, value: string) {
  const badge = page.getByTestId(`conversation-repository-badge-${repository}`)
  await expect(badge, `The conversation should show ${repository} before editing its settings.`).toBeVisible({ timeout: 5_000 })
  await badge.click()
  const edit = page.getByTestId(`conversation-repository-${field}-edit`)
  await expect(edit, `The conversation repository settings should expose the ${field} edit control.`).toBeVisible({ timeout: 5_000 })
  await edit.click()
  const input = page.getByTestId(`conversation-repository-${field}`).locator('input')
  await expect(input).toBeVisible({ timeout: 5_000 })
  await input.fill(value)
  await page.getByTestId(`conversation-repository-${field}-save`).click()
  await expect.poll(() => (newestBoardTask(playhouse).repositoryWorktrees as Row[] ?? [])
    .find(record => String(record.repositoryPath).split('/').pop() === repository)?.[fieldKey[field]],
  { timeout: 10_000, message: `The conversation should persist the edited ${field} value.` }).toBe(value)
  await expect(page.getByTestId(`conversation-repository-${field}`), 'A saved value should leave edit mode.').toHaveCount(0, { timeout: 5_000 })
  await page.keyboard.press('Escape')
  await expect(edit, 'Escape should close the repository settings.').toHaveCount(0, { timeout: 5_000 })
}

/**
 * saveNewTaskPromptAndReturnToBoard: types the prompt (the title by default) into the new task's
 * composer, goes back to the board, which keeps the autosaved prompt, and names the task.
 */
async function savePromptAndReturn(page: Page, playhouse: Playhouse, title: string, prompt?: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'The direct-created task should expose its conversation composer.').toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(prompt ?? title)
  await expect(composer).toHaveText(prompt ?? title, { timeout: 5_000 })
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title'), 'Returning to the board should preserve the automatically saved prompt.').toBeVisible({ timeout: 10_000 })
  const task = newestBoardTask(playhouse)
  expect(task.id, 'The created task should remain in Backlog after saving its prompt.').toBeTruthy()
  playhouse.cli('task', 'rename', task.id, '--title', title)
  await expect.poll(() => playhouse.cli('task', 'get', task.id).title, { timeout: 10_000 }).toBe(title)
  await expect(card(page, title), 'The created task should be visible with its deterministic test title.').toBeVisible({ timeout: 10_000 })
}

const worktrees = (playhouse: Playhouse, taskID: string): Row[] => playhouse.cli('task', 'get', taskID).repositoryWorktrees ?? []
const repositoryRecord = (playhouse: Playhouse, taskID: string, repository: string) =>
  worktrees(playhouse, taskID).find(record => record.repositoryPath === repository)

/**
 * assertOrderedRoots (PlayhouseUITestSupport03): the open task's roots that aren't its repository
 * worktrees are named once each, in order, by the working-folders summary; with none there is none.
 */
async function expectOrderedRoots(page: Page, playhouse: Playhouse, paths: string[]) {
  const title = (await page.getByTestId('task-view-title').textContent()) ?? ''
  const repositories = worktrees(playhouse, playhouse.taskID(title)).map(record => record.worktreePath as string)
  const contextFolders = paths.filter(path => !repositories.includes(path))
  const summary = page.getByTestId('working-folders-summary')
  if (!contextFolders.length) {
    await expect(summary, 'Repository worktrees should not be repeated as additional working folders.').toHaveCount(0)
    return
  }
  await expect(summary, 'Working folder summary is missing.').toBeVisible({ timeout: 10_000 })
  const text = [await summary.getAttribute('aria-label'), await summary.getAttribute('data-accessibility-value')].filter(Boolean).join(' ')
  for (const repository of repositories) {
    expect(text).not.toContain(repository)
  }
  let searchStart = 0
  for (const path of contextFolders) {
    const index = text.indexOf(path, searchStart)
    expect(index, `Folders are missing or out of order: ${text}`).toBeGreaterThanOrEqual(0)
    searchStart = index + path.length
  }
}

const REJECTS = 'test_task_creation_rejects_invalid_title_roots_and_missing_folder'
// case-contract: test_task_creation_rejects_invalid_title_roots_and_missing_folder | New Task opens with the repository picker closed and composer focused; no selected repository is valid and shows no red missing-folder warning when the required repository root is configured. A standalone conversation can be sent without repository roots, while the CLI rejects sends if the configured repository root is missing and the GUI asks for it in the Suggestions from prompt instead of sending. The UI and CLI accept standalone sends after the root is configured, and such a send runs its provider in the configured repository root rather than the home folder, with instructions saying so. The CLI accepts empty-root tasks and rejects blank titles, missing folders, unavailable roots, and invalid merge targets.
test('test_task_creation_rejects_invalid_title_roots_and_missing_folder', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  const codex = playhouse.codexFixture('success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  let { app, page } = await launch(playhouse, null)
  const el = (id: string) => page.getByTestId(id)
  await openNewTaskConversation(page)
  const standaloneTaskID = playhouse.taskID('Untitled task')
  playhouse.cli('task', 'rename', standaloneTaskID, '--title', 'Standalone conversation')
  await expect(el('empty-conversation')).toBeVisible({ timeout: 10_000 })
  await expect(el('empty-conversation-repository-title')).toHaveAttribute('aria-label', 'No repository selected')
  await expect(el('conversation-repository-search'), 'New Task should keep the repository picker closed by default.').toHaveCount(0)
  const composer = el('message-composer')
  await expect(composer, 'The chat composer should be visible.').toBeVisible({ timeout: 10_000 })
  await expect(el('repository-root-required-notice'), 'No root notice sits above the composer.').toHaveCount(0)
  await expect(el('no-working-folders-error'), 'A standalone conversation should not warn that a repository is missing.').toHaveCount(0)
  const standalonePrompt = 'A standalone question that needs no repository context.'
  await composer.click()
  await page.keyboard.type(standalonePrompt)
  await el('send-message-button').click()
  const promptTitle = el('suggestions-folder-prompt-title')
  await expect(promptTitle, 'Sending without a repository root should ask for it instead of sending.').toBeVisible({ timeout: 5_000 })
  await expect(promptTitle).toHaveText('Where do your repositories live?')
  await expect(el('empty-conversation'), 'The refused send leaves the conversation empty.').toBeVisible()
  await expect(composer, 'The refused message stays the draft.').toHaveText(standalonePrompt)
  expect(playhouse.cli('task', 'get', standaloneTaskID).status, 'The refused send starts no turn.').toBe('Backlog')
  await expect(el('suggestions-folder-prompt-choose-button')).toBeVisible()
  await attachScreenshot(page, REJECTS, 'a-send-without-a-folder-asks-for-the-suggestions-folder')
  await chooseInPanel(app, folderPanel, fixture.parent, () => el('suggestions-folder-prompt-choose-button').click())
  await expect.poll(() => playhouse.cli('settings', 'get').defaultParentFolder, { timeout: 10_000 }).toBe(playhouse.stored(fixture.parent))
  await expect(promptTitle, 'Choosing the folder should close the prompt.').toHaveCount(0, { timeout: 10_000 })
  await expect(el('conversation-repository-search'), 'Setting the root should leave the picker closed.').toHaveCount(0)
  await expect(el('send-message-button'), 'A configured root should permit standalone work without selecting a repository.').toBeEnabled()
  await el('send-message-button').click()
  await expect(el('conversation-scroll-view').getByText(standalonePrompt, { exact: true }).first(),
    'The UI should submit a standalone conversation after the root is configured.').toBeVisible({ timeout: 10_000 })
  const historyPath = `${codex}.history`
  await expect.poll(() => existsSync(historyPath), { timeout: 10_000, message: 'The standalone send should reach the provider.' }).toBe(true)
  let history: Row = {}
  await expect.poll(() => {
    try { history = JSON.parse(readFileSync(historyPath, 'utf8')) } catch { history = {} }
    return typeof history.cwd
  }, { timeout: 10_000, message: 'The standalone turn should record its working folder.' }).toBe('string')
  expect(realpathSync(history.cwd), 'A task with no repository should run in the configured repository root, not the home folder.').toBe(realpathSync(fixture.parent))
  const instructions = String(history.threadStartDeveloperInstructions ?? '')
  expect(instructions).toContain('with no repository or folder context, the cwd is the configured repository root')
  expect(instructions).toContain('read-only inspection of returned source paths')
  expect(instructions).toContain('Add a repository to this task only when you intend to create or commit changes in it')
  expect(instructions).toContain('Do not interrupt the user or ask them to confirm the selection merely because the task appears unrelated.')
  expect(existsSync(`${codex}.assessment.history`), 'A new conversation should not launch a separate repository assessment.').toBe(false)
  await attachScreenshot(page, REJECTS, 'a-standalone-send-runs-once-the-folder-is-set')

  const blank = playhouse.cliFailure('task', 'create', '--title', '   ', '--prompt', fixtureTaskPrompt, '--root', fixture.primary)
  expect(blank.status).toBe(2)
  expect(blank.code).toBe('invalid_argument')
  const emptyRootTask = playhouse.cli('task', 'create', '--title', 'No roots', '--prompt', fixtureTaskPrompt)
  expect(emptyRootTask.workspaceRoots).toEqual([])
  expect(emptyRootTask.repositoryWorktrees ?? []).toEqual([])
  const emptyRootTaskID = emptyRootTask.id as string
  playhouse.cli('settings', 'clear-parent')
  const unconfigured = playhouse.cliFailure('conversation', 'send', emptyRootTaskID, '--message', 'Standalone request')
  expect(unconfigured.status).toBe(1)
  expect(unconfigured.code).toBe('settings_required')
  playhouse.cli('settings', 'set-parent', fixture.parent)
  const missing = playhouse.cliFailure('task', 'create', '--title', 'Missing folder', '--prompt', fixtureTaskPrompt, '--root', `${fixture.root}/missing-folder`)
  expect(missing.status).toBe(2)
  expect(missing.code).toBe('invalid_argument')
  const badTarget = playhouse.cliFailure('task', 'create', '--title', 'Bad merge target', '--prompt', fixtureTaskPrompt, '--repo', fixture.primary,
    '--merge-target', `${fixture.primary}=not-a-local-branch`)
  expect(badTarget.status).toBe(2)
  expect(badTarget.code).toBe('invalid_argument')
  await el('back-to-board-button').click()
  await expect(el('board-title')).toBeVisible({ timeout: 10_000 })
  const tasks = playhouse.cli('board', 'list').tasks as Row[]
  expect(tasks, 'The board should contain the standalone UI conversation and the separate CLI task.').toHaveLength(2)
  expect(tasks.some(task => task.id === emptyRootTaskID)).toBe(true)

  // relaunchApp, which launches as the case did, with no folder set.
  playhouse.cli('settings', 'clear-parent')
  await app.close()
  ;({ app, page } = await launch(playhouse, null))
  await openTask(page, 'No roots')
  await expect(page.getByTestId('chat-composer'), 'The reopened task should show its chat composer.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('no-working-folders-error'), 'An empty-root standalone task should not show a red missing-folder warning.').toHaveCount(0)
  expect(playhouse.cli('task', 'delete', emptyRootTaskID).deleted).toBe(true)
  await attachScreenshot(page, REJECTS, 'standalone-task-has-no-missing-folder-warning')
})

const ORDERED = 'test_task_creation_persists_ordered_roots_across_fresh_connections'
// case-contract: test_task_creation_persists_ordered_roots_across_fresh_connections | A directly created conversation can add repositories in order, edit pending branch settings, and add a context folder; these settings persist across fresh connections without creating branches or worktrees before the first send. The conversation shows the additional context folder without repeating repository worktrees in a Working in summary. Saving an unsent prompt records task creation, prompt save, and subsequent reads with safe argument metadata, result state, and outcome while excluding prompt text.
test('test_task_creation_persists_ordered_roots_across_fresh_connections', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  let { app, page } = await launch(playhouse, fixture.parent)
  await openNewTaskConversation(page)
  const back = page.getByTestId('back-to-board-button')
  await expect(back).toHaveCSS('cursor', 'pointer')
  await expect(back.locator(':scope > *').first()).toHaveCSS('cursor', 'pointer')
  await expect(page.getByTestId('add-conversation-repository-button')).toHaveCSS('cursor', 'pointer')
  await expect(page.getByTestId('send-message-button')).toHaveCSS('cursor', 'default')
  await chooseRepositorySuggestion(page, 'secondary')
  await chooseRepositorySuggestion(page, 'primary')
  await setRepositoryField(page, playhouse, 'secondary', 'branch', 'ordered-roots')
  await setRepositoryField(page, playhouse, 'primary', 'branch', 'ordered-roots')
  await setRepositoryField(page, playhouse, 'secondary', 'branch-from', 'branch-source')
  await setRepositoryField(page, playhouse, 'primary', 'branch-from', 'branch-source')
  await setRepositoryField(page, playhouse, 'primary', 'merge-target', 'branch-source')
  const prompt = `PROMPT_TEXT_NOT_IN_DIAGNOSTICS_${randomUUID()}`
  await savePromptAndReturn(page, playhouse, 'Ordered roots', prompt)
  await openTask(page, 'Ordered roots')
  const taskID = playhouse.taskID('Ordered roots')
  const task = playhouse.cli('task', 'get', taskID)
  const records = task.repositoryWorktrees as Row[]
  const expectedRoots = task.workspaceRoots as string[]
  expect(records.map(record => record.repositoryPath)).toEqual([fixture.secondary, fixture.primary])
  expect(records.map(record => record.branch)).toEqual(['ordered-roots', 'ordered-roots'])
  expect(records.map(record => record.branchFrom)).toEqual(['branch-source', 'branch-source'])
  expect(records.map(record => record.mergeTarget)).toEqual(['main', 'branch-source'])
  expect(records.map(record => record.isPending)).toEqual([true, true])
  expect(records.map(record => record.worktreePath)).toEqual([fixture.secondary, fixture.primary])
  expect(expectedRoots).toEqual([fixture.secondary, fixture.primary])
  for (const repository of [fixture.secondary, fixture.primary]) expect(git(repository, 'branch', '--list', 'ordered-roots').trim()).toBe('')
  await expectOrderedRoots(page, playhouse, expectedRoots)
  expect(task.status).toBe('Backlog')
  const fresh = playhouse.cli('task', 'get', playhouse.taskID('Ordered roots'))
  expect(fresh.id).toBe(task.id)
  expect(fresh.title).toBe(task.title)
  expect(fresh.status).toBe(task.status)
  expect(fresh.workspaceRoots).toEqual(expectedRoots)
  const freshRecords = fresh.repositoryWorktrees as Row[]
  expect(freshRecords.map(record => record.repositoryPath)).toEqual(records.map(record => record.repositoryPath))
  expect(freshRecords.map(record => record.branch)).toEqual(records.map(record => record.branch))
  expect(freshRecords.map(record => record.worktreePath)).toEqual(records.map(record => record.worktreePath))

  const events = playhouse.diagnostics()
  expect(JSON.stringify(events).includes(prompt), 'Diagnostics must retain prompt metadata without storing the prompt text.').toBe(false)
  const created = events.find(event => event.event === 'task.create.succeeded' && event.taskID === task.id)
  expect(created, 'The task creation is recorded.').toBeTruthy()
  expect(created!.status).toBe('Backlog')
  expect(events.some(event => event.event === 'persistence.write.succeeded' && event.taskID === task.id)).toBe(true)
  expect(events.filter(event => event.event === 'workspace.repository.add.succeeded' && event.taskID === task.id)).toHaveLength(2)
  // An unsent prompt is saved as the composer's draft, not as a submitted prompt.
  const draftSave = events.find(event => event.event === 'task.draft.write.succeeded' && event.taskID === task.id)
  expect(draftSave, 'The draft save is recorded.').toBeTruthy()
  expect(draftSave!.status).toBe('Backlog')
  expect(events.some(event => event.event === 'task.draft.write.started' && event.taskID === task.id &&
    event.promptByteCount === String(Buffer.byteLength(prompt, 'utf8'))), "The draft write should record the prompt's size without its text.").toBe(true)
  expect(events.some(event => event.event === 'task.prompt.write.started' && event.taskID === task.id && event.submitted === 'true'),
    'Saving an unsent prompt must not submit it.').toBe(false)
  expect(events.some(event => event.event === 'persistence.read.succeeded' && event.operation === 'BoardTaskManager.requireTask' && event.taskID === task.id),
    'The log should record a successful task read with its ID.').toBe(true)
  expect(events.some(event => event.event === 'bridge.request.succeeded' && event.command === 'board.list'), 'The log should record the board read outcome.').toBe(true)

  await page.getByTestId('back-to-board-button').click()
  await app.close()
  ;({ app, page } = await launch(playhouse, null))
  await openTask(page, 'Ordered roots')
  await expectOrderedRoots(page, playhouse, expectedRoots)
  playhouse.cli('task', 'roots', 'set', taskID, '--root', fixture.secondary, '--root', fixture.primary, '--root', fixture.custom)
  const withContext = [...expectedRoots, playhouse.stored(fixture.custom)]
  expect(playhouse.cli('task', 'get', taskID).workspaceRoots).toEqual(withContext)
  await expectOrderedRoots(page, playhouse, withContext)
  await app.close()
  ;({ app, page } = await launch(playhouse, null))
  await openTask(page, 'Ordered roots')
  expect(playhouse.cli('task', 'get', taskID).contextFolders).toEqual([playhouse.stored(fixture.custom)])
  await expectOrderedRoots(page, playhouse, withContext)
  await expect(page.getByTestId('working-folders-summary')).toHaveText('Working in: custom-folder')
  await attachScreenshot(page, ORDERED, 'ordered-roots-persist-across-ui-and-xpc-reopen')
})

const REUSES = 'test_task_creation_reuses_existing_branch_worktree'
// case-contract: test_task_creation_reuses_existing_branch_worktree | A selected existing branch remains pending until task start, then reuses its exact existing worktree path.
test('test_task_creation_reuses_existing_branch_worktree', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const { page } = await launch(playhouse, fixture.parent)
  await openNewTaskConversation(page)
  await chooseRepositorySuggestion(page, 'primary')
  await setRepositoryField(page, playhouse, 'primary', 'branch', 'ui-existing-worktree')
  await savePromptAndReturn(page, playhouse, 'Reuse existing')
  const taskID = playhouse.taskID('Reuse existing')
  const pending = worktrees(playhouse, taskID)[0]
  expect(pending.isPending).toBe(true)
  expect(pending.worktreePath).toBe(fixture.primary)
  await openTask(page, 'Reuse existing')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  const started = worktrees(playhouse, taskID)[0]
  expect(started.isPending).toBe(false)
  expect(started.worktreePath).toBe(fixture.existingWorktree)
  expect(started.createdByPlayhouse).toBe(false)
  await openTask(page, 'Reuse existing')
  await expect(page.getByTestId('conversation-repository-badge-primary')).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, REUSES, 'task-start-reuses-the-existing-branch-worktree')
})

const MULTIPLE = 'test_task_creation_creates_worktrees_in_multiple_repositories'
// case-contract: test_task_creation_creates_worktrees_in_multiple_repositories | The conversation picker can add multiple repositories; they persist as pending auto records whose unset branch-from and merge target stay undecided, so adding them runs no Git (also when a repository's branch refs are packed), without creating branches or worktrees before the first send.
test('test_task_creation_creates_worktrees_in_multiple_repositories', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const fixture = repositoryFixture(playhouse)
  const token = randomUUID().slice(0, 8).toLowerCase()
  const title = `Multi repository UI ${token}`
  const generatedBranch = `multi-repository-ui-${token}`
  // After `git gc` a branch lives only in packed-refs; it is still read without Git.
  git(fixture.secondary, 'pack-refs', '--all')
  const { page } = await launch(playhouse, fixture.parent)
  await openNewTaskConversation(page)
  await chooseRepositorySuggestion(page, 'secondary')
  await chooseRepositorySuggestion(page, 'primary')
  const pendingRecords = newestBoardTask(playhouse).repositoryWorktrees as Row[]
  expect(pendingRecords.map(record => record.branch)).toEqual(['auto', 'auto'])
  await savePromptAndReturn(page, playhouse, title)
  const records = worktrees(playhouse, playhouse.taskID(title))
  expect(records).toHaveLength(2)
  expect(records.map(record => record.repositoryPath)).toEqual([fixture.secondary, fixture.primary])
  expect(records.map(record => record.branch)).toEqual(['auto', 'auto'])
  expect(records.map(record => record.isPending)).toEqual([true, true])
  expect(records.map(record => record.worktreePath)).toEqual([fixture.secondary, fixture.primary])
  expect(records.map(record => record.branchFrom)).toEqual(['', ''])
  expect(records.map(record => record.mergeTarget ?? null)).toEqual([null, null])
  for (const repository of [fixture.secondary, fixture.primary]) expect(git(repository, 'branch', '--list', generatedBranch).trim()).toBe('')
  await expectTaskIn(page, title, 'Backlog')
  await openTask(page, title)
  await expect(page.getByTestId('task-view-title')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-repository-badge-secondary')).toBeVisible()
  await expect(page.getByTestId('conversation-repository-badge-primary')).toBeVisible()
  await attachScreenshot(page, MULTIPLE, 'a-task-has-a-separate-worktree-for-each-selected-repository')
})

const ASSIGNED = 'test_task_creation_rejects_worktree_assigned_to_active_task'
// case-contract: test_task_creation_rejects_worktree_assigned_to_active_task | Adding a repository branch already assigned to another active task is rejected in the new conversation, and the existing task and repository reservation remain unchanged.
test('test_task_creation_rejects_worktree_assigned_to_active_task', async ({ playhouse }) => {
  const fixture = repositoryFixture(playhouse)
  const { page } = await launch(playhouse, fixture.parent)
  const branch = `active-shared-${randomUUID().slice(0, 8).toLowerCase()}`
  const owner = playhouse.cli('task', 'create', '--title', 'Active owner', '--prompt', fixtureTaskPrompt, '--repo', fixture.primary,
    '--branch', `${fixture.primary}=${branch}`)
  const ownerID = owner.id as string
  await openNewTaskConversation(page)
  await chooseRepositorySuggestion(page, 'primary')
  const newTask = (playhouse.cli('board', 'list').tasks as Row[]).find(task => task.id !== ownerID)
  expect(newTask, 'The new conversation is on the board beside the owner.').toBeTruthy()
  const newTaskID = newTask!.id as string
  const badge = page.getByTestId('conversation-repository-badge-primary')
  await expect(badge).toBeVisible({ timeout: 5_000 })
  await badge.click()
  await page.getByTestId('conversation-repository-branch-edit').click()
  const branchField = page.getByTestId('conversation-repository-branch')
  await branchField.locator('input').fill(branch)
  await page.getByTestId('conversation-repository-branch-save').click()
  const error = page.getByTestId('codex-chat-error')
  await expect(error).toBeVisible({ timeout: 10_000 })
  await expect(error).toContainText('is already used by task "Active owner"')
  await expect(error).toContainText(`\`${branch}\``)
  await expect(branchField, 'The user should be able to choose another branch after the conflict.').toBeVisible()
  expect(repositoryRecord(playhouse, ownerID, fixture.primary)?.branch).toBe(branch)
  expect(repositoryRecord(playhouse, newTaskID, fixture.primary)?.branch).toBe('auto')
  await expect(branchField).toBeInViewport({ ratio: 1 })
  await expect(error).toBeInViewport({ ratio: 1 })
  expect(await page.evaluate(() => scrollX)).toBe(0)
  await attachScreenshot(page, ASSIGNED, 'an-assigned-worktree-conflict-preserves-the-new-conversation-repository-settings')
})

const SERIALIZES = 'test_task_creation_serializes_repository_branch_reservations'
// case-contract: test_task_creation_serializes_repository_branch_reservations | Two concurrent CLI/XPC creates targeting the same explicit branch in one repository serialize through a shared cross-process lock, leaving exactly one persisted active task and rejecting the other.
test('test_task_creation_serializes_repository_branch_reservations', async ({ playhouse }) => {
  const fixture = repositoryFixture(playhouse)
  const { page } = await launch(playhouse, fixture.parent)
  const branch = `concurrent-reservation-${randomUUID().slice(0, 8).toLowerCase()}`
  const barrier = await holdRepositoryAllocationLock(playhouse, fixture.primary)
  const processes = ['Reservation contender one', 'Reservation contender two'].map(title => playhouse.startCLI({},
    'task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--repo', fixture.primary, '--branch', `${fixture.primary}=${branch}`))
  try {
    await page.waitForTimeout(1_000)
    expect(processes.every(running => running.running), 'Both creates should wait on the held repository allocation lock.').toBe(true)
  } finally {
    await barrier.release()
  }
  const results = await Promise.all(processes.map(running => running.finish()))
  expect(results.map(result => result.status).sort()).toEqual([0, 2])
  const successful = results.filter(result => result.response.ok === true)
  const rejected = results.find(result => result.response.ok === false)
  expect(successful).toHaveLength(1)
  expect(rejected, 'The other create is rejected.').toBeTruthy()
  expect(rejected!.response.error?.code).toBe('invalid_argument')
  expect(String(rejected!.response.error?.message ?? '')).toContain('is already used by task')

  const tasks = playhouse.cli('board', 'list').tasks as Row[]
  expect(tasks).toHaveLength(1)
  const taskID = tasks[0].id as string
  const record = worktrees(playhouse, taskID)[0]
  expect(record.branch).toBe(branch)
  expect(record.isPending).toBe(true)
  const taskCard = page.getByTestId(`task-card-${taskID.toUpperCase()}`)
  await expect(taskCard, 'Exactly one reservation should appear on the visible board.').toBeVisible({ timeout: 10_000 })
  await taskCard.click({ position: { x: 16, y: 12 } })
  await expect(page.getByTestId('task-view-title')).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, SERIALIZES, 'the-one-reservation-that-won-opens-from-the-board')
})

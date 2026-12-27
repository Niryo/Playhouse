import { mkdirSync, writeFileSync } from 'node:fs'
import { attachScreenshot, card, dragToDone, expectTaskIn } from './support/board'
import { expect, test } from './support/playhouse'
import { completeTaskWithFixtureAnswers } from './support/turns'

const CASE = 'test_task_creation_supports_non_git_folder_only_context'

// case-contract: test_task_creation_supports_non_git_folder_only_context | A folder-only task persists its context without Git worktrees and reaches Done after a successful turn without attempting a merge.
test('test_task_creation_supports_non_git_folder_only_context', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // A plain folder, not a Git repository (the native fixture's custom folder).
  const custom = `${playhouse.root}/fixtures/custom-folder`
  mkdirSync(custom, { recursive: true })
  writeFileSync(`${custom}/notes.txt`, 'Folder-only context.\n')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  // openNewTaskConversation: New Task opens an empty conversation whose composer takes typing.
  await page.getByTestId('new-task-button').click()
  await expect(page.getByTestId('empty-conversation'), 'New Task should create and open an empty conversation.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('conversation-repository-search'), 'A new conversation should keep its repository picker closed.').toHaveCount(0)
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'A new conversation should focus the chat composer.').toBeFocused()
  await page.keyboard.type('x')
  await expect(composer, 'The chat composer should receive keyboard input immediately.').toHaveText('x')
  await page.keyboard.press('Backspace')
  // saveNewTaskPromptAndReturnToBoard: Back keeps the typed prompt as the task's draft.
  await composer.click()
  await page.keyboard.type('Folder-only UI')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title'), 'Returning to the board should preserve the automatically saved prompt.').toBeVisible({ timeout: 10_000 })
  const listed = playhouse.cli('board', 'list').tasks
  expect(listed, 'The created task should remain in Backlog after saving its prompt.').toHaveLength(1)
  const taskID = listed[0].id as string
  playhouse.cli('task', 'rename', taskID, '--title', 'Folder-only UI')
  await expect(card(page, 'Folder-only UI'), 'The created task should be visible with its deterministic test title.').toBeVisible({ timeout: 10_000 })

  const roots = playhouse.cli('task', 'roots', 'set', taskID, '--root', custom)
  expect(roots.repositoryWorktrees ?? []).toHaveLength(0)
  expect(roots.contextFolders).toEqual([playhouse.stored(custom)])
  expect(roots.workspaceRoots).toEqual([playhouse.stored(custom)])
  await expectTaskIn(page, 'Folder-only UI', 'Backlog')
  // openTask, then assertOrderedRoots([custom]): the task has no repository worktrees, so the
  // working-folders summary names the plain folder, once.
  await card(page, 'Folder-only UI').click()
  await expect(page.getByTestId('task-view-title')).toHaveText('Folder-only UI', { timeout: 10_000 })
  const summary = page.getByTestId('working-folders-summary')
  await expect(summary, 'Working folder summary is missing.').toBeVisible({ timeout: 10_000 })
  const summaryText = [await summary.getAttribute('aria-label'), await summary.getAttribute('data-accessibility-value')]
    .filter((part): part is string => !!part).join(' ')
  const folder = playhouse.stored(custom)
  expect(summaryText.split(folder).length - 1, `Folder selection should contain each root once. Expected path: ${folder}. Accessibility text: ${summaryText}`).toBe(1)
  await attachScreenshot(page, CASE, 'folder-only-task-names-its-working-folder')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await expectTaskIn(page, 'Folder-only UI', 'Review')
  await attachScreenshot(page, CASE, 'folder-only-task-in-review')
  await dragToDone(page, card(page, 'Folder-only UI'))
  await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 15_000, message: 'Dropping the task on the Done target should persist its Done status.' }).toBe('Done')
  // assertTaskArchived
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${taskID}`), 'Folder-only UI should appear in the completed task archive.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, CASE, 'folder-only-task-archived')
  await page.getByTestId('close-done-archive-button').click()
  const done = playhouse.cli('task', 'get', taskID)
  expect(done.status).toBe('Done')
  expect(done.repositoryWorktrees ?? []).toHaveLength(0)
})

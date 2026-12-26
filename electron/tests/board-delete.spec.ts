import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { alertNamed, attachScreenshot, card } from './support/board'
import { git } from './support/git'
import { conversationTurnLock, holdLock, taskOperationLock } from './support/locks'
import { expect, test } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { completeTaskWithFixtureAnswers, setPlanMode } from './support/turns'

const CASE = 'test_task_delete_removes_task_and_later_lookup_is_not_found'

/** deleteTaskFromContextMenu */
async function deleteFromMenu(page: Page, title: string) {
  const target = card(page, title)
  await expect(target).toBeVisible()
  // Near the title, as a reader right-clicks a card: its center can hold the pull request mode pill.
  await target.click({ button: 'right', position: { x: 16, y: 12 } })
  const action = page.getByTestId('delete-task-menu-item')
  await expect(action, 'The task context menu should offer Delete.').toBeVisible()
  await action.click()
}

// case-contract: test_task_delete_removes_task_and_later_lookup_is_not_found | The task context menu offers deletion. Pending repository tasks delete without confirmation and preserve the source repository; confirmed deletion removes the card from the board at once and waits briefly for a conversation-turn reservation another process holds; when that reservation stays held past the stop timeout the delete fails with a clear error and the task and its card come back, and with no turn to stop a task lock another process keeps holding fails the delete the same way after the lock timeout, recording the lock it waited for; clean started worktrees can be deleted; dirty started worktrees require confirmation, and canceling preserves the task and worktree. CLI delete-check derives and reports the confirmation requirement from saved task and worktree state without resuming the Codex thread; confirmed deletion removes the managed worktree. Deleting a task also removes its per-task preferences and any left by already-deleted tasks, while another task's preferences remain.
test('test_task_delete_removes_task_and_later_lookup_is_not_found', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary')
  const secondary = playhouse.repository('secondary')
  // A plain folder, not a Git repository (the native fixture's custom folder).
  const custom = join(playhouse.root, 'fixtures', 'custom-folder')
  mkdirSync(custom, { recursive: true })
  writeFileSync(join(custom, 'playhouse-custom.txt'), 'Custom folder baseline.\n')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const deleteSucceeded = (taskID: string) => playhouse.diagnostics().find(event => event.event === 'task.delete.succeeded' && event.taskID === taskID)

  const pendingTitle = 'Pending delete'
  const pendingID = playhouse.cli('task', 'create', '--title', pendingTitle, '--prompt', 'Pending delete description.', '--repo', secondary).id as string
  const pendingRecord = playhouse.cli('task', 'get', pendingID).repositoryWorktrees[0]
  expect(pendingRecord.isPending).toBe(true)
  expect(pendingRecord.worktreePath).toBe(playhouse.stored(secondary))
  expect(playhouse.cli('task', 'delete-check', pendingID).requiresConfirmation, 'A task with a saved prompt holds user content, so deleting it must confirm.').toBe(true)
  playhouse.cli('task', 'prompt', pendingID, '--text', '')
  expect(playhouse.cli('task', 'delete-check', pendingID).requiresConfirmation).toBe(false)
  const keptTitle = 'Kept preferences'
  const keptID = playhouse.createTaskFixture(keptTitle, { roots: [custom] })
  // Per-task preferences: Plan mode chosen in each task's composer, and a key left by a task
  // deleted before per-task preference cleanup existed.
  const orphanedPreference = `playhouse.goal-generation.${randomUUID()}`
  const preferenceKeys = () => page.evaluate(() => Object.keys(localStorage))
  await page.evaluate(key => localStorage.setItem(key, 'plan'), orphanedPreference)
  const pendingPreference = `playhouse.conversationMode.${pendingID}`, keptPreference = `playhouse.conversationMode.${keptID}`
  for (const title of [pendingTitle, keptTitle]) {
    await openTask(page, title)
    await setPlanMode(page, true)
    await returnToBoard(page)
  }
  await expect.poll(async () => {
    const keys = await preferenceKeys()
    return [pendingPreference, keptPreference, orphanedPreference].every(key => keys.includes(key))
  }, { timeout: 10_000, message: "Choosing a conversation mode should save it in the window's preferences." }).toBe(true)

  // A confirmed delete removes the card at once and waits briefly for a turn reservation.
  await deleteFromMenu(page, pendingTitle)
  const confirm = page.getByTestId('confirm-delete-task-button')
  await expect(confirm).toBeVisible()
  await expect(alertNamed(page, 'Delete this task?')).toContainText('The task conversation and saved working folders will also be deleted.')
  await attachScreenshot(page, CASE, 'delete-confirmation')
  const reservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, pendingID))
  try {
    await confirm.click()
    await expect(card(page, pendingTitle), 'The card should leave the board as soon as the delete is confirmed.').toHaveCount(0, { timeout: 2_000 })
    await page.waitForTimeout(250)
    expect(playhouse.cli('task', 'get', pendingID).id).toBe(pendingID)
    await attachScreenshot(page, CASE, 'deleted-card-leaves-board-while-delete-waits')
  } finally {
    await reservation.release()
  }
  await expect.poll(() => deleteSucceeded(pendingID) != null, { timeout: 5_000, message: 'Deleting a task through the visible menu should leave a persistent diagnostic event.' }).toBe(true)
  const pendingEvent = deleteSucceeded(pendingID)!
  expect(pendingEvent.taskStatus).toBe('Backlog')
  expect(pendingEvent.processID).toBeTruthy()
  expect(pendingEvent.storePath).toBeTruthy()
  const missing = playhouse.cliFailure('task', 'get', pendingID)
  expect(missing.status).toBe(3)
  expect(missing.code).toBe('not_found')
  expect(existsSync(secondary), 'Deleting a pending task must preserve its source repository.').toBe(true)
  await expect.poll(async () => {
    const keys = await preferenceKeys()
    return !keys.includes(pendingPreference) && !keys.includes(orphanedPreference)
  }, { timeout: 10_000, message: 'Deleting a task must remove its preferences and those left by already-deleted tasks.' }).toBe(true)
  expect(await preferenceKeys(), "Another task's preferences must survive a delete.").toContain(keptPreference)

  // A reservation another process keeps holding fails the delete after the stop timeout with a
  // visible error, and the card comes back.
  const heldReservation = await holdLock(conversationTurnLock(playhouse.dataDirectory, keptID))
  try {
    await deleteFromMenu(page, keptTitle)
    await page.getByTestId('confirm-delete-task-button').click()
    await expect(card(page, keptTitle), 'The card should leave the board while its delete runs.').toHaveCount(0, { timeout: 2_000 })
    const deleteError = page.getByTestId('dismiss-delete-error-button')
    await expect(deleteError, 'A delete that can\'t stop the turn should fail visibly instead of hanging.').toBeVisible({ timeout: 25_000 })
    await expect(alertNamed(page, "Couldn't delete task")).toContainText("wasn't deleted")
    await attachScreenshot(page, CASE, 'delete-that-could-not-stop-the-turn-reports-error')
    await deleteError.click()
    await expect(card(page, keptTitle), 'The card comes back when its delete fails.').toBeVisible({ timeout: 5_000 })
    await attachScreenshot(page, CASE, 'card-back-after-delete-failed')
    expect(playhouse.cli('task', 'get', keptID).id).toBe(keptID)
  } finally {
    await heldReservation.release()
  }
  // With no turn to stop, a task lock another process keeps holding fails the delete after the
  // lock timeout, again with a visible error and the card back.
  const heldOperation = await holdLock(taskOperationLock(playhouse.dataDirectory, keptID))
  try {
    await deleteFromMenu(page, keptTitle)
    await page.getByTestId('confirm-delete-task-button').click()
    await expect(card(page, keptTitle), 'The card should leave the board while its delete runs.').toHaveCount(0, { timeout: 2_000 })
    const lockError = page.getByTestId('dismiss-delete-error-button')
    await expect(lockError, 'A delete that times out on a task lock should fail visibly instead of hanging.').toBeVisible({ timeout: 25_000 })
    await expect(alertNamed(page, "Couldn't delete task")).toContainText('didn\'t finish within')
    await lockError.click()
    await expect(card(page, keptTitle), 'The card comes back when its delete times out.').toBeVisible({ timeout: 5_000 })
    expect(playhouse.diagnostics().some(event => event.event === 'task.delete.failed' && event.taskID === keptID &&
      event.phase === 'lock-wait' && event.lock === 'task-operation'), 'A delete that timed out on a lock is recorded with the lock it waited for.').toBe(true)
  } finally {
    await heldOperation.release()
  }
  expect(playhouse.cli('task', 'delete', keptID).deleted).toBe(true)
  await expect(card(page, keptTitle)).toHaveCount(0)

  // A clean started worktree is deleted with its task, without resuming its thread.
  const cleanTitle = `Clean delete ${Math.random().toString(16).slice(2, 10)}`
  const cleanID = playhouse.cli('task', 'create', '--title', cleanTitle, '--prompt', 'Fixture task description.', '--repo', primary).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, cleanID)
  const cleanTask = playhouse.cli('task', 'get', cleanID)
  const cleanRecord = cleanTask.repositoryWorktrees[0]
  const cleanPath = cleanRecord.worktreePath as string
  expect(cleanRecord.isPending).toBe(false)
  expect(existsSync(cleanPath)).toBe(true)
  expect(git(cleanPath, 'status', '--porcelain').trim()).toBe('')
  const cleanThreadID = cleanTask.codexThreadID as string
  const resumes = () => playhouse.diagnostics().filter(event => event.event === 'codex.thread.resume_started' && event.threadID === cleanThreadID).length
  const resumesBefore = resumes()
  expect(playhouse.cli('task', 'delete-check', cleanID).requiresConfirmation).toBe(true)
  expect(resumes(), 'Delete-check must not resume a conversation thread already owned by the app.').toBe(resumesBefore)
  await deleteFromMenu(page, cleanTitle)
  await page.getByTestId('confirm-delete-task-button').click()
  await expect.poll(() => deleteSucceeded(cleanID) != null, { timeout: 20_000, message: 'The app should finish the confirmed delete and record success before the worktree check.' }).toBe(true)
  expect(playhouse.cliFailure('task', 'get', cleanID).code).toBe('not_found')
  await expect.poll(() => existsSync(cleanPath), { timeout: 10_000, message: 'Deleting a clean started task must remove its managed worktree before the task record disappears.' }).toBe(false)

  // A dirty started worktree asks first; canceling keeps the task and worktree.
  const dirtyTitle = `Dirty delete ${Math.random().toString(16).slice(2, 10)}`
  const dirtyID = playhouse.cli('task', 'create', '--title', dirtyTitle, '--prompt', 'Fixture task description.', '--repo', primary).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, dirtyID, 'Prepare a task for deletion.')
  expect(playhouse.cli('task', 'get', dirtyID).status).toBe('Review')
  const dirtyPath = playhouse.cli('task', 'get', dirtyID).repositoryWorktrees[0].worktreePath as string
  expect(existsSync(dirtyPath)).toBe(true)
  writeFileSync(join(dirtyPath, 'trash-test.txt'), 'unsaved work\n')
  expect(playhouse.cli('task', 'delete-check', dirtyID).requiresConfirmation).toBe(true)
  await deleteFromMenu(page, dirtyTitle)
  const cancel = page.getByTestId('cancel-delete-task-button')
  await expect(cancel, 'Dirty work must require confirmation.').toBeVisible()
  await cancel.click()
  await expect(card(page, dirtyTitle), 'Canceling deletion must preserve the task.').toBeVisible()
  expect(existsSync(dirtyPath), 'Canceling deletion must preserve the worktree.').toBe(true)
  await deleteFromMenu(page, dirtyTitle)
  await page.getByTestId('confirm-delete-task-button').click()
  await expect.poll(() => deleteSucceeded(dirtyID) != null, { timeout: 20_000, message: 'The app should finish the confirmed delete and record success before the worktree check.' }).toBe(true)
  expect(existsSync(dirtyPath), 'Confirmed deletion must remove the dirty managed worktree.').toBe(false)
  expect(playhouse.cliFailure('task', 'get', dirtyID).code).toBe('not_found')
  expect(playhouse.cli('board', 'list').tasks).toHaveLength(0)
  await expect(page.locator('[data-testid^="task-card-"]')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'deleted-task-removed-from-board')
})

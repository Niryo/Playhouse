import { rmSync, symlinkSync } from 'node:fs'
import { join } from 'node:path'
import { alertNamed, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'

const CASE = 'test_new_task_failure_diagnostics'

// case-contract: test_new_task_failure_diagnostics | A real directory at the task-store write-lock path makes CLI task creation fail with operation_failed and leaves no task persisted; the paired New Task button shows the save error and writes correlated start and failure diagnostics with the same attempt ID, error domain, and code.
test('test_new_task_failure_diagnostics', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('new-task-button')).toBeEnabled({ timeout: 15_000 })
  await expect(page.getByRole('status')).toHaveText('', { timeout: 15_000 })
  // The write lock's path names a link to a folder that doesn't exist, so opening it fails.
  const writeLock = join(playhouse.dataDirectory, 'store-write.lock')
  symlinkSync(join(playhouse.dataDirectory, 'missing-lock-parent/store-write.lock'), writeLock)

  await page.getByTestId('new-task-button').click()
  const saveAlert = alertNamed(page, "Couldn't save changes")
  await expect(saveAlert, 'A real store-lock open failure should be shown to the user.').toBeVisible({ timeout: 10_000 })
  await expect(saveAlert.locator('.ph-alert-title'), 'The store-lock failure sheet should identify the failed save.').toHaveText("Couldn't save changes")
  await expect(saveAlert.locator('.ph-alert-message'), 'The store-lock failure sheet should explain the real lock-open error.').toHaveText(/^Couldn't open the/)
  await attachScreenshot(page, CASE, 'new-task-save-error')
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'ui.new_task.failed'), {
    timeout: 2_000, message: 'The New Task failure should reach the diagnostics file promptly.'
  }).toBe(true)
  const events = playhouse.diagnostics()
  const failure = events.filter(event => event.event === 'ui.new_task.failed').pop()!
  const start = events.filter(event => event.event === 'ui.new_task.started').pop()!
  expect(start, 'The New Task attempt records its start.').toBeTruthy()
  const attemptID = start.attemptID as string
  expect(attemptID).toBeTruthy()
  expect(failure.attemptID).toBe(attemptID)
  expect(failure.errorDomain).toBeTruthy()
  expect(failure.errorCode).toBeTruthy()
  expect(typeof failure.durationMilliseconds).toBe('string')

  await saveAlert.getByRole('button', { name: 'OK' }).click()
  await expect(saveAlert).toHaveCount(0)
  rmSync(writeLock)
  expect(playhouse.cli('board', 'list').tasks, 'A failed create must not leave a persisted task.').toEqual([])
  await expect(page.getByTestId('back-to-board-button'), 'A failed New Task stays on the board.').toHaveCount(0)
  // Beyond the native case: once the store can be written again, New Task opens the new task.
  await page.getByTestId('new-task-button').click()
  await expect(page.getByTestId('empty-conversation')).toBeVisible({ timeout: 10_000 })
  expect(playhouse.tasks().map(task => task.title)).toEqual(['Untitled task'])
})

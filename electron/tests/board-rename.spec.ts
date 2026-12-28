import { readdirSync, readlinkSync } from 'node:fs'
import { daemonPID } from './support/transcript-resume'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { holdLock, taskOperationLock } from './support/locks'
import { expect, test } from './support/playhouse'

const CASE = 'test_task_rename_persists_and_rejects_blank_title'
const cmd = process.platform === 'linux' ? 'Control' : 'Meta'

// case-contract: test_task_rename_persists_and_rejects_blank_title | A rename waits for the real per-task operation lock, then persists across fresh CLI/XPC reads; rejecting a blank rename preserves the last valid title.
test('test_task_rename_persists_and_rejects_blank_title', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const taskID = playhouse.createTaskFixture('Before rename', { roots: [playhouse.repository('primary')] })
  const pid = daemonPID(playhouse)
  expect(pid).toBeTruthy()
  const lockPath = taskOperationLock(playhouse.dataDirectory, taskID)
  const operationLock = await holdLock(lockPath)
  try {
    const before = card(page, 'Before rename')
    await expect(before).toBeVisible({ timeout: 15_000 })
    await before.click({ button: 'right' })
    const renameAction = page.getByTestId('rename-task-menu-item')
    await expect(renameAction, 'The task context menu has no rename action.').toBeVisible()
    await expect(renameAction).toContainText('Rename')
    await renameAction.click()

    const titleField = page.getByTestId('rename-task-title-field').locator('input')
    await expect(titleField).toBeVisible()
    await expect(titleField, 'The Rename sheet starts from the current title.').toHaveValue('Before rename')
    await expect(titleField, 'The Rename sheet focuses its title.').toBeFocused()
    // Beyond the native case: a blank title can't be saved from the sheet.
    await titleField.fill('   ')
    await expect(page.getByTestId('save-task-rename-button'), 'Save is off while the title is blank.').toBeDisabled()
    await attachElementScreenshot(page.getByTestId('rename-task-sheet'), CASE, 'rename-sheet-refuses-blank-title')
    await titleField.click()
    await page.keyboard.press(`${cmd}+KeyA`)
    await page.keyboard.type('After rename')
    await expect(titleField).toHaveValue('After rename')
    await attachScreenshot(page, CASE, 'rename-sheet')
    await page.getByTestId('save-task-rename-button').click()
    await expect(page.getByTestId('rename-task-sheet')).toHaveCount(0)
    if (process.platform === 'linux') {
      const descriptors = `/proc/${pid}/fd`
      await expect.poll(() => readdirSync(descriptors).some(fd => {
        try { return readlinkSync(`${descriptors}/${fd}`) === lockPath }
        catch { return false } // The daemon can close a descriptor during enumeration.
      }), { message: 'The rename reaches the held operation lock.' }).toBe(true)
    } else {
      await page.waitForTimeout(1_500)
    }
    await expect(before, 'The persisted title should remain unchanged while the task-operation lock is held.').toBeVisible()
    expect(playhouse.cli('task', 'get', taskID).title).toBe('Before rename')
  } finally {
    await operationLock.release()
  }
  await expect(card(page, 'After rename')).toBeVisible({ timeout: 10_000 })

  expect(playhouse.cli('task', 'get', taskID).title).toBe('After rename')
  const denied = playhouse.cliFailure('task', 'rename', taskID, '--title', ' ')
  expect(denied.status).toBe(2)
  expect(denied.code).toBe('invalid_argument')
  expect(playhouse.cli('task', 'get', taskID).title).toBe('After rename')
  // A fresh window reads the persisted title too.
  await app.close()
  const relaunched = await playhouse.launch()
  const fresh = await relaunched.firstWindow()
  await expect(card(fresh, 'After rename'), 'The renamed title persists after a restart.').toBeVisible({ timeout: 15_000 })
  await attachScreenshot(fresh, CASE, 'renamed-task-unchanged-after-rejected-blank-rename')
})

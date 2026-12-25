import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { alertNamed, attachElementScreenshot, attachScreenshot, dragCard, dragToDone, expectDoneDrawerResting, expectTaskIn } from './support/board'
import { git } from './support/git'
import { expect, test } from './support/playhouse'

const CASE = 'test_task_done_preserves_dirty_worktree'

// case-contract: test_task_done_preserves_dirty_worktree | Moving a reviewed task to Done removes its managed worktree and keeps its branch and target commit without committing or merging. When the worktree holds uncommitted changes the move is refused until the user confirms discarding them: declining keeps the task in Review with its files intact, and confirming removes them. A reviewed task stays in Review until it is moved; in the UI the Done drawer rests as a thin sliver beside, not over, the board columns (once a board wider than its window is scrolled to its trailing end) and just left of the board scroller, which keeps the window edge, opens only while a reviewed card is dragged, and returns to rest both after a card is dropped on Done and when a card is dropped back in place without moving the task.
test('test_task_done_preserves_dirty_worktree', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('status-transition-ui')
  const primary = playhouse.repository('primary')

  // A reviewed repository task. (The native case answers the fixture's questions in the
  // conversation, which Electron 08 and 09 port; the CLI sends the same answers, then moves the
  // waiting task to Review as the completed outcome would.)
  const taskID = playhouse.cli('task', 'create', '--title', 'Dirty done UI', '--prompt', 'Fixture task description.', '--repo', primary).id as string
  playhouse.cli('conversation', 'send', taskID, '--message', 'Complete this task.', '--mode', 'plan',
    '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  expect(playhouse.cli('task', 'move', taskID, 'Review').status).toBe('Review')
  const record = playhouse.cli('task', 'get', taskID).repositoryWorktrees[0]
  const path = record.worktreePath as string
  const branch = record.branch as string
  writeFileSync(join(path, 'playhouse-primary.txt'), 'Edited after review\n')
  writeFileSync(join(path, 'unsaved.txt'), 'New unsaved work\n')
  const targetBefore = git(primary, 'rev-parse', 'main')
  const branchHead = git(path, 'rev-parse', 'HEAD')

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expectTaskIn(page, 'Dirty done UI', 'Review')
  const card = page.getByTestId(`task-card-${taskID}`)
  await expectDoneDrawerResting(page, 'before any drag')
  await attachScreenshot(page, CASE, 'done-drawer-peeks-at-the-board-edge-while-resting')
  await attachElementScreenshot(page.getByTestId('task-done-drop-target'), CASE, 'done-drawer-resting-affordance')

  // Dropping a card back in its own column hits no drop target; the drawer must still close.
  await dragCard(page, card, () => page.getByTestId('column-review'))
  await expectDoneDrawerResting(page, 'after a card is dropped back in place')
  expect(playhouse.cli('task', 'get', taskID).status, 'Dropping a card in place must not move the task.').toBe('Review')
  await attachScreenshot(page, CASE, 'done-drawer-closes-again-after-a-drop-in-place')

  const confirmation = alertNamed(page, 'Discard uncommitted changes?')
  const discard = page.getByTestId('discard-changes-confirm-button')
  await dragToDone(page, card)
  await expect(confirmation, 'A worktree with uncommitted changes must ask before Done discards them.').toBeVisible({ timeout: 10_000 })
  await expect(discard).toHaveText('Discard Changes and Mark Done')
  await attachScreenshot(page, CASE, 'done-asks-before-discarding-uncommitted-changes')

  // Declining leaves the task and its files exactly as they were.
  await confirmation.getByRole('button', { name: 'Cancel' }).click()
  await expect(confirmation, 'Cancel should dismiss the confirmation.').toHaveCount(0)
  await expectDoneDrawerResting(page, 'after declining to discard changes')
  expect(playhouse.cli('task', 'get', taskID).status, 'Declining must leave the task in Review.').toBe('Review')
  expect(existsSync(path), 'Declining must keep the task worktree.').toBe(true)
  expect(readFileSync(join(path, 'unsaved.txt'), 'utf8')).toBe('New unsaved work\n')
  await expectTaskIn(page, 'Dirty done UI', 'Review')

  await dragToDone(page, card)
  await expect(confirmation).toBeVisible({ timeout: 10_000 })
  await discard.click()
  await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 15_000, message: 'Confirming should persist the Done status.' }).toBe('Done')
  await expectDoneDrawerResting(page, 'after a card is dropped on Done')
  await expect(card, 'The Done task leaves the board.').toHaveCount(0, { timeout: 10_000 })
  await attachScreenshot(page, CASE, 'done-drawer-closes-after-a-drop-on-done')
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${taskID}`), 'The confirmed task is archived.').toBeVisible()
  await expect.poll(() => existsSync(path), { timeout: 10_000, message: 'Confirmed Done must remove the task worktree with its uncommitted changes.' }).toBe(false)
  expect(git(primary, 'rev-parse', 'main')).toBe(targetBefore)
  expect(git(primary, 'rev-parse', branch), 'The branch keeps its commits without merging.').toBe(branchHead)
  git(primary, 'show-ref', '--verify', '--quiet', `refs/heads/${branch}`)
  await expect(alertNamed(page, "Couldn't move task to Done")).toHaveCount(0)
  await attachScreenshot(page, CASE, 'done-removes-the-worktree-and-keeps-the-branch')
})

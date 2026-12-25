import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { alertNamed, attachScreenshot, dragCard, dragToDone, expectDoneDrawerResting, expectTaskIn, statusSounds as sounds } from './support/board'
import { git } from './support/git'
import { expect, test, type Playhouse } from './support/playhouse'

const CASE = 'test_waiting_response_task_moves_to_review_manually'

/** Waits for the question a Plan mode turn asks, as the native question form appears. */
async function pendingQuestion(playhouse: Playhouse, taskID: string): Promise<{ id: string }> {
  let pending: { id: string } | undefined
  await expect.poll(() => {
    pending = playhouse.cli('conversation', 'history', taskID).pendingUserInputRequest ?? undefined
    return pending != null
  }, { timeout: 30_000, message: 'The Plan mode question holds the turn open.' }).toBe(true)
  return pending!
}

// case-contract: test_waiting_response_task_moves_to_review_manually | A task in Waiting Response moves to Review through the CLI and on the board, both from its card's Move to Review context-menu item, which Waiting Response and Blocked cards offer, and by dragging the card onto the Review column. The move runs the same review gate as a completed outcome: local changes on a PR-linked worktree are committed before the task reaches Review. It clears the waiting status, persists across a fresh CLI/XPC read, keeps the linked pull request, returns a task already in Review unchanged, and the moved task can still complete to Done. A Backlog task is rejected and keeps its status; a task whose turn is still running while it shows Waiting Response is rejected and keeps both its status and its uncommitted changes; and when the pull request sync fails, the move reports the error, shown on the board as an alert, and leaves the task in Waiting Response; once GitHub reports the pull request merged, a retry commits local work, skips syncing the merged branch even though its remote is unreachable, and moves the task to Review. Each transition into Waiting Response plays Ping and each transition into Review plays Glass; rejected and repeated moves play no sound.
test('test_waiting_response_task_moves_to_review_manually', async ({ playhouse }) => {
  test.setTimeout(240_000)
  // As the native case launches the app with them: the question fixture for every turn and gh.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('status-transition-ui')
  const gh = playhouse.ghFixture([321])
  const primary = playhouse.repository('primary')
  const alternate = playhouse.repository('alternate')
  const secondary = playhouse.repository('secondary')

  // A PR-linked repository task that has already been worked on.
  const menuTaskID = playhouse.cli('task', 'create', '--title', 'Manual review menu', '--prompt', 'Fixture task description.', '--repo', primary,
    '--merge-target', `${primary}=main`).id
  playhouse.cli('conversation', 'send', menuTaskID, '--message', 'Please ask your questions.', '--mode', 'plan',
    '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  expect(playhouse.cli('task', 'get', menuTaskID).status).toBe('Waiting Response')
  playhouse.seedTaskPullRequest(menuTaskID, 321, 'https://github.com/playhouse-test/fixture/pull/321')
  const worktree = playhouse.cli('task', 'get', menuTaskID).repositoryWorktrees[0].worktreePath as string
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  const backlogTaskID = playhouse.createTaskFixture('Manual review backlog', { roots: [alternate] })
  expect(playhouse.cliFailure('task', 'move', backlogTaskID, 'Review').code).toBe('invalid_argument')
  expect(playhouse.cli('task', 'get', backlogTaskID).status).toBe('Backlog')
  await page.getByTestId(`task-card-${backlogTaskID}`).click({ button: 'right', timeout: 15_000 })
  await expect(page.getByTestId('rename-task-menu-item')).toBeVisible()
  await expect(page.getByTestId('move-task-to-review-menu-item'), 'A Backlog card offers no Move to Review.').toHaveCount(0)
  await page.keyboard.press('Escape')

  // A pending blocking question shows Waiting Response while its turn still runs. (The native
  // case sends it from the composer in Plan mode, which Electron 09 ports.)
  const turn = playhouse.startCLI({}, 'conversation', 'send', menuTaskID, '--message', 'Please share your plan.', '--mode', 'plan')
  const question = await pendingQuestion(playhouse, menuTaskID)
  expect(playhouse.cli('task', 'get', menuTaskID).status).toBe('Waiting Response')
  writeFileSync(join(worktree, 'manual-review.txt'), 'Waiting turn output.\n')
  await expectTaskIn(page, 'Manual review menu', 'Waiting Response')

  const menuCard = page.getByTestId(`task-card-${menuTaskID}`)
  const moveToReview = page.getByTestId('move-task-to-review-menu-item')
  const rejection = alertNamed(page, "Couldn't move task to Review")
  const soundsBeforeRejection = sounds(playhouse, menuTaskID).length
  await menuCard.click({ button: 'right' })
  await expect(moveToReview, 'A Waiting Response card should offer Move to Review.').toBeVisible()
  await moveToReview.click()
  await expect(rejection, 'Moving a task whose turn is still running should explain the rejection.').toBeVisible({ timeout: 10_000 })
  await expect(rejection).toContainText('still running')
  await attachScreenshot(page, CASE, 'move-to-review-rejected-while-turn-runs')
  await rejection.getByRole('button', { name: 'OK' }).click()
  await expect(rejection).toBeHidden()
  expect(playhouse.cli('task', 'get', menuTaskID).status).toBe('Waiting Response')
  expect(sounds(playhouse, menuTaskID).length).toBe(soundsBeforeRejection)
  expect(git(worktree, 'status', '--porcelain', '--untracked-files=all'), 'A rejected move must leave the running turn\'s files untouched.').toContain('manual-review.txt')
  await expectTaskIn(page, 'Manual review menu', 'Waiting Response')

  // Answering lets the turn finish in Waiting Response. (The native case answers in the question
  // form, which Electron 08 ports; the CLI submits the same answers.)
  playhouse.cli('conversation', 'answer-user-input', menuTaskID, question.id, '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  expect((await turn.finish()).response.ok).toBe(true)
  const threadID = playhouse.cli('task', 'get', menuTaskID).codexThreadID as string
  await expect.poll(() => {
    const runtime = playhouse.cli('conversation', 'runtime')
    return !(runtime.activeThreadIDs ?? []).includes(threadID) && playhouse.cli('task', 'get', menuTaskID).status === 'Waiting Response'
  }, { timeout: 30_000, message: 'The answered turn should finish in Waiting Response.' }).toBe(true)

  // A pull request sync that fails reports the error and leaves the task waiting.
  const missingRemote = join(playhouse.root, 'manual-review-missing-origin.git')
  git(primary, 'remote', 'add', 'origin', missingRemote)
  await menuCard.click({ button: 'right' })
  await expect(moveToReview).toBeVisible()
  await moveToReview.click()
  await expect(rejection, 'A failed pull request sync should be shown to the user.').toBeVisible({ timeout: 15_000 })
  await expect(rejection, 'This alert should report the sync failure, not the finished turn.').not.toContainText('still running')
  await expect(rejection, 'The alert should carry the git error for the unreachable PR remote.').toContainText('origin')
  await attachScreenshot(page, CASE, 'failed-pull-request-sync-keeps-waiting')
  await rejection.getByRole('button', { name: 'OK' }).click()
  expect(playhouse.cli('task', 'get', menuTaskID).status).toBe('Waiting Response')
  await expectTaskIn(page, 'Manual review menu', 'Waiting Response')

  // Once GitHub reports the PR merged, its gone branch is not synced and the retry reaches Review.
  writeFileSync(join(worktree, 'merged-retry.txt'), 'Work after the failed move.\n')
  writeFileSync(gh.state, '321=merged\n')
  await menuCard.click({ button: 'right' })
  await expect(moveToReview).toBeVisible()
  await attachScreenshot(page, CASE, 'waiting-card-menu-offers-move-to-review')
  await moveToReview.click()
  await expect.poll(() => playhouse.cli('task', 'get', menuTaskID).status, { timeout: 15_000, message: 'Move to Review should persist the Review status.' })
    .toBe('Review')
  await expectTaskIn(page, 'Manual review menu', 'Review')
  const reviewed = playhouse.cli('task', 'get', menuTaskID)
  expect(reviewed.statusMessage ?? null).toBeNull()
  expect(git(worktree, 'status', '--porcelain', '--untracked-files=all'), 'Moving to Review should commit the PR-linked worktree\'s local changes like a completed turn.').toBe('')
  expect(git(worktree, 'show', '--name-only', '--format=%s', 'HEAD'), 'The merged retry should commit the work left after the failed move.').toContain('merged-retry.txt')
  expect(git(worktree, 'log', '--name-only', '--format=%s', '-2')).toContain('manual-review.txt')
  expect(reviewed.repositoryWorktrees[0].pullRequestNumber).toBe(321)
  await expect(rejection, 'A merged pull request should not raise a sync alert.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'merged-pull-request-task-in-review')
  git(primary, 'remote', 'remove', 'origin')

  // Drag and drop: a Waiting Response card dropped on the Review column.
  const dragTaskID = playhouse.createTaskFixture('Manual review drag', { roots: [secondary] })
  playhouse.cli('conversation', 'send', dragTaskID, '--message', 'Please ask your questions.', '--mode', 'plan',
    '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  expect(playhouse.cli('task', 'get', dragTaskID).status).toBe('Waiting Response')
  await expectTaskIn(page, 'Manual review drag', 'Waiting Response')
  await attachScreenshot(page, CASE, 'waiting-card-before-drag-to-review')
  await dragCard(page, page.getByTestId(`task-card-${dragTaskID}`), () => page.getByTestId('column-review'))
  await expect.poll(() => playhouse.cli('task', 'get', dragTaskID).status, { timeout: 15_000, message: 'Dropping a Waiting Response card on Review should persist the Review status.' })
    .toBe('Review')
  await expectDoneDrawerResting(page, 'after a Waiting Response card is dropped on Review')
  await expectTaskIn(page, 'Manual review drag', 'Review')
  await expectTaskIn(page, 'Manual review menu', 'Review')
  await expect(page.getByTestId('column-heading-waiting-response'), 'Waiting Response hides once both tasks moved to Review.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'both-moved-tasks-in-review')

  expect(playhouse.cli('task', 'move', dragTaskID, 'Review').status, 'A task already in Review is returned unchanged.').toBe('Review')
  expect(sounds(playhouse, dragTaskID), 'The waiting and review transitions play distinct sounds; a repeated move is silent.').toEqual(['Ping', 'Ping', 'Glass'])
  await dragToDone(page, page.getByTestId(`task-card-${dragTaskID}`))
  await expect.poll(() => playhouse.cli('task', 'get', dragTaskID).status, { timeout: 15_000, message: 'Dropping the task on the Done target should persist its Done status.' })
    .toBe('Done')
  await expectTaskIn(page, 'Manual review menu', 'Review')
  expect(playhouse.cli('task', 'get', backlogTaskID).status).toBe('Backlog')
})

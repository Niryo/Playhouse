import { existsSync } from 'node:fs'
import { alertNamed, attachElementScreenshot, attachScreenshot, dragCard, dragToDone, expectDoneDrawerResting, expectTaskIn, statusSounds } from './support/board'
import type { Locator } from '@playwright/test'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { answerFixtureQuestions, sendPlanModeQuestion } from './support/turns'

const CASE = 'test_waiting_and_blocked_tasks_move_directly_to_review_and_done'

/** waitForStableFrame: the card keeps one frame across consecutive animation frames before a drag. */
async function expectStableFrame(card: Locator, message: string) {
  let previous = ''
  let stableSamples = 0
  await expect.poll(async () => {
    const frame = JSON.stringify(await card.boundingBox())
    stableSamples = frame === previous && frame !== 'null' ? stableSamples + 1 : 0
    previous = frame
    return stableSamples >= 3
  }, { timeout: 5_000, intervals: [80], message }).toBe(true)
  expect(await card.boundingBox(), message).not.toBeNull()
}

// case-contract: test_waiting_and_blocked_tasks_move_directly_to_review_and_done | A task in Waiting Response moves straight to Done, and a Blocked task moves to Review or straight to Done, through the CLI and on the board: Waiting Response and Blocked cards offer Move to Done in their context menu, Blocked cards also offer Move to Review, a Blocked card dragged onto the Review column lands in Review, and a Blocked card dragged onto the Done drawer lands in Done; a Backlog card offers neither and a Backlog task is still rejected for both moves and keeps its status. Moving a Waiting Response task to Done while its blocking question's turn still runs is rejected as still running, shown on the board in a Couldn't move task to Done alert, and keeps the task in Waiting Response with its worktree in place; once the turn finishes, Move to Done reaches Done and removes the task's clean Playhouse worktree as a move from Review does. Moving a Blocked task to Review clears its blocked reason and plays Glass; moving one to Done clears it too. Each move persists across a fresh CLI/XPC read, and a task already in Done is returned unchanged. Finishing an older reopened task puts it first on fresh archive reads.
test('test_waiting_and_blocked_tasks_move_directly_to_review_and_done', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('status-transition-ui')
  const empty = playhouse.codexFixture('empty')
  const primary = playhouse.repository('primary')
  const alternate = playhouse.repository('alternate')
  const secondary = playhouse.repository('secondary')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  const blockedTask = (title: string) => {
    const id = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--root', secondary).id as string
    expect(playhouse.cliFailureWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: empty }, 'conversation', 'send', id, '--message', 'Please ask your questions.').code)
      .toBe('operation_failed')
    const record = playhouse.cli('task', 'get', id)
    expect(record.status).toBe('Blocked')
    expect(record.statusMessage, 'A blocked task carries the reason it is blocked.').toBeTruthy()
    return id
  }
  const moveToDone = page.getByTestId('move-task-to-done-menu-item')
  const moveToReview = page.getByTestId('move-task-to-review-menu-item')

  // Backlog still can't skip ahead to Done or Review.
  const backlogTaskID = playhouse.createTaskFixture('Direct move backlog', { roots: [alternate] })
  expect(playhouse.cliFailure('task', 'move', backlogTaskID, 'Done').code).toBe('invalid_argument')
  expect(playhouse.cliFailure('task', 'move', backlogTaskID, 'Review').code).toBe('invalid_argument')
  expect(playhouse.cli('task', 'get', backlogTaskID).status).toBe('Backlog')
  await page.getByTestId(`task-card-${backlogTaskID}`).click({ button: 'right', timeout: 15_000 })
  await expect(page.getByTestId('rename-task-menu-item')).toBeVisible()
  await expect(moveToDone, 'A Backlog card offers no Move to Done.').toHaveCount(0)
  await expect(moveToReview, 'A Backlog card offers no Move to Review.').toHaveCount(0)
  await page.keyboard.press('Escape')

  // Waiting Response -> Done, refused while the question's turn still runs: the Plan mode
  // question is sent from the composer.
  const waitingTaskID = playhouse.cli('task', 'create', '--title', 'Direct waiting done', '--prompt', 'Fixture task description.', '--repo', primary).id as string
  await openTask(page, 'Direct waiting done')
  await sendPlanModeQuestion(page)
  expect(playhouse.cli('task', 'get', waitingTaskID).status).toBe('Waiting Response')
  await returnToBoard(page)
  const worktree = playhouse.cli('task', 'get', waitingTaskID).repositoryWorktrees[0].worktreePath as string
  await expectTaskIn(page, 'Direct waiting done', 'Waiting Response')

  const waitingCard = page.getByTestId(`task-card-${waitingTaskID}`)
  const doneRejection = alertNamed(page, "Couldn't move task to Done")
  await waitingCard.click({ button: 'right' })
  await expect(moveToDone, 'A Waiting Response card should offer Move to Done.').toBeVisible()
  await expect(moveToReview, 'A Waiting Response card still offers Move to Review.').toBeVisible()
  await moveToDone.click()
  await expect(doneRejection, 'Moving a task whose turn is still running to Done should explain the rejection.').toBeVisible({ timeout: 10_000 })
  await expect(doneRejection).toContainText('still running')
  await attachScreenshot(page, CASE, 'move-to-done-refused-while-turn-runs')
  await doneRejection.getByRole('button', { name: 'OK' }).click()
  expect(playhouse.cli('task', 'get', waitingTaskID).status).toBe('Waiting Response')
  expect(existsSync(worktree), 'A refused move must leave the running turn\'s worktree in place.').toBe(true)
  await expectTaskIn(page, 'Direct waiting done', 'Waiting Response')

  // Answered in the question form, the turn finishes in Waiting Response.
  await openTask(page, 'Direct waiting done')
  await answerFixtureQuestions(page)
  await expect(page.getByTestId('ai-question-form-title'), 'The answered question form closes.').toHaveCount(0, { timeout: 10_000 })
  const threadID = playhouse.cli('task', 'get', waitingTaskID).codexThreadID as string
  await expect.poll(() => {
    const runtime = playhouse.cli('conversation', 'runtime')
    return !(runtime.activeThreadIDs ?? []).includes(threadID) && playhouse.cli('task', 'get', waitingTaskID).status === 'Waiting Response'
  }, { timeout: 30_000, message: 'The answered turn should finish in Waiting Response.' }).toBe(true)
  await returnToBoard(page)
  await waitingCard.click({ button: 'right' })
  await expect(moveToDone).toBeVisible()
  await attachScreenshot(page, CASE, 'waiting-card-offers-move-to-done')
  await attachElementScreenshot(page.locator('.ph-card-menu'), CASE, 'waiting-card-menu-close-up')
  await moveToDone.click()
  await expect.poll(() => playhouse.cli('task', 'get', waitingTaskID).status, { timeout: 15_000, message: 'Move to Done should take a Waiting Response task straight to Done.' })
    .toBe('Done')
  expect(playhouse.cli('task', 'get', waitingTaskID).statusMessage ?? null).toBeNull()
  await expect.poll(() => existsSync(worktree), { timeout: 10_000, message: 'Done removes the task\'s clean Playhouse worktree as it does from Review.' }).toBe(false)
  await expect(waitingCard, 'The Done task leaves the board.').toHaveCount(0, { timeout: 10_000 })
  await expect(page.getByRole('alertdialog'), 'The move asks and reports nothing.').toHaveCount(0)

  // Blocked -> Review clears the blocked reason and plays the Review sound.
  const reviewTaskID = blockedTask('Direct blocked review')
  await expectTaskIn(page, 'Direct blocked review', 'Blocked')
  const blockedSoundCount = statusSounds(playhouse, reviewTaskID).length
  await page.getByTestId(`task-card-${reviewTaskID}`).click({ button: 'right' })
  await expect(moveToReview, 'A Blocked card should offer Move to Review.').toBeVisible()
  await expect(moveToDone, 'A Blocked card should offer Move to Done.').toBeVisible()
  await attachScreenshot(page, CASE, 'blocked-card-offers-review-and-done')
  await attachElementScreenshot(page.locator('.ph-card-menu'), CASE, 'blocked-card-menu-close-up')
  await moveToReview.click()
  await expect.poll(() => playhouse.cli('task', 'get', reviewTaskID).status, { timeout: 15_000, message: 'Move to Review should take a Blocked task to Review.' })
    .toBe('Review')
  expect(playhouse.cli('task', 'get', reviewTaskID).statusMessage ?? null).toBeNull()
  await expectTaskIn(page, 'Direct blocked review', 'Review')
  expect(statusSounds(playhouse, reviewTaskID).slice(blockedSoundCount)).toEqual(['Glass'])

  // Blocked -> Review by dragging the card onto the Review column.
  const dragReviewTaskID = blockedTask('Direct blocked review drag')
  await expectTaskIn(page, 'Direct blocked review drag', 'Blocked')
  await expect(page.getByTestId('column-review')).toBeVisible({ timeout: 5_000 })
  await expectStableFrame(page.getByTestId(`task-card-${dragReviewTaskID}`), 'The card should settle in Blocked before the drag.')
  await dragCard(page, page.getByTestId(`task-card-${dragReviewTaskID}`), () => page.getByTestId('column-review'))
  await expect.poll(() => playhouse.cli('task', 'get', dragReviewTaskID).status, { timeout: 15_000, message: 'Dropping a Blocked card on Review should persist the Review status.' })
    .toBe('Review')
  expect(playhouse.cli('task', 'get', dragReviewTaskID).statusMessage ?? null).toBeNull()
  await expectDoneDrawerResting(page, 'after a Blocked card is dropped on Review')
  await expectTaskIn(page, 'Direct blocked review drag', 'Review')

  // Blocked -> Done by dragging the card onto the Done drawer.
  const doneTaskID = blockedTask('Direct blocked done')
  await expectTaskIn(page, 'Direct blocked done', 'Blocked')
  await expectStableFrame(page.getByTestId(`task-card-${doneTaskID}`), 'The card should settle in Blocked before the drag.')
  await dragToDone(page, page.getByTestId(`task-card-${doneTaskID}`))
  await expect.poll(() => playhouse.cli('task', 'get', doneTaskID).status, { timeout: 15_000, message: 'Dropping the Blocked task on the Done target should persist its Done status.' })
    .toBe('Done')
  expect(playhouse.cli('task', 'get', doneTaskID).statusMessage ?? null).toBeNull()
  await expectDoneDrawerResting(page, 'after a Blocked card is dropped on Done')
  await expect(page.getByTestId('column-heading-blocked'), 'Blocked hides once its tasks moved on.').toHaveCount(0)
  expect(playhouse.cli('task', 'move', doneTaskID, 'Done').status, 'A task already in Done is returned unchanged.').toBe('Done')
  await expectTaskIn(page, 'Direct blocked review', 'Review')
  await attachScreenshot(page, CASE, 'blocked-and-waiting-tasks-moved-on')
  expect(playhouse.cli('task', 'get', backlogTaskID).status).toBe('Backlog')

  // Beyond the native case: the Done archive lists the moved tasks, newest first.
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${doneTaskID}`)).toBeVisible()
  await expect(page.getByTestId(`done-archive-task-${waitingTaskID}`)).toBeVisible()
  await expect(page.getByTestId('done-archive-list')).toHaveAttribute('data-accessibility-value', '2 tasks loaded')
  // The header spans the panel as DoneArchivePanel's Spacer makes it: title leading, close trailing.
  await page.getByTestId('close-done-archive-button').click({ trial: true })
  const panel = (await page.getByTestId('done-archive-panel').boundingBox())!
  const heading = (await page.getByTestId('done-archive-title').boundingBox())!
  const close = (await page.getByTestId('close-done-archive-button').boundingBox())!
  expect(heading.x - panel.x, 'The archive title sits at the panel\'s leading edge.').toBeLessThanOrEqual(24)
  expect(panel.x + panel.width - (close.x + close.width), 'The close button sits at the panel\'s trailing edge.').toBeLessThanOrEqual(24)
  await attachScreenshot(page, CASE, 'done-archive-with-moved-tasks')
  await page.getByTestId('close-done-archive-button').click()
  await expect(page.getByTestId('done-archive-panel')).toHaveCount(0)

  // Beyond the native case: the archive loads 40 rows at a time, the next page as its end
  // scrolls into view, and searches titles, then conversations.
  const archived = Array.from({ length: 41 }, (_, index) => playhouse.createTaskFixture(`Archived filler ${index + 1}`, { roots: [alternate] }))
  playhouse.seedTaskStatus('Review', archived)
  for (const id of archived) playhouse.cli('task', 'move', id, 'Done')
  playhouse.seedTaskStatus('Review', [archived[0]])
  playhouse.cli('task', 'move', archived[0], 'Done')
  await page.getByTestId('done-archive-button').click()
  const list = page.getByTestId('done-archive-list')
  await expect(list, 'The archive loads its first page of 40 rows.').toHaveAttribute('data-accessibility-value', '40 tasks loaded', { timeout: 10_000 })
  await expect(list.locator('[data-testid^="done-archive-task-"]').first()).toHaveAttribute('data-testid', `done-archive-task-${archived[0]}`)
  await expect(page.getByTestId(`done-archive-task-${archived[40]}`), 'The newest Done task leads the archive.').toBeVisible()
  await expect(page.getByTestId(`done-archive-task-${waitingTaskID}`), 'The oldest Done tasks wait for the next page.').toHaveCount(0)
  await list.hover()
  await expect.poll(async () => {
    await page.mouse.wheel(0, 4_000)
    return list.getAttribute('data-accessibility-value')
  }, { timeout: 15_000, message: 'Scrolling to the end loads the remaining Done tasks.' }).toBe('43 tasks loaded')
  await expect(page.getByTestId(`done-archive-task-${waitingTaskID}`)).toBeVisible()
  await attachScreenshot(page, CASE, 'done-archive-second-page-loaded')

  const search = page.getByTestId('done-archive-search')
  await search.fill('Direct blocked done')
  await expect(list, 'A title search lists only the matching task.').toHaveAttribute('data-accessibility-value', '1 tasks loaded', { timeout: 10_000 })
  await expect(page.getByTestId(`done-archive-task-${doneTaskID}`)).toBeVisible()
  await search.fill('share your plan')
  await expect(page.getByTestId(`done-archive-task-${waitingTaskID}`), 'A conversation search finds the task whose messages match.').toBeVisible({ timeout: 10_000 })
  await expect(list).toHaveAttribute('data-accessibility-value', '1 tasks loaded')
  await attachScreenshot(page, CASE, 'done-archive-conversation-search')
  await search.fill('no archived task says this')
  await expect(page.getByTestId('done-archive-empty-state'), 'A search with no match says so.').toHaveText('No matching tasks', { timeout: 10_000 })
  await page.getByTestId('clear-archive-search-button').click()
  await expect(search).toHaveValue('')
  await expect(list, 'Clearing the search restores every loaded row.').toHaveAttribute('data-accessibility-value', '43 tasks loaded')
})

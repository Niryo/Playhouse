import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { alertNamed, attachElementScreenshot, attachScreenshot, card, dragToDone } from './support/board'
import { git } from './support/git'
import { holdLock, taskOperationLock } from './support/locks'
import { decodePNG } from './support/pixels'
import { activateOtherAppThenReturn, pasteText } from './support/screen'
import { expect, test, type Playhouse } from './support/playhouse'
import { newestBoardTask, openNewTaskConversation, replaceText, repositoryFixture, searchInput } from './support/repositories'
import { completeTaskWithFixtureAnswers } from './support/turns'

/**
 * Task worktrees and their removal (PlayhouseUITests+Cases03, 05, 08 and 35): completing a task
 * whose pull requests merged removes its worktrees and keeps its branches, then finds it in the
 * searchable Done archive; the one-time lifecycle rollout; a delete whose worktree removal fails
 * and is retried; Done and delete renaming worktrees aside and deleting them in the background;
 * and a worktree Git no longer knows. Worktrees, pull request probes and removal are the daemon's
 * shared task operations, so the Codex fixture, one representative provider, gives the turns.
 */

type Row = Record<string, any>
const record = (playhouse: Playhouse, id: string): Row => playhouse.cli('task', 'get', id)
const worktrees = (playhouse: Playhouse, id: string): Row[] => record(playhouse, id).repositoryWorktrees ?? []
const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))
const readLog = (path: string | undefined) => path && existsSync(path) ? readFileSync(path, 'utf8') : ''
const logLines = (path: string | undefined) => readLog(path).split('\n').filter(Boolean)
const taskNamed = (playhouse: Playhouse, title: string): Row | undefined => playhouse.tasks().find(task => task.title === title)

/** launchApp(defaultParent:): the suggestion folder is saved before the window opens. */
async function launch(playhouse: Playhouse, parent: string): Promise<{ app: ElectronApplication; page: Page }> {
  playhouse.cli('settings', 'set-parent', parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await page.bringToFront()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}


async function backToBoard(page: Page) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  }
}

/** chooseRepositorySuggestion: the header picker (opened if needed) filtered to the repository, which is chosen. */
async function chooseRepositorySuggestion(page: Page, name: string) {
  if (await page.getByTestId('conversation-repository-search').count() === 0) await page.getByTestId('add-conversation-repository-button').click()
  await expect(page.getByTestId('conversation-repository-search')).toBeVisible({ timeout: 5_000 })
  await replaceText(page, searchInput(page), name)
  const suggestion = page.getByTestId(`conversation-repository-suggestion-${name}`)
  await expect(suggestion, `No repository suggestion for ${name}.`).toBeVisible({ timeout: 10_000 })
  await suggestion.click()
  await expect(page.getByTestId(`conversation-repository-badge-${name}`), 'The selected repository should appear in the conversation header.').toBeVisible({ timeout: 10_000 })
}

/** deleteTaskFromContextMenu (as board-delete.spec.ts). */
async function deleteFromMenu(page: Page, title: string) {
  await backToBoard(page)
  const target = card(page, title)
  await expect(target).toBeVisible({ timeout: 10_000 })
  await target.click({ button: 'right', position: { x: 16, y: 12 } })
  const action = page.getByTestId('delete-task-menu-item')
  await expect(action, 'The task context menu should offer Delete.').toBeVisible()
  await action.click()
}

async function expectHitTarget(control: Locator, what: string, minimum = 30) {
  const box = (await control.boundingBox())!
  expect(box.width, `${what} should have a comfortable horizontal hit target.`).toBeGreaterThanOrEqual(minimum)
  expect(box.height, `${what} should have a comfortable vertical hit target.`).toBeGreaterThanOrEqual(minimum)
}

/** assertContainsGreenForeground: more than three of the control's pixels read clearly green. */
async function greenPixels(control: Locator): Promise<number> {
  const bitmap = decodePNG(await control.screenshot({ scale: 'css', animations: 'disabled' }))
  let count = 0
  for (let index = 0; index < bitmap.width * bitmap.height * 4; index += 4) {
    const red = bitmap.rgba[index] / 255, green = bitmap.rgba[index + 1] / 255, blue = bitmap.rgba[index + 2] / 255
    if (green > 0.35 && red < 0.65 && blue < 0.65 && green > red * 1.15 && green > blue * 1.05) count++
  }
  return count
}

/** XCTAssertFalse(waitUntil(…)): the condition stays false for the whole period. */
async function staysFalse(check: () => boolean | Promise<boolean>, ms: number): Promise<boolean> {
  const end = Date.now() + ms
  while (Date.now() < end) {
    if (await check()) return false
    await sleep(100)
  }
  return !(await check())
}

/** A repository whose `node_modules` is ignored, as a JavaScript project's is (makeIgnoredDependenciesRepository). */
function ignoredDependenciesRepository(playhouse: Playhouse, name: string): string {
  const repository = join(playhouse.dataDirectory, name)
  mkdirSync(repository, { recursive: true })
  git(repository, 'init', '--initial-branch=main')
  git(repository, 'config', 'user.name', 'Playhouse Test')
  git(repository, 'config', 'user.email', 'playhouse-test@example.invalid')
  writeFileSync(join(repository, '.gitignore'), 'node_modules/\n')
  writeFileSync(join(repository, 'README.md'), 'background removal fixture\n')
  git(repository, 'add', '.gitignore', 'README.md')
  git(repository, 'commit', '-m', 'Baseline')
  return playhouse.stored(repository)
}

/** fillDependencies: a large ignored folder like the `node_modules` an agent installs. */
function fillDependencies(folder: string, count: number) {
  for (let index = 0; index < count; index++) {
    const pkg = join(folder, 'node_modules', `package-${Math.floor(index / 100)}`)
    mkdirSync(pkg, { recursive: true })
    writeFileSync(join(pkg, `file-${index}.js`), 'module.exports = 1;\n')
  }
}

const pendingDeletionDirectory = (playhouse: Playhouse) => join(playhouse.worktreeDirectory, '.pending-deletion')
const pendingDeletions = (playhouse: Playhouse): string[] => {
  const directory = pendingDeletionDirectory(playhouse)
  return existsSync(directory) ? readdirSync(directory).map(name => join(directory, name)).sort() : []
}
/** isPendingFolder: /tmp and /private/tmp spell the folder differently, so its name decides. */
const isPendingFolder = (event: Row, folder: string) => typeof event.pendingDeletionPath === 'string' && basename(event.pendingDeletionPath) === basename(folder)

function listedWorktrees(repository: string): string[] {
  return git(repository, 'worktree', 'list', '--porcelain').split('\n').filter(line => line.startsWith('worktree ')).map(line => line.slice('worktree '.length))
}
/** Whether Git lists the worktree, under either spelling of its temporary folder. */
const isListed = (playhouse: Playhouse, repository: string, worktree: string) =>
  listedWorktrees(repository).some(listed => playhouse.stored(listed) === playhouse.stored(worktree))

/** assertBranchFree: a branch Git still thinks is checked out can't be checked out again. */
function expectBranchFree(playhouse: Playhouse, repository: string, branch: string) {
  const checkout = join(playhouse.dataDirectory, `branch-check-${randomUUID().slice(0, 8)}`)
  git(repository, 'worktree', 'add', checkout, branch)
  git(repository, 'worktree', 'remove', checkout)
}

/** orphanWorktree: deletes the worktree's admin entry under `.git/worktrees`, so Git can no longer read it. */
function orphanWorktree(worktree: string) {
  const admin = git(worktree, 'rev-parse', '--git-dir').trim()
  rmSync(admin, { recursive: true, force: true })
  const gitFile = readFileSync(join(worktree, '.git'), 'utf8')
  expect(gitFile.includes(`worktrees/${basename(admin)}`), 'The worktree still points at its admin entry.').toBe(true)
  expect(existsSync(admin), 'Git can no longer read the orphaned worktree.').toBe(false)
}

/** assertTaskArchivedWithScreenshot: Done tasks leave the board for the Done archive, so the screenshot shows the archive. */
async function expectArchivedWithScreenshot(page: Page, playhouse: Playhouse, title: string, caseID: string, name: string) {
  const taskID = playhouse.taskID(title)
  await page.getByTestId('done-archive-button').click()
  await expect(page.getByTestId(`done-archive-task-${taskID}`), `${title} should appear in the completed task archive.`).toBeVisible({ timeout: 10_000 })
  const panel = page.getByTestId('done-archive-panel')
  const width = await page.evaluate(() => innerWidth)
  await expect.poll(async () => { const box = await panel.boundingBox(); return box ? box.x + box.width : Infinity }, { timeout: 5_000 })
    .toBeLessThanOrEqual(width + 1).catch(() => undefined)
  await attachScreenshot(page, caseID, name)
  if (await panel.count()) await attachElementScreenshot(panel, caseID, `${name}-done-archive`)
  await page.getByTestId('close-done-archive-button').click()
  await expect(panel).toHaveCount(0, { timeout: 5_000 })
}

const DONE_CASE = 'test_task_done_removes_worktree_and_preserves_branch'
// case-contract: test_task_done_removes_worktree_and_preserves_branch | Sending the first message derives an auto branch from the generated task title, with a prompt fallback when title generation fails. Every linked PR must be merged before the task can move to Done. App focus checks each linked PR no more than once per 20 seconds; rapid focus changes are coalesced into one refresh after the cooldown. An unmerged PR keeps its link and suppresses the completion button. PR links and the green completion button have hit targets of at least 30×30 points. After all PRs merge, a later focus check replaces their links with a green completion button; clicking it waits for the task lock and then trusts that already-confirmed merge state, moving the task to Done immediately without re-querying GitHub even if merge status changed while the lock was held. The CLI's task move command has no such cached state, so it always verifies merge status directly with GitHub before completing, including rechecking after waiting for a contended task lock, and reports unmerged pull requests instead of completing when a PR is not actually merged. Completion removes managed worktrees while preserving their branches, does not merge into the local target, retains conversation history, and exposes the task in the searchable archive, whose conversation keeps its composer for follow-up questions; the CLI and the visible archive search the task's stored transcript, matching both the user's prompts and the assistant's replies case-insensitively. Search returns matching titles first, followed by unique conversation matches, with substring matching even for two-character queries. The visible archive shows a search indicator while waiting for conversation results and clearing the query restores browsing; the visible archive loads the newest 40 first, and reveals older tasks as the user scrolls. While only some linked PRs are merged, each merged PR's number shows in merged purple and the task offers no completion checkmark until all are merged. The archive slides in from the board header's archive button as a 340-point SidePanel atom (done-archive-panel) along the window's trailing edge, and its close button slides it away until the button opens it again.
test('test_task_done_removes_worktree_and_preserves_branch', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(1_200_000)
  const executable = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  playhouse.ghFixture([123, 456])
  const fixture = repositoryFixture(playhouse)
  const cooldown = Number(playhouse.env.PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS) * 1_000
  let { app, page } = await launch(playhouse, fixture.parent)
  await openNewTaskConversation(page)
  await chooseRepositorySuggestion(page, 'primary')
  await expect(page.getByTestId('message-composer'), 'New Task should open the composer in its conversation.').toBeVisible({ timeout: 10_000 })
  const task = newestBoardTask(playhouse)
  const first = (task.repositoryWorktrees as Row[])[0]
  let path = first.worktreePath as string
  let branch = first.branch as string
  const taskID = task.id as string
  playhouse.cli('task', 'repository', 'add-batch', taskID, '--repo', fixture.secondary)
  expect(worktrees(playhouse, taskID).length).toBe(2)
  expect(branch).toBe('auto')
  expect(first.isPending).toBe(true)
  expect(path).toBe(fixture.primary)
  const taskPrompt = 'Please update the README and add concise setup steps for first time contributors tomorrow. Include the QX cafe workflow.'
  const generatedBranch = 'generated-fixture-title'
  expect(first.mergeTarget ?? null, "A pending repository's merge target is undecided until its settings open or the task starts.").toBeNull()
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'The composer should become available after conversation history loads.').toBeEditable({ timeout: 15_000 })
  await completeTaskWithFixtureAnswers(playhouse, page, taskID, taskPrompt)
  expect(record(playhouse, taskID).status).toBe('Review')
  const started = worktrees(playhouse, taskID)[0]
  expect(started.isPending).toBe(false)
  path = started.worktreePath
  branch = started.branch
  expect(path).not.toBe(fixture.primary)
  expect(branch === generatedBranch || (branch.startsWith(generatedBranch + '-') && branch.length === generatedBranch.length + 5),
    `Auto branch must use the generated title (plus a suffix when taken); task=${JSON.stringify(record(playhouse, taskID))}`).toBe(true)
  const codexHistory = JSON.parse(readFileSync(executable + '.history', 'utf8'))
  expect(playhouse.stored(codexHistory.threadStartCwd), 'Codex thread startup must use the managed worktree as cwd.').toBe(playhouse.stored(path))
  const turnHistory = codexHistory.turns[0]
  expect(playhouse.stored(turnHistory.cwd), 'The user turn must use the managed worktree as cwd.').toBe(playhouse.stored(path))
  expect(turnHistory.runtimeWorkspaceRoots.map((root: string) => playhouse.stored(root))).toEqual(worktrees(playhouse, taskID).map(row => playhouse.stored(row.worktreePath)))
  expect(git(path, 'rev-parse', 'HEAD').trim()).toBe(git(fixture.primary, 'rev-parse', 'main').trim())
  writeFileSync(join(fixture.primary, 'target-only.txt'), 'Master advanced after this task branch was created.\n')
  git(fixture.primary, 'add', 'target-only.txt')
  git(fixture.primary, 'commit', '-m', 'Advance merge target while task is under review')
  const targetHead = git(fixture.primary, 'rev-parse', 'main').trim()
  await backToBoard(page)
  let currentTitle = 'Generating title…'
  const titleDeadline = Date.now() + 20_000
  while (Date.now() < titleDeadline && currentTitle === 'Generating title…') {
    currentTitle = record(playhouse, taskID).title
    if (currentTitle === 'Generating title…') await sleep(400)
  }
  expect(currentTitle, 'The title placeholder should eventually resolve.').not.toBe('Generating title…')
  // Close Playhouse before seeding the real task-store fixture.
  await app.close()
  playhouse.seedTaskPullRequest(taskID, 123, 'https://github.com/playhouse-test/fixture/pull/123')
  playhouse.seedTaskPullRequest(taskID, 456, 'https://github.com/playhouse-test/fixture/pull/456', 1)
  ;({ app, page } = await launch(playhouse, fixture.parent))
  const prLink = page.getByTestId(`task-pr-link-${taskID}-123`)
  const secondPRLink = page.getByTestId(`task-pr-link-${taskID}-456`)
  await expect(prLink, 'The linked unmerged PR should remain available on the Review card.').toBeVisible({ timeout: 10_000 })
  await expect(secondPRLink, "The task's second linked PR should also be visible.").toBeVisible({ timeout: 10_000 })
  await expectHitTarget(prLink, 'A PR link')
  await expectHitTarget(secondPRLink, 'The second PR link')
  const completionButton = page.getByTestId(`task-complete-merged-pr-${taskID}`)
  await expect(completionButton).toHaveCount(0)
  const callLog = playhouse.env.PLAYHOUSE_E2E_GH_CALL_LOG
  const calls = () => logLines(callLog)
  await expect.poll(() => calls().length, { timeout: 10_000, message: 'Opening the board should check the linked PR.' }).toBeGreaterThanOrEqual(2)
  expect(new Set(calls().slice(-2))).toEqual(new Set(['123', '456']))
  await expect(prLink, 'An unmerged PR should stay as a link.').toBeVisible()
  await expect(secondPRLink, 'A second unmerged PR should stay as a link.').toBeVisible()
  await sleep(cooldown + 100)
  const statePath = playhouse.env.PLAYHOUSE_E2E_GH_STATE_PATH!
  writeFileSync(statePath, '123=merged\n456=unmerged\n')
  const previousCheckCount = calls().length
  await activateOtherAppThenReturn(app)
  await expect.poll(() => calls().length, { timeout: 25_000, message: 'Regaining focus should refresh the PR merge state.' }).toBeGreaterThanOrEqual(previousCheckCount + 2)
  // The cooldown runs from the probe, whose last call wrote the log.
  const probedAt = statSync(callLog!).mtimeMs
  expect(new Set(calls().slice(-2))).toEqual(new Set(['123', '456']))
  await expect(completionButton, 'The task should remain incomplete while any linked PR is unmerged.').toHaveCount(0)
  await expect(prLink).toBeVisible()
  await expect(secondPRLink).toBeVisible()
  await expect(prLink, 'The merged PR number should turn purple while its sibling is open.').toHaveAttribute('data-accessibility-value', 'merged', { timeout: 10_000 })
  await expect(secondPRLink, 'The open PR keeps its check colour.').toHaveAttribute('data-accessibility-value', 'green')
  await attachScreenshot(page, DONE_CASE, 'one-of-two-prs-merged-its-number-is-purple-no-checkmark-yet')
  const rapidFocusCheckCount = calls().length
  for (let index = 0; index < 4; index++) await activateOtherAppThenReturn(app)
  await sleep(500)
  expect(Date.now() - probedAt, 'The four focus changes should fit in the cooldown they test.').toBeLessThan(cooldown)
  expect(calls().length, 'Rapid focus changes should not repeat GitHub checks.').toBe(rapidFocusCheckCount)
  await expect.poll(() => calls().length, { timeout: 25_000, message: 'A focus check suppressed during cooldown should run once after the cooldown.' }).toBe(rapidFocusCheckCount + 2)
  await sleep(500)
  expect(calls().length, 'Multiple cooldown focus changes should produce exactly one trailing refresh.').toBe(rapidFocusCheckCount + 2)
  await sleep(cooldown + 100)
  writeFileSync(statePath, '123=merged\n456=merged\n')
  const thirdCheckCount = calls().length
  await activateOtherAppThenReturn(app)
  await expect.poll(() => calls().length, { timeout: 10_000, message: 'Regaining focus should refresh both PR merge states.' }).toBeGreaterThanOrEqual(thirdCheckCount + 2)
  expect(new Set(calls().slice(-2))).toEqual(new Set(['123', '456']))
  await expect(completionButton, 'A merged PR should replace its link with the completion button.').toBeVisible({ timeout: 10_000 })
  await completionButton.scrollIntoViewIfNeeded()
  await expectHitTarget(completionButton, 'The completion action')
  await expect(completionButton).toHaveAttribute('aria-label', 'Green checkmark. Complete task, all linked pull requests merged')
  await expect.poll(() => greenPixels(completionButton), { timeout: 5_000, message: 'The merged-PR completion checkmark should render green foreground pixels.' }).toBeGreaterThan(3)
  await expect(prLink).toHaveCount(0)
  await expect(secondPRLink).toHaveCount(0)
  const moveLock = await holdLock(taskOperationLock(playhouse.dataDirectory, taskID))
  let moveLockReleased = false
  try {
    await expect(page.getByTestId(`task-card-${taskID}`)).toBeVisible({ timeout: 5_000 })
    await completionButton.click()
    await sleep(250)
    expect(record(playhouse, taskID).status, 'The UI move should wait while another process owns the task operation lock.').toBe('Review')
    writeFileSync(statePath, '123=merged\n456=unmerged\n')
    await moveLock.release()
    moveLockReleased = true
  } finally {
    if (!moveLockReleased) await moveLock.release()
  }
  await expect(page.getByTestId(`task-card-${taskID}`), 'The completed task should disappear from the active board.').toHaveCount(0, { timeout: 15_000 })
  expect(record(playhouse, taskID).status, 'Completion should trust the already-confirmed merge state and complete without rechecking GitHub.').toBe('Done')
  // The sent prompt is history, not a draft, and completion keeps the conversation.
  const completedHistory = playhouse.cli('conversation', 'history', taskID)
  expect(((completedHistory.messages ?? []) as Row[]).some(message => message.role === 'user' && message.text === taskPrompt)).toBe(true)
  expect(playhouse.cli('task', 'move', taskID, 'Done').status).toBe('Done')
  expect(existsSync(path), 'Moving a task to Done must remove its managed worktree.').toBe(false)
  git(fixture.primary, 'show-ref', '--verify', '--quiet', `refs/heads/${branch}`)
  expect(git(fixture.primary, 'rev-parse', 'main').trim(), 'Moving a task to Done must not merge into the local target.').toBe(targetHead)
  expect(readFileSync(join(fixture.primary, 'target-only.txt'), 'utf8')).toBe('Master advanced after this task branch was created.\n')
  expect(existsSync(join(fixture.primary, 'task-result.txt'))).toBe(false)
  expect(record(playhouse, taskID).status).toBe('Done')

  const archiveFixture = playhouse.codexFixture('title-archive-ui')
  const archiveEnvironment = { PLAYHOUSE_E2E_CODEX_EXECUTABLE: archiveFixture }
  let titleMatchID = ''
  let newestContentID = ''
  for (let index = 1; index <= 39; index++) {
    if (index === 39) {
      titleMatchID = playhouse.cli('task', 'create', '--title', 'fixture-secret title match QX', '--prompt', 'Fixture task description.', '--root', fixture.custom).id
      playhouse.cliWith(archiveEnvironment, 'conversation', 'send', titleMatchID, '--message', `Echo the outcome command for ${titleMatchID}. Check QX.`, '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
      expect(playhouse.cli('task', 'move', titleMatchID, 'Done').status).toBe('Done')
    }
    const fillerID = playhouse.cli('task', 'create', '--title', `Archive page filler ${index}`, '--prompt', 'Fixture task description.', '--root', fixture.custom).id as string
    if (index === 39) newestContentID = fillerID
    const message = `Echo the outcome command for ${fillerID}.` + (index === 39 ? ' Check QX.' : '')
    playhouse.cliWith(archiveEnvironment, 'conversation', 'send', fillerID, '--message', message, '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
    expect(playhouse.cli('task', 'move', fillerID, 'Done').status).toBe('Done')
  }

  const archiveButton = page.getByTestId('done-archive-button')
  await archiveButton.click()
  const archiveResult = page.getByTestId(`done-archive-task-${taskID}`)
  await expect(page.getByTestId(`done-archive-task-${titleMatchID}`), 'The newest completed task should appear in the first archive page.').toBeVisible({ timeout: 10_000 })
  const archiveList = page.getByTestId('done-archive-list')
  await expect(archiveList, 'The archive should fetch one 40-task page initially.').toHaveAttribute('data-accessibility-value', '40 tasks loaded')
  await expect(archiveResult, 'Older tasks should not be loaded into the first archive page.').toHaveCount(0)
  await archiveList.hover()
  const inViewport = async () => {
    // boundingBox would wait for a row the archive hasn't loaded yet.
    if (!(await archiveResult.count())) return false
    const list = await archiveList.boundingBox(), row = await archiveResult.boundingBox()
    return !!list && !!row && row.y < list.y + list.height && row.y + row.height > list.y
  }
  for (let attempt = 0; attempt < 8 && !(await inViewport()); attempt++) {
    await page.mouse.wheel(0, 2_000)
    await sleep(300)
  }
  await expect.poll(inViewport, { timeout: 10_000, message: 'Scrolling should load older completed tasks into the archive viewport.' }).toBe(true)
  // The archive is a SidePanel atom along the window's trailing edge; its close button slides it away.
  const archivePanel = page.getByTestId('done-archive-panel')
  await expect(archivePanel, 'The archive is presented in its SidePanel.').toBeVisible()
  const windowWidth = await page.evaluate(() => innerWidth)
  await expect.poll(async () => (await archivePanel.boundingBox())!.width).toBeCloseTo(340, 0)
  expect(Math.abs((await archivePanel.boundingBox())!.width - 340), "The archive's side panel is 340 points wide.").toBeLessThanOrEqual(1)
  await expect.poll(async () => { const box = (await archivePanel.boundingBox())!; return Math.abs(box.x + box.width - windowWidth) },
    { timeout: 5_000, message: "The side panel slides in along the window's trailing edge." }).toBeLessThanOrEqual(2)
  const panelBox = (await archivePanel.boundingBox())!, listBox = (await archiveList.boundingBox())!
  expect(listBox.x >= panelBox.x - 1 && listBox.y >= panelBox.y - 1 && listBox.x + listBox.width <= panelBox.x + panelBox.width + 1
    && listBox.y + listBox.height <= panelBox.y + panelBox.height + 1, 'The list sits inside the side panel.').toBe(true)
  await attachScreenshot(page, DONE_CASE, 'board-done-archive-in-its-sidepanel')
  await page.getByTestId('close-done-archive-button').click()
  await expect(archivePanel, 'The close button slides the archive away.').toHaveCount(0, { timeout: 5_000 })
  await expect(archiveList).toHaveCount(0)
  await archiveButton.click()
  await expect(archivePanel, 'The archive button opens the side panel again.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId(`done-archive-task-${titleMatchID}`), 'The reopened archive lists the newest completed task.').toBeVisible({ timeout: 10_000 })
  const archiveSearch = page.getByTestId('done-archive-search')
  // The TextField atom carries its identifier on the label around its input.
  const searchInputLocator = archiveSearch.locator('input')
  await searchInputLocator.click()
  await page.keyboard.type('no-such-archive-task')
  await expect(searchInputLocator, 'The field keeps the keyboard as the search starts.').toHaveValue('no-such-archive-task')
  await expect(page.getByTestId('done-archive-empty-state'), 'A search with no matches should show an empty state.').toBeVisible({ timeout: 10_000 })
  const clear = page.getByTestId('clear-archive-search-button')
  await clear.click()
  await expect(archiveList).toHaveAttribute('data-accessibility-value', '40 tasks loaded', { timeout: 10_000 })
  await expect(archiveResult).toHaveCount(0)
  const titleMatchResult = page.getByTestId(`done-archive-task-${titleMatchID}`)
  const newestContentResult = page.getByTestId(`done-archive-task-${newestContentID}`)
  const searching = page.getByTestId('done-archive-searching')
  await pasteText(app, page, 'QX')
  const titlePhase = async () => await searching.count() > 0 && await titleMatchResult.count() > 0
    && await newestContentResult.count() === 0 && await page.getByTestId('done-archive-empty-state').count() === 0
  await expect.poll(titlePhase, { timeout: 2_000, intervals: [25], message: 'The title match should be visible under the loader before any conversation matches.' }).toBe(true)
  await expect.poll(async () => await archiveList.getAttribute('data-accessibility-value') === '3 tasks loaded'
    && await titleMatchResult.count() > 0 && await newestContentResult.count() > 0 && await archiveResult.count() > 0 && await searching.count() === 0,
  { timeout: 10_000 }).toBe(true)
  const titleY = (await titleMatchResult.boundingBox())!.y, contentY = (await newestContentResult.boundingBox())!.y, resultY = (await archiveResult.boundingBox())!.y
  expect(titleY, 'The title match should precede the newer conversation match.').toBeLessThan(contentY)
  expect(contentY, 'The conversation matches should retain newest-first order.').toBeLessThan(resultY)
  await attachScreenshot(page, DONE_CASE, 'title-match-above-the-conversation-matches')
  await attachElementScreenshot(archivePanel, DONE_CASE, 'archive-search-ordered-results-detail')
  await clear.click()
  // The transient loader on a fresh query.
  await pasteText(app, page, 'QX')
  await attachScreenshot(page, DONE_CASE, 'archive-search-loader')
  await clear.click()
  await pasteText(app, page, 'QX')
  await attachElementScreenshot(archivePanel, DONE_CASE, 'archive-search-loader-detail')
  await clear.click()
  await pasteText(app, page, 'QX')
  await expect(searchInputLocator).toHaveValue('QX')
  await page.keyboard.press('ControlOrMeta+A')
  await pasteText(app, page, 'answers RECEIVED: blue')
  await expect.poll(async () => await archiveResult.count() > 0 && await titleMatchResult.count() === 0, {
    timeout: 10_000, message: "Searching the assistant's stored reply should show its conversation match and filter out unrelated title matches."
  }).toBe(true)
  await clear.click()
  await pasteText(app, page, 'X CAFÉ')
  await expect.poll(async () => await archiveResult.count() > 0 && await titleMatchResult.count() === 0, {
    timeout: 10_000, message: "Searching the user's stored prompt should show its conversation match and filter out unrelated title matches."
  }).toBe(true)
  await clear.click()
  await page.keyboard.type(currentTitle)
  await expect(archiveResult).toBeVisible({ timeout: 10_000 })
  await expect(titleMatchResult).toHaveCount(0)
  await archiveResult.click()
  await expect(page.getByTestId('archived-conversation-follow-up-hint')).toBeVisible({ timeout: 10_000 })
  await expect(page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'Answers received: Blue / fixture-secret.' }).first()).toBeAttached({ timeout: 10_000 })
  await expect(page.getByTestId('message-composer'), 'Archived conversations keep the composer for follow-up questions.').toBeVisible()
  await page.getByTestId('back-to-board-button').click()
  expect(record(playhouse, taskID).status, 'Leaving the archived conversation must not alter the archived task.').toBe('Done')
  await attachScreenshot(page, DONE_CASE, 'completed-task-opens-from-the-searchable-archive-with-its-composer')
})

const ROLLOUT_CASE = 'test_task_lifecycle_rollout_clears_records_and_clean_worktrees'
// case-contract: test_task_lifecycle_rollout_clears_records_and_clean_worktrees | The one-time lifecycle rollout clears task records and clean managed worktrees, preserves branches, and retains dirty managed worktrees with a notice.
test('test_task_lifecycle_rollout_clears_records_and_clean_worktrees', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  playhouse.cli('settings', 'set-parent', fixture.parent)
  const cleanTaskID = playhouse.cli('task', 'create', '--title', 'Rollout clean', '--prompt', 'Fixture task description.', '--repo', fixture.primary).id as string
  const dirtyTaskID = playhouse.cli('task', 'create', '--title', 'Rollout dirty', '--prompt', 'Fixture task description.', '--repo', fixture.secondary).id as string
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.cli('conversation', 'send', cleanTaskID, '--message', 'Materialize the clean worktree.', '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  playhouse.cli('conversation', 'send', dirtyTaskID, '--message', 'Materialize the dirty worktree.', '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  const cleanRecord = worktrees(playhouse, cleanTaskID)[0]
  const dirtyRecord = worktrees(playhouse, dirtyTaskID)[0]
  const cleanPath = cleanRecord.worktreePath as string, dirtyPath = dirtyRecord.worktreePath as string
  const cleanBranch = cleanRecord.branch as string, dirtyBranch = dirtyRecord.branch as string
  const retainedFile = join(dirtyPath, 'playhouse-secondary.txt')
  writeFileSync(retainedFile, 'Secondary baseline.\nKeep this worktree.\n')
  execFileSync('/usr/bin/sqlite3', [join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'),
    "INSERT OR REPLACE INTO store_meta(key,value) VALUES ('pendingLifecycleReset',1)"])
  rmSync(join(playhouse.dataDirectory, 'task-lifecycle-v2-reset'))

  const { page } = await launch(playhouse, fixture.parent)
  const resetNotice = page.getByTestId('task-lifecycle-reset-notice')
  const resetDetails = page.getByTestId('task-lifecycle-reset-details')
  await expect(resetNotice).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('task-lifecycle-reset-title')).toBeVisible()
  await expect(resetDetails).toContainText(dirtyPath)
  const retained = page.getByRole('alertdialog', { name: 'Some task worktrees were kept' })
  await expect(retained).toContainText(dirtyPath)
  await attachScreenshot(page, ROLLOUT_CASE, 'lifecycle-rollout-clears-tasks-and-reports-a-retained-dirty-worktree')
  await retained.getByRole('button', { name: 'OK' }).click()
  await expect(retained).toHaveCount(0)
  await expect(resetNotice).toHaveCount(0)
  expect(taskNamed(playhouse, 'Rollout clean')).toBeUndefined()
  expect(taskNamed(playhouse, 'Rollout dirty')).toBeUndefined()
  expect(existsSync(cleanPath)).toBe(false)
  expect(readFileSync(retainedFile, 'utf8')).toBe('Secondary baseline.\nKeep this worktree.\n')
  git(fixture.primary, 'show-ref', '--verify', '--quiet', `refs/heads/${cleanBranch}`)
  git(fixture.secondary, 'show-ref', '--verify', '--quiet', `refs/heads/${dirtyBranch}`)
})

const DELETE_CASE = 'test_task_delete_reports_real_worktree_failure_and_allows_retry'
// case-contract: test_task_delete_reports_real_worktree_failure_and_allows_retry | A real worktree-removal failure records the task title and task, thread, process, phase, and underlying error details, including bounded NSError user-info keys and values, without recording conversation text; the failed task and worktree remain available and deletion succeeds after the repository is restored.
test('test_task_delete_reports_real_worktree_failure_and_allows_retry', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const fixture = repositoryFixture(playhouse)
  const { page } = await launch(playhouse, fixture.parent)

  const brokenRepository = join(playhouse.dataDirectory, 'delete-failure-repository')
  mkdirSync(brokenRepository, { recursive: true })
  git(brokenRepository, 'init', '--initial-branch=main')
  git(brokenRepository, 'config', 'user.name', 'Playhouse UI Test')
  git(brokenRepository, 'config', 'user.email', 'playhouse-ui-test@example.invalid')
  writeFileSync(join(brokenRepository, 'README.md'), 'owned diagnostic fixture\n')
  git(brokenRepository, 'add', 'README.md')
  git(brokenRepository, 'commit', '-m', 'Baseline')
  const failureTitle = `PRIVATE_DELETE_TITLE_${randomUUID().slice(0, 8).toUpperCase()}`
  const failurePrompt = `PRIVATE_CONVERSATION_TEXT_${randomUUID().slice(0, 8).toUpperCase()}`
  const failureID = playhouse.cli('task', 'create', '--title', failureTitle, '--prompt', 'Fixture task description.', '--repo', playhouse.stored(brokenRepository)).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, failureID, failurePrompt)
  await backToBoard(page)
  const failureWorktree = worktrees(playhouse, failureID)[0].worktreePath as string
  const movedRepository = join(playhouse.dataDirectory, 'delete-failure-repository-restored-after-error')
  renameSync(brokenRepository, movedRepository)
  await deleteFromMenu(page, failureTitle)
  const confirm = page.getByTestId('confirm-delete-task-button')
  await expect(confirm).toBeVisible({ timeout: 5_000 })
  await confirm.click()
  const saveErrorAlert = alertNamed(page, "Couldn't delete task")
  await expect(saveErrorAlert, 'A worktree-removal failure should be visible to the user.').toBeVisible({ timeout: 10_000 })
  await expect(saveErrorAlert).toContainText('Diagnostics.jsonl', { timeout: 5_000 })
  const failureLog = readFileSync(join(playhouse.dataDirectory, 'Diagnostics.jsonl'), 'utf8')
  const failedDelete = playhouse.diagnostics().find(event => event.event === 'task.delete.failed' && event.taskID === failureID)
  expect(failedDelete, 'The failed deletion is recorded.').toBeTruthy()
  expect(failedDelete!.phase).toBe('worktree-removal')
  expect(failedDelete!.taskStatus).toBe('Review')
  expect(String(failedDelete!.threadID ?? '')).not.toBe('')
  expect(typeof failedDelete!.clientPID).toBe('string')
  expect(typeof failedDelete!.codexPID).toBe('string')
  expect(typeof failedDelete!.error0Domain).toBe('string')
  expect(typeof failedDelete!.error0Code).toBe('string')
  expect(typeof failedDelete!.error0UserInfoKeys).toBe('string')
  expect(typeof failedDelete!.error0UserInfoKeyCount).toBe('string')
  expect(typeof failedDelete!.error0UserInfo).toBe('string')
  expect(failureLog.includes(failureTitle), 'Diagnostics should record the task title to help identify the affected task.').toBe(true)
  expect(failureLog.includes(failurePrompt), 'Diagnostics must not record conversation text.').toBe(false)
  expect(existsSync(failureWorktree), 'A failed deletion must preserve the worktree for retry.').toBe(true)
  expect(record(playhouse, failureID).id, 'A failed deletion must preserve the task for retry.').toBe(failureID)
  await attachScreenshot(page, DELETE_CASE, 'worktree-removal-failure-alert-names-the-diagnostic-log')
  await page.getByTestId('dismiss-delete-error-button').click()
  await expect(saveErrorAlert).toHaveCount(0)
  renameSync(movedRepository, brokenRepository)
  await deleteFromMenu(page, failureTitle)
  await expect(confirm).toBeVisible({ timeout: 5_000 })
  await confirm.click()
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'task.delete.succeeded' && event.taskID === failureID), {
    timeout: 20_000, message: 'Restoring the repository should allow the retry to complete and record success.'
  }).toBe(true)
  expect(existsSync(failureWorktree), 'Restoring the repository should allow deletion to be retried.').toBe(false)
  const lookup = playhouse.cliFailure('task', 'get', failureID)
  expect(lookup.status).toBe(3)
  expect(lookup.code).toBe('not_found')
  expect(playhouse.tasks().length).toBe(0)
  await attachScreenshot(page, DELETE_CASE, 'failed-task-deletion-can-be-retried-after-repository-recovery')
})

const BACKGROUND_CASE = 'test_task_done_and_delete_remove_worktrees_in_background'
// case-contract: test_task_done_and_delete_remove_worktrees_in_background | Moving a reviewed task whose worktree holds a large ignored node_modules folder to Done answers without waiting for its files: before the move returns, the worktree folder is renamed aside into the worktree root's pending-deletion folder and pruned from Git, so its path is gone, `git worktree list` no longer lists it and its branch can be checked out again, while reading the task, its conversation history and its pull request status answer at once. Its files are deleted in the background, which is recorded with its duration, and the renamed folder is gone once that finishes. Deleting a task removes its worktree the same way. A background deletion that fails is recorded with its error and duration and neither fails nor undoes the move; its renamed folder stays in the pending-deletion folder, and a later daemon deletes it in the background, recording a recovery sweep. In the window the task shows in Done as soon as it is dropped there.
test('test_task_done_and_delete_remove_worktrees_in_background', async ({ playhouse }) => {
  test.setTimeout(420_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // The pull request status read below goes to the gh fixture, which is on the daemon's PATH.
  playhouse.ghFixture([])
  const fixture = repositoryFixture(playhouse)
  // A folder a daemon that quit before deleting it left behind; the app's daemon deletes it.
  const leftover = join(pendingDeletionDirectory(playhouse), `leftover-${randomUUID().toUpperCase()}`)
  fillDependencies(leftover, 50)
  const repository = ignoredDependenciesRepository(playhouse, 'background-removal-ui')
  playhouse.env.PLAYHOUSE_E2E_WORKTREE_DELETE_DELAY_SECONDS = '15'
  const { page } = await launch(playhouse, fixture.parent)
  await expect.poll(() => existsSync(leftover), { timeout: 40_000, message: "The daemon's sweep deletes the leftover folder." }).toBe(false)
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'worktree.removal.delete_succeeded' && event.reason === 'recovery'), {
    timeout: 10_000, message: "The recovery sweep's deletion is recorded."
  }).toBe(true)

  const doneTaskID = playhouse.cli('task', 'create', '--title', 'Background Done UI', '--prompt', 'Fixture task description.', '--repo', repository).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, doneTaskID)
  await backToBoard(page)
  const doneRecord = worktrees(playhouse, doneTaskID)[0]
  const worktree = doneRecord.worktreePath as string
  const branch = doneRecord.branch as string
  fillDependencies(worktree, 1000)
  const doneCard = card(page, 'Background Done UI')
  await expect(doneCard).toBeVisible({ timeout: 5_000 })
  await dragToDone(page, doneCard)
  const dropped = Date.now()
  await expect.poll(() => record(playhouse, doneTaskID).status, { timeout: 5_000, message: 'The task is Done as soon as it is dropped there.' }).toBe('Done')
  expect(Date.now() - dropped, "Done must not wait for the worktree's files to be deleted.").toBeLessThan(6_000)
  await expect(alertNamed(page, "Couldn't move task to Done")).toHaveCount(0)
  expect(existsSync(worktree), 'The worktree folder is renamed aside before the move answers.').toBe(false)
  const pending = pendingDeletions(playhouse)
  expect(pending.length, 'The renamed worktree waits in the pending-deletion folder.').toBe(1)
  expect(existsSync(join(pending[0], 'node_modules')), 'Its files are still being deleted.').toBe(true)
  expect(isListed(playhouse, repository, worktree), 'Git no longer lists the removed worktree.').toBe(false)
  expectBranchFree(playhouse, repository, branch)
  git(repository, 'show-ref', '--verify', '--quiet', `refs/heads/${branch}`)
  const readStarted = Date.now()
  playhouse.cli('conversation', 'history', doneTaskID)
  playhouse.cli('task', 'pr', 'status', doneTaskID)
  expect(Date.now() - readStarted, "Reading the history and pull requests doesn't wait for the deletion.").toBeLessThan(6_000)
  expect(existsSync(pending[0]), 'The deletion is still held back while the task is read.').toBe(true)
  await expectArchivedWithScreenshot(page, playhouse, 'Background Done UI', BACKGROUND_CASE, 'done-answers-while-the-worktrees-files-are-still-being-deleted')
  await expect.poll(() => existsSync(pending[0]), { timeout: 40_000, message: 'The background deletion removes the renamed worktree.' }).toBe(false)
  // The deletion is recorded just after the folder goes.
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'worktree.removal.delete_succeeded'
    && isPendingFolder(event, pending[0]) && event.durationMilliseconds !== undefined), { timeout: 10_000, message: 'The deletion is recorded with its duration.' }).toBe(true)

  // Deleting a task removes its worktree the same way.
  const deletedTaskID = playhouse.cli('task', 'create', '--title', 'Background delete UI', '--prompt', 'Fixture task description.', '--repo', repository).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, deletedTaskID)
  await backToBoard(page)
  const deletedWorktree = worktrees(playhouse, deletedTaskID)[0].worktreePath as string
  fillDependencies(deletedWorktree, 300)
  await deleteFromMenu(page, 'Background delete UI')
  const confirm = page.getByTestId('confirm-delete-task-button')
  await expect(confirm).toBeVisible({ timeout: 5_000 })
  await confirm.click()
  await expect.poll(() => taskNamed(playhouse, 'Background delete UI'), { timeout: 6_000, message: "The delete doesn't wait for the worktree's files." }).toBeUndefined()
  expect(existsSync(deletedWorktree)).toBe(false)
  expect(isListed(playhouse, repository, deletedWorktree)).toBe(false)
  const pendingDelete = pendingDeletions(playhouse)
  expect(pendingDelete.length).toBe(1)
  // A folder that can't leave the pending-deletion folder can't be deleted: the failure is
  // recorded, the delete stands and the folder waits for a later sweep.
  chmodSync(pendingDeletionDirectory(playhouse), 0o555)
  try {
    await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'worktree.removal.delete_failed' && isPendingFolder(event, pendingDelete[0])
      && event.errorDescription !== undefined && event.durationMilliseconds !== undefined), {
      timeout: 40_000, message: 'The failed deletion is recorded with its error and duration.'
    }).toBe(true)
    expect(existsSync(pendingDelete[0]), 'A failed deletion leaves the renamed folder for the sweep.').toBe(true)
    await expect(card(page, 'Background delete UI'), "A failed background deletion doesn't bring the task back.").toHaveCount(0)
    await expect(alertNamed(page, "Couldn't delete task")).toHaveCount(0)
    await attachScreenshot(page, BACKGROUND_CASE, 'a-failed-background-deletion-leaves-the-task-deleted')
  } finally {
    chmodSync(pendingDeletionDirectory(playhouse), 0o755)
  }
})

const ORPHAN_CASE = 'test_task_done_removes_orphaned_worktree'
// case-contract: test_task_done_removes_orphaned_worktree | A task whose worktree Git no longer knows (its admin entry under the repository's .git/worktrees is gone, as a removal Git half finished leaves it, so every Git command in the folder fails) still moves to Done without confirmation: the move records the worktree as orphaned instead of failing on git status, renames it aside and deletes it in the background, so its folder is gone afterwards and Git doesn't list it. Deleting a task whose worktree is orphaned the same way succeeds and removes the folder. In the window, dropping the orphaned task on Done moves it to Done with no error alert.
test('test_task_done_removes_orphaned_worktree', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const fixture = repositoryFixture(playhouse)
  const { page } = await launch(playhouse, fixture.parent)
  const doneTaskID = playhouse.cli('task', 'create', '--title', 'Orphaned Done UI', '--prompt', 'Fixture task description.', '--repo', fixture.primary).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, doneTaskID)
  await backToBoard(page)
  const worktree = worktrees(playhouse, doneTaskID)[0].worktreePath as string
  orphanWorktree(worktree)
  const doneCard = card(page, 'Orphaned Done UI')
  await expect(doneCard).toBeVisible({ timeout: 5_000 })
  await dragToDone(page, doneCard)
  expect(await staysFalse(async () => await page.getByTestId('discard-changes-confirm-button').count() > 0, 2_000),
    'An orphaned worktree has no changes to confirm discarding.').toBe(true)
  await expect.poll(() => record(playhouse, doneTaskID).status, { timeout: 15_000, message: 'The orphaned task moves to Done.' }).toBe('Done')
  await expect(alertNamed(page, "Couldn't move task to Done"), 'No error alert appears.').toHaveCount(0)
  expect(existsSync(worktree), "The orphaned worktree's folder is taken away.").toBe(false)
  expect(isListed(playhouse, fixture.primary, worktree)).toBe(false)
  expect(playhouse.diagnostics().some(event => event.event === 'worktree.check_changes.orphaned' && playhouse.stored(String(event.worktreePath)) === playhouse.stored(worktree)),
    'The change check records the orphaned worktree instead of failing.').toBe(true)
  await expectArchivedWithScreenshot(page, playhouse, 'Orphaned Done UI', ORPHAN_CASE, 'an-orphaned-worktrees-task-moves-to-done-without-an-error')
  await expect.poll(() => pendingDeletions(playhouse).length, { timeout: 40_000, message: 'The orphaned folder is deleted in the background.' }).toBe(0)

  const deletedTaskID = playhouse.cli('task', 'create', '--title', 'Orphaned delete UI', '--prompt', 'Fixture task description.', '--repo', fixture.primary).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, deletedTaskID)
  await backToBoard(page)
  const deletedWorktree = worktrees(playhouse, deletedTaskID)[0].worktreePath as string
  orphanWorktree(deletedWorktree)
  await deleteFromMenu(page, 'Orphaned delete UI')
  const confirm = page.getByTestId('confirm-delete-task-button')
  await expect(confirm, 'A task with a conversation still asks before it is deleted.').toBeVisible({ timeout: 5_000 })
  await confirm.click()
  await expect.poll(() => taskNamed(playhouse, 'Orphaned delete UI'), { timeout: 10_000 }).toBeUndefined()
  await expect(alertNamed(page, "Couldn't delete task")).toHaveCount(0)
  expect(existsSync(deletedWorktree)).toBe(false)
  await expect.poll(() => pendingDeletions(playhouse).length, { timeout: 40_000 }).toBe(0)
  await attachScreenshot(page, ORPHAN_CASE, 'an-orphaned-worktrees-task-is-deleted-without-an-error')
})

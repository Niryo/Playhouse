import { mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { cpus } from 'node:os'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { git } from './support/git'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { settleFixturePrompt } from './support/transcript'

/**
 * The task sidebar's Changes section and the file diff (PlayhouseUITests+Cases23 and 24): the
 * Viewed and Changes lists, mark viewed and unviewed, the diff in the window's one warm Monaco
 * editor, the collapsed section and the hidden sidebar's rail, external Git edits picked up by the
 * workspace watcher, the over-the-limit notice and parallel change reads. Every list, mark and
 * diff goes through the daemon's `task changes` operations, the CLI's, so the cases read both.
 * Changes are Playhouse's own Git logic with no provider involved, so no provider fixture runs.
 */

type Entry = { path: string; repository: string; isUncommitted: boolean; hasViewedSnapshot: boolean }
type Inventory = { unviewed: Entry[]; viewed: Entry[]; mergingRepositories: string[] }

const inventory = (playhouse: Playhouse, taskID: string) => playhouse.cli<Inventory>('task', 'changes', 'list', taskID)
const paths = (entries: Entry[]) => entries.map(entry => entry.path)
const write = (directory: string, path: string, contents: string) => writeFileSync(join(directory, path), contents)

/** A committed repository with `files` at its baseline, inside the profile. */
function repository(playhouse: Playhouse, name: string, files: Record<string, string>): string {
  const directory = join(playhouse.root, 'fixtures', name)
  mkdirSync(directory, { recursive: true })
  for (const [path, contents] of Object.entries(files)) write(directory, path, contents)
  git(directory, 'init', '--initial-branch=main')
  git(directory, 'config', 'user.name', 'Playhouse UI Test')
  git(directory, 'config', 'user.email', 'playhouse-ui-test@example.invalid')
  git(directory, 'add', '.')
  git(directory, 'commit', '-m', 'Baseline')
  return directory
}

/** The shared fixture's `changes` repository with prepare_workspace_changes applied (scripts/prepare-e2e-fixture.py). */
function changedRepository(playhouse: Playhouse, name: string): string {
  const changes = repository(playhouse, name, {
    'staged.txt': 'Staged baseline.\n', 'shared.txt': 'Shared baseline.\n', 'working.txt': 'Working baseline.\n',
    'deleted.txt': 'Deleted baseline.\n', 'staged-deleted.txt': 'Staged deletion baseline.\n', 'syntax.json': '{"value":"baseline"}\n'
  })
  write(changes, 'staged.txt', 'Staged index version.\n')
  write(changes, 'shared.txt', 'Shared index version.\n')
  write(changes, 'syntax.json', '{"value":"working version"}\n')
  git(changes, 'add', 'staged.txt', 'shared.txt')
  write(changes, 'shared.txt', 'Shared working version.\n')
  write(changes, 'working.txt', 'Working tree version.\n')
  rmSync(join(changes, 'deleted.txt'))
  write(changes, 'untracked.txt', 'Untracked file.\n')
  git(changes, 'rm', '--quiet', 'staged-deleted.txt')
  return changes
}

/** A task with a created worktree of `repository`: a titled task prepares it as soon as the repository is added. */
function worktreeTask(playhouse: Playhouse, title: string, repository: string): { id: string; worktree: string } {
  const id = playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt).id
  const added = playhouse.cli<{ repositoryWorktrees: { worktreePath: string; branchFrom: string; isPending: boolean }[] }>(
    'task', 'repository', 'add', id, '--repo', repository)
  const record = added.repositoryWorktrees[0]
  expect(record.branchFrom).toBe('main')
  expect(record.isPending).toBe(false)
  return { id, worktree: record.worktreePath }
}

async function openTask(page: Page, title: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  }
  await card(page, title).click({ position: { x: 24, y: 20 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  await settleFixturePrompt(page)
}

const value = (page: Page, testID: string) => page.getByTestId(testID).getAttribute('data-accessibility-value')
/** monacoEditorStatus: which editor rendered the diff, and whether it was reused. */
const editorStatus = (page: Page) => value(page, 'workspace-diff-editor-status')
/** renderedDiffValue: the two sides Monaco shows, as the native web view reports them. */
const renderedDiff = (page: Page) => page.getByTestId('workspace-diff-editor')
  .evaluate(element => (element as HTMLElement & { renderedValue?: () => string }).renderedValue?.() ?? '')

async function closeDiff(page: Page) {
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('workspace-diff-overlay')).toHaveCount(0, { timeout: 2_000 })
}

/** Opens a file's diff and waits for Monaco to show it. */
async function openDiff(page: Page, testID: string, path: string) {
  await page.getByTestId(testID).click()
  await expect(page.getByTestId('workspace-diff-overlay')).toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('workspace-diff-title')).toHaveText(path)
  await expect(page.getByTestId('workspace-diff-editor-status')).toHaveText('Side-by-side', { timeout: 20_000 })
}

const GROUPS = 'test_task_workspace_changes_group_staged_and_unstaged_diffs'
// case-contract: test_task_workspace_changes_group_staged_and_unstaged_diffs | The task view lists every file changed from the task branch's recorded base in a Changes section below a collapsed Viewed section, including committed branch changes and current staged, unstaged, and untracked edits, and excluding commits unique to the base branch. Marking a file viewed saves its current contents, stages the file in Git, and adds a Viewed entry that keeps showing the reviewed work from the branch base to that snapshot. Work done after that review is listed again under Changes and diffed against the saved snapshot, so one file can appear in both sections at once; a path with no content in the branch base and no current file is zero net change and is hidden entirely, even with a stale viewed snapshot, rather than showing a ghost entry. Selecting text or JSON files opens a calculated side-by-side diff whose header names the baseline used. Viewed snapshots persist across fresh CLI/XPC connections. Files that aren't current Changes entries, including already-viewed and unknown paths, are rejected by the mark-viewed CLI operation, and the UI offers that action only for Changes entries. Uncommitted filenames are green. Opening one diff after another serves each file's own content from the side-by-side editor the app loads once per session, so a later diff reuses that warm editor instead of starting Monaco again. Diagnostics record inventory and file-read outcomes without logging file contents.
test('test_task_workspace_changes_group_staged_and_unstaged_diffs', async ({ playhouse }) => {
  const changes = changedRepository(playhouse, 'suggested-parent/changes')
  playhouse.cli('task', 'create', '--title', 'Git changes', '--prompt', fixtureTaskPrompt, '--root', changes)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  await openTask(page, 'Git changes')

  await expect(el('unviewed-changes-section')).toBeVisible({ timeout: 10_000 })
  await expect(el('unviewed-changes-title')).toHaveText('Changes')
  await expect(el('viewed-changes-title')).toHaveText('Viewed')
  await expect(el('viewed-changes-section')).toBeVisible()
  const viewedTop = (await el('viewed-changes-section').boundingBox())!.y
  expect(viewedTop, 'The Viewed section sits above Changes.').toBeLessThan((await el('unviewed-changes-section').boundingBox())!.y)
  for (const path of ['shared.txt', 'untracked.txt', 'deleted.txt', 'syntax.json']) await expect(el(`workspace-change-unviewed-${path}`)).toBeVisible()
  await expect(el('mark-viewed-shared.txt')).toBeVisible()
  await expect(el('mark-viewed-deleted.txt')).toBeVisible()
  await expect(el('mark-viewed-stale.txt')).toHaveCount(0)
  await expect(el('workspace-change-unviewed-shared.txt')).toHaveCount(1)

  const taskID = playhouse.taskID('Git changes')
  const listed = inventory(playhouse, taskID)
  expect(listed.unviewed).toHaveLength(7)
  expect(listed.viewed).toHaveLength(0)
  const shared = playhouse.cli('task', 'changes', 'diff', taskID, '--repository', changes, '--path', 'shared.txt', '--group', 'unviewed')
  expect(shared.original).toBe('Shared baseline.\n')
  expect(shared.modified).toBe('Shared working version.\n')
  expect(playhouse.cliFailure('task', 'changes', 'diff', taskID, '--repository', changes, '--path', 'stale.txt', '--group', 'unviewed'))
    .toMatchObject({ status: 3, code: 'not_found' })

  await openDiff(page, 'workspace-change-unviewed-shared.txt', 'shared.txt')
  await expect(el('workspace-diff-source')).toHaveText('suggested-parent/changes · Since branch base')
  const first = await editorStatus(page)
  expect(first?.startsWith('Editor 1 ') && first.endsWith(', showing shared.txt'),
    `The first diff must render in Monaco's first load. The editor reported ‘${first}’.`).toBe(true)
  await attachScreenshot(page, GROUPS, 'The first diff opens in the side-by-side editor')
  await closeDiff(page)

  await el('mark-viewed-shared.txt').click()
  // Marking saves a snapshot and stages the file asynchronously.
  await expect.poll(() => paths(inventory(playhouse, taskID).viewed), { timeout: 10_000, message: 'Marking a file viewed should persist its Viewed entry.' })
    .toContain('shared.txt')
  expect(paths(inventory(playhouse, taskID).unviewed)).not.toContain('shared.txt')
  await el('viewed-changes-section').click()
  await expect(el('workspace-change-viewed-shared.txt')).toBeVisible({ timeout: 10_000 })
  await expect(el('mark-viewed-shared.txt'), 'Viewed entries must not offer the mark-viewed action.').toHaveCount(0)
  write(changes, 'shared.txt', 'Edited after viewing.\n')
  await el('refresh-workspace-changes-button').click()
  await expect(el('workspace-change-unviewed-shared.txt'), 'A later edit should be listed as a change still to review.').toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-viewed-shared.txt'), 'The already-reviewed work should stay listed under Viewed.').toBeVisible()
  await openDiff(page, 'workspace-change-viewed-shared.txt', 'shared.txt')
  await expect(el('workspace-diff-source')).toHaveText('suggested-parent/changes · Since branch base')
  const reviewed = await renderedDiff(page)
  expect(reviewed).toContain('Original:\nShared baseline.\n')
  expect(reviewed, 'The viewed diff must stay at the reviewed snapshot, not follow later edits.').toContain('Modified:\nShared working version.\n')
  await closeDiff(page)
  await openDiff(page, 'workspace-change-unviewed-shared.txt', 'shared.txt')
  await expect(el('workspace-diff-source')).toHaveText('suggested-parent/changes · Since last viewed')
  await expect(el('workspace-diff-highlight-status')).toHaveText('1 change highlighted', { timeout: 10_000 })
  const sinceViewed = await renderedDiff(page)
  expect(sinceViewed).toContain('Original:\nShared working version.\n')
  expect(sinceViewed).toContain('Modified:\nEdited after viewing.\n')
  expect(await value(page, 'workspace-change-unviewed-shared.txt')).toBe('Uncommitted, green')
  expect(await value(page, 'workspace-change-viewed-shared.txt')).toBe('Uncommitted, green')
  await closeDiff(page)
  await attachScreenshot(page, GROUPS, 'A re-edited file is listed under both Viewed and Changes')

  await el('mark-viewed-untracked.txt').click()
  await expect(el('workspace-change-viewed-untracked.txt')).toBeVisible({ timeout: 10_000 })
  expect(git(changes, 'status', '--porcelain', '--', 'untracked.txt').trim(), 'Marking a new file viewed should stage it so later edits are detected.')
    .toBe('A  untracked.txt')
  write(changes, 'untracked.txt', 'Untracked file, edited after viewing.\n')
  await el('refresh-workspace-changes-button').click()
  await expect(el('workspace-change-unviewed-untracked.txt')).toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-viewed-untracked.txt')).toBeVisible()
  await openDiff(page, 'workspace-change-unviewed-untracked.txt', 'untracked.txt')
  const recreatedUntracked = await renderedDiff(page)
  expect(recreatedUntracked).toContain('Original:\nUntracked file.\n')
  expect(recreatedUntracked).toContain('Modified:\nUntracked file, edited after viewing.\n')
  await closeDiff(page)

  await el('mark-viewed-deleted.txt').click()
  // The viewed snapshot is saved asynchronously; recreating the file first would be reviewed too.
  await expect.poll(() => paths(inventory(playhouse, taskID).viewed), { timeout: 10_000 }).toContain('deleted.txt')
  write(changes, 'deleted.txt', 'Recreated after viewing.\n')
  await el('refresh-workspace-changes-button').click()
  await expect(el('workspace-change-unviewed-deleted.txt')).toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-viewed-deleted.txt')).toHaveAttribute('aria-label', 'deleted.txt, deleted, reviewed')
  await expect(el('workspace-change-unviewed-deleted.txt')).toHaveAttribute('aria-label', 'deleted.txt, added, pending')
  await openDiff(page, 'workspace-change-unviewed-deleted.txt', 'deleted.txt')
  expect(await renderedDiff(page)).toContain('Original:\n\nModified:\nRecreated after viewing.\n')
  await closeDiff(page)
  expect(playhouse.cliFailure('task', 'changes', 'mark-viewed', taskID, '--repository', changes, '--path', 'stale.txt'))
    .toMatchObject({ status: 3, code: 'not_found' })

  // A file that never existed in the branch base, created then removed by two separate file
  // operations, nets to zero change once both the creation and the deletion are reviewed.
  write(changes, 'ephemeral.txt', 'Ephemeral content.\n')
  await el('refresh-workspace-changes-button').click()
  await expect(el('mark-viewed-ephemeral.txt')).toBeVisible({ timeout: 10_000 })
  await el('mark-viewed-ephemeral.txt').click()
  await expect(el('workspace-change-viewed-ephemeral.txt')).toBeVisible({ timeout: 10_000 })
  rmSync(join(changes, 'ephemeral.txt'))
  await el('refresh-workspace-changes-button').click()
  await expect(el('workspace-change-unviewed-ephemeral.txt'), 'Deleting a reviewed new file lists the deletion as a change still to review.')
    .toBeVisible({ timeout: 10_000 })
  await el('mark-viewed-ephemeral.txt').click()
  await expect.poll(() => {
    const current = inventory(playhouse, taskID)
    return paths([...current.viewed, ...current.unviewed]).includes('ephemeral.txt')
  }, { timeout: 10_000, message: 'Reviewing the deletion of a never-committed file should leave it out of the persisted inventory.' }).toBe(false)
  await el('refresh-workspace-changes-button').click()
  await expect(el('workspace-change-viewed-ephemeral.txt'), 'A reviewed file with no base content and no current file is zero net change, not a ghost entry.')
    .toHaveCount(0, { timeout: 10_000 })
  await expect(el('workspace-change-unviewed-ephemeral.txt')).toHaveCount(0)
  write(changes, 'ephemeral.txt', 'Reborn content.\n')
  await el('refresh-workspace-changes-button').click()
  await expect(el('workspace-change-unviewed-ephemeral.txt'), 'Recreating the file afterward surfaces it as a fresh change to review.')
    .toBeVisible({ timeout: 10_000 })

  await openDiff(page, 'workspace-change-unviewed-untracked.txt', 'untracked.txt')
  expect(await editorStatus(page), "Reopening a diff must reuse Monaco's first load instead of loading the editor again.")
    .toBe('Editor 1 reused, showing untracked.txt')
  await el('workspace-change-unviewed-syntax.json').click()
  expect(await editorStatus(page), 'The warm editor must stop presenting the previous file as soon as another one is opened.')
    .not.toBe('Editor 1 reused, showing untracked.txt')
  await expect(el('workspace-diff-title')).toHaveText('syntax.json')
  await expect(el('workspace-diff-editor-status')).toHaveText('Side-by-side', { timeout: 10_000 })
  expect(await editorStatus(page), 'Switching files keeps rendering in the same warm editor.').toBe('Editor 1 reused, showing syntax.json')
  expect(await renderedDiff(page), 'The reused editor must show the newly opened file, not the previous diff.')
    .toContain('Modified:\n{"value":"working version"}')
  await expect(el('workspace-diff-highlight-status')).toHaveText('1 change highlighted', { timeout: 10_000 })
  // Monaco's own rows draw the modified side.
  await expect(el('workspace-diff-editor').locator('.view-lines').last()).toContainText('working version')
  await attachScreenshot(page, GROUPS, 'A later diff opens in the already-loaded side-by-side editor')
  await closeDiff(page)

  // A binary file shows the daemon's message instead of an editor, and a large file still
  // renders in the same warm editor with its one change highlighted.
  writeFileSync(join(changes, 'image.bin'), Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x00, 0x01, 0xff, 0xfe, 0x00, 0x00]))
  const large = Array.from({ length: 20_000 }, (_, line) => `Line ${line + 1} of a large file.`)
  large[9_999] = 'Line 10000 edited in the working tree.'
  write(changes, 'large.txt', `${large.join('\n')}\n`)
  await el('refresh-workspace-changes-button').click()
  await expect(el('workspace-change-unviewed-image.bin')).toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-unviewed-large.txt')).toBeVisible({ timeout: 10_000 })
  await el('workspace-change-unviewed-image.bin').click()
  await expect(el('workspace-diff-title')).toHaveText('image.bin', { timeout: 10_000 })
  await expect(el('workspace-diff-unsupported')).toHaveText("This binary or non-UTF-8 file can't be shown as a text diff.", { timeout: 10_000 })
  await expect(el('workspace-diff-editor'), 'A binary file must not be handed to Monaco.').toBeHidden()
  await attachScreenshot(page, GROUPS, 'A binary file explains why it has no text diff')
  await closeDiff(page)
  await openDiff(page, 'workspace-change-unviewed-large.txt', 'large.txt')
  expect(await editorStatus(page), 'A large file renders in the warm editor too.').toBe('Editor 1 reused, showing large.txt')
  const largeDiff = await renderedDiff(page)
  expect(largeDiff, 'A new large file diffs against no content in the branch base.').toContain('Original:\n\nModified:\nLine 1 of a large file.\n')
  expect(largeDiff).toContain('Line 10000 edited in the working tree.\nLine 10001 of a large file.')
  expect(largeDiff.split('\n').length, 'The whole large file reaches the editor.').toBeGreaterThan(20_000)
  await expect(el('workspace-diff-highlight-status')).toHaveText('1 change highlighted', { timeout: 15_000 })
  // Monaco's own rows draw the large file's first lines on the modified side.
  await expect(el('workspace-diff-editor').locator('.view-lines').last()).toContainText('Line 1 of a large file.')
  await attachScreenshot(page, GROUPS, 'A large file renders in the side-by-side editor')
  // The open diff follows the task's changes: once the file has no change left, it says so.
  rmSync(join(changes, 'large.txt'))
  await expect(el('workspace-diff-error'), 'A diff whose file no longer changes says so.').toHaveText('This file no longer has a Git change.', { timeout: 10_000 })
  await closeDiff(page)
  await expect(el('empty-conversation'), 'Closing the diff should reveal the conversation again.').toBeVisible()

  const diagnostics = playhouse.diagnostics()
  expect(diagnostics.some(event => event.event === 'workspace.files.inventory.succeeded' && Number(event.unviewedCount ?? 0) > 0)).toBe(true)
  expect(diagnostics.some(event => event.event === 'workspace.file.read.succeeded')).toBe(true)
  expect(JSON.stringify(diagnostics), 'Diagnostics must not log changed file contents.').not.toContain('Shared working version.')
})

const MARK_ALL = 'test_task_workspace_changes_mark_all_viewed_and_unview'
// case-contract: test_task_workspace_changes_mark_all_viewed_and_unview | The Changes section header offers Mark all as viewed while it lists files: one action saves a viewed snapshot of every current Changes entry and stages each in Git, so Changes empties and every file is listed under Viewed, and the operation reports how many files it marked, zero when nothing is pending. Each Viewed entry offers Mark as unviewed, which drops that file's snapshot without touching the Git index, so its whole change from the branch base is listed under Changes again; unviewing a file that isn't a current Viewed entry, including one already unviewed and an unknown path, is rejected. These results persist across fresh CLI/XPC connections. The Changes section collapses inside the task sidebar, hiding its Viewed and Changes lists while its header and pending count stay visible and the sidebar stays open for other sections; separately, the whole sidebar hides to a narrow rail that still shows how many files are pending. Each collapsed or expanded state is its own global preference, so opening another task keeps it. Once loaded, refreshing a task with no changes keeps its No changes state on screen instead of flashing the loading placeholder.
test('test_task_workspace_changes_mark_all_viewed_and_unview', async ({ playhouse }) => {
  const clean = repository(playhouse, 'clean-changes', { 'tracked.txt': 'Baseline.\n' })
  // This case builds its own changed repository, as the native case does.
  const changes = changedRepository(playhouse, 'review-parent/changes')
  playhouse.cli('task', 'create', '--title', 'Mark all viewed', '--prompt', fixtureTaskPrompt, '--root', changes)
  playhouse.cli('task', 'create', '--title', 'Clean changes', '--prompt', fixtureTaskPrompt, '--root', clean)
  const taskID = playhouse.taskID('Mark all viewed')
  const pending = ['deleted.txt', 'shared.txt', 'staged-deleted.txt', 'staged.txt', 'syntax.json', 'untracked.txt', 'working.txt']

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  await openTask(page, 'Mark all viewed')
  await expect(el('workspace-change-unviewed-shared.txt')).toBeVisible({ timeout: 10_000 })
  await expect(el('mark-all-viewed-button'), 'The Changes header offers Mark all as viewed while it lists files.').toBeVisible()
  await expect(el('mark-unviewed-shared.txt'), 'Changes entries offer mark-viewed, not unview.').toHaveCount(0)
  await attachScreenshot(page, MARK_ALL, 'The Changes header offers Mark all as viewed')

  await el('mark-all-viewed-button').click()
  await expect.poll(() => inventory(playhouse, taskID).unviewed.length, { timeout: 15_000, message: 'Mark all as viewed should leave nothing pending.' }).toBe(0)
  expect(paths(inventory(playhouse, taskID).viewed).sort()).toEqual(pending)
  expect(playhouse.cli('task', 'changes', 'mark-all-viewed', taskID).markedCount, 'Nothing pending marks zero files.').toBe(0)
  expect(git(changes, 'status', '--porcelain', '--', 'untracked.txt').trim(), 'Mark all as viewed should stage each file.').toBe('A  untracked.txt')
  expect(git(changes, 'status', '--porcelain', '--', 'staged-deleted.txt').trim(), 'An already staged deletion is accepted and stays staged.')
    .toBe('D  staged-deleted.txt')
  await expect(el('workspace-change-unviewed-shared.txt')).toHaveCount(0, { timeout: 10_000 })
  await expect(el('mark-all-viewed-button'), 'With nothing pending, the header no longer offers Mark all as viewed.').toHaveCount(0)
  await el('viewed-changes-section').click()
  await expect(el('workspace-change-viewed-shared.txt')).toBeVisible({ timeout: 10_000 })
  for (const path of pending) {
    await expect(el(`workspace-change-viewed-${path}`), `${path} should be listed under Viewed.`).toBeVisible()
    await expect(el(`mark-unviewed-${path}`), 'Each Viewed entry offers Mark as unviewed.').toBeVisible()
  }
  await expect(el('mark-viewed-shared.txt')).toHaveCount(0)
  await attachScreenshot(page, MARK_ALL, 'Every file is listed under Viewed with an unview action')

  await el('mark-unviewed-shared.txt').click()
  await expect(el('workspace-change-unviewed-shared.txt'), 'Unviewing lists the file under Changes again.').toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-viewed-shared.txt')).toHaveCount(0, { timeout: 10_000 })
  await expect(el('mark-viewed-shared.txt')).toBeVisible()
  await expect(el('mark-all-viewed-button')).toBeVisible()
  const afterUnview = inventory(playhouse, taskID)
  expect(paths(afterUnview.unviewed)).toEqual(['shared.txt'])
  expect(afterUnview.unviewed[0].hasViewedSnapshot).toBe(false)
  expect(afterUnview.viewed).toHaveLength(pending.length - 1)
  expect(git(changes, 'status', '--porcelain', '--', 'shared.txt').trim(), 'Unviewing leaves the Git index as it was.').toBe('M  shared.txt')
  await openDiff(page, 'workspace-change-unviewed-shared.txt', 'shared.txt')
  await expect(el('workspace-diff-source')).toHaveText('review-parent/changes · Since branch base')
  await closeDiff(page)
  await attachScreenshot(page, MARK_ALL, 'An unviewed file is listed under Changes again')
  expect(playhouse.cliFailure('task', 'changes', 'mark-unviewed', taskID, '--repository', changes, '--path', 'shared.txt'))
    .toMatchObject({ status: 3, code: 'not_found' })
  expect(playhouse.cliFailure('task', 'changes', 'mark-unviewed', taskID, '--repository', changes, '--path', 'missing.txt'))
    .toMatchObject({ status: 3, code: 'not_found' })

  // The Changes section collapses inside the sidebar, which stays open for other sections.
  const toggle = el('toggle-workspace-changes-section-button')
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await toggle.click()
  await expect(el('workspace-change-unviewed-shared.txt'), 'Collapsing the Changes section hides its lists.').toHaveCount(0, { timeout: 5_000 })
  await expect(el('unviewed-changes-section')).toHaveCount(0)
  await expect(el('viewed-changes-section')).toHaveCount(0)
  await expect(el('task-sidebar'), 'Collapsing the section keeps the sidebar open.').toBeVisible()
  await expect(el('task-sidebar-collapsed')).toHaveCount(0)
  await expect(el('workspace-changes-title')).toHaveText('Changes')
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await expect(el('collapsed-workspace-changes-section-count')).toHaveAttribute('aria-label', 'Changes to review: 1')
  expect((await el('task-sidebar').boundingBox())!.width).toBeGreaterThan(200)
  expect(playhouse.cli('plugin', 'state', '--id', 'changes').state.collapsed, 'The collapsed state is the Changes plugin state.').toBe(true)
  await attachScreenshot(page, MARK_ALL, 'The collapsed Changes section keeps its header and pending count')

  await openTask(page, 'Clean changes')
  await expect(el('workspace-changes-title')).toBeVisible({ timeout: 10_000 })
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await expect(el('workspace-changes-empty'), 'The collapsed section state is global, so another task opens with it collapsed.').toHaveCount(0)
  await expect(el('collapsed-workspace-changes-section-count'), 'A task with nothing pending shows no count.').toHaveCount(0)
  // The chevron's whole frame toggles, not only the drawn glyph at its center.
  const box = (await toggle.boundingBox())!
  await toggle.click({ position: { x: box.width * 0.05, y: box.height / 2 } })
  await expect(el('workspace-changes-empty'), "Clicking the chevron's leading edge expands the section.").toBeVisible({ timeout: 10_000 })
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await toggle.click({ position: { x: box.width * 0.95, y: box.height / 2 } })
  await expect(el('workspace-changes-empty'), "Clicking the chevron's trailing edge collapses the section.").toHaveCount(0, { timeout: 5_000 })
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await el('workspace-changes-title').click()
  await expect(el('workspace-changes-empty'), 'Clicking the section title expands it.').toBeVisible({ timeout: 10_000 })
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Expanded')

  // Every refresh used to swap No changes for the loading placeholder while Git ran.
  await page.evaluate(() => {
    const seen = (window as unknown as { sawLoading: boolean })
    seen.sawLoading = false
    new MutationObserver(() => {
      if (document.querySelector('[data-testid="workspace-changes-loading"]') || !document.querySelector('[data-testid="workspace-changes-empty"]')) seen.sawLoading = true
    }).observe(document.body, { subtree: true, childList: true, attributes: true })
  })
  for (let round = 0; round < 3; round++) {
    await el('refresh-workspace-changes-button').click()
    await page.waitForTimeout(600)
  }
  expect(await page.evaluate(() => (window as unknown as { sawLoading: boolean }).sawLoading),
    'Refreshing a loaded task must keep No changes on screen instead of flashing the loading placeholder.').toBe(false)
  await attachScreenshot(page, MARK_ALL, 'No changes stays on screen across refreshes')

  // Separately, the whole sidebar hides to a narrow rail.
  await el('hide-task-sidebar-button').click()
  await expect(el('task-sidebar-collapsed'), 'The sidebar hides to a narrow rail.').toBeVisible({ timeout: 5_000 })
  await expect(el('workspace-changes-title')).toHaveCount(0)
  await expect(el('collapsed-task-sidebar-count'), 'A task with nothing pending shows no count.').toHaveCount(0)
  expect((await el('task-sidebar-collapsed').boundingBox())!.width).toBeLessThan(60)

  await openTask(page, 'Mark all viewed')
  await expect(el('task-sidebar-collapsed'), 'The hidden sidebar state is global, so another task opens with it hidden.').toBeVisible({ timeout: 10_000 })
  await expect(el('collapsed-task-sidebar-count')).toHaveAttribute('aria-label', 'Changes to review: 1')
  await attachScreenshot(page, MARK_ALL, 'The hidden sidebar keeps the pending count')
  await el('show-task-sidebar-button').click()
  await expect(el('workspace-changes-title')).toBeVisible({ timeout: 10_000 })
  await expect(el('task-sidebar-collapsed')).toHaveCount(0)
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await expect(el('workspace-change-unviewed-shared.txt'), 'Expanding the section in one task expands it everywhere.').toBeVisible({ timeout: 10_000 })

  // The hidden sidebar is a saved preference: a relaunch opens it the same way.
  await el('hide-task-sidebar-button').click()
  await expect(el('task-sidebar-collapsed')).toBeVisible({ timeout: 5_000 })
  await app.close()
  const relaunched = await (await playhouse.launch()).firstWindow()
  await openTask(relaunched, 'Mark all viewed')
  await expect(relaunched.getByTestId('task-sidebar-collapsed'), 'The hidden sidebar persists across launches.').toBeVisible({ timeout: 10_000 })
})

const EXTERNAL = 'test_external_git_edits_and_commit_refresh_workspace_changes'
// case-contract: test_external_git_edits_and_commit_refresh_workspace_changes | A newly created task branch with no branch or worktree changes starts with empty Viewed and Changes sections. External Git commits unique to the task branch and staged, unstaged, or untracked edits update the open task's Changes sidebar automatically; commits unique to the base branch are excluded. Fresh CLI connections report the same per-file inventory. When the base branch's local copy is stale behind its origin remote-tracking branch and the task branch has merged the newer upstream commits, those commits are excluded as well, so the inventory matches the pull request instead of the stale local branch. A local base branch that is ahead of its remote-tracking branch stays the base, so unpushed base commits merged into the task branch are not listed as task changes. While a merge is still open in the task's worktree, its files are held back and the sidebar shows a 'Merge in progress' notice naming the repository instead of the files the merge staged; the CLI reports the repository under mergingRepositories with empty sections, and aborting the merge lists the task's changes again.
test('test_external_git_edits_and_commit_refresh_workspace_changes', async ({ playhouse }) => {
  const source = repository(playhouse, 'external-git', { 'tracked.txt': 'Baseline.\n' })
  const { id: taskID, worktree } = worktreeTask(playhouse, 'External Git', source)

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  await openTask(page, 'External Git')
  await expect(el('workspace-changes-empty')).toBeVisible({ timeout: 10_000 })
  const initial = inventory(playhouse, taskID)
  expect(initial.unviewed).toHaveLength(0)
  expect(initial.viewed).toHaveLength(0)

  write(worktree, 'tracked.txt', 'Branch commit.\n')
  git(worktree, 'add', 'tracked.txt')
  git(worktree, 'commit', '-m', 'Task branch commit')
  write(source, 'base-only.txt', 'Base-only commit.\n')
  git(source, 'add', 'base-only.txt')
  git(source, 'commit', '-m', 'Base-only commit')

  await expect(el('workspace-change-unviewed-tracked.txt')).toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-unviewed-base-only.txt')).toHaveCount(0)
  const branch = inventory(playhouse, taskID).unviewed
  expect(paths(branch)).toEqual(['tracked.txt'])
  expect(branch[0].isUncommitted).toBe(false)
  await expect(el('workspace-change-unviewed-tracked.txt')).toHaveAttribute('data-accessibility-value', 'Committed, primary')

  write(worktree, 'tracked.txt', 'Edited externally.\n')
  write(worktree, 'untracked.txt', 'Untracked external file.\n')
  await expect(el('workspace-change-unviewed-untracked.txt')).toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-unviewed-tracked.txt')).toBeVisible({ timeout: 10_000 })
  const dirty = inventory(playhouse, taskID).unviewed
  expect(paths(dirty)).toEqual(['tracked.txt', 'untracked.txt'])
  expect(dirty.every(entry => entry.isUncommitted)).toBe(true)
  await expect(el('workspace-change-unviewed-tracked.txt')).toHaveAttribute('data-accessibility-value', 'Uncommitted, green', { timeout: 10_000 })

  git(worktree, 'add', 'tracked.txt', 'untracked.txt')
  git(worktree, 'commit', '-m', 'Second task branch commit')
  const committed = inventory(playhouse, taskID).unviewed
  expect(paths(committed)).toEqual(['tracked.txt', 'untracked.txt'])
  expect(committed.every(entry => !entry.isUncommitted)).toBe(true)
  await expect(el('workspace-change-unviewed-tracked.txt')).toHaveAttribute('data-accessibility-value', 'Committed, primary', { timeout: 10_000 })
  expect(paths(committed)).not.toContain('base-only.txt')
  await attachScreenshot(page, EXTERNAL, 'Branch changes exclude base-only commits and retain task commits')

  // Upstream moves ahead of a stale local base branch, and the task branch merges it.
  const origin = join(playhouse.root, 'fixtures', 'external-git-origin.git')
  mkdirSync(origin, { recursive: true })
  git(origin, 'init', '--bare', '--initial-branch=main')
  git(source, 'remote', 'add', 'origin', origin)
  git(source, 'push', 'origin', 'main')
  write(source, 'upstream-only.txt', 'Upstream commit.\n')
  git(source, 'add', 'upstream-only.txt')
  git(source, 'commit', '-m', 'Upstream commit')
  git(source, 'push', 'origin', 'main')
  git(source, 'reset', '--hard', 'HEAD~1')
  git(worktree, 'merge', '--no-edit', 'origin/main')
  // A file written after the merge appears only once the sidebar rescanned the merged branch.
  write(worktree, 'post-merge.txt', 'Written after the merge.\n')
  await expect(el('workspace-change-unviewed-post-merge.txt')).toBeVisible({ timeout: 10_000 })
  expect(paths(inventory(playhouse, taskID).unviewed)).toEqual(['post-merge.txt', 'tracked.txt', 'untracked.txt'])
  await expect(el('workspace-change-unviewed-upstream-only.txt')).toHaveCount(0)

  // A local base branch ahead of origin holds work the task was started from, so it stays the base.
  git(source, 'merge', '--ff-only', 'origin/main')
  write(source, 'local-ahead.txt', 'Local only.\n')
  git(source, 'add', 'local-ahead.txt')
  git(source, 'commit', '-m', 'Unpushed local base commit')
  git(worktree, 'merge', '--no-edit', 'main')
  write(worktree, 'post-ahead.txt', 'Written after the local merge.\n')
  await expect(el('workspace-change-unviewed-post-ahead.txt')).toBeVisible({ timeout: 10_000 })
  const ahead = inventory(playhouse, taskID).unviewed
  expect(paths(ahead)).toEqual(['post-ahead.txt', 'post-merge.txt', 'tracked.txt', 'untracked.txt'])
  await expect(el('workspace-change-unviewed-local-ahead.txt')).toHaveCount(0)
  await expect(el('workspace-change-unviewed-tracked.txt')).toBeVisible()
  await attachScreenshot(page, EXTERNAL, 'Merged upstream commits are excluded when the local base branch is stale')

  // An open merge stages everything the merged branch brings in, so its files are held back.
  const taskRepository = ahead[0].repository
  write(source, 'merging-in.txt', 'Merged with the merge still open.\n')
  git(source, 'add', 'merging-in.txt')
  git(source, 'commit', '-m', 'Base commit merged without committing')
  git(worktree, 'merge', '--no-commit', '--no-ff', 'main')
  const notice = el('workspace-changes-merge-in-progress')
  await expect(notice).toBeVisible({ timeout: 10_000 })
  const label = taskRepository.split('/').filter(Boolean).slice(-2).join('/')
  expect(await notice.getAttribute('aria-label'), 'The merge notice should name the merging repository.').toContain(label)
  await expect(el('workspace-change-unviewed-tracked.txt')).toHaveCount(0)
  await expect(el('workspace-change-unviewed-merging-in.txt')).toHaveCount(0)
  const merging = inventory(playhouse, taskID)
  expect(merging.unviewed).toHaveLength(0)
  expect(merging.viewed).toHaveLength(0)
  expect(merging.mergingRepositories).toEqual([taskRepository])
  await attachScreenshot(page, EXTERNAL, 'An open merge hides the files it staged')

  git(worktree, 'merge', '--abort')
  await expect(el('workspace-change-unviewed-tracked.txt')).toBeVisible({ timeout: 10_000 })
  await expect(notice).toHaveCount(0, { timeout: 10_000 })
  const aborted = inventory(playhouse, taskID)
  expect(aborted.mergingRepositories).toEqual([])
  expect(paths(aborted.unviewed).sort()).toEqual(['post-ahead.txt', 'post-merge.txt', 'tracked.txt', 'untracked.txt'])
})

const OVER_LIMIT = 'test_task_workspace_changes_over_limit_show_notice'
// case-contract: test_task_workspace_changes_over_limit_show_notice | A task whose worktree holds more than 1000 changed files still reports every one of them through fresh CLI connections, while the open task's Changes sidebar shows a 'Too many changes to list' notice naming the count instead of rendering the file list, so the window stays responsive. Bringing the count back under the limit lists the files again.
test('test_task_workspace_changes_over_limit_show_notice', async ({ playhouse }) => {
  const source = repository(playhouse, 'many-changes', { 'tracked.txt': 'Baseline.\n' })
  const { id: taskID, worktree } = worktreeTask(playhouse, 'Many changes', source)
  const generated = join(worktree, 'generated')
  mkdirSync(generated, { recursive: true })
  for (let index = 0; index < 1001; index++) write(generated, `file-${String(index).padStart(4, '0')}.txt`, `Generated ${index}.\n`)

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  await openTask(page, 'Many changes')
  const notice = el('workspace-changes-too-many')
  await expect(notice).toBeVisible({ timeout: 15_000 })
  expect(await notice.getAttribute('aria-label'), 'The notice should name the count.').toContain('1001 changed files')
  await expect(el('workspace-changes-list'), 'The file list must not render over the limit.').toHaveCount(0)
  const listed = inventory(playhouse, taskID)
  expect(listed.unviewed, 'The limit only affects the sidebar; the CLI still reports every file.').toHaveLength(1001)
  expect(listed.viewed).toHaveLength(0)
  await attachScreenshot(page, OVER_LIMIT, 'Over 1000 changed files shows a notice instead of the list')

  rmSync(join(generated, 'file-1000.txt'))
  await expect(el('workspace-changes-list')).toBeVisible({ timeout: 15_000 })
  await expect(notice).toHaveCount(0, { timeout: 10_000 })
  expect(inventory(playhouse, taskID).unviewed).toHaveLength(1000)
  await attachScreenshot(page, OVER_LIMIT, 'At the limit the files are listed again')
})

const PARALLEL = 'test_task_changes_reads_in_parallel_keep_the_daemon_responsive'
// case-contract: test_task_changes_reads_in_parallel_keep_the_daemon_responsive | Four times as many change reads at once as the machine has CPUs, as a window opening several task views together sends, all complete with the same full list of the task's changes across its repositories, and the bridge then still answers other requests at once, so an open task view still gets its list of changes.
test('test_task_changes_reads_in_parallel_keep_the_daemon_responsive', async ({ playhouse }) => {
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // Four repositories make each read several Git runs long, so the reads overlap.
  const changed = repository(playhouse, 'parallel-changes', { 'shared.txt': 'Shared baseline.\n' })
  write(changed, 'shared.txt', 'Shared working version.\n')
  const roots = [changed, playhouse.repository('primary'), playhouse.repository('secondary'), playhouse.repository('alternate')]
  playhouse.cli('task', 'create', '--title', 'Parallel change reads', '--prompt', fixtureTaskPrompt, ...roots.flatMap(root => ['--root', root]))
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await openTask(page, 'Parallel change reads')
  await expect(page.getByTestId('workspace-change-unviewed-shared.txt')).toBeVisible({ timeout: 10_000 })
  const taskID = playhouse.taskID('Parallel change reads')
  const sorted = (result: Inventory) => paths(result.unviewed).sort()
  const expected = sorted(inventory(playhouse, taskID))
  expect(expected).toContain('shared.txt')

  const count = 4 * cpus().length
  const reads = Array.from({ length: count }, () => playhouse.startCLI({}, 'task', 'changes', 'list', taskID))
  const results = await Promise.all(reads.map(read => read.finish(60_000)))
  expect(results.map(result => result.status), `Every one of ${count} parallel change reads completes.`).toEqual(Array(count).fill(0))
  expect(results.map(result => sorted(result.response.result))).toEqual(Array(count).fill(expected))
  // The window's own requests are answered too: reopening the task lists its changes again.
  // openTask goes Back and waits for the board, since Back first saves the composer's draft.
  await openTask(page, 'Parallel change reads')
  await expect(page.getByTestId('workspace-change-unviewed-shared.txt'), 'The window still gets its change list after the parallel reads.')
    .toBeVisible({ timeout: 10_000 })
  expect(playhouse.cli('status')).toBeTruthy()
  await expect(page.getByTestId('conversation-provider-menu')).toHaveAttribute('aria-label', 'Provider: Codex')
  await attachScreenshot(page, PARALLEL, 'Changes still listed after parallel change reads')
  await attachElementScreenshot(page.getByTestId('task-sidebar'), PARALLEL, 'The sidebar lists the change')
})

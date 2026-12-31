import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { isAbsolute, join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, expectTaskIn } from './support/board'
import { git } from './support/git'
import { expect, test, type Playhouse } from './support/playhouse'
import { completeTaskWithFixtureAnswers } from './support/turns'

/**
 * The review sync (PlayhouseUITests+Cases03): a completed turn on a task with a linked pull request
 * commits, merges the remote pull request branch and pushes before Review, blocks the task when it
 * can't, and asks the task's provider to resolve conflicts. The sync lives in the daemon's shared
 * pull request services; the provider only answers the conflict turn, so the Codex fixture, as the
 * native cases use, represents both providers. Every GitHub call goes to the gh fixture.
 */

type Row = Record<string, any>
const fixtureURL = (number: number) => `https://github.com/playhouse-test/fixture/pull/${number}`
const record = (playhouse: Playhouse, id: string): Row => playhouse.cli('task', 'get', id)
const firstWorktree = (playhouse: Playhouse, id: string): Row => record(playhouse, id).repositoryWorktrees[0]
/** runGitOutput: git's output, trimmed. */
const out = (directory: string, ...args: string[]) => git(directory, ...args).trim()
const identity = ['-c', 'user.name=Playhouse Electron Test', '-c', 'user.email=playhouse-electron-test@example.invalid']
/** runGit for a commit in a clone, which has no identity of its own. */
const commit = (directory: string, message: string) => git(directory, ...identity, 'commit', '-m', message)
const actions = (result: Row) => ((result.records ?? []) as Row[]).map(item => item.action)

async function launch(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await page.bringToFront()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

/** The bare origin the native cases add to the primary fixture (runDirectory/<name>.git). */
function addOrigin(playhouse: Playhouse, name: string): string {
  const remote = join(playhouse.dataDirectory, 'fixtures', 'run', `${name}.git`)
  expect(existsSync(remote), 'Each UI case should use a fresh owned bare remote.').toBe(false)
  mkdirSync(remote, { recursive: true })
  git(remote, 'init', '--bare')
  git(playhouse.repository('primary'), 'remote', 'add', 'origin', remote)
  return remote
}

/** A task completed once with the fixture, then given pull request #123 with the window closed. */
async function reviewedTaskWithPullRequest(playhouse: Playhouse, title: string) {
  const primary = playhouse.repository('primary')
  const { app, page } = await launch(playhouse)
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.', '--repo', primary,
    '--merge-target', `${primary}=main`).id as string
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await expect(page.getByTestId(`task-card-${taskID}`)).toBeVisible({ timeout: 10_000 })
  await app.close()
  playhouse.seedTaskPullRequest(taskID, 123, fixtureURL(123))
  return taskID
}

const PUSH = 'test_review_sync_pushes_unpushed_changes_on_completion'
// case-contract: test_review_sync_pushes_unpushed_changes_on_completion | A completed turn outcome on a task with a PR-linked repository and a configured remote commits local work, merges new remote pull request commits, and pushes the branch before the task reaches Review, so the reviewed worktree holds no local-only changes. A linked repository without a publishing remote is left untouched and still reaches Review. When the sync cannot complete, the task moves to Blocked with the sync failure message instead of resting in Review, and a later successful sync pushes the stranded commits and returns the task to Review. While a provider turn holds the task's worktree, the sync command skips it untouched and reports turn-active. A worktree switched off its task branch fails the sync with a message naming both branches and blocks the task, leaving that other branch and the remote untouched; once switched back, a remote commit whose changes the branch already holds is concluded as a merge commit and pushed, the task returns to Review, and the next sync is up-to-date instead of failing on an unfinished merge. A merge Git refuses outright, such as one with unrelated history, blocks the task with Git's own error after the generic merge failure message, and restoring the remote branch heals it back to Review. A clean merge an earlier sync left unfinished on the task branch is concluded as a merge commit and pushed. A task branch deleted on a reachable remote is reported as no-remote-branch and leaves the task in Review.
test('test_review_sync_pushes_unpushed_changes_on_completion', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([123])
  const primary = playhouse.repository('primary')
  const title = 'Review sync push UI'
  const taskID = await reviewedTaskWithPullRequest(playhouse, title)
  const first = firstWorktree(playhouse, taskID)
  const worktree = first.worktreePath as string
  const branch = first.branch as string
  const runDirectory = join(playhouse.dataDirectory, 'fixtures', 'run')
  const remote = addOrigin(playhouse, 'review-sync-push-origin')
  git(worktree, 'push', '--set-upstream', 'origin', branch)

  // A reviewer commit on the remote PR branch the local branch has not seen.
  const clone = join(runDirectory, 'review-sync-push-clone')
  git(runDirectory, 'clone', '--branch', branch, remote, clone)
  writeFileSync(join(clone, 'remote-side.txt'), 'Remote reviewer commit.\n')
  git(clone, 'add', 'remote-side.txt')
  commit(clone, 'Remote PR commit')
  git(clone, 'push', 'origin', branch)
  const reviewerHead = out(remote, 'rev-parse', `refs/heads/${branch}`)

  // Local uncommitted work the completed turn leaves behind.
  writeFileSync(join(worktree, 'local-side.txt'), 'Local turn output.\n')
  let { app, page } = await launch(playhouse)
  await completeTaskWithFixtureAnswers(playhouse, page, taskID, {
    whileHeld: () => {
      // While the provider turn owns the worktree, the sync skips it untouched.
      const skipped = playhouse.cli('task', 'pr', 'sync', taskID)
      expect(skipped.skipped).toBe('turn-active')
      expect(skipped.records).toEqual([])
    }
  })
  await expectTaskIn(page, title, 'Review')
  expect(out(worktree, 'status', '--porcelain', '--untracked-files=all'), 'A reviewed worktree must hold no local-only changes.').toBe('')
  const localHead = out(worktree, 'rev-parse', 'HEAD')
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`)).toBe(localHead)
  expect(localHead, 'The sync should push a merge of the reviewer commit and the local work.').not.toBe(reviewerHead)
  expect(readFileSync(join(worktree, 'remote-side.txt'), 'utf8')).toBe('Remote reviewer commit.\n')
  expect(out(remote, 'show', `refs/heads/${branch}:local-side.txt`)).toBe('Local turn output.')
  await attachScreenshot(page, PUSH, 'review-sync-pushed-before-review')

  // A sync the daemon cannot complete blocks the task instead of resting in Review.
  git(primary, 'remote', 'set-url', 'origin', join(runDirectory, 'missing-remote.git'))
  writeFileSync(join(worktree, 'local-side.txt'), 'Unpushable local change.\n')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID, { expectedFinalStatus: 'Blocked' })
  await expectTaskIn(page, title, 'Blocked')
  const blockedMessage = String(record(playhouse, taskID).statusMessage ?? '')
  expect(blockedMessage).toContain("couldn't sync this task's changes with its pull request")
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), PUSH, 'review-sync-blocked-when-the-push-fails-card')

  // A later successful sync pushes the stranded commit and returns the task to Review.
  git(primary, 'remote', 'set-url', 'origin', remote)
  playhouse.cli('task', 'pr', 'sync', taskID)
  await expectTaskIn(page, title, 'Review')
  expect(record(playhouse, taskID).status).toBe('Review')
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`)).toBe(out(worktree, 'rev-parse', 'HEAD'))

  // A remote commit whose changes the local branch already holds, as after a squash merge.
  git(clone, 'pull', '--ff-only', 'origin', branch)
  for (const repository of [clone, worktree]) {
    writeFileSync(join(repository, 'duplicate-side.txt'), 'Same change on both sides.\n')
    git(repository, 'add', 'duplicate-side.txt')
    commit(repository, `Duplicate change in ${repository.split('/').pop()}`)
  }
  git(clone, 'push', 'origin', branch)
  const duplicateRemoteHead = out(remote, 'rev-parse', `refs/heads/${branch}`)

  // A worktree switched off its task branch is never merged into, committed to, or pushed. The
  // board's pull request read records a branch switched by hand, so the window stays closed while
  // the worktree is off its branch: this step is the sync's own check.
  await app.close()
  git(worktree, 'checkout', '-b', 'agent-side-branch')
  const sideHead = out(worktree, 'rev-parse', 'HEAD')
  const switched = playhouse.cliFailure('task', 'pr', 'sync', taskID)
  expect(switched.status).toBe(1)
  const switchedMessage = switched.message ?? ''
  expect(switchedMessage).toContain("is on branch 'agent-side-branch', not its pull request branch")
  expect(switchedMessage).toContain(`'${branch}'`)
  const switchedRecord = record(playhouse, taskID)
  expect(switchedRecord.status).toBe('Blocked')
  expect(String(switchedRecord.statusMessage ?? '')).toContain('agent-side-branch')
  expect(out(worktree, 'rev-parse', 'HEAD')).toBe(sideHead)
  let mergeHead = out(worktree, 'rev-parse', '--path-format=absolute', '--git-path', 'MERGE_HEAD')
  if (!isAbsolute(mergeHead)) mergeHead = join(worktree, mergeHead)
  expect(existsSync(mergeHead), 'A sync on a switched branch must not start a merge.').toBe(false)
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`)).toBe(duplicateRemoteHead)

  // Back on the task branch, the Blocked card still shows why the sync stopped, and the clean
  // merge is committed and pushed rather than left in progress.
  git(worktree, 'checkout', branch)
  git(worktree, 'branch', '-D', 'agent-side-branch')
  ;({ app, page } = await launch(playhouse))
  await expectTaskIn(page, title, 'Blocked')
  const switchedCardMessage = page.getByTestId(`task-status-message-${taskID}`)
  await expect(switchedCardMessage, 'The Blocked card shows why the sync stopped.').toBeVisible({ timeout: 10_000 })
  await expect(switchedCardMessage).toContainText('agent-side-branch')
  await expect(switchedCardMessage).toContainText('not its pull request branch')
  await attachScreenshot(page, PUSH, 'review-sync-blocked-on-switched-branch')
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), PUSH, 'review-sync-blocked-on-switched-branch-card')
  const mergedSync = playhouse.cli('task', 'pr', 'sync', taskID)
  expect(actions(mergedSync)).toEqual(['merged-and-pushed'])
  await expectTaskIn(page, title, 'Review')
  await expect.poll(async () => {
    const message = page.getByTestId(`task-status-message-${taskID}`)
    return await message.count() === 0 || !(await message.innerText()).includes('agent-side-branch')
  }, { timeout: 10_000, message: 'The healed Review card must not keep the stale branch-switch reason.' }).toBe(true)
  await attachScreenshot(page, PUSH, 'review-sync-healed-after-branch-restored')
  expect(existsSync(mergeHead), 'A merge whose result matches HEAD must still be concluded.').toBe(false)
  const mergedHead = out(worktree, 'rev-parse', 'HEAD')
  expect(out(worktree, 'rev-list', '--parents', '-n', '1', mergedHead).split(' ')).toHaveLength(3)
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`)).toBe(mergedHead)
  expect(actions(playhouse.cli('task', 'pr', 'sync', taskID))).toEqual(['up-to-date'])

  // A fatal merge failure reports Git's own error instead of only a generic message.
  const unrelated = out(clone, ...identity, 'commit-tree', '4b825dc642cb6eb9a060e54bf8d69288fbee4904', '-m', 'Unrelated history')
  git(clone, 'push', '--force', 'origin', `${unrelated}:refs/heads/${branch}`)
  const fatal = playhouse.cliFailure('task', 'pr', 'sync', taskID)
  expect(fatal.status).toBe(1)
  const fatalMessage = fatal.message ?? ''
  expect(fatalMessage.includes("Git couldn't merge the remote task branch.") && fatalMessage.includes('unrelated histories'), fatalMessage).toBe(true)
  await expectTaskIn(page, title, 'Blocked')
  expect(String(record(playhouse, taskID).statusMessage ?? '')).toContain('unrelated histories')
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), PUSH, 'review-sync-blocked-with-gits-own-merge-error-card')
  git(worktree, 'push', '--force', 'origin', `${mergedHead}:refs/heads/${branch}`)
  const restoredSync = playhouse.cli('task', 'pr', 'sync', taskID)
  expect(actions(restoredSync)).toEqual(['up-to-date'])
  expect(restoredSync.status).toBe('Review')

  // A clean merge an earlier sync left unfinished on the task branch is concluded and pushed.
  git(clone, 'pull', '--ff-only', 'origin', branch)
  for (const repository of [clone, worktree]) {
    writeFileSync(join(repository, 'leftover-side.txt'), 'Already merged change.\n')
    git(repository, 'add', 'leftover-side.txt')
    commit(repository, `Leftover change in ${repository.split('/').pop()}`)
  }
  git(clone, 'push', 'origin', branch)
  git(worktree, 'fetch', '--quiet', 'origin', branch)
  git(worktree, 'merge', '--no-commit', '--no-ff', 'FETCH_HEAD')
  expect(existsSync(mergeHead), 'The fixture should leave a clean merge unfinished.').toBe(true)
  const leftoverSync = playhouse.cli('task', 'pr', 'sync', taskID)
  expect(actions(leftoverSync)).toEqual(['pushed'])
  expect(leftoverSync.status).toBe('Review')
  await expectTaskIn(page, title, 'Review')
  expect(existsSync(mergeHead), 'The sync should conclude a merge an earlier sync left unfinished.').toBe(false)
  const leftoverHead = out(worktree, 'rev-parse', 'HEAD')
  expect(out(worktree, 'rev-list', '--parents', '-n', '1', leftoverHead).split(' ')).toHaveLength(3)
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`)).toBe(leftoverHead)

  // A branch deleted on a reachable remote is reported as missing, not as a fetch failure.
  git(remote, 'update-ref', '-d', `refs/heads/${branch}`)
  const deletedSync = playhouse.cli('task', 'pr', 'sync', taskID)
  expect(actions(deletedSync)).toEqual(['no-remote-branch'])
  expect(deletedSync.status).toBe('Review')
  await expectTaskIn(page, title, 'Review')
  await attachScreenshot(page, PUSH, 'review-sync-leaves-a-deleted-remote-branch-in-review')
})

const CONFLICT = 'test_review_sync_resolves_conflicts_with_provider_or_blocks'
// case-contract: test_review_sync_resolves_conflicts_with_provider_or_blocks | When the remote pull request branch conflicts with local task commits, the review sync merges the remote branch and instructs the task's provider to resolve every conflict; if conflicts remain after the provider turn, the sync fails, the task moves to Blocked with the sync failure message, the merge stays in progress for manual resolution, and the remote branch is unchanged. A rerun with the conflicts staged commits the resolution, pushes the merged branch, and returns the task to Review. The board triggers the same sync automatically when a mergeable pull request's remote head diverges from the local head. With the Merge conflict resolution prompt changed in Settings, that provider turn says the merge stopped on conflicts, carries the changed guidance instead of the default, and ends with Playhouse's rule to stage the resolved files without committing or pushing.
test('test_review_sync_resolves_conflicts_with_provider_or_blocks', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([123])
  const title = 'Review sync conflict UI'
  const taskID = await reviewedTaskWithPullRequest(playhouse, title)
  const first = firstWorktree(playhouse, taskID)
  const worktree = first.worktreePath as string
  const branch = first.branch as string
  const runDirectory = join(playhouse.dataDirectory, 'fixtures', 'run')
  const remote = addOrigin(playhouse, 'review-sync-conflict-origin')
  git(worktree, 'push', '--set-upstream', 'origin', branch)
  git(worktree, 'push', 'origin', 'HEAD:refs/heads/pr-123')
  // The window forwards its PLAYHOUSE_E2E_* settings to the daemon's probes.
  playhouse.env.PLAYHOUSE_E2E_GH_REMOTE_REPOSITORY = remote

  // The board pushes a diverged local head automatically, with no conflict action.
  writeFileSync(join(worktree, 'review-sync-local.txt'), 'Local unpushed change.\n')
  git(worktree, 'add', 'review-sync-local.txt')
  git(worktree, 'commit', '-m', 'Local unpushed commit')
  const localHead = out(worktree, 'rev-parse', 'HEAD')
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`)).not.toBe(localHead)
  let { app, page } = await launch(playhouse)
  await expect(page.getByTestId(`task-card-${taskID}`)).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => out(remote, 'rev-parse', `refs/heads/${branch}`), {
    timeout: 30_000, message: 'The board should push the diverged local head automatically.'
  }).toBe(localHead)
  expect(record(playhouse, taskID).status).toBe('Review')
  await expect(page.locator('[data-testid^="task-resolve-pr-conflicts-"]'), 'The card offers no conflict action.').toHaveCount(0)
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), CONFLICT, 'the-board-pushed-the-diverged-head-card')
  git(worktree, 'push', 'origin', 'HEAD:refs/heads/pr-123')
  await app.close()

  // Conflicting local and remote PR commits: the provider turn resolves nothing, so the sync
  // fails closed and the task blocks instead of resting in Review.
  const conflictPath = 'review-sync-conflict.txt'
  writeFileSync(join(worktree, conflictPath), 'base version\n')
  git(worktree, 'add', conflictPath)
  git(worktree, 'commit', '-m', 'Base for sync conflict')
  git(worktree, 'push', 'origin', branch)
  git(worktree, 'push', 'origin', 'HEAD:refs/heads/pr-123')
  const clone = join(runDirectory, 'review-sync-conflict-clone')
  git(runDirectory, 'clone', '--branch', branch, remote, clone)
  writeFileSync(join(clone, conflictPath), 'remote version\n')
  git(clone, 'add', conflictPath)
  commit(clone, 'Remote conflicting commit')
  git(clone, 'push', 'origin', branch)
  git(clone, 'push', 'origin', 'HEAD:refs/heads/pr-123')
  const remoteHead = out(remote, 'rev-parse', `refs/heads/${branch}`)
  writeFileSync(join(worktree, conflictPath), 'local version\n')
  git(worktree, 'add', conflictPath)
  git(worktree, 'commit', '-m', 'Local conflicting commit')
  const conflictGuidance = 'Keep the remote version of every conflicting line and note what the local commit wanted.'
  playhouse.cli('settings', 'set-prompt', 'merge-conflicts', '--text', conflictGuidance)

  ;({ app, page } = await launch(playhouse))
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 30_000, message: 'An unresolvable sync conflict should move the task to Blocked.' }).toBe('Blocked')
  const startsLog = `${executable}.turn-starts`
  const turnPrompts = (existsSync(startsLog) ? readFileSync(startsLog, 'utf8') : '').split('\n').filter(Boolean)
    .flatMap(line => { try { return [String(JSON.parse(line).text ?? '')] } catch { return [] } })
  const resolutionPrompt = turnPrompts.filter(text => text.includes('stopped on conflicts')).at(-1)
  expect(resolutionPrompt, 'The sync should ask the provider to resolve the conflicts.').toBeTruthy()
  expect(resolutionPrompt!, 'The changed conflict prompt reaches the provider.').toContain(conflictGuidance)
  expect(resolutionPrompt!).not.toContain('Preserve the intended changes from both sides')
  expect(resolutionPrompt!.endsWith('Stage the resolved files. Do not commit or push. Report which conflicts you resolved.'), resolutionPrompt).toBe(true)
  await expectTaskIn(page, title, 'Blocked')
  expect(String(record(playhouse, taskID).statusMessage ?? '')).toContain("couldn't sync this task's changes with its pull request")
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`), 'A failed sync must leave the remote branch unchanged.').toBe(remoteHead)
  expect(out(worktree, 'diff', '--name-only', '--diff-filter=U'), 'The merge should stay in progress for manual resolution.').toBe(conflictPath)
  await attachScreenshot(page, CONFLICT, 'an-unresolved-sync-conflict-blocks-the-task')
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), CONFLICT, 'an-unresolved-sync-conflict-blocks-the-task-card')

  // Staging the resolution lets the shared sync command finish the merge, push the merged
  // branch, and return the task to Review.
  writeFileSync(join(worktree, conflictPath), 'resolved local and remote versions\n')
  git(worktree, 'add', conflictPath)
  playhouse.cli('task', 'pr', 'sync', taskID)
  expect(record(playhouse, taskID).status).toBe('Review')
  await expectTaskIn(page, title, 'Review')
  expect(out(remote, 'rev-parse', `refs/heads/${branch}`)).toBe(out(worktree, 'rev-parse', 'HEAD'))
  expect(out(remote, 'show', `refs/heads/${branch}:${conflictPath}`)).toBe('resolved local and remote versions')
  await attachScreenshot(page, CONFLICT, 'the-staged-resolution-is-pushed-and-the-task-returns-to-review')
})

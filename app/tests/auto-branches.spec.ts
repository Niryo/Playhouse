import { randomUUID } from 'node:crypto'
import { existsSync } from 'node:fs'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachScreenshot, card } from './support/board'
import { git } from './support/git'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { repositoryFixture } from './support/repositories'

/**
 * Automatic branches (PlayhouseUITests+Cases02 and +Cases15): pending tasks with the same
 * automatic branch claim it only when their first turn starts, the second one getting the slug
 * plus a short suffix, an existing branch named like the slug never being checked out, and a
 * Claude task naming its branch from the title Claude generates, or from its prompt when Claude
 * returns none. Branch naming and worktree creation are Playhouse's own (the shared worktree
 * preparation); the Codex fixture covers the claims, as the native cases, and the Claude case
 * covers the provider-specific title generation.
 */

type Row = Record<string, any>

async function launch(playhouse: Playhouse, parent: string): Promise<{ app: ElectronApplication; page: Page }> {
  playhouse.cli('settings', 'set-parent', parent)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  return { app, page }
}

const worktrees = (playhouse: Playhouse, taskID: string): Row[] => playhouse.cli('task', 'get', taskID).repositoryWorktrees ?? []
/** The repository's worktrees, as `git worktree list --porcelain` counts them. */
const worktreeCount = (repository: string) => git(repository, 'worktree', 'list', '--porcelain').split('worktree ').length - 1
const answers = ['--answer', 'color=Blue', '--answer', 'token=fixture-secret']

/** clickTaskCardTitle on the card the task's ID names. */
async function openCard(page: Page, taskID: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  }
  const taskCard = page.getByTestId(`task-card-${taskID.toUpperCase()}`)
  await expect(taskCard).toBeVisible({ timeout: 10_000 })
  await taskCard.click({ position: { x: 16, y: 12 } })
  await expect(page.getByTestId('task-view-title')).toBeVisible({ timeout: 10_000 })
}

const CLAIMS = 'test_task_worktree_preparation_serializes_auto_branch_claims'
// case-contract: test_task_worktree_preparation_serializes_auto_branch_claims | Tasks with the same automatic branch choice remain pending without creating a worktree before conversation start. When one task has claimed the generated branch, a send from the other (through the CLI) succeeds with its own suffixed branch and a separate worktree, leaving both tasks started; the opt-in live provider integration sends both turns concurrently and confirms each task gets a distinct branch and worktree.
test('test_task_worktree_preparation_serializes_auto_branch_claims', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const { page } = await launch(playhouse, fixture.parent)
  const existingWorktreeCount = worktreeCount(fixture.primary)
  const title = `Concurrent auto branch ${randomUUID().slice(0, 8).toLowerCase()}`
  const taskIDs = [0, 1].map(() => playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--repo', fixture.primary).id as string)

  const tasks = taskIDs.map(id => playhouse.cli('task', 'get', id))
  expect(tasks.every(task => task.repositoryWorktrees?.[0]?.isPending === true)).toBe(true)
  expect(tasks.every(task => task.repositoryWorktrees?.[0]?.branch === 'auto')).toBe(true)
  expect(tasks.every(task => task.repositoryWorktrees?.[0]?.worktreePath === fixture.primary)).toBe(true)
  expect(tasks.every(task => task.status === 'Backlog')).toBe(true)
  expect(worktreeCount(fixture.primary), 'Same-title pending tasks must not reserve a branch or create worktrees before their first conversation turn.')
    .toBe(existingWorktreeCount)
  for (const taskID of taskIDs) {
    await expect(page.getByTestId(`task-card-${taskID.toUpperCase()}`), 'Pending tasks should remain visible on the board before conversation start.')
      .toBeVisible({ timeout: 10_000 })
  }
  await attachScreenshot(page, CLAIMS, 'two-pending-tasks-with-the-same-automatic-branch')

  // Materialize the first task's generated branch, then start the second: it must get its own
  // suffixed branch and worktree instead of a rejection.
  const [winnerID, loserID] = taskIDs
  playhouse.cli('conversation', 'send', winnerID, '--message', 'Claim the generated branch.', ...answers)
  const claimed = worktrees(playhouse, winnerID)[0]
  expect(claimed.isPending).toBe(false)
  const claimedCount = worktreeCount(fixture.primary)
  expect(claimedCount).toBe(existingWorktreeCount + 1)
  playhouse.cli('conversation', 'send', loserID, '--message', 'Claim the same generated title.', ...answers)
  const started = worktrees(playhouse, loserID)[0]
  expect(started.isPending).toBe(false)
  expect(started.branch).not.toBe(claimed.branch)
  expect(started.worktreePath).not.toBe(claimed.worktreePath)
  expect(worktreeCount(fixture.primary)).toBe(claimedCount + 1)
  await openCard(page, loserID)
  await expect(page.getByTestId('conversation-repository-badge-primary')).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, CLAIMS, 'the-second-task-started-on-its-own-branch')
})

const SUFFIX = 'test_auto_branch_gets_suffix_when_name_is_taken'
// case-contract: test_auto_branch_gets_suffix_when_name_is_taken | Two tasks with the same title and an automatic branch on one repository both start: the first gets the title slug, the second a fresh branch named like the slug plus a hyphen and four lowercase letters or digits, in a different worktree. An existing local branch named like the slug, with no task using it, is never checked out: a new automatic task gets a suffixed fresh branch started from its branch-from. The visible task conversation shows the resolved suffixed branch.
test('test_auto_branch_gets_suffix_when_name_is_taken', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const { page } = await launch(playhouse, fixture.parent)
  const token = randomUUID().slice(0, 8).toLowerCase()
  const title = `Suffix branch ${token}`
  const slug = `suffix-branch-${token}`
  const startTask = (taskTitle: string, branchFrom?: string) => {
    const command = ['task', 'create', '--title', taskTitle, '--prompt', fixtureTaskPrompt, '--repo', fixture.primary]
    if (branchFrom) command.push('--branch-from', `${fixture.primary}=${branchFrom}`)
    const id = playhouse.cli(...command).id as string
    playhouse.cli('conversation', 'send', id, '--message', 'Start this task.', ...answers)
    return { id, record: worktrees(playhouse, id)[0] }
  }
  const isSuffixed = (branch: string, of: string) => new RegExp(`^${of.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}-[a-z0-9]{4}$`).test(branch)

  const first = startTask(title)
  const second = startTask(title)
  expect(first.record.branch).toBe(slug)
  const secondBranch = second.record.branch as string
  expect(isSuffixed(secondBranch, slug), `The second branch should be the slug plus a short suffix: ${secondBranch}`).toBe(true)
  expect(first.record.worktreePath).not.toBe(second.record.worktreePath)

  const staleSlug = `stale-branch-${token}`
  git(fixture.primary, 'branch', staleSlug, 'HEAD')
  const staleCommit = git(fixture.primary, 'rev-parse', staleSlug)
  git(fixture.primary, 'branch', 'branch-source-for-suffix', 'HEAD')
  const third = startTask(`Stale branch ${token}`, 'branch-source-for-suffix')
  const thirdBranch = third.record.branch as string
  expect(isSuffixed(thirdBranch, staleSlug), `An existing branch must not be reused: ${thirdBranch}`).toBe(true)
  expect(third.record.branchFrom).toBe('branch-source-for-suffix')
  expect(git(fixture.primary, 'rev-parse', staleSlug)).toBe(staleCommit)

  await openCard(page, second.id)
  const badge = page.getByTestId('conversation-repository-badge-primary')
  await expect(badge).toBeVisible({ timeout: 10_000 })
  await badge.click()
  const branchValue = page.getByTestId('conversation-repository-branch-value')
  await expect(branchValue).toBeVisible({ timeout: 5_000 })
  await expect(branchValue, "The conversation should show the second task's suffixed branch.").toHaveAttribute('aria-label', secondBranch)
  await attachScreenshot(page, SUFFIX, 'a-task-keeps-its-resolved-branch-when-another-task-already-used-the-slug')
})

const CLAUDE = 'test_claude_auto_branch_uses_generated_title_and_fallback'
// case-contract: test_claude_auto_branch_uses_generated_title_and_fallback | An Untitled Claude task with a pending auto repository branch uses its selected provider to generate the title before worktree creation; the branch and title persist across fresh CLI/XPC reads and the visible task. If Claude title generation returns no title, the prompt becomes the title and branch fallback, and the conversation still starts in that worktree. A fresh `task title` request reproduces the generated title and provider (null when generation yields nothing), and `task reconcile` returns the settled task unchanged.
test('test_claude_auto_branch_uses_generated_title_and_fallback', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  let app: ElectronApplication | undefined
  for (const variant of ['title-success', 'title-failure'] as const) {
    playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture(`claude-fixture-${variant}`)
    // launchApp, then relaunchApp with the second fixture.
    if (app) await app.close()
    const launched = await launch(playhouse, fixture.parent)
    app = launched.app
    const page = launched.page
    const created = playhouse.cli('task', 'create', '--title', 'Untitled task', '--prompt', fixtureTaskPrompt, '--repo', fixture.primary, '--provider', 'claude')
    const taskID = created.id as string
    expect(created.repositoryWorktrees?.[0]?.branch).toBe('auto')
    await openCard(page, taskID)
    await expect(page.getByTestId('task-view-title')).toHaveText('Untitled task')
    const prompt = variant === 'title-success' ? 'Explain the selected Claude task.' : 'Explain Claude fallback title'
    const expectedTitle = variant === 'title-success' ? 'Generated Claude title' : prompt
    const expectedBranch = variant === 'title-success' ? 'generated-claude-title' : 'explain-claude-fallback-title'
    const composer = page.getByTestId('message-composer')
    await expect(composer).toBeVisible({ timeout: 10_000 })
    await composer.click()
    await page.keyboard.type(prompt)
    await page.getByTestId('send-message-button').click()
    await expect.poll(() => {
      const record = playhouse.cli('task', 'get', taskID)
      const worktree = record.repositoryWorktrees?.[0]
      return record.title === expectedTitle && worktree?.branch === expectedBranch && worktree?.isPending === false
    }, { timeout: 20_000, message: "Claude's generated or fallback title should determine the auto branch before the turn." }).toBe(true)
    const record = playhouse.cli('task', 'get', taskID)
    const worktreePath = record.repositoryWorktrees[0].worktreePath as string
    expect(existsSync(worktreePath)).toBe(true)
    git(fixture.primary, 'show-ref', '--verify', '--quiet', `refs/heads/${expectedBranch}`)
    expect(record.savedPrompt).toBe(prompt)
    expect(record.conversationProvider).toBe('claude')
    await expect(page.getByTestId('conversation-scroll-view').getByText(prompt, { exact: true }).first()).toBeVisible({ timeout: 10_000 })
    await expect(page.getByTestId('task-view-title'), 'The open task shows its saved title.').toHaveText(expectedTitle, { timeout: 10_000 })
    // Until Claude's session starts, history reports the prompt as unrecorded instead of as a message.
    await expect.poll(() => (playhouse.cli('conversation', 'history', taskID).messages as Row[])
      .some(message => message.role === 'user' && message.text === prompt), { timeout: 10_000, message: 'History records the prompt as a user message.' }).toBe(true)
    const generated = playhouse.cli('task', 'title', taskID, '--prompt', prompt)
    if (variant === 'title-success') {
      expect(generated.title).toBe(expectedTitle)
      expect(generated.provider).toBe('claude')
    } else {
      expect(generated ?? null, 'A provider that returns no title leaves the caller to fall back.').toBeNull()
    }
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, { timeout: 15_000, message: 'The Claude turn should settle before reconciling.' })
      .not.toBe('In Progress')
    const settled = playhouse.cli('task', 'get', taskID)
    const reconciled = playhouse.cli('task', 'reconcile', taskID)
    expect(reconciled.id).toBe(taskID)
    expect(reconciled.status).toBe(settled.status)
    expect(reconciled.title).toBe(expectedTitle)
    await attachScreenshot(page, CLAUDE, `claude-${variant}-names-the-branch`)
    await page.getByTestId('back-to-board-button').click()
    await expect(card(page, expectedTitle), 'The saved Claude title should appear on the board.').toBeVisible({ timeout: 10_000 })
  }
})

import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { existsSync, mkdirSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { alertNamed, attachElementScreenshot, attachScreenshot, dragToDone } from './support/board'
import { git } from './support/git'
import { activateOtherAppThenReturn } from './support/screen'
import { expect, test, type Playhouse } from './support/playhouse'
import { completeTaskWithFixtureAnswers } from './support/turns'

/**
 * Pull requests and the worktrees that hold them (PlayhouseUITests+Cases35 and 37): autopilot
 * checking out a pull request linked by URL alone, dependents waiting for every pull request of
 * their prerequisite to merge, and a pull request whose worktree folder went missing. Every GitHub
 * call goes to the gh fixture (scripts/fixtures/gh-fixture.sh). Pull requests, autopilot's
 * checkout and dependency starts are owned by the daemon (shared by both providers): the Codex
 * fixture gives the tasks their turns (and the held autopilot fix turns), and the dependency case
 * uses the Claude fixture as natively, so one representative provider covers each.
 */

type Row = Record<string, any>
const record = (playhouse: Playhouse, id: string): Row => playhouse.cli('task', 'get', id)
const worktrees = (playhouse: Playhouse, id: string): Row[] => record(playhouse, id).repositoryWorktrees ?? []
const linkedNumbers = (playhouse: Playhouse, id: string): number[] => ((record(playhouse, id).linkedPullRequests ?? []) as Row[]).map(row => row.number)
const writeState = (playhouse: Playhouse, text: string) => writeFileSync(playhouse.env.PLAYHOUSE_E2E_GH_STATE_PATH!, text)
const readLog = (path: string | undefined) => path && existsSync(path) ? readFileSync(path, 'utf8') : ''
const resolved = (path: string) => { try { return realpathSync(path) } catch { return path } }
const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))
const lastUserMessage = (playhouse: Playhouse, id: string): string =>
  String(((playhouse.cli('conversation', 'history', id).messages ?? []) as Row[]).filter(message => message.role === 'user').at(-1)?.text ?? '')
const events = (playhouse: Playhouse, name: string, taskID: string, fields: Record<string, string> = {}) =>
  playhouse.diagnostics().filter(event => event.event === name && String(event.taskID).toUpperCase() === taskID.toUpperCase()
    && Object.entries(fields).every(([key, value]) => event[key] === value))

/** XCTAssertFalse(waitUntil(…)): the condition stays false for the whole period. */
async function staysFalse(check: () => boolean | Promise<boolean>, ms: number): Promise<boolean> {
  const end = Date.now() + ms
  while (Date.now() < end) {
    if (await check()) return false
    await sleep(250)
  }
  return !(await check())
}

async function launch(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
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
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
}

/** Opens a task through its card's title: the card's centre can be one of its pull request links. */
async function openTask(page: Page, id: string, title: string) {
  if (await page.getByTestId('task-conversation').count() && (await page.getByTestId('task-view-title').textContent())?.trim() === title) return
  await backToBoard(page)
  await page.getByTestId(`task-card-${id}`).click({ position: { x: 24, y: 20 } })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
}


/** frame.insetBy(dx: -1, dy: -1).contains(other) */
async function contains(outer: Locator, inner: Locator): Promise<boolean> {
  const a = await outer.boundingBox(), b = await inner.boundingBox()
  if (!a || !b) return false
  return b.x >= a.x - 1 && b.y >= a.y - 1 && b.x + b.width <= a.x + a.width + 1 && b.y + b.height <= a.y + a.height + 1
}

// The card's pull request mode pill (the pull-request-mode plugin's PillPicker).
const OVER_TITLE = { x: 24, y: 20 }
const pill = (page: Page, taskID: string) => page.getByTestId(`task-pr-mode-${taskID}`)
const option = (page: Page, taskID: string, mode: string) => page.getByTestId(`task-pr-mode-${mode}-${taskID}`)
const pillValue = (page: Page, taskID: string) => pill(page, taskID).getAttribute('data-value', { timeout: 1_000 }).catch(() => null)
const setSavedMode = (playhouse: Playhouse, taskID: string, mode: string | null) =>
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', taskID, '--value', mode === null ? 'null' : JSON.stringify(mode))

/** settledPillOption: the open pill's option once its slide-in has finished. */
async function settledOption(page: Page, taskID: string, mode: string): Promise<Locator> {
  const choice = option(page, taskID, mode)
  await expect(choice, `The open pill should offer ${mode}.`).toBeVisible({ timeout: 5_000 })
  let last = ''
  await expect.poll(async () => {
    const frame = JSON.stringify(await choice.boundingBox())
    const settled = frame === last
    last = frame
    return settled
  }, { timeout: 5_000, intervals: [100], message: `The pill's ${mode} option should finish sliding in.` }).toBe(true)
  return choice
}

/** selectPullRequestMode: opens the card's pill, chooses `mode` and waits for it to fold back onto it. */
async function selectMode(page: Page, taskID: string, mode: string) {
  const closed = pill(page, taskID)
  await expect(closed, 'The task card should show its PR mode pill.').toBeAttached({ timeout: 5_000 })
  await page.getByTestId(`task-card-${taskID}`).hover({ position: OVER_TITLE })
  await closed.click()
  await (await settledOption(page, taskID, mode)).click()
  await expect.poll(() => pillValue(page, taskID), { timeout: 5_000, message: `The pill should fold back onto ${mode}.` }).toBe(mode)
}

/** makeGitHubRemote: a bare repository standing in for GitHub, main and each branch one commit ahead of it. */
function gitHubRemote(playhouse: Playhouse, name: string, branches: string[]): string {
  const seed = join(playhouse.dataDirectory, `${name}-seed`)
  mkdirSync(seed, { recursive: true })
  const identity = ['-c', 'user.email=playhouse-ui-test@example.invalid', '-c', 'user.name=Playhouse UI Test']
  git(seed, 'init', '-q', '--initial-branch=main')
  writeFileSync(join(seed, 'README.md'), `${name} baseline.\n`)
  git(seed, 'add', 'README.md')
  git(seed, ...identity, 'commit', '-q', '-m', 'Baseline')
  for (const branch of branches) {
    git(seed, 'checkout', '-q', '-b', branch, 'main')
    writeFileSync(join(seed, `${branch}.txt`), `${branch} change.\n`)
    git(seed, 'add', `${branch}.txt`)
    git(seed, ...identity, 'commit', '-q', '-m', `Work on ${branch}`)
  }
  git(seed, 'checkout', '-q', 'main')
  const bare = join(playhouse.dataDirectory, `${name}.git`)
  git(playhouse.dataDirectory, 'clone', '-q', '--bare', seed, bare)
  return bare
}

/** cloneAsGitHub: origin reads as GitHub while fetches and pushes go to the bare repository. */
function cloneAsGitHub(playhouse: Playhouse, bare: string, destination: string, repository: string) {
  git(playhouse.dataDirectory, 'clone', '-q', bare, destination)
  git(destination, 'remote', 'set-url', 'origin', `https://github.com/${repository}.git`)
  git(destination, 'config', `url.${bare}.insteadOf`, `https://github.com/${repository}.git`)
}

const LINK_ONLY = 'test_task_pr_autopilot_checks_out_link_only_pull_request'
// case-contract: test_task_pr_autopilot_checks_out_link_only_pull_request | When autopilot must change a red pull request linked by URL alone, it finds the pull request's repository among those under the repository suggestions folder by its origin, or clones it there with `gh repo clone`, adds a task worktree that checks out the pull request's existing head branch as origin has it (no new branch, so pushes update the pull request), moves the pull request onto that worktree, and sends its fix turn naming the pull request, with the worktree among the task's workspace roots. A link-only pull request whose head lives in a fork is not checked out: the pass reports stalled, the task moves to Waiting Response with a reason naming the fork, and the pull request stays linked by URL with that problem, which `task pr status` reports and the task header's status message shows; a repository the clone can't reach does the same with GitHub's error. A green link-only pull request beside a red one, even a fork's, stays linked by URL and doesn't stop the fix. A merged link-only pull request shows merged and autopilot leaves it alone. The task card shows the mode picker for an open URL-linked pull request both without a worktree and alongside a merged PR on a worktree. Choosing Green in Review clones the missing repository and runs the fix turn when checkout succeeds, and reports the clone error when it fails. A URL-linked pull request shows as #N on the card, the same as a pull request on a worktree, and in the task header as a repository chip that shows its GitHub repository's name, `autopilot`, as text before #N, also beside a worktree's chip. Beside the merged worktree pull request, the two open URL-linked ones don't fit on the card, so all three move into the popover of its "3 PRs" button, the open ones first and the merged one last, while the mode picker stays on the card.
test('test_task_pr_autopilot_checks_out_link_only_pull_request', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const detectLog = playhouse.env.PLAYHOUSE_E2E_GH_DETECT_LOG
  const holdRelease = `${executable}.hold-release`, turnActive = `${executable}.turn-active`, turnRelease = `${executable}.turn-release`
  const suggestions = join(playhouse.dataDirectory, 'suggestions')
  mkdirSync(suggestions, { recursive: true })
  const clonedRemote = gitHubRemote(playhouse, 'autopilot-remote', ['pr-741'])
  const localRemote = gitHubRemote(playhouse, 'existing-remote', ['pr-744'])
  const existing = join(suggestions, 'existing-clone')
  cloneAsGitHub(playhouse, localRemote, existing, 'playhouse-test/existing')
  // launchApp(defaultParent: suggestions): the repository suggestions folder autopilot looks in and clones into.
  playhouse.cli('settings', 'set-parent', suggestions)
  const { page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const title = 'Autopilot link-only UI'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.').id as string
  try {
    await completeTaskWithFixtureAnswers(playhouse, page, taskID)
    await openTask(page, taskID, title)
    const link = ['task', 'pr', 'link', taskID, '--url']
    const autopilot = (): Row => playhouse.cli('task', 'pr', 'autopilot', taskID)
    const clones = () => readLog(detectLog).split('\n').filter(line => line.startsWith('clone\t'))

    /** Runs one autopilot pass whose fix turn the fixture holds, checks the task while it runs, then completes the turn. */
    const heldAutopilotPass = async (fromPill: boolean, whileHeld: () => Promise<void> | void) => {
      writeFileSync(holdRelease, '')
      try {
        if (fromPill) {
          await backToBoard(page)
          await pill(page, taskID).scrollIntoViewIfNeeded()
          await selectMode(page, taskID, 'autopilot')
        }
        const running = fromPill ? undefined : playhouse.startCLI({}, 'task', 'pr', 'autopilot', taskID)
        await expect.poll(() => existsSync(turnActive), { timeout: 60_000, message: 'Autopilot should send a fix turn.' }).toBe(true)
        if (fromPill) {
          setSavedMode(playhouse, taskID, null)
          await openTask(page, taskID, title)
        }
        await whileHeld()
        playhouse.cli('task', 'outcome', taskID, 'completed')
        writeFileSync(turnRelease, 'Release the fixture turn.\n')
        const result = running ? await running.finish(60_000) : undefined
        await expect.poll(() => existsSync(turnActive), { timeout: 10_000 }).toBe(false)
        if (fromPill) {
          await expect.poll(() => events(playhouse, 'plugin.pull_request_mode.followed', taskID, { trigger: 'mode', action: 'fixed' }).length,
            { timeout: 30_000, message: 'The Green mode pass finishes.' }).toBeGreaterThan(0)
        } else {
          expect(result?.response?.result?.action).toBe('fixed')
        }
      } finally {
        rmSync(holdRelease, { force: true })
      }
    }

    // A merged link-only pull request is shown merged and left alone.
    writeState(playhouse, 'head.finished=743\n743=merged\n')
    const mergedURL = 'https://github.com/playhouse-test/autopilot/pull/743'
    const mergedTask = playhouse.cli(...link, mergedURL)
    expect(mergedTask.linkedPullRequests?.[0]?.isPullRequestMerged).toBe(true)
    expect(autopilot().action).toBe('merged')
    expect(worktrees(playhouse, taskID), 'A merged pull request is never checked out.').toHaveLength(0)
    const mergedLink = el('task-header-pr-link-743')
    await expect(mergedLink).toBeVisible({ timeout: 10_000 })
    await expect(mergedLink, 'The header shows the link-only pull request merged.').toHaveAttribute('data-accessibility-value', 'merged', { timeout: 10_000 })
    await attachElementScreenshot(mergedLink, LINK_ONLY, 'a-merged-link-only-pull-request-in-the-header')
    playhouse.cli('task', 'pr', 'unlink', taskID, '--url', mergedURL)

    // A fork's head branch is in another repository: autopilot doesn't check it out.
    writeState(playhouse, 'head.fork-feature=742\n742.fork=true\n742.checks=failure\n')
    const forkURL = 'https://github.com/playhouse-test/autopilot/pull/742'
    expect(playhouse.cli(...link, forkURL).linkedPullRequests?.[0]?.isCrossRepository).toBe(true)
    const stalled = autopilot()
    expect(stalled.action).toBe('stalled')
    expect(String(stalled.reason ?? '')).toContain('fork')
    const stalledTask = record(playhouse, taskID)
    expect(stalledTask.status).toBe('Waiting Response')
    expect(worktrees(playhouse, taskID)).toHaveLength(0)
    expect(String(stalledTask.linkedPullRequests?.[0]?.autopilotProblem ?? ''), 'The problem is recorded on the pull request.').toContain('fork')
    expect(String((playhouse.cli('task', 'pr', 'status', taskID) as Row[])[0]?.problem ?? '')).toContain('fork')
    expect(clones()).toEqual([])
    const statusMessage = el('task-status-message')
    await expect(statusMessage, 'The task header shows why autopilot stopped.').toContainText('fork', { timeout: 15_000 })
    await attachScreenshot(page, LINK_ONLY, 'autopilot-stops-at-a-forks-pull-request-and-says-why')
    await attachElementScreenshot(statusMessage, LINK_ONLY, 'the-headers-reason-names-the-fork')
    playhouse.cli('task', 'pr', 'unlink', taskID, '--url', forkURL)

    // A repository the clone can't reach stalls the same way, with GitHub's error.
    const clonedURL = 'https://github.com/playhouse-test/autopilot/pull/741'
    const states = `head.pr-741=741\n741.checks=failure\n741.base=main\n741.remote=${clonedRemote}\n`
    writeState(playhouse, states)
    await completeTaskWithFixtureAnswers(playhouse, page, taskID)
    playhouse.cli(...link, clonedURL)
    await openTask(page, taskID, title)
    const headerLink = el('task-header-pr-link-741')
    await expect(headerLink).toBeVisible({ timeout: 10_000 })
    await expect(headerLink).toHaveAttribute('aria-label', 'Pull request #741')
    await expect(el('task-header-pr-repository-autopilot'), "The header names the pull request's repository.").toHaveText('autopilot')
    expect(await contains(el('task-header-pr-chip-autopilot'), headerLink)).toBe(true)
    await attachScreenshot(page, LINK_ONLY, 'url-linked-pull-request-in-the-header')
    await attachElementScreenshot(el('task-header-pr-chip-autopilot'), LINK_ONLY, 'url-linked-pr-chip-in-the-header')
    await backToBoard(page)
    const cardLink = el(`task-pr-link-${taskID}-741`)
    await expect(cardLink).toBeVisible({ timeout: 10_000 })
    await expect(cardLink).toHaveAttribute('aria-label', '#741')
    await pill(page, taskID).scrollIntoViewIfNeeded()
    await attachScreenshot(page, LINK_ONLY, 'url-linked-pull-request-and-its-mode-picker-on-the-card')
    await attachElementScreenshot(el(`task-card-${taskID}`), LINK_ONLY, 'url-linked-pr-and-mode-picker-on-the-card')
    await selectMode(page, taskID, 'autopilot')
    await expect.poll(() => record(playhouse, taskID).status, { timeout: 20_000 }).toBe('Waiting Response')
    expect(String(record(playhouse, taskID).statusMessage ?? '')).toContain('Could not resolve to a Repository')
    setSavedMode(playhouse, taskID, null)
    await openTask(page, taskID, title)
    expect(linkedNumbers(playhouse, taskID), 'It stays linked by URL.').toEqual([741])
    expect(existsSync(join(suggestions, 'autopilot'))).toBe(false)

    // With access, autopilot clones the repository into the suggestions folder and checks out
    // the pull request's existing branch before its fix turn.
    const cloneLine = `clone.playhouse-test/autopilot=${clonedRemote}\n`
    writeState(playhouse, states + cloneLine)
    await completeTaskWithFixtureAnswers(playhouse, page, taskID)
    const clone = join(suggestions, 'autopilot')
    let during: Row = {}
    await heldAutopilotPass(true, async () => {
      during = record(playhouse, taskID)
      writeState(playhouse, states.replace('741.checks=failure', '741.checks=pending') + cloneLine)
      // The pull request now sits in the cloned worktree's chip.
      const chip = el('conversation-repository-chip-autopilot')
      await expect(chip).toBeVisible({ timeout: 15_000 })
      const heldLink = el('task-header-pr-link-741')
      await expect(heldLink).toBeVisible({ timeout: 10_000 })
      await expect.poll(() => contains(chip, heldLink), { timeout: 10_000, message: "The pull request moved into the cloned worktree's chip." }).toBe(true)
      await attachScreenshot(page, LINK_ONLY, 'autopilot-checked-out-the-link-only-pull-request-and-is-fixing-it')
      await attachElementScreenshot(chip, LINK_ONLY, 'the-cloned-worktrees-chip-links-the-pull-request')
    })
    expect(existsSync(join(clone, '.git')), 'The missing repository is cloned into the suggestions folder.').toBe(true)
    const cloned = clones().map(line => line.split('\t'))
    // The unreachable attempt before it is logged too, at the same destination.
    expect(cloned.map(fields => fields[1])).toEqual(['playhouse-test/autopilot', 'playhouse-test/autopilot'])
    expect(cloned.map(fields => resolved(fields[2]))).toEqual([resolved(clone), resolved(clone)])
    expect(during.status).toBe('In Progress')
    expect((during.linkedPullRequests ?? []).length, 'The pull request moved onto the worktree.').toBe(0)
    const moved = (during.repositoryWorktrees as Row[])[0]
    expect(resolved(moved.repositoryPath)).toBe(resolved(clone))
    expect(moved.branch).toBe('pr-741')
    expect(moved.pullRequestNumber).toBe(741)
    expect(moved.mergeTarget).toBe('main')
    const worktreePath = moved.worktreePath as string
    expect((during.workspaceRoots ?? []).map((root: string) => playhouse.stored(root))).toContain(playhouse.stored(worktreePath))
    expect(git(worktreePath, 'branch', '--show-current').trim(), 'The existing branch is checked out, not a new one.').toBe('pr-741')
    expect(git(worktreePath, 'rev-parse', 'HEAD').trim()).toBe(git(clonedRemote, 'rev-parse', 'refs/heads/pr-741').trim())
    expect(git(worktreePath, 'rev-parse', '--abbrev-ref', '@{upstream}').trim()).toBe('origin/pr-741')
    const prompt = lastUserMessage(playhouse, taskID)
    expect(prompt.startsWith('Playhouse autopilot:'), prompt).toBe(true)
    expect(prompt).toContain('#741')

    // A repository already under the suggestions folder is found by its origin, not cloned.
    writeState(playhouse, states.replace('741.checks=failure', '741=merged') + cloneLine
      + `head.pr-744=744\n744.checks=failure\n744.remote=${localRemote}\nhead.fork-green=745\n745.fork=true\n745.checks=success\n`)
    playhouse.cli(...link, 'https://github.com/playhouse-test/existing/pull/744')
    // A green fork's pull request beside it is left linked by URL and doesn't stop the fix.
    playhouse.cli(...link, 'https://github.com/playhouse-test/autopilot/pull/745')
    playhouse.cli('task', 'pr', 'status', taskID)
    // Beside the worktree's chip, each URL-linked pull request names its GitHub repository.
    await openTask(page, taskID, title)
    const existingName = el('task-header-pr-repository-existing')
    await expect(existingName).toBeVisible({ timeout: 10_000 })
    await expect(el('task-header-pr-repository-autopilot')).toBeVisible({ timeout: 10_000 })
    await expect(existingName, "GitHub's name, not the local folder's.").toHaveText('existing')
    await expect(el('task-header-pr-repository-autopilot')).toHaveText('autopilot')
    for (const [repository, number] of [['existing', 744], ['autopilot', 745]] as const) {
      expect(await contains(el(`task-header-pr-chip-${repository}`), el(`task-header-pr-link-${number}`)), "Each repository's chip holds its own pull request.").toBe(true)
    }
    await expect(el('conversation-repository-chip-autopilot')).toBeVisible()
    await attachElementScreenshot(el('conversation-header'), LINK_ONLY, 'header-with-a-worktree-chip-and-url-linked-pr-chips')
    await backToBoard(page)
    // Two open URL-linked PRs and the merged one don't fit on the card: all three move into its list.
    const listButton = el(`task-pr-list-button-${taskID}`)
    await expect(listButton).toHaveAttribute('data-accessibility-value', 'all', { timeout: 20_000 })
    await expect(listButton).toHaveAttribute('aria-label', '3 PRs. Show pull requests')
    await expect(el(`task-pr-link-${taskID}-741`), 'The merged PR leaves the card for the list.').toHaveCount(0)
    await pill(page, taskID).scrollIntoViewIfNeeded()
    await expect(pill(page, taskID)).toBeVisible()
    await attachScreenshot(page, LINK_ONLY, 'mode-picker-stays-visible-beside-the-list-of-a-merged-worktree-pr-and-open-url-linked-prs')
    await attachElementScreenshot(el(`task-card-${taskID}`), LINK_ONLY, 'mode-picker-on-a-mixed-pr-card')
    await listButton.click()
    const mergedListed = el(`task-pr-link-${taskID}-741`)
    await expect(mergedListed).toHaveAttribute('data-accessibility-value', 'merged', { timeout: 10_000 })
    const listedOrder: number[] = []
    for (const number of [744, 745, 741]) listedOrder.push((await el(`task-pr-link-${taskID}-${number}`).boundingBox())!.y)
    expect(listedOrder, `The open URL-linked PRs come first, the merged one last: ${listedOrder}`).toEqual([...listedOrder].sort((a, b) => a - b))
    await attachElementScreenshot(el(`task-pr-list-${taskID}`), LINK_ONLY, 'the-cards-list-open-url-linked-prs-above-the-merged-one')
    await page.keyboard.press('Escape')
    await expect(mergedListed, 'Escape closes the list.').toHaveCount(0, { timeout: 5_000 })
    await openTask(page, taskID, title)
    await heldAutopilotPass(false, () => {})
    expect(clones(), "The repository found locally isn't cloned.").toHaveLength(2)
    const second = worktrees(playhouse, taskID).find(row => row.pullRequestNumber === 744)!
    expect(second).toBeTruthy()
    expect(resolved(second.repositoryPath)).toBe(resolved(existing))
    expect(second.branch).toBe('pr-744')
    expect(linkedNumbers(playhouse, taskID), "The green fork's pull request stays linked by URL.").toEqual([745])
  } finally {
    writeFileSync(turnRelease, 'Release the fixture turn.\n')
    rmSync(holdRelease, { force: true })
  }
})

/** The saved description a dependent task starts with (PlayhouseUITests.dependentTaskPrompt). */
const dependentTaskPrompt = 'Start the next step.'
const settledAfterTurn = ['Review', 'Waiting Response']

const DEPENDENCIES = 'test_task_dependencies_start_after_all_pull_requests_merge'
// case-contract: test_task_dependencies_start_after_all_pull_requests_merge | A task waits in Backlog while any linked pull request on its prerequisite remains unmerged, even after another pull request has merged. Refreshing the final merge starts the dependent exactly once with its saved description and persists its dependency claim while the prerequisite stays in Review. The board refresh shows the green checkmark on the prerequisite and the dependent leaves Backlog without clicking the checkmark. Done satisfies dependencies even with open or closed PRs. Confirming Done closes open PRs independently of one task.done event and a single dependent start.
test('test_task_dependencies_start_after_all_pull_requests_merge', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.ghFixture([])
  const claude = playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui-merge-dependency')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME = '1'
  const heads = 'head.first=731\nhead.second=732\nhead.abandoned=733\n733.closed=true\n'
  writeState(playhouse, heads)
  const primary = playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  const { app, page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const createClaudeTask = (title: string) => playhouse.cli<{ id: string }>(
    'task', 'create', '--title', title, '--prompt', dependentTaskPrompt, '--root', primary, '--provider', 'claude').id
  const prerequisite = createClaudeTask('Merge prerequisite')
  const dependent = createClaudeTask('After merge')
  playhouse.cli('task', 'pr', 'link', prerequisite, '--url', 'https://github.com/playhouse-test/linked/pull/731')
  playhouse.cli('task', 'repository', 'add-worktree', prerequisite, '--repo', primary, '--branch', 'second')
  const linked = playhouse.cli('task', 'pr', 'link', prerequisite, '--repo', primary, '--url', 'https://github.com/playhouse-test/fixture/pull/732')
  expect(linked.repositoryWorktrees?.[0]?.pullRequestNumber).toBe(732)
  playhouse.cli('task', 'dependency', 'add', dependent, '--on', prerequisite)
  playhouse.seedTaskStatus('Review', [prerequisite])

  const checkmark = el(`task-complete-merged-pr-${prerequisite}`)
  const dependentCard = el('column-backlog').getByTestId(`task-card-${dependent}`)
  await expect(dependentCard).toBeVisible({ timeout: 10_000 })
  const refresh = async (first: string, second: string) => {
    writeState(playhouse, heads + `731=${first}\n732=${second}\n`)
    await activateOtherAppThenReturn(app)
  }

  await refresh('merged', 'unmerged')
  const merged = el(`task-pr-link-${prerequisite}-731`)
  // A refresh within the probe cooldown is held until it ends, then runs.
  await expect(merged).toHaveAttribute('data-accessibility-value', 'merged', { timeout: 15_000 })
  await expect(checkmark).toHaveCount(0)
  expect(record(playhouse, dependent).status).toBe('Backlog')
  expect(playhouse.claudePrompts(claude)).toEqual([])
  await attachScreenshot(page, DEPENDENCIES, 'dependent-waits-while-a-pull-request-remains-open')

  await refresh('merged', 'merged')
  await expect(checkmark).toBeVisible({ timeout: 20_000 })
  await expect.poll(() => settledAfterTurn.includes(record(playhouse, dependent).status), { timeout: 60_000 }).toBe(true)
  await expect(dependentCard).toHaveCount(0, { timeout: 10_000 })
  expect(record(playhouse, prerequisite).status).toBe('Review')
  expect(record(playhouse, dependent).dependenciesMetAt).toBeTruthy()
  await attachScreenshot(page, DEPENDENCIES, 'green-checkmark-with-the-dependent-out-of-backlog')
  await attachElementScreenshot(el(`task-card-${prerequisite}`), DEPENDENCIES, 'prerequisite-card-with-all-pull-requests-merged')
  playhouse.cli('task', 'pr', 'status', prerequisite)
  expect(playhouse.claudePrompts(claude)).toEqual([dependentTaskPrompt])

  const abandoned = createClaudeTask('Abandoned prerequisite')
  const stillWaiting = createClaudeTask('Wait for abandoned prerequisite')
  const config = join(playhouse.root, 'done-monitor.json')
  writeFileSync(config, JSON.stringify({
    name: 'Done monitor', workingDirectory: dirname(primary), intervalSeconds: 60,
    action: { kind: 'script', text: '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Done"' }, stopCondition: { kind: 'script', text: 'exit 1' },
    eventTrigger: { name: 'task.done', fields: { taskID: abandoned } }
  }))
  const monitor = playhouse.cli('monitor', 'create', '--config', config).id
  writeState(playhouse, heads + '731=merged\nhead.open=734\n')
  for (const number of [731, 733, 734]) playhouse.cli('task', 'pr', 'link', abandoned, '--url', `https://github.com/playhouse-test/linked/pull/${number}`)
  playhouse.cli('task', 'dependency', 'add', stillWaiting, '--on', abandoned)
  playhouse.seedTaskStatus('Review', [abandoned])
  // The board shows the prerequisite where it was moved, with both of its links: a Backlog card
  // already holds them, unseen until the pointer is over it.
  const review = el('column-review')
  await expect(review.getByTestId(`task-card-${abandoned}`)).toBeVisible({ timeout: 10_000 })
  await el(`task-pr-list-button-${abandoned}`).click()
  await expect(el(`task-pr-link-${abandoned}-731`)).toBeVisible()
  const closed = el(`task-pr-link-${abandoned}-733`)
  await expect(closed).toBeVisible()
  await expect(closed).toHaveAttribute('data-accessibility-value', 'closed', { timeout: 15_000 })
  await expect(el(`task-complete-merged-pr-${abandoned}`)).toHaveCount(0)
  expect(playhouse.cli('task', 'dependency', 'list', stillWaiting).waiting).toBe(true)
  await attachScreenshot(page, DEPENDENCIES, 'closed-unmerged-pull-request-keeps-the-dependent-waiting')
  await page.keyboard.press('Escape')
  await expect(closed).toHaveCount(0)
  await dragToDone(page, review.getByTestId(`task-card-${abandoned}`))
  const confirm = alertNamed(page, 'This task has an unmerged pull request')
  await expect(confirm).toContainText('close all open linked pull requests')
  await attachElementScreenshot(confirm, DEPENDENCIES, 'confirm-close-on-done')
  await confirm.getByRole('button', { name: 'Mark Done Anyway' }).click()
  await expect.poll(() => record(playhouse, abandoned).status).toBe('Done')
  await expect.poll(() => playhouse.cli('task', 'get', abandoned).linkedPullRequests
    .find((pr: { number: number }) => pr.number === 734)?.isPullRequestClosed).toBe(true)
  await expect.poll(() => settledAfterTurn.includes(record(playhouse, stillWaiting).status), { timeout: 60000 }).toBe(true)
  playhouse.cli('task', 'move', abandoned, 'Done')
  playhouse.cli('schedule', 'tick')
  await expect.poll(() => playhouse.cli('monitor', 'history', monitor).length).toBe(1)
  expect(playhouse.claudePrompts(claude)).toEqual([dependentTaskPrompt, dependentTaskPrompt])
})

const MISSING = 'test_task_pr_status_survives_missing_worktree'
// case-contract: test_task_pr_status_survives_missing_worktree | A task in Review whose linked pull request's worktree folder vanishes while a probe reads from it, whose worktree Git later lost track of, and whose worktree folder was then deleted by hand, still reads its pull request: a probe that loses its folder midway is retried once from the repository, `task pr status` runs GitHub CLI from the repository instead of the broken or missing folder and returns the pull request with the worktree's path, and once the pull request merged the task moves to Done. In the window the card keeps its pull request link and no pull request alert appears when the folder vanishes during a probe or is missing; when every probe fails the same way, the alert shows once and a later probe that fails the same way doesn't show it again.
test('test_task_pr_status_survives_missing_worktree', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const cooldown = Number(playhouse.env.PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS) * 1_000
  const callCount = () => readLog(playhouse.env.PLAYHOUSE_E2E_GH_CALL_LOG).split('\n').filter(Boolean).length
  const primary = playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  const { app, page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const taskID = playhouse.cli('task', 'create', '--title', 'Missing worktree PR UI', '--prompt', 'Fixture task description.', '--repo', primary).id as string
  setSavedMode(playhouse, taskID, 'manual')
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  const first = worktrees(playhouse, taskID)[0]
  const worktree = first.worktreePath as string
  const branch = first.branch as string
  const url = 'https://github.com/playhouse-test/fixture/pull/641'
  writeState(playhouse, `head.${branch}=641\n`)
  playhouse.cli('task', 'pr', 'link', taskID, '--worktree', worktree, '--url', url)
  const link = el(`task-pr-link-${taskID}-641`)
  await expect(link).toBeVisible({ timeout: 20_000 })
  const alert = page.getByRole('alertdialog')
  const probeAgain = async (message: string) => {
    const before = callCount()
    await sleep(cooldown + 200)
    await activateOtherAppThenReturn(app)
    await expect.poll(callCount, { timeout: 15_000, message }).toBeGreaterThan(before)
  }
  const noAlertFor = (ms: number) => staysFalse(async () => await alert.count() > 0, ms)

  // The folder vanishes while a probe reads from it.
  writeState(playhouse, `head.${branch}=641\n641.hide-folder=${worktree}\n`)
  await probeAgain('Regaining focus probes the pull request while its folder vanishes.')
  await expect.poll(() => existsSync(worktree), { timeout: 10_000, message: 'The folder vanished during the probe.' }).toBe(false)
  expect(await noAlertFor(3_000), "A worktree folder that vanishes during the probe doesn't fail it.").toBe(true)
  await expect(link, 'The card keeps its pull request link.').toBeVisible()
  renameSync(`${worktree}.hidden`, worktree)
  writeState(playhouse, `head.${branch}=641\n`)

  // Git loses track of the worktree, then its folder is deleted by hand (orphanWorktree).
  const admin = git(worktree, 'rev-parse', '--git-dir').trim()
  rmSync(admin, { recursive: true, force: true })
  expect(readFileSync(join(worktree, '.git'), 'utf8'), 'The worktree still points at its admin entry.').toContain(`worktrees/${admin.split('/').pop()}`)
  expect(existsSync(admin), 'Git can no longer read the orphaned worktree.').toBe(false)
  rmSync(worktree, { recursive: true, force: true })
  await probeAgain('Regaining focus probes the pull request of the missing worktree.')
  expect(await noAlertFor(3_000), "A missing worktree folder doesn't fail the pull request probe.").toBe(true)
  await expect(link, 'The card keeps its pull request link.').toBeVisible()
  await expect(link, "The probe still reads the pull request's checks.").toHaveAttribute('data-accessibility-value', 'green', { timeout: 10_000 })
  await link.scrollIntoViewIfNeeded()
  await attachScreenshot(page, MISSING, 'the-card-keeps-its-pull-request-after-the-worktree-folder-was-deleted')
  await attachElementScreenshot(el(`task-card-${taskID}`), MISSING, 'the-cards-pull-request-link-with-its-worktree-folder-gone')
  const status = playhouse.cli('task', 'pr', 'status', taskID) as Row[]
  expect(status.map(item => item.number)).toEqual([641])
  expect(status[0]?.worktreePath).toBe(worktree)

  // A probe that keeps failing the same way alerts once.
  writeState(playhouse, `head.${branch}=641\n641.checks=unknown-state\n`)
  await probeAgain('Regaining focus probes again.')
  const failure = alertNamed(page, 'Pull request operation failed')
  await expect(alert, 'A failing probe raises the alert.').toBeVisible({ timeout: 10_000 })
  await expect(failure).toBeVisible()
  await attachScreenshot(page, MISSING, 'a-failing-probe-raises-the-alert-once')
  await failure.getByRole('button', { name: 'OK' }).click()
  await expect(alert).toHaveCount(0, { timeout: 5_000 })
  await probeAgain('Regaining focus probes once more.')
  expect(await noAlertFor(3_000), "The same failure on a later probe doesn't raise the alert again.").toBe(true)

  writeState(playhouse, `head.${branch}=641\n641=merged\n`)
  await probeAgain('Regaining focus reads the merged pull request.')
  const card = el(`task-card-${taskID}`)
  await card.scrollIntoViewIfNeeded()
  await dragToDone(page, card)
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 15_000, message: 'The merge is confirmed without the worktree folder and the task moves to Done.' }).toBe('Done')
  await expect(alertNamed(page, "Couldn't move task to Done")).toHaveCount(0)
  await expect(alert).toHaveCount(0)
})

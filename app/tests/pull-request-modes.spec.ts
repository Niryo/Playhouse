import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { activateOtherAppThenReturn } from './support/screen'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { alertNamed, attachElementScreenshot, attachScreenshot, card, expectTaskIn } from './support/board'
import { decodePNG, inkColor } from './support/pixels'
import { git } from './support/git'
import { closeMonitors, openMonitors } from './support/monitorsPage'
import { expect, test, type Playhouse } from './support/playhouse'
import { pluginText } from './support/plugins'
import { completeTaskWithFixtureAnswers } from './support/turns'
import { settleFixturePrompt } from './support/transcript'

/** Where to hover a card: over its title, clear of the mode pill and the controls on its rows. */
const OVER_TITLE = { x: 24, y: 20 }

/**
 * Pull request modes, PR creation and renewing merged work (PlayhouseUITests+Cases04, 05 and 37):
 * the card's mode pill (the pull-request-mode plugin's PillPicker), the create button, linked pull
 * request numbers and the merged check, and the task header's repository chips. The mode and its
 * passes live in the daemon's PullRequestModeService, shared by both providers, so one
 * representative provider (the Codex fixture, as the native cases) covers them; the preset case's
 * dependent uses the Claude fixture as natively. Each turn is sent from the task's composer and its
 * questions are answered in the question form while the fixture holds the turn, as natively.
 */

type Event = Record<string, any>
type Worktree = { worktreePath: string; branch: string; repositoryPath: string; pullRequestNumber?: number; isPullRequestMerged?: boolean;
  branchFrom?: string; mergeTarget?: string }
type TaskRecord = { id: string; title: string; status: string; statusMessage?: string; repositoryWorktrees?: Worktree[]; pastRepositoryWorktrees?: Worktree[];
  linkedPullRequests?: { number: number }[]; totalInProgressSeconds?: number; dependenciesMetAt?: string; [key: string]: unknown }

const record = (playhouse: Playhouse, id: string) => playhouse.cli<TaskRecord>('task', 'get', id)
const worktrees = (playhouse: Playhouse, id: string) => record(playhouse, id).repositoryWorktrees ?? []
const pastNumbers = (task: TaskRecord) => (task.pastRepositoryWorktrees ?? []).map(item => item.pullRequestNumber).filter(number => number !== undefined)
/** pullRequestMode: the mode the pull-request-mode plugin keeps for a task, or undefined for Manual. */
const savedMode = (playhouse: Playhouse, taskID: string) =>
  playhouse.cli<{ state?: { [key: string]: unknown } }>('plugin', 'state', '--id', 'pull-request-mode').state?.[taskID] as string | undefined
/** setPullRequestMode: writes the plugin's state for a task, as its pill does; null clears it. */
const setSavedMode = (playhouse: Playhouse, taskID: string, mode: string | null) =>
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', taskID, '--value', mode === null ? 'null' : JSON.stringify(mode))
const pluginState = (playhouse: Playhouse, id: string) => playhouse.cli<{ state?: { [key: string]: any } }>('plugin', 'state', '--id', id).state ?? {}
const createTask = (playhouse: Playhouse, title: string, ...args: string[]) =>
  playhouse.cli<TaskRecord>('task', 'create', '--title', title, '--prompt', 'Fixture task description.', ...args).id

/** The daemon's diagnostics named `name` for a task (compared without case, as Linux may print it lower case). */
const events = (playhouse: Playhouse, name: string, taskID: string, fields: { [key: string]: string } = {}): Event[] =>
  playhouse.diagnostics().filter(event => event.event === name && String(event.taskID).toUpperCase() === taskID.toUpperCase()
    && Object.entries(fields).every(([key, value]) => event[key] === value))
const countEvents = (playhouse: Playhouse, name: string) => playhouse.diagnostics().filter(event => event.event === name).length

const ghFile = (playhouse: Playhouse, key: string) => playhouse.env[key]!
const readText = (path: string) => existsSync(path) ? readFileSync(path, 'utf8') : ''
/** The pull requests gh pr create opened, by number, from the fixture's create log. */
const createdNumbers = (playhouse: Playhouse) => readText(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_CREATE_LOG')).split('\n')
  .filter(line => line.startsWith('created\t')).map(line => line.split('\t').pop()!)
const merges = (playhouse: Playhouse) => readText(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_CREATE_LOG')).split('\n').filter(line => line.startsWith('merge'))
const writeState = (playhouse: Playhouse, text: string) => writeFileSync(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_STATE_PATH'), text)
const editState = (playhouse: Playhouse, from: string, to: string) => {
  const path = ghFile(playhouse, 'PLAYHOUSE_E2E_GH_STATE_PATH')
  writeFileSync(path, readFileSync(path, 'utf8').replace(from, to))
}

const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))
/** XCTAssertFalse(waitUntil(…)): the condition stays false for the whole period. */
async function staysFalse(check: () => boolean, ms: number): Promise<boolean> {
  const end = Date.now() + ms
  while (Date.now() < end) {
    if (check()) return false
    await sleep(250)
  }
  return !check()
}
const sameFile = (a: string, b: string) => realpathSync(a) === realpathSync(b)

/** A bare remote for a task worktree, with main pushed and an uncommitted change, so the branch can be published. */
function publishable(playhouse: Playhouse, worktree: string, name: string, change: string) {
  const remote = join(playhouse.dataDirectory, name, 'repository-0.git')
  expect(existsSync(remote), 'Each case should start with an isolated bare remote fixture.').toBe(false)
  mkdirSync(remote, { recursive: true })
  git(remote, 'init', '--bare')
  git(worktree, 'remote', 'add', 'origin', remote)
  git(worktree, 'push', 'origin', 'main')
  // GitHub rejects a pull request whose branch has no commits.
  writeFileSync(join(worktree, 'task-change.txt'), change)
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


async function launch(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  return { app, page }
}

async function openTask(page: Page, title: string) {
  await backToBoard(page)
  await card(page, title).click()
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
  await settleFixturePrompt(page)
}

async function backToBoard(page: Page) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
}

const pill = (page: Page, taskID: string) => page.getByTestId(`task-pr-mode-${taskID}`)
const option = (page: Page, taskID: string, mode: string) => page.getByTestId(`task-pr-mode-${mode}-${taskID}`)
/** The closed pill's mode (PillPicker shows the selected option's value). */
const pillValue = (page: Page, taskID: string) => pill(page, taskID).getAttribute('data-value', { timeout: 1_000 }).catch(() => null)

/** Whether an element is laid out but not presented: under an aria-hidden or fully transparent ancestor (a Backlog card's unhovered plugins). */
const concealed = (locator: Locator) => locator.evaluate(element => {
  for (let node: Element | null = element; node; node = node.parentElement) {
    if (node.getAttribute('aria-hidden') === 'true' || getComputedStyle(node).opacity === '0') return true
  }
  return false
})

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
  // A Backlog card shows its pill only while the pointer is over the card.
  await page.getByTestId(`task-card-${taskID}`).hover({ position: OVER_TITLE })
  await closed.click()
  await (await settledOption(page, taskID, mode)).click()
  await expect.poll(() => pillValue(page, taskID), { timeout: 5_000, message: `The pill should fold back onto ${mode}.` }).toBe(mode)
}

/** assertPullRequestNumberColor: merged is drawn purple, open green. */
async function expectNumberColor(link: Locator, state: 'merged' | 'open') {
  const ink = inkColor(decodePNG(await link.screenshot({ scale: 'css', animations: 'disabled' })))
  expect(ink, "The pull request's number is drawn in a colour.").toBeTruthy()
  const [r, g, b] = ink!
  if (state === 'merged') expect(r > g && b > g, `A merged pull request's number is purple: ${ink}`).toBe(true)
  else expect(g > r + 0.1 && g > b + 0.1, `An open pull request's number is green: ${ink}`).toBe(true)
}

const box = async (locator: Locator) => (await locator.boundingBox())!
const contains = (outer: { x: number; y: number; width: number; height: number }, inner: { x: number; y: number; width: number; height: number }) =>
  inner.x >= outer.x - 1 && inner.y >= outer.y - 1 && inner.x + inner.width <= outer.x + outer.width + 1 && inner.y + inner.height <= outer.y + outer.height + 1

const AUTO = 'test_task_auto_pr_toggle_creates_pull_request_on_review'
// case-contract: test_task_auto_pr_toggle_creates_pull_request_on_review | A working-state task card (In Progress, Blocked, or Waiting Response) with no linked pull request shows the pull-request-mode plugin's compact mode pill, and no manual PR button yet, closed on its current mode and defaulting to Manual; clicking it slides out Manual, PR, Green, and Merge, and choosing one selects it and folds the pill back onto it. The pill stays beside linked pull requests so autopilot and merge remain switchable, and beside the manual PR button of a task in Review with no pull request. The mode is the plugin's own state keyed by task id, not a property of the task: a new task has no saved mode and is in Manual mode, choosing Manual clears the saved mode, every other choice (PR included) is saved and reflected across a fresh read, and a saved value no mode knows reads as Manual. When a turn completes in PR mode, the plugin creates the task's pull request on the way to Review with no user click, exactly once. Choosing Merge for that task in Review is a change the plugin acts on at once: it merges the green pull request with no other command, and the task stays in Review. In Manual mode, a new task's default, the task reaches Review with no pull request, and the existing manual PR button, shown beside the mode pill on Manual, still creates it afterward unchanged. Every new task starts in Manual mode, whatever mode another task was left in. Creating a pull request with --if-needed for an unknown task is rejected. A task saved before the mode was the plugin's keeps its old Manual, Green, or Merge choice: the bridge imports it once into the plugin's state at its next request (a mode already chosen in the plugin wins, and PR imports nothing), and its card's pill shows it. In the same request, once, each task saved while PR was the default that still has no mode of its own gets PR saved as its own, so existing tasks keep opening their pull request on Review and their pill shows PR; a task created afterward still starts in Manual. Once the task has run and left In Progress, its board card keeps the total running time after its date (the task record's totalInProgressSeconds is above zero, and a task that never ran reports zero).
test('test_task_auto_pr_toggle_creates_pull_request_on_review', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary')
  const secondary = playhouse.repository('secondary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  let { app, page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const taskID = createTask(playhouse, 'Auto PR toggle UI', '--repo', primary, '--merge-target', `${primary}=main`)
  const taskCard = () => el(`task-card-${taskID}`)
  await expect(taskCard()).toBeVisible({ timeout: 5_000 })
  // A Backlog task in a repository shows the pill while hovered, so its mode can be preset; no create button yet.
  await taskCard().hover({ position: OVER_TITLE })
  await expect.poll(() => pillValue(page, taskID), { timeout: 5_000, message: 'A Backlog task in a repository shows the mode pill on Manual.' }).toBe('manual')
  expect(await concealed(pill(page, taskID)), 'The hovered Backlog card presents its pill.').toBe(false)
  await expect(el(`task-create-pr-${taskID}`), 'A Backlog task has no manual PR button yet.').toHaveCount(0)

  await completeTaskWithFixtureAnswers(playhouse, page, taskID, {
    whileHeld: async () => {
      await backToBoard(page)
      const closed = pill(page, taskID)
      await expect(closed, 'An in-progress task with no linked PR should show the PR mode pill.').toBeVisible({ timeout: 5_000 })
      await expect(el(`task-create-pr-${taskID}`), 'The mode pill replaces the manual PR button while the task is in progress.').toHaveCount(0)
      expect((await box(closed)).height, 'The closed pill should keep a comfortable hit target.').toBeGreaterThanOrEqual(30)
      const duration = el(`task-working-duration-${taskID}`)
      await expect(duration).toBeVisible({ timeout: 5_000 })
      const durationBox = await box(duration)
      expect((await box(closed)).y, 'The mode pill should sit below the working-duration time row.').toBeGreaterThanOrEqual(durationBox.y + durationBox.height)
      // The time grows as it ticks ("9s" to "10s"); a stale layout kept the narrower width and truncated it.
      const first = await duration.innerText()
      if (first.length < 3) {
        await expect.poll(async () => (await duration.innerText()).length, { timeout: 15_000, message: `The working time should grow as it ticks, from ${first}.` })
          .toBeGreaterThan(first.length)
      } else if (first.endsWith('s')) {
        await expect.poll(() => duration.innerText(), { timeout: 4_000, message: `The working time should tick from ${first}.` }).not.toBe(first)
      }
      await expect.poll(() => duration.evaluate(element => element.scrollWidth <= element.clientWidth + 1), {
        timeout: 3_000, message: `The working time, grown from ${first}, should keep its full width.`
      }).toBe(true)
      expect(await pillValue(page, taskID), 'The closed pill shows the current mode, defaulting to Manual.').toBe('manual')
      await expect(option(page, taskID, 'merge'), 'A closed pill shows only the current mode.').toHaveCount(0)
      expect(record(playhouse, taskID).pullRequestMode, "The mode is the plugin's state, not a property of the task.").toBeUndefined()
      expect(savedMode(playhouse, taskID), 'A new task has no saved mode, so it is in Manual mode.').toBeUndefined()
      await attachScreenshot(page, AUTO, 'working-task-shows-the-closed-mode-pill-on-manual')
      await attachElementScreenshot(taskCard(), AUTO, 'closed-mode-pill-on-manual-the-default-card')

      await closed.click()
      for (const mode of ['manual', 'pr', 'autopilot', 'merge']) {
        const choice = option(page, taskID, mode)
        await expect(choice, `The open pill should offer ${mode}.`).toBeVisible({ timeout: 5_000 })
        expect((await box(choice)).height, 'Each mode should keep a comfortable hit target.').toBeGreaterThanOrEqual(30)
      }
      await expect(option(page, taskID, 'manual'), 'The current mode is the selected option.').toHaveAttribute('data-state', 'checked')
      await settledOption(page, taskID, 'merge')
      await attachScreenshot(page, AUTO, 'clicking-the-pill-slides-out-manual-pr-green-and-merge')
      await attachElementScreenshot(taskCard(), AUTO, 'the-open-pill-offers-manual-pr-green-and-merge-card')
      // Choosing the current mode again just folds the pill.
      await (await settledOption(page, taskID, 'manual')).click()
      await expect.poll(async () => await pillValue(page, taskID) === 'manual' && await option(page, taskID, 'merge').count() === 0,
        { timeout: 5_000, message: 'Choosing the current mode should fold the pill.' }).toBe(true)
      expect(savedMode(playhouse, taskID), 'Choosing the current mode saves nothing.').toBeUndefined()

      await closed.click()
      await (await settledOption(page, taskID, 'autopilot')).click()
      await expect.poll(() => savedMode(playhouse, taskID), { timeout: 5_000, message: "Choosing Green should persist immediately in the plugin's state." }).toBe('autopilot')
      await expect.poll(async () => await pillValue(page, taskID) === 'autopilot' && await option(page, taskID, 'merge').count() === 0,
        { timeout: 5_000, message: 'Choosing a mode should fold the pill back onto it.' }).toBe(true)
      await attachScreenshot(page, AUTO, 'choosing-green-folds-the-pill-back-onto-green')
      await selectMode(page, taskID, 'manual')
      // Manual is the default, so choosing it clears the saved mode.
      await expect.poll(() => savedMode(playhouse, taskID), { timeout: 5_000, message: 'Choosing Manual should clear the saved mode immediately.' }).toBeUndefined()
      // PR is no longer the default, so choosing it is saved.
      await selectMode(page, taskID, 'pr')
      await expect.poll(() => savedMode(playhouse, taskID), { timeout: 5_000, message: "Choosing PR should persist immediately in the plugin's state." }).toBe('pr')
      // A saved value no mode knows reads as the default: the pill moves from PR to Manual.
      setSavedMode(playhouse, taskID, 'sometimes')
      await expect.poll(() => pillValue(page, taskID), { timeout: 5_000, message: 'An unknown saved mode reads as Manual.' }).toBe('manual')
      await selectMode(page, taskID, 'pr')
      await expect.poll(() => savedMode(playhouse, taskID), { timeout: 5_000, message: 'Choosing PR again saves it over the unknown value.' }).toBe('pr')
      await attachScreenshot(page, AUTO, 'choosing-pr-in-the-mode-control-persists')
      await attachElementScreenshot(taskCard(), AUTO, 'closed-mode-pill-on-pr-chosen-card')

      publishable(playhouse, worktrees(playhouse, taskID)[0].worktreePath, 'auto-pr-remotes', 'Auto PR task change.\n')
    }
  })
  await expect.poll(() => worktrees(playhouse, taskID)[0]?.pullRequestNumber, {
    timeout: 15_000, message: 'Auto PR should create the pull request itself once the task reaches Review.'
  }).toBeDefined()
  await backToBoard(page)
  await expect(el(`task-pr-link-${taskID}-501`), 'The auto-created PR number should appear on the card without the user clicking the PR button.').toBeVisible({ timeout: 10_000 })
  await expect(pill(page, taskID), 'The mode pill stays beside the linked PR so autopilot and merge remain switchable.').toBeVisible()
  expect(await pillValue(page, taskID)).toBe('pr')
  expect(createdNumbers(playhouse), 'The pull request is created exactly once.').toEqual(['501'])
  expect(record(playhouse, taskID).totalInProgressSeconds ?? 0, 'A task that left In Progress keeps the time it ran.').toBeGreaterThan(0)
  const createdTime = el(`task-created-time-${taskID}`)
  expect(await createdTime.innerText(), 'The card keeps the task\'s total running time after it leaves In Progress.').toContain(' total')
  await attachElementScreenshot(taskCard(), AUTO, 'card-keeps-its-total-running-time-in-review')
  await attachScreenshot(page, AUTO, 'auto-pr-created-the-pull-request-automatically-once-the-task-reached-review')
  await attachElementScreenshot(taskCard(), AUTO, 'auto-pr-created-the-pull-request-automatically-once-the-task-reached-review-card')

  // Choosing Merge for a task in Review is a change the plugin acts on at once: it follows the
  // green pull request and merges it, with no other click.
  writeState(playhouse, '501=unmerged\n501.checks=success\n501.threads=0\n')
  await selectMode(page, taskID, 'merge')
  await expect(el(`task-complete-merged-pr-${taskID}`), 'Choosing Merge in Review merges the green pull request.').toBeVisible({ timeout: 20_000 })
  expect(record(playhouse, taskID).status, 'Merging leaves the task in Review.').toBe('Review')
  await attachScreenshot(page, AUTO, 'choosing-merge-in-review-merged-the-green-pull-request')
  await attachElementScreenshot(taskCard(), AUTO, 'choosing-merge-in-review-merged-the-green-pull-request-card')

  const defaultPR = createTask(playhouse, 'Default PR mode UI', '--root', primary)
  expect(savedMode(playhouse, defaultPR), 'A new task should start in Manual mode.').toBeUndefined()
  setSavedMode(playhouse, defaultPR, 'pr')
  const afterOn = createTask(playhouse, 'Default PR mode after on UI', '--root', primary)
  expect(savedMode(playhouse, afterOn), 'A task created after switching another task to PR should still start in Manual mode.').toBeUndefined()
  expect(savedMode(playhouse, defaultPR)).toBe('pr')

  const manualID = createTask(playhouse, 'Manual PR toggle UI', '--repo', secondary, '--merge-target', `${secondary}=main`)
  // A new task, with no mode chosen, is in Manual mode.
  expect(savedMode(playhouse, manualID)).toBeUndefined()
  expect(playhouse.cliFailure('task', 'pr', 'create', '00000000-0000-0000-0000-000000000000', '--if-needed').code).toBe('not_found')
  await completeTaskWithFixtureAnswers(playhouse, page, manualID)
  await backToBoard(page)
  expect(record(playhouse, manualID).status).toBe('Review')
  expect(worktrees(playhouse, manualID)[0]?.pullRequestNumber, 'In Manual mode, the default, reaching Review must not create a pull request by itself.').toBeUndefined()
  await expect.poll(() => events(playhouse, 'plugin.pull_request_mode.review', manualID, { mode: 'manual' }).length, {
    timeout: 15_000, message: 'A new task reaches Review in Manual mode.'
  }).toBeGreaterThan(0)
  const manualButton = el(`task-create-pr-${manualID}`)
  await expect(manualButton, 'Auto PR off must leave the existing manual PR button in place.').toBeVisible({ timeout: 5_000 })
  const manualPill = pill(page, manualID)
  await expect(manualPill, 'The mode pill stays beside the manual PR button in Review.').toBeVisible({ timeout: 5_000 })
  expect(await pillValue(page, manualID), "The pill beside the PR button shows the task's Manual mode.").toBe('manual')
  const pillBox = await box(manualPill), buttonBox = await box(manualButton)
  expect(pillBox.y < buttonBox.y + buttonBox.height && buttonBox.y < pillBox.y + pillBox.height,
    `The pill and the PR button share the card's bottom row: ${JSON.stringify(pillBox)} vs ${JSON.stringify(buttonBox)}`).toBe(true)
  publishable(playhouse, worktrees(playhouse, manualID)[0].worktreePath, 'manual-pr-remotes', 'Manual PR task change.\n')
  await manualButton.scrollIntoViewIfNeeded()
  await attachScreenshot(page, AUTO, 'review-card-shows-the-manual-pr-button-beside-the-mode-pill')
  await attachElementScreenshot(el(`task-card-${manualID}`), AUTO, 'manual-pr-button-beside-the-mode-pill-card')
  await manualButton.click()
  await expect(el(`task-pr-link-${manualID}-502`), 'The manual PR flow must still work unchanged when Auto PR stays off.').toBeVisible({ timeout: 10_000 })

  // A task saved before the mode was the plugin's kept Merge in its own columns: the bridge
  // imports it once into the plugin's state at its next request, and the card's pill shows it.
  const legacyID = createTask(playhouse, 'Legacy PR mode UI', '--repo', primary)
  // A task saved while PR was the default, with no mode of its own, keeps PR.
  const pinnedID = createTask(playhouse, 'Pre-Manual default UI', '--repo', primary)
  expect(savedMode(playhouse, pinnedID)).toBeUndefined()
  await app.close()
  const seeded = spawnSync('python3', ['-I', '-c', `
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as database:
    print(database.execute("UPDATE board_tasks SET pullRequestAutopilot = 1, pullRequestAutoMerge = 1, statusRawValue = 'In Progress' WHERE title = 'Legacy PR mode UI'").rowcount)
    print(database.execute("UPDATE board_tasks SET statusRawValue = 'In Progress' WHERE title = 'Pre-Manual default UI'").rowcount)
`, join(playhouse.dataDirectory, 'Playhouse-v3.sqlite')], { encoding: 'utf8' })
  expect(seeded.status, seeded.stderr).toBe(0)
  expect(seeded.stdout.trim().split('\n'), 'Seed the legacy Merge columns of the real task row, and start both tasks so their cards show the pill.').toEqual(['1', '1'])
  // Forget the import, and keeping PR for existing tasks, the way the CLI case does: an external
  // delete that the daemon, which already holds this profile's path-named preferences, reads at its
  // next request. A first launch since Manual became the default runs both.
  const importsBefore = countEvents(playhouse, 'plugin.pull_request_mode.imported')
  const pinsBefore = countEvents(playhouse, 'plugin.pull_request_mode.pinned')
  forgetPreferences(playhouse, ['legacyPullRequestModesImported', 'existingTaskPullRequestModesPinned'])
  let imported: { [key: string]: any } = {}
  // The daemon's cached preferences learn of the external delete from cfprefsd, which can trail it.
  await expect.poll(() => {
    imported = pluginState(playhouse, 'pull-request-mode')
    return countEvents(playhouse, 'plugin.pull_request_mode.imported') > importsBefore && countEvents(playhouse, 'plugin.pull_request_mode.pinned') > pinsBefore
  }, { timeout: 10_000, message: 'The import and keeping PR for existing tasks both ran again once their flags were forgotten.' }).toBe(true)
  expect(countEvents(playhouse, 'plugin.pull_request_mode.imported'), 'The import runs once.').toBe(importsBefore + 1)
  expect(countEvents(playhouse, 'plugin.pull_request_mode.pinned'), 'Keeping PR for existing tasks runs once.').toBe(pinsBefore + 1)
  expect(imported[legacyID], "The legacy Merge columns import as the plugin's state.").toBe('merge')
  expect(imported[pinnedID], 'A task saved while PR was the default keeps PR as its own mode.').toBe('pr')
  ;({ app, page } = await launch(playhouse))
  expect(record(playhouse, legacyID).status).toBe('In Progress')
  await expect(pill(page, legacyID), 'The started legacy task shows the mode pill.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => pillValue(page, legacyID), { timeout: 5_000, message: 'The pill shows the imported Merge mode.' }).toBe('merge')
  await attachElementScreenshot(page.getByTestId(`task-card-${legacyID}`), AUTO, 'imported-legacy-merge-mode-on-the-card')
  await expect(pill(page, pinnedID), 'The started pre-Manual task shows the mode pill.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => pillValue(page, pinnedID), { timeout: 5_000, message: 'The pill of a task saved while PR was the default shows PR.' }).toBe('pr')
  await attachElementScreenshot(page.getByTestId(`task-card-${pinnedID}`), AUTO, 'a-task-saved-while-pr-was-the-default-keeps-pr')
  const fresh = createTask(playhouse, 'Fresh after migration UI')
  expect(savedMode(playhouse, fresh), 'A task created afterward still starts in Manual.').toBeUndefined()
})

/** Deletes keys from this profile's path-named preferences suite, as the native case runs `defaults delete`. */
function forgetPreferences(playhouse: Playhouse, keys: string[]) {
  const suite = join(playhouse.root, 'preferences')
  if (process.platform === 'darwin') {
    for (const key of keys) spawnSync('/usr/bin/defaults', ['delete', suite, key])
    return
  }
  // Linux Foundation keeps a path-named suite as <suite>.plist (helpers_02.edit_linux_defaults).
  const result = spawnSync('python3', ['-I', '-c', `
import os, plistlib, sys, tempfile
path = sys.argv[1] + ".plist"
try:
    with open(path, "rb") as source:
        preferences = plistlib.load(source)
except FileNotFoundError:
    preferences = {}
for key in sys.argv[2:]:
    preferences.pop(key, None)
staging = tempfile.NamedTemporaryFile(dir=os.path.dirname(path), delete=False)
plistlib.dump(preferences, staging)
staging.close()
os.replace(staging.name, path)
`, suite, ...keys], { encoding: 'utf8' })
  expect(result.status, result.stderr).toBe(0)
}

const CHOSEN = 'test_pull_request_mode_chosen_in_review_opens_pull_request'
// case-contract: test_pull_request_mode_chosen_in_review_opens_pull_request | A task that reached Review in Manual mode with no pull request gets one when another mode is chosen for it in Review, with no click: choosing a mode there does what reaching Review in it would. While its branch can't be published (no Git remote), choosing Green opens nothing and records the failure, and a Green pass that then finds no linked pull request (here on focus) records that and stops instead of polling. Once the branch is publishable, choosing PR opens the pull request exactly once and starts no autopilot pass, and choosing Merge afterward opens no second one and merges the green pull request; the task stays in Review.
test('test_pull_request_mode_chosen_in_review_opens_pull_request', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  playhouse.env.PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS = '2'
  const primary = playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  const { app, page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const taskID = createTask(playhouse, 'PR mode chosen in Review UI', '--repo', primary, '--merge-target', `${primary}=main`)
  const taskEvents = (name: string, fields: { [key: string]: string } = {}) => events(playhouse, name, taskID, fields)
  const taskCard = el(`task-card-${taskID}`)

  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  await backToBoard(page)
  expect(record(playhouse, taskID).status).toBe('Review')
  await expect.poll(() => taskEvents('plugin.pull_request_mode.review', { mode: 'manual' }).length, { timeout: 15_000, message: 'The task reaches Review in Manual mode.' }).toBeGreaterThan(0)
  await expect(el(`task-create-pr-${taskID}`), 'Manual mode leaves the task in Review with no pull request.').toBeVisible({ timeout: 5_000 })
  await taskCard.scrollIntoViewIfNeeded()
  await attachScreenshot(page, CHOSEN, 'review-task-with-no-pull-request-in-manual-mode')
  await attachElementScreenshot(taskCard, CHOSEN, 'review-task-with-no-pull-request-in-manual-mode-card')

  // The branch has no remote to publish to: choosing Green tries to open the pull request,
  // records why it couldn't, and follows nothing.
  await selectMode(page, taskID, 'autopilot')
  await expect.poll(() => taskEvents('task.review.auto_pr.failed', { trigger: 'mode' }).length, { timeout: 15_000, message: 'Choosing Green in Review tries to open the pull request.' }).toBeGreaterThan(0)
  expect(taskEvents('plugin.pull_request_mode.chosen', { mode: 'autopilot' }).length).toBeGreaterThan(0)
  expect(createdNumbers(playhouse)).toEqual([])
  expect(taskEvents('plugin.pull_request_mode.follow'), "A pull request that couldn't be opened isn't followed.").toEqual([])
  // A Green pass with no linked pull request (here on focus) stops: nothing it can poll for would link one.
  expect(await activateOtherAppThenReturn(app), 'Another app comes to the front and Playhouse returns.').toBe(true)
  await expect.poll(() => taskEvents('plugin.pull_request_mode.no_pull_request', { trigger: 'focus' }).length, { timeout: 15_000, message: 'A pass with no linked pull request says so.' }).toBeGreaterThan(0)
  await expect.poll(() => taskEvents('plugin.pull_request_mode.followed', { trigger: 'focus' }).at(-1)?.action, { timeout: 10_000 }).toBe('inactive')
  expect(await staysFalse(() => taskEvents('plugin.pull_request_mode.follow', { trigger: 'poll' }).length > 0, 5_000), "A pass with no linked pull request isn't polled again.").toBe(true)
  await expect(el(`task-create-pr-${taskID}`), 'The task still has no pull request.').toBeVisible()
  await taskCard.scrollIntoViewIfNeeded()
  await attachScreenshot(page, CHOSEN, 'green-chosen-while-the-branch-cant-be-published-still-no-pull-request')
  await attachElementScreenshot(taskCard, CHOSEN, 'green-chosen-while-the-branch-cant-be-published-still-no-pull-request-card')

  publishable(playhouse, worktrees(playhouse, taskID)[0].worktreePath, 'mode-in-review-remotes', 'Mode chosen in Review change.\n')

  // Choosing PR in Review opens the pull request with no other click, and follows nothing.
  await selectMode(page, taskID, 'pr')
  await expect(el(`task-pr-link-${taskID}-501`), 'Choosing PR in Review opens the pull request.').toBeVisible({ timeout: 60_000 })
  expect(createdNumbers(playhouse)).toEqual(['501'])
  expect(record(playhouse, taskID).status).toBe('Review')
  expect(taskEvents('plugin.pull_request_mode.follow', { trigger: 'mode' }), "PR mode opens the pull request but doesn't follow it.").toEqual([])
  await taskCard.scrollIntoViewIfNeeded()
  await attachScreenshot(page, CHOSEN, 'choosing-pr-in-review-opened-the-pull-request')
  await attachElementScreenshot(taskCard, CHOSEN, 'choosing-pr-in-review-opened-the-pull-request-card')

  // Choosing Merge afterward opens no second pull request and merges the green one.
  writeState(playhouse, '501=unmerged\n501.checks=success\n501.threads=0\n')
  await selectMode(page, taskID, 'merge')
  await expect(el(`task-complete-merged-pr-${taskID}`), 'Choosing Merge in Review merges the green pull request.').toBeVisible({ timeout: 30_000 })
  expect(taskEvents('plugin.pull_request_mode.follow', { trigger: 'mode' }).at(-1)?.mode).toBe('merge')
  expect(createdNumbers(playhouse), 'The pull request is opened exactly once.').toEqual(['501'])
  expect(record(playhouse, taskID).status, 'Merging leaves the task in Review.').toBe('Review')
  await taskCard.scrollIntoViewIfNeeded()
  await attachScreenshot(page, CHOSEN, 'choosing-merge-in-review-merged-the-green-pull-request')
  await attachElementScreenshot(taskCard, CHOSEN, 'choosing-merge-in-review-merged-the-green-pull-request-card')
})

const PRESET = 'test_pull_request_mode_preset_in_backlog_merges_after_start'
// case-contract: test_pull_request_mode_preset_in_backlog_merges_after_start | A Backlog card in a repository shows the pull-request-mode pill, closed on Manual and with no manual PR button, so a mode can be preset before the task starts; a Backlog card with no repository shows none. On a Backlog card that shows no installed task card plugin the pill sits on the card's time row, just before the Send arrow, and like the arrow shows only while the pointer is over the card; once the task has started, the card has no Send arrow and its pill is on a row of its own below the time. Choosing Merge on the Backlog card saves it in the plugin's state and does nothing else while the task waits: it opens and follows no pull request. `task pr mode <task-id>` prints the task's mode by the name the CLI takes (manual, pr, green or merge) with its label, and `task pr mode <task-id> set <mode>` saves what the pill saves: green is Green (stored as autopilot), manual removes the saved mode, and every other choice is kept across fresh reads; the board's pill follows each CLI change live. `task create --pr-mode merge` creates the task with Merge preset. An unknown task is not_found, and an unknown mode, for set or for task create --pr-mode (which then creates no task), is invalid_argument. The chat and task agents' help lists task pr mode and task create --pr-mode. Started with Merge preset, the task keeps its mode through In Progress, and on reaching Review the plugin opens its pull request exactly once and merges it once green with no other command, leaving the task in Review. A Backlog task preset to Merge that depends on it starts by itself once that pull request has merged and keeps its Merge mode.
test('test_pull_request_mode_preset_in_backlog_merges_after_start', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui-preset-mode')
  playhouse.env.PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS = '2'
  // The dependent's own turn, which the merge starts, completes by itself.
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME = '1'
  // The pull request the task will open is green from the start.
  writeState(playhouse, '501=unmerged\n501.checks=success\n501.threads=0\n')
  const primary = playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  const { page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const cliMode = (taskID: string) => playhouse.cli<{ mode: string }>('task', 'pr', 'mode', taskID).mode

  expect(playhouse.cliFailure('task', 'pr', 'mode', '00000000-0000-0000-0000-000000000000').code).toBe('not_found')
  expect(playhouse.cliFailure('task', 'create', '--title', 'Unknown preset mode UI', '--prompt', 'Fixture task description.', '--repo', primary, '--pr-mode', 'sometimes').code)
    .toBe('invalid_argument')
  expect(playhouse.tasks().some(task => task.title === 'Unknown preset mode UI'), 'A create with an unknown mode creates no task.').toBe(false)

  const taskID = createTask(playhouse, 'Preset PR mode UI', '--repo', primary, '--merge-target', `${primary}=main`)
  const noRepositoryID = createTask(playhouse, 'Preset PR mode no repository UI', '--root', primary)
  const taskCard = el(`task-card-${taskID}`)
  const modePill = pill(page, taskID)
  await expect(taskCard).toBeVisible({ timeout: 10_000 })
  await expect(el(`task-card-${noRepositoryID}`)).toBeVisible({ timeout: 10_000 })
  // Like the Send arrow, the Backlog card's pill shows only while the pointer is over the card.
  await taskCard.hover({ position: OVER_TITLE })
  await expect.poll(async () => await modePill.count() > 0 && !(await concealed(modePill)), { timeout: 10_000, message: 'Hovering the Backlog card shows its mode pill.' }).toBe(true)
  await expect.poll(async () => {
    await el(`task-card-${noRepositoryID}`).hover({ position: OVER_TITLE })
    return await modePill.count() === 0 || await concealed(modePill)
  }, { timeout: 5_000, message: "A Backlog card's pill is hidden while the pointer is off the card." }).toBe(true)
  await expect(el(`task-start-button-${taskID}`), "A Backlog card's Send arrow is hidden while the pointer is off the card.").toHaveCount(0)
  await attachElementScreenshot(taskCard, PRESET, 'backlog-card-hides-the-mode-pill-until-hovered')
  // Hovered again inside the poll: in the VM a move back onto a card just left can miss its pointerenter.
  await expect.poll(async () => {
    await taskCard.hover({ position: OVER_TITLE })
    return await pillValue(page, taskID) === 'manual' && !(await concealed(modePill))
  },
    { timeout: 10_000, message: 'A Backlog card in a repository shows the mode pill, closed on Manual, while hovered.' }).toBe(true)
  await expect(el(`task-create-pr-${taskID}`), 'A Backlog card has no manual PR button.').toHaveCount(0)
  await expect(pill(page, noRepositoryID), 'A Backlog card with no repository shows no mode pill.').toHaveCount(0)
  await expect(option(page, taskID, 'merge'), "The Backlog card's pill starts closed.").toHaveCount(0)
  expect(cliMode(taskID)).toBe('manual')
  await attachElementScreenshot(taskCard, PRESET, 'hovered-backlog-card-shows-the-mode-pill-on-manual')

  // Chosen on the Backlog card, Merge is only saved: nothing opens or follows a pull request yet.
  // The pill takes the pointer only while the card is hovered, so the card is hovered again first.
  await expect(async () => {
    await taskCard.hover({ position: OVER_TITLE })
    await modePill.click({ timeout: 2_000 })
  }).toPass({ timeout: 15_000 })
  for (const mode of ['manual', 'pr', 'autopilot', 'merge']) {
    await expect(option(page, taskID, mode), `The Backlog card's open pill offers ${mode}.`).toBeVisible({ timeout: 5_000 })
  }
  const merge = await settledOption(page, taskID, 'merge')
  expect(await taskCard.evaluate(card => card.parentElement!.scrollWidth - card.parentElement!.clientWidth), 'All card content fits horizontally').toBeLessThanOrEqual(0)
  await expect(page.getByTestId(`task-created-time-${taskID}`)).toBeHidden()
  const arrowBox = (await page.getByTestId(`task-start-button-${taskID}`).boundingBox())!
  const cardBounds = (await taskCard.boundingBox())!
  expect(arrowBox.x + arrowBox.width).toBeLessThanOrEqual(cardBounds.x + cardBounds.width)
  expect(arrowBox.x).toBeGreaterThan(cardBounds.x + cardBounds.width - 45)
  const mergeBox = (await merge.boundingBox())!
  expect(mergeBox.x + mergeBox.width).toBeLessThanOrEqual(arrowBox.x + 8)
  await attachElementScreenshot(taskCard, PRESET, 'backlog-cards-open-pill-offers-manual-pr-green-and-merge')
  // A capture can drop the page's hover (and with it the Backlog card's plugins), so the card is hovered again.
  await expect(async () => {
    await taskCard.hover({ position: OVER_TITLE })
    await merge.click({ timeout: 2_000 })
  }).toPass({ timeout: 15_000 })
  await expect.poll(async () => await pillValue(page, taskID) === 'merge' && await option(page, taskID, 'manual').count() === 0,
    { timeout: 5_000, message: 'Choosing Merge folds the pill onto it.' }).toBe(true)
  await expect.poll(() => savedMode(playhouse, taskID), { timeout: 5_000, message: "Merge is saved in the plugin's state." }).toBe('merge')
  expect(cliMode(taskID)).toBe('merge')
  expect(record(playhouse, taskID).status).toBe('Backlog')
  expect(await staysFalse(() => [...events(playhouse, 'plugin.pull_request_mode.chosen', taskID), ...events(playhouse, 'plugin.pull_request_mode.follow', taskID),
    ...events(playhouse, 'task.review.auto_pr.failed', taskID)].length > 0, 3_000), 'A mode preset in Backlog opens and follows nothing.').toBe(true)
  expect(createdNumbers(playhouse)).toEqual([])
  // On a Backlog card the pill sits on the time row, just before the Send arrow.
  await taskCard.hover({ position: OVER_TITLE })
  const send = el(`task-start-button-${taskID}`)
  await expect(send, 'Hovering the Backlog card shows its Send arrow.').toBeVisible({ timeout: 5_000 })
  const pillBox = await box(modePill), sendBox = await box(send)
  expect(Math.abs((pillBox.y + pillBox.height / 2) - (sendBox.y + sendBox.height / 2)), "A Backlog card's pill shares the Send arrow's row.").toBeLessThan(4)
  expect(pillBox.x + pillBox.width, 'The pill sits before the Send arrow.').toBeLessThanOrEqual(sendBox.x)
  await attachElementScreenshot(taskCard, PRESET, 'backlog-card-preset-to-merge')
  await attachScreenshot(page, PRESET, 'board-with-a-backlog-task-preset-to-merge')

  // The CLI saves what the pill saves, and the pill follows it live.
  expect(playhouse.cliFailure('task', 'pr', 'mode', taskID, 'set', 'sometimes').code).toBe('invalid_argument')
  for (const [name, stored, shown, label] of [['green', 'autopilot', 'autopilot', 'Green'], ['pr', 'pr', 'pr', 'PR'], ['manual', undefined, 'manual', 'Manual'],
    ['merge', 'merge', 'merge', 'Merge']] as [string, string | undefined, string, string][]) {
    const chosen = playhouse.cli<{ mode: string; label: string }>('task', 'pr', 'mode', taskID, 'set', name)
    expect(chosen.mode).toBe(name)
    expect(chosen.label).toBe(label)
    expect(savedMode(playhouse, taskID), `set ${name} saves what the card's pill saves.`).toBe(stored)
    await expect.poll(() => pillValue(page, taskID), { timeout: 10_000, message: `The Backlog card's pill follows set ${name} live.` }).toBe(shown)
    expect(cliMode(taskID)).toBe(name)
  }
  await taskCard.hover({ position: OVER_TITLE })
  await attachElementScreenshot(taskCard, PRESET, 'backlog-card-follows-task-pr-mode-set-merge')

  // task create --pr-mode presets the mode; this task waits for the first one. It keeps its own
  // description, which its dependency start sends.
  const dependent = playhouse.cli<TaskRecord>('task', 'create', '--title', 'Preset PR mode dependent UI', '--prompt', 'Start the next step.', '--root', primary,
    '--provider', 'claude', '--pr-mode', 'merge').id
  expect(savedMode(playhouse, dependent), 'task create --pr-mode merge presets Merge.').toBe('merge')
  expect(cliMode(dependent)).toBe('merge')
  playhouse.cli('task', 'dependency', 'add', dependent, '--on', taskID)

  // The agents can preset modes: their help lists the commands.
  for (const audience of ['chat', 'task']) {
    const help = playhouse.cliText('help', '--for', audience)
    for (const line of ['playhouse task pr mode <task-id>', 'playhouse task pr mode <task-id> set <manual|pr|green|merge>', '[--pr-mode <manual|pr|green|merge>]']) {
      expect(help.includes(line), `The ${audience} agent's help lists ${line}.`).toBe(true)
    }
  }

  await completeTaskWithFixtureAnswers(playhouse, page, taskID, {
    whileHeld: async () => {
      expect(record(playhouse, taskID).status).toBe('In Progress')
      await expect.poll(() => pillValue(page, taskID), { timeout: 10_000, message: 'The preset mode survives the start.' }).toBe('merge')
      await taskCard.scrollIntoViewIfNeeded()
      await taskCard.hover({ position: OVER_TITLE })
      // Once started, the card has no Send arrow and its pill is back on a row of its own, below the time.
      await expect(el(`task-start-button-${taskID}`), 'A started card has no Send arrow.').toHaveCount(0)
      const working = el(`task-working-duration-${taskID}`)
      const timeText = await working.count() ? working : el(`task-created-time-${taskID}`)
      await expect(timeText, 'The started card shows its time.').toBeVisible({ timeout: 5_000 })
      const timeBox = await box(timeText)
      expect((await box(modePill)).y, "A started card's pill sits on its own row below the time.").toBeGreaterThanOrEqual(timeBox.y + timeBox.height)
      expect(await concealed(modePill), "A started card's pill shows whether or not the pointer is over it.").toBe(false)
      await attachElementScreenshot(taskCard, PRESET, 'started-task-keeps-its-preset-merge-mode')
      publishable(playhouse, worktrees(playhouse, taskID)[0].worktreePath, 'preset-mode-remotes', 'Preset mode change.\n')
    }
  })
  await expect.poll(() => events(playhouse, 'plugin.pull_request_mode.review', taskID, { mode: 'merge' }).length, {
    timeout: 15_000, message: 'The task reaches Review in the Merge mode preset in Backlog.'
  }).toBeGreaterThan(0)
  await expect(el(`task-complete-merged-pr-${taskID}`), 'Reaching Review in Merge mode opens the pull request and merges it once green.').toBeVisible({ timeout: 60_000 })
  expect(readText(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_CREATE_LOG'))).toContain('merged\t501\t--squash')
  expect(createdNumbers(playhouse), 'The pull request is opened exactly once.').toEqual(['501'])
  expect(record(playhouse, taskID).status, 'Merging leaves the task in Review.').toBe('Review')
  await taskCard.scrollIntoViewIfNeeded()
  await attachElementScreenshot(taskCard, PRESET, 'preset-merge-task-merged-its-pull-request-in-review')
  await attachScreenshot(page, PRESET, 'board-after-the-preset-merge-task-merged-its-pull-request')

  await expect.poll(() => ['Review', 'Waiting Response'].includes(record(playhouse, dependent).status), {
    timeout: 60_000, message: 'The dependent starts by itself once the pull request merged.'
  }).toBe(true)
  expect(record(playhouse, dependent).dependenciesMetAt).toBeTruthy()
  expect(cliMode(dependent), 'The dependent keeps its preset mode once started.').toBe('merge')
  await attachScreenshot(page, PRESET, 'preset-merge-task-merged-and-its-dependent-started')
})

// The merge observer plugin: its service keeps each merge payload; its card view counts its task's events.
const MERGE_OBSERVER_SOURCE = [  "Playhouse.service.on(\"task.pullRequestMerged\", function (event) {",
  "  return Playhouse.setState(event.taskID, event.payload);",
  "});",
  "function MergeLabel() {",
  "  var props = Playhouse.useProps();",
  "  var count = React.useState(0);",
  "  React.useEffect(function () {",
  "    return Playhouse.on(\"task.pullRequestMerged\", function () {",
  "      count[1](function (n) { return n + 1; });",
  "    });",
  "  }, []);",
  "  return h(Text, { testID: \"merge-count-\" + props.task.id }, \"Merge events: \" + count[0]);",
  "}",
  "Playhouse.render(h(MergeLabel));",
  ""
].join('\n')
const MERGE = 'test_task_pr_merge_mode_merges_green_pull_request'
// case-contract: test_task_pr_merge_mode_merges_green_pull_request | Merge mode (a `task pr autopilot --merge` pass, which the pull-request-mode plugin runs for its Merge tasks) does everything autopilot does (it reads review threads, and red pull requests take the same autopilot fix path covered by the autopilot case) and also merges each linked pull request once it is green: with checks still running, or no checks reported yet on a freshly pushed head, it merges nothing and the task stays in Review; once checks pass (or the head has had no checks past the registration grace, as in a repository without CI) with no unresolved threads and GitHub reporting it mergeable, it merges the PR through GitHub CLI, pinned to the head commit it saw green, with the first merge method the repository allows (squash when allowed, otherwise a merge commit), exactly once; the PR reads as merged, the task stays in Review for the user to complete, and the card shows the merged completion action. A head that still has no checks after the registration grace is merged all the same. A merge GitHub refuses (for example a required review) moves the task to Waiting Response with GitHub's reason instead of retrying. Independent event monitors match direct and externally confirmed merges by task and target branch, once per PR across repeated status refreshes. A plugin service receives the same merge payload, and the mounted task card plugin hears only the event for its own task. The merged checkmark then moves the task to Done on the merge its card shows, without asking GitHub again, while an ordinary move asks and is refused when GitHub answers that the pull request is unmerged.
test('test_task_pr_merge_mode_merges_green_pull_request', async ({ playhouse }) => {
  test.setTimeout(300_000)
  // writeInstalledPlugin: the merge observer's service keeps each merge payload as its state; its
  // task card view counts the events its own task hears.
  const plugin = join(playhouse.dataDirectory, 'plugins', 'merge-observer')
  mkdirSync(plugin, { recursive: true })
  writeFileSync(join(plugin, 'plugin.json'), JSON.stringify({
    id: 'merge-observer', name: 'Merge Observer', icon: 'puzzlepiece.extension', placement: 'taskItem', presentation: 'inline', events: ['task.pullRequestMerged']
  }))
  writeFileSync(join(plugin, 'index.js'), MERGE_OBSERVER_SOURCE)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  playhouse.env.PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS = '2'
  writeState(playhouse, '811=unmerged\n811.checks=pending\n812=unmerged\n812.checks=none\n812.merge=Pull request is not mergeable: a review is required\n')
  const primary = playhouse.repository('primary')
  const secondary = playhouse.repository('secondary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  let { app, page } = await launch(playhouse)

  const ids: string[] = []
  for (const [title, repository] of [['PR merge mode UI', primary], ['PR merge refused UI', secondary]]) {
    ids.push(createTask(playhouse, title, '--repo', repository, '--merge-target', `${repository}=main`))
    await completeTaskWithFixtureAnswers(playhouse, page, ids.at(-1)!)
  }
  const [taskID, refusedID] = ids
  const monitorConfig = (name: string, id: string, branch: string) => {
    const file = join(playhouse.root, `monitor-${name.replaceAll(' ', '-').toLowerCase()}.json`)
    writeFileSync(file, JSON.stringify({
      name, workingDirectory: dirname(primary), intervalSeconds: 60, timeoutSeconds: 60, deleteWhenDone: false,
      action: { kind: 'script', text: '"$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message "Poll action ran"' },
      stopCondition: { kind: 'script', text: 'exit 1' },
      eventTrigger: { name: 'task.pullRequestMerged', fields: { taskID: id, targetBranch: branch } }
    }))
    return playhouse.cli<{ id: string }>('monitor', 'create', '--config', file).id
  }
  const direct = monitorConfig('Direct merge', taskID, 'main')
  const external = monitorConfig('External merge', refusedID, 'main')
  const unrelated = monitorConfig('Unrelated branch', taskID, 'elsewhere')
  /** The no-checks grace runs from the head's commit time; pin it either way. */
  const commitHead = (id: string, committedAt?: string) => {
    const worktree = worktrees(playhouse, id)[0].worktreePath
    const result = spawnSync('git', ['-C', worktree, 'commit', '--allow-empty', '-m', 'Fixture head'], {
      encoding: 'utf8', env: { ...process.env, ...(committedAt ? { GIT_AUTHOR_DATE: committedAt, GIT_COMMITTER_DATE: committedAt } : {}) }
    })
    expect(result.status, result.stderr).toBe(0)
  }
  await app.close()
  playhouse.seedTaskPullRequest(taskID, 811, 'https://github.com/playhouse-test/fixture/pull/811')
  playhouse.seedTaskPullRequest(refusedID, 812, 'https://github.com/playhouse-test/fixture/pull/812')
  ;({ app, page } = await launch(playhouse))
  const el = (id: string) => page.getByTestId(id)

  const prLink = el(`task-pr-link-${taskID}-811`)
  await expect(prLink).toBeVisible({ timeout: 10_000 })
  await expect(prLink).toHaveAttribute('data-accessibility-value', 'pending', { timeout: 15_000 })
  const modePill = pill(page, taskID)
  await expect(modePill).toBeVisible({ timeout: 5_000 })
  await modePill.click()
  const mergeOption = await settledOption(page, taskID, 'merge')
  const optionBounds = (await mergeOption.boundingBox())!
  expect(optionBounds.x + optionBounds.width).toBeLessThanOrEqual((await prLink.boundingBox())!.x)
  await attachScreenshot(page, MERGE, 'the-open-mode-pill-offers-merge-beside-the-linked-pr')
  expect(await el(`task-card-${taskID}`).evaluate(card => card.parentElement!.scrollWidth - card.parentElement!.clientWidth), 'All card content fits horizontally').toBeLessThanOrEqual(0)
  const mergeLabel = el(`merge-count-${taskID}`)
  await expect(mergeLabel).toBeVisible()
  const labelRect = (await mergeLabel.boundingBox())!, parentRect = (await el(`task-card-${taskID}`).boundingBox())!
  expect(labelRect.x + labelRect.width).toBeLessThanOrEqual(parentRect.x + parentRect.width - 12)
  expect(labelRect.width).toBeGreaterThan(0)
  expect(labelRect.y + labelRect.height).toBeLessThanOrEqual(parentRect.y + parentRect.height - 12)
  await attachElementScreenshot(el(`task-card-${taskID}`), MERGE, 'the-open-pill-beside-the-linked-pr-card')
  await mergeOption.click()
  await expect.poll(() => pillValue(page, taskID), { timeout: 5_000, message: 'Choosing Merge should fold the pill onto Merge.' }).toBe('merge')
  await expect.poll(() => savedMode(playhouse, taskID), { timeout: 5_000 }).toBe('merge')
  await expect.poll(() => readText(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_CALL_LOG')).includes('threads 811'), { timeout: 15_000, message: 'Merge mode reads review threads like autopilot.' }).toBe(true)
  expect(await staysFalse(() => merges(playhouse).length > 0, 5_000), 'Running checks must not be merged.').toBe(true)
  commitHead(taskID)
  editState(playhouse, '811.checks=pending', '811.checks=none')
  expect(await staysFalse(() => merges(playhouse).length > 0, 5_000), 'A head with no checks reported yet must not be merged.').toBe(true)
  expect(record(playhouse, taskID).status, 'A freshly pushed head may not have registered its checks yet.').toBe('Review')
  editState(playhouse, '811.checks=none', '811.checks=pending')
  await attachScreenshot(page, MERGE, 'merge-mode-waits-while-checks-run')

  editState(playhouse, '811.checks=pending', '811.checks=success')
  await expect(el(`task-complete-merged-pr-${taskID}`), 'Once green, merge mode should merge the PR and the card should offer completion.').toBeVisible({ timeout: 20_000 })
  expect(merges(playhouse).filter(line => line.includes('\t811\t')), 'The PR is merged once with the first allowed method.').toEqual(['merged\t811\t--squash'])
  expect(record(playhouse, taskID).status, 'Merging leaves the task in Review for the user to complete.').toBe('Review')
  // The mounted task card plugin hears only its own task's merge.
  await expect.poll(() => pluginText(el(`merge-count-${taskID}`)).catch(() => ''), { timeout: 10_000, message: "The merged task's card plugin heard its merge." })
    .toBe('Merge events: 1')
  expect(await pluginText(el(`merge-count-${refusedID}`)), "Another task's card plugin hears nothing of it.").toBe('Merge events: 0')
  await attachScreenshot(page, MERGE, 'merge-mode-merged-the-green-pr-and-the-card-offers-completion')

  // Long past the grace with still no checks (a repository without CI): merge mode still attempts
  // the merge; GitHub refuses it, so the task stops with GitHub's reason.
  commitHead(refusedID, '2020-01-01T00:00:00Z')
  await selectMode(page, refusedID, 'merge')
  await expect.poll(() => record(playhouse, refusedID).status, { timeout: 20_000, message: 'A refused merge of a PR with no checks should stop merge mode in Waiting Response.' }).toBe('Waiting Response')
  const noCIReason = record(playhouse, refusedID).statusMessage ?? ''
  expect(noCIReason.includes("couldn't merge pull request #812") && !noCIReason.includes('no checks'), noCIReason).toBe(true)
  expect(merges(playhouse).filter(line => line.includes('\t812\t')), 'No checks past the grace is still merged, with the first allowed method.').toEqual(['merge-failed\t812\t--squash'])
  await expectTaskIn(page, 'PR merge refused UI', 'Waiting Response')
  await attachScreenshot(page, MERGE, 'merge-mode-attempts-the-merge-when-github-reports-no-checks')

  // The user sends it back to Review; GitHub still refuses the merge. The `repo.methods` line,
  // written after #811 merged, disallows squash from here on.
  writeState(playhouse, readFileSync(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_STATE_PATH'), 'utf8') + 'repo.methods=merge,rebase\n')
  // Settling covers Review, the probe, the daemon's merge attempt, and its refusal.
  await completeTaskWithFixtureAnswers(playhouse, page, refusedID, { expectedFinalStatus: 'Waiting Response', settleTimeout: 30_000 })
  await expect.poll(() => record(playhouse, refusedID).statusMessage ?? '', { timeout: 20_000, message: 'A refused merge should stop in Waiting Response.' })
    .toContain("couldn't merge pull request #812")
  const reason = record(playhouse, refusedID).statusMessage ?? ''
  expect(reason.includes("couldn't merge pull request #812") && reason.includes('a review is required'), reason).toBe(true)
  await expectTaskIn(page, 'PR merge refused UI', 'Waiting Response')
  expect(merges(playhouse).filter(line => line.includes('\t812\t')), 'A refused merge is not retried within a pass.').toEqual(['merge-failed\t812\t--squash', 'merge-failed\t812\t--merge'])
  await attachScreenshot(page, MERGE, 'a-refused-merge-stops-in-waiting-response-with-githubs-reason')
  expect(playhouse.cli('monitor', 'get', external).lastRun ?? null).toBeNull()
  expect(pluginState(playhouse, 'merge-observer')[refusedID]).toBeUndefined()
  editState(playhouse, '812=unmerged', '812=merged')
  for (let index = 0; index < 2; index++) playhouse.cli('task', 'pr', 'status', refusedID)
  await expect.poll(() => pluginText(el(`merge-count-${refusedID}`)).catch(() => ''), { timeout: 10_000, message: "The externally merged task's card plugin heard its merge once." })
    .toBe('Merge events: 1')
  await expect.poll(() => {
    const state = pluginState(playhouse, 'merge-observer')
    return [taskID, refusedID].every(id => state[id]?.targetBranch === 'main')
  }, { timeout: 10_000, message: 'The plugin service receives the merge payload of each task.' }).toBe(true)
  await openMonitors(page)
  for (const monitor of [direct, external]) {
    await expect(el(`monitor-unread-${monitor}`), "The Monitors page shows the merge monitor's unread run.").toBeVisible({ timeout: 10_000 })
    await expect.poll(() => (playhouse.cli<{ message?: string }[]>('monitor', 'history', monitor) ?? []).map(entry => entry.message), {
      timeout: 10_000, message: 'Direct and externally confirmed merges each reach their monitor once.'
    }).toEqual(['Poll action ran'])
  }
  await expect(el(`monitor-status-${unrelated}`), 'A monitor on another target branch never runs.').toContainText('Never run', { timeout: 5_000 })
  expect(playhouse.cli('monitor', 'get', unrelated).lastRun ?? null, 'A monitor on another target branch never runs.').toBeNull()
  await attachScreenshot(page, MERGE, 'direct-and-externally-confirmed-merges-reached-their-monitors')
  await closeMonitors(page)

  // The merged checkmark completes the task: it moves it to Done as the card menu's Move to Done
  // does, asking nothing about its merged pull request (only uncommitted changes would ask).
  const completeMerged = el(`task-complete-merged-pr-${taskID}`)
  await expect(completeMerged).toBeVisible({ timeout: 10_000 })
  const mergedWorktree = worktrees(playhouse, taskID)[0].worktreePath
  const uncommitted = git(mergedWorktree, 'status', '--porcelain').trim() !== ''
  await completeMerged.scrollIntoViewIfNeeded()
  // The card already showed the merge, so completing doesn't ask GitHub again: its answer would now refuse the move.
  editState(playhouse, '811=merged', '811=unmerged')
  await completeMerged.click()
  if (uncommitted) await el('discard-changes-confirm-button').click({ timeout: 10_000 })
  await expect.poll(() => record(playhouse, taskID).status, { timeout: 15_000, message: 'Completing the merged pull request moves the task to Done.' }).toBe('Done')
  await expect(alertNamed(page, 'This task has an unmerged pull request'), 'A merged pull request needs no confirmation.').toHaveCount(0)
  await expect(el(`task-card-${taskID}`), 'The completed card leaves the board.').toHaveCount(0, { timeout: 10_000 })
  for (const monitor of [direct, external]) {
    expect((playhouse.cli<{ message?: string }[]>('monitor', 'history', monitor) ?? []).map(entry => entry.message), 'Completing the task runs no monitor again.').toEqual(['Poll action ran'])
  }
  await el('done-archive-button').click()
  await expect(el(`done-archive-task-${taskID}`), 'The completed task is listed in the Done archive.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, MERGE, 'completing-the-merged-pr-moved-the-task-to-the-done-archive')
})

const RENEW = 'test_merged_task_renew_opens_fresh_worktree_and_new_pr'
// case-contract: test_merged_task_renew_opens_fresh_worktree_and_new_pr | `task repository renew` starts follow-up Git work after a pull request merged. It is rejected while the repository has no linked pull request, while the linked pull request is unmerged, and while the merged worktree has uncommitted changes, leaving the task unchanged. A merged PR status read persists that it merged, and the next turn is told the merged branch is finished and to renew before Git changes. Renewing from inside the agent's turn retires the record with its merged PR to the task's past repositories, keeps the merged branch, removes the old worktree once that turn ends, and creates a fresh worktree on a new suffixed branch based on the merge target as just fetched from the remote, so it holds the merged commits even when the local target is stale. A new pull request then opens from the fresh worktree, and the card shows the merged PR in purple beside the new one; the task header links both, merged first, inside the repository's chip right of its name, though the merged one's worktree was removed; once the task is Done, the archive row lists both, and a pull request status read of the Done task, whose worktree was removed, lists only its recorded pull requests, the retired one marked past, without probing instead of failing. A Done task renews too: a follow-up to it returns it to In Progress before its turn starts, and `task repository renew` on a Done task does the same, each with a fresh worktree for every repository whose worktree was removed (a past link only for records that had a pull request); that turn's completed outcome moves it to Review, keeping both merged PRs on fresh reads. Removing the repository then keeps both merged pull requests listed with the task's past ones, and the task header shows both in one chip like a repository chip, the repository folder's name `primary` as text before their #N links.
test('test_merged_task_renew_opens_fresh_worktree_and_new_pr', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary')
  const secondary = playhouse.repository('secondary')
  const remoteRoot = join(playhouse.dataDirectory, 'renew-remotes')
  expect(existsSync(remoteRoot), 'Each case must start with an isolated remote.').toBe(false)
  expect(git(primary, 'remote').split('\n').includes('origin'), 'The isolated source fixture must not already have an origin remote.').toBe(false)
  const remote = join(remoteRoot, 'primary.git')
  mkdirSync(remote, { recursive: true })
  git(remote, 'init', '--bare')
  git(primary, 'remote', 'add', 'origin', remote)
  git(primary, 'push', 'origin', 'main')
  playhouse.cli('settings', 'set-parent', dirname(primary))

  let { app, page } = await launch(playhouse)
  const taskID = createTask(playhouse, 'Renew merged work UI', '--repo', primary, '--merge-target', `${primary}=main`)
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  const old = worktrees(playhouse, taskID)[0]
  const oldBranch = old.branch
  const oldWorktree = old.worktreePath
  const renew = ['task', 'repository', 'renew', taskID, '--repo', primary]
  expect(playhouse.cliFailure(...renew).message ?? '').toContain('no merged pull request')

  await app.close()
  playhouse.seedTaskPullRequest(taskID, 123, 'https://github.com/playhouse-test/fixture/pull/123')
  writeState(playhouse, '123=unmerged\n')
  ;({ app, page } = await launch(playhouse))
  const el = (id: string) => page.getByTestId(id)
  expect(playhouse.cliFailure(...renew).message ?? '').toContain("#123 isn't merged yet")

  // GitHub merges the PR: the remote target gains the merged commit while the local target stays stale.
  const merger = join(remoteRoot, 'merger')
  git(remoteRoot, 'clone', '--quiet', '--branch', 'main', remote, merger)
  writeFileSync(join(merger, 'merged-on-github.txt'), 'Merged pull request #123.\n')
  git(merger, 'add', 'merged-on-github.txt')
  git(merger, '-c', 'user.name=Playhouse Test', '-c', 'user.email=test@playhouse.invalid', 'commit', '-m', 'Merge pull request #123')
  git(merger, 'push', 'origin', 'HEAD:main')
  const mergedHead = git(merger, 'rev-parse', 'HEAD').trim()
  writeState(playhouse, '123=merged\n')
  playhouse.cli('task', 'pr', 'status', taskID)
  expect(worktrees(playhouse, taskID)[0].isPullRequestMerged).toBe(true)
  let renewedRecord: TaskRecord | undefined
  await completeTaskWithFixtureAnswers(playhouse, page, taskID, {
    prompt: 'Can you follow up on the merged change?',
    whileHeld: async () => {
      // The agent renews from inside its own turn, as the instructions tell it to.
      writeFileSync(join(oldWorktree, 'left-behind.txt'), 'uncommitted\n')
      expect(playhouse.cliFailure(...renew).message ?? '').toContain('uncommitted changes')
      rmSync(join(oldWorktree, 'left-behind.txt'))
      renewedRecord = playhouse.cli<TaskRecord>(...renew)
      await sleep(500)
      expect(existsSync(oldWorktree), 'The merged worktree stays while the turn that renewed it still runs.').toBe(true)
    }
  })
  const history = JSON.parse(readText(`${executable}.history`) || '{}')
  // Later resumes carry the renewed mapping; the turn itself started with the merged guidance.
  const instructions = ((history.threadResumeDeveloperInstructions ?? []) as unknown[]).filter((item): item is string => typeof item === 'string')
    .find(item => item.includes('Merged pull requests:')) ?? ''
  expect(instructions, 'The next turn is told which PR merged.').toContain(`Merged pull requests: #123 for ${old.repositoryPath} (branch ${oldBranch})`)
  expect(instructions).toContain('do not commit or push to it')
  expect(instructions).toContain(`task repository renew ${taskID} --repo <path>`)
  await backToBoard(page)

  const renewed = renewedRecord!
  expect(renewed.status, "Renewing mid-turn leaves the running turn's status alone.").toBe('In Progress')
  const fresh = renewed.repositoryWorktrees![0]
  expect(fresh.branch).not.toBe(oldBranch)
  expect(fresh.branch, `Unexpected fresh branch ${fresh.branch}`).toMatch(/^renew-merged-work-ui-[a-z0-9]{4}$/)
  expect(fresh.branchFrom).toBe('origin/main')
  const freshWorktree = fresh.worktreePath
  expect(git(freshWorktree, 'rev-parse', 'HEAD').trim(), 'The fresh worktree starts from the merge target as just fetched.').toBe(mergedHead)
  expect(pastNumbers(renewed)).toEqual([123])
  expect(renewed.pastRepositoryWorktrees?.[0]?.branch).toBe(oldBranch)
  await expect.poll(() => existsSync(oldWorktree), { timeout: 20_000, message: 'The merged worktree is removed once the turn that renewed it ends.' }).toBe(false)
  expect(git(primary, 'branch', '--list', oldBranch).trim(), 'Renewing keeps the merged branch.').not.toBe('')

  const mergedLink = el(`task-pr-link-${taskID}-123`)
  await expect(mergedLink, 'The merged PR stays on the card after renewing.').toBeVisible({ timeout: 10_000 })
  await expect(mergedLink, 'The retired PR reads as merged (purple).').toHaveAttribute('data-accessibility-value', 'merged')
  await expectNumberColor(mergedLink, 'merged')
  const createButton = el(`task-create-pr-${taskID}`)
  await expect(createButton, 'The fresh worktree offers a new pull request beside the merged one.').toBeVisible({ timeout: 10_000 })
  await createButton.scrollIntoViewIfNeeded()
  await attachScreenshot(page, RENEW, 'renewed-task-keeps-the-merged-pr-beside-a-new-pr-action')
  writeFileSync(join(freshWorktree, 'follow-up.txt'), 'Follow-up after the merge.\n')
  await createButton.click()
  await expect(el(`task-pr-link-${taskID}-501`), 'The new pull request opens from the fresh worktree.').toBeVisible({ timeout: 30_000 })
  await expect(mergedLink, 'The merged PR stays beside the new one.').toBeVisible()
  await expect(mergedLink).toHaveAttribute('data-accessibility-value', 'merged')
  const createTargets = readText(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_CREATE_LOG')).split('\n').filter(line => line.startsWith('create\t')).map(line => line.split('\t')[1])
  expect(createTargets.length).toBe(1)
  expect(sameFile(createTargets[0], freshWorktree), `gh pr create runs in the fresh worktree: ${createTargets[0]} vs ${freshWorktree}`).toBe(true)
  await attachScreenshot(page, RENEW, 'merged-pr-in-purple-beside-the-new-pr')
  // The task header links both in the repository's chip: the merged PR held a removed worktree, so it joins the fresh one's.
  await openTask(page, 'Renew merged work UI')
  const renewedChip = el('conversation-repository-chip-primary')
  const renewedBadge = el('conversation-repository-badge-primary')
  const headerMerged = el('task-header-pr-link-123')
  const headerNew = el('task-header-pr-link-501')
  await expect(headerMerged).toBeVisible({ timeout: 10_000 })
  await expect(headerNew).toBeVisible({ timeout: 10_000 })
  await expect(headerMerged).toHaveAttribute('data-accessibility-value', 'merged')
  await expect(headerNew).toHaveAttribute('data-accessibility-value', 'open')
  const badgeBox = await box(renewedBadge), mergedBox = await box(headerMerged), newBox = await box(headerNew), chipBox = await box(renewedChip)
  expect(mergedBox.x, 'The PRs sit right of the repository name.').toBeGreaterThanOrEqual(badgeBox.x + badgeBox.width - 1)
  expect(mergedBox.x + mergedBox.width, 'The merged PR comes first.').toBeLessThanOrEqual(newBox.x + 1)
  expect(contains(chipBox, mergedBox), "The merged PR sits in the repository's chip.").toBe(true)
  expect(contains(chipBox, newBox), 'The new PR sits in the same chip.').toBe(true)
  await expectNumberColor(headerMerged, 'merged')
  await expectNumberColor(headerNew, 'open')
  await attachElementScreenshot(renewedChip, RENEW, 'the-renewed-repositorys-chip-links-its-merged-and-new-pull-requests')
  await backToBoard(page)

  writeState(playhouse, '123=merged\n501=merged\n')
  expect(playhouse.cli<TaskRecord>('task', 'move', taskID, 'Done').status).toBe('Done')
  expect(existsSync(freshWorktree)).toBe(false)
  const listed = (states: { number?: number; merged?: boolean; past?: boolean }[] | undefined) =>
    (states ?? []).map(state => `${state.number ?? 0} merged=${state.merged ?? false} past=${state.past ?? false}`)
  const recorded = ['501 merged=true past=false', '123 merged=true past=true']
  expect(listed(playhouse.cli('task', 'pr', 'status', taskID)), 'A Done task whose worktree was removed lists only its recorded pull requests, the retired one marked past, without probing.')
    .toEqual(recorded)
  // A shared read may reuse the card's own probe from just before the move for a few seconds.
  await expect.poll(() => listed(playhouse.cli('task', 'pr', 'status', taskID, '--shared')), {
    timeout: 10_000, message: 'A shared status read of the Done task lists the same recorded pull requests.'
  }).toEqual(recorded)
  await expect(alertNamed(page, 'Pull request operation failed'), 'A probe still running when the task moved to Done raises no alert.').toHaveCount(0)
  await el('done-archive-button').click()
  await expect(el(`done-archive-task-${taskID}`)).toBeVisible({ timeout: 10_000 })
  const archivedMerged = el(`done-archive-pr-link-${taskID}-123`)
  const archivedNew = el(`done-archive-pr-link-${taskID}-501`)
  await expect(archivedMerged, 'The Done archive row keeps the PR merged before the renew.').toBeVisible({ timeout: 10_000 })
  await expect(archivedNew, 'The Done archive row lists the new PR beside it.').toBeVisible({ timeout: 10_000 })
  expect((await box(archivedMerged)).x, 'The earlier merged PR comes first.').toBeLessThan((await box(archivedNew)).x)
  await attachScreenshot(page, RENEW, 'done-archive-lists-the-merged-pr-beside-the-new-one')
  await el(`done-archive-task-${taskID}`).click()
  await expect(page.getByTestId('task-view-title')).toHaveText('Renew merged work UI', { timeout: 10_000 })
  const archivedHint = el('archived-conversation-follow-up-hint')
  await expect(archivedHint, "The Done task's conversation says a follow-up reopens it.").toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, RENEW, 'the-done-tasks-conversation-shows-the-follow-up-hint')
  let reopenedRecord: TaskRecord | undefined
  await completeTaskWithFixtureAnswers(playhouse, page, taskID, {
    prompt: 'Please make one more change.',
    whileHeld: () => {
      // The follow-up itself renewed the removed worktree before its turn started.
      reopenedRecord = record(playhouse, taskID)
      expect(reopenedRecord.status, 'A follow-up moves the Done task back to In Progress.').toBe('In Progress')
    }
  })
  // The conversation the follow-up was sent from is still open, and drops its hint without being reopened.
  await expect(page.getByTestId('task-view-title')).toHaveText('Renew merged work UI')
  await expect(archivedHint, 'The reopened task is no longer archived.').toHaveCount(0)
  await openTask(page, 'Renew merged work UI')
  await expect(page.getByTestId('message-composer'), 'The reopened task shows its composer.').toBeVisible({ timeout: 10_000 })
  await expect(archivedHint, 'The reopened task is no longer archived.').toHaveCount(0)
  await backToBoard(page)
  expect(pastNumbers(reopenedRecord!)).toEqual([123, 501])
  await expectTaskIn(page, 'Renew merged work UI', 'Review')
  const reopenedFirst = el(`task-pr-link-${taskID}-123`)
  const reopenedSecond = el(`task-pr-link-${taskID}-501`)
  await expect(reopenedFirst, 'The reopened card keeps both merged PRs.').toBeVisible({ timeout: 10_000 })
  await expect(reopenedSecond, 'The reopened card keeps both merged PRs.').toBeVisible({ timeout: 10_000 })
  await expect(reopenedFirst).toHaveAttribute('data-accessibility-value', 'merged')
  await expect(reopenedSecond).toHaveAttribute('data-accessibility-value', 'merged')
  await reopenedSecond.scrollIntoViewIfNeeded()
  await attachScreenshot(page, RENEW, 'reopened-done-task-keeps-both-merged-prs')
  const persisted = record(playhouse, taskID)
  expect(persisted.status, "The reopening turn's completed outcome moves the task to Review, not back to Done.").toBe('Review')
  expect(pastNumbers(persisted)).toEqual([123, 501])
  // With the repository removed, the header shows both merged pull requests in one chip, alike a
  // repository chip, named by the repository folder.
  const removed = playhouse.cli<TaskRecord>('task', 'repository', 'remove', taskID, '--repo', primary)
  expect(removed.repositoryWorktrees?.length).toBe(0)
  expect(pastNumbers(removed)).toEqual([123, 501])
  await openTask(page, 'Renew merged work UI')
  const unplacedChip = el('task-header-pr-chip-primary')
  await expect(unplacedChip).toBeVisible({ timeout: 10_000 })
  await expect(el('task-header-pr-repository-primary'), 'The chip names the repository folder.').toHaveText('primary')
  expect((await box(el('task-header-pr-link-123'))).x + (await box(el('task-header-pr-link-123'))).width, 'Merged first.')
    .toBeLessThanOrEqual((await box(el('task-header-pr-link-501'))).x + 1)
  for (const number of [123, 501]) {
    const link = el(`task-header-pr-link-${number}`)
    expect(contains(await box(unplacedChip), await box(link)), "The repository's one chip holds both.").toBe(true)
    await expect(link).toHaveAttribute('data-accessibility-value', 'merged')
  }
  await expect(el('conversation-repository-chip-primary'), 'The repository left the task.').toHaveCount(0)
  await attachScreenshot(page, RENEW, 'merged-pull-requests-of-a-removed-repository-in-the-header')
  await attachElementScreenshot(el('conversation-header'), RENEW, 'the-headers-chips-for-a-removed-repositorys-pull-requests')
  await backToBoard(page)

  // Reopening a multi-repository Done task renews every repository whose worktree was removed.
  const multiID = createTask(playhouse, 'Renew both repositories UI', '--repo', primary, '--repo', secondary)
  await completeTaskWithFixtureAnswers(playhouse, page, multiID)
  const before = worktrees(playhouse, multiID)
  expect(playhouse.cli<TaskRecord>('task', 'move', multiID, 'Done').status).toBe('Done')
  const both = playhouse.cli<TaskRecord>('task', 'repository', 'renew', multiID, '--repo', primary)
  expect(both.status).toBe('In Progress')
  const after = both.repositoryWorktrees ?? []
  expect(after.length).toBe(2)
  before.forEach((previous, index) => {
    expect(after[index].repositoryPath).toBe(previous.repositoryPath)
    expect(after[index].worktreePath).not.toBe(previous.worktreePath)
    expect(existsSync(after[index].worktreePath), 'Each repository of the reopened task gets a fresh worktree.').toBe(true)
  })
  expect(both.pastRepositoryWorktrees?.length ?? 0, 'Records without a pull request leave no past link.').toBe(0)
  await expectTaskIn(page, 'Renew both repositories UI', 'In Progress')
  await completeTaskWithFixtureAnswers(playhouse, page, multiID, { prompt: 'Change both repositories.' })
})

const LINKED = 'test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails'
// case-contract: test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails | A worktree whose pull request can't be opened (its branch has no remote to publish to) doesn't stop Green or Merge from acting on a pull request the task already links by URL. Without such a link, choosing Merge in Review records the failed creation and follows nothing. With an open link-only pull request whose repository isn't checked out anywhere, choosing Merge still records the failed creation, then its pass clones the repository into the repository suggestions folder, adds a worktree on the pull request's existing head branch tracking origin, moves the pull request onto it and merges it once green; the task's own worktree keeps no pull request and the task stays in Review.
test('test_pull_request_mode_follows_url_linked_pull_request_when_creation_fails', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  const primary = playhouse.repository('primary')
  const suggestions = join(playhouse.dataDirectory, 'suggestions')
  mkdirSync(suggestions, { recursive: true })
  const remote = gitHubRemote(playhouse, 'mode-link-remote', ['pr-751'])
  // launchApp(defaultParent: suggestions): the repository suggestions folder the pass clones into.
  playhouse.cli('settings', 'set-parent', suggestions)
  const { page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const taskID = createTask(playhouse, 'Merge URL-linked PR UI', '--repo', primary, '--merge-target', `${primary}=main`)
  const taskEvents = (name: string, fields: { [key: string]: string } = {}) => events(playhouse, name, taskID, fields)
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  const own = worktrees(playhouse, taskID)[0].worktreePath
  await backToBoard(page)
  expect(record(playhouse, taskID).status).toBe('Review')

  // With nothing linked, a pull request that couldn't be opened isn't followed.
  await selectMode(page, taskID, 'merge')
  await expect.poll(() => taskEvents('task.review.auto_pr.failed', { trigger: 'mode' }).length, { timeout: 15_000, message: "Choosing Merge tries to open the task's pull request." }).toBeGreaterThan(0)
  expect(String(taskEvents('task.review.auto_pr.failed', { trigger: 'mode' })[0]?.error ?? '')).toContain('no Git remote configured for publishing')
  expect(await staysFalse(() => taskEvents('plugin.pull_request_mode.follow', { trigger: 'mode' }).length > 0, 2_000), 'Nothing is followed while no pull request is linked.').toBe(true)
  setSavedMode(playhouse, taskID, null)

  // An open pull request linked by URL alone, in a repository nothing has checked out.
  writeState(playhouse, `head.pr-751=751\n751=unmerged\n751.base=main\n751.remote=${remote}\nclone.playhouse-test/mode-link=${remote}\n`)
  playhouse.cli('task', 'pr', 'link', taskID, '--url', 'https://github.com/playhouse-test/mode-link/pull/751')
  const cardLink = el(`task-pr-link-${taskID}-751`)
  await expect(cardLink).toBeVisible({ timeout: 10_000 })
  await expect(cardLink).toHaveAttribute('aria-label', '#751')
  await pill(page, taskID).scrollIntoViewIfNeeded()
  const createButton = el(`task-create-pr-${taskID}`)
  await createButton.hover()
  await expect.poll(() => createButton.locator('.emphasis').evaluate(node => {
    const rect = node.getBoundingClientRect()
    return [...node.closest('[data-atom="Card"]')!
      .querySelectorAll('[data-testid^="task-pr-link-"], [data-testid^="task-token-usage-counter-"]')].every(other => {
        const r = other.getBoundingClientRect()
        return rect.right <= r.left || r.right <= rect.left || rect.bottom <= r.top || r.bottom <= rect.top
      })
  })).toBe(true)
  expect(await cardLink.evaluate(link => {
    const bounds = link.getBoundingClientRect(), hover = link.querySelector('.content')!.getBoundingClientRect()
    return hover.width <= bounds.width && hover.height <= bounds.height
  })).toBe(true)
  await attachScreenshot(page, LINKED, 'review-card-with-an-unpublishable-worktree-and-a-url-linked-pr')
  await attachElementScreenshot(el(`task-card-${taskID}`), LINKED, 'url-linked-pr-and-mode-picker-before-merge')
  await selectMode(page, taskID, 'merge')
  await expect.poll(() => taskEvents('task.review.auto_pr.failed', { trigger: 'mode' }).length, { timeout: 15_000, message: "The task's own pull request still can't be opened." }).toBe(2)
  await expect.poll(() => taskEvents('plugin.pull_request_mode.followed', { trigger: 'mode' }).length, { timeout: 60_000, message: 'Merge goes on to the URL-linked pull request.' }).toBeGreaterThan(0)
  expect(taskEvents('plugin.pull_request_mode.followed', { trigger: 'mode' }).at(-1)?.action).toBe('merged')
  // Its only pull request merged, the card shows the merged checkmark in place of the link.
  await expect(el(`task-complete-merged-pr-${taskID}`), 'The card shows the pull request merged.').toBeVisible({ timeout: 20_000 })
  await expect(el(`task-pr-link-${taskID}-751`)).toHaveCount(0)
  await el(`task-card-${taskID}`).scrollIntoViewIfNeeded()
  await attachScreenshot(page, LINKED, 'merge-cloned-checked-out-and-merged-the-url-linked-pr')
  await attachElementScreenshot(el(`task-card-${taskID}`), LINKED, 'merged-url-linked-pr-completes-the-card')
  const createLog = readText(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_CREATE_LOG'))
  expect(createLog).toContain('merged\t751\t')
  expect(createLog.includes('created\t'), 'The failed branch never reached gh pr create.').toBe(false)

  const clone = join(suggestions, 'mode-link')
  expect(existsSync(join(clone, '.git')), 'The missing repository is cloned into the suggestions folder.').toBe(true)
  const cloned = readText(ghFile(playhouse, 'PLAYHOUSE_E2E_GH_DETECT_LOG')).split('\n').filter(line => line.startsWith('clone\t')).map(line => line.split('\t'))
  expect(cloned.map(fields => fields[1])).toEqual(['playhouse-test/mode-link'])
  expect(cloned.length).toBe(1)
  expect(sameFile(cloned[0][2], clone)).toBe(true)
  expect(record(playhouse, taskID).status).toBe('Review')
  expect((record(playhouse, taskID).linkedPullRequests ?? []).map(link => link.number), 'The pull request moved onto its new worktree.').toEqual([])
  const records = worktrees(playhouse, taskID)
  expect(records.find(item => item.worktreePath === own)?.pullRequestNumber).toBeUndefined()
  const moved = records.find(item => item.pullRequestNumber === 751)
  expect(moved).toBeTruthy()
  expect(sameFile(moved!.repositoryPath, clone)).toBe(true)
  expect(moved!.branch).toBe('pr-751')
  expect(moved!.mergeTarget).toBe('main')
  expect(moved!.isPullRequestMerged).toBe(true)
  expect(git(moved!.worktreePath, 'rev-parse', '--abbrev-ref', '@{upstream}').trim()).toBe('origin/pr-751')
  expect(git(moved!.worktreePath, 'rev-parse', 'HEAD')).toBe(git(remote, 'rev-parse', 'refs/heads/pr-751'))
})

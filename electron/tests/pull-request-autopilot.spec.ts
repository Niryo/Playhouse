import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { existsSync, mkdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { alertNamed, attachElementScreenshot, attachScreenshot, card, expectTaskIn } from './support/board'
import { expectAutomaticMessageBubble } from './support/chatTurns'
import { git } from './support/git'
import { expect, test, type Playhouse } from './support/playhouse'
import { completeTaskWithFixtureAnswers } from './support/turns'

/**
 * Green mode's autopilot passes and PR creation through conflicts (PlayhouseUITests+Cases04):
 * the pull-request-mode plugin's passes over a linked pull request's checks, review threads and
 * merge conflicts, the fix turns they send through the task's provider, and PR creation for a
 * conflicted branch. The passes live in the daemon's PullRequestModeService and the fix turn goes
 * through the shared conversation path, so one representative provider (the Codex fixture, as
 * the native cases) covers them. Every GitHub call goes to the gh fixture
 * (scripts/fixtures/gh-fixture.sh); the Codex fixture holds each fix turn while
 * `<fixture>.hold-release` exists, until the case writes `<fixture>.turn-release`.
 */

type Row = Record<string, any>
const OVER_TITLE = { x: 24, y: 20 }
const fixtureURL = (number: number) => `https://github.com/playhouse-test/fixture/pull/${number}`

const record = (playhouse: Playhouse, id: string): Row => playhouse.cli('task', 'get', id)
const worktrees = (playhouse: Playhouse, id: string): Row[] => record(playhouse, id).repositoryWorktrees ?? []
const savedMode = (playhouse: Playhouse, taskID: string) =>
  playhouse.cli<{ state?: { [key: string]: unknown } }>('plugin', 'state', '--id', 'pull-request-mode').state?.[taskID] as string | undefined
const setSavedMode = (playhouse: Playhouse, taskID: string, mode: string) =>
  playhouse.cli('plugin', 'state', '--id', 'pull-request-mode', '--key', taskID, '--value', JSON.stringify(mode))
/** The daemon's diagnostics named `name` for a task (task IDs compared without case). */
const events = (playhouse: Playhouse, name: string, taskID: string, fields: { [key: string]: string } = {}): Row[] =>
  playhouse.diagnostics().filter(event => event.event === name && String(event.taskID).toUpperCase() === taskID.toUpperCase()
    && Object.entries(fields).every(([key, value]) => event[key] === value))
const readText = (path: string | undefined) => path && existsSync(path) ? readFileSync(path, 'utf8') : ''
const writeState = (playhouse: Playhouse, text: string) => writeFileSync(playhouse.env.PLAYHOUSE_E2E_GH_STATE_PATH!, text)
const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))
/** XCTAssertFalse(waitUntil(…)): the condition stays false for the whole period. */
async function staysFalse(check: () => boolean | Promise<boolean>, ms: number): Promise<boolean> {
  const end = Date.now() + ms
  while (Date.now() < end) {
    if (await check()) return false
    await sleep(250)
  }
  return !(await check())
}
/** The conversation's user messages, oldest first. */
const userMessages = (playhouse: Playhouse, taskID: string): string[] =>
  ((playhouse.cli('conversation', 'history', taskID).messages ?? []) as Row[]).filter(message => message.role === 'user').map(message => String(message.text ?? ''))
const lastUserMessage = (playhouse: Playhouse, taskID: string) => {
  const last = userMessages(playhouse, taskID).at(-1)
  expect(last, 'The conversation has a user message.').toBeDefined()
  return last!
}
const fixPromptCount = (playhouse: Playhouse, taskID: string) =>
  ((playhouse.cli('conversation', 'history', taskID).messages ?? []) as Row[]).filter(message => String(message.text ?? '').startsWith('Playhouse autopilot:')).length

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

async function openTask(page: Page, title: string) {
  await backToBoard(page)
  await card(page, title).click({ position: OVER_TITLE })
  await expect(page.getByTestId('task-view-title')).toHaveText(title, { timeout: 10_000 })
}

const pill = (page: Page, taskID: string) => page.getByTestId(`task-pr-mode-${taskID}`)
const option = (page: Page, taskID: string, mode: string) => page.getByTestId(`task-pr-mode-${mode}-${taskID}`)
const pillValue = (page: Page, taskID: string) => pill(page, taskID).getAttribute('data-value', { timeout: 1_000 }).catch(() => null)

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
  await backToBoard(page)
  const closed = pill(page, taskID)
  await expect(closed, 'The task card should show its PR mode pill.').toBeVisible({ timeout: 5_000 })
  await closed.scrollIntoViewIfNeeded()
  await closed.click()
  await (await settledOption(page, taskID, mode)).click()
  await expect.poll(() => pillValue(page, taskID), { timeout: 5_000, message: `The pill should fold back onto ${mode}.` }).toBe(mode)
}

/** activateOtherAppThenReturn: the window loses focus to no window of the app's own and comes back. */
async function leaveAndReturn(app: ElectronApplication) {
  const left = await app.evaluate(async ({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    window.minimize()
    const deadline = Date.now() + 5_000
    while (BrowserWindow.getFocusedWindow() && Date.now() < deadline) await new Promise(resolve => setTimeout(resolve, 50))
    const unfocused = BrowserWindow.getFocusedWindow() === null
    await new Promise(resolve => setTimeout(resolve, 200))
    window.restore()
    window.show()
    window.focus()
    return unfocused
  })
  expect(left, 'Another app comes to the front.').toBe(true)
}

/** The Codex fixture's held-turn files (makeCodexFixture's `.hold-release`, `.turn-active`, `.turn-release`). */
function heldTurns(executable: string) {
  const holdRelease = `${executable}.hold-release`, turnActive = `${executable}.turn-active`, turnRelease = `${executable}.turn-release`
  return {
    hold: () => writeFileSync(holdRelease, ''),
    unhold: () => rmSync(holdRelease, { force: true }),
    active: () => existsSync(turnActive),
    release: () => writeFileSync(turnRelease, 'Release the fixture turn.\n'),
    cleanup: () => { writeFileSync(turnRelease, 'Release the fixture turn.\n'); rmSync(holdRelease, { force: true }) }
  }
}

const AUTOPILOT = 'test_task_pr_autopilot_fixes_red_pull_request_until_green'
// case-contract: test_task_pr_autopilot_fixes_red_pull_request_until_green | `task pr status` reports each linked PR's check state, failing check names, and a green, red, or pending health, and reads unresolved review threads only when asked (`--review-threads`, as every autopilot pass does), so a PR-mode card's probe never reads them; the board colours each linked PR number green, red, or blue by that health and keeps the mode pill beside linked PRs. `task pr autopilot` is one pass of the pull-request-mode plugin's Green mode, which the plugin runs for its Green tasks when they reach Review, when Green is chosen for a task in Review, and on focus; a pass leaves a task inactive unless it sits in Review with a linked pull request. With checks still running it sends no turn, and the plugin re-probes only those Green PRs on a slow poll until they settle. When checks fail or review threads are unresolved it sends one visible Playhouse autopilot fix turn through the task's provider that names the failing checks and unresolved threads, asks the model to judge every comment critically and to reply to and resolve each thread whether or not it changes code, states outside the editable Green prompt that an unresolved review thread keeps the pull request red until it is resolved on GitHub (a pull request without threads gets no such line), and allows waiting-response for blockers it cannot fix (such as a GitHub outage or a Jira ticket the user must add); the task is In Progress during that turn and returns to Review when it reports completed. Once the PR is green autopilot sends nothing, never merges it, and resets its loop guard, so the same red state returning later (picked up by the focus probe) is fixed again. A fix turn that reports waiting-response stops the loop until the user sends the task back to Review, after which autopilot may try the red PR once more; a red state unchanged since the last fix moves the task to Waiting Response with a reason instead of being sent again, and the CLI case also drives the five-attempt cap to its Waiting Response stop after a fresh set of attempts (`--reset-attempts`, as choosing the mode again passes). A check rerun counts only by its latest run, as on GitHub: a failure followed by a newer success reads green with no failing checks, a success followed by a newer failure reads red naming the check, and same-named checks from different workflows stay separate (one failing workflow still reads red, failing names listed once), as do commit status contexts by context and untimed entries by rollup order. The pull-request-mode plugin's service runs these passes itself and records each follow: when Green is chosen for a task in Review, when a Green task reaches Review, on the slow poll while checks run, and on focus through its throttle (the CLI case counts three focus events within the cooldown as one follow at once and one when it ends); each pass records its result, and a pass skipped because the turn that moved the task to Review still holds it is looked at again on the poll. A pass the plugin started (`--confirm-with pull-request-mode`) asks it again right before merging or sending a fix turn, so a Green task's `--merge` pass merges nothing and reports inactive, and `--confirm-with` with no plugin id is invalid_argument. A shared status probe (`task pr status --shared`, as the card's plugins probe) shares a probe already running, so two at once ask GitHub once, and reuses its answer for a few seconds, while an explicit read always asks GitHub and leaves the shared answer alone; creating a task's pull requests or running a pass forgets the shared answer, and a failed probe is not kept.
test('test_task_pr_autopilot_fixes_red_pull_request_until_green', async ({ playhouse }) => {
  test.setTimeout(420_000)
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  playhouse.env.PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS = '2'
  const callLog = playhouse.env.PLAYHOUSE_E2E_GH_CALL_LOG!
  const setPullRequest = (checks: string, threads = 0) => writeState(playhouse, `801=unmerged\n801.checks=${checks}\n801.threads=${threads}\n`)
  const turns = heldTurns(executable)
  setPullRequest('pending')
  const primary = playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  let { app, page } = await launch(playhouse)
  try {
    const taskID = playhouse.cli('task', 'create', '--title', 'PR autopilot UI', '--repo', primary, '--merge-target', `${primary}=main`,
      '--prompt', 'Fixture task description.').id as string
    // A PR-mode task, PR chosen rather than the default.
    setSavedMode(playhouse, taskID, 'pr')
    /** Holds the next autopilot fix turn, checks the task while it runs, then reports `outcome`. */
    const driveFixTurn = async (outcome: string, whileHeld: () => Promise<void> | void) => {
      await expect.poll(turns.active, { timeout: 20_000, message: 'Autopilot should send a fix turn for the red pull request.' }).toBe(true)
      await whileHeld()
      expect(playhouse.cli('task', 'outcome', taskID, outcome).outcome).toBe(outcome)
      turns.release()
      await expect.poll(turns.active, { timeout: 10_000 }).toBe(false)
    }
    const follows = (trigger: string) => events(playhouse, 'plugin.pull_request_mode.follow', taskID, { trigger }).length
    const missing = playhouse.cliFailure('task', 'pr', 'autopilot', '00000000-0000-0000-0000-000000000000')
    expect([missing.status, missing.code]).toEqual([3, 'not_found'])
    await completeTaskWithFixtureAnswers(playhouse, page, taskID)
    await backToBoard(page)
    await expect(page.getByTestId(`task-card-${taskID}`)).toBeVisible({ timeout: 10_000 })
    await app.close()
    playhouse.seedTaskPullRequest(taskID, 801, fixtureURL(801))

    // A shared probe (as the card's plugins make on focus and on moves) shares a running probe and
    // reuses its answer for a while; an explicit read always asks. The window is closed here so
    // only these reads reach GitHub.
    const cache = { PLAYHOUSE_E2E_PR_STATUS_CACHE_SECONDS: '60' }
    const probes = () => readText(callLog).split('\n').filter(line => line === '801').length
    const health = (...args: string[]) => (playhouse.cliWith<Row[]>(cache, 'task', 'pr', 'status', taskID, ...args) ?? [])[0]?.health as string | undefined
    // Start from no shared answer: with PR 801 linked, nothing is created.
    playhouse.cliWith(cache, 'task', 'pr', 'create', taskID, '--if-needed')
    writeFileSync(callLog, '')
    setPullRequest('failure')
    const together = [0, 1].map(() => playhouse.startCLI(cache, 'task', 'pr', 'status', taskID, '--shared'))
    const healths = await Promise.all(together.map(async run => ((await run.finish()).response.result ?? [])[0]?.health ?? 'none'))
    expect(healths).toEqual(['red', 'red'])
    expect(probes(), 'Two shared probes at once ask GitHub once.').toBe(1)
    setPullRequest('success')
    expect(health('--shared'), 'A shared probe within the cache\'s life reuses the answer.').toBe('red')
    expect(probes()).toBe(1)
    expect(health(), 'An explicit read always asks GitHub.').toBe('green')
    expect(probes()).toBe(2)
    expect(health('--shared'), 'An explicit read leaves the shared answer alone.').toBe('red')
    playhouse.cliWith(cache, 'task', 'pr', 'create', taskID, '--if-needed')
    expect(health('--shared'), "Creating a task's pull requests forgets its shared answer.").toBe('green')
    expect(probes()).toBe(3)
    setPullRequest('pending')
    expect(playhouse.cliWith(cache, 'task', 'pr', 'autopilot', taskID).action).toBe('pending')
    rmSync(playhouse.env.PLAYHOUSE_E2E_GH_STATE_PATH!)
    const failed = playhouse.cliFailureWith(cache, 'task', 'pr', 'status', taskID, '--shared')
    expect([failed.status, failed.code]).toEqual([1, 'operation_failed'])
    setPullRequest('pending')
    expect(health('--shared'), "A pass forgets the shared answer, and a failed probe isn't kept.").toBe('pending')
    expect(events(playhouse, 'task.pr.status.shared', taskID).length, 'The reused answers are recorded.').toBeGreaterThan(0)
    writeFileSync(callLog, '')

    // Pending checks: the PR number turns blue, and no fix turn is sent.
    ;({ app, page } = await launch(playhouse))
    const el = (id: string) => page.getByTestId(id)
    const prLink = el(`task-pr-link-${taskID}-801`)
    const taskCard = el(`task-card-${taskID}`)
    await expect(prLink).toBeVisible({ timeout: 10_000 })
    await expect(prLink, 'Running checks should colour the PR number blue.').toHaveAttribute('data-accessibility-value', 'pending', { timeout: 15_000 })
    expect(readText(callLog).includes('threads 801'), "A PR-mode card's probe leaves review threads alone.").toBe(false)
    const modePill = pill(page, taskID)
    await expect(modePill, 'A linked PR keeps the mode pill beside it.').toBeVisible({ timeout: 5_000 })
    expect(await pillValue(page, taskID), "The pill shows the task's own chosen mode.").toBe('pr')
    expect((await modePill.boundingBox())!.height).toBeGreaterThanOrEqual(30)
    await taskCard.scrollIntoViewIfNeeded()
    await attachScreenshot(page, AUTOPILOT, 'pending-checks-colour-the-pr-number-blue')
    await attachElementScreenshot(taskCard, AUTOPILOT, 'pending-checks-colour-the-pr-number-blue-card')

    // A rerun counts only by its latest run, as on GitHub.
    for (const [checks, state, failing] of [['rerun-success', 'success', []], ['rerun-failure', 'failure', ['fixture-ci']], ['workflows', 'failure', ['build']],
      ['workflows-failing', 'failure', ['build']], ['statuses', 'success', []], ['untimed', 'success', []]] as [string, string, string[]][]) {
      setPullRequest(checks)
      const status = playhouse.cli<Row[]>('task', 'pr', 'status', taskID)
      expect(status[0]?.checks, checks).toBe(state)
      expect(status[0]?.failingChecks, checks).toEqual(failing)
    }
    setPullRequest('failure', 1)
    expect(playhouse.cli<Row[]>('task', 'pr', 'status', taskID, '--review-threads')[0]?.unresolvedReviewThreads, '--review-threads reads them.').toBe(1)
    writeFileSync(callLog, '')
    setPullRequest('pending')

    // Autopilot on while checks run: no fix turn, only the slow poll.
    await selectMode(page, taskID, 'autopilot')
    await expect.poll(() => savedMode(playhouse, taskID), { timeout: 5_000, message: "Turning autopilot on should persist in the plugin's state." }).toBe('autopilot')
    await expect.poll(() => readText(callLog).includes('threads 801'), { timeout: 15_000, message: "Autopilot reads the PR's review threads." }).toBe(true)
    turns.hold()
    expect(await staysFalse(turns.active, 5_000), 'Pending checks must not start a fix turn.').toBe(true)
    expect(record(playhouse, taskID).status).toBe('Review')
    expect(lastUserMessage(playhouse, taskID).startsWith('Playhouse autopilot:')).toBe(false)
    // The plugin's service did this itself, on the mode change and then on its slow poll.
    expect(follows('mode'), 'Choosing Green in Review makes the plugin follow the task.').toBeGreaterThanOrEqual(1)
    await expect.poll(() => follows('poll'), { timeout: 15_000, message: 'Running checks are followed on the slow poll.' }).toBeGreaterThanOrEqual(1)
    await expect.poll(() => events(playhouse, 'plugin.pull_request_mode.followed', taskID, { trigger: 'poll', action: 'pending' }).length,
      { timeout: 15_000, message: "The poll's pass records that the checks are still pending." }).toBeGreaterThan(0)

    // Red: failing checks and unresolved threads, found by the poll, make autopilot send a fix turn.
    setPullRequest('failure', 2)
    await driveFixTurn('completed', async () => {
      await expect.poll(() => record(playhouse, taskID).status, { timeout: 10_000, message: 'A fix turn brings the task back to In Progress.' }).toBe('In Progress')
      await expect(prLink, 'Failing checks should colour the PR number red.').toHaveAttribute('data-accessibility-value', 'red', { timeout: 10_000 })
      const prompt = lastUserMessage(playhouse, taskID)
      expect(prompt.startsWith('Playhouse autopilot:'), prompt).toBe(true)
      for (const expected of ['#801', 'failing checks: fixture-ci', '2 unresolved review threads', 'critically', 'reply', 'resolve',
        'keeps the pull request red until it is resolved on GitHub', 'waiting-response', 'Jira']) {
        expect(prompt.includes(expected), `The fix prompt should mention ${expected}: ${prompt}`).toBe(true)
      }
      await taskCard.scrollIntoViewIfNeeded()
      await attachScreenshot(page, AUTOPILOT, 'autopilot-moved-the-red-prs-task-back-to-in-progress-with-a-fix-turn')
      await attachElementScreenshot(taskCard, AUTOPILOT, 'failing-checks-colour-the-pr-number-red-card')
      // The fix is pushed: the threads are answered and resolved, and CI reruns.
      setPullRequest('pending')
    })
    await expectTaskIn(page, 'PR autopilot UI', 'Review')
    await expect(prLink, 'Rerunning checks after the fix should show blue.').toHaveAttribute('data-accessibility-value', 'pending', { timeout: 20_000 })
    // CI passes; the plugin's slow poll, not a focus change, notices: its pass reads the review
    // threads, finds the PR green and resets the loop guard.
    const threadReads = () => readText(callLog).split('\n').filter(line => line === 'threads 801').length
    const readsBeforeGreen = threadReads()
    setPullRequest('success')
    await expect(prLink, 'Passing checks should colour the PR number green.').toHaveAttribute('data-accessibility-value', 'green', { timeout: 20_000 })
    const fixPrompts = fixPromptCount(playhouse, taskID)
    await taskCard.scrollIntoViewIfNeeded()
    await attachScreenshot(page, AUTOPILOT, 'autopilot-fixed-the-pr-and-its-number-turned-green')
    await attachElementScreenshot(taskCard, AUTOPILOT, 'the-pr-number-turned-green-card')

    // The same red state as the first fix returns after green; the focus probe picks it up, green
    // reset the loop guard so it is fixed again, and the model stops the loop. The guard reset is
    // that poll's pass, which reads review threads; let it finish first.
    await expect.poll(threadReads, { timeout: 15_000, message: "Green should run the plugin's pass that resets the loop guard." }).toBeGreaterThanOrEqual(readsBeforeGreen + 1)
    setPullRequest('failure', 2)
    const focusFollows = follows('focus')
    await leaveAndReturn(app)
    await expect.poll(() => follows('focus'), { timeout: 15_000, message: 'Coming back to the app makes the plugin follow its Green task in Review.' }).toBeGreaterThan(focusFollows)
    await driveFixTurn('waiting-response', () => {
      expect(lastUserMessage(playhouse, taskID).startsWith('Playhouse autopilot:')).toBe(true)
    })
    turns.unhold()
    await expectTaskIn(page, 'PR autopilot UI', 'Waiting Response')
    expect(fixPromptCount(playhouse, taskID), 'A green PR needs no fix turn; only the red-again state sends one.').toBe(fixPrompts + 1)
    await attachScreenshot(page, AUTOPILOT, 'a-fix-turn-that-reports-waiting-response-stops-the-autopilot-loop')

    // The user sends the task back to Review: autopilot tries the still-red PR once more, and when
    // that fix changes nothing it stops with a reason.
    await openTask(page, 'PR autopilot UI')
    await expectAutomaticMessageBubble(page, playhouse, taskID, 'Playhouse autopilot:')
    await attachScreenshot(page, AUTOPILOT, 'autopilot-fix-prompt-shown-as-an-automatic-playhouse-message')
    // The task passes through Review only until the board runs autopilot again, so the fix-turn
    // wait below, not this status, proves autopilot picked it back up.
    await completeTaskWithFixtureAnswers(playhouse, page, taskID, { expectedFinalStatus: 'In Progress', whileHeld: () => turns.hold() })
    await backToBoard(page)
    await expect.poll(() => follows('review'), { timeout: 15_000, message: 'Reaching Review makes the plugin follow its Green task.' }).toBeGreaterThanOrEqual(1)
    await driveFixTurn('completed', () => {})
    turns.unhold()
    await expect.poll(() => record(playhouse, taskID).status, { timeout: 30_000, message: 'An unchanged red state should stop autopilot in Waiting Response.' }).toBe('Waiting Response')
    const reason = String(record(playhouse, taskID).statusMessage ?? '')
    expect(reason.includes('nothing changed'), reason).toBe(true)
    expect(fixPromptCount(playhouse, taskID)).toBe(fixPrompts + 2)
    await expectTaskIn(page, 'PR autopilot UI', 'Waiting Response')
    await taskCard.scrollIntoViewIfNeeded()
    await attachScreenshot(page, AUTOPILOT, 'autopilot-stops-with-a-reason-when-nothing-changed-since-its-last-fix')
    await attachElementScreenshot(taskCard, AUTOPILOT, 'autopilot-stops-with-a-reason-card')

    // A pass the plugin started asks it again before it merges: with the mode no longer Merge, it
    // merges nothing.
    setPullRequest('success')
    expect(playhouse.cli('task', 'move', taskID, 'Review').status).toBe('Review')
    // The move to Review starts the plugin's own pass; until it lets go of the task, a second pass
    // skips it without asking the plugin, so ask again until one is declined.
    await expect.poll(() => {
      const declined = playhouse.cli('task', 'pr', 'autopilot', taskID, '--merge', '--confirm-with', 'pull-request-mode')
      expect(declined?.action, "A Green task's merge pass merges nothing.").toBe('inactive')
      return events(playhouse, 'plugin.pull_request_mode.declined', taskID, { action: 'merge' }).length > 0
    }, { timeout: 20_000, message: 'The plugin declined the merge for a Green task.' }).toBe(true)
    await expect(prLink, 'The declined pass leaves the linked PR on the card.').toBeVisible({ timeout: 10_000 })
    expect(await staysFalse(async () => await prLink.getAttribute('data-accessibility-value').catch(() => null) === 'merged', 3_000), 'The declined pass merged nothing.').toBe(true)
    const missingPlugin = playhouse.cliFailure('task', 'pr', 'autopilot', taskID, '--confirm-with')
    expect([missingPlugin.status, missingPlugin.code]).toEqual([2, 'invalid_argument'])
    await expectTaskIn(page, 'PR autopilot UI', 'Review')
    await taskCard.scrollIntoViewIfNeeded()
    await attachElementScreenshot(taskCard, AUTOPILOT, 'a-green-tasks-merge-pass-merges-nothing-card')
  } finally {
    turns.cleanup()
  }
})

const GREEN = 'test_green_mode_fixes_pull_request_conflicts_with_custom_prompts'
// case-contract: test_green_mode_fixes_pull_request_conflicts_with_custom_prompts | Green mode fixes a pull request's merge conflicts, so the task card needs no separate conflict action: an autopilot pass for a task in Review whose linked pull request conflicts with its base branch, with passing checks and one unresolved review thread, sends one visible Playhouse autopilot fix turn through the task's provider that names the merge conflicts and the thread, carries the Green prompt's guidance, states that an unresolved review thread keeps the pull request red until it is resolved on GitHub even when the Green prompt is changed, tells the agent to merge the pull request's base branch into the task branch and resolve the conflicts by the Merge conflict resolution prompt, and keeps Playhouse's commit and waiting-response rules after them. With both prompts changed in Settings, the turn carries the changed guidance instead of the defaults. The task is In Progress during the turn and returns to Review when it reports completed, and a red pull request without conflicts or review threads gets no merge conflict or review thread instructions. In the window, the conflicting pull request's number shows red with no conflict action beside it, choosing Green for the task sends that fix turn, and the conversation shows it as an automatic Playhouse message.
test('test_green_mode_fixes_pull_request_conflicts_with_custom_prompts', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.ghFixture([])
  playhouse.env.PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS = '2'
  const turns = heldTurns(executable)
  writeState(playhouse, '803=conflicting\n803.checks=success\n803.threads=1\n')
  const primary = playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  let { app, page } = await launch(playhouse)
  try {
    const taskID = playhouse.cli('task', 'create', '--title', 'Green conflicts UI', '--repo', primary, '--merge-target', `${primary}=main`,
      '--prompt', 'Fixture task description.').id as string
    await completeTaskWithFixtureAnswers(playhouse, page, taskID)
    await backToBoard(page)
    await expect(page.getByTestId(`task-card-${taskID}`)).toBeVisible({ timeout: 10_000 })
    await app.close()
    playhouse.seedTaskPullRequest(taskID, 803, fixtureURL(803))
    const greenGuidance = 'Fix only what the failing checks and conflicts require, and keep each commit small.'
    const conflictGuidance = "When both sides changed the same lines, keep the base branch's behavior and reapply the task's change on top."
    playhouse.cli('settings', 'set-prompt', 'green', '--text', greenGuidance)
    playhouse.cli('settings', 'set-prompt', 'merge-conflicts', '--text', conflictGuidance)
    /** Holds the next fix turn, checks its prompt while it runs, then reports completed. */
    const driveFixTurn = async (whileHeld: (prompt: string) => Promise<void> | void) => {
      await expect.poll(turns.active, { timeout: 20_000, message: 'Green should send a fix turn for the red pull request.' }).toBe(true)
      await expect.poll(() => record(playhouse, taskID).status, { timeout: 10_000, message: 'A fix turn brings the task back to In Progress.' }).toBe('In Progress')
      const prompt = lastUserMessage(playhouse, taskID)
      expect(prompt.startsWith('Playhouse autopilot:'), prompt).toBe(true)
      await whileHeld(prompt)
      playhouse.cli('task', 'outcome', taskID, 'completed')
      turns.release()
      await expect.poll(turns.active, { timeout: 10_000 }).toBe(false)
      await expect.poll(() => record(playhouse, taskID).status, { timeout: 20_000, message: 'Reporting completed returns the task to Review.' }).toBe('Review')
    }

    // The conflicting pull request shows red, with no separate conflict action.
    ;({ app, page } = await launch(playhouse))
    const prLink = page.getByTestId(`task-pr-link-${taskID}-803`)
    const taskCard = page.getByTestId(`task-card-${taskID}`)
    await expect(prLink).toBeVisible({ timeout: 10_000 })
    await expect(prLink, "A conflicting pull request's number shows red.").toHaveAttribute('data-accessibility-value', 'red', { timeout: 15_000 })
    await expect(page.locator('[data-testid^="task-resolve-pr-conflicts-"]'), 'The task card offers no separate conflict action; Green fixes conflicts.').toHaveCount(0)
    await taskCard.scrollIntoViewIfNeeded()
    await attachElementScreenshot(taskCard, GREEN, 'a-conflicting-pr-shows-red-with-no-conflict-action-card')

    // Choosing Green sends the fix turn with the conflict steps and the changed prompts.
    turns.hold()
    await selectMode(page, taskID, 'autopilot')
    await driveFixTurn(async prompt => {
      for (const expected of ['#803', 'merge conflicts with its base branch', '1 unresolved review thread', greenGuidance,
        'keeps the pull request red until it is resolved on GitHub',
        "Merge conflicts: merge the pull request's base branch into the task branch", conflictGuidance,
        'Playhouse pushes the task branch when you report `completed`', 'waiting-response']) {
        expect(prompt.includes(expected), `The fix prompt should carry ${expected}: ${prompt}`).toBe(true)
      }
      const green = prompt.indexOf(greenGuidance), conflicts = prompt.indexOf(conflictGuidance), rules = prompt.indexOf('waiting-response')
      expect(green >= 0 && conflicts >= 0 && rules >= 0).toBe(true)
      expect(green < conflicts && conflicts < rules, "Green guidance, then the conflict steps, then Playhouse's rules.").toBe(true)
      expect(prompt.includes('critically'), 'A changed Green prompt replaces the default guidance.').toBe(false)
      expect(prompt.includes('Preserve the intended changes from both sides'), 'A changed conflict prompt replaces the default guidance.').toBe(false)
      await attachScreenshot(page, GREEN, 'green-sent-a-fix-turn-for-the-conflicting-pr')
      // The agent merges the base branch, resolves the conflicts and pushes; CI reruns.
      writeState(playhouse, '803=unmerged\n803.checks=pending\n')
    })

    // Failing checks without conflicts, with the default prompts: no conflict steps.
    playhouse.cli('settings', 'reset-prompt', 'green')
    playhouse.cli('settings', 'reset-prompt', 'merge-conflicts')
    await expect(prLink, 'Rerunning checks after the fix show blue.').toHaveAttribute('data-accessibility-value', 'pending', { timeout: 20_000 })
    await attachScreenshot(page, GREEN, 'after-the-fix-turn-the-card-shows-the-rerunning-checks-in-blue')
    await attachElementScreenshot(taskCard, GREEN, 'after-the-fix-turn-the-card-shows-the-rerunning-checks-in-blue-card')
    writeState(playhouse, '803=unmerged\n803.checks=failure\n803.threads=0\n')
    await driveFixTurn(prompt => {
      expect(prompt.includes('failing checks: fixture-ci'), prompt).toBe(true)
      expect(prompt.includes('critically'), `The default Green guidance is back: ${prompt}`).toBe(true)
      expect(prompt.includes('Merge conflicts:'), `A pull request without conflicts gets no conflict steps: ${prompt}`).toBe(false)
      expect(prompt.includes('Review threads:'), `A pull request without review threads gets no review thread line: ${prompt}`).toBe(false)
      writeState(playhouse, '803=unmerged\n803.checks=pending\n')
    })
    turns.unhold()

    await openTask(page, 'Green conflicts UI')
    const bubble = await expectAutomaticMessageBubble(page, playhouse, taskID, 'Merge conflicts:')
    await bubble.scrollIntoViewIfNeeded()
    await attachElementScreenshot(bubble, GREEN, 'greens-conflict-fix-turn-shown-as-an-automatic-playhouse-message')
  } finally {
    turns.cleanup()
  }
})

const CONFLICTS = 'test_task_pr_conflicts_detect_without_mutation'
// case-contract: test_task_pr_conflicts_detect_without_mutation | The real Git CLI detects merge conflicts without mutation, and PR creation still publishes the task branch and reaches the normal GitHub CLI path; conflicts do not block PR creation. PR creation writes its description with the task's provider, sending the Pull request description prompt, changed in Settings here, followed by the task title and the conversation. CLI/XPC resolves staged conflicts locally without pushing and commits and pushes a staged resolution without changing the target. The paired UI confirms PR creation proceeds for a conflicted branch, and once the conflicting PR is linked its number shows red with no separate conflict action beside it.
test('test_task_pr_conflicts_detect_without_mutation', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  // The fixture gh fails the first create, so the click reaches the normal GitHub CLI failure
  // without depending on an installed gh or its sign-in.
  playhouse.ghFixture([])
  writeFileSync(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH!, '1')
  const cooldown = Number(playhouse.env.PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS) * 1_000
  const primary = playhouse.repository('primary')
  playhouse.cli('settings', 'set-parent', dirname(primary))
  const { app, page } = await launch(playhouse)
  const created = playhouse.cli('task', 'create', '--title', 'PR conflict choice UI', '--prompt', 'Fixture task description.', '--repo', primary,
    '--merge-target', `${primary}=main`)
  const taskID = created.id as string
  // Manual, the default, kept explicit: this case drives the manual PR path.
  setSavedMode(playhouse, taskID, 'manual')
  expect(created.repositoryWorktrees?.[0], 'The task has its repository worktree record.').toBeTruthy()
  await completeTaskWithFixtureAnswers(playhouse, page, taskID)
  const completedRecord = worktrees(playhouse, taskID)[0]
  const worktree = completedRecord.worktreePath as string

  const conflictPath = 'playhouse-pr-conflict-fixture.txt'
  writeFileSync(join(primary, conflictPath), 'target branch version\n')
  git(primary, 'add', conflictPath)
  git(primary, 'commit', '-m', 'Update PR target fixture')
  writeFileSync(join(worktree, conflictPath), 'task branch version\n')
  git(worktree, 'add', conflictPath)
  git(worktree, 'commit', '-m', 'Update task branch fixture')
  const branchHead = git(worktree, 'rev-parse', 'HEAD').trim()
  const targetHead = git(primary, 'rev-parse', 'main').trim()
  const remote = join(playhouse.root, 'fixtures', 'pr-conflict-origin.git')
  expect(existsSync(remote), 'Each case should start with an isolated bare remote fixture.').toBe(false)
  mkdirSync(remote, { recursive: true })
  git(remote, 'init', '--bare')
  git(primary, 'remote', 'add', 'origin', remote)
  git(primary, 'push', '--set-upstream', 'origin', 'main')
  expect(playhouse.cli('task', 'pr', 'conflicts', taskID).repositories).toEqual([playhouse.stored(primary)])
  expect(git(worktree, 'rev-parse', 'HEAD').trim(), 'Conflict detection must leave the task branch unchanged.').toBe(branchHead)
  expect(git(primary, 'rev-parse', 'main').trim(), 'Conflict detection must leave the target branch unchanged.').toBe(targetHead)
  expect(readFileSync(join(worktree, conflictPath), 'utf8')).toBe('task branch version\n')
  expect(readFileSync(join(primary, conflictPath), 'utf8')).toBe('target branch version\n')

  // PR creation writes its description with the changed Pull request description prompt.
  const descriptionPrompt = 'Write a very concise GitHub pull request description. Format it as a changelog with Added, Changed and Fixed sections.'
  playhouse.cli('settings', 'set-prompt', 'pr-description', '--text', descriptionPrompt)

  await backToBoard(page)
  const prButton = page.getByTestId(`task-create-pr-${taskID}`)
  await expect(prButton).toBeVisible({ timeout: 5_000 })
  await prButton.scrollIntoViewIfNeeded()
  await prButton.click()
  const failureAlert = alertNamed(page, 'Pull request operation failed')
  await expect(failureAlert, 'PR creation should reach the fixture GitHub CLI failure after the task branch is published.').toBeVisible({ timeout: 10_000 })
  await expect(failureAlert.getByText(/^Resolve conflicts/), 'Conflicts must no longer block PR creation.').toHaveCount(0)
  await expect(failureAlert, 'The failure should come from the normal GitHub CLI create call, not a conflict preflight.')
    .toContainText("GitHub CLI couldn't complete the request. fixture GitHub create failure")
  await attachScreenshot(page, CONFLICTS, 'pr-creation-for-a-conflicted-branch-reaches-the-github-cli')
  await failureAlert.getByRole('button', { name: 'OK' }).click()
  const createCalls = readText(playhouse.env.PLAYHOUSE_E2E_GH_CREATE_LOG)
  const normalized = (path: string) => { try { return realpathSync(path) } catch { return path } }
  const failedCreateDirectories = createCalls.split('\n').filter(line => line.startsWith('failed\t')).map(line => normalized(line.split('\t')[1]))
  expect(failedCreateDirectories, `gh pr create should have run once in the task worktree: ${createCalls}`).toEqual([normalized(worktree)])
  expect(git(worktree, 'rev-parse', 'HEAD').trim()).toBe(branchHead)
  expect(git(primary, 'rev-parse', 'main').trim()).toBe(targetHead)
  const branch = completedRecord.branch as string
  expect(git(primary, 'ls-remote', '--heads', 'origin', branch).trim(), 'A conflicted task branch should still be published for PR creation.')
    .toBe(`${branchHead}\trefs/heads/${branch}`)
  await expect(prButton).toBeEnabled({ timeout: 10_000 })
  expect(worktrees(playhouse, taskID)[0].pullRequestNumber).toBeUndefined()

  const turnPrompts = readText(`${executable}.turn-starts`).split('\n').filter(Boolean)
    .map(line => { try { return String(JSON.parse(line).text ?? '') } catch { return '' } })
  const summaryPrompt = turnPrompts.filter(text => text.startsWith('Write a very concise GitHub pull request description.')).at(-1)
  expect(summaryPrompt, 'PR creation should ask the provider for its description.').toBeDefined()
  expect(summaryPrompt!.startsWith(`${descriptionPrompt}\n\nTask: PR conflict choice UI\n\nConversation:\n`), summaryPrompt).toBe(true)

  // The fixture creates PR 501 on the retry and reports it conflicting: once it is linked, the
  // board's review probe colours its number red, with no conflict action.
  writeState(playhouse, '501=conflicting\n')
  await prButton.click()
  const linkedPR = page.getByTestId(`task-pr-link-${taskID}-501`)
  await expect(linkedPR, 'The retried PR creation should link the fixture PR.').toBeVisible({ timeout: 15_000 })
  expect(worktrees(playhouse, taskID)[0].pullRequestNumber).toBe(501)
  await expect.poll(async () => {
    if (await linkedPR.getAttribute('data-accessibility-value') === 'red') return true
    await leaveAndReturn(app)
    const deadline = Date.now() + cooldown + 1_000
    while (Date.now() < deadline) {
      if (await linkedPR.getAttribute('data-accessibility-value') === 'red') return true
      await sleep(200)
    }
    return false
  }, { timeout: 20_000, message: "The linked conflicting PR's number should show red." }).toBe(true)
  await expect(page.locator('[data-testid^="task-resolve-pr-conflicts-"]'), 'The card offers no separate conflict action; Green mode fixes conflicts.').toHaveCount(0)
  await page.getByTestId(`task-card-${taskID}`).scrollIntoViewIfNeeded()
  await attachElementScreenshot(page.getByTestId(`task-card-${taskID}`), CONFLICTS, 'a-linked-conflicting-pr-shows-red-with-no-conflict-action-card')
})

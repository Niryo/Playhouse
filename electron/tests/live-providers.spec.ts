import type { ElectronApplication, Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { holdRepositoryAllocationLock, repositoryFixture } from './support/repositories'
import { openTask, returnToBoard, revealWholeTranscript, scrollMetrics, scrollView, wheel } from './support/transcript'
import { taskRecord, taskStatus } from './support/transcript-turns'
import { sendFromComposer } from './support/turns'

/**
 * The native cases' live-provider branches (isLiveIntegration in PlayhouseUITests+Cases02, 11 and
 * 19) in the Electron window: real turns on this machine's signed-in Claude Code or Codex. They use
 * the account, so playwright.config.ts leaves them out unless scripts/test-electron-live.sh asks for
 * them; the fixture half of each case runs in its own spec on every run.
 */

const provider = process.env.PLAYHOUSE_LIVE_PROVIDER as 'claude' | 'codex'

/** The profile keeps its own store, but its provider is the machine's own, signed in. */
function useRealProvider(playhouse: Playhouse) {
  expect(['claude', 'codex'], 'PLAYHOUSE_LIVE_PROVIDER names the provider to run.').toContain(provider)
  delete playhouse.env[provider === 'claude' ? 'PLAYHOUSE_E2E_CLAUDE_EXECUTABLE' : 'PLAYHOUSE_E2E_CODEX_EXECUTABLE']
  if (provider === 'codex') {
    const home = process.env.CODEX_HOME || join(homedir(), '.codex')
    expect(existsSync(join(home, 'auth.json')), 'Live Codex cases need a signed-in Codex home.').toBe(true)
    playhouse.env.CODEX_HOME = home
  }
}

/**
 * launchApp(defaultParent:): the suggestion folder is saved before the window opens. Without it the
 * provider's `workspace repos list` is refused, and it may stop to ask for the setting.
 */
function liveRepositories(playhouse: Playhouse) {
  const repositories = repositoryFixture(playhouse)
  playhouse.cli('settings', 'set-parent', repositories.parent)
  return repositories
}

/**
 * Claude's shell helpers outlive a stopped turn and spin once their folder is deleted, so whatever
 * still runs inside the case's own profile stops before the profile is removed.
 */
test.afterEach(({ playhouse }) => {
  const root = realpathSync(playhouse.root)
  const listed = spawnSync('lsof', ['-a', '-u', String(process.getuid!()), '-d', 'cwd', '-Fpcn'], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 }).stdout ?? ''
  let pid = 0, command = ''
  for (const line of listed.split('\n')) {
    if (line[0] === 'p') pid = Number(line.slice(1))
    else if (line[0] === 'c') command = line.slice(1)
    else if (line[0] === 'n' && line.slice(1).startsWith(root + '/') && /^(zsh|bash|sh|sleep)$/.test(command)) {
      console.warn(`Stopped a leftover ${command} (${pid}) in ${line.slice(1)}`)
      try { process.kill(pid, 'SIGKILL') } catch {}
    }
  }
})

async function open(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  return { app, page }
}

const composer = (page: Page) => page.getByTestId('message-composer')
const composerText = async (page: Page) => (await composer(page).getAttribute('data-accessibility-value')) ?? ''
const activities = (playhouse: Playhouse, taskID: string): Record<string, any>[] => playhouse.cli('conversation', 'history', taskID).activities ?? []

const CONTROLS = 'live_conversation_turn_controls'
test(CONTROLS, async ({ playhouse }) => {
  test.setTimeout(480_000)
  useRealProvider(playhouse)
  const { primary } = liveRepositories(playhouse)
  const { page } = await open(playhouse)
  const title = 'Live turn controls'
  const taskID = playhouse.createTaskFixture(title, { roots: [primary] })
  await openTask(page, title)
  // The window is already open when the CLI switches the task, as natively: its send must run the
  // new provider's model.
  expect(playhouse.cli('conversation', 'provider', taskID, 'set', provider).conversationProvider).toBe(provider)
  await expect.poll(async () => (await page.getByTestId('conversation-provider-menu').getAttribute('aria-label')) ?? '', { timeout: 10_000 })
    .toContain(provider === 'claude' ? 'Claude' : 'Codex')
  const marker = 'Playhouse UI pause marker 6A20F1'
  const command = 'sleep 90; printf PAUSE_TEST_FINISHED'
  await sendFromComposer(page, `In playhouse-primary.txt, append exactly the line \`${marker}\`. Then run a shell command that executes \`${command}\`. Do not modify any other files. Reply with a short summary after the command finishes.`)

  const stop = page.getByTestId('pause-response-button')
  await expect(stop, 'A live turn replaces Send with Stop.').toBeEnabled({ timeout: 60_000 })
  await expect.poll(() => activities(playhouse, taskID).some(row => row.status === 'inProgress' && String(row.title ?? '').includes(command)), {
    timeout: 120_000, message: 'The live command is recorded while its turn is active.'
  }).toBe(true)
  const root = (taskRecord(playhouse, taskID).workspaceRoots as string[])[0]
  expect(readFileSync(join(root, 'playhouse-primary.txt'), 'utf8'), 'The provider really edited the fixture file.').toContain(marker)

  const queued = 'Afterward, report that the queued message was dispatched.'
  await composer(page).click()
  await page.keyboard.type(queued)
  await page.getByTestId('composer-queue-message-button').click()
  await expect.poll(() => playhouse.cli<any[]>('conversation', 'queue-list', taskID)?.[0]?.text, { timeout: 10_000, message: 'Queue saves the active-turn follow-up.' }).toBe(queued)
  const queuePanel = page.getByTestId('queued-follow-ups')
  await expect(queuePanel).toContainText(queued, { timeout: 10_000 })

  await returnToBoard(page)
  await openTask(page, title)
  await expect(stop, 'Reopening the task keeps the active-turn controls.').toBeVisible({ timeout: 30_000 })
  await expect(queuePanel, 'The queued follow-up survives reopening.').toContainText(queued, { timeout: 10_000 })
  expect(await composerText(page), 'A prompt already sent must not reappear as a draft.').toBe('')
  const thinking = page.getByTestId('codex-activity-thinking').first()
  await expect(thinking, 'A running tool shows Thinking after reopening.').toBeVisible({ timeout: 30_000 })
  const work = page.getByTestId('codex-activity-disclosure').last()
  await expect(work).toHaveAttribute('aria-expanded', 'true', { timeout: 60_000 })
  await attachScreenshot(page, CONTROLS, `${provider}: running turn with a queued follow-up`)
  await work.click()
  await expect(work, 'A mid-turn collapse is honored.').toHaveAttribute('aria-expanded', 'false')
  await work.click()
  await expect(work).toHaveAttribute('aria-expanded', 'true')
  await expect(thinking).toBeVisible()

  await stop.click()
  // The command is still running, so Stop asks before it ends that too.
  const confirmation = page.getByRole('alertdialog', { name: 'Stop background work?' })
  await expect(confirmation).toBeVisible({ timeout: 15_000 })
  await confirmation.getByRole('button', { name: 'Stop All' }).click()
  await expect(confirmation).toHaveCount(0)
  await expect(page.getByTestId('send-message-button')).toBeVisible({ timeout: 30_000 })
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 30_000, message: 'The turn really stops.' }).toBe('Waiting Response')
  await expect(page.getByTestId('continue-response-button')).toHaveCount(0)
  await attachScreenshot(page, CONTROLS, `${provider}: stopped turn`)
  // The queued follow-up waits for the reader after a stop; removing it leaves only the message below.
  for (const message of playhouse.cli<any[]>('conversation', 'queue-list', taskID)) playhouse.cli('conversation', 'queue-remove', taskID, message.id)
  await sendFromComposer(page, 'Do not run any command. Reply with exactly LIVE_CONTINUED.')
  await expect(page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'LIVE_CONTINUED' }).first(),
    'The conversation continues after the stop.').toBeVisible({ timeout: 120_000 })
  await attachScreenshot(page, CONTROLS, `${provider}: continued after the stop`)
  // The reply shows before the provider reports its outcome through the CLI. Closing during that call
  // starts a new daemon in the profile being removed, so the turn settles first.
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 120_000, message: 'The continued turn settles.' })
    .toMatch(/^(Review|Waiting Response)$/)
  await expect(page.getByTestId('send-message-button'), 'The composer is ready once the continued turn ends.').toBeVisible({ timeout: 30_000 })
})

const CLAIMS = 'live_auto_branch_claims'
test(CLAIMS, async ({ playhouse }) => {
  test.setTimeout(300_000)
  useRealProvider(playhouse)
  const { primary } = liveRepositories(playhouse)
  const { page } = await open(playhouse)
  const title = `Concurrent auto branch ${Date.now().toString(36)}`
  const taskIDs = [0, 1].map(() => playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--repo', primary, '--provider', provider).id as string)
  // Both turns reach the shared branch claim before either may take it.
  const lock = await holdRepositoryAllocationLock(playhouse, primary)
  let sends
  try {
    sends = taskIDs.map(id => playhouse.startCLI({}, 'conversation', 'send', id, '--message',
      'Inspect the repository and respond exactly READY. Do not change any files.', '--mode', 'plan'))
    await page.waitForTimeout(1_000)
    expect(sends.every(send => send.running), 'Both live turns wait before preparing their shared auto branch.').toBe(true)
  } finally { await lock.release() }
  for (const result of await Promise.all(sends.map(send => send.finish(240_000)))) {
    expect(result.status, result.stdout + result.stderr).toBe(0)
    expect(result.response.ok).toBe(true)
  }
  const claimed = taskIDs.map(id => (taskRecord(playhouse, id).repositoryWorktrees as Record<string, any>[])[0])
  expect(claimed.every(worktree => worktree.isPending === false)).toBe(true)
  expect(new Set(claimed.map(worktree => worktree.branch)).size, 'Each task gets its own branch.').toBe(2)
  expect(new Set(claimed.map(worktree => worktree.worktreePath)).size, 'Each task gets its own worktree.').toBe(2)
  await page.getByTestId(`task-card-${taskIDs[1].toUpperCase()}`).click({ position: { x: 16, y: 12 } })
  await expect(page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'READY' }).first(), "The window shows the live reply.").toBeVisible({ timeout: 15_000 })
  await attachScreenshot(page, CLAIMS, `${provider}: the second task on its own branch`)
})

const GOAL = 'live_codex_goal_lifecycle'
test(GOAL, async ({ playhouse }) => {
  test.setTimeout(900_000)
  useRealProvider(playhouse)
  const { primary } = liveRepositories(playhouse)
  let { app, page } = await open(playhouse)
  const title = 'Durable goal'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt, '--root', primary, '--provider', provider).id as string
  await openTask(page, title)
  const goalButton = () => page.getByTestId('conversation-goal-button')
  const chooseGoal = async () => {
    await composer(page).click()
    await page.keyboard.type('/goal')
    await expect(page.getByTestId('slash-command-goal'), 'Typing /goal offers the command.').toBeVisible({ timeout: 5_000 })
    await page.keyboard.press('Enter')
    await expect.poll(() => composerText(page), { timeout: 5_000, message: 'Choosing /goal removes the typed command.' }).toBe('')
    await expect(goalButton(), 'Choosing /goal turns the Goal button on.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
  }
  await chooseGoal()
  await page.getByTestId('send-message-button').click()
  await expect(page.getByTestId('codex-chat-error'), 'A blank Goal shows a validation error.').toContainText('4,000 characters', { timeout: 5_000 })
  expect(playhouse.cli('conversation', 'goal', taskID, 'get') ?? null, 'A blank Goal creates no objective.').toBeNull()

  const setGoal = async (objective: string) => {
    if ((await goalButton().getAttribute('data-accessibility-value')) !== 'On') await goalButton().click()
    await composer(page).click()
    await page.keyboard.type(objective)
    await page.getByTestId('send-message-button').click()
  }
  const achievements = () => scrollView(page).getByTestId('goal-achievement-timeline-row')
  const banner = () => scrollView(page).getByTestId('goal-achieved-banner').first()
  const top = async (row: ReturnType<typeof achievements>) => (await row.boundingBox())?.y ?? Number.NaN
  await setGoal('Write a short two-line song about a dog, mark this Goal complete, and finish the task with no follow-up needed.')
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 30_000, message: 'Submitting a Goal starts a work turn.' }).toBe('In Progress')
  await expect(banner(), 'The achieved summary replaces the active Goal row.').toBeVisible({ timeout: 180_000 })
  await expect(banner()).toContainText('Goal achieved in')
  await expect(banner(), 'The first Goal keeps its reported duration.').not.toHaveText('Goal achieved in 0s')
  const replies = () => scrollView(page).locator('[data-testid^="assistant-message-"]')
  await expect.poll(async () => await top(achievements().first()) > await top(replies().last()), { timeout: 10_000, message: 'The achievement follows the reply that completed it.' }).toBe(true)
  await attachScreenshot(page, GOAL, 'First live Goal achieved')

  // A Goal finished before timing metadata existed is rebuilt from the provider's history.
  await page.evaluate(id => {
    for (const key of Object.keys(localStorage)) if (key.startsWith('playhouse.codex.goal-') && key.toLowerCase().endsWith(id.toLowerCase())) localStorage.removeItem(key)
  }, taskID)
  await app.close()
  ;({ app, page } = await open(playhouse))
  await openTask(page, title)
  await expect(banner(), 'The completed Goal is reconstructed.').toBeVisible({ timeout: 10_000 })
  await expect(banner()).not.toHaveText('Goal achieved in 0s')
  for (const id of ['active-goal-progress-row', 'active-goal-title', 'active-goal-details', 'goal-expand-button', 'goal-pause-resume-button', 'goal-clear-button'])
    await expect(page.getByTestId(id), `${id} leaves with the finished Goal.`).toHaveCount(0)

  const followUp = 'Which two lines did you write? Please answer directly; after that, this task is complete and no follow-up is needed.'
  await sendFromComposer(page, followUp)
  const followUpRow = scrollView(page).locator('[data-testid^="user-message-"]').filter({ hasText: followUp }).first()
  await expect(followUpRow).toBeVisible({ timeout: 10_000 })
  const follows = async (lower: ReturnType<typeof achievements>, upper: ReturnType<typeof achievements>) => {
    const [below, above] = [await lower.boundingBox(), await upper.boundingBox()]
    return !!below && !!above && above.y + above.height <= below.y + 0.5
  }
  await expect.poll(() => follows(followUpRow, achievements().first()), { timeout: 10_000, message: 'The follow-up comes after the achievement.' }).toBe(true)
  // The first Goal left the task in Review, so Review alone doesn't show that this turn ran. The
  // editor is read-only until the send is under way and takes the next command once it settled.
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 30_000, message: 'The follow-up starts a turn.' }).toBe('In Progress')
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 180_000, message: 'The follow-up turn completes.' }).toBe('Review')
  await expect(page.getByTestId('send-message-button'), 'The composer is ready for the next message.').toBeVisible({ timeout: 30_000 })

  expect(await follows(followUpRow, achievements().first()), 'The achievement stays above the follow-up once that turn ends.').toBe(true)

  await chooseGoal()
  await setGoal('Write a one-line rhyme about a cat, mark this Goal complete, and finish the task with no follow-up needed.')
  const timer = page.getByTestId('goal-elapsed-time')
  await expect(timer, 'A new Goal shows its own timer.').toBeVisible({ timeout: 10_000 })
  const elapsed = ((await timer.textContent()) ?? '').trim()
  expect(elapsed, 'A new Goal starts near zero instead of keeping the previous duration.').toMatch(/^[0-5]s$/)
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 30_000 }).toBe('In Progress')
  await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 180_000, message: 'The second Goal completes the task.' }).toBe('Review')
  await expect(achievements(), 'The second Goal gets its own timeline item.').toHaveCount(2, { timeout: 10_000 })
  await expect.poll(() => follows(achievements().nth(1), followUpRow), { timeout: 10_000, message: 'The second achievement comes after the follow-up.' }).toBe(true)
  await expect.poll(() => follows(achievements().nth(1), replies().last()), { timeout: 10_000, message: 'The second achievement follows the reply that completed its Goal.' }).toBe(true)

  expect(playhouse.cli('task', 'move', taskID, 'Done').status).toBe('Done')
  await returnToBoard(page)
  await page.getByTestId('done-archive-button').click()
  await page.getByTestId(`done-archive-task-${taskID}`).click()
  await expect(page.getByTestId('archived-conversation-follow-up-hint')).toBeVisible({ timeout: 10_000 })
  await revealWholeTranscript(page)
  await expect(achievements(), 'Both finished Goals stay in the archived conversation.').toHaveCount(2, { timeout: 10_000 })
  await expect(banner()).toContainText('Goal achieved in')
  expect(await follows(followUpRow, achievements().nth(0)), 'The first achievement stays above the follow-up.').toBe(true)
  expect(await follows(achievements().nth(1), followUpRow), 'The second achievement stays below the follow-up.').toBe(true)
  // The achievement is part of the transcript, so it moves with it.
  const extent = await scrollMetrics(page)
  expect(extent.extent, 'The archived transcript overflows.').toBeGreaterThan(extent.height)
  const beforeScroll = await top(achievements().nth(1))
  await wheel(page, extent.top > 0 ? -200 : 200)
  await expect.poll(async () => Math.abs(await top(achievements().nth(1)) - beforeScroll), { timeout: 5_000, message: 'Scrolling moves the achievement with the transcript.' }).toBeGreaterThan(8)
  // A Done task still takes a follow-up, which reopens it (test_done_task_accepts_follow_up_conversation).
  await expect(composer(page), 'The archived conversation keeps its composer.').toBeVisible()
  for (const id of ['active-goal-progress-row', 'active-goal-title', 'active-goal-details', 'goal-expand-button', 'goal-pause-resume-button', 'goal-clear-button'])
    await expect(page.getByTestId(id), `The archive shows no active Goal: no ${id}.`).toHaveCount(0)
  await attachScreenshot(page, GOAL, 'Archived conversation with both live Goals')
})

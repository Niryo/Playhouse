import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, expectTaskIn, statusSounds } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'

const CASE = 'test_task_progress_reports_publish_persist_and_clear'
/** PlayhouseUITests.outcomeRecoveryPrompts */
const outcomeRecoveryPrompts = 1

// case-contract: test_task_progress_reports_publish_persist_and_clear | The CLI publishes standard and custom progress only during an active task turn, persists each report across fresh CLI/XPC connections, rejects invalid reports, and clears explicitly. During an active turn the CLI accepts completed and waiting-response outcomes, rejects invalid or inactive outcomes, and persists the selected status; provider processes started from the CLI/XPC service or the app's composer inherit that app's bridge service name and store directory, and an outcome reported with exactly that inherited environment reaches the task. A successful turn without an outcome and with nothing left running receives exactly one private recovery prompt that offers only the stopping outcomes; a completed report during it moves the task to Review, a waiting-response report during it leaves the task in Waiting Response, and no report by its end marks the task Blocked with the missing-outcome reason rather than Waiting Response, since the user was never asked anything. The board shows progress details and places completed tasks in Review and waiting outcomes in Waiting Response. New threads receive hidden progress and outcome instructions at thread start, and existing threads receive them on resume; turn requests do not repeat the instructions. Those instructions require updates at phase changes, around substantial tools, and at least every 30 seconds during long work; they offer no outcome for unfinished work and tell the agent to keep awaiting a required command within the turn. They tell the agent that while the conversation has an active goal its work continues on its own after a turn ends, so it reports waiting-response only when the goal truly cannot go on without the user. They place the outcome call, still the final CLI action, before the user-visible final reply, which ends the turn so it never ends on a tool call, and they tell the agent not to repeat an answer after a no-visible-output notice. Only an explicit completed outcome reaches Review. When a final answer ends with the outcome command written as text instead of run, the final answer, fresh history, and transcript hide that command, and it counts as the turn's outcome only when it names this task. A recovery prompt Playhouse sent shows its prompt and the agent's reply in history and the visible transcript, including after later ordinary turns. Fresh history after those prompts also retains the latest ordinary-turn diff while showing their replies. Completed and waiting-response outcomes start Glass and Ping respectively when their turns settle.
test('test_task_progress_reports_publish_persist_and_clear', async ({ playhouse }) => {
  test.setTimeout(300_000)
  let app: ElectronApplication = await playhouse.launch()
  let page: Page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const relaunch = async () => {
    await app.close()
    app = await playhouse.launch()
    page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  }
  const taskID = playhouse.createTaskFixture('Progress reports', { roots: [playhouse.repository('primary')] })
  const executable = playhouse.codexFixture('unique-turns-progress-hold-release')
  const environment = { PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }
  const active = `${executable}.turn-active`, release = `${executable}.turn-release`
  const send = (message: string) => playhouse.startCLI(environment, 'conversation', 'send', taskID, '--message', message)

  const first = send('Work on this task.')
  await expect.poll(() => existsSync(active), { timeout: 15_000, message: 'The Codex fixture should hold the conversation turn open.' }).toBe(true)
  expect(playhouse.cli('task', 'get', taskID).status).toBe('In Progress')

  // A standard report: its label, detail and SF Symbol on the card.
  expect(playhouse.cli('task', 'progress', 'publish', taskID, '--type', 'building', '--detail', 'Compiling the app').progressLabel).toBe('Building')
  const id = taskID.toUpperCase()
  // Read from the current window, which a relaunch replaces.
  const report = () => page.getByTestId(`task-progress-report-${id}`)
  const label = () => page.getByTestId(`task-progress-label-${id}`)
  const icon = () => page.getByTestId(`task-progress-icon-${id}`)
  await expect(report(), 'The board card should expose the Building label and detail.').toHaveAttribute('aria-label', /Building.*Compiling the app/, { timeout: 10_000 })
  await expect(icon(), 'The Building SF Symbol should be exposed as a visible, accessible image.').toHaveAttribute('aria-label', 'hammer')
  await expect(icon()).toBeVisible()
  await expect(page.getByTestId(`task-progress-detail-${id}`)).toHaveText('Compiling the app')
  await expect(page.getByTestId(`task-working-duration-${id}`), 'An In Progress card shows how long it has worked.').toHaveText(/^\d+s$/)
  await attachElementScreenshot(page.getByTestId(`task-card-${id}`), CASE, 'card-with-building-progress')
  expect(playhouse.cli('task', 'get', taskID).status, 'Publishing progress must not change lifecycle state.').toBe('In Progress')
  expect(playhouse.cli('task', 'get', taskID).progressDetail, 'A fresh CLI/XPC connection should read the persisted report.').toBe('Compiling the app')

  // A custom report: its own label and the generic symbol.
  const custom = playhouse.cli('task', 'progress', 'custom', taskID, '--label', 'Checking migration', '--detail', 'Reading the stored task data')
  expect(custom.progressType ?? null).toBeNull()
  expect(custom.progressLabel).toBe('Checking migration')
  await expect(report(), 'The task card should update to a custom report with its detail and generic icon.')
    .toHaveAttribute('aria-label', /Checking migration.*Reading the stored task data/, { timeout: 10_000 })
  await expect(icon(), 'The custom report should expose its generic SF Symbol as a visible, accessible image.').toHaveAttribute('aria-label', 'sparkle')
  await attachScreenshot(page, CASE, 'board-with-custom-progress')
  expect(playhouse.cliFailure('task', 'progress', 'publish', taskID, '--type', 'unknown').code).toBe('invalid_argument')
  expect(playhouse.cliFailure('task', 'progress', 'custom', taskID, '--label', ' ').code).toBe('invalid_argument')

  expect(playhouse.cli('task', 'progress', 'clear', taskID).progressLabel ?? null).toBeNull()
  await relaunch()
  await expect(label(), 'Clearing a report should remove its secondary row from the card.').toHaveCount(0)
  playhouse.cli('task', 'progress', 'publish', taskID, '--type', 'testing')
  await relaunch()
  // Beyond the native case: the reopened window shows the persisted report.
  await expect(icon(), 'A restarted window shows the persisted Testing report.').toHaveAttribute('aria-label', 'checkmark.seal', { timeout: 10_000 })
  const completed = playhouse.cli('task', 'outcome', taskID, 'completed')
  expect(completed.outcome).toBe('completed')
  expect(completed.taskStatus, 'Outcome should be applied only after the turn completes.').toBe('In Progress')
  writeFileSync(release, 'Release the active turn.\n')
  const firstResult = await first.finish()
  expect(firstResult.status, `The fixture conversation should finish successfully: ${firstResult.stdout} ${firstResult.stderr}`).toBe(0)
  expect(firstResult.response.ok).toBe(true)
  await expectTaskIn(page, 'Progress reports', 'Review')

  // A follow-up that reports waiting-response lands in Waiting Response.
  const resumed = send('Continue on this task.')
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The follow-up should resume the existing fixture thread.' }).toBe(true)
  const waiting = playhouse.cli('task', 'outcome', taskID, 'waiting-response')
  expect(waiting.outcome).toBe('waiting-response')
  expect(waiting.taskStatus).toBe('In Progress')
  writeFileSync(release, 'Release the resumed turn.\n')
  const resumedResult = await resumed.finish()
  expect(resumedResult.status, `The resumed fixture conversation should finish successfully: ${resumedResult.stdout} ${resumedResult.stderr}`).toBe(0)
  expect(resumedResult.response.ok).toBe(true)
  await expectTaskIn(page, 'Progress reports', 'Waiting Response')
  const sounds = () => statusSounds(playhouse, taskID)
  expect(sounds()).toEqual(['Glass', 'Ping'])

  // A turn with no outcome gets one private recovery prompt, then the task is Blocked.
  const omitted = send('A turn without an outcome.')
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The no-outcome turn should resume the existing fixture thread.' }).toBe(true)
  for (let nudge = 0; nudge <= outcomeRecoveryPrompts; nudge++) {
    expect(playhouse.cli('task', 'get', taskID).status, 'The fallback status should be deferred until the recovery prompt finishes.').toBe('In Progress')
    writeFileSync(release, `Release turn ${nudge + 1}.\n`)
    if (nudge < outcomeRecoveryPrompts) {
      await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The fixture should finish the current unreported turn.' }).toBe(false)
      await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'Playhouse should send its one private recovery prompt.' }).toBe(true)
    }
  }
  const omittedResult = await omitted.finish()
  expect(omittedResult.status, `The no-outcome fixture conversation should finish successfully: ${omittedResult.stdout} ${omittedResult.stderr}`).toBe(0)
  const finished = playhouse.cli('task', 'get', taskID)
  expect(finished.status, 'An unanswered recovery prompt never asked the user anything, so the task is Blocked rather than Waiting Response.').toBe('Blocked')
  expect(finished.statusMessage, 'The Blocked reason should say the recovery prompt went unanswered.').toContain('one recovery prompt went unanswered')
  await expectTaskIn(page, 'Progress reports', 'Blocked')
  await expect(page.getByTestId(`task-status-message-${id}`), 'The Blocked card shows its reason.').toContainText('one recovery prompt went unanswered')
  await attachScreenshot(page, CASE, 'blocked-after-unanswered-recovery-prompt')
  expect(playhouse.cliFailure('task', 'progress', 'publish', taskID, '--type', 'testing').code).toBe('invalid_transition')
  expect(playhouse.cliFailure('task', 'outcome', taskID, 'completed').code).toBe('invalid_transition')
  expect(finished.progressLabel ?? null, 'Turn completion should clear the last live report.').toBeNull()
  await expect(report(), 'Turn completion should remove the progress row from the board card.').toHaveCount(0)
  const reminderHistory = playhouse.cli('conversation', 'history', taskID)
  expect((reminderHistory.messages as any[]).some(message => String(message.text ?? '').includes('Fixture internal reminder reply.')),
    'Replies to the nudges Playhouse sent stay in the refreshed history.').toBe(true)
  expect(String(reminderHistory.diff?.unifiedDiff ?? ''), 'The latest ordinary-turn diff should remain available after private reminders.').toContain('ordinary-turn-diff-after-reminders')

  // A completed outcome reported during the reminder, with the provider's inherited environment.
  const recovered = send('Report the outcome after a reminder.')
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The reminder recovery fixture turn should become active.' }).toBe(true)
  writeFileSync(release, 'Release the initial unreported turn.\n')
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The initial unreported turn should finish before the reminder.' }).toBe(false)
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'Playhouse should send a private reminder after the omitted outcome.' }).toBe(true)
  const bridgeEnvironment = JSON.parse(readFileSync(`${executable}.bridge-environment`, 'utf8')) as Record<string, string>
  expect(playhouse.cliWith(bridgeEnvironment, 'task', 'outcome', taskID, 'completed').outcome).toBe('completed')
  writeFileSync(release, 'Release the reminder after its outcome is reported.\n')
  const recoveredResult = await recovered.finish()
  expect(recoveredResult.status, `The reminder recovery fixture conversation should finish successfully: ${recoveredResult.stdout} ${recoveredResult.stderr}`).toBe(0)
  expect(playhouse.cli('task', 'get', taskID).status, 'A completed CLI outcome reported during a private reminder should be honored.').toBe('Review')
  await expectTaskIn(page, 'Progress reports', 'Review')

  // A waiting-response outcome reported during the reminder stops retries.
  const waitingReminder = send('Report waiting after a reminder.')
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The waiting outcome fixture turn should become active.' }).toBe(true)
  writeFileSync(release, 'Release the initial unreported turn.\n')
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The initial turn should finish before asking for its outcome.' }).toBe(false)
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'Playhouse should send a reminder before reporting a waiting outcome.' }).toBe(true)
  expect(playhouse.cliWith(bridgeEnvironment, 'task', 'outcome', taskID, 'waiting-response').outcome).toBe('waiting-response')
  writeFileSync(release, 'Release the reminder after its outcome is reported.\n')
  const waitingResult = await waitingReminder.finish()
  expect(waitingResult.status, `The waiting reminder fixture conversation should finish successfully: ${waitingResult.stdout} ${waitingResult.stderr}`).toBe(0)
  expect(playhouse.cli('task', 'get', taskID).status, 'A waiting-response outcome reported during a private reminder should stop retries and be honored.').toBe('Waiting Response')
  await expectTaskIn(page, 'Progress reports', 'Waiting Response')

  // What the fixture's app-server saw: one recovery prompt per missing outcome and the hidden
  // task instructions on the thread, never repeated on turns.
  const turn = JSON.parse(readFileSync(`${executable}.history`, 'utf8'))
  const hiddenTurns = turn.turns as any[]
  expect(hiddenTurns, 'Each missing-outcome send earns exactly one recovery prompt.').toHaveLength(8)
  const nudges = hiddenTurns.filter(entry => String(entry.userMessage ?? '').includes('ended without reporting a task outcome'))
  expect(nudges, 'Each missing-outcome send should receive exactly one private recovery prompt.').toHaveLength(outcomeRecoveryPrompts + 2)
  expect(nudges.every(entry => entry.userMessage.includes('task outcome')), 'Each nudge should explicitly direct the agent to report an outcome.').toBe(true)
  expect(nudges.every(entry => !entry.userMessage.includes('in-progress') && entry.userMessage.includes('blocked --reason') &&
    entry.userMessage.includes('This is the only recovery prompt')), 'The recovery prompt offers only stopping outcomes.').toBe(true)
  const visible = playhouse.cli('conversation', 'history', taskID).messages as any[]
  expect(visible.some(message => message.role === 'user' && String(message.text ?? '').includes('ended without reporting a task outcome')),
    'The nudge Playhouse sent must appear in conversation history.').toBe(true)
  // The instructions name the CLI as the daemon reports paths, without a leading /private.
  const cli = playhouse.stored(join(playhouse.bin, 'playhouse-cli'))
  const instructions = String(turn.threadStartDeveloperInstructions)
  for (const text of [cli, 'task progress publish', `${cli}' help --for task`, 'hidden from the conversation', 'at least every 30 seconds',
    'starting or finishing a substantial tool call', 'active suite/case and position', 'CLI/XPC 3/8', 'under 80 characters', 'task outcome',
    '<completed|waiting-response|blocked>', 'There is no outcome for unfinished work',
    'While the conversation has an active goal, work toward it continues on its own after a turn ends, so report waiting-response only when the goal truly cannot go on without the user.',
    'keep awaiting or polling that same command session in this turn', 'sends one private recovery prompt', 'waiting-response', 'final CLI action',
    'before you write your final reply, make exactly one stopping outcome call', 'Write your user-visible final reply after the outcome call returns',
    'never end a turn on a tool call', 'previous response had no visible output but you already answered in this turn, do not repeat the answer']) {
    expect(instructions, `The thread's task instructions include: ${text}`).toContain(text)
  }
  expect(instructions).not.toContain('Repository context commands for this task')
  expect(instructions).not.toContain('in-progress')
  expect(turn.threadStartCount, 'The follow-up should reuse the thread created with progress instructions.').toBe(1)
  const methods = readFileSync(`${executable}.methods`, 'utf8').split('\n')
  expect(methods, 'The method log saw this case\'s turns.').toContain('turn/start')
  for (const method of ['thread/read', 'thread/turns/list', 'thread/items/list']) expect(methods, 'History is read from Playhouse\'s store, never from Codex\'s thread.').not.toContain(method)
  expect(hiddenTurns.every(entry => entry.developerInstructions == null), 'Thread-scoped task instructions should not be repeated in turn requests.').toBe(true)
})

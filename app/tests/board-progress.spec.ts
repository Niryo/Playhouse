import { randomUUID } from 'node:crypto'
import { existsSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, expectTaskIn, statusSounds } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { transcriptContains } from './support/transcript-live'
import { restartProvider } from './support/transcript-resume'

const CASE = 'test_task_progress_reports_publish_persist_and_clear'
/** PlayhouseUITests.outcomeRecoveryPrompts */
const outcomeRecoveryPrompts = 1

/**
 * assertAutomaticMessageBubble: the newest history message containing `text` renders as an
 * automatic message from Playhouse, with its label, and not as the user's own bubble.
 */
async function expectAutomaticMessageBubble(page: Page, playhouse: Playhouse, taskID: string, text: string): Promise<Locator> {
  const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const sent = messages.filter(message => message.role === 'user' && String(message.text ?? '').includes(text)).at(-1)
  expect(sent, `History should hold the Playhouse-sent message containing: ${text}`).toBeTruthy()
  const bubble = page.getByTestId(`playhouse-message-${sent.id}`)
  await expect(bubble, 'The message renders as an automatic Playhouse message.').toBeAttached({ timeout: 10_000 })
  await expect(page.getByTestId(`playhouse-message-label-${sent.id}`), 'The label says the message is automatic from Playhouse.')
    .toContainText('Automatic message from Playhouse', { timeout: 5_000 })
  await expect(page.getByTestId(`user-message-${sent.id}`), "An automatic message is not rendered as the user's own bubble.").toHaveCount(0)
  return bubble
}

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer, 'The composer should be available for a follow-up.').toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

// case-contract: test_task_progress_reports_publish_persist_and_clear | The CLI publishes standard and custom progress only during an active task turn, persists each report across fresh CLI/XPC connections, rejects invalid reports, and clears explicitly. During an active turn the CLI accepts completed and waiting-response outcomes, rejects invalid or inactive outcomes, and persists the selected status; provider processes started from the CLI/XPC service or the app's composer inherit that app's bridge service name and store directory, and an outcome reported with exactly that inherited environment reaches the task. A successful turn without an outcome and with nothing left running receives exactly one private recovery prompt that offers only the stopping outcomes; a completed report during it moves the task to Review, a waiting-response report during it leaves the task in Waiting Response, and no report by its end marks the task Blocked with the missing-outcome reason rather than Waiting Response, since the user was never asked anything. The board shows progress details and places completed tasks in Review and waiting outcomes in Waiting Response. New threads receive hidden progress and outcome instructions at thread start, and existing threads receive them on resume; turn requests do not repeat the instructions. Those instructions require updates at phase changes, around substantial tools, and at least every 30 seconds during long work; they offer no outcome for unfinished work and tell the agent to keep awaiting a required command within the turn. They tell the agent that while the conversation has an active goal its work continues on its own after a turn ends, so it reports waiting-response only when the goal truly cannot go on without the user. They place the outcome call, still the final CLI action, before the user-visible final reply, which ends the turn so it never ends on a tool call, and they tell the agent not to repeat an answer after a no-visible-output notice. Only an explicit completed outcome reaches Review. When a final answer ends with the outcome command written as text instead of run, the final answer, fresh history, and transcript hide that command, and it counts as the turn's outcome only when it names this task. A recovery prompt Playhouse sent shows its prompt and the agent's reply in history and the visible transcript, including after later ordinary turns. Fresh history after those prompts also retains the latest ordinary-turn diff while showing their replies. Completed and waiting-response outcomes start Glass and Ping respectively when their turns settle. Reading the Goal in a fresh Codex provider loads the task's thread with its instructions and model.
test('test_task_progress_reports_publish_persist_and_clear', async ({ playhouse }) => {
  test.setTimeout(300_000)
  let app: ElectronApplication = await playhouse.launch()
  let page: Page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  // Recreate the whole window while the CLI owns a running send. Restart
  // the complete app between turns below to verify persisted state as well.
  const replaceWindow = async () => {
    const next = app.waitForEvent('window')
    await app.evaluate(({ Menu }) => Menu.getApplicationMenu()!.getMenuItemById('new-window')!.click())
    const previous = page
    page = await next
    await page.getByTestId('board-title').waitFor()
    await previous.close()
  }
  const relaunch = async () => {
    await app.close()
    app = await playhouse.launch()
    page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  }
  const taskID = playhouse.createTaskFixture('Progress reports', { roots: [playhouse.repository('primary')] })
  const executable = playhouse.codexFixture('unique-turns-progress-hold-release')
  expect(existsSync(executable), 'The progress fixture is installed.').toBe(true)
  // The window's composer turns below run on the same fixture (codexFixtureExecutable).
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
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
  await replaceWindow()
  await expect(label(), 'Clearing a report should remove its secondary row from the card.').toHaveCount(0)
  playhouse.cli('task', 'progress', 'publish', taskID, '--type', 'testing')
  await replaceWindow()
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
  await openTask(page, 'Progress reports')
  await expect.poll(() => transcriptContains(page, 'Fixture internal reminder reply.'), {
    timeout: 15_000, message: 'Replies to the nudges Playhouse sent appear in the visible transcript.'
  }).toBe(true)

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
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 5_000 })
  await expectTaskIn(page, 'Progress reports', 'Review')
  await openTask(page, 'Progress reports')
  await expect.poll(() => transcriptContains(page, 'ended without reporting a task outcome'), {
    timeout: 15_000, message: 'The nudge Playhouse sent must appear in the visible transcript.'
  }).toBe(true)
  await expectAutomaticMessageBubble(page, playhouse, taskID, 'ended without reporting a task outcome')
  expect(await transcriptContains(page, 'Playhouse internal outcome nudge:'), 'The marker line that identifies a nudge is not shown.').toBe(false)
  await attachScreenshot(page, CASE, 'Playhouse status nudge shown as an automatic message')
  expect(await transcriptContains(page, 'Playhouse private outcome reminder hidden'), 'Private reminder prompts should not be rendered in the transcript.').toBe(false)
  expect(await transcriptContains(page, 'Playhouse private outcome response hidden'), 'Private reminder replies should not be rendered in the transcript.').toBe(false)
  // Restart the provider so the next send resumes the existing thread on a fresh app-server,
  // which must hand the thread updated task instructions.
  await restartProvider(playhouse, executable)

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
  // The window and the CLI sends each run their own app-server, and each new one resumes the
  // thread, so the count depends on that topology; history reads don't.
  expect(turn.threadResumeCount ?? 0, 'The restarted provider resumes the thread.').toBeGreaterThanOrEqual(1)
  expect(turn.turns).toHaveLength(8)
  const resumeInstructions: unknown[] = turn.threadResumeDeveloperInstructions ?? []
  expect(resumeInstructions.length, 'Resumed task threads should receive updated task instructions.').toBeGreaterThan(0)
  expect(resumeInstructions.map(text => typeof text === 'string' ? text.includes('task outcome') : null)).toEqual(resumeInstructions.map(() => true))
  // In a fresh provider, reading the Goal is what loads the thread; it gets the instructions and model too.
  playhouse.cli('conversation', 'model', taskID, 'set', 'gpt-6-sol')
  await restartProvider(playhouse, executable)
  playhouse.cli('conversation', 'goal', taskID, 'get')
  const goalHistory = JSON.parse(readFileSync(`${executable}.history`, 'utf8'))
  const goalResumes: unknown[] = goalHistory.threadResumeDeveloperInstructions
  expect(goalHistory.threadResumeModels?.at(-1), "A thread a Goal call loads runs the task's model.").toBe('gpt-6-sol')
  expect(goalResumes.length, 'Reading the Goal after a provider restart loads the thread.').toBeGreaterThan(resumeInstructions.length)
  expect(goalResumes.every(text => String(text).includes('task outcome')), "A thread a Goal call loads receives the task's instructions.").toBe(true)

  // The bridge daemon starts every provider, including the one a composer turn uses, and must
  // hand it this app's bridge service and store for in-turn outcomes.
  await relaunch()
  await openTask(page, 'Progress reports')
  await sendFromComposer(page, 'Finish this task from the app.')
  await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The composer turn should hold the fixture turn open.' }).toBe(true)
  const composerBridgeEnvironment = JSON.parse(readFileSync(`${executable}.bridge-environment`, 'utf8')) as Record<string, string>
  expect(composerBridgeEnvironment, 'The provider process should receive the bridge service name and store directory.').toBeTruthy()
  expect(composerBridgeEnvironment.PLAYHOUSE_BRIDGE_SERVICE_NAME).toBe(playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME)
  expect(realpathSync(composerBridgeEnvironment.PLAYHOUSE_DATA_DIRECTORY)).toBe(realpathSync(playhouse.dataDirectory))
  expect(playhouse.cliWith(composerBridgeEnvironment, 'task', 'outcome', taskID, 'completed').outcome).toBe('completed')
  writeFileSync(release, 'Release the composer turn.\n')
  await expect.poll(() => playhouse.cli('task', 'get', taskID).status, {
    timeout: 15_000, message: "An outcome reported with the provider's inherited environment should move the app-started turn to Review."
  }).toBe('Review')
  await returnToBoard(page)
  await openTask(page, 'Progress reports')
  // The reopened window starts at the newest question, so earlier nudges sit above it: check the history that feeds it.
  const laterNudges = playhouse.cli('conversation', 'history', taskID).messages as any[]
  expect(laterNudges.some(message => message.role === 'user' && String(message.text ?? '').includes('ended without reporting a task outcome')),
    'A later composer history refresh must keep earlier nudges shown.').toBe(true)
  expect(await transcriptContains(page, 'Playhouse private outcome reminder hidden'), 'Earlier private reminders should stay absent after a normal composer turn.').toBe(false)
  expect(await transcriptContains(page, 'Playhouse private outcome response hidden'), 'Earlier private reminder replies should stay absent after a normal composer turn.').toBe(false)

  // A model can write its outcome command as answer text instead of running it. The echo is
  // hidden, and it counts only when it names this task.
  const echoed = 'Fixture answer with an echoed outcome.'
  for (const [turnIndex, [echoedTaskID, expectedColumn]] of [[randomUUID().toUpperCase(), 'Blocked'], [taskID, 'Review']].entries()) {
    const previousAnswerIDs = new Set((playhouse.cli('conversation', 'history', taskID).messages as any[])
      .filter(message => message.role === 'assistant' && message.text === echoed).map(message => message.id))
    await expect.poll(() => existsSync(active), { timeout: 15_000, intervals: [20], message: 'The previous turn should have ended.' }).toBe(false)
    await sendFromComposer(page, `Echo the outcome command for ${echoedTaskID}.`)
    await expect.poll(() => existsSync(active), { timeout: 15_000, intervals: [20], message: 'The echoed-outcome turn should hold the fixture turn open.' }).toBe(true)
    const heldTurns = turnIndex === 0 ? outcomeRecoveryPrompts + 1 : 1
    for (let held = 0; held < heldTurns; held++) {
      writeFileSync(release, `Release echoed turn ${held + 1}.\n`)
      if (held < heldTurns - 1) {
        await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'The current echoed turn should finish before a private nudge.' }).toBe(false)
        await expect.poll(() => existsSync(active), { timeout: 10_000, intervals: [20], message: 'Playhouse should send a private nudge for an unreported echoed outcome.' }).toBe(true)
      }
    }
    await expect.poll(() => playhouse.cli('task', 'get', taskID).status, {
      timeout: 15_000, message: `An echoed outcome for ${echoedTaskID} should leave the task in ${expectedColumn}.`
    }).toBe(expectedColumn)
    const answer = (playhouse.cli('conversation', 'history', taskID).messages as any[])
      .filter(message => message.role === 'assistant' && message.text === echoed && !previousAnswerIDs.has(message.id)).at(-1)
    expect(answer, 'This turn should add its own saved answer without the echoed command.').toBeTruthy()
    const answerBubble = page.getByTestId(`assistant-message-${answer.id}`)
    await expect(answerBubble, "The transcript should show this turn's own answer, not a prior matching reply.").toBeAttached({ timeout: 10_000 })
    await expect(answerBubble, 'The answer bubble shows its text.').toHaveAttribute('aria-label', new RegExp(echoed.replace(/\./g, '\\.')), { timeout: 5_000 })
    // Native counts static texts containing "task outcome"; the replies are where an echoed command would show.
    expect(await page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'task outcome' }).count(),
      'The transcript must not show the echoed outcome command.').toBe(0)
  }
  await attachScreenshot(page, CASE, 'Echoed outcome commands hidden from the answers')
  await relaunch()
  await expectTaskIn(page, 'Progress reports', 'Review')
})

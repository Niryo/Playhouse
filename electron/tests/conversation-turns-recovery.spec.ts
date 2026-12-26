import { rmSync, writeFileSync } from 'node:fs'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, expectTaskIn, statusSounds } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { openTask, returnToBoard } from './support/transcript'
import { transcriptContains, transcriptMessage } from './support/transcript-live'
import { revealInConversation } from './support/transcript-history'
import { activityDetails, disclosure, disclosureValue, waitForFile } from './support/transcript-tools'
import {
  cliResponse, completeWithFixtureAnswers, createTask, diagnosticsText, historyMessages, pendingQuestion, taskRecord, taskStatus,
  userMessageContaining, windowShowsResponding
} from './support/transcript-turns'

/**
 * Turns Playhouse settles on its own or recovers: a Claude wake notification consumed in silence,
 * a private answer whose recovery fails closed for Claude and for Codex, and an interrupted Codex
 * turn that blocks with its reason, survives the window quitting or being killed, and retries.
 *
 * The native cases send from the composer, queue and retry from its queued-message bar, answer in
 * the question form and read the composer's Stop button and error banner, all of which Electron
 * 09 ports. Here the CLI makes those calls (each marked below) and the open window shows what they
 * do to the transcript, the task header and the board.
 */

/** relaunchApp: the window quits and opens again on the same profile and daemon. */
async function relaunch(playhouse: Playhouse, app: ElectronApplication): Promise<{ app: ElectronApplication; page: Page }> {
  await app.close()
  const next = await playhouse.launch()
  const page = await next.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })
  return { app: next, page }
}

const WAKE = 'test_claude_settles_turn_after_consumed_wake_notification'

// case-contract: test_claude_settles_turn_after_consumed_wake_notification | When Claude Code starts the provider turn that would deliver a finished background task's notification and then says nothing at all, Playhouse settles that turn on its own instead of leaving it open and the task In Progress forever: a follow-up queued while the turn was still parked stays queued through the silent wake, the send finishes and the task reaches Review, and that follow-up is then delivered in its own turn rather than stranded in the queue. A woken turn that is alive and merely slow to speak is not cut off by that backstop: it stays quiet past the grace a consumed notification gets and still ends the turn on its own answer.
test('test_claude_settles_turn_after_consumed_wake_notification', async ({ playhouse }) => {
  test.setTimeout(420_000)
  const executable = playhouse.claudeFixture('claude-fixture-consumed-wake')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const pause = `${executable}.consumed-wake-pause`, parked = `${executable}.consumed-wake-ready`
  const release = `${executable}.consumed-wake-release`, woken = `${executable}.consumed-wake-woken`
  writeFileSync(pause, '')
  // Short graces keep the case inside the runner's time allowance; which silence settles the turn
  // and which one waits for Claude does not depend on their lengths.
  Object.assign(playhouse.env, {
    PLAYHOUSE_E2E_CLAUDE_WAKE_GRACE_SECONDS: '4',
    PLAYHOUSE_E2E_CLAUDE_WOKEN_SILENCE_GRACE_SECONDS: '24',
    PLAYHOUSE_E2E_CLAUDE_SLOW_WOKEN_SILENCE_SECONDS: '8'
  })
  const taskID = createTask(playhouse, 'Claude consumed wake', '--root', playhouse.repository('primary'), '--provider', 'claude')
  const slowTaskID = createTask(playhouse, 'Claude slow woken turn', '--root', playhouse.repository('primary'), '--provider', 'claude')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  try {
    await openTask(page, 'Claude consumed wake')
    // CLI substitution for the composer's send (Electron 09), left running while the turn is parked.
    const send = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', 'Park a shell and then consumed wake notification.')
    await waitForFile(parked, 20_000, 'The fixture should park the turn after its result while the shell runs.')
    await expect.poll(() => windowShowsResponding(page), { timeout: 10_000, message: 'The parked turn must read as the active turn while the shell runs.' }).toBe(true)

    // The turn is still active, so this follow-up queues rather than sends; only a settled turn
    // can ever deliver it. CLI substitution for the composer's queue button (Electron 09); the
    // queued-message bar that shows it (queued-message-text-<id>) is Electron 09's too, so the
    // queue is read from the CLI.
    const stranded = 'Then tell the story of the VM run.'
    playhouse.cli('conversation', 'queue', taskID, '--message', stranded)
    const queue = () => playhouse.cli<any[]>('conversation', 'queue-list', taskID) ?? []
    const queuedID: string = queue().find(item => item.text === stranded)?.id
    expect(queuedID, 'A follow-up sent while the parked turn is active must wait in the queue.').toBeTruthy()

    writeFileSync(release, 'Release the consumed-wake fixture pause.\n')
    await waitForFile(woken, 20_000, 'The fixture should start the woken turn and then stay silent.')
    expect(await windowShowsResponding(page), "The silently consumed wake leaves the turn active until Playhouse's own grace period settles it.").toBe(true)
    expect(queue().some(item => item.id === queuedID), 'A stranded turn takes no further input, so the follow-up is still waiting here.').toBe(true)
    await attachScreenshot(page, WAKE, 'Turn still active and the follow-up still queued after the silently consumed wake')

    // Only the woken-turn silence grace can end this turn, so wait past it.
    await expect.poll(() => windowShowsResponding(page), {
      timeout: 60_000, message: 'Playhouse must settle a turn stranded by a silently consumed wake instead of leaving it active forever.'
    }).toBe(false)
    expect(await transcriptContains(page, 'WAKE SHELL STARTED'), 'Settling a stranded turn must keep the answer it already gave.').toBe(true)
    await attachScreenshot(page, WAKE, 'Playhouse settled the stranded turn by itself')

    await expect.poll(() => transcriptContains(page, 'BISCUIT-7'), {
      timeout: 60_000, message: 'A follow-up queued while the turn was stranded must be delivered once Playhouse settles it.'
    }).toBe(true)
    await expect.poll(() => queue().some(item => item.id === queuedID), { timeout: 30_000, message: 'The delivered follow-up must leave the queue.' }).toBe(false)
    await expect.poll(() => taskStatus(playhouse, taskID), { timeout: 60_000, message: 'A task whose turn was stranded must not stay In Progress once Playhouse settles it.' })
      .toBe('Review')
    await attachScreenshot(page, WAKE, 'Delivered follow-up answered and the task out of In Progress')
    await send.finish(60_000)

    // A woken turn that is alive and merely slow to speak must not be cut off by that same
    // backstop: it gets its own, far longer grace.
    const announced = `${executable}.slow-woken-announced`
    await returnToBoard(page)
    await openTask(page, 'Claude slow woken turn')
    // CLI substitution for the composer's send (Electron 09).
    const slow = playhouse.startCLI({}, 'conversation', 'send', slowTaskID, '--message', 'Park a shell and then a slow woken turn.')
    await waitForFile(announced, 30_000, 'The fixture should announce the woken turn before going quiet.')
    await expect.poll(() => windowShowsResponding(page), { timeout: 5_000, message: 'A woken turn that has only just announced itself is still the active turn.' }).toBe(true)
    await attachScreenshot(page, WAKE, 'Slow woken turn announced itself and is still the active turn while it stays quiet')
    await expect.poll(() => transcriptContains(page, 'SLOW WOKEN HANDLED'), {
      timeout: 60_000, message: 'A woken turn quiet past the consumed-notification grace must still end on its own answer.'
    }).toBe(true)
    await expect.poll(() => windowShowsResponding(page), { timeout: 30_000, message: "Claude's own answer ends the slow woken turn." }).toBe(false)
    await attachScreenshot(page, WAKE, 'Slow woken turn answered instead of being cut off by the backstop')
    await expect.poll(() => taskStatus(playhouse, slowTaskID), { timeout: 60_000, message: "The slow woken turn's own completed outcome should move its task to Review." })
      .toBe('Review')
    await slow.finish(60_000)
  } finally {
    writeFileSync(release, 'Release the consumed-wake fixture pause.\n')
    rmSync(pause, { force: true })
  }
})

const CLAUDE_RECOVERY = 'test_claude_private_recovery_failure_fails_closed'

// case-contract: test_claude_private_recovery_failure_fails_closed | If Claude fails while applying an answer after restart and echoes the answer or recovery instructions, Playhouse returns a generic error, preserves the pending question for retry while the task stays in Waiting Response, stores and shows the prompt that carried the answer as sent, and keeps it out of saved task state and diagnostics.
test('test_claude_private_recovery_failure_fails_closed', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-recovery-failure')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const title = 'Claude private recovery failure'
  const taskID = createTask(playhouse, title, '--root', playhouse.repository('primary'), '--provider', 'claude')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, title)
  // CLI substitution for the composer's send (Electron 09). The fixture asks a restart-safe
  // structured question and ends its turn, so the CLI's send returns with the question pending;
  // the native window shows it in its question form (conversation-user-input-request, Electron
  // 09), whose presence is read here as the pending request a fresh history read returns.
  const asked = cliResponse(playhouse, {}, 'conversation', 'send', taskID, '--message', 'Ask a restart-safe structured question.')
  expect(asked.response.ok, 'The question ends the send without an answer.').not.toBe(true)
  await expect.poll(() => !!pendingQuestion(playhouse, taskID), { timeout: 10_000, message: 'The question is pending.' }).toBe(true)
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  const pending = pendingQuestion(playhouse, taskID)
  expect(pending, 'The question is still pending after the app restarts.').toBeTruthy()
  writeFileSync(`${executable}.recovery-error`, 'Playhouse owns this Claude fixture marker.\n')
  // CLI substitution for selecting Green and submitting the question form (Electron 09): the
  // CLI's error is the text the native window shows in its error banner (codex-chat-error).
  const failure = cliResponse(playhouse, {}, 'conversation', 'answer-user-input', taskID, pending!.id, '--answer', 'question-1=Green')
  expect(failure.status).not.toBe(0)
  expect(failure.response.error?.code).toBe('operation_failed')
  expect(failure.response.error?.message).toBe('The private answer could not be applied. Please answer the question again.')
  expect(pendingQuestion(playhouse, taskID), 'The failed answer must remain available for retry.').toBeTruthy()
  // The prompt that carried the answer was sent, so it is stored and shown as sent.
  await expect.poll(() => transcriptContains(page, 'Answer: Green'), { timeout: 10_000 }).toBe(true)
  expect(historyMessages(playhouse, taskID).some(message => message.role === 'user' && String(message.text).includes('Answer: Green'))).toBe(true)
  expect(taskRecord(playhouse, taskID).status, 'An unanswered question stays available for retry after a failed recovery attempt.').toBe('Waiting Response')
  expect(String(taskRecord(playhouse, taskID).savedPrompt ?? ''), 'Saved task state stays free of the private answer.').not.toContain('Answer: Green')
  expect(diagnosticsText(playhouse), 'Diagnostics stay free of the private answer.').not.toContain('Answer: Green')
  await attachScreenshot(page, CLAUDE_RECOVERY, 'The prompt that carried the answer is shown as sent')
  await expectTaskIn(page, title, 'Waiting Response')
  await openTask(page, title)
  expect(pendingQuestion(playhouse, taskID)).toBeTruthy()
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  expect(pendingQuestion(playhouse, taskID), 'The question survives another restart.').toBeTruthy()
  await expectTaskIn(page, title, 'Waiting Response')
  await openTask(page, title)
  expect(pendingQuestion(playhouse, taskID)).toBeTruthy()
  await expect.poll(() => transcriptContains(page, 'Answer: Green'), { timeout: 10_000, message: 'The sent prompt survives an app restart.' }).toBe(true)
  await attachScreenshot(page, CLAUDE_RECOVERY, 'The sent prompt survives an app restart')
})

const CODEX_RECOVERY = 'test_codex_secret_recovery_redaction_fails_closed'

// case-contract: test_codex_secret_recovery_redaction_fails_closed | When Codex fails while applying recovered answers, Playhouse preserves the pending question while the task stays in Waiting Response, uses a generic visible error, stores and shows the sent recovery prompt as sent, and keeps the secret out of saved task state, diagnostics, and error text; later Codex thread read and resume failures do not affect history, which loads from Playhouse's own transcript store across fresh CLI/XPC reads and app restarts.
test('test_codex_secret_recovery_redaction_fails_closed', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('unassociated-restart-question')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const title = 'Fail-closed secret recovery'
  const taskID = createTask(playhouse, title, '--root', playhouse.repository('primary'))
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, title)
  // CLI substitution for the composer's send (Electron 09); the question form is Electron 09's,
  // so the pending question is read from a fresh history read.
  const asked = cliResponse(playhouse, {}, 'conversation', 'send', taskID, '--message', 'Ask a restart-safe structured question.')
  expect(asked.response.ok, 'The question ends the send without an answer.').not.toBe(true)
  await expect.poll(() => !!pendingQuestion(playhouse, taskID), { timeout: 10_000, message: 'The question is pending.' }).toBe(true)
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  const pending = pendingQuestion(playhouse, taskID)
  expect(pending, 'The question is still pending after the app restarts.').toBeTruthy()
  writeFileSync(`${executable}.provider-error-async`, 'Playhouse owns this Codex fixture failure marker.\n')
  // CLI substitution for the question form's Green option, secret answer and submit (Electron 09).
  const failure = cliResponse(playhouse, {}, 'conversation', 'answer-user-input', taskID, pending!.id, '--answer', 'color=Green', '--answer', 'token=fixture-secret')
  expect(failure.status).not.toBe(0)
  expect(failure.response.error?.code).toBe('operation_failed')
  expect(failure.response.error?.message).toBe('The private answer could not be applied. Please answer the question again.')
  expect(failure.response.error?.message).not.toContain('fixture-secret')
  const shownSecretPrompt = () => userMessageContaining(page, 'Question: What is the private token?', 'fixture-secret')
  await expect(shownSecretPrompt(), 'The prompt that carried the answers was sent, so it is shown as sent, secret included.').toBeAttached({ timeout: 10_000 })
  const failedPrompts = historyMessages(playhouse, taskID).filter(message => message.role === 'user').map(message => String(message.text ?? ''))
  expect(failedPrompts.some(text => text.includes('Question: What is the private token?\nAnswer: fixture-secret')), 'The prompt that carried the answers is stored as sent.').toBe(true)
  expect(pendingQuestion(playhouse, taskID), 'A failed recovery must leave the question available to retry.').toBeTruthy()
  const record = taskRecord(playhouse, taskID)
  expect(record.status, 'An unanswered question stays available for retry after a failed recovery attempt.').toBe('Waiting Response')
  expect(String(record.statusMessage ?? '')).not.toContain('fixture-secret')
  expect(String(record.savedPrompt ?? ''), 'Saved task state stays free of the secret.').not.toContain('fixture-secret')
  expect(diagnosticsText(playhouse), 'Diagnostics stay free of the secret.').not.toContain('fixture-secret')
  await expectTaskIn(page, title, 'Waiting Response')
  await openTask(page, title)
  expect(pendingQuestion(playhouse, taskID)).toBeTruthy()

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  expect(pendingQuestion(playhouse, taskID)).toBeTruthy()
  await expect(shownSecretPrompt(), 'The stored transcript keeps the sent prompt after app restart.').toBeAttached({ timeout: 10_000 })
  // History comes from Playhouse's own transcript store, so Codex thread read and resume failures cannot break it.
  writeFileSync(`${executable}.history-error`, 'Playhouse owns this Codex fixture history failure marker.\n')
  writeFileSync(`${executable}.resume-error`, 'Playhouse owns this Codex fixture resume failure marker.\n')
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  expect(pendingQuestion(playhouse, taskID), 'The unanswered recovery request stays available when Codex cannot resume the thread.').toBeTruthy()
  await expect(shownSecretPrompt(), 'The stored transcript loads without reading the Codex thread.').toBeAttached({ timeout: 10_000 })
  // The native case also checks that no error banner (codex-chat-error, Electron 09) shows; the
  // opening read finishing, with the stored prompt above, is the part the window shows here.
  await expect(page.getByTestId('conversation-history-loading'), 'Opening a conversation does not depend on the Codex thread.').toHaveCount(0)
  expect(diagnosticsText(playhouse)).not.toContain('fixture-secret')
  await attachScreenshot(page, CODEX_RECOVERY, 'Stored transcript loads while Codex cannot resume the thread')
})

const INTERRUPTED = 'test_codex_interrupted_turn_blocks_with_reason_and_can_retry'

// case-contract: test_codex_interrupted_turn_blocks_with_reason_and_can_retry | Turn start persists In Progress; a genuine interrupted outcome remains Blocked with its reason, while restart recovery returns stale In Progress work to Waiting Response with its prompt and conversation available. A saved prompt whose turn never started returns to Waiting Response with its draft intact and can be continued; a turn running when the window quits cleanly or is killed keeps running in the bridge daemon, stays In Progress with its prompt visible after relaunch, finishes, and allows a follow-up. Interrupted outcomes and diagnostics persist across connections; a new prompt can finish in Review. The live turn's activity section starts expanded and folds away when the interrupted turn settles with commentary but no answer, on the conversation that stayed open; the interrupted turn adds no final answer and keeps the activity it reported. A queued follow-up remains visible as needing action after interruption, survives reopening, and is dispatched only after an explicit retry; the completed retry becomes the task's latest saved prompt. Recovering a never-started turn into Waiting Response starts Ping once.
test('test_codex_interrupted_turn_blocks_with_reason_and_can_retry', async ({ playhouse }) => {
  test.setTimeout(420_000)
  const interruptedID = createTask(playhouse, 'Interrupted turn', '--root', playhouse.repository('primary'))
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('interrupted')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Interrupted turn')
  // CLI substitution for the composer's send (Electron 09), left running while the turn waits on
  // its question; the question form (ai-question-form-title) is Electron 09's, so the pending
  // question is read from a fresh history read.
  const interruptedSend = playhouse.startCLI({}, 'conversation', 'send', interruptedID, '--message', 'Start work that will be interrupted.')
  await expect.poll(() => !!pendingQuestion(playhouse, interruptedID), { timeout: 10_000, message: 'The turn asks its question.' }).toBe(true)
  await expect(transcriptMessage(page, 'Checking the repository before proceeding.')).toBeAttached({ timeout: 10_000 })
  await expect(disclosure(page), 'A live turn should surface its activity section.').toBeAttached({ timeout: 10_000 })
  await expect.poll(() => disclosureValue(page), { timeout: 10_000 }).toBe('Expanded, down chevron')
  // The lone reported activity still occupies the live slot outside the expanded section.
  await expect(page.getByTestId('codex-activity-row-item_fixture_interrupted_command'), 'The live turn should render its reported activity without a click.')
    .toBeAttached({ timeout: 10_000 })
  expect(await revealInConversation(page, disclosure(page))).toBe(true)
  await expect.poll(() => disclosureValue(page), { timeout: 5_000 }).toBe('Expanded, down chevron')
  const queuedText = 'Follow up after I review the interrupted turn.'
  const queuedID: string = playhouse.cli('conversation', 'queue', interruptedID, '--message', queuedText).id
  expect(queuedID).toBeTruthy()
  // The queued follow-up bar (steer-queued-message-<id>) is Electron 09's; the queue is read from the CLI.
  expect((playhouse.cli<any[]>('conversation', 'queue-list', interruptedID) ?? []).map(item => item.id)).toContain(queuedID)
  // CLI substitution for the question form's Blue option, secret answer and submit (Electron 09).
  const pending = pendingQuestion(playhouse, interruptedID)!
  cliResponse(playhouse, {}, 'conversation', 'answer-user-input', interruptedID, pending.id, '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  // The answered turn is interrupted, so its send reports the failure (the native error banner,
  // codex-chat-error, shows that send's error: Electron 09).
  const interrupted = await interruptedSend.finish(60_000)
  expect(interrupted.status !== 0 || interrupted.response?.ok === false, `The interrupted turn's send reports the failure: ${interrupted.stdout.slice(-400)}`).toBe(true)

  // The turn settles with no answer. Its reported activity keeps the section mounted on the same
  // conversation, so it must be folded rather than gone.
  await expect.poll(() => disclosureValue(page), { timeout: 10_000, message: 'An interrupted turn should fold its activity section away instead of resting open.' })
    .toBe('Collapsed, right chevron')
  await expect(disclosure(page), "The interrupted turn's activity section should stay available, just folded.").toBeAttached()
  await expect(activityDetails(page), 'A settled interrupted turn should not rest on expanded activity details.').toHaveCount(0)
  expect(await windowShowsResponding(page), 'The interrupted turn should no longer be responding.').toBe(false)
  await attachScreenshot(page, INTERRUPTED, 'Activity folds away when an interrupted turn settles')
  // "Follow-up needs your action" is the composer's queued-message bar (Electron 09); its state is read from the CLI.
  await expect.poll(() => (playhouse.cli<any[]>('conversation', 'queue-list', interruptedID) ?? []).find(item => item.id === queuedID)?.state, {
    timeout: 10_000, message: 'An interrupted turn must retain its queued message for an explicit retry.'
  }).toBe('needsAction')
  const blocked = taskRecord(playhouse, interruptedID)
  expect(blocked.status).toBe('Blocked')
  expect(String(blocked.statusMessage ?? '').toLowerCase()).toContain('interrupted')
  await expect(page.getByTestId('task-header-status')).toHaveText('Blocked', { timeout: 10_000 })
  await expect(page.getByTestId('task-status-message'), "The task header shows the interrupted turn's reason.").toContainText(/interrupted/i)
  const sendFailure = playhouse.diagnostics().find(event => event.event === 'conversation.send.failed' && String(event.taskID).toUpperCase() === interruptedID.toUpperCase())
  expect(sendFailure, 'The interrupted send is recorded.').toBeTruthy()
  expect(sendFailure!.phase).toBe('codex-turn')
  expect(playhouse.stored(String(sendFailure!.storePath))).toBe(playhouse.stored(`${playhouse.dataDirectory}/Playhouse-v3.sqlite`))

  const uiFixture = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = uiFixture
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Interrupted turn')
  const reopened = taskRecord(playhouse, interruptedID)
  expect(reopened.status).toBe('Blocked')
  expect(String(reopened.statusMessage ?? '').toLowerCase()).toContain('interrupted')
  await completeWithFixtureAnswers(playhouse, page, interruptedID, uiFixture, { prompt: 'Retry the interrupted task.' })
  expect(taskStatus(playhouse, interruptedID)).toBe('Review')
  expect((playhouse.cli<any[]>('conversation', 'queue-list', interruptedID) ?? []).find(item => item.id === queuedID)?.state,
    'The retained follow-up should remain explicitly retryable after reopening and completing a new turn.').toBe('needsAction')
  // CLI substitution for the queued-message bar's Retry button (Electron 09), left running while
  // the retried turn asks its question, which the CLI answers in place of the question form.
  const answer = 'Answers received: Blue / fixture-secret.'
  const answersBefore = historyMessages(playhouse, interruptedID).filter(message => message.text === answer).length
  const retry = playhouse.startCLI({}, 'conversation', 'queue-retry', interruptedID, queuedID)
  await expect.poll(() => !!pendingQuestion(playhouse, interruptedID) || !retry.running, { timeout: 30_000, message: 'Explicit retry should submit the queued message to Codex.' }).toBe(true)
  const retryQuestion = pendingQuestion(playhouse, interruptedID)
  expect(retryQuestion, 'The retried turn asks its question.').toBeTruthy()
  playhouse.cli('conversation', 'answer-user-input', interruptedID, retryQuestion!.id, '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  await retry.finish(60_000)
  await expect.poll(() => historyMessages(playhouse, interruptedID).filter(message => message.text === answer).length, { timeout: 10_000 }).toBeGreaterThan(answersBefore)
  await expect(transcriptMessage(page, answer)).toBeAttached({ timeout: 10_000 })
  await expect.poll(() => (playhouse.cli<any[]>('conversation', 'queue-list', interruptedID) ?? []).length, {
    timeout: 10_000, message: 'A completed explicit retry should remove the queued item.'
  }).toBe(0)
  expect(taskRecord(playhouse, interruptedID).savedPrompt, 'The successfully retried follow-up should become the latest saved prompt.').toBe(queuedText)

  // A turn running when the window quits cleanly keeps running in the bridge daemon.
  const activeID = createTask(playhouse, 'Reopen active turn', '--root', playhouse.repository('primary'))
  const holdFixture = playhouse.codexFixture('hold')
  rmSync(`${holdFixture}.hold-used`, { force: true })
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = holdFixture
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Reopen active turn')
  const activePrompt = 'Leave this turn active while Playhouse closes.'
  // CLI substitution for the composer's send (Electron 09), left running while the fixture holds it.
  const activeSend = playhouse.startCLI({}, 'conversation', 'send', activeID, '--message', activePrompt)
  await expect.poll(() => taskStatus(playhouse, activeID), { timeout: 10_000, intervals: [50] }).toBe('In Progress')
  await waitForFile(`${holdFixture}.hold-used`, 10_000, 'Codex should reach the deliberate held turn before the app closes.')
  await attachScreenshot(page, INTERRUPTED, 'Task remains In Progress while the Codex turn is active')

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Reopen active turn')
  // The bridge daemon owns the turn, so quitting the window leaves it running.
  expect(taskStatus(playhouse, activeID), 'A clean quit should leave the daemon-owned turn running.').toBe('In Progress')
  await expect(transcriptMessage(page, activePrompt), 'The visible transcript should restore the prompt after a clean quit.').toBeAttached({ timeout: 10_000 })
  await expect(page.getByTestId('task-header-status'), 'The reopened window should show the still-running turn.').toHaveText('In Progress', { timeout: 10_000 })
  expect(historyMessages(playhouse, activeID).some(message => message.role === 'user' && message.text === activePrompt),
    "The running turn's prompt should be in the saved conversation after a clean quit.").toBe(true)
  writeFileSync(`${holdFixture}.turn-release`, 'Finish the turn that outlived the window.\n')
  await expect.poll(() => taskStatus(playhouse, activeID), { timeout: 15_000, message: 'The turn that outlived the window should finish.' }).not.toBe('In Progress')
  await expect.poll(() => windowShowsResponding(page), { timeout: 10_000, message: 'The reopened window should follow the finished turn.' }).toBe(false)
  await activeSend.finish(30_000)
  await completeWithFixtureAnswers(playhouse, page, activeID, holdFixture, { prompt: 'Continue the saved work after relaunch.', reportCompletedOutcome: false })
  expect(taskStatus(playhouse, activeID)).toBe('Waiting Response')
  await attachScreenshot(page, INTERRUPTED, 'Playhouse resumes the saved conversation after a clean quit')

  // A saved prompt whose turn never started returns to Waiting Response as a draft.
  const neverStartedID = createTask(playhouse, 'Never started recovery', '--root', playhouse.repository('primary'))
  playhouse.cliWith({ PLAYHOUSE_E2E_SUBMIT_WITHOUT_TURN: '1' }, 'task', 'prompt', neverStartedID, '--text', 'Recover this prompt', '--status', 'In Progress', '--submitted', 'true')
  await returnToBoard(page)
  await openTask(page, 'Never started recovery')
  await expect.poll(() => taskStatus(playhouse, neverStartedID), { timeout: 15_000 }).toBe('Waiting Response')
  // The native case reads the prompt back in the composer and its enabled send button; Electron
  // 09 ports the composer, so the draft is read from the task record the opening read reconciled.
  expect(String(taskRecord(playhouse, neverStartedID).savedPrompt ?? ''), 'A prompt whose turn never started should return as the draft.').toContain('Recover this prompt')
  await expect(transcriptMessage(page, 'Recover this prompt'), 'A never-started prompt returns as a draft, not as a sent message.').toHaveCount(0)
  expect(await windowShowsResponding(page), 'A recovered never-started prompt leaves no turn running.').toBe(false)
  expect(statusSounds(playhouse, neverStartedID)).toEqual(['Ping'])
  await returnToBoard(page)

  // A turn running when the window is killed keeps running in the daemon too.
  const unexpectedID = createTask(playhouse, 'Unexpected restart', '--root', playhouse.repository('primary'))
  const unexpectedFixture = playhouse.codexFixture('hold')
  rmSync(`${unexpectedFixture}.hold-used`, { force: true })
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = unexpectedFixture
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Unexpected restart')
  const unexpectedPrompt = 'Keep this work available after an unexpected restart.'
  // CLI substitution for the composer's send (Electron 09), left running while the fixture holds it.
  const unexpectedSend = playhouse.startCLI({}, 'conversation', 'send', unexpectedID, '--message', unexpectedPrompt)
  await expect.poll(() => taskStatus(playhouse, unexpectedID), { timeout: 10_000, intervals: [50] }).toBe('In Progress')
  await waitForFile(`${unexpectedFixture}.hold-used`, 10_000, 'Codex should reach the deliberate held turn before simulated process loss.')
  const appPID = app.process().pid
  expect(appPID, 'The app process should be visible before simulating unexpected termination.').toBeGreaterThan(0)
  const exited = new Promise<void>(resolve => app.process().once('exit', () => resolve()))
  process.kill(appPID!, 'SIGKILL')
  await exited

  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openTask(page, 'Unexpected restart')
  expect(taskStatus(playhouse, unexpectedID), "The daemon-owned turn should survive the window's unexpected termination.").toBe('In Progress')
  await expect(transcriptMessage(page, unexpectedPrompt), 'The visible transcript should restore the prompt after unexpected termination.').toBeAttached({ timeout: 10_000 })
  expect(historyMessages(playhouse, unexpectedID).some(message => message.role === 'user' && message.text === unexpectedPrompt),
    'The unexpected restart should preserve the last submitted message in conversation history.').toBe(true)
  writeFileSync(`${unexpectedFixture}.turn-release`, 'Finish the turn that survived the window.\n')
  await expect.poll(() => taskStatus(playhouse, unexpectedID), { timeout: 15_000, message: 'The turn that survived the window should finish.' }).not.toBe('In Progress')
  await expect.poll(() => windowShowsResponding(page), { timeout: 10_000 }).toBe(false)
  await unexpectedSend.finish(30_000)
  await completeWithFixtureAnswers(playhouse, page, unexpectedID, unexpectedFixture, { prompt: 'Continue after an unexpected restart.', reportCompletedOutcome: false })
  expect(taskStatus(playhouse, unexpectedID)).toBe('Waiting Response')
  await attachScreenshot(page, INTERRUPTED, 'Playhouse recovers and continues work after an unexpected restart')
  await attachElementScreenshot(page.getByTestId('task-header-status'), INTERRUPTED, 'Recovered task header status')
})

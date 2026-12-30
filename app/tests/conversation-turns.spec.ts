import { realpathSync, writeFileSync } from 'node:fs'
import type { Page } from '@playwright/test'
import { attachScreenshot, expectTaskIn } from './support/board'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { openTask, returnToBoard, revealWholeTranscript } from './support/transcript'
import { fixtureHistory, fixtureTurnCount, replyContaining, transcriptMessage, noTurnIsRunning } from './support/transcript-live'
import { disclosure, expandActivityDetails, exists, waitForFile } from './support/transcript-tools'
import { diagnosticsText, historyMessages, taskRecord, taskStatus, userMessageContaining } from './support/transcript-turns'

/**
 * Concurrent conversation turns: Claude turns of different conversations running side by side,
 * a failing Claude turn beside a parallel one, and same-task Codex sends serialized on the
 * conversation-turn reservation.
 *
 * The window sends from the composer as the native cases do; where a native case sends from a
 * separate CLI process (the parallel or queued second send), the CLI sends it here too and the
 * open window follows those turns through the daemon's conversation watch.
 */

const composerOf = (page: Page) => page.getByTestId('message-composer')

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string, enabledMessage?: string) {
  await expect(composerOf(page)).toBeVisible({ timeout: 15_000 })
  await composerOf(page).click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send, enabledMessage).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

const PARALLEL = 'test_conversation_runs_concurrent_claude_sends_in_parallel'

// case-contract: test_conversation_runs_concurrent_claude_sends_in_parallel | Claude turns for different conversations run at the same time instead of queueing on a shared turn slot. While one task's turn is held active, a second task's send starts in its own Claude process, runs its own tool, and completes with its own user and assistant messages before the held turn is released. Each turn's process uses its own task working directory, each conversation keeps only its own activity rows and measured durations, diagnostics record no queued-slot event and no prompt text, and the second conversation's answer is available while the first turn is still running. The held conversation first completes a turn with a tool call. Before the held turn reports anything, its mid-turn history has only its question after that turn, with no assistant message or activity of its own, and it shows only a Thinking row with a spinner in place of an empty Working for, despite the earlier turn's tool call; once the turn settles, opening its Worked for shows no Thinking row.
test('test_conversation_runs_concurrent_claude_sends_in_parallel', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-parallel-sends')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  const firstID: string = playhouse.cli('task', 'create', '--title', 'Held Claude conversation', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('primary'), '--provider', 'claude').id
  const secondID: string = playhouse.cli('task', 'create', '--title', 'Parallel Claude conversation', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('secondary'), '--provider', 'claude').id
  const ready = `${executable}.concurrent-turn-ready`, release = `${executable}.concurrent-turn-release`
  const firstPrompt = 'Please hold-claude-turn-for-concurrency.'
  const secondPrompt = 'Inspect the workspace while the other conversation is busy.'
  try {
    await openTask(page, 'Held Claude conversation')
    await expect(page.getByTestId('message-composer')).toBeVisible({ timeout: 10_000 })
    // An earlier turn with a tool call stays inline above the held turn; it is not this turn's activity.
    const earlierPrompt = 'Summarize the release notes.'
    await sendFromComposer(page, earlierPrompt)
    await expect.poll(async () => fixtureTurnCount(executable, earlierPrompt) > 0 && await noTurnIsRunning(playhouse, page), {
      timeout: 30_000, message: 'The earlier tool-using turn should finish before the held turn starts.'
    }).toBe(true)
    const earlierActivityIDs = new Set<string>((playhouse.cli('conversation', 'history', firstID).activities ?? []).map((activity: any) => activity.id))
    expect(earlierActivityIDs.has('toolu_chat_read'), 'The earlier turn should record its tool call.').toBe(true)
    await sendFromComposer(page, firstPrompt)
    await waitForFile(ready, 15_000, 'The first Claude turn should be active before the second conversation starts.')
    // The earlier turn's call renders inline beside its own message; it must not count as this turn's progress.
    await expect(page.getByTestId('conversation-tool-call-toolu_chat_read'), "The earlier turn's tool call should render inline above the held turn.")
      .toBeAttached({ timeout: 10_000 })
    // Nothing has been reported yet, so Thinking stands in for an empty Working for.
    const thinking = page.getByTestId('codex-activity-thinking')
    await expect(thinking, 'A held turn with no progress yet should show Thinking.').toBeAttached({ timeout: 10_000 })
    await expect(thinking.first()).toHaveAttribute('aria-label', 'Thinking…')
    await expect(disclosure(page), 'An empty Working for should not render beside Thinking.').toHaveCount(0)
    const heldHistory = playhouse.cli('conversation', 'history', firstID)
    const heldMessages: any[] = heldHistory.messages ?? []
    const heldQuestionIndex = heldMessages.map(message => message.role === 'user' && message.text === firstPrompt).lastIndexOf(true)
    expect(heldQuestionIndex, 'The held question is in mid-turn history.').toBeGreaterThanOrEqual(0)
    expect(heldMessages.slice(heldQuestionIndex + 1).every(message => message.role !== 'assistant'), 'The held turn should have no assistant message yet.').toBe(true)
    expect((heldHistory.activities ?? []).every((activity: any) => earlierActivityIDs.has(activity.id)), 'The held turn should have no activity of its own yet.').toBe(true)
    await attachScreenshot(page, PARALLEL, 'Thinking before the turn reports progress')

    // Both turns run in the one daemon: the second conversation must answer while the first is held.
    await returnToBoard(page)
    await openTask(page, 'Parallel Claude conversation')
    await expect(page.getByTestId('message-composer')).toBeVisible({ timeout: 10_000 })
    await sendFromComposer(page, secondPrompt, "A Claude turn in another conversation must not block this conversation's composer.")
    await expect(replyContaining(page, 'Inspection done: the workspace is ready.'), 'The parallel conversation should show its own answer while the other turn is held.')
      .toBeAttached({ timeout: 30_000 })
    expect(taskRecord(playhouse, firstID).status, 'The held turn must still be running when the parallel conversation finishes.').toBe('In Progress')
    await expect.poll(() => taskStatus(playhouse, secondID), { timeout: 15_000 }).toBe('Waiting Response')
    const diagnostics = diagnosticsText(playhouse)
    expect(diagnostics.includes('claude.turn.queued'), 'Parallel Claude turns must not wait on a shared turn slot.').toBe(false)
    expect(diagnostics.includes(firstPrompt)).toBe(false)
    expect(diagnostics.includes(secondPrompt)).toBe(false)

    writeFileSync(release, 'Release the first Claude turn.\n')
    await expect.poll(() => taskStatus(playhouse, firstID), { timeout: 20_000 }).toBe('Waiting Response')
    await returnToBoard(page)
    await openTask(page, 'Held Claude conversation')
    await expect(transcriptMessage(page, 'OK.'), 'The held conversation should show its own answer once released.').toBeAttached({ timeout: 20_000 })
    // Opening the settled, still empty Worked for must not bring Thinking back.
    await expect(page.getByTestId('codex-worked-duration'), 'The settled turn should fold into Worked for.').toBeAttached({ timeout: 10_000 })
    expect(await expandActivityDetails(page, 5_000), 'The settled Worked for opens.').toBe(true)
    await expect(thinking, 'Thinking should disappear once the turn settles.').toHaveCount(0)

    const firstHistory = playhouse.cli('conversation', 'history', firstID)
    const firstMessages: any[] = firstHistory.messages ?? []
    expect(firstMessages.some(message => message.role === 'user' && message.text === firstPrompt)).toBe(true)
    expect(firstMessages.some(message => message.role === 'assistant' && message.text === 'OK.')).toBe(true)
    const secondHistory = playhouse.cli('conversation', 'history', secondID)
    const secondMessages: any[] = secondHistory.messages ?? []
    expect(secondMessages.some(message => message.role === 'user' && message.text === secondPrompt)).toBe(true)
    expect(secondMessages.some(message => message.role === 'assistant' && message.text === 'Inspection done: the workspace is ready.')).toBe(true)

    // Activity rows and their measured durations belong to the conversation that ran them.
    const parallelRows = (secondHistory.activities ?? []).filter((activity: any) => activity.id === 'toolu_read')
    expect(parallelRows.length, 'The parallel conversation should keep its own activity row.').toBe(1)
    expect(parallelRows[0]?.status).toBe('completed')
    expect(Number(parallelRows[0]?.durationMs ?? 0), "The parallel conversation's activity should persist its measured duration.").toBeGreaterThan(0)
    expect((firstHistory.activities ?? []).every((activity: any) => activity.id !== 'toolu_read'),
      "The held conversation must not inherit the parallel conversation's activity.").toBe(true)

    // Each turn ran its CLI process inside its own task worktree.
    const turns: any[] = fixtureHistory(executable).turns ?? []
    const workingDirectory = (prompt: string) => turns.find(turn => turn.userText === prompt)?.cwd as string | undefined
    const worktree = (id: string) => taskRecord(playhouse, id).repositoryWorktrees?.[0]?.worktreePath as string
    const resolved = (path: string | undefined) => path ? realpathSync(path) : path
    expect(resolved(workingDirectory(firstPrompt))).toBe(resolved(worktree(firstID)))
    expect(resolved(workingDirectory(secondPrompt))).toBe(resolved(worktree(secondID)))
  } finally {
    if (exists(ready)) writeFileSync(release, 'Release the first Claude turn.\n')
  }
})

const ISOLATES = 'test_conversation_isolates_failing_claude_turn_from_parallel_send'

// case-contract: test_conversation_isolates_failing_claude_turn_from_parallel_send | A failing Claude turn does not disturb a conversation running in parallel. While one task's turn is held and then fails, a second task's send from a separate process completes on its own session and reaches Waiting Response; the failing task keeps its user message in its conversation, where the open and reopened task show it, with an empty composer and no unsent draft, records no final answer, and its provider process exit is the only failure in diagnostics. The UI shows the parallel answer after reopening its task with fresh history. While the failing task's conversation is open and its turn held, the parallel turn starts, finishes and advances only its own revision: CLI/XPC runtime still reports the held session active and interruptible and the parallel session inactive, and the open conversation still offers an enabled Stop and never shows the parallel answer.
test('test_conversation_isolates_failing_claude_turn_from_parallel_send', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-parallel-failure')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  const firstID: string = playhouse.cli('task', 'create', '--title', 'Failing Claude conversation', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('primary'), '--provider', 'claude').id
  const secondID: string = playhouse.cli('task', 'create', '--title', 'Unaffected Claude conversation', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('secondary'), '--provider', 'claude').id
  const ready = `${executable}.concurrent-turn-ready`, release = `${executable}.concurrent-turn-release`
  const firstPrompt = 'Please fail-after-hold-claude-turn-for-concurrency.'
  const secondPrompt = 'Second Claude turn after failure.'
  try {
    await openTask(page, 'Failing Claude conversation')
    const composer = page.getByTestId('message-composer')
    await expect(composer).toBeVisible({ timeout: 10_000 })
    await sendFromComposer(page, firstPrompt)
    await waitForFile(ready, 15_000, 'The failing Claude turn should be held before the parallel send.')
    // The native case's second send already comes from a separate CLI process.
    playhouse.cliWith({ PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: executable }, 'conversation', 'send', secondID, '--message', secondPrompt)
    expect(taskRecord(playhouse, firstID).status, 'The failing turn must still be held while the parallel conversation completes.').toBe('In Progress')
    await expect.poll(() => taskStatus(playhouse, secondID), { timeout: 10_000 }).toBe('Waiting Response')
    // The parallel turn started, finished and advanced its own revision while this conversation
    // stayed open. The open conversation follows only its own runtime state.
    const heldSessionID: string = taskRecord(playhouse, firstID).claudeSessionID
    const parallelSessionID: string = taskRecord(playhouse, secondID).claudeSessionID
    expect(heldSessionID).toBeTruthy()
    expect(parallelSessionID).toBeTruthy()
    expect(heldSessionID).not.toBe(parallelSessionID)
    const runtime = playhouse.cli('conversation', 'runtime')
    expect(runtime.activeThreadIDs ?? [], 'The held turn stays active.').toContain(heldSessionID)
    expect(runtime.interruptibleThreadIDs ?? [], 'The held turn stays interruptible.').toContain(heldSessionID)
    expect(runtime.activeThreadIDs ?? [], 'The parallel turn has ended.').not.toContain(parallelSessionID)
    expect(runtime.conversationRevisions?.[secondID], 'The parallel turn advanced its own revision.').toBeDefined()
    const heldStop = page.getByTestId('pause-response-button')
    await expect(heldStop, "The open conversation's held turn still offers Stop after another task's turn.").toBeAttached({ timeout: 5_000 })
    await expect(heldStop, "Stop stays enabled while the open conversation's own turn is held.").toBeEnabled()
    await expect(transcriptMessage(page, 'OK.'), "The parallel conversation's answer must not appear in the open one.").toHaveCount(0)
    await attachScreenshot(page, ISOLATES, 'Open conversation keeps its held turn after a parallel task answers')

    writeFileSync(release, 'Fail the first Claude turn.\n')
    const exitFailures = () => playhouse.diagnostics().filter(event => event.event === 'claude.process.exited' && event.exitStatus === '1')
    await expect.poll(() => exitFailures().length > 0, { timeout: 15_000, message: 'The failing Claude process exit should be recorded.' }).toBe(true)
    const firstSessionID: string = taskRecord(playhouse, firstID).claudeSessionID
    expect([...new Set(exitFailures().map(event => event.activeThreadID))], 'Only the failing conversation\'s Claude process should exit with a failure.')
      .toEqual([firstSessionID])
    // The failed send keeps its prompt in the conversation, so it isn't also returned to the composer.
    await expect(page.getByTestId('codex-chat-error'), 'The failing turn should be reported in its conversation.').toBeAttached({ timeout: 10_000 })
    await expect(transcriptMessage(page, firstPrompt), "The failing turn's prompt stays in its conversation.").toBeAttached({ timeout: 10_000 })
    await expect(composer, "The failing turn's prompt must not return to the composer.").toHaveText('')
    expect(taskRecord(playhouse, firstID).hasUnsentDraft, "The failing turn's prompt must not be saved as an unsent draft.").toBe(false)
    await attachScreenshot(page, ISOLATES, 'Failed Claude turn keeps its prompt in the conversation with an empty composer')

    const firstMessages = historyMessages(playhouse, firstID)
    expect(firstMessages.some(message => message.role === 'user' && message.text === firstPrompt)).toBe(true)
    expect(firstMessages.some(message => message.phase === 'final_answer')).toBe(false)
    const secondMessages = historyMessages(playhouse, secondID)
    expect(secondMessages.some(message => message.role === 'user' && message.text === secondPrompt)).toBe(true)
    expect(secondMessages.some(message => message.role === 'assistant' && message.text === 'OK.')).toBe(true)

    await returnToBoard(page)
    await openTask(page, 'Failing Claude conversation')
    await expect(transcriptMessage(page, firstPrompt), 'Reopening keeps the failing prompt in the conversation.').toBeAttached({ timeout: 15_000 })
    await expect(page.getByTestId('message-composer'), 'Reopening must not restore the failing prompt to the composer.').toHaveText('')
    await returnToBoard(page)
    await openTask(page, 'Unaffected Claude conversation')
    await expect(transcriptMessage(page, 'OK.'), 'The reopened UI should show the parallel answer from persisted history.').toBeAttached({ timeout: 15_000 })
  } finally {
    if (exists(ready)) writeFileSync(release, 'Fail the first Claude turn.\n')
  }
})

// case-contract: test_conversation_serializes_concurrent_sends | Two concurrent sends for the same task are serialized across the app and CLI/XPC paths against the local Codex app-server fixture; the second waits for the first, both complete on the persisted thread, the task remains In Progress while a send is active, and successful turns without outcome calls finish in Waiting Response.
test('test_conversation_serializes_concurrent_sends', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const executable = playhouse.codexFixture('concurrent-serial-success-wait')
  expect(exists(executable), 'The shared app-server fixture is installed.').toBe(true)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))

  const task = playhouse.cli('task', 'create', '--title', 'Concurrent conversation sends', '--prompt', fixtureTaskPrompt, '--repo', playhouse.repository('primary'))
  const taskID: string = task.id
  expect(taskID, 'The CLI returns the created task.').toBeTruthy()
  expect(task.status).toBe('Backlog')
  const firstPrompt = 'First serialized message.'
  const secondPrompt = 'Second serialized message.'
  const firstReady = `${executable}.resolve-ready`, firstRelease = `${executable}.resolve-continue`
  const secondStarted = `${executable}.serial-second-turn-started`
  try {
    await openTask(page, 'Concurrent conversation sends')
    await expect(page.getByTestId('message-composer')).toBeVisible({ timeout: 10_000 })
    // The first send comes from the window and the second from the CLI, so they race for the one reservation.
    await sendFromComposer(page, firstPrompt)
    await waitForFile(firstReady, 15_000, 'The first UI send should pause in the local app-server fixture before the CLI send begins.')
    expect(taskRecord(playhouse, taskID).status, 'The active UI send should keep the task In Progress.').toBe('In Progress')
    const secondTurn = playhouse.startCLI({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: executable }, 'conversation', 'send', taskID, '--message', secondPrompt)
    await page.waitForTimeout(250)
    expect(secondTurn.running, 'The second send should wait for the conversation-turn reservation held by the first send.').toBe(true)
    expect(exists(secondStarted), 'The shared app-server fixture must not receive the second turn until the first send releases its reservation.').toBe(false)
    expect(taskRecord(playhouse, taskID).status, 'A queued same-task send must not mark the task Blocked.').toBe('In Progress')
    // The open window follows the first turn while the second waits for the reservation.
    await expect(userMessageContaining(page, firstPrompt), 'The window shows the running first prompt.').toBeAttached({ timeout: 15_000 })
    await expect(page.getByTestId('pause-response-button'), 'The window shows the first turn running.').toBeAttached({ timeout: 10_000 })
    await expect(userMessageContaining(page, secondPrompt), 'The queued second prompt has not started a turn yet.').toHaveCount(0)
    await attachScreenshot(page, 'test_conversation_serializes_concurrent_sends', 'serialized-1-first-running-second-queued')

    writeFileSync(firstRelease, 'Release the first serialized turn.\n')
    // Send returns once the UI turn ends, unless the CLI's queued turn has already taken its place.
    await expect.poll(async () => await page.getByTestId('send-message-button').count() > 0 || exists(secondStarted), {
      timeout: 15_000, message: 'The UI send should finish after the fixture is released.'
    }).toBe(true)
    await waitForFile(secondStarted, 15_000, 'The CLI send should start after the UI turn releases its reservation.')
    const second = await secondTurn.finish(60_000)
    expect(second.status).toBe(0)
    expect(second.response.ok).toBe(true)
    await expect(page.getByTestId('send-message-button'), 'Send returns in the window once both turns have ended.').toBeVisible({ timeout: 15_000 })
    await expect(page.getByTestId('pause-response-button')).toHaveCount(0)

    expect(exists(secondStarted), 'The second app-server turn should begin after the first releases its reservation.').toBe(true)
    const saved = fixtureHistory(executable)
    expect(saved, 'The fixture saved its thread history.').toBeTruthy()
    expect(Array.isArray(saved.messages), 'The saved history has its messages.').toBe(true)
    // Playhouse's private outcome reminders are separate turns, not user messages.
    const persistedPrompts = (saved.messages ?? []).map((message: any) => message.userMessage).filter((text: unknown): text is string => typeof text === 'string')
      .filter((text: string) => !text.startsWith('Playhouse internal outcome nudge:'))
    expect(persistedPrompts, 'Both messages should persist in the same local Codex thread history.').toEqual([firstPrompt, secondPrompt])
    const threadID: string = saved.threadID
    expect(threadID).toBeTruthy()
    const protocolEvents: any[] = saved.events ?? []
    expect(protocolEvents.length, 'The saved history has its protocol events.').toBeGreaterThan(0)
    const threadMethods = protocolEvents.map(event => event.method).filter((method: unknown): method is string => typeof method === 'string' && method.startsWith('thread/'))
    expect(threadMethods.filter(method => method === 'thread/start').length).toBe(1)
    expect(threadMethods.filter(method => method === 'thread/resume').length).toBeGreaterThanOrEqual(1)
    expect(protocolEvents.every(event => event.threadID === threadID)).toBe(true)
    const persistedTurns: any[] = saved.messages ?? []
    expect(persistedTurns.every(turn => turn.threadID === threadID)).toBe(true)
    const turnIDs = persistedTurns.filter(turn => !String(turn.userMessage ?? '').startsWith('Playhouse internal outcome nudge:')).map(turn => turn.turnID).filter(Boolean)
    expect(turnIDs.length).toBe(2)
    expect(new Set(turnIDs).size, 'Each concurrent send should use a distinct Codex turn ID.').toBe(2)
    expect(protocolEvents.filter(event => event.method === 'turn/start').map(event => event.turnID).filter(Boolean))
      .toEqual(persistedTurns.map(turn => turn.turnID).filter(Boolean))
    const completed = taskRecord(playhouse, taskID)
    expect(completed, 'The task record is readable after both sends.').toBeTruthy()
    expect(completed.codexThreadID).toBe(threadID)
    expect(completed.status).toBe('Waiting Response')

    await app.close()
    app = await playhouse.launch()
    page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    await expectTaskIn(page, 'Concurrent conversation sends', 'Waiting Response')
    await openTask(page, 'Concurrent conversation sends')
    await revealWholeTranscript(page)
    await expect(transcriptMessage(page, firstPrompt), 'Reopening the task should retain the first completed send in conversation history.').toBeAttached({ timeout: 10_000 })
    await expect(transcriptMessage(page, secondPrompt), 'Reopening the task should load the completed second send.').toBeAttached({ timeout: 10_000 })
  } finally {
    if (exists(firstReady)) writeFileSync(firstRelease, 'Release the first serialized turn.\n')
  }
})

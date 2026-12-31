import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot, expectTaskIn } from './support/board'
import { expect, fixtureTaskPrompt, test, type Playhouse } from './support/playhouse'
import { clickStop, openTask, returnToBoard } from './support/transcript'
import { fixtureHistory, transcriptMessage, until } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'
import { disclosure, exists, scrollTranscriptUntilExists, thinking, waitForFile } from './support/transcript-tools'
import { taskRecord } from './support/transcript-turns'

/**
 * The composer's turn controls (Electron 09): Stop while the provider thinks, a Stop the provider
 * rejects, steering and queueing during an active turn, and editing a queued follow-up before it
 * is delivered as its own turn. Ports of PlayhouseUITestSupport01.exerciseStopDuringThinking and
 * exerciseRejectedStop and PlayhouseUITests+Cases16's steer and queue cases, with the same
 * fixtures by executable name and the same CLI/XPC checks.
 */

const cmd = process.platform === 'darwin' ? 'Meta' : 'Control'
/** The composer's steer shortcut: Cmd-Return on macOS, Ctrl-Return on Linux (ChatEditor.steerModifier). */
const steerKey = `${cmd}+Enter`
/** A 1×1 PNG, the native cases' NSBitmapImageRep(pixelsWide: 1, pixelsHigh: 1). */
const pngBase64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='

const composer = (page: Page) => page.getByTestId('message-composer')

/**
 * The native composer.typeKey("v", .command) with a PNG on the pasteboard: a paste event carrying
 * the image file on the CodeMirror editor, which hands it to the composer's image encoder.
 */
async function pasteImage(page: Page) {
  await composer(page).evaluate((element, base64) => {
    const bytes = Uint8Array.from(atob(base64), character => character.charCodeAt(0))
    const data = new DataTransfer()
    data.items.add(new File([bytes], 'pasted.png', { type: 'image/png' }))
    element.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
  }, pngBase64)
}

/** Types into the composer after focusing it (composer.click(); composer.typeText). */
async function typeInComposer(page: Page, text: string) {
  await composer(page).click()
  await page.keyboard.type(text)
}

/** The user bubbles labelled exactly `text` (identifier BEGINSWITH user-message- AND label == text). */
const userBubbles = (page: Page, text: string) =>
  page.locator('[data-testid^="user-message-"]').and(page.getByRole('group', { name: text, exact: true }))

/** The message ID of the user bubble showing `text`, or '' while none is rendered. */
async function userMessageID(page: Page, text: string): Promise<string> {
  const bubble = userBubbles(page, text).first()
  if (!(await bubble.count())) return ''
  return ((await bubble.getAttribute('data-testid')) ?? '').replace(/^user-message-/, '')
}

/** Every transcript image (chat-image-<message>-<index>), not the full-size viewer. */
const transcriptImages = (page: Page) => page.locator('[data-testid^="chat-image-"]:not([data-testid="chat-image-full-size"])')

const queueList = (playhouse: Playhouse, taskID: string): Record<string, any>[] => {
  try { return playhouse.cli<Record<string, any>[]>('conversation', 'queue-list', taskID) ?? [] } catch { return [] }
}

/** The click's ui.interaction.started shares its actionID with the request it started, which has an outcome. */
function interactionReachesBridge(playhouse: Playhouse, control: string, kind: string, command: string, taskID: string): boolean {
  const events = playhouse.diagnostics()
  const clicks = events.filter(event => event.event === 'ui.interaction.started' && String(event.control ?? '').endsWith(control)
    && event.kind === kind && event.taskID === taskID.toUpperCase() && event.disabled === 'false' && event.inputSource === 'mouse'
    && typeof event.view === 'string' && typeof event.actionID === 'string')
  return clicks.some(click => events.some(start => start.event === 'bridge.request.started' && start.command === command
    && start.actionID === click.actionID && String(start['argument.taskID'] ?? '').toUpperCase() === taskID.toUpperCase()
    && events.some(end => end.requestID === start.requestID && ['bridge.request.succeeded', 'bridge.request.failed'].includes(String(end.event))
      && end.actionID === click.actionID && typeof end.durationMilliseconds === 'string')))
}

// MARK: Stop during thinking

async function exerciseStopDuringThinking(playhouse: Playhouse, caseID: string, provider: 'codex' | 'claude', title: string) {
  test.setTimeout(240_000)
  // Both fixtures are installed so the provider switch after Stop reaches a fixture too.
  const codex = playhouse.codexFixture('hold-interrupt')
  const claude = playhouse.claudeFixture('claude-fixture-ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const executable = provider === 'codex' ? codex : claude
  const ready = `${executable}.interrupt-ready`, received = `${executable}.interrupt-received`, release = `${executable}.interrupt-release`
  // clearLaunchMarkers: a case that failed midway on the same fixture can leave a hold marker behind.
  for (const suffix of ['interrupt-ready', 'interrupt-received', 'interrupt-release', 'history']) rmSync(`${executable}.${suffix}`, { force: true })
  // The fixture acknowledges Stop while withholding the terminal event.
  writeFileSync(`${executable}.stop-ack-only`, '')

  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', provider).id
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold until stopped.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(ready, 15_000, `${provider} should be actively thinking before Stop is clicked.`)
    expect(taskRecord(playhouse, taskID).status).toBe('In Progress')
    const threadKey = provider === 'codex' ? 'codexThreadID' : 'claudeSessionID'
    const threadID: string = taskRecord(playhouse, taskID)[threadKey]
    expect(threadID, `The thinking ${provider} turn should have a native conversation ID.`).toBeTruthy()
    const thinkingRuntime = playhouse.cli('conversation', 'runtime')
    expect(thinkingRuntime.activeThreadIDs ?? [], "The daemon should report the window's thinking turn as active.").toContain(threadID)
    expect(thinkingRuntime.interruptibleThreadIDs ?? [], "The daemon should report the window's thinking turn as interruptible.").toContain(threadID)

    const activity = disclosure(page).first()
    await expect(activity, 'A thinking turn should surface its activity section.').toBeAttached({ timeout: 10_000 })
    await expect(activity).toHaveAttribute('data-accessibility-value', 'Expanded, down chevron', { timeout: 10_000 })
    await expect(thinking(page).first(), 'The running tool should show Thinking.').toBeAttached({ timeout: 10_000 })
    const stop = page.getByTestId('pause-response-button')
    await expect(stop, 'Stop should be enabled while the provider turn is active, before any text is written.').toBeEnabled({ timeout: 10_000 })
    await clickStop(stop)
    // The window shows the stop at once, while the provider still holds its acknowledgment.
    await expect(page.getByTestId('send-message-button'), 'Send should replace Stop as soon as Stop is clicked.').toBeVisible({ timeout: 2_000 })
    await expect(page.getByTestId('pause-response-button'), 'Stop should be gone as soon as it is clicked.').toHaveCount(0)
    await attachScreenshot(page, caseID, `Stop shows at once before ${provider} acknowledges`)
    await attachElementScreenshot(page.getByTestId('send-message-button'), caseID, `The Send button before ${provider} acknowledges`)
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 5_000, message: 'The task should move to Waiting Response immediately after Stop.' })
      .toBe('Waiting Response')
    await waitForFile(received, 10_000, `${provider} should receive its native interrupt.`)
    expect(taskRecord(playhouse, taskID).status, 'The task should move before the provider acknowledges the interrupt.').toBe('Waiting Response')

    // switchProviderAfterStop: Playhouse settles the turn, so the provider can change before the provider's terminal event.
    const nextProvider = provider === 'codex' ? 'claude' : 'codex'
    const menu = page.getByTestId('conversation-provider-menu')
    await expect(menu).toBeEnabled({ timeout: 5_000 })
    await menu.click()
    const choice = page.getByTestId(`conversation-provider-${nextProvider}`)
    await expect(choice).toBeVisible({ timeout: 5_000 })
    // assertMenuRowsUnique
    for (const id of ['codex', 'claude', 'opencode']) expect(await page.getByTestId(`conversation-provider-${id}`).count()).toBeLessThanOrEqual(1)
    await choice.click()
    await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'bridge.request.started' && event.command === 'conversation.provider.set'), {
      timeout: 4_000, message: 'The switch request should reach the daemon before interrupt acknowledgment.'
    }).toBe(true)
    writeFileSync(release, 'acknowledge interrupt\n')
    await expect.poll(() => taskRecord(playhouse, taskID).conversationProvider, {
      timeout: 15_000, message: 'Selecting a different provider should save after Stop even without a terminal event.'
    }).toBe(nextProvider)
    await attachScreenshot(page, caseID, `Switched to ${nextProvider} after Stop`)
    await attachElementScreenshot(menu, caseID, 'Provider after Stop')

    // Send and Stop clicks record ui.interaction.started, and their actionID links each click to
    // its bridge request and the request's recorded outcome.
    await expect.poll(() => [['send-message-button', 'send', 'conversation.send'], ['pause-response-button', 'stop', 'conversation.stop']]
      .every(([control, kind, command]) => interactionReachesBridge(playhouse, control, kind, command, taskID)), {
      timeout: 10_000, message: 'Send and Stop clicks are linked by actionID to their bridge requests and outcomes.'
    }).toBe(true)
    expect(JSON.stringify(playhouse.diagnostics()).includes('Hold until stopped.'), 'Diagnostics omit the submitted text.').toBe(false)

    await expectTaskIn(page, title, 'Waiting Response')
    await openTask(page, title)
    const record = taskRecord(playhouse, taskID)
    expect(record.status).toBe('Waiting Response')
    expect(record.statusMessage == null, 'A user-requested stop should not leave a failure reason.').toBe(true)
    // A user-initiated Stop settles with no final answer and no Blocked reason; the fixture's
    // reported activity keeps the section mounted, so the fold is distinguishable from no section.
    const reopenedActivity = disclosure(page).first()
    await expect(reopenedActivity, 'A user-initiated Stop should fold its activity section away once the daemon reports the turn no longer active.')
      .toHaveAttribute('data-accessibility-value', 'Collapsed, right chevron', { timeout: 10_000 })
    await expect(reopenedActivity, "The stopped turn's activity section should stay available, just folded.").toBeAttached()
    const settled = playhouse.cli('conversation', 'runtime')
    expect(settled.activeThreadIDs ?? [], 'A stopped turn is no longer active in the daemon.').not.toContain(threadID)
    expect(settled.interruptedThreadIDs ?? [], 'The daemon should remember that the window paused the turn.').toContain(threadID)
    await attachScreenshot(page, caseID, 'Stopped turn folded after reopening')

    if (provider === 'codex') {
      ;({ app, page } = await relaunch(playhouse, app))
      await openTask(page, title)
      const stored: any[] = playhouse.cli('conversation', 'history', taskID).messages ?? []
      const promptID: string | undefined = stored.find(message => message.role === 'user')?.id
      expect(promptID).toBeTruthy()
      const time = page.getByTestId(`message-time-${promptID}`)
      await expect(time, 'The stored message time survives interruption and relaunch.').toBeAttached({ timeout: 10_000 })
      await attachScreenshot(page, caseID, 'Interrupted Codex message timestamp')
      await attachElementScreenshot(time, caseID, 'Interrupted Codex timestamp detail')
    }
  } finally {
    if (exists(ready)) writeFileSync(release, 'acknowledge interrupt\n')
    rmSync(`${executable}.stop-ack-only`, { force: true })
  }
}

// case-contract: test_codex_stop_interrupts_thinking_turn_and_waits_for_response | Clicking Stop during Codex reasoning immediately moves the task to Waiting Response and sends Codex's turn-scoped turn/interrupt request. The accepted interruption settles the send without changing the task to Blocked, and a fresh CLI/XPC read confirms the status persisted. A fresh `conversation runtime` read from the daemon reports the turn active and interruptible while it thinks, and interrupted but no longer active once the stop settles. The turn's activity section starts expanded and a Thinking spinner is visible while the command runs. The activity section folds back once the stop settles with no final answer. The observed Codex message time survives interruption and reload. In the window Send replaces Stop at once, before the provider acknowledges the interrupt. The fixture acknowledges Stop while withholding the terminal event. Playhouse settles the turn and allows a provider switch. Diagnostics link Send and Stop to their bridge requests by ID, include outcomes, and omit the submitted text.
test('test_codex_stop_interrupts_thinking_turn_and_waits_for_response', async ({ playhouse }) => {
  await exerciseStopDuringThinking(playhouse, 'test_codex_stop_interrupts_thinking_turn_and_waits_for_response', 'codex', 'Codex stop while thinking')
})

// case-contract: test_claude_stop_interrupts_thinking_turn_and_waits_for_response | Clicking Stop during Claude reasoning immediately moves the task to Waiting Response and sends Claude's session-scoped control interrupt. The accepted interruption settles the send without changing the task to Blocked, and a fresh CLI/XPC read confirms the status persisted. A fresh `conversation runtime` read from the daemon reports the turn active and interruptible while it thinks, and interrupted but no longer active once the stop settles. The turn's activity section starts expanded and a Thinking spinner is visible while the command runs. The activity section folds back once the stop settles with no final answer. In the window Send replaces Stop at once, before the provider acknowledges the interrupt. The fixture acknowledges Stop while withholding the terminal event. Playhouse settles the turn and allows a provider switch. Diagnostics link Send and Stop to their bridge requests by ID, include outcomes, and omit the submitted text.
test('test_claude_stop_interrupts_thinking_turn_and_waits_for_response', async ({ playhouse }) => {
  await exerciseStopDuringThinking(playhouse, 'test_claude_stop_interrupts_thinking_turn_and_waits_for_response', 'claude', 'Claude stop while thinking')
})

// MARK: Rejected stop

async function exerciseRejectedStop(playhouse: Playhouse, caseID: string, provider: 'codex' | 'claude', title: string) {
  test.setTimeout(180_000)
  const executable = provider === 'codex' ? playhouse.codexFixture('hold-reject-interrupt') : playhouse.claudeFixture('claude-fixture-hold-reject-interrupt')
  if (provider === 'codex') playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  else playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const ready = `${executable}.interrupt-ready`, received = `${executable}.interrupt-received`
  const reject = `${executable}.interrupt-reject`, release = `${executable}.interrupt-release`
  for (const path of [ready, received, reject, release, `${executable}.history`]) rmSync(path, { force: true })

  const taskID: string = playhouse.cli('task', 'create', '--title', title, '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', provider).id
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  try {
    await openTask(page, title)
    await expect(composer(page)).toBeVisible({ timeout: 10_000 })
    await typeInComposer(page, 'Hold until stopped.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(ready, 15_000, `${provider} should be thinking before the rejected Stop.`)
    await clickStop(page.getByTestId('pause-response-button'))
    await expect(page.getByTestId('send-message-button'), `Send should replace Stop at once, before ${provider} answers.`).toBeVisible({ timeout: 2_000 })
    await attachScreenshot(page, caseID, `Rejected stop: Send shows at once before ${provider} answers`)
    await waitForFile(received, 10_000, `${provider} should receive its native interrupt before rejecting it.`)
    expect(taskRecord(playhouse, taskID).status, 'The optimistic pause should persist while rejection is pending.').toBe('Waiting Response')
    writeFileSync(reject, 'reject interrupt\n')
    const stopError = page.getByTestId('codex-chat-error')
    await expect(stopError, "The UI should report the provider's rejected interrupt.").toBeVisible({ timeout: 10_000 })
    await expect(stopError, 'The visible error should explain that the provider rejected Stop.').toContainText(/rejected/i)
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 5_000, message: 'A rejected stop should restore In Progress while the turn remains active.' })
      .toBe('In Progress')
    const restoredStop = page.getByTestId('pause-response-button')
    await expect(restoredStop, `Stop should return when ${provider} refuses to stop the turn.`).toBeVisible({ timeout: 5_000 })
    await expect(restoredStop, 'The turn that is still running can be stopped again.').toBeEnabled()
    await expect(page.getByTestId('continue-response-button'), 'A turn that is still running has nothing to continue.').toHaveCount(0)
    await attachScreenshot(page, caseID, `Rejected stop: Stop is back after ${provider} refused`)
    await attachElementScreenshot(restoredStop, caseID, 'Rejected stop: the restored Stop button')
    await expectTaskIn(page, title, 'In Progress')
    writeFileSync(release, 'finish active turn\n')
    await expect.poll(() => taskRecord(playhouse, taskID).status, { timeout: 15_000, message: 'The original turn should complete normally and return the task for review.' })
      .toBe('Waiting Response')
    await expectTaskIn(page, title, 'Waiting Response')
    await attachScreenshot(page, caseID, 'Rejected stop: the original turn completed into Waiting Response')
  } finally {
    if (exists(ready)) { writeFileSync(reject, 'reject interrupt\n'); writeFileSync(release, 'finish active turn\n') }
  }
}

// case-contract: test_codex_stop_rejection_restores_active_task | If Codex rejects turn/interrupt while its turn is still active, Stop reports the provider failure and the task returns to In Progress; in the window Send replaces Stop at once and gives way to Stop again when the provider refuses; releasing the fixture lets the original turn complete normally into Waiting Response.
test('test_codex_stop_rejection_restores_active_task', async ({ playhouse }) => {
  await exerciseRejectedStop(playhouse, 'test_codex_stop_rejection_restores_active_task', 'codex', 'Codex rejected stop')
})

// case-contract: test_claude_stop_rejection_restores_active_task | If Claude rejects its session control interrupt while its turn is still active, Stop reports the provider failure and the task returns to In Progress; in the window Send replaces Stop at once and gives way to Stop again when the provider refuses; releasing the fixture lets the original turn complete normally into Waiting Response.
test('test_claude_stop_rejection_restores_active_task', async ({ playhouse }) => {
  await exerciseRejectedStop(playhouse, 'test_claude_stop_rejection_restores_active_task', 'claude', 'Claude rejected stop')
})

// MARK: Steering and queueing

const steerQueueMarkers = ['resolve-ready', 'resolve-continue', 'serial-first-turn', 'serial-second-turn-started', 'history', 'reject-next-steer',
  'hold-next-queued-turn', 'queued-turn-ready', 'queued-turn-release', 'fail-next-turn-start', 'steers-received', 'thread-start-pause',
  'thread-start-ready', 'thread-start-release', 'complete-before-steer-rejection']

/** steerQueuedRow: clicks a row's Steer until its targeted turn starts, or the row is no longer waiting. */
async function steerQueuedRow(page: Page, playhouse: Playhouse, rowID: string, taskID: string, started: string) {
  const steer = page.getByTestId(`steer-queued-message-${rowID}`)
  for (let attempt = 0; attempt < 3; attempt++) {
    await steer.click()
    if (await until(() => exists(started), 4_000)) return
    const state = queueList(playhouse, taskID).find(row => row.id === rowID)?.state
    if (state !== 'queued' || !(await steer.count())) return
  }
}

const STEERS = 'test_conversation_steers_and_queues_active_turn'

// case-contract: test_conversation_steers_and_queues_active_turn | When a steer misses its active turn, CLI/XPC and UI accept it into the durable queue for its own turn; opening an empty task waits for the model-aware prompt and omits the generic Start a conversation heading; with no active turn, missed composer and queued-row steers start their own turns without blocking other steering and leave the queue; queued fallback survives process exit or app relaunch and is drained exactly once; a missed regular or queued-row steer arriving during targeted queue dispatch is drained afterward exactly once; a follow-up being delivered stays claimed as dispatching and leaves the visible queue while its own turn runs, its message entering the conversation before that turn's reply; a missed queued-row steer from the CLI returns to the waiting queue and shows its row again in the app before the targeted turn ends; a failed targeted turn remains needs-action, stays out of the conversation history, and does not drain later messages; malformed steer images fail validation; CLI/XPC steering routes image data to a UI-owned active turn and appears in the conversation. Send and Return steer the active turn. An accepted steer delivers its text and attached images, leaves the waiting queue intact, and clears the draft and image preview; if the active turn changes before delivery, it clears the draft and queues the complete message for its own turn; a steer the provider refuses for any other reason reports the provider's error, is not queued, and returns its text and image to the composer with no message left in the transcript. In the UI, Queue appears only during an active turn with nonblank draft text. Send replaces Stop for pending comments or a draft and steers comments with any draft once, and Queue sits to the right of Send at a smaller size. Queue saves the follow-up with its attached image, clears the draft and preview so Stop returns, and marks the row with its image count; the queued image persists across reopening without returning to the composer, and malformed queued images fail validation. Its row Steer uses the active turn ID, delivers both text and image to the provider, appears in the transcript with its image, and removes the item only after acceptance. The active response control is labeled Stop response. Follow-ups persist across reopening, expose per-row Steer, Edit, Copy, and Remove actions, and a distinct after-turn follow-up dispatches once after a matching completion and is removed only after successful delivery; removing an unknown queue ID fails without changing the queue.
test('test_conversation_steers_and_queues_active_turn', async ({ playhouse }) => {
  test.setTimeout(600_000)
  const fixture = playhouse.codexFixture('steer-queue-serial-success-wait')
  const marker = (suffix: string) => `${fixture}.${suffix}`
  for (const suffix of steerQueueMarkers) rmSync(marker(suffix), { force: true })
  writeFileSync(marker('reject-next-steer'), 'no active turn to steer\n')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = fixture
  const launchWindowTitle = 'Playhouse · steer-queue-test'
  playhouse.env.PLAYHOUSE_WINDOW_TITLE = launchWindowTitle
  let app: ElectronApplication = await playhouse.launch()
  let page: Page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getTitle()),
    'The configured launch title should identify the worktree in the window chrome.').toBe(launchWindowTitle)
  const title = 'Active turn message controls'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  await openTask(page, title)

  const firstPrompt = 'Start the active turn before steering and queueing.'
  const steeringText = 'Keep the current approach and simplify the final change.'
  const missedRowSteerText = 'Queue this missed row steer for its own turn.'
  const rowSteeringText = 'Send this queued follow-up into the active turn.'
  const queuedText = 'After the current work, verify the saved follow-up.'
  const ready = marker('resolve-ready'), release = marker('resolve-continue')
  const rejectNextSteer = marker('reject-next-steer')
  const targetedReady = marker('queued-turn-ready'), targetedRelease = marker('queued-turn-release')
  const queue = () => queueList(playhouse, taskID)
  const queueItem = (predicate: (row: Record<string, any>) => boolean) => queue().find(predicate)
  const error = page.getByTestId('codex-chat-error')
  try {
    await expect(page.getByTestId('model-prompt'), 'Conversation history should finish loading before the composer is used.').toContainText('Send a message to Codex ·', { timeout: 15_000 })
    await expect(page.getByText('Start a conversation', { exact: true }), 'The empty state should not include the removed generic heading.').toHaveCount(0)
    await expect(composer(page), 'The message editor should be exposed.').toBeVisible({ timeout: 15_000 })
    await typeInComposer(page, firstPrompt)
    await expect(composer(page), 'The first prompt must be present before starting the fixture turn.').toHaveText(firstPrompt)
    await expect(page.getByTestId('composer-queue-message-button'), 'Queue should be hidden before a turn begins.').toHaveCount(0)
    await expect(page.getByTestId('send-message-button'), 'The exact first prompt should enable Send before starting the fixture turn.').toBeEnabled()
    await page.getByTestId('send-message-button').click()
    await waitForFile(ready, 15_000, 'The fixture should hold the current turn active.')
    await expect(page.getByTestId('steer-current-turn-button'), 'The old footer Steer button should be absent.').toHaveCount(0)
    await expect(page.getByTestId('composer-queue-message-button'), 'Queue should be hidden for an empty composer.').toHaveCount(0)
    await expect(page.getByTestId('pause-response-button'), 'The active-turn control should match the reference stop affordance.').toHaveAttribute('aria-label', 'Stop response')
    await expect(page.getByTestId('composer-placeholder'), 'The active composer should identify follow-up changes.').toHaveText('Ask for follow-up changes')
    await attachScreenshot(page, STEERS, 'Active turn with an empty composer')

    // A CLI steer the turn misses is queued, leaving the window's draft alone.
    const preservedDraft = 'Keep this unsent draft while steering.'
    await typeInComposer(page, preservedDraft)
    const missedSteer = playhouse.cli('conversation', 'steer', taskID, '--message', 'Queue this missed steer.')
    expect(missedSteer.accepted).toBe(true)
    expect(missedSteer.queued).toBe(true)
    await expect(composer(page), 'A CLI steer should leave a non-empty composer draft unchanged.').toHaveText(preservedDraft)
    const missedQueueItem = queueItem(row => row.text === 'Queue this missed steer.')
    expect(missedQueueItem?.state).toBe('queued')
    playhouse.cli('conversation', 'queue-remove', taskID, missedQueueItem!.id)
    await composer(page).click()
    await page.keyboard.press(`${cmd}+KeyA`)
    await page.keyboard.press('Backspace')

    // Malformed images fail validation; an image-bearing CLI steer reaches the window's turn.
    const invalidImage = join(playhouse.dataDirectory, 'invalid-steer.png')
    writeFileSync(invalidImage, 'not an image')
    const invalidSteer = playhouse.cliFailureWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: fixture }, 'conversation', 'steer', taskID, '--message', steeringText, '--image', invalidImage)
    expect(invalidSteer.status).toBe(2)
    expect(invalidSteer.code).toBe('invalid_argument')
    const invalidQueue = playhouse.cliFailure('conversation', 'queue', taskID, '--message', 'Reject this queued image.', '--image', invalidImage)
    expect(invalidQueue.status).toBe(2)
    expect(invalidQueue.code).toBe('invalid_argument')
    const cliImage = join(playhouse.dataDirectory, 'cli-steer.png')
    writeFileSync(cliImage, Buffer.from(pngBase64, 'base64'))
    const remoteSteer = playhouse.cli('conversation', 'steer', taskID, '--message', steeringText, '--image', cliImage)
    expect(remoteSteer.accepted, 'CLI/XPC steering should route to the UI-owned active turn.').toBe(true)
    await expect(transcriptMessage(page, steeringText)).toBeAttached({ timeout: 10_000 })
    let cliSteerID = await userMessageID(page, steeringText)
    expect(cliSteerID, 'The CLI/XPC steer should render as a user message.').not.toBe('')
    await expect(transcriptImages(page).first(), 'An image-bearing CLI/XPC steer should render in the visible transcript.').toBeAttached({ timeout: 5_000 })
    await expect(transcriptImages(page)).toHaveCount(1)

    for (const draft of ['', 'Also simplify this.']) {
      const comment = draft ? 'Comment with draft.' : 'Comment alone.'
      await returnToBoard(page)
      playhouse.cli('task', 'comments', taskID, '--json', JSON.stringify([{
        id: crypto.randomUUID().toUpperCase(), messageID: cliSteerID, blockID: 0,
        startOffset: 0, endBlockID: 0, endOffset: 4, text: steeringText.slice(0, 4), comment, pending: true
      }]))
      await openTask(page, title)
      await expect(page.getByTestId('pending-comment-count')).toBeVisible()
      await expect(transcriptMessage(page, steeringText)).toBeAttached()
      cliSteerID = await userMessageID(page, steeringText)
      await expect(page.getByTestId('pause-response-button')).toHaveCount(0)
      await expect(page.getByTestId('send-message-button')).toBeEnabled()
      if (draft) {
        await typeInComposer(page, draft)
        const queueButton = page.getByTestId('composer-queue-message-button')
        await expect(queueButton).toHaveAccessibleName('Queue message')
        await expect(queueButton.locator('[data-icon="playhouse.queue"]')).toBeVisible()
        await attachScreenshot(page, STEERS, 'comment-draft-queue')
      }
      await page.getByTestId('send-message-button').click()
      await expect(page.getByTestId('pending-comment-count')).toHaveCount(0)
      await expect(page.getByTestId('pause-response-button')).toBeVisible()
      await expect.poll(() => playhouse.cli('task', 'get', taskID).pendingCommentCount).toBe(0)
    }

    // Send steers the active turn with its text and pasted image.
    const uiSteeringText = 'Make the final change concise and focused.'
    await typeInComposer(page, uiSteeringText)
    await pasteImage(page)
    await expect(page.getByTestId('pending-chat-images'), 'An image attached to a steer should remain previewed until accepted.').toBeVisible({ timeout: 5_000 })
    rmSync(marker('steers-received'), { force: true })
    const queueBeforeSend = queue().map(row => row.id)
    await expect(page.getByTestId('send-message-button')).toHaveAttribute('title', 'Steer the current turn')
    await page.getByTestId('send-message-button').click()
    await expect(transcriptMessage(page, uiSteeringText), 'Send should show the steer in the transcript at once.').toBeAttached({ timeout: 2_000 })
    await waitForFile(marker('steers-received'), 10_000, 'Send should steer the active turn with the composer text and image.')
    expect(queue().map(row => row.id), 'Send should leave the waiting queue intact.').toEqual(queueBeforeSend)
    // The bubble's ID is looked up again on each poll: it changes when the saved message replaces the shown one.
    let uiSteerID = ''
    expect(await until(async () => {
      uiSteerID = await userMessageID(page, uiSteeringText)
      return uiSteerID !== '' && await page.getByTestId(`chat-image-${uiSteerID}-0`).count() > 0
    }, 10_000), 'The Send-button steer should render as a user message with its image.').toBe(true)
    await attachScreenshot(page, STEERS, 'Send steers the conversation during an active turn')
    await expect(page.getByTestId(`chat-image-${uiSteerID}-1`), 'The Send-button steer should show its one image once.').toHaveCount(0)
    await expect(userBubbles(page, uiSteeringText), 'The Send-button steer should render once.').toHaveCount(1)
    await expect(page.locator(`[data-testid^="chat-image-"]:not([data-testid="chat-image-full-size"]):not([data-testid^="chat-image-${cliSteerID}-"])`),
      "Only the Send-button steer's image should join the transcript.").toHaveCount(1)
    expect(await scrollTranscriptUntilExists(page, page.getByTestId(`chat-image-${cliSteerID}-0`)), 'The earlier CLI/XPC steer should keep its image.').toBe(true)
    await expect(page.getByTestId(`chat-image-${cliSteerID}-1`), 'The earlier CLI/XPC steer should keep exactly its one image.').toHaveCount(0)
    await expect(page.getByTestId('pending-chat-images'), 'An accepted steer should clear its image preview.').toHaveCount(0)
    await expect(composer(page), 'An accepted Send-button steer should clear the draft.').toHaveText('')

    // A refusal that is not a missed turn is an error: the steer returns to the composer.
    const missedUISteerText = 'Queue this missed UI steer with its image.'
    const queueBeforeRefusal = queue().length
    writeFileSync(rejectNextSteer, 'The fixture refused this steer.\n')
    await typeInComposer(page, missedUISteerText)
    await pasteImage(page)
    await expect(page.getByTestId('pending-chat-images'), "The steer's image should be previewed before Return.").toBeVisible({ timeout: 5_000 })
    await page.keyboard.press('Enter')
    await expect(error, 'A steer Codex refuses for another reason should report the error.').toBeVisible({ timeout: 10_000 })
    await expect(error, "The error should be the provider's.").toContainText(/refused this steer/i)
    await expect(composer(page), "A refused steer's text should return to the composer.").toHaveText(missedUISteerText, { timeout: 5_000 })
    await expect(page.getByTestId('pending-chat-images'), "A refused steer's image should return to the composer.").toBeVisible({ timeout: 5_000 })
    await expect(userBubbles(page, missedUISteerText), 'A refused steer should leave the transcript.').toHaveCount(0, { timeout: 5_000 })
    expect(queue().length, 'A refused steer must not be queued.').toBe(queueBeforeRefusal)
    await attachScreenshot(page, STEERS, 'Refused steer returns to the composer with its error')

    // The same steer again, now missing the turn: it is queued for a turn of its own.
    writeFileSync(rejectNextSteer, 'no active turn to steer\n')
    await composer(page).click()
    await page.keyboard.press(steerKey)
    await expect.poll(() => exists(rejectNextSteer), { timeout: 10_000, message: 'Codex should miss the steer.' }).toBe(false)
    await expect.poll(() => queue().some(row => row.text === missedUISteerText), { timeout: 10_000, message: 'A missed UI steer should be accepted into the follow-up queue.' }).toBe(true)
    await expect(composer(page), 'A missed UI steer should leave the composer clear.').toHaveText('')
    await expect(userBubbles(page, missedUISteerText), 'A missed steer waits in the queue, not in the transcript.').toHaveCount(0, { timeout: 5_000 })
    await expect(error, 'A missed UI steer should not show an error.').toHaveCount(0)
    const missedUISteerItem = queueItem(row => row.text === missedUISteerText)!
    expect(missedUISteerItem.state).toBe('queued')
    const queuedImages: string[] = missedUISteerItem.imageDataURLs ?? []
    expect(queuedImages.length, 'The queued fallback should preserve its attached image.').toBe(1)
    expect(queuedImages[0].startsWith('data:image/png;base64,')).toBe(true)
    await expect(page.getByTestId('pending-chat-images'), 'Queue acceptance should clear the attached image preview.').toHaveCount(0)

    // An ordinary follow-up: its row shows its actions and survives reopening.
    await typeInComposer(page, missedRowSteerText)
    await page.getByTestId('composer-queue-message-button').click()
    await expect.poll(() => queue().length, { timeout: 5_000, message: 'Both the missed composer steer and the ordinary follow-up should be queued.' }).toBe(2)
    const queuedID: string = queueItem(row => row.text === missedRowSteerText)!.id
    const queuedRowText = page.getByTestId(`queued-message-text-${queuedID}`)
    await expect(queuedRowText, 'Queued text should be visible in its composer row.').toBeVisible({ timeout: 10_000 })
    await expect(queuedRowText, 'The queue row should expose the actual follow-up text.').toHaveText(missedRowSteerText)
    await expect(page.getByTestId(`steer-queued-message-${queuedID}`), 'A queued follow-up should offer a per-row steer action.').toBeVisible()
    for (const action of ['edit', 'copy', 'remove']) {
      await expect(page.getByTestId(`${action}-queued-message-${queuedID}`), `A queued follow-up should offer its ${action} action on the row.`).toBeVisible()
    }
    await expect(page.getByTestId(`queued-message-more-${queuedID}`), 'Row actions replace the more-actions menu.').toHaveCount(0)
    await returnToBoard(page)
    await openTask(page, title)
    await expect(page.getByTestId(`queued-message-text-${queuedID}`), 'The queued row should render after reopening the task during the active turn.')
      .toHaveText(missedRowSteerText, { timeout: 10_000 })
    await expect(page.getByTestId(`steer-queued-message-${queuedID}`), 'Reopening should restore the queued row Steer action.').toBeVisible()

    // A row steer the turn misses returns the row to the waiting queue.
    writeFileSync(rejectNextSteer, 'expected active turn id stale-turn but found fixture-turn\n')
    await page.getByTestId(`steer-queued-message-${queuedID}`).click()
    await expect.poll(() => exists(rejectNextSteer), { timeout: 10_000, message: "Codex should miss the row's steer." }).toBe(false)
    await expect(page.getByTestId(`queued-message-text-${queuedID}`), 'A missed queued steer should return to the visible queue.').toBeVisible({ timeout: 10_000 })
    await expect(userBubbles(page, missedRowSteerText), 'A missed row steer waits in the queue, not in the transcript.').toHaveCount(0, { timeout: 5_000 })
    await expect(error, 'A missed queued steer should not surface an error.').toHaveCount(0)
    await expect.poll(() => queueItem(row => row.id === queuedID)?.state, { timeout: 10_000, message: 'A missed row steer should remain queued for its own turn.' }).toBe('queued')
    const missedRowFallback = queueItem(row => row.id === queuedID)!
    await returnToBoard(page)
    await openTask(page, title)
    await expect(page.getByTestId(`queued-message-text-${queuedID}`), 'The missed row steer should persist in queued state after reopening.').toBeVisible({ timeout: 10_000 })
    expect(missedRowFallback.text).toBe(missedRowSteerText)

    // Removing an unknown queue ID fails without changing the queue.
    const retainedQueueID: string = playhouse.cli('conversation', 'queue', taskID, '--message', 'Keep this queued after an unknown removal.').id
    const invalidRemoval = playhouse.cliFailure('conversation', 'queue-remove', taskID, '00000000-0000-0000-0000-000000000000')
    expect(invalidRemoval.status).toBe(1)
    expect(invalidRemoval.code).toBe('invalid_transition')
    expect(queue().map(row => row.id), 'Removing an unknown ID must leave existing queued follow-ups unchanged.').toContain(retainedQueueID)

    // Queue saves a follow-up with its image; Send replaces Stop while there is a draft.
    await expect(composer(page), 'The composer should be empty before typing the second follow-up.').toHaveText('')
    await expect(page.getByTestId('pause-response-button'), 'The fixture turn should still be active, showing Stop, before typing a second follow-up.')
      .toHaveAttribute('aria-label', 'Stop response')
    await expect(page.getByTestId('send-message-button'), 'An empty composer during an active turn shows Stop, not Send.').toHaveCount(0)
    await composer(page).click()
    await pasteImage(page)
    await expect(page.getByTestId('pending-chat-images'), "The queued follow-up's image should be previewed before queueing.").toBeVisible({ timeout: 5_000 })
    await expect(page.getByTestId('composer-queue-message-button'), 'An attachment alone should leave Queue hidden.').toHaveCount(0)
    await page.keyboard.type(rowSteeringText)
    await expect(composer(page), 'The composer should contain the second follow-up before queueing.').toHaveText(rowSteeringText)
    const activeTurnSend = page.getByTestId('send-message-button')
    await expect(activeTurnSend, 'Send should replace Stop while the composer has a draft.').toBeVisible({ timeout: 5_000 })
    await expect(page.getByTestId('pause-response-button'), 'Stop should give way to Send while the composer has a draft.').toHaveCount(0)
    await expect(activeTurnSend, 'Send should be enabled during the active turn when the composer has a draft.').toBeEnabled()
    const queueButton = page.getByTestId('composer-queue-message-button')
    await expect(queueButton).toBeEnabled()
    const sendFrame = (await activeTurnSend.boundingBox())!, queueFrame = (await queueButton.boundingBox())!
    expect(queueFrame.x, 'Queue sits to the right of Send.').toBeGreaterThan(sendFrame.x + sendFrame.width)
    expect(queueFrame.width, 'Queue is narrower than Send.').toBeLessThan(sendFrame.width)
    expect(queueFrame.height, 'Queue is shorter than Send.').toBeLessThan(sendFrame.height)
    await attachScreenshot(page, STEERS, 'Send and Queue during an active turn')
    await attachElementScreenshot(queueButton, STEERS, 'Queue button during an active turn')
    await queueButton.click()
    await expect.poll(() => queue().some(row => row.text === rowSteeringText), { timeout: 5_000, message: 'Queue should save the typed follow-up while the active turn is held.' }).toBe(true)
    await expect(composer(page), 'Queue should clear the queued draft.').toHaveText('')
    const activeTurnControl = page.getByTestId('pause-response-button')
    await expect(activeTurnControl, 'Stop should return once the queued draft clears the composer.').toBeVisible({ timeout: 5_000 })
    await expect(page.getByTestId('composer-queue-message-button'), 'Queue should disappear after the draft clears.').toHaveCount(0)
    await expect(activeTurnControl).toHaveAttribute('aria-label', 'Stop response')
    await expect(activeTurnControl, 'Stop should still pause the running turn after Queue saves a follow-up.').toBeEnabled()
    const acceptedQueueItem = queueItem(row => row.text === rowSteeringText)!
    const acceptedQueueID: string = acceptedQueueItem.id
    const acceptedQueueImages: string[] = acceptedQueueItem.imageDataURLs ?? []
    expect(acceptedQueueImages.length, 'Queue should save the attached image with the follow-up.').toBe(1)
    expect(acceptedQueueImages[0].startsWith('data:image/png;base64,')).toBe(true)
    await expect(page.getByTestId('pending-chat-images'), 'Queueing a follow-up should clear its image preview.').toHaveCount(0)
    const rowImages = page.getByTestId(`queued-message-images-${acceptedQueueID}`)
    await expect(rowImages, 'A queued row should show that it carries an image.').toBeVisible({ timeout: 5_000 })
    // The native label is "1 attached image"; the Label atom exposes it as its help (title).
    await expect(rowImages).toHaveAttribute('title', '1 attached image')
    await attachScreenshot(page, STEERS, 'Queued follow-up with an attached image')
    await returnToBoard(page)
    await openTask(page, title)
    await expect(page.getByTestId(`queued-message-images-${acceptedQueueID}`), "The queued row's image should persist across reopening.").toBeVisible({ timeout: 10_000 })
    await expect(page.getByTestId('pending-chat-images'), 'A queued image must not return to the composer after reopening.').toHaveCount(0)

    // Row Steer delivers text and image to the active turn and removes the row after acceptance.
    await page.getByTestId(`steer-queued-message-${acceptedQueueID}`).click()
    await expect.poll(() => queue().some(row => row.id === acceptedQueueID), { timeout: 10_000, message: 'Steering a queued row should remove it after successful delivery.' }).toBe(false)
    await expect(page.getByTestId(`queued-message-text-${acceptedQueueID}`), 'Successful steering should remove the queued text from its row.').toHaveCount(0, { timeout: 5_000 })
    await expect(transcriptMessage(page, rowSteeringText), 'Per-row steering should appear in the active conversation.').toBeAttached({ timeout: 10_000 })
    let rowSteerID = ''
    expect(await until(async () => (rowSteerID = await userMessageID(page, rowSteeringText)) !== '', 10_000), 'The steered queued row should render as a user message.').toBe(true)
    await expect(page.getByTestId(`chat-image-${rowSteerID}-0`), 'A steered queued row should show its image in the transcript.').toBeAttached({ timeout: 10_000 })
    await expect(page.getByTestId(`chat-image-${rowSteerID}-1`), 'A steered queued row should show its one image once.').toHaveCount(0)
    // Every image at or below the steered row's bubble must be its own one image. The bubble and
    // the images are read in one layout pass, since the live turn can scroll the transcript between
    // separate reads.
    const imagesFromRowSteerDown = () => page.evaluate(id => {
      const bubble = document.querySelector(`[data-testid="user-message-${id}"]`)
      if (!bubble) return ['(steered row not rendered)']
      const top = bubble.getBoundingClientRect().top
      return [...document.querySelectorAll('[data-testid^="chat-image-"]:not([data-testid="chat-image-full-size"])')]
        .filter(image => image.getBoundingClientRect().top >= top - 1).map(image => image.getAttribute('data-testid') ?? '')
    }, rowSteerID)
    await expect.poll(imagesFromRowSteerDown, { timeout: 5_000, message: "Only the steered row's image should join the transcript from its message down." })
      .toEqual([`chat-image-${rowSteerID}-0`])
    await attachScreenshot(page, STEERS, 'Steered queued follow-up shows its image')

    // Remove drops a row; an after-turn follow-up dispatches once the turn completes.
    await typeInComposer(page, 'Remove this queued row.')
    await page.getByTestId('composer-queue-message-button').click()
    await expect.poll(() => queue().some(row => row.text === 'Remove this queued row.'), { timeout: 5_000 }).toBe(true)
    const removableID: string = queueItem(row => row.text === 'Remove this queued row.')!.id
    await page.getByTestId(`remove-queued-message-${removableID}`).click()
    await expect.poll(() => queue().some(row => row.id === removableID), { timeout: 10_000, message: 'Removing a queued row should persist through CLI/XPC.' }).toBe(false)
    await expect(page.getByTestId(`queued-message-text-${removableID}`), 'Removing a queued follow-up should remove the visible row.').toHaveCount(0, { timeout: 5_000 })
    await typeInComposer(page, queuedText)
    await page.getByTestId('composer-queue-message-button').click()
    await expect.poll(() => queue().some(row => row.text === queuedText), { timeout: 5_000 }).toBe(true)
    const afterTurnRowID: string = queueItem(row => row.text === queuedText)!.id
    const afterTurnRowText = page.getByTestId(`queued-message-text-${afterTurnRowID}`)
    await expect(afterTurnRowText, 'The after-turn follow-up should appear as a visible queue row before delivery.').toBeVisible({ timeout: 10_000 })

    writeFileSync(release, 'Release the active turn.\n')
    await expect.poll(() => queue().length, { timeout: 20_000, message: 'The queued message should dispatch once after the matching completed notification.' }).toBe(0)
    await expect(afterTurnRowText, 'The accepted after-turn follow-up should disappear from the visible queue.').toHaveCount(0, { timeout: 10_000 })
    expect(await scrollTranscriptUntilExists(page, transcriptMessage(page, queuedText), 10_000),
      'The accepted after-turn follow-up should appear in the conversation transcript.').toBe(true)
    await expect(page.getByTestId('composer-queue-message-button'), 'Queue should disappear when the turn settles.').toHaveCount(0, { timeout: 10_000 })

    // With no active turn, a row steer starts a targeted turn of its own, claimed as dispatching.
    const targetedText = 'Retry this row as its own turn.'
    const targetedID: string = playhouse.cli('conversation', 'queue', taskID, '--message', targetedText).id
    writeFileSync(marker('hold-next-queued-turn'), 'hold targeted delivery\n')
    await expect(page.getByTestId(`steer-queued-message-${targetedID}`)).toBeVisible({ timeout: 5_000 })
    await steerQueuedRow(page, playhouse, targetedID, taskID, targetedReady)
    await waitForFile(targetedReady, 10_000, 'A row steer with no active turn should start a targeted own-turn delivery.')
    expect(queueItem(row => row.id === targetedID)?.state, 'A follow-up stays durably claimed while its own turn runs.').toBe('dispatching')
    await expect(page.getByTestId(`queued-message-text-${targetedID}`), 'A follow-up being delivered should leave the visible queue while its turn runs.').toHaveCount(0, { timeout: 5_000 })
    await expect(page.getByTestId(`steer-queued-message-${targetedID}`), 'A follow-up being delivered should not offer Steer.').toHaveCount(0)
    await expect(transcriptMessage(page, targetedText), 'A follow-up being delivered should enter the conversation before its held turn replies.').toBeAttached({ timeout: 5_000 })
    const availableID: string = playhouse.cli('conversation', 'queue', taskID, '--message', 'Another follow-up remains steerable.').id
    const availableSteer = page.getByTestId(`steer-queued-message-${availableID}`)
    await expect(availableSteer).toBeVisible({ timeout: 10_000 })
    await expect(availableSteer, 'A fallback turn must not leave other steering buttons disabled.').toBeEnabled({ timeout: 10_000 })
    await attachScreenshot(page, STEERS, 'Delivering follow-up leaves other steering available')
    await attachElementScreenshot(availableSteer, STEERS, 'Follow-up steering remains available')
    await availableSteer.click()
    await expect(transcriptMessage(page, 'Another follow-up remains steerable.'), 'The available button must deliver its message during the held fallback turn.').toBeAttached({ timeout: 10_000 })

    // A missed steer during targeted dispatch is drained afterward exactly once.
    const overlapText = 'Queue this steer behind the targeted turn.'
    writeFileSync(rejectNextSteer, 'no active turn to steer\n')
    const overlapSteer = playhouse.cliWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: fixture }, 'conversation', 'steer', taskID, '--message', overlapText)
    expect(overlapSteer.accepted).toBe(true)
    expect(overlapSteer.queued, 'A missed steer during targeted dispatch should queue for the deferred full drain.').toBe(true)
    expect(queueItem(row => row.text === overlapText)?.state).toBe('queued')
    writeFileSync(targetedRelease, 'Release targeted delivery.\n')
    await expect.poll(() => queue().length, { timeout: 20_000, message: 'The deferred full drain should deliver the overlapping missed steer after targeted dispatch.' }).toBe(0)

    // A missed queued-row steer from the CLI returns to the window's queue and survives relaunch.
    const targetedRowText = 'Retry another row as its own turn.'
    const targetedRowID: string = playhouse.cli('conversation', 'queue', taskID, '--message', targetedRowText).id
    writeFileSync(marker('hold-next-queued-turn'), 'hold targeted row delivery\n')
    await expect(page.getByTestId(`steer-queued-message-${targetedRowID}`)).toBeVisible({ timeout: 5_000 })
    await steerQueuedRow(page, playhouse, targetedRowID, taskID, targetedReady)
    await waitForFile(targetedReady, 10_000, 'The targeted row turn should be held while a second row steer is submitted.')
    const missedRowOverlapText = 'Queue this missed row steer behind targeted dispatch.'
    await typeInComposer(page, missedRowOverlapText)
    await page.getByTestId('composer-queue-message-button').click()
    await expect.poll(() => queue().some(row => row.text === missedRowOverlapText), { timeout: 5_000 }).toBe(true)
    const missedRowOverlapID: string = queueItem(row => row.text === missedRowOverlapText)!.id
    writeFileSync(rejectNextSteer, 'expected active turn id stale-turn but found fixture-turn\n')
    await expect(page.getByTestId(`steer-queued-message-${missedRowOverlapID}`)).toBeVisible({ timeout: 5_000 })
    // Steer from the CLI, so this window learns of the requeue only through the bridge.
    const missedRowSteer = playhouse.cli('conversation', 'queue-steer', taskID, missedRowOverlapID)
    expect(missedRowSteer.queued, 'A missed queued-row steer should stay queued while targeted dispatch is active.').toBe(true)
    await expect.poll(() => queueItem(row => row.id === missedRowOverlapID)?.state, { timeout: 10_000, message: 'The missed queued-row steer should remain queued until the targeted turn ends.' })
      .toBe('queued')
    await expect(page.getByTestId(`queued-message-text-${missedRowOverlapID}`), 'A missed queued-row steer from the CLI should show its row again in the app before the targeted turn ends.')
      .toBeVisible({ timeout: 5_000 })
    await expect(page.getByTestId(`steer-queued-message-${missedRowOverlapID}`), 'The returned row should offer Steer again.').toBeVisible()
    await attachScreenshot(page, STEERS, 'Missed row steer returns to the queue')
    ;({ app, page } = await relaunch(playhouse, app))
    await openTask(page, title)
    await expect(page.getByTestId(`queued-message-text-${missedRowOverlapID}`), 'The missed queued-row steer should remain visible after app relaunch.')
      .toHaveText(missedRowOverlapText, { timeout: 10_000 })
    expect(queueItem(row => row.id === missedRowOverlapID)?.state, 'App relaunch must not turn a durable queued steer into Needs action.').toBe('queued')
    writeFileSync(targetedRelease, 'Release targeted row delivery.\n')
    await expect.poll(() => queue().length, { timeout: 20_000, message: 'The pending drain should deliver the missed queued-row steer after targeted delivery.' }).toBe(0)
    await expect(page.getByTestId('codex-chat-error'), 'A missed queued-row steer during targeted delivery should not show an error.').toHaveCount(0)

    // A missed composer steer runs as a held turn of its own without blocking other steering.
    const regularFallbackText = 'Deliver a missed regular steer without blocking.'
    const raceID: string = playhouse.cli('conversation', 'queue', taskID, '--message', 'Start the turn that will finish during steering.').id
    writeFileSync(marker('hold-next-queued-turn'), 'hold race turn\n')
    await expect(page.getByTestId(`steer-queued-message-${raceID}`)).toBeVisible({ timeout: 10_000 })
    await page.getByTestId(`steer-queued-message-${raceID}`).click()
    await waitForFile(targetedReady, 10_000, 'The race turn should be held.')
    writeFileSync(marker('hold-next-queued-turn'), 'hold regular fallback\n')
    writeFileSync(marker('complete-before-steer-rejection'), 'complete before rejecting\n')
    await typeInComposer(page, regularFallbackText)
    // The race turn's marker is still there; without it, its return means the fallback turn is held.
    rmSync(targetedReady, { force: true })
    await page.keyboard.press(steerKey)
    await waitForFile(targetedReady, 15_000, 'The missed composer steer should run as a held turn of its own.')
    await expect(composer(page), 'A missed composer steer should leave the composer clear while its fallback is held.').toHaveText('')
    const regularAvailableID: string = playhouse.cli('conversation', 'queue', taskID, '--message', 'Steer while regular fallback runs.').id
    const regularButton = page.getByTestId(`steer-queued-message-${regularAvailableID}`)
    await expect(regularButton).toBeVisible({ timeout: 10_000 })
    await expect(regularButton).toBeEnabled()
    await regularButton.click()
    await expect(transcriptMessage(page, 'Steer while regular fallback runs.')).toBeAttached({ timeout: 10_000 })
    writeFileSync(targetedRelease, 'Release regular fallback.\n')
    await expect.poll(() => queue().length, { timeout: 20_000 }).toBe(0)
    await expect(transcriptMessage(page, regularFallbackText)).toBeAttached({ timeout: 10_000 })

    // With no active turn, a missed row steer is delivered at once as its own turn.
    const immediateSteerText = 'Deliver this missed row immediately as its own turn.'
    const immediateRowID: string = playhouse.cli('conversation', 'queue', taskID, '--message', immediateSteerText).id
    const immediateSteerButton = page.getByTestId(`steer-queued-message-${immediateRowID}`)
    await expect(immediateSteerButton, 'A queued follow-up should be visible while no turn is active.').toBeVisible({ timeout: 10_000 })
    await immediateSteerButton.click()
    await expect(transcriptMessage(page, immediateSteerText), 'A missed steer with no active turn should be delivered visibly in its own turn.').toBeAttached({ timeout: 10_000 })
    await expect.poll(() => queue().length, { timeout: 10_000, message: 'The synchronous own-turn drain should remove the queued row before completion is reported.' }).toBe(0)
    const immediateMessages: any[] = (playhouse.cli('conversation', 'history', taskID).messages ?? []).filter((message: any) => message.role === 'user')
    expect(immediateMessages.filter(message => message.text === immediateSteerText).length).toBe(1)

    // A failed targeted turn needs action, stays out of history and does not drain later messages.
    const failedTargetText = 'This targeted queued turn should need action.'
    const laterText = 'Keep this later message queued after a failure.'
    playhouse.cli('conversation', 'queue', taskID, '--message', failedTargetText)
    playhouse.cli('conversation', 'queue', taskID, '--message', laterText)
    const failedTargetID: string = queueItem(row => row.text === failedTargetText)!.id
    const laterID: string = queueItem(row => row.text === laterText)!.id
    writeFileSync(marker('fail-next-turn-start'), 'fail targeted turn start\n')
    await expect(page.getByTestId(`steer-queued-message-${failedTargetID}`)).toBeVisible({ timeout: 5_000 })
    await page.getByTestId(`steer-queued-message-${failedTargetID}`).click()
    await expect.poll(() => {
      const items = queue()
      return items.find(row => row.id === failedTargetID)?.state === 'needsAction' && items.find(row => row.id === laterID)?.state === 'queued'
    }, { timeout: 10_000, message: 'A failed targeted turn should need action while later follow-ups stay queued.' }).toBe(true)
    const needsActionIndicator = page.getByTestId(`queued-message-needs-action-${failedTargetID}`)
    await expect(needsActionIndicator, 'The failed targeted row should visibly require user action.').toBeVisible({ timeout: 5_000 })
    await expect(needsActionIndicator).toHaveAttribute('aria-label', 'Follow-up needs your action')
    await expect(page.getByTestId(`retry-queued-message-${failedTargetID}`), 'The failed targeted row should expose its retry action.').toBeVisible()
    await expect(userBubbles(page, failedTargetText), 'A follow-up whose turn never started should not stay in the transcript.').toHaveCount(0, { timeout: 5_000 })
    await expect(page.getByTestId(`queued-message-text-${laterID}`), 'The later queued row should remain visible after the targeted failure.').toBeVisible()
    await attachScreenshot(page, STEERS, 'Failed targeted follow-up needs action')

    const userMessages: any[] = (playhouse.cliWith({ PLAYHOUSE_E2E_CODEX_EXECUTABLE: fixture }, 'conversation', 'history', taskID).messages ?? [])
      .filter((message: any) => message.role === 'user')
    const userTexts = userMessages.map(message => message.text)
    expect(userTexts.filter(text => text === queuedText).length).toBe(1)
    expect(userTexts.includes(failedTargetText), 'A queued follow-up whose turn never started must not be recorded as sent.').toBe(false)
    expect(userTexts.filter(text => text === missedUISteerText).length, 'The missed composer steer should be in the conversation once, from its own turn.').toBe(1)

    const history = fixtureHistory(fixture)
    const deliveredTurns: any[] = history.messages ?? []
    const deliveredCount = (text: string) => deliveredTurns.filter(turn => turn.userMessage === text).length
    expect(deliveredCount(missedRowSteerText), 'A missed row steer should dispatch exactly once as its own turn.').toBe(1)
    expect(deliveredCount(targetedText), 'A targeted row dispatch should be delivered exactly once.').toBe(1)
    expect(deliveredCount(overlapText), 'A missed steer queued during targeted dispatch should be delivered exactly once afterward.').toBe(1)
    expect(deliveredCount(targetedRowText), 'A second targeted row dispatch should be delivered exactly once.').toBe(1)
    expect(deliveredCount(missedRowOverlapText), 'A missed queued-row steer during targeted dispatch should be delivered exactly once afterward.').toBe(1)
    expect(deliveredCount(immediateSteerText), 'A missed no-active-turn steer should be delivered exactly once before its request returns.').toBe(1)
    const imageFallbackTurn = deliveredTurns.find(turn => turn.userMessage === missedUISteerText)
    const deliveredImages: string[] = imageFallbackTurn?.images ?? []
    expect(deliveredImages.length, 'The missed composer steer should retain its image through normal queued delivery.').toBe(1)
    expect(deliveredImages[0].startsWith('data:image/png;base64,')).toBe(true)
    const steerRequests: any[] = [...history.steerRequests]
    const comments = steerRequests.splice(1, 2)
    for (const [index, phrase] of ['Comment alone.', 'Comment with draft.'].entries()) {
      expect(comments[index].expectedTurnId).toBe(deliveredTurns[0].turnID)
      expect(comments[index].input[0].text.split(phrase)).toHaveLength(2)
      expect(comments[index].input[0].text.split('Also simplify this.')).toHaveLength(index + 1)
    }
    const rejectedSteerRequests: any[] = history.rejectedSteerRequests ?? []
    // The daemon owns the targeted turns too, so both CLI steers sent during them (the overlap
    // steer and the missed row steer) reach Codex and are rejected before they queue.
    expect(rejectedSteerRequests.length, `Rejected steers: ${JSON.stringify(rejectedSteerRequests.map(request => request.input?.[0]?.text ?? '?'))}`).toBe(7)
    expect(steerRequests.length).toBe(5)
    expect(steerRequests[3]?.input?.[0]?.text).toBe('Another follow-up remains steerable.')
    expect(steerRequests[3]?.expectedTurnId).toBe(deliveredTurns.find(turn => turn.userMessage === targetedText)?.turnID)
    const activeTurnID = deliveredTurns[0]?.turnID
    expect(steerRequests[0]?.expectedTurnId).toBe(activeTurnID)
    const remoteSteerInput: any[] = steerRequests[0]?.input ?? []
    expect(remoteSteerInput[0]).toEqual({ type: 'text', text: steeringText })
    expect(remoteSteerInput[1]?.type).toBe('image')
    expect(String(remoteSteerInput[1]?.url ?? '').startsWith('data:image/png;base64,')).toBe(true)
    expect(steerRequests[1]?.expectedTurnId, 'Send-button steering must include the current turn ID.').toBe(activeTurnID)
    const uiSteerInput: any[] = steerRequests[1]?.input ?? []
    expect(uiSteerInput[0]).toEqual({ type: 'text', text: uiSteeringText })
    expect(uiSteerInput[1]?.type).toBe('image')
    expect(String(uiSteerInput[1]?.url ?? '').startsWith('data:image/png;base64,')).toBe(true)
    expect(steerRequests[2]?.expectedTurnId, 'Queued-row Steer must target the current turn.').toBe(activeTurnID)
    expect(steerRequests[2]?.input, 'Steering a queued row should deliver its image to the active turn, not only its text.')
      .toEqual([{ type: 'text', text: rowSteeringText }, { type: 'image', url: acceptedQueueImages[0] }])
  } finally {
    for (const path of [release, targetedRelease]) writeFileSync(path, 'Release.\n')
  }
})

// MARK: Editing a queued follow-up

const EDITS = 'test_queued_follow_up_edits_and_enters_conversation_at_dispatch'

// case-contract: test_queued_follow_up_edits_and_enters_conversation_at_dispatch | A queued follow-up's row shows its Steer, Edit, Copy and Remove actions directly, with no more-actions menu, and Copy puts its text on the clipboard. Edit opens the row's text in place: Escape keeps the original, Return on blank text without an image keeps the editor open with Save disabled and saves nothing, and Return saves the change. CLI/XPC queue-edit replaces the trimmed text across fresh reads while keeping the follow-up's ID, place in the queue, state and attached image; blank text without an image, a missing --message, an unknown ID and a follow-up already being delivered are rejected and leave the queue unchanged. When the turn it waited for ends, the edited follow-up is delivered as its own turn: the provider receives the edited text and never the original or a removed follow-up, and its message enters the conversation as soon as it is recorded, while the provider still holds its turn and before any reply to it: the send's stream announces it with a queued_message_started event carrying its ID, edited text and image, after the earlier turn's answer, and the window shows its bubble in place of its row.
test('test_queued_follow_up_edits_and_enters_conversation_at_dispatch', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = playhouse.codexFixture('steer-queue-serial-success-wait')
  const marker = (suffix: string) => `${fixture}.${suffix}`
  const writeMarker = (suffix: string) => writeFileSync(marker(suffix), `${suffix}\n`)
  for (const suffix of steerQueueMarkers) rmSync(marker(suffix), { force: true })
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = fixture
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Queued follow-up edits'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  await openTask(page, title)
  const originalText = 'Check the queue before editing.'
  const editedText = 'Check the edited queue instead.'
  const laterText = 'Remove this later follow-up.'
  const queue = () => queueList(playhouse, taskID)
  const rowText = (id: string) => page.getByTestId(`queued-message-text-${id}`)
  const editField = (id: string): Locator => page.getByTestId(`queued-message-edit-field-${id}`).locator('input, textarea')
  try {
    await expect(page.getByTestId('model-prompt'), 'Conversation history should finish loading before the composer is used.').toContainText('Send a message to Codex ·', { timeout: 15_000 })
    await expect(composer(page), 'The composer should be available before typing.').toBeVisible({ timeout: 15_000 })
    await typeInComposer(page, 'Hold this turn while the queue is edited.')
    await page.getByTestId('send-message-button').click()
    await waitForFile(marker('resolve-ready'), 15_000, 'The fixture should hold the first turn.')
    await typeInComposer(page, originalText)
    await page.getByTestId('composer-queue-message-button').click()
    await expect.poll(() => queue().some(row => row.text === originalText), { timeout: 10_000, message: 'Queue should save the follow-up.' }).toBe(true)
    const queuedID: string = queue().find(row => row.text === originalText)!.id
    const laterID: string = playhouse.cli('conversation', 'queue', taskID, '--message', laterText).id

    // The row shows its actions directly.
    await expect(rowText(laterID), 'Both follow-ups should show their rows.').toBeVisible({ timeout: 10_000 })
    for (const action of ['steer', 'edit', 'copy', 'remove']) {
      await expect(page.getByTestId(`${action}-queued-message-${queuedID}`), `The row should show its ${action} action directly.`).toBeVisible()
    }
    await expect(page.getByTestId(`queued-message-more-${queuedID}`), 'Row actions replace the more-actions menu.').toHaveCount(0)
    if (process.platform === 'darwin') for (const action of ['steer', 'edit', 'copy', 'remove']) {
      const icon = page.getByTestId(`${action}-queued-message-${queuedID}`).locator('[data-icon]').first()
      await expect(icon).toHaveCSS('background-color', 'rgb(0, 122, 204)')
    }
    await attachScreenshot(page, EDITS, 'Queued follow-up rows with direct actions')
    await attachElementScreenshot(page.getByTestId('queued-follow-ups'), EDITS, 'Queued follow-up row actions')

    await app.evaluate(({ clipboard }) => clipboard.clear())
    await page.getByTestId(`copy-queued-message-${queuedID}`).click()
    await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText()), { timeout: 5_000, message: "Copy should put the follow-up's text on the clipboard." })
      .toBe(originalText)

    // Escape leaves the row's text as it was.
    await page.getByTestId(`edit-queued-message-${laterID}`).click()
    const laterField = editField(laterID)
    await expect(laterField, "Edit should open the row's text in place.").toBeVisible({ timeout: 5_000 })
    await laterField.click()
    await page.keyboard.press('End')
    await page.keyboard.type(' discarded')
    await page.keyboard.press('Escape')
    await expect(page.getByTestId(`queued-message-edit-field-${laterID}`), "Escape should close the row's editor.").toHaveCount(0, { timeout: 5_000 })
    await expect(rowText(laterID), 'Escape should keep the original text.').toHaveText(laterText, { timeout: 5_000 })

    // Return on blank text keeps the editor open and saves nothing; Return saves the edit in place.
    await page.getByTestId(`edit-queued-message-${queuedID}`).click()
    const field = editField(queuedID)
    await expect(field, "Edit should open the row's text in place.").toBeVisible({ timeout: 5_000 })
    await expect(field, "The editor should start from the follow-up's text.").toHaveValue(originalText)
    await expect(page.getByTestId(`save-queued-message-edit-${queuedID}`)).toBeVisible()
    await expect(page.getByTestId(`cancel-queued-message-edit-${queuedID}`)).toBeVisible()
    await field.click()
    await page.keyboard.press(`${cmd}+KeyA`)
    await page.keyboard.press('Backspace')
    await page.keyboard.press('Enter')
    await expect(field, 'Return on blank text should keep the editor open.').toBeVisible()
    await expect(page.getByTestId(`save-queued-message-edit-${queuedID}`), 'Save should be disabled for blank text without an image.').toBeDisabled()
    expect(queue().find(row => row.id === queuedID)?.text, 'A blank edit saves nothing.').toBe(originalText)
    await page.keyboard.type(editedText)
    await attachScreenshot(page, EDITS, 'Editing a queued follow-up')
    await attachElementScreenshot(page.getByTestId('queued-follow-ups'), EDITS, 'Queued follow-up being edited')
    await page.keyboard.press('Enter')
    await expect(rowText(queuedID), 'Return should save the edited text in the row.').toHaveText(editedText, { timeout: 5_000 })
    expect(queue().map(row => [row.id, row.text]), "The edit persists in the follow-up's place in the queue.").toEqual([[queuedID, editedText], [laterID, laterText]])

    await page.getByTestId(`remove-queued-message-${laterID}`).click()
    await expect(rowText(laterID), 'Remove should drop the row.').toHaveCount(0, { timeout: 5_000 })

    // The edited follow-up enters the conversation while the provider still holds its turn.
    writeMarker('hold-next-queued-turn')
    writeMarker('resolve-continue')
    await waitForFile(marker('queued-turn-ready'), 20_000, 'The edited follow-up should start its own turn.')
    await expect(userBubbles(page, editedText), 'The delivered follow-up should enter the conversation before its turn replies.').toHaveCount(1, { timeout: 5_000 })
    await expect(rowText(queuedID), 'Its bubble takes the place of its row.').toHaveCount(0)
    await attachScreenshot(page, EDITS, 'Delivered follow-up in the conversation while its turn is held')
    writeMarker('queued-turn-release')
    await expect.poll(() => queue().length, { timeout: 20_000, message: 'The delivered follow-up should leave the queue.' }).toBe(0)
    await expect(page.getByTestId('pause-response-button'), "The follow-up's turn should finish.").toHaveCount(0, { timeout: 20_000 })
    await expect(userBubbles(page, editedText), 'The delivered follow-up appears once.').toHaveCount(1)
    await expect(userBubbles(page, originalText), 'The original text never enters the conversation.').toHaveCount(0)
    await expect(userBubbles(page, laterText), 'A removed follow-up never enters the conversation.').toHaveCount(0)
  } finally {
    for (const suffix of ['resolve-continue', 'queued-turn-release']) writeMarker(suffix)
  }
})

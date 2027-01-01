import { existsSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { isVisibleIn, openTask, renderedCount, returnToBoard, revealWholeTranscript, scrollValue, scrollView } from './support/transcript'
import {
  counts, noTurnIsRunning, rawCLI, renderedFrame, scrollTranscript, seedLongHistory, transcriptContains, transcriptMessage, until,
  waitForStableFrame
} from './support/transcript-live'

/**
 * Opening a conversation: the reconciled opening read and its loading state, and the paged
 * window of a long conversation, newest messages first (Cases34, Cases17).
 *
 * The window sends from the composer and switches providers from its menu where the native
 * cases do, and checks the composer's own controls (its attachment button and pending images, the
 * failed send's banner, the provider menu's value) as they do; where they send with the CLI, so
 * does this file.
 * Assertions on behavior the Electron transcript is known to lay out differently are left out with
 * a comment naming the native mechanism they test.
 */

/** sendFromComposer: types the message, then presses an enabled Send that starts a new turn. */
async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  await composer.click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

const OPEN = 'test_conversation_open_reads_reconciled_history_and_shows_loading'
const delay = 'PLAYHOUSE_E2E_HISTORY_READ_DELAY_SECONDS'

/** A 1 × 1 PNG, as the native case writes it. */
const onePixelPNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=', 'base64')

/**
 * Launches Electron with every history read its window makes held for eight seconds (the delay
 * travels with the window's requests); the test's own CLI reads are not held.
 */
async function launchHeld(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  playhouse.env[delay] = '8'
  try {
    const app = await playhouse.launch()
    const page = await app.firstWindow()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
    return { app, page }
  } finally {
    delete playhouse.env[delay]
  }
}

// case-contract: test_conversation_open_reads_reconciled_history_and_shows_loading | Opening a task reads its newest history page and the task as that read reconciled it in one request: conversation history --include-task returns the task record beside the messages, which a plain read leaves out, so a submitted prompt whose turn never started comes back from that read as Waiting Response with the prompt in its saved draft, while a task that doesn't exist fails as not found with no record. On macOS a task card opens directly into the conversation with its title, usable Back button and visible composer while loading, accepting text after history arrives, without a shell or shell diagnostics. Linux first shows a light shell with title, Back and loading state, then mounts the full conversation once (conversation.opening.shell_shown followed by conversation.opening.mounted). New tasks mount directly on both platforms. While the opening read hasn't answered (held by PLAYHOUSE_E2E_HISTORY_READ_DELAY_SECONDS), the transcript shows Loading conversation… and never the empty conversation prompt; once it answers the stored messages replace the loading state, and a task with no messages shows its empty conversation prompt only then. A brand-new task shows its empty state at once, never the loading state, and the standalone chat opens through the same read: its opening read returns the chat beside its messages, and the chat shows the loading state until they arrive. Opening is shared presentation over one daemon read, so one representative provider (Codex) covers it. Diagnostics record the draft recovery reason and the old and new task statuses.
test('test_conversation_open_reads_reconciled_history_and_shows_loading', async ({ playhouse }) => {
  test.setTimeout(300_000)
  // The success fixture answers a turn without asking questions, so a CLI send returns.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('success')
  let { app, page } = await launchHeld(playhouse)
  const loading = () => page.getByTestId('conversation-history-loading')
  const empty = () => page.getByTestId('empty-conversation')
  const composer = () => page.getByTestId('message-composer')
  // A brand-new task has nothing to load: it shows its empty state at once.
  await page.getByTestId('new-task-button').click()
  await expect(empty(), 'A new task shows its empty state without waiting for the held read.').toBeVisible({ timeout: 4_000 })
  await expect(loading(), 'A new task never shows the loading state.').toHaveCount(0)
  await expect(page.getByTestId('conversation-opening'), 'A new task opens its conversation without the opening shell.').toHaveCount(0)
  await attachScreenshot(page, OPEN, 'A new task shows its empty state at once, never the loading state')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  expect(playhouse.diagnostics().filter(event => event.event === 'conversation.opening.shell_shown'),
    'A new task mounts its conversation directly, never through the opening shell.').toEqual([])

  const title = 'Opened history'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  playhouse.cli('conversation', 'send', taskID, '--message', 'Say hello.')
  const plain = playhouse.cli('conversation', 'history', taskID)
  expect(plain.task, 'A plain read returns only the conversation.').toBeUndefined()
  const reply: string = [...plain.messages].reverse().find((message: any) => message.role === 'assistant')?.text
  expect(reply).toBeTruthy()
  const opened = playhouse.cli('conversation', 'history', taskID, '--limit', '80', '--defer-images', '--include-task')
  expect(opened.task?.id, 'The read returns the task beside its messages.').toBe(taskID)
  expect(opened.task?.status).toBe(playhouse.cli('task', 'get', taskID).status)

  async function open(name: string) {
    const target = card(page, name)
    await expect(target, `Task card is missing: ${name}`).toBeVisible({ timeout: 10_000 })
    await target.click()
    await expect(page.getByTestId('task-view-title'), 'Clicking the task card title should open the task.').toBeVisible({ timeout: 10_000 })
  }
  /** showsLoading */
  async function showsLoading(context: string) {
    await expect(loading(), `${context}: the transcript shows that it is loading until the history read answers.`).toBeVisible({ timeout: 4_000 })
    await expect(empty(), `${context}: a conversation that is still loading never claims to be empty.`).toHaveCount(0)
    const [spinner, field] = await Promise.all([loading().boundingBox(), composer().boundingBox()])
    expect(Math.abs((spinner!.x + spinner!.width / 2) - (field!.x + field!.width / 2)),
      `${context}: the loading state is centered over the composer, not pushed to the transcript's leading edge.`).toBeLessThan(4)
    await attachScreenshot(page, OPEN, `${context}: a held history read shows Loading conversation, not the empty state`)
    await attachElementScreenshot(loading(), OPEN, `${context}: the loading state`)
    await expect(loading(), `${context}: the screenshots were taken while the read was still held.`).toBeVisible()
  }

  // Native only: the macOS app prepares and reuses one conversation panel across launches
  // (conversation.panel.prepared / conversation.panel.reused); the Electron window has none.
  await app.close()
  ;({ app, page } = await launchHeld(playhouse))
  await expect(composer()).toHaveCount(0)
  await open(title)
  await expect.poll(async () => await page.getByTestId('task-sidebar').count() + await page.getByTestId('task-sidebar-collapsed').count()).toBeGreaterThan(0)
  await expect(page.getByTestId('composer-attach-button')).toBeAttached()
  await showsLoading('Task')
  expect(await scrollValue(page)).toBe('Loading conversation history')
  await expect(page.getByTestId('back-to-board-button')).toBeVisible()
  await expect(page.getByTestId('back-to-board-button')).toBeEnabled()
  await expect(composer()).toBeVisible()
  await expect(loading()).toBeVisible()
  await expect(page.getByTestId('conversation-opening')).toHaveCount(0)
  expect(playhouse.diagnostics().filter(event => String(event.event ?? '').startsWith('conversation.opening.') &&
    String(event.taskID ?? '').toUpperCase() === taskID.toUpperCase()), 'An existing task mounts directly without a shell.').toEqual([])
  const replyRow = () => transcriptMessage(page, reply)
  await expect(replyRow(), 'The stored messages replace the loading state.').toBeAttached({ timeout: 20_000 })
  await expect(loading(), 'The loading state is gone once the messages are in.').toHaveCount(0)
  await expect(empty()).toHaveCount(0)
  await expect(composer()).toBeVisible()
  await expect(composer()).toBeEditable()
  await expect(page.getByTestId('composer-attach-button')).toBeAttached({ timeout: 5_000 })
  await expect.poll(async () => await page.getByTestId('task-sidebar').count() + await page.getByTestId('task-sidebar-collapsed').count(), { timeout: 5_000 }).toBeGreaterThan(0)
  await attachScreenshot(page, OPEN, 'The stored messages replace the loading state')
  await composer().fill('Return to task')
  await expect(composer()).toHaveText('Return to task', { timeout: 4_000 })
  await page.getByTestId('back-to-board-button').click()
  await expect(composer()).toHaveCount(0, { timeout: 5_000 })
  await open(title)
  expect(await until(async () => (await replyRow().count()) > 0, 4_000), 'Warm task history stays available during the delayed read.').toBe(true)
  await expect(composer()).toHaveText('Return to task', { timeout: 4_000 })
  // Real keys go through the editor's own selection; fill() sets the page's, which an editor that is
  // still opening can put back before the text arrives.
  await composer().click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.type('Resumed task')
  await expect(composer()).toHaveText('Resumed task', { timeout: 4_000 })
  await expect(page.getByTestId('composer-attach-button')).toBeAttached({ timeout: 5_000 })
  await expect.poll(async () => await page.getByTestId('task-sidebar').count() + await page.getByTestId('task-sidebar-collapsed').count(), { timeout: 5_000 }).toBeGreaterThan(0)
  await attachScreenshot(page, OPEN, 'Reopened task accepts input alongside the latest reply')
  await page.getByTestId('back-to-board-button').click()
  await expect(composer()).toHaveCount(0, { timeout: 5_000 })
  const externalImage = join(playhouse.dataDirectory, 'reopen.png')
  writeFileSync(externalImage, onePixelPNG)
  playhouse.cli('task', 'draft', taskID, '--text', 'External task', '--image', externalImage)
  await open(title)
  await expect(composer()).toHaveText('External task', { timeout: 5_000 })
  const attachment = page.locator('[data-testid^="pending-chat-image-"]').first()
  await expect(attachment).toBeVisible({ timeout: 5_000 })
  await attachment.click()
  const viewer = page.getByTestId('chat-image-full-size')
  await expect(viewer).toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, OPEN, 'Externally restored attachment opens from the composer')
  await page.getByTestId('close-chat-image-viewer').click()
  await expect(viewer).toHaveCount(0, { timeout: 5_000 })
  await page.getByTestId('back-to-board-button').click()
  await expect(composer()).toHaveCount(0, { timeout: 5_000 })
  const externalTask = playhouse.cli('conversation', 'history', taskID, '--include-task')
  expect(externalTask.task?.savedPrompt).toBe('External task')
  expect(externalTask.task?.draftImageDataURLs?.length).toBe(1)
  await open(title)

  // A task with no messages loads too, and shows its empty state only once it has.
  const neverStarted = 'Opened never-started prompt'
  const neverStartedID = playhouse.createTaskFixture(neverStarted, { roots: [playhouse.repository('primary')] })
  const submitted = 'Submitted before Playhouse restarted.'
  playhouse.cli('task', 'draft', neverStartedID, '--text', '')
  playhouse.cliWith({ PLAYHOUSE_E2E_SUBMIT_WITHOUT_TURN: '1' }, 'task', 'prompt', neverStartedID, '--text', submitted, '--status', 'In Progress', '--submitted', 'true')
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await open(neverStarted)
  await showsLoading('Empty task')
  await expect(empty(), 'Once the read answers with no messages, the empty state shows.').toBeVisible({ timeout: 20_000 })
  await expect(loading()).toHaveCount(0)
  expect(await until(async () => (await composer().textContent() ?? '') === submitted, 10_000),
    'The reconciled record returns the never-started prompt to the composer.').toBe(true)
  expect(playhouse.cli('task', 'get', neverStartedID).status).toBe('Waiting Response')
  const reopened = playhouse.cli('conversation', 'history', neverStartedID, '--include-task')
  expect(reopened.messages?.length).toBe(0)
  expect(reopened.task?.status).toBe('Waiting Response')
  expect(reopened.task?.savedPrompt).toBe(submitted)
  expect(playhouse.diagnostics().some(event => event.event === 'task.lifecycle_reconcile.succeeded' &&
    String(event.taskID).toUpperCase() === neverStartedID.toUpperCase() && event.reason === 'restore_submitted_draft' &&
    event.previousStatus === 'In Progress' && event.status === 'Waiting Response' && typeof event.bridgeRequestID === 'string'),
  'The reconciled history read records the draft recovery.').toBe(true)
  // Opening a task that doesn't exist fails without a task record.
  const missing = rawCLI(playhouse, 'conversation', 'history', 'A8AC713C-BDD7-4B54-9B4A-6D6CCD7F957C', '--include-task')
  expect(missing.status).toBe(3)
  expect(missing.response.error?.code).toBe('not_found')
  expect(missing.response.result, 'A failed opening read returns no task.').toBeUndefined()
  await attachScreenshot(page, OPEN, 'An empty conversation shows its empty state once loaded')
  // Back saves a changed draft; leave the never-started prompt as the read restored it.
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })

  // The standalone chat opens through the same read.
  const chatID: string = playhouse.cli('chat', 'open').id
  playhouse.cli('conversation', 'send', chatID, '--message', 'Say hello in the chat.')
  const chat = playhouse.cli('conversation', 'history', chatID, '--include-task')
  expect(chat.task?.id, "A chat's opening read returns the chat beside its messages.").toBe(chatID)
  await page.getByTestId('chat-sidebar-button').click()
  await expect(page.getByTestId('chat-sidebar')).toBeVisible({ timeout: 10_000 })
  await showsLoading('Standalone chat')
  await expect(transcriptMessage(page, 'Say hello in the chat.'), "The chat's stored messages replace the loading state.").toBeAttached({ timeout: 20_000 })
  await expect(loading()).toHaveCount(0)
  await expect(empty(), 'A chat with messages never shows its empty state.').toHaveCount(0)
  const chatReply: string = chat.messages[chat.messages.length - 1].text
  await expect(transcriptMessage(page, chatReply)).toBeAttached({ timeout: 10_000 })
  await expect(composer()).toBeVisible()
  await expect(composer()).toBeEditable()
  await expect(page.getByTestId('composer-attach-button')).toBeAttached({ timeout: 5_000 })
  await attachScreenshot(page, OPEN, "The standalone chat's messages replace the loading state")
  const chatEntry = page.getByTestId('chat-sidebar-button')
  await composer().fill('Return to chat')
  await chatEntry.click()
  await expect(composer()).toHaveCount(0, { timeout: 5_000 })
  await chatEntry.click()
  expect(await until(async () => (await transcriptMessage(page, chatReply).count()) > 0, 4_000),
    'Warm chat history stays available during the delayed read.').toBe(true)
  await expect(composer()).toHaveText('Return to chat', { timeout: 4_000 })
  await composer().fill('Resumed chat')
  await expect(composer()).toHaveText('Resumed chat', { timeout: 4_000 })
  await expect(page.getByTestId('composer-attach-button')).toBeAttached({ timeout: 5_000 })
  await attachScreenshot(page, OPEN, 'Reopened chat accepts input alongside the latest reply')
  // Let autosave settle, then undo a key before closing the sidebar.
  await expect.poll(() => playhouse.cli('conversation', 'history', chatID, '--include-task').task?.savedPrompt, {
    timeout: 12_000, message: "The chat's draft is autosaved."
  }).toBe('Resumed chat')
  await composer().press('End')
  await page.keyboard.type('x')
  await page.keyboard.press('Backspace')
  await expect(composer()).toHaveText('Resumed chat')
  await chatEntry.click()
  await expect(composer()).toHaveCount(0, { timeout: 5_000 })
  playhouse.cli('task', 'draft', chatID, '--text', 'External chat', '--image', externalImage)
  await chatEntry.click()
  await expect(composer(), 'A draft written by the CLI shows in the reopened chat.').toHaveText('External chat', { timeout: 5_000 })
  await chatEntry.click()
  await expect(composer()).toHaveCount(0, { timeout: 5_000 })
  const externalChat = playhouse.cli('conversation', 'history', chatID, '--include-task')
  expect(externalChat.task?.savedPrompt).toBe('External chat')
  expect(externalChat.task?.draftImageDataURLs?.length).toBe(1)
})

const LONG = 'test_conversation_loads_newest_messages_before_older_history'

// case-contract: test_conversation_loads_newest_messages_before_older_history | Reopening a 120-message conversation, whose turns Playhouse holds in its own store, immediately presents the latest user question, pinned to the top of the viewport with its answer below, which is taller than the viewport and runs on past its bottom. After the opening view is displayed, older messages render in small background batches up to a buffer of ten viewport heights above the pinned question. A short upward scroll uses the existing buffer, and scrolling farther replenishes it while preserving the reader's position and chronological order. A conversation that was empty when it opened establishes no window: when its sent turn streams 100 replies, each stored as its own message in order, it keeps the newest 40 of those 101 messages rendered once the turn settles. Reopened once that turn settles, its 100 replies, all the turn's own with none of them progress that collapses, make a newest turn far longer than what a conversation renders when it opens: it opens at its end on the newest reply, fills the viewport and buffers older replies in small batches, and scrolling up reveals the earlier replies and reaches that question. An in-place provider switch keeps the revealed history and the reader on the newest message, with the switch's divider below it; reopening the conversation after it opens on that same latest turn, pinned the same way, and keeps upward paging working: scrolling on to the top reveals every message, reading the stored page as needed, and reaches the first messages. CLI/XPC history remains complete and ordered across fresh reads and across an in-place provider switch, and a paged read returns only the newest 80 messages with the count of the 40 before them, while paging backward returns those earlier messages in order. In the visible UI, a reader at the end stays there when the transcript gets shorter, even as a scroll lands in the same frame. While a single turn is held open past the newest history page, reopening during that turn fills the viewport from the newest replies and shows two later user messages in order without repeating the original prompt. The CLI page omits that stored prompt and returns no unrecorded stand-in while the task still marks the submission pending; the previous page preserves its original message ID and timestamp. An explicit submission check after the previous turn proves delivery even when the prompt is outside the page. An anchor at the prompt itself fails that check. The sending view also settles a turn longer than one page without appending its prompt as a new message. If the provider reports failure after writing a long turn, the latest replies remain visible and the delivered prompt stays out of the composer and saved draft.
test('test_conversation_loads_newest_messages_before_older_history', async ({ playhouse }) => {
  // Three live 100-reply turns, a relaunch and a 120-message history paged to its start.
  test.setTimeout(900_000)
  const codex = playhouse.codexFixture('long-history-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = codex
  // The case switches provider to reload history in place; the Claude fixture keeps that
  // switch from reaching an installed Claude CLI.
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui')
  expect(existsSync(codex), 'The runner must prepare the long-history fixture before launch.').toBe(true)
  expect(existsSync(playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE!), 'The runner must prepare the Claude fixture before launch.').toBe(true)
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Long conversation history'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  await openTask(page, title)
  await sendFromComposer(page, 'Create a long history.')

  // Locators of the current window; the relaunch below replaces them.
  let latest = page.getByTestId('assistant-message-item_long_history_assistant_60')
  let latestQuestion = page.getByTestId('user-message-item_long_history_user_60')
  let oldest = page.getByTestId('user-message-item_long_history_user_1')
  const viewport = async () => (await scrollView(page).boundingBox())!
  // A conversation that was empty when it opened establishes no window, so the sent turn's one
  // hundred replies keep the newest batch rendered rather than collapsing to the turn being answered.
  // Native counts the replies its rendering buffer holds ("Showing latest 40 of 101"); the Electron
  // transcript virtualizes every loaded message, so only the settled total is compared.
  expect(await until(async () => (await scrollValue(page)).endsWith(' of 101 messages') && await noTurnIsRunning(playhouse, page), 60_000),
    `The sending window applies the completed page; value=${await scrollValue(page)}.`).toBe(true)
  await expect(transcriptMessage(page, 'Live long history reply 100.'), 'The newest live reply is rendered.').toBeAttached({ timeout: 10_000 })
  await expect(transcriptMessage(page, 'Live long history reply 1.'), "Only the turn's newest replies stay rendered.").toHaveCount(0)
  await attachScreenshot(page, LONG, 'long-history-0-live-newest-batch')
  expect(await until(async () => await page.getByTestId('codex-working-duration').count() === 0 && await noTurnIsRunning(playhouse, page), 20_000),
    'The sent turn should settle before earlier history is seeded.').toBe(true)
  // The settled turn's one hundred replies are its own, so the newest turn is far longer than
  // what a conversation renders when it opens. Reopened, it opens at its end on its newest
  // messages, and older replies render to fill the viewport and the buffer above it.
  expect((await scrollValue(page)).endsWith(' of 101 messages')).toBe(true)
  expect(await transcriptContains(page, 'Create a long history.'), 'The completed page must not append the off-page prompt.').toBe(false)
  const liveQuestionID: string = playhouse.cli('conversation', 'history', taskID).messages[0].id
  await returnToBoard(page)
  await openTask(page, title)
  const newestLiveReply = transcriptMessage(page, 'Live long history reply 100.')
  expect(await until(async () => (await scrollValue(page)).endsWith(' of 101 messages') && await isVisibleIn(page, newestLiveReply), 20_000),
    `Reopening a long newest turn should show its newest reply; value=${await scrollValue(page)}.`).toBe(true)
  // The window fills the viewport and buffers older replies a few at a time, then rests.
  let settledCount = await renderedCount(page)
  let settledSince = Date.now()
  expect(await until(async () => {
    const count = await renderedCount(page)
    if (count !== settledCount) { settledCount = count; settledSince = Date.now() }
    return Date.now() - settledSince >= 1_500
  }, 15_000), 'The opening window should stop growing once the buffer is ready.').toBe(true)
  // Six messages open the window; one-line replies that short leave the viewport to fill.
  expect(settledCount, `The messages above the newest few should render to fill the viewport and its buffer; rendered=${settledCount}.`).toBeGreaterThan(6)
  // `settledCount` counts loaded messages, which this transcript virtualizes; these rows are really drawn.
  const drawn = await scrollView(page).locator('[data-testid^="assistant-message-"]').evaluateAll(rows => {
    const frames = rows.map(row => row.getBoundingClientRect()).filter(frame => frame.height > 0)
    return { count: frames.length, top: Math.min(...frames.map(frame => frame.top)) }
  })
  expect(drawn.count, 'More than the newest few replies are drawn.').toBeGreaterThan(6)
  expect(drawn.top, 'The drawn replies fill the viewport to its top.').toBeLessThanOrEqual((await viewport()).y + 1)
  {
    const reply = (await renderedFrame(newestLiveReply))!
    const area = await viewport()
    expect(reply.y + reply.height, 'The long turn opens at its end.').toBeGreaterThanOrEqual(area.y + area.height - 140)
    expect(reply.y + reply.height, 'The newest reply is fully in view, not cut off below it.').toBeLessThanOrEqual(area.y + area.height + 4)
  }
  await attachScreenshot(page, LONG, 'long-history-1-long-turn-opens-at-end')
  // Reopen again and scroll as soon as the tail appears, without waiting for the buffer.
  await returnToBoard(page)
  await openTask(page, title)
  await expect(newestLiveReply).toBeAttached({ timeout: 15_000 })
  await scrollTranscript(page, -300, async () => false, 1)
  const earlier = transcriptMessage(page, 'Live long history reply 93.')
  const following = transcriptMessage(page, 'Live long history reply 94.')
  expect(await until(async () => {
    const [a, b, newest, area] = [await renderedFrame(earlier), await renderedFrame(following), await renderedFrame(newestLiveReply), await viewport()]
    return !!a && !!b && a.y < b.y && (!newest || newest.y + newest.height > area.y + area.height)
  }, 10_000), 'Immediate scrolling reveals the replies before the opening six and keeps the reader above the end.').toBe(true)
  await scrollTranscript(page, -1500, async () => false, 1)
  await scrollTranscript(page, -40_000, async () => false, 1)
  const liveQuestion = page.getByTestId(`user-message-${liveQuestionID}`)
  await scrollTranscript(page, -1500, async () => (await liveQuestion.count()) > 0, 40, 500)
  await expect(liveQuestion, "Scrolling up reaches the long turn's question.").toBeAttached({ timeout: 5_000 })
  await attachScreenshot(page, LONG, 'long-history-2-long-turn-question-revealed')

  const heldPrompt = 'Keep this long turn running.'
  const release = `${codex}.resolve-continue`
  await returnToBoard(page)
  const heldSend = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', heldPrompt)
  try {
    await expect.poll(() => {
      if (!existsSync(`${codex}.resolve-ready`)) return false
      const messages = playhouse.cli('conversation', 'history', taskID, '--limit', '1').messages ?? []
      return ['Live long history reply 99.', 'Live long history reply 100.'].includes(messages[messages.length - 1]?.text)
    }, { timeout: 20_000, message: 'The held turn must store its replies before the later user messages are sent.' }).toBe(true)
    for (const text of ['Status check one.', 'Status check two.']) {
      expect(playhouse.cli('conversation', 'steer', taskID, '--message', text).accepted).toBe(true)
    }
    await openTask(page, title)
    const firstCheck = transcriptMessage(page, 'Status check one.')
    const secondCheck = transcriptMessage(page, 'Status check two.')
    expect(await until(async () => {
      const [a, b] = [await renderedFrame(firstCheck), await renderedFrame(secondCheck)]
      return !!a && !!b && a.y < b.y
    }, 10_000), 'Both stored status checks are in order after reopening.').toBe(true)
    expect(await transcriptContains(page, heldPrompt), 'The stored prompt is above the newest page.').toBe(false)
    await attachScreenshot(page, LONG, 'long-history-running-latest-messages')
    writeFileSync(release, '')
    const held = await heldSend.finish(120_000)
    expect(held.status, held.stdout.slice(-512)).toBe(0)
    expect(await until(() => noTurnIsRunning(playhouse, page), 60_000)).toBe(true)
  } finally {
    writeFileSync(release, '')
  }

  // A provider that fails after writing a long turn: the window's send ends with the failed turn.
  // (The native case also counts the app's app.command.failed record for that send; the Electron
  // window records none, so the error banner is what shows the send ended.)
  await sendFromComposer(page, 'Fail after a long turn.')
  await expect(page.getByTestId('codex-chat-error'), "The window's send ends with the failed turn.").toBeVisible({ timeout: 60_000 })
  const delivery = playhouse.cli('conversation', 'history', taskID, '--include-task', '--limit', '80', '--check-submission', 'Fail after a long turn.')
  expect(delivery.submissionIsRecorded, 'The failed turn recorded the prompt outside the newest page.').toBe(true)
  const draftEvents = playhouse.diagnostics().filter(row => row.taskID === taskID && String(row.event).includes('draft')).slice(-6)
  expect(delivery.task.hasUnsentDraft, 'A delivered prompt is no longer an unsent draft. ' + JSON.stringify(draftEvents)).toBe(false)
  await expect(page.getByTestId('message-composer'), 'The prompt reached the transcript before the failure.').toHaveText('')
  expect(await until(() => noTurnIsRunning(playhouse, page), 60_000)).toBe(true)
  await expect(transcriptMessage(page, 'Live long history reply 100.'), 'The latest replies remain visible after the failure.').toBeAttached({ timeout: 10_000 })
  await attachScreenshot(page, LONG, 'long-history-delivered-before-failure')

  // Earlier sessions' turns are already in Playhouse's own store; the provider holds none of them.
  await app.close()
  seedLongHistory(playhouse, taskID, { tallLatestAnswer: true })
  app = await playhouse.launch()
  page = await app.firstWindow()
  latest = page.getByTestId('assistant-message-item_long_history_assistant_60')
  latestQuestion = page.getByTestId('user-message-item_long_history_user_60')
  oldest = page.getByTestId('user-message-item_long_history_user_1')
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  await openTask(page, title)
  expect(await until(async () => (await scrollValue(page)).endsWith(' of 120 messages') && (await latestQuestion.count()) > 0, 20_000),
    'Reopening should load the newest history.').toBe(true)
  await expect(latestQuestion, 'The latest user question should be rendered with its answer.').toBeAttached()
  expect(await until(() => isVisibleIn(page, latestQuestion), 10_000), 'The latest user question should be visible when the opening layout settles.').toBe(true)
  await expect(latest, 'Reopening a populated conversation should immediately present the newest message.').toBeAttached()
  // The newest answer is taller than the viewport, so a conversation opened at its end rather
  // than on its question would have carried the question out of view.
  async function assertPinnedToLatestQuestion(context: string) {
    let topGap = Number.POSITIVE_INFINITY, answerBottomGap = Number.POSITIVE_INFINITY
    const pinned = await until(async () => {
      const area = await viewport()
      const [question, answer] = [await renderedFrame(latestQuestion), await renderedFrame(latest)]
      if (!question || !answer) return false
      topGap = question.y - area.y
      answerBottomGap = answer.y + answer.height - (area.y + area.height)
      const intersects = answer.y < area.y + area.height && answer.y + answer.height > area.y
      return topGap >= -30 && topGap <= 120 && intersects && answer.y > question.y && answerBottomGap > 0
    }, 5_000)
    expect(pinned, `${context}: the latest question should be pinned with its answer below it and extending past the viewport. ` +
      `Question gap=${topGap}, answer bottom gap=${answerBottomGap}.`).toBe(true)
  }
  await assertPinnedToLatestQuestion('Reopening')
  const bufferedReply = page.getByTestId('assistant-message-item_long_history_assistant_59')
  await expect(bufferedReply, 'Older replies should render before the reader scrolls.').toBeAttached({ timeout: 10_000 })
  // conversation.history.prefetch_started is the native scroll controller's own diagnostic
  // (TranscriptScrollController); the Electron transcript has no staged layout to report.
  await expect(oldest, 'The bounded opening buffer should leave the oldest message out of the window.').toHaveCount(0)
  const allMessages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  expect(allMessages.length, 'The CLI should retain complete history while the UI renders a recent window.').toBe(120)
  const newestPage = playhouse.cli('conversation', 'history', taskID, '--limit', '80')
  expect(newestPage.earlierMessageCount, 'A paged read reports the messages left before it.').toBe(40)
  expect(newestPage.messages.map((message: any) => message.text)).toEqual(allMessages.slice(40).map(message => message.text))
  const olderPage = playhouse.cli('conversation', 'history', taskID, '--limit', '80', '--before', newestPage.messages[0].id)
  expect(olderPage.earlierMessageCount).toBe(0)
  expect(olderPage.messages.map((message: any) => message.text)).toEqual(allMessages.slice(0, 40).map(message => message.text))

  const intermediate = page.getByTestId('user-message-item_long_history_user_21')
  // Native renders a buffer that ends at user_40 and grows it as the reader nears its top. The
  // Electron transcript holds the newest page whole (pairs 21-60, virtualized), so the top of what
  // is loaded, where the next older page is read, is that page's first question.
  const firstLoadedUser = page.getByTestId('user-message-item_long_history_user_21')
  const isVisible = (candidate: typeof latest) => isVisibleIn(page, candidate)
  let bufferedCount: number
  // The native opening buffer (about ten viewport heights above the latest question) has no
  // Electron counterpart: the newest 80-message page is loaded whole and virtualized.
  bufferedCount = await renderedCount(page)
  expect(await until(async () => {
    const frame = await renderedFrame(bufferedReply)
    return !!frame && frame.y + frame.height <= (await viewport()).y + 20
  }, 5_000), 'The buffered reply should be above the pinned question once its frame settles.').toBe(true)
  await assertPinnedToLatestQuestion('After buffering')
  await expect(intermediate, 'The first message in the excluded prior page should not be rendered before scrolling.').toHaveCount(0)
  await attachScreenshot(page, LONG, 'Reopened on the latest question')
  await scrollTranscript(page, -200, async () => false, 1)
  expect(await until(() => isVisible(bufferedReply), 5_000), 'A short upward scroll should enter the buffered history.').toBe(true)
  expect(await until(() => isVisible(latestQuestion), 5_000), 'Revealing older messages should keep the message the reader was on in view instead of jumping.').toBe(true)
  // The question moves down by no more than the scroll itself.
  expect(Math.abs((await renderedFrame(latestQuestion))!.y - (await viewport()).y),
    'The message that was at the top should stay where the scroll left it when older messages are inserted above it.').toBeLessThanOrEqual(350)
  expect(await until(async () => await renderedCount(page) !== bufferedCount, 750),
    `A short scroll should use the established buffer; rendered=${await renderedCount(page)}.`).toBe(false)
  expect(await isVisible(oldest), 'The first older messages should not yet reach the oldest message.').toBe(false)
  await attachScreenshot(page, LONG, 'Older messages revealed above the latest question')

  await scrollTranscript(page, -400, () => isVisible(firstLoadedUser), 80, 300)
  expect(await until(() => isVisible(firstLoadedUser), 5_000), 'Scrolling toward the top should keep revealing older messages to scroll into.').toBe(true)
  // Messages keep being revealed above the reader while one they can see stays where it is.
  const grew = await until(async () => await renderedCount(page) > bufferedCount, 5_000)
  expect(grew, `The messages above the one the reader reached should be rendered ahead of them; rendered=${await renderedCount(page)}.`).toBe(true)
  expect(await waitForStableFrame(firstLoadedUser), 'The last wheel step should finish before measuring the reading position.').toBe(true)
  expect(await isVisible(firstLoadedUser), "The reader's question stays in view as the buffer grows.").toBe(true)
  const restingTop = (await renderedFrame(firstLoadedUser))!.y - (await viewport()).y
  const restingCount = await renderedCount(page)
  // Consecutive displaced samples establish that the reading position really moved.
  let displacedSamples = 0
  expect(await until(async () => {
    const frame = await renderedFrame(firstLoadedUser)
    const top = frame ? frame.y - (await viewport()).y : Number.POSITIVE_INFINITY
    displacedSamples = Math.abs(top - restingTop) > 20 ? displacedSamples + 1 : 0
    return displacedSamples >= 2
  }, 2_000), `Revealing older messages should not move the reader's question from ${restingTop} points below the viewport top.`).toBe(false)
  expect(await renderedCount(page), 'Revealed messages stay rendered.').toBeGreaterThanOrEqual(restingCount)
  // Native stops growing its buffer while the reader rests; Electron has already read the
  // remaining 40 messages as one page, so there is no partial count to compare.
  expect(await isVisible(oldest), 'The oldest page should still be out of view.').toBe(false)
  await expect(oldest, 'The oldest message should not render while the reader rests away from the top.').toHaveCount(0)
  await attachScreenshot(page, LONG, 'Older messages keep revealing above the reader')
  await scrollTranscript(page, -1500, async () => await scrollValue(page) === 'Showing latest 120 of 120 messages', 80, 500)
  expect(await scrollValue(page)).toBe('Showing latest 120 of 120 messages')
  await scrollTranscript(page, -1500, () => isVisible(oldest), 40)
  expect(await until(() => isVisible(oldest), 5_000), 'Scrolling to the top should bring the oldest message into view.').toBe(true)
  const firstAssistant = page.getByTestId('assistant-message-item_long_history_assistant_1')
  expect(await until(() => isVisible(firstAssistant), 5_000)).toBe(true)
  expect((await renderedFrame(oldest))!.y, 'Older messages should retain chronological order after they are inserted.').toBeLessThan((await renderedFrame(firstAssistant))!.y)
  const lastOlderAssistant = page.getByTestId('assistant-message-item_long_history_assistant_59')
  // Every page is loaded, so cross the older history in steps shorter than the viewport.
  await scrollTranscript(page, Math.max(200, (await viewport()).height * 0.9), () => isVisible(lastOlderAssistant), 60)
  await scrollTranscript(page, 200, async () => await isVisible(lastOlderAssistant) && await isVisible(latestQuestion), 60, 200)
  expect(await until(() => isVisible(lastOlderAssistant), 5_000), 'The last earlier answer should remain reachable after all pages load.').toBe(true)
  expect(await until(() => isVisible(latestQuestion), 5_000), 'The start of the initially rendered latest turn should be reachable.').toBe(true)
  expect((await renderedFrame(lastOlderAssistant))!.y, 'Earlier history should remain in chronological order across the boundary into the latest turn.')
    .toBeLessThan((await renderedFrame(latestQuestion))!.y)
  await attachScreenshot(page, LONG, 'Older answer remains ordered above the latest question')
  await scrollTranscript(page, 1500, () => isVisible(latest), 40)
  expect(await until(() => isVisible(latest), 5_000), 'Loading earlier messages should preserve and return to the newest content.').toBe(true)
  // The newest message can show while the view is still short of the end; scroll the rest of the way there.
  await scrollTranscript(page, 40_000, async () => false, 1)
  expect(await until(() => isVisible(latest), 5_000), 'The end of the transcript shows the newest message.').toBe(true)

  // A provider switch only decides who runs the next turn, so the transcript stays as the reader
  // left it, with the switch's divider below the newest message.
  const providerMenu = page.getByTestId('conversation-provider-menu')
  await expect(providerMenu, 'The provider menu should be available once the long history settles.').toBeEnabled({ timeout: 10_000 })
  await providerMenu.click()
  const claudeChoice = page.getByTestId('conversation-provider-claude')
  await expect(claudeChoice).toBeVisible({ timeout: 5_000 })
  await claudeChoice.click()
  await expect(providerMenu, 'The conversation switches to Claude in place.').toHaveAttribute('data-accessibility-value', 'claude', { timeout: 10_000 })
  expect(await until(async () => await scrollValue(page) !== 'Showing latest 120 of 120 messages', 3_000),
    `Switching providers keeps the revealed history; value=${await scrollValue(page)}.`).toBe(false)
  const divider = page.getByTestId('provider-boundary-claude')
  expect(await until(() => isVisible(divider), 5_000), "The switch's divider shows at the end of the transcript.").toBe(true)
  expect(await isVisible(latest), 'Switching providers keeps the reader on the newest message.').toBe(true)
  {
    const [line, answer, area] = [(await renderedFrame(divider))!, (await renderedFrame(latest))!, await viewport()]
    expect(line.y, 'The divider sits below the newest message.').toBeGreaterThan(answer.y + answer.height - 1)
    expect(line.y + line.height, 'The view stays at the end, with the divider fully in view.').toBeLessThanOrEqual(area.y + area.height + 1)
  }
  await expect.poll(() => playhouse.cli('task', 'get', taskID).conversationProvider, { timeout: 10_000, message: 'The task records the switch to Claude.' }).toBe('claude')
  await expect(providerMenu, 'The switch holds once saved.').toHaveAttribute('data-accessibility-value', 'claude')
  await expect(page.getByTestId('codex-chat-error'), 'The switch saves without an error.').toHaveCount(0)
  expect(await scrollValue(page), 'Saving the switch keeps the revealed history too.').toBe('Showing latest 120 of 120 messages')
  // The composer can grow in the frame that delivers a scroll event, which then arrives before the
  // shorter transcript reports its resize. Changing both in one task puts them in the same frame.
  const beforeShrink = (await viewport()).height
  await scrollView(page).evaluate(pane => {
    pane.scrollTop -= 1
    pane.parentElement!.style.marginBottom = '60px'
  })
  await expect.poll(async () => (await viewport()).height, { timeout: 5_000, message: 'The transcript gets shorter.' }).toBeLessThan(beforeShrink - 50)
  const belowView = () => scrollView(page).evaluate(pane => pane.scrollHeight - pane.clientHeight - pane.scrollTop)
  await expect.poll(belowView,
    { timeout: 5_000, message: 'A transcript that gets shorter as a scroll lands keeps the reader at the end.' }).toBeLessThanOrEqual(1)
  await scrollView(page).evaluate(pane => { pane.parentElement!.style.marginBottom = '' })
  await expect.poll(async () => (await viewport()).height, { timeout: 5_000, message: 'The transcript gets its height back.' }).toBe(beforeShrink)
  await expect.poll(belowView, { timeout: 5_000, message: 'The reader is still at the end.' }).toBeLessThanOrEqual(1)
  await attachScreenshot(page, LONG, 'A provider switch keeps the revealed history')

  // Reopened, the conversation opens on the latest turn again and upward paging works from that fresh window.
  await returnToBoard(page)
  await openTask(page, title)
  expect(await until(async () => (await scrollValue(page)).endsWith(' of 120 messages') && (await latestQuestion.count()) > 0, 20_000),
    'Reopening after the switch should load the newest history.').toBe(true)
  await expect(page.getByTestId('conversation-provider-menu'), 'The reopened conversation keeps the saved switch.').toHaveAttribute('data-accessibility-value', 'claude', { timeout: 10_000 })
  expect(await until(() => isVisible(latestQuestion), 5_000), 'The latest question should be visible again after reopening.').toBe(true)
  await assertPinnedToLatestQuestion('Reopening after the switch')
  await attachScreenshot(page, LONG, 'Reopening after the switch opens on the latest question')
  await expect(oldest, 'Reopening should not keep older messages rendered.').toHaveCount(0)
  await expect(bufferedReply, 'Reopening after the switch should buffer older replies again.').toBeAttached({ timeout: 10_000 })
  // Long upward scrolls each land on the oldest rendered message and reveal the messages above
  // it, including the page still in the store, until the first messages are reached.
  await revealWholeTranscript(page, 90_000)
  expect(counts(await scrollValue(page))).toEqual([120, 120])
  expect(await scrollValue(page)).toBe('Showing latest 120 of 120 messages')
  await scrollTranscript(page, -40_000, () => isVisible(oldest), 5, 1_000)
  expect(await until(() => isVisible(oldest), 5_000), 'Scrolling on to the top of the history should land on its first messages.').toBe(true)
  await attachScreenshot(page, LONG, 'Scrolling to the top of the history lands on the first messages')
})

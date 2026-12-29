import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { attachRegionScreenshot } from './support/chatPages'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import {
  chatSidebar, chatStatus, chatStoreExecute, expectAutomaticMessageBubble, fixtureTurns, pageMessages, refreshChatSidebar, scanChat,
  separatorShows
} from './support/chatTurns'
import { openTask, returnToBoard, revealWholeTranscript } from './support/transcript'
import { fixtureTurnCount, transcriptMessage, noTurnIsRunning } from './support/transcript-live'

const CASE = 'test_standalone_chat_separate_model_and_pages_round_trip'

const box = async (page: Page | Locator, testID: string) => {
  const frame = await page.getByTestId(testID).first().boundingBox()
  expect(frame, `${testID} is rendered.`).toBeTruthy()
  return frame!
}

// case-contract: test_standalone_chat_separate_model_and_pages_round_trip | A Chat entry at the top of the board's main sidebar, drawn like the plugin entries below it and replacing the header's Chat button, opens the standalone chat — its own model rather than a board task — in a sliding sidebar that never appears on the board, task commands cannot reach it by ID, and the bridge rejects any attempt to add a repository or worktree root to it. The GUI composer works without a configured repository parent and omits task status, repository controls, the Changes sidebar, and the no-repository-selected banner. Its CLI page close-turn signal keeps a continuing reply on the active page and starts a new titled page on a topic change, a completed turn's user and assistant messages persist onto the active page without leaking onto other pages, and pages are findable by search. Each page is also stored in a separate atomic JSON file in a discoverable archive directory; pages already present before file archiving are backfilled once, and each file tracks current metadata and messages. A turn that omits close-turn is tracked as missed, then a background low-effort Luna fallback rejects one malformed classification and retries, moves both messages to its correctly titled page, keeps page evaluation visually quiet while the primary answer remains usable, then updates the transcript separator with the title when classification completes; a following send waits for that decision, and preserves chronological order on a later append. An explicit page start during a pending fallback cancels its stale result, keeps the missed turn on its original page, and clears the warning. If all helper results are invalid, the pending decision remains durable, blocks the next provider send, and retries after the helper recovers; the UI keeps the unresolved state visually quiet and sends successfully once recovery completes. Earlier pages stay visible in the transcript after their page session rotates, and a board task conversation rejects a chat page as turn context. While a chat turn is held active, queuing a follow-up on the chat resolves the chat rather than a board task and the queued message can be removed, and selecting the provider the chat already uses returns the chat unchanged instead of failing. The chat's own turn state changes (In Progress, then Waiting Response) during a send, and it never renders as a card on the visible Kanban board in any state. A chat turn that ran close-turn gets no nudge, and a Codex chat turn that skipped it gets exactly one nudge through the shared recovery loop, asking for close-turn on its reply and never for a task outcome, because the chat has no board status; its developer instructions teach it that task language means Playhouse's own board and give it the Playhouse task CLI, and they never ask it to write the page title into its visible answer. Opening a board task while the chat sidebar is showing replaces it with that task's conversation view instead of showing both at once, and returning to the board reveals the chat sidebar again, with the chat's own model left untouched by the unrelated task. The visible chat panel opens to the right of the board sidebar at the sidebar's full height, starting just under the header, aligned with the top of the main sidebar, never covering the sidebar or the header, so they stay in place and in accessibility navigation while it is open; the Chat entry then shows as selected, the chat has no header, so no title, back or close button, and pressing the entry again hides the chat and deselects it, and pressing it once more shows the chat again; it raises the board's minimum width by the main sidebar's and the chat panel's widths, so the window grows to keep the shifted columns visible; it pushes the columns to the panel’s right edge; closing chat leaves the sidebar in place while the window keeps its grown width, and the columns center in the board, now wider than they are. Dragging the chat sidebar's right border resizes it, between a 320-point minimum and the larger of its default width and the screen width the main sidebar and the board's minimum width leave free; at that minimum the composer keeps inside the chat, its provider, model and send moving to a row under its actions, while a task's wider composer keeps them on the actions' row, and reopening the sidebar, even after an app relaunch, keeps the dragged width. The border's grab strip extends only out over the board, never over the transcript's scroller along its inner side, so pressing and dragging just inside the border leaves the width unchanged; hovering the border shows the left-right resize cursor, and hovering just inside it does not. While the edge moves, the chat keeps the width it was last laid out at, clipped to the panel, and its transcript reflows to the panel's width when the drag ends.
test('test_standalone_chat_separate_model_and_pages_round_trip', async ({ playhouse }) => {
  test.setTimeout(480_000)
  // The `.hold-release` marker holds the one turn that needs it; a `-hold-release` name
  // would hold every later turn too, including the send the classifier waits on.
  const executable = playhouse.codexFixture('chat-unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  useDefaultParent(playhouse)
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const chatEntry = page.getByTestId('chat-sidebar-button')
  await expect(chatEntry, 'The board sidebar should offer a Chat entry.').toBeVisible({ timeout: 20_000 })
  await expect(chatSidebar(page), 'The chat sidebar should be closed by default.').toHaveCount(0)

  const windowWidth = () => page.evaluate(() => window.outerWidth)
  const widthBeforeOpeningChat = await windowWidth()
  const headerBefore = await box(page, 'kanban-header')
  const sidebarBefore = await box(page, 'kanban-sidebar')
  const backlogBefore = await box(page, 'column-backlog')
  // The Chat entry replaces the header's Chat button: the first row inside the main sidebar,
  // spanning its width like the plugin entries below it.
  const entryBefore = await box(page, 'chat-sidebar-button')
  expect(entryBefore.x >= sidebarBefore.x - 1 && entryBefore.x + entryBefore.width <= sidebarBefore.x + sidebarBefore.width + 1
    && entryBefore.y >= sidebarBefore.y - 1 && entryBefore.y + entryBefore.height <= sidebarBefore.y + sidebarBefore.height + 1,
  `The Chat entry should sit inside the main sidebar: entry=${JSON.stringify(entryBefore)}, sidebar=${JSON.stringify(sidebarBefore)}`).toBe(true)
  expect(entryBefore.y - sidebarBefore.y, 'The Chat entry should sit at the top of the sidebar.').toBeLessThan(30)
  expect(entryBefore.width, 'The Chat entry should span the sidebar like a sidebar row.').toBeGreaterThan(sidebarBefore.width - 40)
  await expect(chatEntry).toHaveAttribute('aria-label', 'Chat')
  await expect(chatEntry, 'The Chat entry is not selected while the chat is hidden.').toHaveAttribute('data-accessibility-value', 'Hidden')
  await expect(page.getByTestId('kanban-header').getByTestId('chat-sidebar-button'), 'The header no longer has a Chat button.').toHaveCount(0)
  await attachElementScreenshot(page.getByTestId('kanban-sidebar'), CASE, 'Board sidebar with its Chat entry')
  await attachScreenshot(page, CASE, 'Chat entry at the top of the board sidebar')

  await chatEntry.click()
  await expect(chatSidebar(page), 'Clicking Chat should slide in the sidebar.').toBeVisible({ timeout: 10_000 })
  // Opening chat raises the board's minimum width by the main sidebar's and the chat's widths.
  await expect.poll(windowWidth, { timeout: 5_000, message: 'Opening chat should grow the window to fit the columns beside the chat.' })
    .toBeGreaterThan(widthBeforeOpeningChat + 1)
  await expect.poll(async () => {
    const review = await page.getByTestId('column-review').boundingBox()
    const viewport = await page.getByTestId('board-columns-scroll-view').boundingBox()
    const inner = await page.evaluate(() => window.innerWidth)
    return !!review && !!viewport && review.width >= 260 && review.x >= viewport.x - 1
      && review.x + review.width <= viewport.x + viewport.width + 1 && review.x + review.width <= inner + 1
  }, { timeout: 5_000, message: 'Growing the window should keep the rightmost board column fully inside the board viewport and window.' }).toBe(true)
  const chatFrame = await box(page, 'chat-sidebar')
  expect(Math.abs(chatFrame.y - sidebarBefore.y), 'The chat panel should begin at the top of the main sidebar, just under the header.').toBeLessThanOrEqual(1)
  expect(chatFrame.y, 'The chat panel should leave the header uncovered.').toBeGreaterThanOrEqual(headerBefore.y + headerBefore.height - 1)
  await expect(page.getByTestId('board-title')).toBeVisible()
  await expect(page.getByText('Let the show begin.'), 'The board title and tagline should stay above the open chat.').toBeVisible()
  const headerOpen = await box(page, 'kanban-header')
  expect([headerOpen.x, headerOpen.y, headerOpen.height], 'Opening chat should leave the header in place and its height unchanged.')
    .toEqual([headerBefore.x, headerBefore.y, headerBefore.height])
  const newTask = await box(page, 'new-task-button')
  expect(newTask.y + newTask.height, "The header's New Task button should stay above the chat, uncovered.").toBeLessThanOrEqual(chatFrame.y + 1)
  expect(Math.abs(chatFrame.y + chatFrame.height - (sidebarBefore.y + sidebarBefore.height)), 'The chat panel should extend to the bottom of the board content.')
    .toBeLessThanOrEqual(1)
  expect(chatFrame.x, 'The chat panel should open to the right of the board sidebar, never over it.').toBeGreaterThanOrEqual(sidebarBefore.x + sidebarBefore.width - 1)
  expect(chatFrame.x, "The chat panel should start right at the sidebar's edge.").toBeLessThanOrEqual(sidebarBefore.x + sidebarBefore.width + 2)
  await expect(page.getByTestId('kanban-sidebar'), 'The uncovered board sidebar should stay in accessibility navigation while chat is open.').toBeVisible()
  expect(await box(page, 'kanban-sidebar'), 'Opening chat should leave the sidebar in place.').toEqual(sidebarBefore)
  await expect(page.getByRole('img', { name: 'Playhouse logo' }), 'The uncovered logo should stay in accessibility navigation while chat is open.').toBeVisible()
  expect(await box(page, 'chat-sidebar-button'), 'The Chat entry should stay in place in the sidebar while chat is open.').toEqual(entryBefore)
  await expect(chatEntry, 'The Chat entry shows as selected while the chat is open.').toHaveAttribute('data-accessibility-value', 'Shown')
  await expect(chatSidebar(page).getByTestId('back-to-board-button'), "The chat has no back button: the sidebar's Chat entry hides it.").toHaveCount(0)
  await expect(chatSidebar(page).getByTestId('task-view-title'), "The chat has no title header: the sidebar's Chat entry names it.").toHaveCount(0)
  const backlogOpen = await box(page, 'column-backlog')
  expect(backlogOpen.x, 'Opening chat should push the board columns to the right.').toBeGreaterThan(backlogBefore.x)
  expect(backlogOpen.x, 'The board columns should begin at or to the right of the chat panel.').toBeGreaterThanOrEqual(chatFrame.x + chatFrame.width - 1)
  const review = await box(page, 'column-review')
  const viewportOpen = await box(page, 'board-columns-scroll-view')
  expect(review.width, 'The review column should be fully visible rather than clipped by the scroll viewport.').toBeGreaterThanOrEqual(260)
  expect(review.x, 'The review column should begin within the board viewport.').toBeGreaterThanOrEqual(viewportOpen.x - 1)
  expect(review.x + review.width, 'The review column should end within the board viewport.').toBeLessThanOrEqual(viewportOpen.x + viewportOpen.width + 1)
  await expect(page.getByTestId('message-composer'), 'The sidebar should reuse the standard chat composer.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('task-status-message'), 'Standalone chat must not show task status.').toHaveCount(0)
  await expect(chatSidebar(page).getByText('Backlog', { exact: true }), 'Standalone chat must not show a board status label.').toHaveCount(0)
  await expect(page.getByTestId('conversation-repository-search'), 'Standalone chat must not show repository controls.').toHaveCount(0)
  await expect(page.getByTestId('add-conversation-repository-button'), 'Standalone chat must not expose Add repository.').toHaveCount(0)
  await expect(page.locator('[data-testid^="conversation-repository-badge-"]'), 'Standalone chat must not show repository badges.').toHaveCount(0)
  await expect(page.getByTestId('workspace-changes-list'), 'Standalone chat must not mount the task Changes sidebar.').toHaveCount(0)
  await expect(page.getByTestId('workspace-changes-empty'), 'Standalone chat must not show task workspace changes.').toHaveCount(0)
  // Anchor on the rendered placeholder first: while history loads neither it nor the
  // title exists, so an unanchored absence check would pass even without the fix.
  await expect(chatSidebar(page).getByTestId('empty-conversation'), 'The standalone chat should show its empty-conversation placeholder.').toBeVisible({ timeout: 10_000 })
  await expect(chatSidebar(page).getByTestId('model-prompt'), 'The placeholder should keep its send-a-message prompt.').toBeVisible()
  await expect(page.getByTestId('empty-conversation-add-repository-button'), 'Standalone chat must not offer the add-repository +.').toHaveCount(0)
  await expect(page.getByTestId('empty-conversation-repository-title'), 'Standalone chat must not show the no-repository-selected banner.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'Standalone chat sidebar opened')
  await attachRegionScreenshot(page, CASE, [page.getByTestId('kanban-header'), page.getByTestId('kanban-sidebar'), chatSidebar(page)],
    'Chat under the header beside the board sidebar, with Chat selected, close up')

  // The Chat entry hides the chat and shows it again.
  await chatEntry.click()
  await expect(chatSidebar(page), 'Pressing the Chat entry again should hide the chat.').toHaveCount(0, { timeout: 5_000 })
  await expect(chatEntry, 'The Chat entry is deselected once the chat hides.').toHaveAttribute('data-accessibility-value', 'Hidden')
  expect(await box(page, 'kanban-sidebar'), 'Hiding chat should leave the sidebar in place.').toEqual(sidebarBefore)
  await attachScreenshot(page, CASE, 'Chat hidden with the Chat entry deselected')
  await attachRegionScreenshot(page, CASE, [page.getByTestId('kanban-header'), page.getByTestId('kanban-sidebar')],
    'Chat hidden with the Chat entry deselected, close up')
  await chatEntry.click()
  await expect(chatSidebar(page), 'Pressing the Chat entry once more should show the chat.').toBeVisible({ timeout: 10_000 })
  await expect(page.getByTestId('message-composer'), 'The reopened chat shows its composer.').toBeVisible({ timeout: 10_000 })
  await expect(chatEntry, 'The Chat entry is selected again.').toHaveAttribute('data-accessibility-value', 'Shown')

  // Dragging the sidebar's right border resizes it, within limits, and the width is remembered.
  const chatHandle = () => page.getByTestId('chat-sidebar-resize-handle')
  await expect(chatHandle()).toHaveCount(1, { timeout: 5_000 })
  // The handle's grab strip starts at the sidebar's 1-point border and extends out over the board.
  const chatWidth = async () => {
    const handle = await chatHandle().boundingBox(), sidebar = await chatSidebar(page).boundingBox()
    return handle && sidebar ? handle.x + 1 - sidebar.x : -1
  }
  await expect.poll(chatWidth, { timeout: 5_000, message: "The reopened chat's edge settles at its default width." }).toBeCloseTo(460, -1)
  expect(Math.abs(await chatWidth() - 460), 'The resize handle is the sidebar\'s right border.').toBeLessThanOrEqual(2)
  const chatWidthBefore = await chatWidth()
  const chatTranscript = () => chatSidebar(page).getByTestId('conversation-scroll-view').first()
  await expect(chatTranscript(), 'The chat transcript should be present beside its resize border.').toBeVisible()
  const handleBox = async () => (await chatHandle().boundingBox())!
  const transcriptBox = async () => (await chatTranscript().boundingBox())!
  expect((await handleBox()).x, 'The resize strip must not overlap the transcript\'s scroller.')
    .toBeGreaterThanOrEqual((await transcriptBox()).x + (await transcriptBox()).width - 1)
  const center = async () => { const frame = await handleBox(); return { x: frame.x + frame.width / 2, y: frame.y + frame.height / 2 } }
  const cursorAt = async (point: { x: number; y: number }) => {
    await page.mouse.move(point.x, point.y)
    return page.evaluate(({ x, y }) => {
      const element = document.elementFromPoint(x, y)
      return element ? getComputedStyle(element).cursor : ''
    }, point)
  }
  const handleCenter = await center()
  const insideBorder = { x: (await handleBox()).x - 5, y: handleCenter.y }
  expect(await cursorAt(handleCenter), "Hovering the chat's border should show the resize cursor.").toBe('col-resize')
  expect(await cursorAt(insideBorder), 'Just inside the border, over the transcript, the pointer is not a resize pointer.').not.toBe('col-resize')
  const drag = async (from: { x: number; y: number }, dx: number) => {
    await page.mouse.move(from.x, from.y)
    await page.mouse.down()
    await page.mouse.move(from.x + dx / 2, from.y, { steps: 5 })
    await page.mouse.move(from.x + dx, from.y, { steps: 5 })
    await page.mouse.up()
  }
  await drag(insideBorder, -60)
  await page.waitForTimeout(500)
  expect(Math.abs(await chatWidth() - chatWidthBefore), "Dragging over the transcript's scroller must not resize the chat.").toBeLessThanOrEqual(1)
  // Once a drag ends, the transcript has reflowed to the panel, ending the same distance from the border as before.
  const transcriptGapToBorder = async () => (await handleBox()).x + 1 - ((await transcriptBox()).x + (await transcriptBox()).width)
  const restingTranscriptGap = await transcriptGapToBorder()
  const chatContentFillsPanel = async () => Math.abs(await transcriptGapToBorder() - restingTranscriptGap) <= 2
  await attachScreenshot(page, CASE, 'Standalone chat keeps its width after a drag over the transcript scroller')
  await drag(await center(), -60)
  await expect.poll(async () => Math.abs(await chatWidth() - (chatWidthBefore - 60)), { timeout: 5_000, message: 'Dragging left narrows the chat.' }).toBeLessThanOrEqual(6)
  const chatNarrowed = await chatWidth()
  await attachScreenshot(page, CASE, 'Standalone chat narrowed by dragging its right border')
  await drag(await center(), -900)
  await expect.poll(async () => Math.abs(await chatWidth() - 320), { timeout: 5_000, message: 'The chat stops at its minimum width.' }).toBeLessThanOrEqual(3)
  await expect.poll(chatContentFillsPanel, { timeout: 5_000, message: "The narrowed chat's transcript reflows to the panel once the drag ends." }).toBe(true)
  await expect(chatHandle(), 'The handle reports the minimum width.').toHaveAttribute('data-accessibility-value', '320 points')
  await attachScreenshot(page, CASE, 'Standalone chat at its minimum width')
  // Too narrow for one toolbar row, the composer moves its model and send under its actions
  // instead of squeezing the model button's name and widening the chat.
  const chatModelButton = await box(page, 'model-picker-menu')
  expect(chatModelButton.y, `At its minimum width the chat's model button sits on a row under the composer's actions: model=${JSON.stringify(chatModelButton)}`)
    .toBeGreaterThanOrEqual((await box(page, 'composer-attach-button')).y + (await box(page, 'composer-attach-button')).height)
  expect(chatModelButton.height, `The model button's name wraps onto at most a second line: ${JSON.stringify(chatModelButton)}`).toBeLessThanOrEqual(40)
  const chatSend = await box(page, 'send-message-button')
  expect(chatSend.x + chatSend.width, 'Send stays inside the chat panel.').toBeLessThanOrEqual((await handleBox()).x + 1)
  await attachScreenshot(page, CASE, "Standalone chat at its minimum width with the composer's controls on their own row")
  await attachRegionScreenshot(page, CASE, [page.getByTestId('composer-attach-button'), page.getByTestId('send-message-button')],
    'Chat composer at its minimum width, close up')
  await drag(await center(), chatNarrowed - 320)
  await expect.poll(async () => Math.abs(await chatWidth() - chatNarrowed), { timeout: 5_000, message: 'Dragging right widens the chat again.' }).toBeLessThanOrEqual(6)
  // The chat widens only until it, the 217-point main sidebar and the board's 980-point minimum fill
  // the screen, and never below its 460-point default.
  const screenWidth = await page.evaluate(() => window.screen.availWidth)
  const expectedMaximum = Math.max(460, screenWidth - 980 - 217)
  await drag(await center(), screenWidth)
  await expect.poll(async () => Math.abs(await chatWidth() - expectedMaximum), { timeout: 5_000, message: `Dragging far right stops at ${expectedMaximum} on a ${screenWidth}-point screen.` }).toBeLessThanOrEqual(6)
  await expect.poll(chatContentFillsPanel, { timeout: 5_000, message: "The widened chat's transcript reflows to the panel once the drag ends." }).toBe(true)
  await drag(await center(), chatNarrowed - expectedMaximum)
  await expect.poll(async () => Math.abs(await chatWidth() - chatNarrowed), { timeout: 5_000, message: 'Dragging back narrows the chat again.' }).toBeLessThanOrEqual(6)
  ;({ app, page } = await refreshChatSidebar(playhouse, app))
  await expect.poll(async () => Math.abs(await chatWidth() - chatNarrowed), { timeout: 5_000, message: 'Reopening after a relaunch keeps the dragged width.' }).toBeLessThanOrEqual(6)
  await expect.poll(chatContentFillsPanel, { timeout: 5_000, message: "The reopened chat's transcript fills its remembered width." }).toBe(true)
  await attachScreenshot(page, CASE, 'Standalone chat reopened at its dragged width with the transcript reflowed')
  await drag(await center(), screenWidth)
  await expect.poll(async () => Math.abs(await chatWidth() - expectedMaximum), { timeout: 5_000, message: 'Dragging far right again stops at the cap.' }).toBeLessThanOrEqual(6)
  // The rest of the case asserts positions at the default width, so the chat is dragged back to it.
  await drag(await center(), 460 - await chatWidth())
  await expect.poll(async () => Math.abs(await chatWidth() - 460), { timeout: 5_000, message: 'Dragging back returns the chat to its default width.' }).toBeLessThanOrEqual(1)

  expect(playhouse.tasks(), 'The standalone chat must never appear on the board.').toEqual([])

  const coveringTaskID: string = playhouse.cli('task', 'create', '--title', 'Covers standalone chat', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('primary')).id
  await expect(page.getByTestId(`task-card-${coveringTaskID}`), 'The new task should appear on the board behind the open chat sidebar.')
    .toBeVisible({ timeout: 10_000 })
  await openTask(page, 'Covers standalone chat')
  await expect(chatSidebar(page), 'Entering a task must cover the standalone chat, not show both at once.').not.toBeVisible()
  await attachScreenshot(page, CASE, 'Task view covers standalone chat sidebar')
  // A task's wide composer keeps the provider, model and send on the actions' row.
  const taskView = page.getByTestId('task-conversation')
  await expect(taskView.getByTestId('composer-attach-button'), 'The task view shows its composer.').toBeVisible({ timeout: 10_000 })
  const taskAttach = await box(taskView, 'composer-attach-button')
  for (const control of ['model-picker-menu', 'send-message-button']) {
    const frame = await box(taskView, control)
    expect(Math.abs(frame.y + frame.height / 2 - (taskAttach.y + taskAttach.height / 2)), `Where it fits, ${control} shares the composer's one toolbar row.`).toBeLessThanOrEqual(2)
  }
  await returnToBoard(page)
  await expect(chatSidebar(page), 'Leaving the task should reveal the standalone chat sidebar again.').toBeVisible({ timeout: 10_000 })

  const opened = playhouse.cli('chat', 'open')
  const chat: string = opened.id
  expect(opened.title).toBe('Chat')
  expect(opened.repositoryWorktrees?.length).toBe(0)

  // The chat is its own model, not a task, so task commands cannot reach it by ID.
  expect(playhouse.cliFailure('task', 'get', chat)).toMatchObject({ status: 3, code: 'not_found' })
  expect(playhouse.cliFailure('task', 'move', chat, 'Done')).toMatchObject({ status: 3, code: 'not_found' })

  const kyoto = playhouse.cli('chat', 'page', 'new', '--title', 'Trip to Kyoto').page
  const continued = playhouse.cli('chat', 'page', 'close-turn', chat, '--continues', 'true').page
  expect(continued.id, 'Continuing must append to the already-active page.').toBe(kyoto.id)
  const recipes = playhouse.cli('chat', 'page', 'close-turn', chat, '--continues', 'false', '--new-title', 'Dinner recipes').page
  expect(recipes.id, 'A topic change must start a new page.').not.toBe(kyoto.id)
  expect(playhouse.cliFailure('chat', 'page', 'close-turn', chat, '--continues', 'false').status).toBe(2)

  const listing = playhouse.cli('chat', 'page', 'list')
  const archive: string = listing.archiveDirectory
  expect(playhouse.stored(archive).replace(/\/$/, '')).toBe(playhouse.stored(join(playhouse.dataDirectory, 'StandaloneChat-Pages')))
  const kyotoFile = join(archive, `${kyoto.id}.json`)
  const recipesFile = join(archive, `${recipes.id}.json`)
  expect(kyotoFile, 'Each page must have its own filesystem file.').not.toBe(recipesFile)
  expect(existsSync(kyotoFile)).toBe(true)
  expect(existsSync(recipesFile)).toBe(true)
  // Recreate the pre-archive database state so opening the manager proves
  // it backfills pages that existed before the one-time file migration.
  chatStoreExecute(playhouse, 'DELETE FROM chat_archive_migrations WHERE version = 1;')
  rmSync(kyotoFile)
  playhouse.cli('chat', 'page', 'list')
  expect(existsSync(kyotoFile), 'Opening a pre-archive database should backfill missing page files once.').toBe(true)
  const matches: any[] = playhouse.cli('chat', 'page', 'search', 'Kyoto').matches
  expect(matches.some(match => match.page?.id === kyoto.id), "Searching the old page's title should find it even after a newer page is active.").toBe(true)

  // Drive one real provider turn and verify the user/assistant text actually lands on
  // the active page via chat page read, and does not leak onto an unrelated page.
  const holdMarker = executable + '.hold-release', activeMarker = executable + '.turn-active', releaseMarker = executable + '.turn-release'
  writeFileSync(holdMarker, '')
  rmSync(activeMarker, { force: true })
  rmSync(releaseMarker, { force: true })
  const held = playhouse.startCLI({}, 'conversation', 'send', chat, '--message', "What's a good side dish?")
  try {
    await expect.poll(() => existsSync(activeMarker), { timeout: 10_000, message: 'The fixture should hold the standalone chat turn open for a close-turn report.' }).toBe(true)
    // Queuing is a conversation action, so it must resolve the chat rather than look for a
    // board task. The turn is held active here, which is exactly when a follow-up queues.
    const queued = playhouse.cli('conversation', 'queue', chat, '--message', 'Queue this for after the chat turn.')
    expect(queued.text).toBe('Queue this for after the chat turn.')
    expect(queued.taskID).toBe(chat)
    playhouse.cli('conversation', 'queue-remove', chat, queued.id)
    // Selecting the provider the chat already uses is a no-op that must return the chat.
    const unchanged = playhouse.cli('conversation', 'provider', chat, 'set', 'codex')
    expect(unchanged.id).toBe(chat)
    expect(unchanged.conversationProvider).toBe('codex')
    playhouse.cli('chat', 'page', 'close-turn', chat, '--continues', 'true')
    writeFileSync(releaseMarker, 'Release the completed fixture turn.\n')
    const { status } = await held.finish(60_000)
    expect(status, 'The standalone chat turn should complete successfully.').toBe(0)
  } finally {
    if (held.running) writeFileSync(releaseMarker, 'Release the active turn.\n')
    rmSync(holdMarker, { force: true })
  }
  rmSync(activeMarker, { force: true })
  rmSync(releaseMarker, { force: true })

  // A send moves the chat's own turn state away from Backlog; the chat is not a board task,
  // so the rendered board still has no card for it in that state.
  await expect(page.getByTestId(`task-card-${chat}`), 'The standalone chat must never render as a card on the visible Kanban board.').toHaveCount(0)

  // A chat turn that ran close-turn is settled, so no nudge follows it.
  const history = JSON.parse(readFileSync(executable + '.history', 'utf8'))
  const turns: any[] = history.turns ?? []
  expect(turns.length, 'The chat fixture should have recorded its turns.').toBeGreaterThan(0)
  expect(turns.some(turn => String(turn.userMessage ?? '').toLowerCase().includes('playhouse internal outcome nudge:')),
    'A standalone chat turn that ran close-turn must not get a nudge.').toBe(false)
  // The chat must know it is Playhouse's own chat and own the board through the CLI.
  const instructions = String(history.threadStartDeveloperInstructions ?? '')
  expect(instructions, 'The chat must be taught the Playhouse task CLI.').toContain('task create')
  expect(instructions).toContain('they always mean Playhouse')
  expect(instructions, 'The chat must create tasks with a full description.').toContain('`task create` requires --prompt')
  expect(instructions, "The chat must be sent to the CLI's own help.").toContain(`${playhouse.stored(join(playhouse.bin, 'playhouse-cli'))}' help --for chat`)
  expect(instructions).toContain("Say that something isn't possible only after its help shows no command for it.")
  expect(instructions).not.toContain('task create --title "<title>"')
  expect(instructions).not.toContain('say so plainly')
  expect(instructions).toContain('Never start, move or schedule a task unless the user asks you to')
  expect(instructions).toContain('Before you delete anything, such as a task, skill, rule or MCP server, confirm with the user.')
  // Page titles reach the user as transcript separators, parsed from close-turn.
  expect(instructions).toContain('never write the page name')
  expect(instructions).not.toContain('Page: <current page title>')

  const recipesArchive = JSON.parse(readFileSync(recipesFile, 'utf8'))
  expect(recipesArchive.page?.title).toBe('Dinner recipes')
  expect((recipesArchive.messages ?? []).some((message: any) => message.role === 'user' && message.text === "What's a good side dish?"),
    'The completed user turn should be written to its page file before any later page read.').toBe(true)
  const recipesMessages = pageMessages(playhouse, recipes.id)
  expect(recipesMessages.some(message => message.role === 'user' && message.text === "What's a good side dish?"),
    "The user's message should be persisted on the page the agent's close-turn call selected.").toBe(true)
  expect(recipesMessages.some(message => message.role === 'assistant' && String(message.text ?? '') !== ''),
    "The assistant's reply should also be persisted on that page.").toBe(true)
  expect(playhouse.stored(playhouse.cli('chat', 'page', 'read', recipes.id).filePath)).toBe(playhouse.stored(recipesFile))
  expect((recipesArchive.messages ?? []).map((message: any) => message.text), 'The page file should stay synchronized with its persisted transcript.')
    .toEqual(recipesMessages.map(message => message.text))
  expect(pageMessages(playhouse, kyoto.id), 'Messages from the recipes turn must not leak onto an unrelated page.').toEqual([])
  expect(chatStatus(playhouse)?.missedPreviousPageSignal, 'A turn that called close-turn must not be flagged as missed.').toBe(false)

  expect(playhouse.cliFailure('task', 'repository', 'add', chat, '--repo', playhouse.repository('primary'))).toMatchObject({ status: 2, code: 'invalid_argument' })
  playhouse.cli('settings', 'clear-parent')
  expect(playhouse.cli('settings', 'get').defaultParentFolder ?? undefined).toBeUndefined()

  // A send without a default repository root. The background fallback must update the
  // visible page title after the send returns.
  const classifierHold = executable + '.hold-classifier', classifierActive = executable + '.classifier-active'
  const classifierRelease = executable + '.classifier-release'
  writeFileSync(classifierHold, '')
  /** Types a message in the chat's composer and presses its Send, which must be enabled. */
  const composerSend = async (text: string, enabledMessage = 'The chat composer can send the typed message.') => {
    const composer = chatSidebar(page).getByTestId('message-composer')
    await expect(composer).toBeVisible({ timeout: 10_000 })
    await composer.click()
    // A blocked send gives its message back to the composer, so it is typed over.
    await page.keyboard.press('ControlOrMeta+A')
    await page.keyboard.type(text)
    await expect(composer, 'The composer holds the typed message.').toHaveValue(text)
    const send = chatSidebar(page).getByTestId('send-message-button')
    await expect(send, enabledMessage).toBeEnabled({ timeout: 10_000 })
    await send.click()
  }
  // Exercise the actual sidebar composer without a default repository root.
  await composerSend("Tell me about Saturn's rings", 'Standalone chat should send without a configured repository root.')
  await expect.poll(() => existsSync(classifierActive), {
    timeout: 15_000, message: 'The fallback classifier should run after the primary answer and be held independently.'
  }).toBe(true)
  // The same shared recovery loop nudges a Codex chat turn that skipped close-turn: once,
  // for the page signal, never for a task outcome.
  const codexNudges = fixtureTurns(executable).map(turn => String(turn.userMessage ?? ''))
    .filter(text => text.toLowerCase().includes('playhouse internal outcome nudge:'))
  expect(codexNudges.length, 'A Codex chat turn that skipped close-turn gets exactly one nudge.').toBe(1)
  expect(codexNudges[0]).toContain(`chat page close-turn ${chat}`)
  expect(codexNudges[0]).not.toContain('task outcome')
  await expectAutomaticMessageBubble(page, playhouse, chat, 'This is the only reminder for that reply.')
  await expect(page.getByTestId('codex-chat-error'), 'The Codex chat nudge turn completes without an error.').toHaveCount(0)
  await expect(page.getByTestId('chat-active-page-title'), 'Page titles should appear in transcript separators, not the header.').toHaveCount(0)
  await expect(page.getByTestId('chat-missed-page-signal-notice'), 'Page evaluation should stay visually quiet while pending.').toHaveCount(0)
  await expect(chatSidebar(page).getByRole('progressbar'), 'Page evaluation should not show a loader in the chat sidebar.').toHaveCount(0)
  await expect(transcriptMessage(page, 'Answers received: Blue / fixture-secret.'), 'The primary answer should render before the background classifier is released.')
    .toBeAttached({ timeout: 10_000 })
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000, message: 'The background classifier must not keep the chat turn running.' }).toBe(true)
  expect(await scanChat(page, () => separatorShows(page, 'Dinner recipes')),
    'The current title should remain in its transcript separator until classification completes.').toBe(true)
  await composerSend('One more thought about Saturn')
  await page.waitForTimeout(3_000)
  expect(fixtureTurnCount(executable, 'One more thought about Saturn'), 'A new send should queue behind the held fallback decision.').toBe(0)
  writeFileSync(classifierRelease, 'Release classifier.\n')
  const saturnTexts = ["Tell me about Saturn's rings", 'Answers received: Blue / fixture-secret.', 'One more thought about Saturn', 'Answers received: Blue / fixture-secret.']
  await expect.poll(async () => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Saturn Rings') return false
    // The page's separator sits above its first message, which the transcript may have scrolled past.
    return await scanChat(page, () => separatorShows(page, 'Saturn Rings'))
      && JSON.stringify(pageMessages(playhouse, status.activePage.id).map(message => message.text)) === JSON.stringify(saturnTexts)
  }, { timeout: 30_000, message: 'The background fallback should update the active page title and clear the missed-signal warning.' }).toBe(true)
    .catch(async error => {
      const status = chatStatus(playhouse)
      const shown = await page.getByTestId('chat-page-separator').evaluateAll(elements => elements.map(element => element.getAttribute('aria-label')))
      throw new Error(`${error.message}\nstatus: missed=${status?.missedPreviousPageSignal} title=${status?.activePage?.title}; separators: ${JSON.stringify(shown)}; ` +
        `page texts: ${JSON.stringify(status?.activePage ? pageMessages(playhouse, status.activePage.id).map(message => message.text) : [])}`)
    })
  await expect(page.getByTestId('chat-active-page-title'), 'The page title should remain in the transcript, not the header.').toHaveCount(0)
  await expect(page.getByTestId('chat-missed-page-signal-notice'), 'The warning should disappear after the fallback persists its result.').toHaveCount(0)
  const fallbackPage = chatStatus(playhouse)!.activePage
  const fallbackMessages = pageMessages(playhouse, fallbackPage.id)
  expect(fallbackMessages.some(message => message.role === 'user' && message.text === "Tell me about Saturn's rings"),
    "The fallback-classified turn's messages should be moved onto its new page.").toBe(true)
  expect(fallbackMessages.some(message => message.role === 'assistant' && message.text === 'Answers received: Blue / fixture-secret.'),
    'The assistant reply must move with its user message onto the new page.').toBe(true)
  // The fixture answers every turn with the same text, so the moved turn is identified
  // by its turn ID: none of its messages, user or assistant, may remain on the prior page.
  const movedTurnID = fallbackMessages.find(message => message.role === 'user' && message.text === "Tell me about Saturn's rings")?.turnID
  expect(movedTurnID).toBeTruthy()
  expect(pageMessages(playhouse, recipes.id).some(message => message.turnID === movedTurnID),
    'The fallback-classified turn must not remain duplicated on the prior page.').toBe(false)
  expect(pageMessages(playhouse, fallbackPage.id).map(message => message.text), 'A later appended turn must follow the moved messages in chronological order.')
    .toEqual(saturnTexts)
  const classifierTurns = fixtureTurns(executable)
    .filter(turn => String(turn.userMessage ?? '').startsWith("Classify the latest user message for Playhouse's continuous chat page index."))
  expect(classifierTurns.length, 'The fallback should reject one malformed result, retry once, then classify the later turn.').toBe(3)
  expect(classifierTurns.at(-1)?.modelID, 'The Codex fallback should use Luna.').toBe('gpt-6-luna')
  expect(classifierTurns.at(-1)?.reasoningEffort, 'The background classifier should use low effort.').toBe('low')
  await attachScreenshot(page, CASE, 'Background fallback titled the Saturn page')

  // An explicit page start supersedes a held classifier. Reopen the chat to refresh its
  // persisted status, then ensure the late result stays stale.
  const priorPageID: string = fallbackPage.id
  rmSync(classifierActive, { force: true })
  rmSync(classifierRelease, { force: true })
  // Hold only Neptune's classifier: a generic hold is taken by whichever classifier runs
  // next, which can be the previous turn's still-running decision.
  writeFileSync(executable + '.hold-neptune-classifier', '')
  await composerSend('Tell me about Neptune')
  await expect.poll(() => existsSync(classifierActive), { timeout: 15_000 }).toBe(true)
  // The window's send has returned once its answer is in, before it reopens.
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 15_000 }).toBe(true)
  const explicitPage = playhouse.cli('chat', 'page', 'new', '--title', 'Explicit topic').page
  ;({ app, page } = await refreshChatSidebar(playhouse, app))
  // A page's title separator is drawn before its first message, so the new page shows
  // once a turn lands on it (asserted after the Mars send below).
  await expect(page.getByTestId('chat-missed-page-signal-notice')).toHaveCount(0)
  writeFileSync(classifierRelease, 'Release classifier.\n')
  await expect.poll(() => chatStatus(playhouse)?.activePage?.id, { timeout: 30_000, message: 'The late classifier must not replace the explicit page.' })
    .toBe(explicitPage.id)
  expect(pageMessages(playhouse, explicitPage.id)).toEqual([])
  const oldPageMessages = pageMessages(playhouse, priorPageID)
  expect(oldPageMessages.some(message => message.text === 'Tell me about Neptune')).toBe(true)
  expect(oldPageMessages.some(message => message.role === 'assistant' && message.text === 'Answers received: Blue / fixture-secret.')).toBe(true)

  const classifierFailure = executable + '.fail-classifier'
  writeFileSync(classifierFailure, '')
  // The pointer's path to the composer can cross the page labels' handle, sliding the labels out
  // and reflowing the composer under the click; rest on the composer until the labels fold back.
  await chatSidebar(page).getByTestId('message-composer').hover()
  await expect.poll(async () => (await page.getByTestId('chat-page-anchors-handle').getAttribute('data-accessibility-value').catch(() => null)) !== 'open',
    { timeout: 5_000, message: 'The page labels fold once the pointer rests on the composer.' }).toBe(true)
  await composerSend('Tell me about Mars')
  await expect.poll(() => chatStatus(playhouse)?.missedPreviousPageSignal, {
    timeout: 30_000, message: 'Malformed helper results should keep the pending decision visible and durable.'
  }).toBe(true)
  await expect.poll(() => separatorShows(page, 'Explicit topic'), {
    timeout: 10_000, message: "The explicit page's title should appear with its first message."
  }).toBe(true)
  await expect(page.getByTestId('chat-active-page-title'), 'Unresolved classification should not add a page title to the header.').toHaveCount(0)
  await expect(page.getByTestId('chat-missed-page-signal-notice'), 'Unresolved classification should remain visually quiet.').toHaveCount(0)
  await expect(chatSidebar(page).getByRole('progressbar'), 'Unresolved classification should not show a loader.').toHaveCount(0)
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 10_000, message: 'The Mars turn should finish before the next send.' }).toBe(true)
  await composerSend('Do not overtake Mars')
  await expect(page.getByTestId('codex-chat-error'), 'A later send should explain that the prior page decision is still pending.')
    .toBeVisible({ timeout: 15_000 })
  await expect(page.getByTestId('codex-chat-error')).toContainText('still pending')
  expect(fixtureTurns(executable).some(turn => turn.userMessage === 'Do not overtake Mars'), 'The blocked follow-up must not reach the provider.').toBe(false)
  rmSync(classifierFailure, { force: true })
  playhouse.cli('chat', 'status')
  const retryStatus = playhouse.cli('chat', 'status')
  expect(retryStatus.missedPreviousPageSignal ?? true).toBe(false)
  expect(retryStatus.activePage?.title).toBe('Mars')
  ;({ app, page } = await refreshChatSidebar(playhouse, app))
  await expect.poll(() => separatorShows(page, 'Mars'), { timeout: 10_000 }).toBe(true)
  await expect(page.getByTestId('chat-active-page-title'), 'The resolved title should remain in the transcript, not the header.').toHaveCount(0)
  await expect(page.getByTestId('chat-missed-page-signal-notice')).toHaveCount(0)
  await expect(chatSidebar(page).getByTestId('message-composer'), 'The blocked message is back in the composer.').toHaveValue('Do not overtake Mars', { timeout: 10_000 })
  await composerSend('Another thought about Mars')
  await expect.poll(() => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Mars') return false
    return pageMessages(playhouse, status.activePage.id).some(message => message.text === 'Another thought about Mars')
  }, { timeout: 30_000, message: 'A new send should work once the pending page decision has recovered.' }).toBe(true)

  // Page sessions rotate, so earlier pages must stay visible rather than disappearing.
  await revealWholeTranscript(page)
  expect(await scanChat(page, () => separatorShows(page, 'Dinner recipes')), 'An earlier page stays visible after its session rotated.').toBe(true)
  expect(await scanChat(page, async () => (await transcriptMessage(page, "What's a good side dish?").count()) > 0),
    'An earlier page keeps its messages in the chat transcript.').toBe(true)
  const boardTask: string = playhouse.cli('task', 'create', '--title', 'Context page rejection', '--prompt', fixtureTaskPrompt).id
  const activePageID: string = chatStatus(playhouse)?.activePage?.id
  expect(playhouse.cliFailure('conversation', 'send', boardTask, '--message', 'Hello', '--context-page', activePageID)).toMatchObject({ status: 2, code: 'invalid_argument' })

  // The chat has no back button; the sidebar's Chat entry hides it.
  const entry = page.getByTestId('chat-sidebar-button')
  const backlogWhileOpen = await box(page, 'column-backlog')
  await entry.click()
  await expect(chatSidebar(page), 'Pressing the Chat entry should slide the chat sidebar away.').toHaveCount(0, { timeout: 5_000 })
  await expect(entry, 'The Chat entry is deselected once the chat hides.').toHaveAttribute('data-accessibility-value', 'Hidden')
  // As before the board sidebar existed, the window keeps the width it grew to.
  expect(await page.evaluate(() => window.outerWidth), "Closing chat should keep the window's grown width.").toBeGreaterThanOrEqual(980 + 217 + 460)
  const headerAfter = await box(page, 'kanban-header')
  expect([headerAfter.x, headerAfter.y, headerAfter.height], 'Closing chat should leave the logo header in place and its height unchanged.')
    .toEqual([headerBefore.x, headerBefore.y, headerBefore.height])
  await expect(page.getByTestId('kanban-sidebar'), 'Closing chat should keep the board sidebar in accessibility navigation.').toBeVisible()
  await expect(page.getByRole('img', { name: 'Playhouse logo' }), 'Closing chat should keep the logo in accessibility navigation.').toBeVisible()
  await expect.poll(() => box(page, 'kanban-sidebar'), { timeout: 5_000, message: 'Closing chat should leave the sidebar in its original position.' })
    .toEqual(sidebarBefore)
  // The kept width leaves the board wider than its columns, so they center in it
  // rather than return to their original x beside the sidebar.
  const viewportClosed = await box(page, 'board-columns-scroll-view')
  expect(viewportClosed.width, 'The kept width should leave the board wider than its columns and margins.').toBeGreaterThan(948 + 100)
  await expect.poll(async () => {
    const backlog = await box(page, 'column-backlog'), reviewColumn = await box(page, 'column-review')
    const viewport = await box(page, 'board-columns-scroll-view')
    const leading = backlog.x - viewport.x, trailing = viewport.x + viewport.width - (reviewColumn.x + reviewColumn.width)
    return backlog.x < backlogWhileOpen.x - 1 && leading > 31 + 40 && Math.abs(leading - trailing) <= 4
  }, { timeout: 5_000, message: 'Closing chat should center the board columns in the wider board.' }).toBe(true)
  await attachScreenshot(page, CASE, 'Board columns centered below the header after closing chat')
})

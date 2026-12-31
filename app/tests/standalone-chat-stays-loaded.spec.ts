import { attachScreenshot } from './support/board'
import { box, chatElement, chatScroll, chatScrollValue, chatSidebar, scrollChatUntilExists } from './support/chat'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { historyReads } from './support/transcript'

/**
 * The standalone chat stays mounted behind an open task (ChatSidebarLayout under the covered
 * board), so going back shows it as it was left.
 *
 * The board, and the chat on it, stay mounted while a task covers them (App.svelte's covered
 * layer: hidden, inert and aria-hidden), which is what Playwright's role queries and visibility
 * read as out of accessibility. The native case counts the macOS-only diagnostics
 * board.columns.appeared, board.built_while_covered and the task composer's composer.draft
 * disappeared records, which the Electron renderer doesn't write: here a marker set on the
 * mounted chat and board columns elements shows they are the same elements after going back
 * (neither rebuilt), and the task conversation's teardown is its view leaving the window. The
 * daemon's conversation.history.read diagnostics are the native ones.
 */

const CASE = 'test_standalone_chat_stays_loaded_behind_open_task'
const cmd = process.platform === 'linux' ? 'Control' : 'Meta'

// case-contract: test_standalone_chat_stays_loaded_behind_open_task | With the standalone chat sidebar open on a chat longer than one history window (the CLI's newest window holds 80 of its 100 messages, with 20 earlier), scrolled up so its earlier messages have loaded, opening a board task hides the chat behind the task's conversation instead of removing it: it is invisible, unclickable and out of accessibility, so only the task's transcript and composer are found (the board behind the task is out of accessibility too: its task card isn't found), and typing goes to the task's composer, never the hidden chat's. Going back to the board shows its cards again and the chat at once with the same rendered messages and scroll position, never Loading conversation history, because it was neither rebuilt nor read again. Opening the task doesn't rebuild the covered board as a whole, nor does a task added while it is covered (macOS records no board.built_while_covered), and the board's shortcuts are off as if it were gone: the Done archive's opens no archive, then or on going back; going back shows the added task's card, and fresh CLI task lists include it beside the covering task. Going back tears the task's conversation down once, after the board shows (its composer records disappeared once, and not before). A chat turn that completes while a task is open lands in the chat's history, not the task's (the chat's newest window ends with its reply and the task's history stays empty), and shows in the chat on going back. Fresh CLI task lists still include the board task and exclude the standalone chat. After visits to eight distinct tasks, Enter in the still-mounted chat shows the new prompt and reply without reopening, and history records both. Keeping the chat mounted is Playhouse-owned presentation shared by Claude and Codex, so one representative provider (Claude) covers the case.
test('test_standalone_chat_stays_loaded_behind_open_task', async ({ playhouse }) => {
  test.setTimeout(240_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-chat-behind-task')
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const chatID: string = playhouse.cli('chat', 'open').id
  // Four long pages: more messages than the chat's first history window holds.
  for (const title of ['Fjords', 'Glaciers', 'Harbor', 'Icebergs']) {
    playhouse.cli('conversation', 'send', chatID, '--message', `anchor-page:${title}:24`)
  }
  const taskTitle = 'Covers the loaded chat'
  const taskID: string = playhouse.cli('task', 'create', '--title', taskTitle, '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('primary')).id

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await page.getByTestId('chat-sidebar-button').click()
  const sidebar = chatSidebar(page)
  await expect(sidebar).toBeVisible({ timeout: 10_000 })
  const transcript = chatScroll(page)
  const renderedCount = async () => Number((await chatScrollValue(page)).match(/\d+/)?.[0] ?? 0)
  const chatHistoryReads = () => historyReads(playhouse, chatID)
  await expect.poll(async () => {
    const value = await chatScrollValue(page)
    return value.startsWith('Showing latest ') && await renderedCount() > 0
  }, { timeout: 15_000, message: 'The chat opens on its newest window.' }).toBe(true)
  const firstWindow = await renderedCount()
  // The daemon records the stored window and its full earlier count.
  expect(chatHistoryReads().some(event => String(event.returnedMessageCount) === '80' && String(event.earlierMessageCount) === '20'),
    'The initial window reads the latest 80 of 100 stored messages.').toBe(true)

  // Scrolling up loads the earlier messages: state that only the open view holds.
  const earlyReply = transcript.getByRole('group', { name: 'Fjords reply 3.', exact: true }).first()
  expect(await scrollChatUntilExists(page, earlyReply), "Scrolling up should load the chat's earliest page.").toBe(true)
  await expect.poll(renderedCount, { timeout: 5_000, message: 'The earlier messages join the rendered transcript.' }).toBeGreaterThan(firstWindow)
  const loadedValue = await chatScrollValue(page)
  const chatComposer = chatElement(page, 'message-composer')
  await expect(chatComposer).toBeVisible({ timeout: 5_000 })
  await chatComposer.click()
  const chatFrame = (await box(sidebar))!
  await attachScreenshot(page, CASE, 'Chat scrolled up to its earliest page, composer focused')
  // Marks the mounted chat and board columns, so going back can tell whether they were rebuilt.
  await sidebar.evaluate(element => { (element as any).__playhouseMounted = 'chat' })
  const columns = page.getByTestId('board-columns-scroll-view')
  await columns.evaluate(element => { (element as any).__playhouseMounted = 'board' })
  const historyBeforeOpeningTask = chatHistoryReads()
  expect(historyBeforeOpeningTask.some(event => String(event.beforeMessageProvided) === 'true'), 'Scrolling up read an earlier history page.').toBe(true)

  const card = page.getByTestId(`task-card-${taskID}`)
  await expect(card, 'The task shows on the board beside the chat.').toBeVisible({ timeout: 10_000 })
  // Read the settled position immediately before navigation, relative to the scroll viewport.
  const earlyReplyOffset = (await box(earlyReply))!.y - (await box(transcript))!.y
  await card.click({ position: { x: 24, y: 14 } })
  await expect(page.getByTestId('task-view-title'), 'Opening a task shows its conversation view.').toBeVisible({ timeout: 10_000 })
  await expect(sidebar, 'The hidden chat is out of sight.').toBeHidden({ timeout: 5_000 })
  await expect(page.getByRole('region', { name: 'Standalone chat' }), 'The hidden chat is out of accessibility.').toHaveCount(0)
  await expect(page.getByRole('group', { name: 'Fjords reply 3.', exact: true }), "The hidden chat's messages are out of accessibility too.").toHaveCount(0)
  await expect(page.getByTestId('chat-page-anchors-handle'), 'No control of the hidden chat can be reached.').toBeHidden()
  await expect(page.getByTestId('chat-page-anchors-handle').and(page.getByRole('button'))).toHaveCount(0)
  await expect.poll(async () => [
    await page.getByTestId('conversation-scroll-view').filter({ visible: true }).count(),
    await page.getByTestId('message-composer').filter({ visible: true }).count(),
    await page.getByRole('group', { name: 'Conversation', exact: true }).count(),
    await page.getByRole('textbox', { name: 'Message' }).count()
  ], { timeout: 5_000, message: "Only the task's transcript and composer are found." }).toEqual([1, 1, 1, 1])
  await expect(page.getByRole('button', { name: taskTitle, exact: true }), "The board behind the task is out of accessibility too: its task card isn't found.")
    .toHaveCount(0)
  // The task's composer lies partly under where the chat is drawn, so a click there reaching it
  // shows the hidden chat takes no clicks, and the keyboard the chat had goes to the task.
  const taskComposer = page.getByTestId('message-composer').filter({ visible: true })
  const composerFrame = (await box(taskComposer))!
  const left = Math.max(composerFrame.x, chatFrame.x), right = Math.min(composerFrame.x + composerFrame.width, chatFrame.x + chatFrame.width)
  const top = Math.max(composerFrame.y, chatFrame.y), bottom = Math.min(composerFrame.y + composerFrame.height, chatFrame.y + chatFrame.height)
  expect(right > left && bottom > top,
    `The task's composer lies under the hidden chat: composer=${JSON.stringify(composerFrame)}, chat=${JSON.stringify(chatFrame)}`).toBe(true)
  await page.mouse.click((left + right) / 2, (top + bottom) / 2)
  await page.keyboard.type('Typed into the task.')
  await expect(taskComposer, "Typing reaches the task's composer.").toHaveText(/Typed into the task\./, { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Task open with the chat hidden behind it')

  // The covered board isn't rebuilt while the task is open, even when its tasks change, and its
  // shortcuts are off as if it were gone: the Done archive's doesn't open it, now or on going back.
  const addedID: string = playhouse.cli('task', 'create', '--title', 'Added behind the task', '--prompt', fixtureTaskPrompt,
    '--repo', playhouse.repository('primary')).id
  await page.keyboard.press(`Shift+${cmd}+KeyD`)
  await page.waitForTimeout(2_000)
  await expect(page.getByTestId('done-archive-panel'), "The covered board's Done archive shortcut does nothing.").toHaveCount(0)
  await expect(page.getByTestId('task-conversation'), "The open task's conversation is still mounted.").toHaveCount(1)

  await page.getByTestId('back-to-board-button').click()
  await expect(sidebar, 'Going back shows the chat again.').toBeVisible({ timeout: 5_000 })
  // Read at once: a rebuilt chat would be reading its history, then show only its newest window.
  expect(await chatScrollValue(page), 'The chat shows the same rendered messages, without loading again.').toBe(loadedValue)
  await expect(sidebar.getByTestId('conversation-history-loading'), 'No loading indicator shows in the chat.').toHaveCount(0)
  expect(await sidebar.evaluate(element => (element as any).__playhouseMounted), 'The chat was neither rebuilt nor replaced.').toBe('chat')
  await expect(earlyReply, 'The earlier messages are still rendered.').toBeVisible()
  const restoredReplyOffset = (await box(earlyReply))!.y - (await box(transcript))!.y
  expect(Math.abs(restoredReplyOffset - earlyReplyOffset), 'The chat keeps its scroll position within its viewport.').toBeLessThanOrEqual(2)
  expect(await chatComposer.innerText(), 'No typing reached the hidden chat.').not.toContain('Typed into the task.')
  await expect(card, "Going back shows the board's cards again.").toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId(`task-card-${addedID}`), 'Going back shows the task added while the board was covered.').toBeVisible({ timeout: 5_000 })
  await page.waitForTimeout(1_000)
  await expect(page.getByTestId('done-archive-panel'), "The shortcut pressed while covered didn't open the Done archive behind the task.").toHaveCount(0)
  expect(await columns.evaluate(element => (element as any).__playhouseMounted),
    'Opening a task, and a task added meanwhile, never rebuild the covered board.').toBe('board')
  await expect(page.getByTestId('task-conversation'), "Going back tears the task's conversation down.").toHaveCount(0, { timeout: 15_000 })
  expect(chatHistoryReads().length, 'Switching to a task and back issues no chat history request.').toBe(historyBeforeOpeningTask.length)
  const listed = playhouse.tasks().map(task => task.id)
  expect(listed, 'Fresh CLI task lists include the added task beside the covering task.').toEqual(expect.arrayContaining([taskID, addedID]))
  expect(listed, 'Fresh CLI task lists exclude the standalone chat.').not.toContain(chatID)
  await attachScreenshot(page, CASE, 'Back on the board, the chat as it was left')

  // A chat turn that completes while a task is open shows on going back.
  await card.click({ position: { x: 24, y: 14 } })
  await expect(page.getByTestId('task-view-title')).toBeVisible({ timeout: 10_000 })
  playhouse.cli('conversation', 'send', chatID, '--message', 'anchor-page:Late-tide:1')
  expect(playhouse.cli('conversation', 'history', taskID).messages ?? [], "The chat's reply never lands in the task's history.").toEqual([])
  await page.getByTestId('back-to-board-button').click()
  await expect(sidebar).toBeVisible({ timeout: 5_000 })
  expect(await chatScrollValue(page), 'The chat shows without reading its history again.').not.toBe('Loading conversation history')
  await expect.poll(() => chatScrollValue(page), { timeout: 5_000, message: 'The chat has the reply that completed while it was hidden.' })
    .toMatch(/of 102 messages$/)
  const lateReply = transcript.getByRole('group', { name: 'Late tide reply 1.', exact: true }).first()
  expect(await scrollChatUntilExists(page, lateReply), 'The late reply shows in the chat.').toBe(true)
  const newest = (playhouse.cli('conversation', 'history', chatID).messages as any[]).at(-1)
  expect(newest?.text, "The chat's newest window ends with its reply.").toBe('Late tide reply 1.')
  expect(playhouse.tasks().map(task => task.id)).not.toContain(chatID)
  await attachScreenshot(page, CASE, 'Chat shows the reply that completed behind the task')

  // The original task and seven more fill the recent transcript cache even without the chat.
  for (let i = 1; i <= 7; i++) {
    const id = playhouse.cli('task', 'create', '--title', `Visit ${i}`, '--prompt', fixtureTaskPrompt).id
    await page.getByTestId(`task-card-${id}`).click({ position: { x: 24, y: 14 } })
    await expect(page.getByTestId('task-conversation')).toBeVisible()
    await page.getByTestId('back-to-board-button').click()
    await expect(sidebar).toBeVisible()
  }
  expect(await sidebar.evaluate(element => (element as any).__playhouseMounted)).toBe('chat')
  await chatComposer.click()
  await page.keyboard.type('anchor-page:Still-here:1')
  await page.keyboard.press('Enter')
  await expect(transcript.getByText('Still here reply 1.', { exact: true })).toBeInViewport({ timeout: 30_000 })
  await expect(transcript.getByText('anchor-page:Still-here:1', { exact: true })).toBeInViewport()
  await attachScreenshot(page, CASE, 'Chat after eight task visits and Enter')
})

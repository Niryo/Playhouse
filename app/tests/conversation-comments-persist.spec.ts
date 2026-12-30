import { existsSync, readFileSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { addCommentFromSelection, clickHighlightedText, orangePixels, paintedRanges, selectText, waitForSelectionActionsPill } from './support/comments'
import { expect, test, sizeWindow } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { chatScroll } from './support/chat'
import { openTask, ordinaryMessages, returnToBoard } from './support/transcript'
import { revealInConversation, scrollTranscriptUntilExists } from './support/transcript-history'
import { waitForStableFrame, expectStaysAbsent } from './support/transcript-live'

/**
 * Unsent conversation comments saved with the task draft (PlayhouseUITests+Cases15).
 *
 * Comments are added in the window through the selection pill and the comment popover, as the
 * native case adds them, and the composer's Send delivers them, as the native case sends them.
 */

const CASE = 'test_conversation_persists_unsent_comments'

// case-contract: test_conversation_persists_unsent_comments | Unsent conversation comments are saved with the task draft. Through CLI/XPC, a saved comment list reports its count on a fresh read, malformed input is rejected with invalid_argument and leaves the saved comments unchanged, a later draft save keeps them, appending a list adds only comments not already saved (how a send that ends without delivering its comments returns them without overwriting newer ones), and an empty list clears them, as the composer chip's Discard comments badge does. Saving comments after a sent prompt leaves hasUnsentDraft false, so the sent prompt never returns to the composer as a draft. In the app, comments added to a conversation through the selection pill's Comment popover are saved as they are added and survive switching to another task and back and quitting and relaunching: the composer shows the pending comment count and the highlights are restored. Sending them delivers their source ranges, clears the saved comments, and reopening the task shows no pending comment and no duplicate. Once sent, a comment can no longer be edited (task comments edit reports not_found), and clicking its text reopens it read-only in the comment popover, whose field can still add a new comment there. The comment chip's X badge (Discard comments) discards every unsent comment at once: the chip and their highlights go, the sent comment stays, and pendingCommentCount is 0 on a fresh read. In the app, a comment sent from the composer leaves the chip as soon as it is sent: while the turn carrying it still runs, the chip and its badge are gone and pendingCommentCount is 0, and the comment does not return to the chip when that turn ends. During a live turn Send delivers a pending comment alone or with the draft.
test('test_conversation_persists_unsent_comments', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const claude = playhouse.claudeFixture('claude-fixture-reattach')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = claude
  const executable = playhouse.codexFixture('goal-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const fixtureState = join(playhouse.dataDirectory, 'unsent-comments-fixture-state')
  mkdirSync(fixtureState, { recursive: true })
  playhouse.env.PLAYHOUSE_E2E_FIXTURE_STATE_DIRECTORY = fixtureState
  const parent = useDefaultParent(playhouse)
  let app: ElectronApplication = await playhouse.launch()
  let page: Page = await app.firstWindow()
  const primary = join(parent, 'primary')
  const taskID = playhouse.createTaskFixture('Unsent comments', { roots: [primary] })
  playhouse.createTaskFixture('Other task', { roots: [primary] })
  const record = () => playhouse.cli('task', 'get', taskID)
  const pendingCount = () => record().pendingCommentCount
  const sourceText = 'Comment on these words in a user message.'
  playhouse.cli('conversation', 'send', taskID, '--message', sourceText)
  // The fixture turn and its outcome nudge settle before the message ids are read.
  await expect.poll(() => record().status, { timeout: 60_000, message: 'The source turn should finish before it is commented on.' }).toBe('Waiting Response')
  await openTask(page, 'Unsent comments')
  const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  // The latest turn's final answer: the transcript opens on that turn, and commentary folds into
  // the collapsed Worked for once the turn ends.
  const sourceMessage = ordinaryMessages(messages).filter(message =>
    message.role === 'assistant' && message.phase === 'final_answer' && String(message.text ?? '')).at(-1)
  expect(sourceMessage, 'The source turn should have a reply.').toBeTruthy()
  const sourceID: string = sourceMessage.id
  // Looked up on each use: the relaunch below replaces the window.
  const sourceView = () => page.getByTestId(`assistant-message-${sourceID}`)
  await expect(sourceView()).toBeVisible({ timeout: 10_000 })
  expect(await waitForStableFrame(sourceView()), 'The source message should settle before it is measured.').toBe(true)
  const orangeBefore = await orangePixels(sourceView())
  const selectedText = await selectText(page, sourceView())
  expect(selectedText, 'The reply should expose its selectable text.').not.toBe('')
  await addCommentFromSelection(page, 'Keep this unsent comment')
  await expect.poll(pendingCount, { timeout: 10_000, message: 'An added comment should be saved with the task draft.' }).toBe(1)
  expect(record().hasUnsentDraft, 'A comment must not turn the last sent prompt into a draft.').toBe(false)
  await attachScreenshot(page, CASE, 'Unsent comment added')

  const chip = () => page.getByTestId('pending-comment-count')
  async function expectCommentRestored(context: string) {
    await expect(sourceView(), `The source message should render ${context}.`).toBeVisible({ timeout: 10_000 })
    await expect(chip(), `The composer should show the restored pending comment ${context}.`).toContainText('1 comment', { timeout: 10_000 })
    expect(await waitForStableFrame(sourceView())).toBe(true)
    await expect.poll(async () => (await paintedRanges(sourceView())).comments, { timeout: 5_000, message: `The restored comment should be painted ${context}.` }).toBe(1)
    expect(await orangePixels(sourceView()), `The restored comment should highlight its text ${context}.`).toBeGreaterThan(orangeBefore + 5)
    await expect(page.getByTestId('send-message-button'), `A restored comment should be sendable ${context}.`).toBeEnabled({ timeout: 5_000 })
    await expect(page.getByTestId('message-composer'), `The sent prompt must not return to the composer ${context}.`).toHaveText('')
  }

  await returnToBoard(page)
  await openTask(page, 'Other task')
  await expectStaysAbsent(chip(), 2_000, 'Another task should not show these comments.')
  await returnToBoard(page)
  await openTask(page, 'Unsent comments')
  await expectCommentRestored('after switching tasks')
  await attachScreenshot(page, CASE, 'Unsent comment restored after switching tasks')

  await app.close()
  app = await playhouse.launch()
  page = await app.firstWindow()
  await openTask(page, 'Unsent comments')
  await expectCommentRestored('after relaunching')
  await attachScreenshot(page, CASE, 'Unsent comment restored after relaunch')

  await page.getByTestId('send-message-button').click()
  await expect.poll(() => record().status === 'Waiting Response' && ordinaryMessages(playhouse.cli('conversation', 'history', taskID).messages)
    .some((message: any) => message.role === 'user' && String(message.text ?? '').includes('Keep this unsent comment')), {
    timeout: 60_000, message: 'The restored comment should be sent and its turn should finish.'
  }).toBe(true)
  const sentMessages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const sentPrompt: string = ordinaryMessages(sentMessages).filter((message: any) => message.role === 'user').at(-1).text
  expect(sentPrompt.includes(`"messageId":"${sourceID}"`), 'The restored comment should keep its source message.').toBe(true)
  expect(sentPrompt.includes('"startOffset":0') && sentPrompt.includes(`"text":"${selectedText.split('/')[0]}`),
    'The restored comment should keep its source range and quoted text.').toBe(true)
  expect(sentPrompt.split('Keep this unsent comment').length - 1, 'The comment should be sent once.').toBe(1)
  await expect.poll(pendingCount, { timeout: 10_000, message: 'Sending should clear the saved comments.' }).toBe(0)
  await expect(chip(), 'No pending comment should remain after sending.').toHaveCount(0, { timeout: 10_000 })
  // The sent comment stays orange; clicking it reopens it read-only in the comment popover,
  // whose field still adds a new comment.
  expect(await scrollTranscriptUntilExists(page, sourceView())).toBe(true)
  expect(await waitForStableFrame(sourceView())).toBe(true)
  async function openSentCommentPopover() {
    await clickHighlightedText(page, sourceView())
    const popover = page.getByTestId('comment-popover')
    await expect(popover, "Clicking a sent comment's text should open its comment popover.").toBeVisible({ timeout: 8_000 })
    await expect(page.getByTestId('side-chat-bubble'), 'Text with only a comment opens no side chat bubble.').toHaveCount(0)
    return popover
  }
  const sentPopover = await openSentCommentPopover()
  const sentComment = page.getByTestId('sent-comment-text')
  await expect(sentComment, 'A sent comment should show in the reopened popover.').toBeVisible({ timeout: 5_000 })
  await expect(sentComment).toContainText('Keep this unsent comment')
  const sentField = page.getByTestId('comment-input-field')
  await expect(sentField, "Another comment can still be added on a sent comment's text.").toBeVisible({ timeout: 5_000 })
  await expect(sentField, 'The field beside a sent comment adds a new one.').toHaveAttribute('placeholder', 'Add an optional comment…')
  expect(await sentField.inputValue(), "A sent comment can't be edited.").not.toContain('Keep this unsent comment')
  await expect(page.getByTestId('add-comment-button')).toHaveAttribute('aria-label', 'Add comment')
  await expect(page.getByTestId('discard-comment-button'), "A sent comment can't be discarded.").toHaveCount(0)
  await attachElementScreenshot(sentPopover, CASE, 'Sent comment reopened read-only in the comment popover')
  await page.keyboard.press('Escape')
  await expect(sentPopover).toHaveCount(0, { timeout: 5_000 })
  await expect(chip(), 'Reopening a sent comment adds no pending comment.').toHaveCount(0)

  // A new comment on the sent text and one on the latest reply are discarded together by the
  // X badge on the composer's comment chip.
  await openSentCommentPopover()
  await sentField.click()
  await sentField.pressSequentially('A second look')
  await page.keyboard.press('Enter')
  await expect(page.getByTestId('comment-popover'), 'Return should add the new comment.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(pendingCount, { timeout: 10_000, message: 'A comment added beside a sent one should be saved as unsent.' }).toBe(1)
  // The reply to the send that carried the comment: later recovery turns may add replies that
  // aren't rendered as ordinary assistant messages.
  const latestMessages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const commentSendIndex = latestMessages.map(message => message.role === 'user' && String(message.text ?? '').includes('<response-comments>'))
    .lastIndexOf(true)
  expect(commentSendIndex, 'The sent comment should be in the history.').toBeGreaterThanOrEqual(0)
  const latestReply = latestMessages.slice(commentSendIndex + 1).find(message =>
    message.role === 'assistant' && message.phase === 'final_answer' && String(message.text ?? ''))
  expect(latestReply, 'The comment send should produce a new reply.').toBeTruthy()
  const latestReplyView = () => page.getByTestId(`assistant-message-${latestReply.id}`)
  // The reply may sit outside the visible transcript, above a later reply to Playhouse's outcome reminder.
  expect(await scrollTranscriptUntilExists(page, latestReplyView())).toBe(true)
  expect(await revealInConversation(page, latestReplyView()), 'The latest reply should scroll into view.').toBe(true)
  expect(await waitForStableFrame(latestReplyView())).toBe(true)
  const latestOrangeBefore = await orangePixels(latestReplyView())
  await selectText(page, latestReplyView())
  await addCommentFromSelection(page, 'And this reply')
  await expect(chip(), 'The composer should count both unsent comments.').toContainText('2 comments', { timeout: 10_000 })
  await expect.poll(pendingCount, { timeout: 10_000 }).toBe(2)
  await expect.poll(() => orangePixels(latestReplyView()), { timeout: 5_000, message: 'The new comment should highlight the latest reply.' })
    .toBeGreaterThan(latestOrangeBefore + 5)
  const discardAll = page.getByTestId('discard-pending-comments-button')
  await expect(discardAll, 'The comment chip should carry an X badge.').toBeVisible({ timeout: 5_000 })
  await expect(discardAll).toHaveAttribute('aria-label', 'Discard comments')
  await attachScreenshot(page, CASE, 'Comment chip with its Discard comments badge')
  await attachElementScreenshot(chip(), CASE, 'Two unsent comments in the composer chip')
  await discardAll.click()
  await expect(chip(), 'Discarding all comments should remove the chip.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(pendingCount, { timeout: 10_000, message: 'Discarding all comments should clear the saved comments.' }).toBe(0)
  await expect.poll(async () => (await paintedRanges(latestReplyView())).comments, { timeout: 5_000 }).toBe(0)
  await expect.poll(() => orangePixels(latestReplyView()), { timeout: 5_000, message: "A discarded comment's highlight should go." })
    .toBeLessThanOrEqual(latestOrangeBefore + 5)
  await expect(page.getByTestId('send-message-button'), 'No comment is left to send.').toBeDisabled()
  await attachScreenshot(page, CASE, 'Unsent comments discarded from the chip badge')
  // The sent comment is not unsent, so it stays.
  await openSentCommentPopover()
  await expect(page.getByTestId('sent-comment-text'), 'Discarding unsent comments keeps the sent one.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId('discard-comment-button'), 'The discarded unsent comment should not reopen.').toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('comment-popover')).toHaveCount(0, { timeout: 5_000 })

  // A sent comment leaves the composer chip as soon as it is sent, while its reply still runs.
  const reviewPrompt = page.locator('[data-testid^="user-message-"][aria-label="Review the highlighted text."]')
  const holdMarker = executable + '.hold-release', turnActive = executable + '.turn-active', turnRelease = executable + '.turn-release'
  for (const marker of [turnActive, turnRelease]) rmSync(marker, { force: true })
  try {
    expect(await revealInConversation(page, latestReplyView())).toBe(true)
    expect(await waitForStableFrame(latestReplyView())).toBe(true)
    await selectText(page, latestReplyView())
    await addCommentFromSelection(page, 'Sent while the reply runs')
    await expect(chip()).toContainText('1 comment', { timeout: 10_000 })
    await expect.poll(pendingCount, { timeout: 10_000 }).toBe(1)
    const editor = page.getByTestId('message-composer')
    await editor.click()
    await page.keyboard.insertText('Review the highlighted text.')
    await expect(editor).toHaveAttribute('data-accessibility-value', 'Review the highlighted text.')
    writeFileSync(holdMarker, 'hold\n')
    await page.getByTestId('send-message-button').click()
    await expect.poll(() => existsSync(turnActive), { timeout: 30_000, message: 'The turn carrying the comment should be running.' }).toBe(true)
    // Later turns, such as Playhouse's outcome reminder, are not held.
    rmSync(holdMarker, { force: true })
    await expect(chip(), 'A sent comment should leave the composer chip while its reply runs.').toHaveCount(0, { timeout: 5_000 })
    await expect(page.getByTestId('discard-pending-comments-button')).toHaveCount(0)
    expect(pendingCount(), 'A comment the running turn carries is not saved as unsent.').toBe(0)
    expect(existsSync(turnActive), 'The reply should still be running.').toBe(true)
    expect(record().status).toBe('In Progress')
    await expect(page.getByTestId('conversation-history')).not.toContainText(/playhouse-comment-context|response-comments|The following JSON contains comments/)
    await expect(reviewPrompt).toBeVisible()
    await attachScreenshot(page, CASE, 'Sent comment gone from the composer while its reply runs')
    writeFileSync(turnRelease, 'release\n')
    await expect.poll(() => record().status, { timeout: 60_000, message: 'The held turn should finish once released.' }).toBe('Waiting Response')
    await expect(page.getByTestId('conversation-history')).not.toContainText(/playhouse-comment-context|response-comments|The following JSON contains comments/)
    await expect(reviewPrompt).toBeVisible()
    expect(await revealInConversation(page, reviewPrompt)).toBe(true)
    await attachScreenshot(page, CASE, 'Codex sent comment settled')
    await expectStaysAbsent(chip(), 2_000, 'The sent comment should not return to the chip when its turn ends.')
  } finally {
    for (const marker of [holdMarker, turnActive, turnRelease]) rmSync(marker, { force: true })
  }

  await returnToBoard(page)
  await openTask(page, 'Unsent comments')
  await expect(reviewPrompt).toBeVisible()
  expect(await revealInConversation(page, reviewPrompt)).toBe(true)
  await attachScreenshot(page, CASE, 'Codex sent comment reopened')
  await returnToBoard(page)
  // The standalone chat stays open on the board under the task.
  await page.getByTestId('chat-sidebar-button').click()
  await expect(page.getByTestId('chat-sidebar-button')).toHaveAttribute('data-accessibility-value', 'Shown')
  await expect(chatScroll(page), 'The chat shows its own transcript.').toBeVisible({ timeout: 15_000 })
  await openTask(page, 'Unsent comments')
  expect(await scrollTranscriptUntilExists(page, sourceView())).toBe(true)
  await expectStaysAbsent(chip(), 3_000, 'Reopening after the send should show no stale pending comment.')
  expect(pendingCount()).toBe(0)
  await expect(page.getByTestId('conversation-history')).not.toContainText(/playhouse-comment-context|response-comments|The following JSON contains comments/)
  await attachScreenshot(page, CASE, 'Sent comment reopened without a pending duplicate')
  // Selecting the task's text opens its own pill, and none in the chat below it.
  await selectText(page, latestReplyView())
  await waitForSelectionActionsPill(page)

  // Deliver the same envelope through Claude's file-backed stream. Keep its turn
  // open until the window has shown the submitted prompt, then read stored history.
  await page.keyboard.press('Escape')
  await returnToBoard(page)
  await page.getByTestId('chat-sidebar-button').click()
  await expect(page.getByTestId('chat-sidebar')).toHaveCount(0)
  await sizeWindow(app, page, [1280, 820])
  const raw = playhouse.cli('conversation', 'history', taskID).messages.find((row: any) => row.text?.startsWith('Review the highlighted text.')).text
  expect(raw).toContain('<response-comments>')
  const claudeID = playhouse.cli('task', 'create', '--title', 'Claude comment', '--prompt', raw, '--root', primary, '--provider', 'claude').id
  await openTask(page, 'Claude comment')
  const sent = page.locator('[data-testid^="user-message-"][aria-label="Review the highlighted text."]')
  await page.getByTestId('task-conversation').getByTestId('send-message-button').click()
  try {
    await expect.poll(() => existsSync(claude + '.reattach-ready'), { timeout: 20_000 }).toBe(true)
    await expect(sent).toBeVisible()
    await expect(sent).not.toContainText('response-comments')
    await attachScreenshot(page, CASE, 'Claude sent comment running')
    const reply = page.locator('[data-testid^="assistant-message-"]').filter({ hasText: 'Before restart.' }).first()
    for (const draft of ['', 'Include this draft']) {
      await expect(page.getByTestId('task-conversation').getByTestId('pause-response-button')).toBeVisible()
      await selectText(page, reply, draft ? 'restart' : 'Before')
      const comment = draft ? 'Second live comment' : 'First live comment'
      await addCommentFromSelection(page, comment)
      const send = page.getByTestId('task-conversation').getByTestId('send-message-button')
      await expect(send).toBeEnabled()
      if (draft) {
        await page.getByTestId('task-conversation').getByTestId('message-composer').click()
        await page.keyboard.insertText(draft)
      }
      await attachScreenshot(page, CASE, draft ? 'Live comment with draft' : 'Live comment without draft')
      await send.click()
      await expect.poll(() => existsSync(claude + '.reattach-steers') &&
        readFileSync(claude + '.reattach-steers', 'utf8').split('\n').filter(line =>
          line.includes(comment) && line.includes(draft)).length, { timeout: 15000 }).toBe(1)
      await expect.poll(() => playhouse.cli('task', 'get', claudeID).pendingCommentCount).toBe(0)
    }
  } finally { writeFileSync(claude + '.reattach-release', '') }
  await expect.poll(() => playhouse.cli('task', 'get', claudeID).status, { timeout: 30_000 }).toBe('Waiting Response')
  await expect(sent).toBeVisible()
  await attachScreenshot(page, CASE, 'Claude sent comment settled')
  await returnToBoard(page)
  await openTask(page, 'Claude comment')
  await expect(sent).toBeVisible()
  await expect(sent).not.toContainText('response-comments')
  await attachScreenshot(page, CASE, 'Claude sent comment reopened')
})

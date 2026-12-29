import { expectChatControls } from './support/sideChats'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import {
  addCommentFromSelection, clickHighlightedText, orangePixels, paintedRanges, purplePixels, selectText, sendSideChatMessage,
  waitForSelectionActionsPill
} from './support/comments'
import { expect, test } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { openTask, ordinaryMessages } from './support/transcript'
import { scrollTranscriptUntilExists } from './support/transcript-history'
import { waitForStableFrame } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'

/**
 * Clicking commented or side-chatted conversation text reopens what it holds (PlayhouseUITests+Cases15).
 *
 * Every step is the native one: the side chat is asked and answered in its bubble, comments are
 * added through the selection pill, and both reopen from their highlighted text. Highlights are
 * painted as text color (the CSS Custom Highlight API), so each message's painted ranges are read
 * from its data-comment-ranges and data-side-chat-ranges, and the colors are sampled from its
 * screenshot as the native case samples them.
 */

const CASE = 'test_side_chat_and_comment_reopen_from_highlighted_text'

// case-contract: test_side_chat_and_comment_reopen_from_highlighted_text | Clicking commented or side-chatted conversation text, without selecting any, reopens what it holds: text with only a comment opens its comment popover, text with only a side chat opens its side chat bubble, and text with both shows the Comment and Side chat pill to choose between them. A side chat opened on a selection is saved on the task with its source range, selected text, provider conversation, model and every answered exchange; closing its bubble keeps it, its text renders purple while no comment covers it and orange once a comment does, and reopening it shows its history and continues the same forked conversation, so its next answer is saved after the earlier ones. A comment is added on side-chatted text by selecting it and choosing the pill's Comment. An unsent comment opens in the comment popover prefilled to edit, with a Save comment button that stays disabled until the text changes and a Discard comment button: saving changed text keeps the comment with the new text, Escape closes it unchanged, Discard deletes only that comment, leaving the side chat and its purple text, and saving it emptied deletes it. Through CLI/XPC, conversation side-chats lists the saved side chats, a side chat's source must name a message and a non-empty range, task comments edit changes an unsent comment's text, empty text deletes it (as Discard does) leaving the other comments, and an unknown comment is not_found. Edits and side chats survive a fresh read and relaunching the app.
test('test_side_chat_and_comment_reopen_from_highlighted_text', async ({ playhouse }) => {
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-side-chat')
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const parent = useDefaultParent(playhouse)
  let app = await playhouse.launch()
  let page: Page = await app.firstWindow()
  const title = 'Reopen side chat'

  // openSideChatOnReply: the task's first turn, then all of its reply selected and its pill's Side chat.
  const taskID = playhouse.createTaskFixture(title, { roots: [join(parent, 'primary')] })
  playhouse.cli('conversation', 'send', taskID, '--message', 'Explain the design of the parser.')
  const history: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const replyID: string = ordinaryMessages(history).filter(message => message.role === 'assistant').at(-1).id
  await openTask(page, title)
  // Looked up on each use: the relaunch below replaces the window.
  const reply = () => page.getByTestId(`assistant-message-${replyID}`)
  const bubble = () => page.getByTestId('side-chat-bubble')
  const popover = () => page.getByTestId('comment-popover')
  const chip = () => page.getByTestId('pending-comment-count')
  const pendingCount = () => playhouse.cli('task', 'get', taskID).pendingCommentCount
  const savedSideChats = (): any[] => playhouse.cli('conversation', 'side-chats', taskID)
  await expect(reply(), "The task's reply should be visible.").toBeVisible({ timeout: 10_000 })
  expect(await waitForStableFrame(reply()), 'The reply should settle before its text is selected.').toBe(true)
  const orangeBefore = await orangePixels(reply())
  const purpleBefore = await purplePixels(reply())
  await selectText(page, reply())
  // The pill offers Comment beside Side chat; its Side chat half opens the bubble.
  const openingPill = await waitForSelectionActionsPill(page)
  await attachScreenshot(page, CASE, 'Comment and Side chat pill above the selected reply')
  await openingPill.sideChat.click()
  await expect(bubble(), "The pill's Side chat should open the bubble.").toBeVisible({ timeout: 8_000 })
  await expect(openingPill.pill, 'Opening the bubble hides the pill.').toHaveCount(0)

  await sendSideChatMessage(page, 'What does this mean?', 1, 'Side chat about')
  await page.keyboard.press('Escape')
  await expect(bubble(), 'Escape should close the side chat bubble.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(async () => (await paintedRanges(reply())).chats, { timeout: 5_000 }).toBe(1)
  await expect.poll(() => purplePixels(reply()), { timeout: 5_000, message: 'With its bubble closed, a side chat without a comment should color its text purple.' })
    .toBeGreaterThan(purpleBefore + 5)
  const saved = savedSideChats()[0]
  expect(saved, 'Closing the bubble should keep its side chat saved.').toBeTruthy()
  expect(saved.messages.length).toBe(2)
  expect(saved.source?.messageID, 'The side chat should save where its text is.').toBe(replyID)

  // The side chat's text is purple, and clicking it, with only a side chat, reopens the bubble
  // with its history and no comment UI.
  await clickHighlightedText(page, reply())
  await expect(bubble(), 'Clicking text with only a side chat should reopen its bubble.').toBeVisible({ timeout: 8_000 })
  await expect(popover(), 'Text with only a side chat opens no comment popover.').toHaveCount(0)
  expect(await purplePixels(reply()), 'A side chat without a comment should color its text purple.').toBeGreaterThan(purpleBefore + 5)
  expect((await paintedRanges(reply())).comments).toBe(0)
  expect(await orangePixels(reply()), 'Side-chatted text without a comment is not orange.').toBeLessThan(orangeBefore + 5)
  await expect(page.getByTestId('side-chat-user-message-0'), 'The reopened bubble should show the saved question.').toHaveText('What does this mean?')
  await expect(page.getByTestId('side-chat-assistant-message-1'), 'The reopened bubble should show the saved answer.').toContainText('Side chat about')
  await expect(bubble().getByTestId('add-comment-button'), 'The side chat bubble has no comment UI.').toHaveCount(0)
  await expectChatControls(page)
  await attachScreenshot(page, CASE, 'Side chat reopened from its purple text')
  await sendSideChatMessage(page, 'And then?', 3, 'Side chat follow-up 2 on')
  await page.keyboard.press('Escape')
  await expect(bubble()).toHaveCount(0, { timeout: 5_000 })

  // Selecting the same text by dragging across it (a click would reopen the bubble) shows the
  // pill, whose Comment adds a comment on the side-chatted text, turning it orange.
  expect(await waitForStableFrame(reply())).toBe(true)
  await selectText(page, reply(), undefined, { drag: true })
  await addCommentFromSelection(page, 'Explain the parser here')
  await expect.poll(pendingCount, { timeout: 10_000 }).toBe(1)
  await expect.poll(async () => (await paintedRanges(reply())).comments, { timeout: 5_000 }).toBe(1)
  await expect.poll(() => orangePixels(reply()), { timeout: 5_000, message: 'Text with both a comment and a side chat should be orange.' })
    .toBeGreaterThan(orangeBefore + 5)
  expect(await purplePixels(reply()), "The comment's orange should cover the side chat's purple.").toBeLessThan(purpleBefore + 5)
  await attachElementScreenshot(reply(), CASE, 'Commented side chat text renders orange')

  // Text holding both shows the pill on click; its Comment opens the unsent comment to edit.
  async function clickBothAndChoose(choice: 'Comment' | 'Side chat', context: string) {
    await clickHighlightedText(page, reply())
    const pill = await waitForSelectionActionsPill(page)
    await page.waitForTimeout(500)
    await expect(bubble(), `Text with a comment and a side chat opens nothing until a pill action is chosen ${context}.`).toHaveCount(0)
    await expect(popover(), `Text with a comment and a side chat opens nothing until a pill action is chosen ${context}.`).toHaveCount(0)
    await (choice === 'Comment' ? pill.comment : pill.sideChat).click()
  }
  await clickHighlightedText(page, reply())
  await waitForSelectionActionsPill(page)
  await page.waitForTimeout(500)
  await expect(bubble(), 'Text with a comment and a side chat shows the pill instead of the bubble.').toHaveCount(0)
  await expect(popover(), 'Text with a comment and a side chat shows the pill instead of the popover.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'Comment and Side chat pill on text holding both')
  await (await waitForSelectionActionsPill(page)).comment.click()
  // Functions, so they find the window that is open after relaunching.
  const commentField = () => page.getByTestId('comment-input-field')
  const saveComment = () => page.getByTestId('add-comment-button')
  const discardComment = () => page.getByTestId('discard-comment-button')
  await expect(popover(), "The pill's Comment should open the comment popover.").toBeVisible({ timeout: 8_000 })
  await expect(commentField()).toBeVisible({ timeout: 5_000 })
  await expect(commentField(), 'The unsent comment should open prefilled to edit.').toHaveValue('Explain the parser here')
  await expect(commentField()).toHaveAttribute('placeholder', 'Empty, saving deletes the comment')
  await expect(saveComment()).toHaveAttribute('aria-label', 'Save comment')
  await expect(saveComment(), 'An unchanged comment has nothing to save.').toBeDisabled()
  await expect(discardComment(), 'An unsent comment can be discarded from its popover.').toBeVisible()
  await expect(discardComment()).toHaveAttribute('aria-label', 'Discard comment')
  await expect(page.getByTestId('sent-comment-text'), 'An unsent comment is not shown as sent.').toHaveCount(0)
  await attachElementScreenshot(popover(), CASE, 'Unsent comment reopened to edit with Save and Discard')
  await commentField().click()
  await commentField().press('ControlOrMeta+a')
  await commentField().pressSequentially('Explain it again')
  await expect(saveComment(), 'A changed comment can be saved.').toBeEnabled()
  await attachElementScreenshot(popover(), CASE, 'Comment edited in the comment popover')
  await saveComment().click()
  await expect(popover(), 'Saving the comment should close the popover.').toHaveCount(0, { timeout: 5_000 })
  await expect(chip(), 'Editing keeps the one comment.').toContainText('1 comment')
  // The pill's Side chat opens the bubble with the side chat's history and no comment UI.
  await clickBothAndChoose('Side chat', 'before choosing Side chat')
  await expect(bubble(), "The pill's Side chat should reopen the bubble.").toBeVisible({ timeout: 8_000 })
  await expect(page.getByTestId('side-chat-assistant-message-3'), 'The side chat history should reopen.').toContainText('Side chat follow-up 2 on')
  await expect(bubble().getByTestId('add-comment-button')).toHaveCount(0)
  await page.keyboard.press('Escape')
  await expect(bubble()).toHaveCount(0, { timeout: 5_000 })

  // The edit and the side chat survive relaunching.
  await page.waitForTimeout(1_000)
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, title)
  expect(await scrollTranscriptUntilExists(page, reply())).toBe(true)
  expect(await waitForStableFrame(reply())).toBe(true)
  // The saved side chats load beside the transcript; the pill opens with what is loaded.
  await page.waitForTimeout(1_000)
  await clickBothAndChoose('Comment', 'after relaunching')
  await expect(popover(), 'Commented text should reopen its popover after relaunching.').toBeVisible({ timeout: 8_000 })
  await expect(commentField()).toBeVisible({ timeout: 5_000 })
  await expect(commentField(), 'The edited comment should be saved.').toHaveValue('Explain it again')
  await page.keyboard.press('Escape')
  await expect(popover(), 'Escape should close the popover without changes.').toHaveCount(0, { timeout: 5_000 })
  await expect(chip(), 'Escape keeps the comment.').toContainText('1 comment')
  await clickBothAndChoose('Side chat', 'after relaunching')
  await expect(bubble()).toBeVisible({ timeout: 8_000 })
  await expect(page.getByTestId('side-chat-assistant-message-3'), 'The side chat history should survive relaunching.').toBeVisible({ timeout: 5_000 })
  await expectChatControls(page)
  await attachScreenshot(page, CASE, 'Side chat reopened from the pill after relaunching')
  await page.keyboard.press('Escape')
  await expect(bubble()).toHaveCount(0, { timeout: 5_000 })

  // Discard deletes the comment; the side chat stays, purple again.
  await clickBothAndChoose('Comment', 'before discarding')
  await expect(discardComment()).toBeVisible({ timeout: 8_000 })
  await discardComment().click()
  await expect(popover(), 'Discarding the comment should close the popover.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(pendingCount, { timeout: 10_000, message: 'Discard should delete the comment.' }).toBe(0)
  await expect(chip(), 'No pending comment should remain.').toHaveCount(0)
  await expect.poll(async () => (await paintedRanges(reply())).comments, { timeout: 5_000 }).toBe(0)
  await expect.poll(() => purplePixels(reply()), { timeout: 5_000, message: "Discarding the comment should leave the side chat's purple text." })
    .toBeGreaterThan(purpleBefore + 5)
  expect(await orangePixels(reply())).toBeLessThan(orangeBefore + 5)
  await attachElementScreenshot(reply(), CASE, 'Discarded comment leaves the side chat purple')
  await clickHighlightedText(page, reply())
  await expect(bubble(), 'With only its side chat left, clicking the text opens the bubble directly.').toBeVisible({ timeout: 8_000 })
  await expect(page.getByTestId('side-chat-user-message-2'), 'The side chat should still reopen with its history.').toHaveText('And then?')
  expect(savedSideChats()[0]?.messages.length).toBe(4)
  await page.keyboard.press('Escape')
  await expect(bubble()).toHaveCount(0, { timeout: 5_000 })

  // Text with only a comment opens its popover on click; saving it emptied deletes it.
  const questionID: string = ordinaryMessages(history).find(message => message.role === 'user').id
  const question = (): Locator => page.getByTestId(`user-message-${questionID}`)
  expect(await scrollTranscriptUntilExists(page, question())).toBe(true)
  expect(await waitForStableFrame(question())).toBe(true)
  await selectText(page, question())
  await addCommentFromSelection(page, 'Clarify the question')
  await expect.poll(pendingCount, { timeout: 10_000 }).toBe(1)
  await clickHighlightedText(page, question())
  await expect(popover(), 'Clicking text with only a comment should open its popover.').toBeVisible({ timeout: 8_000 })
  await expect(bubble(), 'Text with only a comment opens no side chat bubble.').toHaveCount(0)
  await expect(commentField()).toHaveValue('Clarify the question')
  await commentField().click()
  await commentField().press('ControlOrMeta+a')
  await commentField().press('Delete')
  await expect(saveComment(), 'An emptied comment can be saved to delete it.').toBeEnabled()
  await page.keyboard.press('Enter')
  await expect(popover(), 'Saving an empty comment should close the popover.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(pendingCount, { timeout: 10_000, message: 'Saving an empty comment should delete it.' }).toBe(0)
  await expect(chip(), 'No pending comment should remain.').toHaveCount(0)
})

import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { openTask } from './support/transcript'
import { revealInConversation, scrollTranscriptUntilExists } from './support/transcript-history'

/**
 * A reply's Copy message button (ConversationMessageRendering's assistant header). The turns are
 * sent with the CLI, as the native case sends them; the pasteboard is Electron's clipboard.
 */

const CASE = 'test_assistant_reply_copy_message_copies_full_markdown'

// case-contract: test_assistant_reply_copy_message_copies_full_markdown | A reply whose Markdown holds a heading, bold text, a list, a pipe table and a fenced code block, which render as separate views a text selection cannot span, shows a Copy message button in its header only while the pointer is over that reply, its header or its body such as the table: with the reply still on screen, moving the pointer off it hides the button and hovering it reveals the button again. Clicking it places the reply's exact Markdown source on the pasteboard, table pipes, code fence and bold markers included, replacing what was there, and the button confirms the copy as Copied before returning to its resting state; the next reply's button copies only its own text. CLI/XPC history returns the same exact Markdown text for each reply, after a fresh read. Every provider's final reply renders through the one shared assistant reply view that holds the button and copies the message's stored text, so one representative provider (Codex) covers the case.
test('test_assistant_reply_copy_message_copies_full_markdown', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('success')
  const parent = useDefaultParent(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const taskID = playhouse.createTaskFixture('Copy message', { roots: [join(parent, 'primary')] })
  const markdownReply = '## Release summary\n\nThe **build** passed on every target.\n\n- Shipped the copy action\n- Kept the table intact\n\n| Target | Result |\n| --- | :---: |\n| macOS | Passed |\n| Daemon | Passed |\n\n```swift\nprint("copied")\n```\n\nThat is everything in this reply.'
  const followUpReply = 'Answers received: Blue / fixture-secret.'
  playhouse.cli('conversation', 'send', taskID, '--message', 'Copy message fixture input.')
  playhouse.cli('conversation', 'send', taskID, '--message', 'Copy message follow-up.')
  const replies = (playhouse.cli('conversation', 'history', taskID).messages as any[])
    .filter(message => message.role === 'assistant' && message.phase === 'final_answer')
  const markdownID: string | undefined = replies.find(message => message.text === markdownReply)?.id
  expect(markdownID, `History should hold the reply's exact Markdown: ${JSON.stringify(replies)}`).toBeTruthy()
  const followUpID: string | undefined = replies.find(message => message.text === followUpReply)?.id
  expect(followUpID).toBeTruthy()

  await openTask(page, 'Copy message')
  const markdownHeader = page.getByTestId(`assistant-provider-${markdownID}`)
  const followUpHeader = page.getByTestId(`assistant-provider-${followUpID}`)
  const markdownCopy = page.getByTestId(`assistant-copy-message-${markdownID}`)
  const followUpCopy = page.getByTestId(`assistant-copy-message-${followUpID}`)
  // The transcript opens at its latest turn, and earlier rows render only near the viewport.
  expect(await scrollTranscriptUntilExists(page, page.getByTestId(`assistant-message-${markdownID}`)), 'The Markdown reply should render.').toBe(true)
  const markdownTable = page.getByTestId(`assistant-message-${markdownID}`).locator('[data-testid^="assistant-markdown-table-"]').first()
  await expect(markdownTable, 'The reply\'s table renders as its own grid, apart from the prose a selection covers.').toBeAttached({ timeout: 5_000 })

  const composer = page.getByTestId('message-composer')
  // Hiding is checked on the same reply while it is on screen.
  expect(await scrollTranscriptUntilExists(page, followUpHeader)).toBe(true)
  expect(await revealInConversation(page, followUpHeader)).toBe(true)
  await composer.hover()
  await expect(followUpCopy, 'A reply the pointer is not over hides its Copy message button.').toHaveCount(0, { timeout: 5_000 })
  await expect(followUpHeader, 'The follow-up reply stays on screen while its button is hidden.').toBeVisible()
  await attachScreenshot(page, CASE, 'Settled reply without hover')
  await followUpHeader.hover()
  await expect(followUpCopy, 'Hovering a reply should reveal its Copy message button.').toBeVisible({ timeout: 5_000 })
  await composer.hover()
  await expect(followUpCopy, 'Leaving the reply hides its button again.').toHaveCount(0, { timeout: 5_000 })

  expect(await scrollTranscriptUntilExists(page, markdownHeader)).toBe(true)
  expect(await revealInConversation(page, markdownHeader)).toBe(true)
  expect(await revealInConversation(page, markdownTable)).toBe(true)
  await composer.hover()
  await expect(markdownCopy, 'The Markdown reply hides its button while the pointer is elsewhere.').toHaveCount(0, { timeout: 5_000 })
  await expect(markdownHeader, 'The Markdown reply stays on screen while its button is hidden.').toBeVisible()
  await expect(markdownTable).toBeVisible()
  // The body, not just the header: the pointer usually rests on the reply's text or table.
  await markdownTable.hover()
  await expect(markdownCopy, "Hovering the Markdown reply's table should reveal its Copy message button.").toBeVisible({ timeout: 5_000 })
  await expect(markdownCopy).toHaveAttribute('aria-label', 'Copy message')
  await attachScreenshot(page, CASE, 'Copy message button revealed on hover')
  await attachElementScreenshot(page.getByTestId(`assistant-message-${markdownID}`).locator('xpath=../..'), CASE, 'Copy message button close-up')

  await app.evaluate(({ clipboard }) => clipboard.writeText('Earlier clipboard text'))
  await markdownCopy.click()
  await expect(markdownCopy, 'The button should confirm the copy.').toHaveAttribute('data-accessibility-value', 'Copied')
  await attachElementScreenshot(page.getByTestId(`assistant-message-${markdownID}`).locator('xpath=../..'), CASE, 'Copy message confirms the copy')
  await attachScreenshot(page, CASE, 'Copy message after the copy')
  await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText()),
    { message: "Copy message should place the reply's exact Markdown, table pipes and code fence included, on the pasteboard." }).toBe(markdownReply)
  await expect.poll(async () => await markdownCopy.count() ? await markdownCopy.getAttribute('data-accessibility-value') : null,
    { timeout: 5_000, message: 'The confirmation should return to the resting button.' }).not.toBe('Copied')

  expect(await scrollTranscriptUntilExists(page, followUpHeader)).toBe(true)
  expect(await revealInConversation(page, followUpHeader)).toBe(true)
  await followUpHeader.hover()
  await expect(followUpCopy).toBeVisible({ timeout: 5_000 })
  await followUpCopy.click()
  await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText()), { message: "Each reply's button copies only its own text." }).toBe(followUpReply)
})

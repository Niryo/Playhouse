import { expectChatControls } from './support/sideChats'
import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { clickHighlightedText, openSideChatOnReply, purplePixelCount, sendSideChatMessage, sideChatRanges } from './support/sideChats'
import { openTask } from './support/transcript'
import { scrollTranscriptUntilExists } from './support/transcript-history'
import { waitForStableFrame } from './support/transcript-live'

/**
 * A side chat that keeps answering after its bubble closes (CommentState's runs). The Claude
 * fixture holds a question naming `hold-side-chat` until the test releases it. As the native case,
 * the task's first turn runs through the CLI and the side chat is driven in the window. The purple
 * text is read from Message.svelte's data-side-chat-ranges and sampled from the reply's pixels.
 */

const CASE = 'test_side_chat_keeps_answering_after_bubble_closes'

// case-contract: test_side_chat_keeps_answering_after_bubble_closes | A side chat keeps answering in the background after its bubble closes. Through CLI/XPC, a first side chat message whose answer the provider holds completes once released and is saved with its exchange; closing the side chat with side-chat-close while a held follow-up is still answering does not stop it, and another message meanwhile is rejected as still answering rather than starting a second turn: once released the follow-up's answer is returned, saved after the earlier exchange and listed by conversation side-chats, and a further follow-up continues the same forked session, leaving the task's own session alone. In the app, the selected text turns purple as soon as the first question is sent; closing the bubble with Escape before the answer arrives and clicking the text reopens it with the question and Thinking, which the answer replaces once it arrives; after closing it while a held follow-up answers, going back to the board and reopening the task, clicking the text shows the answer that arrived meanwhile, and a further follow-up continues the same saved side chat.
test('test_side_chat_keeps_answering_after_bubble_closes', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-side-chat-hold')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const parent = useDefaultParent(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const title = 'Background side chat'
  const opened = await openSideChatOnReply(playhouse, page, CASE, title, join(parent, 'primary'))
  // Looked up on each use: reopening the task renders the reply again.
  const reply = page.getByTestId(`assistant-message-${opened.replyID}`)
  const bubble = page.getByTestId('side-chat-bubble')
  const purpleBefore = await purplePixelCount(reply)
  const ready = executable + '.side-chat-hold-ready'
  const release = executable + '.side-chat-hold-release'
  rmSync(ready, { force: true })
  rmSync(release, { force: true })
  const savedMessageCount = () => {
    const chats = playhouse.cli('conversation', 'side-chats', opened.taskID) as any[]
    return (chats?.[0]?.messages as any[] | undefined)?.length ?? 0
  }
  try {
    const question = 'Please hold-side-chat until released.'
    const input = page.getByTestId('side-chat-input')
    await expect(input).toBeVisible({ timeout: 5_000 })
    await input.click()
    await page.keyboard.type(question)
    await page.keyboard.press('Enter')
    await expect(page.getByTestId('side-chat-user-message-0'), 'The bubble should show the question it sent.').toBeVisible({ timeout: 10_000 })
    await expect(page.getByTestId('side-chat-user-message-0')).toHaveText(question)
    await expect.poll(() => existsSync(ready), { timeout: 30_000, message: "The fixture should hold the side chat's answer." }).toBe(true)
    await expect(page.getByTestId('side-chat-responding'), 'The bubble should show Thinking while the side chat answers.').toBeVisible({ timeout: 5_000 })
    await attachElementScreenshot(bubble, CASE, 'Side chat thinking before its answer arrives')

    // Closing the bubble before the answer arrives keeps the side chat answering, and its text
    // turns purple as soon as the question is sent.
    await page.keyboard.press('Escape')
    await expect(bubble, 'Escape should close the side chat bubble while it answers.').toHaveCount(0, { timeout: 5_000 })
    await expect.poll(() => sideChatRanges(reply), { timeout: 5_000, message: 'The selected text should be painted as side-chatted once the first question is sent.' })
      .toBeGreaterThanOrEqual(1)
    await expect.poll(() => purplePixelCount(reply), { timeout: 5_000, message: 'The selected text should turn purple once the first question is sent.' })
      .toBeGreaterThan(purpleBefore + 5)
    expect(existsSync(release), 'The answer should still be held.').toBe(false)
    await attachElementScreenshot(reply, CASE, 'Side-chatted text purple while its answer is held')
    await clickHighlightedText(page, reply)
    await expect(bubble, 'Clicking the text should reopen the answering side chat.').toBeVisible({ timeout: 8_000 })
    await expect(page.getByTestId('side-chat-user-message-0'), 'The reopened bubble should show the question.').toHaveText(question)
    await expect(page.getByTestId('side-chat-responding'), 'The reopened bubble should still show Thinking.').toBeVisible({ timeout: 5_000 })
    await expect(page.getByTestId('side-chat-assistant-message-1'), 'The held answer has not arrived yet.').toHaveCount(0)
    await expectChatControls(page)
    await attachScreenshot(page, CASE, 'Reopened side chat still thinking in the background')

    // Released while the reopened bubble shows it, the answer replaces Thinking there.
    writeFileSync(release, '')
    const answer = page.getByTestId('side-chat-assistant-message-1')
    await expect(answer, 'The reopened bubble should show the answer once it arrives.').toContainText('Side chat about', { timeout: 30_000 })
    await expect(page.getByTestId('side-chat-responding'), 'The side chat is no longer answering.').toHaveCount(0, { timeout: 5_000 })
    await expect.poll(savedMessageCount, { timeout: 10_000, message: 'The answered exchange should be saved.' }).toBe(2)
    await attachElementScreenshot(bubble, CASE, 'Reopened side chat shows the answer replacing Thinking')

    // A held follow-up answers while the task is not even open, and is saved with its exchange.
    rmSync(ready, { force: true })
    const followUp = 'Please hold-side-chat on the follow-up.'
    await input.click()
    await page.keyboard.type(followUp)
    await page.keyboard.press('Enter')
    await expect(page.getByTestId('side-chat-user-message-2'), 'The bubble should show the follow-up it sent.').toBeVisible({ timeout: 10_000 })
    await expect.poll(() => existsSync(ready), { timeout: 30_000, message: "The fixture should hold the follow-up's answer." }).toBe(true)
    await page.keyboard.press('Escape')
    await expect(bubble).toHaveCount(0, { timeout: 5_000 })
    await page.getByTestId('back-to-board-button').click()
    await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
    writeFileSync(release, '')
    await expect.poll(savedMessageCount, {
      timeout: 30_000, message: "The side chat should save the follow-up's exchange once it answers in the background."
    }).toBe(4)
    await openTask(page, title)
    expect(await scrollTranscriptUntilExists(page, reply)).toBe(true)
    expect(await waitForStableFrame(reply)).toBe(true)
    await clickHighlightedText(page, reply)
    await expect(bubble, 'Clicking the text should reopen the side chat.').toBeVisible({ timeout: 8_000 })
    const followUpAnswer = page.getByTestId('side-chat-assistant-message-3')
    await expect(followUpAnswer, 'The reopened bubble should show the answer that arrived in the background.')
      .toContainText('Side chat follow-up 2 on', { timeout: 10_000 })
    await expect(page.getByTestId('side-chat-responding'), 'The side chat is no longer answering.').toHaveCount(0)
    await expectChatControls(page)
    await attachScreenshot(page, CASE, 'Reopened side chat shows the answer that arrived in the background')
    await sendSideChatMessage(page, 'And after that?', 5, 'Side chat follow-up 3 on')
    await page.keyboard.press('Escape')
    await expect(bubble).toHaveCount(0, { timeout: 5_000 })
    expect(savedMessageCount(), 'The follow-up continues the same saved side chat.').toBe(6)
  } finally {
    // A failure above must not leave the fixture holding its answer.
    writeFileSync(release, '')
  }
})

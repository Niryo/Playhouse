import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { expect, test, sizeWindow } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { openTask } from './support/transcript'
import { relaunch } from './support/transcript-resume'
import { clickHighlightedText, expectChatControls, openSideChatOnReply, sendSideChatMessage, shownText } from './support/sideChats'

/**
 * A side chat on a Codex task's reply (SideChatBubble over CommentLayer). As the native case, the
 * task's first turn runs through the CLI; the selection, the pill's Side chat button, the bubble's
 * messages and its Escape are driven in the window, and the saved side chat continues through
 * `conversation side-chat`.
 */

const CASE = 'test_side_chat_forks_codex_conversation_read_only'

// case-contract: test_side_chat_forks_codex_conversation_read_only | The first side chat message on a Codex task's selected text forks the task's Codex thread with thread/fork into Codex's read-only sandbox (excluding turns from the response, with approvals off and the side chat developer instructions), and every side chat turn names a read-only sandbox policy with network access, so the Playhouse CLI still reaches the bridge daemon. The answer streams, names the forked source thread and quotes the selected text; a follow-up continues the same forked thread with the model and effort chosen for it, reloading the fork in the read-only sandbox when the model changes, and asking it to create a task really creates one through the CLI, run inside the read-only sandbox, where the daemon accepts only board requests from a sandboxed caller, so the same side chat's task delete is refused as forbidden and the task stays. The task's own conversation, Codex thread, status and history are unchanged. In the app the bubble opens on the selection from the pill's Side chat button, has no Comment button, shows the question and the answer below the selected text, and a follow-up adds a second exchange. Closing a side chat keeps it saved, and its next follow-up continues the same forked thread.
test('test_side_chat_forks_codex_conversation_read_only', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('success')
  const parent = useDefaultParent(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const opened = await openSideChatOnReply(playhouse, page, CASE, 'Codex side chat', join(parent, 'primary'))
  const taskBefore = playhouse.cli('task', 'get', opened.taskID)
  const sourceThread = String(taskBefore.codexThreadID ?? '')
  expect(sourceThread).not.toBe('')
  const historyBefore = playhouse.cli('conversation', 'history', opened.taskID).messages as any[]
  await expectChatControls(page, true)
  const answer = await sendSideChatMessage(page, 'What does this mean?', 1, `forked from ${sourceThread}: What does this mean?`)
  expect((await shownText(answer)).startsWith('Side chat about "'), 'The answer should quote the selected text.').toBe(true)
  const selected = (await page.getByTestId('side-chat-selected-text').boundingBox())!
  expect((await answer.boundingBox())!.y, 'The answer should appear below the selected text.').toBeGreaterThan(selected.y + selected.height)
  await expectChatControls(page)
  const originalSize = await page.evaluate((): [number, number] => [innerWidth, innerHeight])
  await sizeWindow(app, page, [980, 720])
  await expectChatControls(page)
  await attachScreenshot(page, CASE, 'Side chat at minimum width')
  await sizeWindow(app, page, originalSize)
  await expectChatControls(page)
  await attachScreenshot(page, CASE, 'Codex side chat answer below the selected text')
  await sendSideChatMessage(page, 'And the second point?', 3, 'Side chat follow-up 2 on fork-')
  const created = await sendSideChatMessage(page, 'Please create a task for this.', 5, 'Created task ')
  const createdID = ((await shownText(created)).split(' ').at(-1) ?? '').replace(/\.+$/, '')
  expect(playhouse.cli('task', 'get', createdID)?.title).toBe('Side chat follow-up')
  await attachScreenshot(page, CASE, 'Codex side chat follow-ups')
  const sideChatID = (await page.getByTestId('side-chat-send-button').getAttribute('data-accessibility-value')) ?? ''
  expect(sideChatID, 'The bubble should name the side chat its first message opened.').not.toBe('')
  await page.keyboard.press('Escape')
  await expect(opened.bubble, 'Escape should close the side chat bubble.').toHaveCount(0, { timeout: 5_000 })
  // Closing ends only the live session; the saved side chat continues the same forked thread.
  await page.waitForTimeout(1_500)
  const continued = playhouse.cli('conversation', 'side-chat', opened.taskID, '--side-chat', sideChatID, '--message', 'Still there?')
  const forkThread = String(continued.sideChat?.threadID ?? '')
  expect(forkThread.startsWith('fork-'), `The side chat should keep its forked thread: ${JSON.stringify(continued)}`).toBe(true)
  expect(String(continued.reply ?? '').endsWith(`on ${forkThread}: Still there?`), `A closed side chat should continue its forked thread: ${JSON.stringify(continued)}`).toBe(true)
  const taskAfter = playhouse.cli('task', 'get', opened.taskID)
  expect(taskAfter.status).toBe(taskBefore.status)
  expect(taskAfter.codexThreadID, 'The task keeps its own Codex thread.').toBe(sourceThread)
  const historyAfter = playhouse.cli('conversation', 'history', opened.taskID).messages as any[]
  expect(historyAfter.map(message => message.text), "The side chat's messages must not reach the task's conversation.")
    .toEqual(historyBefore.map(message => message.text))
  const restarted = await relaunch(playhouse, app)
  await openTask(restarted.page, 'Codex side chat')
  const reply = restarted.page.getByTestId(`assistant-message-${opened.replyID}`)
  await expect(reply).toBeVisible({ timeout: 10000 })
  await expect(async () => {
    await clickHighlightedText(restarted.page, reply)
    await expect(restarted.page.getByTestId('side-chat-user-message-0')).toHaveText('What does this mean?', { timeout: 2000 })
  }).toPass({ timeout: 15000 })
  await expectChatControls(restarted.page, true)
  await attachScreenshot(restarted.page, CASE, 'Codex side chat reopened after relaunch')
})

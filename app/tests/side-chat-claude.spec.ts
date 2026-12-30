import { existsSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, sizeWindow } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { expectChatControls, claudeHistoryTurns, clickHighlightedText, openSideChatOnReply, sendSideChatMessage, shownText } from './support/sideChats'
import { waitForStableFrame } from './support/transcript-live'

/**
 * A side chat on a Claude task's reply (SideChatBubble over CommentLayer). As the native case, the
 * task's first turn runs through the CLI; the selection, the pill, the bubble and every side chat
 * message are driven in the window, as is the bubble's own model picker, whose model applies to the
 * side chat's next message and never to the task.
 */

const CASE = 'test_side_chat_forks_claude_conversation_read_only'

// case-contract: test_side_chat_forks_claude_conversation_read_only | Selecting text in a Claude task's reply shows a divided Comment and Side chat pill centered above the selection, and no bubble opens until its Side chat is clicked; clicking it hides the pill and opens a side chat bubble above the selection that starts compact and grows to wrap its conversation, wider once it has messages and taller with each exchange, until the chat reaches its maximum height and scrolls, keeping its text clear of the scroller. The bubble shows its messages in 14-point text, the selected text and a compact chat with no subtitle, whose composer has the conversation's model picker and a send button but no Comment button, Skills button or Plan and Goal buttons. Choosing another model and effort in the bubble applies to the side chat's next messages only: the task keeps its own model. The first side chat message forks the task's Claude session with --resume and --fork-session under a new session ID, read-only (Edit, MultiEdit, Write and NotebookEdit disallowed), with side chat instructions that list the Playhouse CLI and forbid reporting the task's progress or outcome, and the selected text quoted in the prompt; its answer streams and shows the source session's context in the bubble. A follow-up resumes the forked session without forking again, with the model and effort chosen for it. Asking it to create a task lets only the Playhouse CLI's board commands run, checked by a PreToolUse hook Playhouse passes in the launch settings (ahead of the user's own allow rules) and by its permission handler: a Write, an ordinary shell command, the CLI chained with & to another command and the CLI's task prompt with the options that would start a task are denied, while the CLI's task create, whose quoted description contains shell punctuation, really creates the task, and no file is written. The task's own conversation, Claude session, status and history are unchanged by the side chat. A side chat needs a conversation to fork, a selection, a non-empty message and a valid model and effort; an unknown side chat rejects follow-ups, and closing the bubble with Escape ends its live session without adding a comment, while the saved side chat's next follow-up continues the same forked session. An answer written in Markdown renders formatted in the bubble (a heading and list items without their marks, the heading larger than the items) while the CLI reply keeps the raw Markdown.
test('test_side_chat_forks_claude_conversation_read_only', async ({ playhouse }) => {
  test.setTimeout(300_000) // A dozen side chat exchanges, each a Claude fixture turn.
  const executable = playhouse.claudeFixture('claude-fixture-side-chat')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const parent = useDefaultParent(playhouse)
  const primary = join(parent, 'primary')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  // The task runs on a model other than the default, so the side chat starting on it shows.
  let taskModelID = ''
  const opened = await openSideChatOnReply(playhouse, page, CASE, 'Claude side chat', primary, taskID => {
    const models = playhouse.cli('conversation', 'models', taskID).models as any[]
    taskModelID = String(models.find(model => model.isDefault !== true)?.id ?? '')
    expect(taskModelID, 'The fixture should list a non-default model.').not.toBe('')
    playhouse.cli('conversation', 'model', taskID, 'set', taskModelID)
  })
  const bubble = opened.bubble
  const taskBefore = playhouse.cli('task', 'get', opened.taskID)
  const historyBefore = playhouse.cli('conversation', 'history', opened.taskID).messages as any[]
  const selected = page.getByTestId('side-chat-selected-text')
  await expect(selected).toBeVisible({ timeout: 5_000 })
  const selection = opened.selection.text
  expect(selection.trim(), 'The reply should expose its selectable text.').not.toBe('')
  expect(selection.replace(/\s+/g, ' ').trim(), 'The selection is all of the reply\'s text.').toBe((await shownText(opened.reply)).replace(/\s+/g, ' '))
  expect((await selected.textContent() ?? '').trim(), 'The bubble should show the selected text.').toBe(selection.trim())
  expect(await bubble.innerText(), 'A new side chat shows no subtitle.').not.toContain('Ask about the selected text')
  const compact = (await bubble.boundingBox())!
  const replyText = opened.selection.bounds
  expect(compact.y + compact.height, `The bubble should open above the selected text (bubble ${JSON.stringify(compact)}, selection ${JSON.stringify(replyText)}).`)
    .toBeLessThanOrEqual(replyText.y + 4)
  expect(compact.width >= 475 && compact.width <= 485, `A new side chat bubble should start compact, 480 points wide with its padding (${JSON.stringify(compact)}).`).toBe(true)
  expect(compact.height, `A new side chat bubble should start compact (${JSON.stringify(compact)}).`).toBeLessThan(300)
  await expect(bubble.getByTestId('add-comment-button'), "The side chat composer has no Comment button: comments are added from the pill's Comment popover.").toHaveCount(0)
  await expect(page.getByRole('button', { name: 'Comment', exact: true }), 'Opening the side chat hides the selection pill\'s Comment button.').toHaveCount(0)
  await expect(bubble.getByTestId('side-chat-send-button')).toHaveCount(1)
  await expect(bubble.getByTestId('open-skills-button'), 'The side chat composer has no Skills button.').toHaveCount(0)
  for (const testID of ['conversation-plan-button', 'conversation-goal-button', 'composer-attach-button']) {
    await expect(bubble.getByTestId(testID), `The side chat composer has no Plan, Goal or attach button (${testID}).`).toHaveCount(0)
  }
  await expect(page.getByTestId('side-chat-send-button'), "An empty side chat message can't be sent.").toBeDisabled()
  await attachScreenshot(page, CASE, 'Side chat bubble opened on the selected reply')

  const sourceSession = String(taskBefore.claudeSessionID ?? '')
  expect(sourceSession).not.toBe('')
  await expectChatControls(page, true)
  const answer = await sendSideChatMessage(page, 'What does this mean?', 1, `forked from ${sourceSession}`)
  expect(await shownText(answer), "The side chat should answer with the task conversation's context.").toContain('which asked: Explain the design of the parser.')
  await expect.poll(async () => {
    const now = (await bubble.boundingBox())!
    return now.width > compact.width + 60 && now.height > compact.height + 40
  }, { timeout: 5_000, message: 'The bubble should grow to wrap the conversation.' }).toBe(true)
  expect(await waitForStableFrame(bubble)).toBe(true)
  const afterFirstAnswer = (await bubble.boundingBox())!
  // The native case tells the 14-point text from the 12.5-point it used to have by its row's height.
  expect(await page.getByTestId('side-chat-user-message-0').evaluate(element => getComputedStyle(element).fontSize),
    "The side chat's messages should use 14-point text.").toBe('14px')
  expect(await page.getByTestId('side-chat-assistant-message-1').locator('[data-md-block]').first().evaluate(element => getComputedStyle(element).fontSize),
    "The side chat's answers should use 14-point text.").toBe('14px')
  await expectChatControls(page)
  const originalSize = await page.evaluate((): [number, number] => [innerWidth, innerHeight])
  await sizeWindow(app, page, [980, 720])
  await expectChatControls(page)
  await attachScreenshot(page, CASE, 'Side chat at minimum width')
  await sizeWindow(app, page, originalSize)
  await expectChatControls(page)
  await attachScreenshot(page, CASE, "Side chat answer with the task's context")
  // The bubble's own model picker: another model for the side chat, not for the task.
  const taskModelBefore = JSON.stringify(playhouse.cli('conversation', 'model', opened.taskID))
  const modelMenu = page.getByTestId('side-chat-model-picker-menu')
  await expect(modelMenu, 'The side chat composer should have a model picker.').toBeVisible({ timeout: 5_000 })
  await expect(bubble.getByTestId('side-chat-model-picker-menu')).toHaveCount(1)
  await modelMenu.click()
  const taskModelOption = page.getByTestId(`side-chat-model-option-${taskModelID}`)
  await expect(taskModelOption, 'The side chat model picker should open.').toBeVisible({ timeout: 5_000 })
  await expect(taskModelOption, "The side chat should start on the task's own model.").toHaveAttribute('data-accessibility-value', 'Selected')
  const otherModel = page.locator('[data-testid^="side-chat-model-option-"][data-accessibility-value="Not selected"]').first()
  await expect(otherModel, "The side chat model picker should list the provider's other models.").toBeVisible({ timeout: 5_000 })
  const chosenModelID = String(await otherModel.getAttribute('data-testid')).slice('side-chat-model-option-'.length)
  await otherModel.click()
  // As the composer's picker, the popover stays open on a choice, and its bubble with it.
  await expect(bubble, 'Choosing a model keeps the side chat bubble open.').toBeVisible()
  await expect(page.getByTestId(`side-chat-model-option-${chosenModelID}`)).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Side chat model picker with another model chosen')
  await modelMenu.click()
  await expect(page.getByTestId(`side-chat-model-option-${chosenModelID}`), 'The side chat model picker should close.').toHaveCount(0, { timeout: 5_000 })
  // Escape with the picker open closes only the picker.
  const chosenOption = page.getByTestId(`side-chat-model-option-${chosenModelID}`)
  await modelMenu.click()
  await expect(chosenOption, 'The side chat model picker should open again.').toBeVisible({ timeout: 5_000 })
  await page.keyboard.press('Escape')
  await expect(chosenOption, 'Escape closes the open model picker first.').toHaveCount(0, { timeout: 5_000 })
  await expect(bubble, 'The Escape that closes the model picker keeps the side chat bubble open.').toBeVisible()
  const markdownAnswer = await sendSideChatMessage(page, 'And the second point, as a Markdown list?', 3, 'Side chat follow-up 2 on')
  const followUpArguments: string[] = claudeHistoryTurns(executable).at(-1)?.arguments ?? []
  const modelFlag = followUpArguments.indexOf('--model')
  expect(modelFlag, `The side chat should send its chosen model: ${JSON.stringify(followUpArguments)}`).toBeGreaterThanOrEqual(0)
  expect(followUpArguments[modelFlag + 1], 'The side chat should run its next message on the chosen model.').toBe(chosenModelID)
  expect(JSON.stringify(playhouse.cli('conversation', 'model', opened.taskID)), "Choosing a model in the side chat must not change the task's model.").toBe(taskModelBefore)
  // A Markdown answer renders formatted: its heading and list items without their marks.
  const heading = markdownAnswer.locator('h1, h2, h3, h4, h5, h6').filter({ hasText: 'Points' })
  await expect(heading, 'The answer\'s heading renders without its ## marks.').toHaveText('Points', { timeout: 5_000 })
  const firstItem = markdownAnswer.locator('li').filter({ hasText: 'First point' })
  await expect(firstItem, 'The answer\'s list items render as list items.').toHaveCount(1)
  await expect(markdownAnswer.locator('li').filter({ hasText: 'Second point' })).toHaveCount(1)
  const markdownText = await shownText(markdownAnswer)
  expect(markdownText.includes('## Points') || markdownText.includes('- First point'), "The answer's raw Markdown marks don't show.").toBe(false)
  expect((await heading.boundingBox())!.height, "The answer's heading is larger than its list items.").toBeGreaterThan((await firstItem.boundingBox())!.height)
  await attachElementScreenshot(bubble, CASE, 'Side chat answer rendered as Markdown')
  expect(JSON.stringify(playhouse.cli('conversation', 'model', opened.taskID)), "The side chat must not change the task's model.").toBe(taskModelBefore)
  const created = await sendSideChatMessage(page, 'Please create a task for this.', 5, 'Created task ')
  await expect.poll(async () => (await bubble.boundingBox())!.height, {
    timeout: 5_000, message: 'The bubble should keep growing with each exchange.'
  }).toBeGreaterThan(afterFirstAnswer.height + 20)
  // More exchanges than fit: the chat stops at its maximum height and scrolls.
  const transcript = page.getByTestId('side-chat-transcript')
  const atMaximum = async () => { const height = (await transcript.boundingBox())?.height ?? 0; return height >= 438 && height <= 442 }
  const reachesMaximum = async (timeout: number) => {
    const deadline = Date.now() + timeout
    do { if (await atMaximum()) return true; await page.waitForTimeout(100) } while (Date.now() < deadline)
    return false
  }
  // Exchanges until the transcript reaches its maximum height: a chat just short of it would
  // still grow by a few points with the next one.
  let answerIndex = 7
  do {
    await sendSideChatMessage(page, `Another point, number ${answerIndex}?`, answerIndex, 'Side chat follow-up')
    answerIndex += 2
  } while (answerIndex <= 15 && !(await reachesMaximum(2_000)))
  expect(await reachesMaximum(5_000), `A long side chat should reach the transcript's maximum height (${JSON.stringify(await transcript.boundingBox())}).`).toBe(true)
  // The bubble animates its growth, so it reaches the transcript's range before it settles.
  expect(await waitForStableFrame(bubble), 'The side chat bubble should settle at its maximum height.').toBe(true)
  const capped = (await bubble.boundingBox())!
  expect(capped.width >= 655 && capped.width <= 665, `A side chat with messages should be 660 points wide with its padding, room for its bigger text (${JSON.stringify(capped)}).`).toBe(true)
  // The scroller floats over the transcript's trailing edge (or takes its own gutter), so the
  // messages stop short of it: an overlay scroller is the native's 15 points.
  const scroller = await transcript.evaluate((element: HTMLElement) => {
    const box = element.getBoundingClientRect()
    const gutter = element.offsetWidth - element.clientWidth
    return { contentRight: box.left + element.clientLeft + element.clientWidth, overlay: gutter === 0 }
  })
  for (const testID of ['side-chat-user-message-0', 'side-chat-assistant-message-1']) {
    const message = (await page.getByTestId(testID).boundingBox())!
    expect(message.x + message.width, `${testID} should stay clear of the scroller (message ${JSON.stringify(message)}, transcript ${JSON.stringify(scroller)}).`)
      .toBeLessThanOrEqual(scroller.contentRight - (scroller.overlay ? 15 : 0) + 1)
  }
  const lastAnswer = await sendSideChatMessage(page, 'One more point?', answerIndex, 'Side chat follow-up')
  expect(await waitForStableFrame(bubble)).toBe(true)
  expect(Math.abs((await bubble.boundingBox())!.height - capped.height), 'At its maximum the bubble stops growing.').toBeLessThanOrEqual(2)
  await expect.poll(async () => {
    const [box, frame] = [(await lastAnswer.boundingBox())!, (await transcript.boundingBox())!]
    const x = box.x + box.width / 2, y = box.y + box.height - 2
    return x >= frame.x && x <= frame.x + frame.width && y >= frame.y && y <= frame.y + frame.height
  }, { timeout: 5_000, message: 'The newest answer should be scrolled into view.' }).toBe(true)
  const firstQuestion = page.getByTestId('side-chat-user-message-0')
  expect((await firstQuestion.boundingBox())!.y + (await firstQuestion.boundingBox())!.height, 'The first exchange should have scrolled out of view.')
    .toBeLessThan((await transcript.boundingBox())!.y + 1)
  // Its scroller shows only while the pointer is over the transcript.
  await transcript.hover()
  await page.waitForTimeout(400)
  await attachElementScreenshot(bubble, CASE, 'Side chat bubble at its maximum height, scrolled to the newest answer, its scroller beside the text')
  await expect.poll(async () => {
    const frame = (await transcript.boundingBox())!
    await page.mouse.move(frame.x + frame.width / 2, frame.y + frame.height / 2)
    await page.mouse.wheel(0, -400)
    const box = (await firstQuestion.boundingBox())!
    const x = box.x + box.width / 2, y = box.y + box.height / 2
    return x >= frame.x && x <= frame.x + frame.width && y >= frame.y && y <= frame.y + frame.height
  }, { timeout: 5_000, message: 'Scrolling the side chat up should bring back its first exchange.' }).toBe(true)
  const createdID = ((await shownText(created)).split(' ').at(-1) ?? '').replace(/\.+$/, '')
  const createdTask = playhouse.cli('task', 'get', createdID)
  expect(createdTask?.title, 'The side chat should create a real task through the CLI.').toBe('Side chat follow-up')
  expect(existsSync(join(primary, 'side-chat-forbidden.txt')), 'The read-only side chat must not write files.').toBe(false)
  // The hook and the permission handler decide each tool call the create-a-task turn tried.
  const createTurn = claudeHistoryTurns(executable).filter(turn => turn.hookDecisions !== undefined).at(-1)
  expect(createTurn, "The fixture should record the side chat's tool decisions.").toBeTruthy()
  expect(createTurn!.hookDecisions).toEqual({
    'side-chat-write': 'deny', 'side-chat-shell': 'deny', 'side-chat-chained': 'deny', 'side-chat-cli': 'pass', 'side-chat-start': 'deny'
  })
  expect(createTurn!.permissionDecisions).toEqual({
    'side-chat-write': 'deny', 'side-chat-shell': 'deny', 'side-chat-chained': 'deny', 'side-chat-cli': 'allow', 'side-chat-start': 'deny'
  })
  await attachScreenshot(page, CASE, 'Side chat created a task through the Playhouse CLI')
  await attachElementScreenshot(bubble, CASE, 'Side chat bubble scrolled back to its first exchange')

  const taskAfter = playhouse.cli('task', 'get', opened.taskID)
  expect(taskAfter.status, "The side chat must not change the task's status.").toBe(taskBefore.status)
  expect(taskAfter.claudeSessionID, 'The task keeps its own Claude session.').toBe(sourceSession)
  const historyAfter = playhouse.cli('conversation', 'history', opened.taskID).messages as any[]
  expect(historyAfter.map(message => message.text), "The side chat's messages must not reach the task's conversation.")
    .toEqual(historyBefore.map(message => message.text))

  const sideChatID = (await page.getByTestId('side-chat-send-button').getAttribute('data-accessibility-value')) ?? ''
  expect(sideChatID, 'The bubble should name the side chat its first message opened.').not.toBe('')
  // That side chat is live while the bubble is open, so the rejection after Escape is the close.
  const live = playhouse.cli('conversation', 'side-chat', opened.taskID, '--side-chat', sideChatID, '--message', 'Still open?')
  expect(String(live.reply ?? ''), `The bubble's side chat should still answer before it closes: ${JSON.stringify(live)}`).toContain('Side chat follow-up')
  await page.keyboard.press('Escape')
  await expect(bubble, 'Escape should close the side chat bubble.').toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId('send-message-button'), 'Closing the side chat adds no comment.').toBeDisabled()
  await expect(page.getByTestId('pending-comment-count')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'Side chat closed with Escape and no pending comment')
  // The bubble ends its live session as it goes away, in a request of its own; the side chat
  // stays saved, so its next message continues the same forked session.
  await page.waitForTimeout(1_500)
  const continued = playhouse.cli('conversation', 'side-chat', opened.taskID, '--side-chat', sideChatID, '--message', 'Still there?')
  const forkSession = String(continued.sideChat?.threadID ?? '')
  expect(forkSession).not.toBe('')
  expect(forkSession).not.toBe(sourceSession)
  expect(String(continued.reply ?? '').endsWith(`on ${forkSession}: Still there?`), `A closed side chat should continue its forked session: ${JSON.stringify(continued)}`).toBe(true)

  // Clicking its text, now side-chatted, reopens the bubble with the saved exchanges.
  await clickHighlightedText(page, opened.reply)
  await expect(page.getByTestId('side-chat-bubble'), 'Clicking side-chatted text should reopen its bubble.').toBeVisible({ timeout: 8_000 })
  await expectChatControls(page)
  await expect(page.getByTestId('side-chat-user-message-0')).toHaveText('What does this mean?')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('side-chat-bubble')).toHaveCount(0, { timeout: 5_000 })
})

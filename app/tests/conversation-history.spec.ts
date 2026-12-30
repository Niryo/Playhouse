import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import {
  conversationExecute, conversationRows, historyReads, isVisibleIn, openTask, returnToBoard, revealWholeTranscript, scrollValue,
  scrollView, wheel
} from './support/transcript'
import {
  conversationEvents, frame, revealInConversation, scrollTranscript, scrollTranscriptUntilExists, seedLongHistory,
  sqlQuote, topInViewport
} from './support/transcript-history'
import { noTurnIsRunning } from './support/transcript-live'
import { selectMessageText, waitForSideChatBubble } from './support/sideChats'

/**
 * Stops Playhouse before its store is rewritten, as the native cases quit the app
 * (terminateAppAndWait): the window, then the daemon it shares with the CLI, so no cached state
 * outlives the seeded rows. The next CLI call or launch starts a fresh daemon.
 */
async function stopPlayhouse(playhouse: Playhouse, app: ElectronApplication) {
  await app.close()
  playhouse.cli('daemon', 'shutdown')
}

/** sendFromComposer: types the message in the composer once it can take it, then presses Send. */
async function sendFromComposer(page: Page, text: string) {
  const composer = page.getByTestId('message-composer')
  await expect(composer).toBeVisible({ timeout: 15_000 })
  await composer.click()
  await page.keyboard.type(text)
  const send = page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 5_000 })
  await expect(send, 'Send starts a new turn once no turn is active.').toHaveAttribute('title', 'Send message', { timeout: 10_000 })
  await send.click()
}

/** The scroll view's frame. */
const viewport = async (page: Page) => (await scrollView(page).boundingBox())!

/** Rows that must all be rendered to compare their positions. */
async function frames(page: Page, rows: Locator[], what: string) {
  const boxes = await Promise.all(rows.map(row => frame(row)))
  expect(boxes.every(Boolean), `${what}: every row is rendered (${boxes.map(box => !!box).join(', ')})`).toBe(true)
  return boxes.map(box => box!)
}

// case-contract: test_transcript_rows_stay_with_older_messages | A provider divider and a goal achievement stay right after the message they were recorded after. A long Claude history whose switch from Codex sits on its older page, with a switch to Claude and back that sent nothing stored on the same message, has one Codex-to-Claude divider after the last Codex message in complete and paged CLI/XPC history, the empty switch pair dropped, and the newest page leaves that message out; another turn leaves the divider where it was. Opened on its newest page, the visible transcript draws neither that divider nor a goal achievement recorded after the last Codex message, at the bottom or anywhere after a newer message, and they stay hidden after a new message is sent from the composer; a goal achievement recorded after the latest turn's folded commentary follows that turn's question, above its answer, not the newest message. Scrolling up loads the older page and shows the one divider, then that goal achievement, right after the last Codex message and before the next question, with no Switched to Codex divider. The placement is Playhouse-owned and the same for both providers, so one switch from Codex to Claude covers the case.
test('test_transcript_rows_stay_with_older_messages', async ({ playhouse }) => {
  const CASE = 'test_transcript_rows_stay_with_older_messages'
  test.setTimeout(300_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-row-anchors')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('success')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Rows with older messages'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'codex').id
  playhouse.cli('conversation', 'send', taskID, '--message', 'Start with Codex.')
  playhouse.cli('conversation', 'provider', taskID, 'set', 'claude')
  // Earlier sessions' turns are already in Playhouse's own store, as an earlier Goal recorded them.
  await stopPlayhouse(playhouse, app)
  seedLongHistory(playhouse, taskID, { switchAfterTurn: 10, latestCommentary: true })
  const anchor = 'item_long_history_assistant_10'
  // Two Goal achievements in the app's preferences: one after the anchor on the older page, one
  // after the latest turn's folded commentary.
  const olderGoal = 'Goal achieved after the Codex turns'
  const foldedGoal = 'Goal achieved during the latest turn'
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  await page.evaluate(({ key, entries }) => localStorage.setItem(key, JSON.stringify(entries)), {
    key: `playhouse.codex.goal-achievement-timeline.${taskID.toUpperCase()}`,
    entries: [
      { id: 'goal-row-older', summary: olderGoal, afterMessageID: anchor },
      { id: 'goal-row-folded', summary: foldedGoal, afterMessageID: 'item_long_history_commentary_60' }
    ]
  })
  const goalRow = (summary: string) => page.getByTestId('conversation-scroll-view').getByTestId('goal-achieved-banner').filter({ hasText: summary })

  const boundaries = (history: any): string[] => (history.providerBoundaries ?? []).map((boundary: any) => `${boundary.provider ?? ''}|${boundary.afterMessageID ?? ''}`)
  const full = playhouse.cli('conversation', 'history', taskID)
  const messages: any[] = full.messages
  const anchorIndex = messages.findIndex(message => message.id === anchor)
  expect(anchorIndex).toBeGreaterThanOrEqual(0)
  expect(messages[anchorIndex + 1].text).toBe('Long history user 11.')
  expect(boundaries(full), 'The undone switch pair leaves no dividers of its own.').toEqual([`claude|${anchor}`])
  const newest = playhouse.cli('conversation', 'history', taskID, '--limit', '80')
  expect((newest.messages ?? []).some((message: any) => message.id === anchor), "The divider's message sits on the older page.").toBe(false)
  expect(boundaries(newest)).toEqual([`claude|${anchor}`])

  await openTask(page, title)
  const claudeDividers = page.getByTestId('provider-boundary-claude')
  const codexDivider = page.getByTestId('provider-boundary-codex')
  const latestQuestion = page.getByTestId('user-message-item_long_history_user_60')
  const latestAnswer = page.getByTestId('assistant-message-item_long_history_assistant_60')
  await expect.poll(async () => (await scrollValue(page)).startsWith('Showing latest') && (await latestAnswer.count()) > 0, {
    timeout: 20_000, message: "Reopening renders the newest page's latest turn."
  }).toBe(true)
  await expect(page.getByTestId('assistant-message-item_long_history_commentary_60'), "The latest turn's commentary is folded.").toHaveCount(0)
  await expect(goalRow(foldedGoal), 'A goal achievement after folded commentary is still shown.').toHaveCount(1, { timeout: 5_000 })
  // The latest turn settles once the opening has measured its rows.
  await page.waitForTimeout(1_000)
  const [question, folded, answer] = await frames(page, [latestQuestion, goalRow(foldedGoal), latestAnswer], 'The latest turn')
  expect(question.y + question.height, 'It follows the latest question.').toBeLessThanOrEqual(folded.y)
  expect(folded.y + folded.height, 'It sits above the answer, not after the newest message.').toBeLessThanOrEqual(answer.y)
  await expect(claudeDividers, 'A divider whose message is not loaded is not drawn.').toHaveCount(0)
  await expect(goalRow(olderGoal), 'A goal achievement whose message is not loaded is not drawn.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'newest-page-without-rows-from-older-messages')

  await sendFromComposer(page, 'Tell me a very short dog story.')
  const reply = page.locator('[data-testid^="assistant-message-"][aria-label^="BISCUIT-7"]')
  await expect(reply.first(), "The new turn's reply arrives.").toBeAttached({ timeout: 20_000 })
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 60_000, message: 'The new turn settles.' }).toBe(true)
  await expect(claudeDividers, 'A new message does not pull the older divider after it.').toHaveCount(0)
  await expect(goalRow(olderGoal), 'A new message does not pull the older goal achievement after it.').toHaveCount(0)
  expect(boundaries(playhouse.cli('conversation', 'history', taskID))).toEqual([`claude|${anchor}`])
  await attachScreenshot(page, CASE, 'new-message-without-rows-from-older-messages-below-it')

  const divider = claudeDividers.first()
  expect(await scrollTranscriptUntilExists(page, divider), 'Scrolling up loads the older page and shows the divider.').toBe(true)
  const codexAnswer = page.getByTestId(`assistant-message-${anchor}`)
  const nextQuestion = page.getByTestId('user-message-item_long_history_user_11')
  const [codexBox, dividerBox, olderBox, nextBox] = await frames(page, [codexAnswer, divider, goalRow(olderGoal), nextQuestion],
    "The divider's neighbours and goal achievement render with it")
  expect(codexBox.y + codexBox.height, 'The divider follows the last Codex message.').toBeLessThanOrEqual(dividerBox.y)
  expect(dividerBox.y + dividerBox.height, 'The goal achievement follows the divider recorded with it.').toBeLessThanOrEqual(olderBox.y)
  expect(olderBox.y + olderBox.height, 'Both sit before the next question.').toBeLessThanOrEqual(nextBox.y)
  await expect(claudeDividers, 'The undone switch pair adds no second divider.').toHaveCount(1)
  await expect(codexDivider, 'No Switched to Codex divider is drawn for the undone switch.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'divider-and-goal-achievement-after-the-last-codex-message')
  await attachElementScreenshot(divider, CASE, 'conversation-switched-to-claude-divider')
})

// case-contract: test_conversation_settled_history_renders_lazily | In a 120-message conversation whose history has been revealed, the messages before the newest turn render lazily: once the reader is back at the latest turn, the oldest messages that scrolled far out of view are no longer kept as views, and they render again, in order, when the reader scrolls back to them. A message scrolled away and back by the same distance lands where it was. A command an earlier turn ran stays inline after the message it followed, with its whole output in fresh CLI/XPC history, and a call the reader expanded is still expanded when its row renders again. A history read that defers tool calls returns a count without the individual calls for both earlier and latest settled turns; expanding the count shows the first calls in order and loading more reveals the rest. The CLI can still request bounded eager history. A message holding an open side chat keeps rendering while the reader scrolls far away, so its bubble and unsent draft are still there when the reader returns. Changing the transcript's width keeps the reader on the message they were reading, with the older messages above still in order. The floating start button returns to the beginning of user and assistant messages.
test('test_conversation_settled_history_renders_lazily', async ({ playhouse }) => {
  const CASE = 'test_conversation_settled_history_renders_lazily'
  test.setTimeout(420_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('long-history-lazy-success')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Lazy long history'
  const taskID = playhouse.createTaskFixture(title, { roots: [playhouse.repository('primary')] })
  await openTask(page, title)
  await sendFromComposer(page, 'Create a long history.')
  await expect.poll(async () => (await page.getByTestId('codex-working-duration').count()) === 0 && await noTurnIsRunning(playhouse, page), {
    timeout: 30_000, message: 'The sent turn should settle before earlier history is seeded.'
  }).toBe(true)
  // Earlier sessions' turns are already in Playhouse's own store; the provider holds none of them.
  await stopPlayhouse(playhouse, app)
  seedLongHistory(playhouse, taskID, { midHistoryCommand: true })
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  const history = playhouse.cli('conversation', 'history', taskID)
  expect(history.messages.length, 'CLI/XPC history stays complete while the transcript renders lazily.').toBe(120)
  const call = (history.timelineActivities ?? []).find((activity: any) => activity.id === 'item_long_history_command_21')
  expect(call, "The earlier turn's command should be a timeline activity in fresh history.").toBeTruthy()
  expect(call.afterMessageID, 'The command follows the question of its own turn.').toBe('item_long_history_user_21')
  expect(String(call.output).trim().split('\n').length, "Fresh history keeps the command's whole output.").toBe(6)
  await openTask(page, title)

  const latest = page.getByTestId('assistant-message-item_long_history_assistant_60')
  const oldest = page.getByTestId('user-message-item_long_history_user_1')
  const firstAssistant = page.getByTestId('assistant-message-item_long_history_assistant_1')
  const intermediate = page.getByTestId('user-message-item_long_history_user_21')
  const callRow = page.getByTestId('conversation-tool-call-item_long_history_command_21')
  const callOutput = page.getByTestId('conversation-tool-call-output-item_long_history_command_21')
  const visible = (candidate: Locator) => () => isVisibleIn(page, candidate)
  const both = (first: Locator, second: Locator) => async () => await isVisibleIn(page, first) && await isVisibleIn(page, second)
  /**
   * bringNearTop: coarse steps until `target` is rendered, then into view, then 100-point steps
   * toward the 160-point band under the viewport's top from whichever side it was last seen on.
   * (Electron wheel deltas: negative scrolls up, toward older messages.)
   */
  async function bringNearTop(target: Locator, coarse: number) {
    await scrollTranscript(page, coarse, async () => (await target.count()) > 0, 40, 200)
    await revealInConversation(page, target)
    const nearTop = async () => {
      if (!(await isVisibleIn(page, target))) return false
      const top = await topInViewport(page, target)
      return top < 160 && top >= 0
    }
    let aboveBand = false
    for (let step = 0; step < 20; step++) {
      if (await nearTop()) break
      const box = await frame(target)
      if (box) aboveBand = box.y < (await viewport(page)).y
      await wheel(page, aboveBand ? -100 : 100)
      const deadline = Date.now() + 200
      while (Date.now() < deadline && !(await nearTop())) await page.waitForTimeout(40)
    }
  }
  /** The row's top once it has held still for 400 ms (waitForStableFrame). */
  async function settledTop(target: Locator) {
    let previous = Number.NaN, since = Date.now()
    const deadline = Date.now() + 1_000
    while (Date.now() < deadline) {
      const top = await topInViewport(page, target)
      if (Math.abs(top - previous) > 0.5) { previous = top; since = Date.now() }
      else if (Date.now() - since >= 400) break
      await page.waitForTimeout(50)
    }
    return topInViewport(page, target)
  }
  const scrollTop = () => scrollView(page).evaluate(element => element.scrollTop)

  await expect.poll(visible(latest), { timeout: 20_000, message: 'Reopening should show the latest turn.' }).toBe(true)
  // Long upward scrolls land on the oldest rendered message and reveal more history.
  await revealWholeTranscript(page, 90_000)
  expect(await scrollValue(page)).toBe('Showing latest 120 of 120 messages')
  await scrollTranscript(page, -1500, visible(oldest))
  await expect.poll(both(oldest, firstAssistant), { timeout: 5_000, message: 'The top of the revealed history should show its first messages.' }).toBe(true)

  for (const index of [0, 1]) {
    const pane = scrollView(page)
    const row = pane.locator(`[data-index="${index}"]`).first()
    const start = await row.evaluate(el => el.getBoundingClientRect().top) - (await pane.evaluate(el => el.getBoundingClientRect().top)) + await scrollTop()
    await pane.evaluate((el, target) => { el.scrollTop = target }, start + 18)
    await expect(page.getByTestId('jump-message-start')).toBeVisible()
    await attachScreenshot(page, CASE, `message-start-${index}`)
    await page.getByTestId('jump-message-start').click()
    await expect.poll(async () => Math.abs(await scrollTop() - start)).toBeLessThan(2)
  }

  // Back at the newest turn, the oldest rows are far out of view and no longer rendered.
  await scrollTranscript(page, 1500, visible(latest))
  await expect.poll(visible(latest), { timeout: 5_000 }).toBe(true)
  await expect.poll(async () => (await oldest.count()) + (await firstAssistant.count()), {
    timeout: 5_000, message: 'Rows scrolled far out of view should not stay rendered once the reader returns to the latest turn.'
  }).toBe(0)
  expect(await scrollValue(page), "Lazy rendering must keep every revealed message in the transcript's window.").toBe('Showing latest 120 of 120 messages')
  // The discarded rows are rebuilt when the reader returns to them, still in order.
  await scrollTranscript(page, -1500, visible(oldest))
  await expect.poll(both(oldest, firstAssistant), { timeout: 5_000, message: 'Scrolling back up should render the oldest messages again.' }).toBe(true)
  const [oldestBox, firstAssistantBox] = await frames(page, [oldest, firstAssistant], 'The oldest messages')
  expect(oldestBox.y, 'Rebuilt rows should keep chronological order.').toBeLessThan(firstAssistantBox.y)
  expect(await scrollValue(page), 'Returning to discarded rows must not reload or shrink the window.').toBe('Showing latest 120 of 120 messages')

  // The turn before ran three long scripts, which the history read deferred into a count.
  const group = page.getByTestId('conversation-tool-group-item_long_history_script_1')
  const firstScript = page.getByTestId('conversation-tool-call-item_long_history_script_1')
  const secondScript = page.getByTestId('conversation-tool-call-item_long_history_script_2')
  const thirdScript = page.getByTestId('conversation-tool-call-item_long_history_script_3')
  await scrollTranscript(page, 900, async () => (await group.count()) > 0, 40, 200)
  await expect(group).toBeAttached({ timeout: 5_000 })
  await expect(group.getByText('3 tool calls', { exact: true })).toBeVisible()
  await expect(firstScript).toHaveCount(0)
  expect(await revealInConversation(page, group)).toBe(true)
  await attachScreenshot(page, CASE, 'collapsed-group-shows-the-total-tool-call-count')
  await attachElementScreenshot(group, CASE, 'collapsed-tool-call-count')
  await group.click()
  await expect(firstScript).toBeAttached({ timeout: 5_000 })
  await expect(secondScript).toBeAttached({ timeout: 5_000 })
  const [firstScriptBox, secondScriptBox] = await frames(page, [firstScript, secondScript], 'The first loaded calls')
  expect(firstScriptBox.y).toBeLessThan(secondScriptBox.y)
  await expect(thirdScript).toHaveCount(0)
  const more = page.getByTestId('conversation-tool-calls-more-item_long_history_script_1')
  await expect(more).toBeAttached({ timeout: 5_000 })
  expect(await revealInConversation(page, more)).toBe(true)
  await more.click()
  await expect(thirdScript).toBeAttached({ timeout: 5_000 })
  expect(await revealInConversation(page, thirdScript)).toBe(true)
  await attachScreenshot(page, CASE, 'expanded-tool-call-group-loads-its-remaining-call')
  await attachElementScreenshot(thirdScript, CASE, 'third-tool-call-loaded')
  // Toward the older messages the group leaves the rendered range; back down, it is rebuilt.
  await scrollTranscript(page, -5000, async () => (await group.count()) === 0)
  await expect(group).toHaveCount(0)
  await scrollTranscript(page, 900, async () => (await thirdScript.count()) > 0, 40, 200)
  await expect(thirdScript, 'A rebuilt expanded group keeps its loaded pages.').toBeAttached()

  // The earlier turn's command renders inline after its question; expanding it shows every line.
  await bringNearTop(intermediate, 900)
  expect(await isVisibleIn(page, intermediate), 'A mid-history message should be reachable once every batch is revealed.').toBe(true)
  await expect.poll(visible(callRow), { timeout: 5_000, message: "The earlier turn's command should render inline after its question." }).toBe(true)
  const [intermediateBox, callBox] = await frames(page, [intermediate, callRow], 'The command and its question')
  expect(intermediateBox.y, 'The command should follow the message it came after.').toBeLessThan(callBox.y)
  expect(await revealInConversation(page, callRow)).toBe(true)
  await expect(callOutput, 'A collapsed shell call shows only its one-line command preview.').toHaveCount(0)
  const toggle = page.getByTestId('conversation-tool-call-toggle-item_long_history_command_21')
  await expect(toggle, 'A shell call can expand.').toBeAttached({ timeout: 5_000 })
  await toggle.click()
  await expect.poll(async () => (await frame(callOutput))?.height ?? 0, { timeout: 5_000, message: 'Expanding should show every output line.' }).toBeGreaterThan(60)
  const expandedOutputHeight = (await frame(callOutput))!.height
  await bringNearTop(intermediate, -300)

  // A row that leaves the viewport's surroundings keeps its measured height, so scrolling away
  // and back by the same distance lands it where it was, and the call the reader expanded is
  // still expanded when its row is rebuilt. The scroller's offset measures the net scroll in
  // points (the native case calibrates its scroller position into points first).
  await wheel(page, -100)
  expect(await isVisibleIn(page, intermediate), 'The calibration step keeps the message in view.').toBe(true)
  const intermediateTop = await settledTop(intermediate)
  const startTop = await scrollTop()
  // Scroll toward older messages so the test row leaves the rendered range below.
  const evictionDistance = (await viewport(page)).height * 3
  await wheel(page, -evictionDistance)
  await expect.poll(async () => (await intermediate.count()) + (await callRow.count()), {
    timeout: 5_000, message: 'Rows scrolled far away should no longer be rendered.'
  }).toBe(0)
  await wheel(page, evictionDistance)
  await expect.poll(visible(intermediate), { timeout: 5_000, message: 'Scrolling back should render the message again.' }).toBe(true)
  const returnedTop = await settledTop(intermediate)
  const netScroll = (await scrollTop()) - startTop
  expect(Math.abs(returnedTop - (intermediateTop - netScroll)),
    `Unrendered messages must keep their real heights, so a round trip lands the message where it was (net scroll ${netScroll} points).`).toBeLessThanOrEqual(20)
  await expect.poll(async () => Math.abs(((await frame(callOutput))?.height ?? -100) - expandedOutputHeight), {
    timeout: 5_000, message: 'A call the reader expanded should still be expanded when its row is rebuilt.'
  }).toBeLessThanOrEqual(2)
  await attachScreenshot(page, CASE, 'rebuilt-rows-land-where-they-were-with-the-call-still-expanded')

  // A message holding an open side chat keeps rendering however far the reader scrolls, so its
  // bubble, which is anchored in the message's text, keeps its unsent draft.
  const selection = await selectMessageText(page, intermediate)
  const bubble = await waitForSideChatBubble(page, CASE, selection.bounds, undefined, { userMessage: (await intermediate.getAttribute('data-testid'))?.startsWith('user-message-') })
  const sideChatInput = page.getByTestId('side-chat-input')
  await expect(sideChatInput).toBeVisible({ timeout: 5_000 })
  await sideChatInput.click()
  await page.keyboard.type('Keep this side chat draft.')
  // Scroll over the transcript's right gutter so the moving bubble does not take the wheel.
  const gutterWheel = async (deltaY: number) => {
    const box = (await scrollView(page).boundingBox())!
    await page.mouse.move(box.x + box.width * 0.97, box.y + box.height / 2)
    await page.mouse.wheel(0, deltaY)
    await page.waitForTimeout(60)
  }
  const neighbour = page.getByTestId('user-message-item_long_history_user_22')
  await gutterWheel(-evictionDistance)
  await expect(neighbour, 'The rows around the selected message should still turn into boxes once far away.').toHaveCount(0, { timeout: 5_000 })
  await expect(intermediate, 'The message holding the side chat should keep rendering while far away.').toHaveCount(1)
  await expect(bubble, 'The side chat bubble should stay open while its message is scrolled away.').toHaveCount(1)
  await gutterWheel(evictionDistance)
  await expect.poll(async () => await isVisibleIn(page, intermediate) && (await bubble.count()) === 1, {
    timeout: 5_000, message: 'Back at the message, its side chat should still be open.'
  }).toBe(true)
  await expect(sideChatInput, 'The side chat keeps its unsent draft.').toHaveValue('Keep this side chat draft.')
  await attachScreenshot(page, CASE, 'side-chat-stays-open-on-a-message-scrolled-far-away-and-back')
  await sideChatInput.press('Escape')
  await expect(bubble, 'Escape should close the side chat.').toHaveCount(0, { timeout: 5_000 })

  // A width change keeps the reader on the message they were reading, and the older messages
  // above, measured at the old width, still render in order. The window first goes to its
  // minimum width (narrowWindowToMinimumWidth), where the shown task sidebar leaves the column
  // under its cap and hiding the sidebar widens it.
  const column = scrollView(page).locator('.column')
  const columnCap = 820 // The column's cap, its 28-point sides included (native TranscriptLayout).
  const columnWidth = async () => (await column.boundingBox())?.width ?? 0
  await app.evaluate(({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows()[0]
    const [minimum] = window.getMinimumSize()
    window.setSize(minimum, window.getSize()[1])
  })
  await expect.poll(columnWidth, { timeout: 5_000, message: "Narrowing the window should bring the transcript's column under its cap." })
    .toBeLessThan(columnCap - 30)
  await page.waitForTimeout(400)
  const deepMessage = page.getByTestId('user-message-item_long_history_user_50')
  await bringNearTop(deepMessage, 900)
  expect(await isVisibleIn(page, deepMessage), 'A message deep in the history should be reachable.').toBe(true)
  const widthBeforeResize = await columnWidth()
  const scrollWidthBeforeResize = (await viewport(page)).width
  const readingTop = await topInViewport(page, deepMessage)
  const hideSidebar = page.getByTestId('hide-task-sidebar-button')
  await expect(hideSidebar, 'The task sidebar should offer its hide button.').toBeVisible({ timeout: 5_000 })
  await hideSidebar.click()
  await expect.poll(async () => Math.abs((await columnWidth()) - widthBeforeResize), {
    timeout: 5_000, message: "Hiding the task sidebar should change the width of the transcript's column."
  }).toBeGreaterThan(20)
  // The sidebar animates away, so judge the position once the width has settled.
  await page.waitForTimeout(800)
  const movedTo = await topInViewport(page, deepMessage)
  expect(await isVisibleIn(page, deepMessage) && Math.abs(movedTo - readingTop) <= 100,
    `A resize should keep the message being read in place; it moved from ${readingTop} to ${movedTo}.`).toBe(true)
  await attachScreenshot(page, CASE, 'a-resize-keeps-the-message-being-read-in-place')
  await scrollTranscript(page, -1500, visible(oldest))
  await expect.poll(both(oldest, firstAssistant), { timeout: 5_000, message: 'The oldest messages should render after a resize.' }).toBe(true)
  const [oldestAfter, firstAssistantAfter] = await frames(page, [oldest, firstAssistant], 'The oldest messages after a resize')
  expect(oldestAfter.y, 'Messages measured at the old width should keep chronological order after a resize.').toBeLessThan(firstAssistantAfter.y)
  const showSidebar = page.getByTestId('show-task-sidebar-button')
  await expect(showSidebar, 'The hidden task sidebar should offer its show button.').toBeVisible({ timeout: 5_000 })
  await showSidebar.click()
  await expect.poll(async () => Math.abs((await viewport(page)).width - scrollWidthBeforeResize), {
    timeout: 5_000, message: "Showing the task sidebar again should restore the transcript's width."
  }).toBeLessThanOrEqual(2)
})

// case-contract: test_conversation_history_pages_compacted_claude_transcript | A Claude conversation whose older turn compacted its context twice mid-turn stores every message, tool call and compaction with its own place in the conversation as it is written, and is read page by page from the stored turns each page covers, never by composing the whole conversation: CLI/XPC pages read with --limit and --before join into the complete ordered history with the timeline order the complete read gives every message, and every page carries both compaction rows placed between the messages they came between, the newest page included although it holds neither. A conversation stored before rows had a place, its compaction rows recorded without the message they follow, is numbered once on its next read in the order its history showed, each compaction placed by when it finished, and then pages from the stored turns without being numbered again; a timeline position a stored row's own payload carries no longer moves it. A bridge daemon also numbers every such conversation in the background shortly after its first history read of the store, without that conversation being read, so reopening it in the visible UI reads its newest page by the stored order and numbers nothing again. Reopening such a conversation in the visible UI numbers it and reads only the newest page from the stored turns, which leaves out the compacting turn and its rows, and scrolling up reads the older page from the stored turns and reveals each compaction row after the prompt or the summary before it and before the summary Claude Code continued from.
test('test_conversation_history_pages_compacted_claude_transcript', async ({ playhouse }) => {
  const CASE = 'test_conversation_history_pages_compacted_claude_transcript'
  test.setTimeout(420_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-compacted-history')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const title = 'Compacted paged history'
  const taskID = playhouse.cli('task', 'create', '--title', title, '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  for (const message of ['Long history turn 1.', 'compact twice mid turn', 'Long history turn 2.', 'Long history turn 3.', 'Long history turn 4.', 'Say hello.']) {
    playhouse.cli('conversation', 'send', taskID, '--message', message)
  }
  const key = taskID.toUpperCase()
  const unplacedRows = () => ['conversation_messages', 'conversation_activities'].reduce((total, table) => {
    const count = conversationRows(playhouse, `SELECT COUNT(*) FROM ${table} WHERE task_id = '${key}' AND seq IS NULL`)[0]?.[0]
    return total + (count === null || count === undefined ? -1 : Number(count))
  }, 0)
  expect(unplacedRows(), 'Each row takes its place as it is written, before any history read.').toBe(0)
  // Playhouse's outcome nudges follow the turns that report none; read the history once they settle.
  const historyCount = () => { try { return playhouse.cli('conversation', 'history', taskID).messages.length as number } catch { return 0 } }
  let settledCount = -1
  await expect.poll(async () => {
    const count = historyCount()
    const previous = settledCount
    settledCount = count
    if (count !== previous || !(await noTurnIsRunning(playhouse, page))) return false
    // A nudge can land just after the turns stop; the count must hold for a few seconds.
    const held = Date.now() + 3_000
    while (Date.now() < held) {
      if (historyCount() !== count) return false
      await new Promise(resolve => setTimeout(resolve, 500))
    }
    return true
  }, { timeout: 60_000, message: "The conversation's turns and outcome nudges should settle." }).toBe(true)
  const compactions = (history: any): any[] => (history.activities ?? []).filter((activity: any) => activity.isContextCompaction === true)
  function readPages(full: any, source: string): any[] {
    const readsBefore = historyReads(playhouse, taskID).length
    const pages = [playhouse.cli('conversation', 'history', taskID, '--limit', '40')]
    while ((pages[0].earlierMessageCount ?? 0) > 0) {
      pages.unshift(playhouse.cli('conversation', 'history', taskID, '--limit', '40', '--before', pages[0].messages[0].id))
    }
    expect(pages.flatMap(page => page.messages), 'Pages join into the complete ordered history, timeline order included.').toEqual(full.messages)
    for (const page of pages) expect(page.activities ?? [], "Every page carries the conversation's activities and its compactions.").toEqual(full.activities ?? [])
    expect(new Set(historyReads(playhouse, taskID).slice(readsBefore).map(read => read.source))).toEqual(new Set([source]))
    return pages
  }
  const full = playhouse.cli('conversation', 'history', taskID)
  const rows = compactions(full)
  expect(rows.map(row => row.compaction?.preTokens), 'Both mid-turn compactions are rows.').toEqual([170000, 168000])
  const total: number = full.messages.length
  const promptIndex = full.messages.findIndex((message: any) => message.text === 'compact twice mid turn')
  expect(promptIndex).toBeGreaterThanOrEqual(0)
  expect(promptIndex, 'The compacting turn lies before the newest 80 messages a reader opens on.').toBeLessThan(total - 80)
  const pages = readPages(full, 'stored-page')
  expect(pages.length).toBeGreaterThanOrEqual(3)
  expect(pages[pages.length - 1].messages.some((message: any) => message.text === 'compact twice mid turn'), 'The compacting turn lies before the newest page.').toBe(false)
  expect(compactions(pages[pages.length - 1]), 'The newest page places the compactions of turns it does not hold.').toEqual(rows)
  const orderEvents = () => conversationEvents(playhouse, taskID, 'conversation.order.assigned')
  const timeline = (history: any): string[] => {
    const entries = [...(history.messages ?? []), ...compactions(history)].map((entry: any) => [entry.timelineOrder ?? -1, entry.id] as [number, string])
    return entries.sort((a, b) => a[0] - b[0]).map(entry => entry[1])
  }
  // Every message and activity took its place as it was written, so nothing is numbered on read.
  expect(unplacedRows(), 'Live rows are stored with their place in the conversation.').toBe(0)
  expect(orderEvents(), 'A conversation recorded with its places is never numbered again.').toEqual([])

  // A conversation stored before rows had a place, its compactions recorded without the message
  // they follow, is numbered once on its next read, in the order its history showed.
  let strippedRows = 0
  for (const [turnID, rowID, payload] of conversationRows(playhouse, `SELECT turn_id, id, payload FROM conversation_activities WHERE task_id = '${key}'`)) {
    if (!turnID || !rowID || !payload) continue
    const activity = JSON.parse(payload)
    if (activity.isContextCompaction !== true) continue
    expect(activity.afterMessageID, 'A new compaction row records the message it follows.').toBeDefined()
    delete activity.afterMessageID
    strippedRows += 1
    conversationExecute(playhouse, `UPDATE conversation_activities SET payload = ${sqlQuote(JSON.stringify(activity))}
      WHERE task_id = '${key}' AND turn_id = ${sqlQuote(turnID)} AND id = ${sqlQuote(rowID)}`)
  }
  expect(strippedRows).toBe(2)
  // A call recorded before calls kept the message they follow is left out of the derived order and still gets a place.
  conversationExecute(playhouse, `UPDATE conversation_activities SET payload = json_remove(payload, '$.afterMessageID') WHERE task_id = '${key}' AND id =
    (SELECT id FROM conversation_activities WHERE task_id = '${key}' AND is_compaction = 0 ORDER BY seq LIMIT 1)`)
  conversationExecute(playhouse, `UPDATE conversation_messages SET seq = NULL WHERE task_id = '${key}'`)
  conversationExecute(playhouse, `UPDATE conversation_activities SET seq = NULL WHERE task_id = '${key}'`)
  expect(unplacedRows(), 'Every row of the conversation is stored without its place.').toBeGreaterThan(total)

  const readsBeforeOpen = historyReads(playhouse, taskID).length
  await openTask(page, title)
  await expect.poll(() => scrollValue(page), { timeout: 20_000, message: 'Reopening shows the newest page.' }).toMatch(new RegExp(` of ${total} messages$`))
  const openReads = historyReads(playhouse, taskID).slice(readsBeforeOpen)
  expect(openReads.some(read => read.messageLimit === '80' && read.returnedMessageCount === '80' &&
    read.earlierMessageCount === String(total - 80) && read.source === 'stored-page'),
  'Opening reads only the newest 80 messages from the stored turns, not the whole compacted conversation.').toBe(true)
  expect(openReads.some(read => read.source === 'composed'), 'Opening never composes the whole conversation.').toBe(false)
  expect(orderEvents().length, 'Opening numbers the conversation stored without places, once.').toBe(1)
  expect(unplacedRows()).toBe(0)
  const firstRow = page.getByTestId(`context-compaction-row-${rows[0].id}`)
  const secondRow = page.getByTestId(`context-compaction-row-${rows[1].id}`)
  const firstSummary = page.getByRole('group', { name: 'Continued after the first compaction.' })
  const secondSummary = page.getByRole('group', { name: 'Continued after the second compaction.' })
  const prompt = page.getByRole('group', { name: 'compact twice mid turn', exact: true })
  expect((await firstRow.count()) + (await secondRow.count()) + (await prompt.count()),
    'The compacting turn and its rows are not on the newest page.').toBe(0)
  await attachScreenshot(page, CASE, 'compacted-claude-history-opens-on-the-newest-page')

  const readsBeforePaging = historyReads(playhouse, taskID).length
  expect(await scrollTranscriptUntilExists(page, secondRow), 'Scrolling up reveals the second compaction of the older turn.').toBe(true)
  expect(await scrollTranscriptUntilExists(page, firstRow), 'Scrolling up reveals the first compaction of the older turn.').toBe(true)
  const pagingReads = historyReads(playhouse, taskID).slice(readsBeforePaging)
  expect(pagingReads.some(read => read.beforeMessageProvided === 'true' && read.source === 'stored-page'),
    'Scrolling up reads the older page from the stored turns it covers.').toBe(true)
  expect(pagingReads.some(read => read.source === 'composed'), 'Paging never composes the whole conversation.').toBe(false)
  await expect(firstSummary.first(), 'The messages each compaction was summarized into are shown.').toBeAttached({ timeout: 5_000 })
  await expect(secondSummary.first()).toBeAttached({ timeout: 5_000 })
  const [promptBox, firstRowBox, firstSummaryBox, secondRowBox, secondSummaryBox] = await frames(page,
    [prompt, firstRow, firstSummary, secondRow, secondSummary], 'The compacting turn')
  expect(promptBox.y, 'The first compaction follows the prompt.').toBeLessThan(firstRowBox.y)
  expect(firstRowBox.y, 'The first compaction comes before the message it was summarized into.').toBeLessThan(firstSummaryBox.y)
  expect(firstSummaryBox.y, 'The second compaction follows the messages written after the first one.').toBeLessThan(secondRowBox.y)
  expect(secondRowBox.y, 'The second compaction comes before the message it was summarized into.').toBeLessThan(secondSummaryBox.y)
  await attachScreenshot(page, CASE, 'compaction-rows-of-an-older-page-between-their-messages')
  await attachElementScreenshot(firstRow, CASE, 'first-compaction-row-of-the-older-turn')

  const numbered = playhouse.cli('conversation', 'history', taskID)
  expect(timeline(numbered), 'Numbering keeps every message and compaction where history showed it.').toEqual(timeline(full))
  readPages(numbered, 'stored-page')
  expect(orderEvents().length, 'The conversation is numbered once, not on every read.').toBe(1)

  // A position a row's own payload carries no longer moves it: its stored place decides.
  conversationExecute(playhouse, `UPDATE conversation_activities SET payload = json_set(payload, '$.timelineOrder', 0)
    WHERE task_id = '${key}' AND id = ${sqlQuote(rows[0].id)}`)
  conversationExecute(playhouse, `UPDATE conversation_messages SET payload = json_set(payload, '$.timelineOrder', 0)
    WHERE task_id = '${key}' AND id = ${sqlQuote(full.messages[full.messages.length - 1].id)}`)
  const positioned = playhouse.cli('conversation', 'history', taskID)
  expect(timeline(positioned)).toEqual(timeline(full))
  readPages(positioned, 'stored-page')

  // A daemon numbers every conversation stored without places in the background, shortly after
  // its first history read of the store, without that conversation being read.
  await returnToBoard(page)
  // Without stored places a row's own position would order it again, so the positions written above go.
  conversationExecute(playhouse, `UPDATE conversation_messages SET payload = json_remove(payload, '$.timelineOrder'), seq = NULL WHERE task_id = '${key}'`)
  conversationExecute(playhouse, `UPDATE conversation_activities SET payload = json_remove(payload, '$.timelineOrder'), seq = NULL WHERE task_id = '${key}'`)
  expect(unplacedRows(), 'Every row of the conversation is stored without its place.').toBeGreaterThan(total)
  const otherID = playhouse.cli('task', 'create', '--title', 'Background numbering trigger', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary')).id
  // A fresh daemon (natively a new bridge service name): the window closes and the daemon stops,
  // so the relaunched window and the CLI reach a new one.
  await stopPlayhouse(playhouse, app)
  const eventsBefore = orderEvents().length
  const readsBefore = historyReads(playhouse, taskID).length
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title'), 'The relaunched app opens on the board.').toBeVisible({ timeout: 10_000 })
  expect(historyReads(playhouse, taskID).length, 'Relaunching reads no history of the conversation.').toBe(readsBefore)
  playhouse.cli('conversation', 'history', otherID)
  await expect.poll(() => orderEvents().length, { timeout: 30_000, message: 'The fresh daemon numbers the conversation in the background.' })
    .toBeGreaterThan(eventsBefore)
  expect(orderEvents().at(-1)?.trigger).toBe('background')
  expect(historyReads(playhouse, taskID).length, 'The conversation is numbered without being read.').toBe(readsBefore)
  expect(unplacedRows()).toBe(0)
  await expect.poll(() => playhouse.diagnostics().some(event => event.event === 'conversation.order.background' && event.numberedConversationCount === '1'), {
    timeout: 10_000, message: 'The background pass reports the conversation it numbered.'
  }).toBe(true)
  await openTask(page, title)
  await expect.poll(() => scrollValue(page), { timeout: 20_000, message: 'Reopening shows the newest page.' }).toMatch(new RegExp(` of ${total} messages$`))
  const reopenReads = historyReads(playhouse, taskID).slice(readsBefore)
  expect(reopenReads.some(read => read.source === 'stored-page'), 'Reopening reads the newest page by the stored order.').toBe(true)
  expect(reopenReads.some(read => read.source === 'composed'), 'Reopening never composes the whole conversation.').toBe(false)
  const background = playhouse.cli('conversation', 'history', taskID)
  expect(timeline(background)).toEqual(timeline(full))
  readPages(background, 'stored-page')
  expect(orderEvents().length, 'Reads after the background pass number nothing.').toBe(eventsBefore + 1)
})

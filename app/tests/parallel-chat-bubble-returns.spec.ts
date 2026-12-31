import { existsSync, writeFileSync } from 'node:fs'
import type { Locator } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import {
  anchorsHandle, box, bubbleButton, bubbleClose, chatElement, chatMessages, chatPages, chatPageSeparatorIsVisible, chatScroll, chatSidebar,
  chatStatus, fixtureTurns, historyTexts, insideChat, intersectsChat, openReturnedParallelPage, pageLabel, panelElement, parallelBubbles,
  placeholder, revealInChat, scrollChatUntilExists, sendInParallelFromChat, valueOf
} from './support/chat'
import { attachRegionScreenshot } from './support/chatPages'
import { expect, test } from './support/playhouse'
import { waitForStableFrame } from './support/transcript-live'

/** The element lies wholly inside the window's viewport. */
async function insideViewport(page: import('@playwright/test').Page, locator: Locator) {
  const frame = await locator.boundingBox()
  const size = page.viewportSize() ?? await page.evaluate(() => ({ width: window.innerWidth, height: window.innerHeight }))
  return !!frame && frame.x >= 0 && frame.y >= 0 && frame.x + frame.width <= size.width && frame.y + frame.height <= size.height
}

/**
 * Send in parallel from the standalone chat (ParallelChatBubblesView): a bubble beside the chat
 * answers on a page of its own while the chat goes on, then closes back into the chat at its
 * placeholder.
 *
 * As natively, the chat's own messages go through the chat composer's Send, Send in parallel
 * beside it, the Claude prompt suggestion shows as the chip above the chat's composer, and the
 * expanded bubble page's follow-up goes through that page's own composer. The page's header is
 * `conversation-title` rather than a task's `task-view-title`.
 */

const CASE = 'test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder'
const saladPrompt = 'Suggest a quick salad lunch.'
const saladAnswer = 'A Greek salad takes ten minutes.'
const soupPrompt = 'Suggest a quick soup supper.'
const soupAnswer = 'Tomato soup takes twenty minutes.'
const dressingPrompt = 'Add a dressing.'
const dressingAnswer = 'Lemon and olive oil.'
const jupiterPrompt = 'Name the largest moon of Jupiter.'
const jupiterAnswer = 'Ganymede is the largest moon of Jupiter.'
const pastaPrompt = 'Suggest a quick pasta dinner.'
const pastaAnswer = 'Cacio e pepe takes fifteen minutes.'
const tacoPrompt = 'Suggest a quick taco breakfast.'
const tacoAnswer = 'Egg tacos take five minutes.'

// case-contract: test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder | The standalone chat can ask a question in parallel: the CLI's chat bubble send, and in the chat the Send in parallel button beside Send, put the message on a new page of its own that runs in a parallel bubble, its own conversation with a fresh provider session that opens like a New page turn, while the chat itself stays free: a message sent in the chat while the bubble answers runs and finishes there at once. chat bubble list reports the bubble with its question, whether it is still answering, and the chat's turn that was last when it was sent; in the app the bubble floats out of the chat sidebar's right edge, below the board header, showing its question and a spinner, and the chat shows a small placeholder with the question where the bubble's page will return. Once answered, the bubble shows it is done and opens into a larger view of its own conversation, where a follow-up continues the bubble's page in the same provider session. Closing it removes the bubble and its placeholder and inserts the bubble's page, all its turns together, into the chat at that spot, keeping the chat's order by time without splitting a page: right after the turn that was last when it was sent, unless the chat went on with that turn's page, in which case it returns above that page, and never at or after the chat's current page. So a bubble sent on the current page returns above it, a bubble whose page the chat went on with and then left for a new page returns above that earlier page, and a bubble sent at the end of a page the chat then left returns between the two. The returned page belongs to the chat, is listed among the chat's pages in that place, its messages are filed on it, the page labels show it there and jumping to its label shows its window. Bubbles, placement and the merge are Playhouse-owned, and the bubble's turns run through the standalone chat's provider-neutral New page path, so one representative provider (Claude) covers the case. The standalone chat wraps a long native Claude suggestion onto two lines with the send arrow and edit button inside the chip. Its parallel bubble omits --prompt-suggestions. Parallel send consumes recalled pages and includes their messages in the bubble only.
test('test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder', async ({ playhouse }) => {
  test.setTimeout(420_000) // Nine Claude turns, three bubbles and their returns.
  const executable = playhouse.claudeFixture('claude-fixture-ui-parallel-bubbles')
  const longPrompt = 'Investigate why the new instances failed their health checks.'
  writeFileSync(executable + '.suggestion', longPrompt)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await page.getByTestId('chat-sidebar-button').click()
  await expect(chatSidebar(page)).toBeVisible({ timeout: 10_000 })
  await expect(chatElement(page, 'composer-send-in-parallel-button').locator('[data-asset="ParallelSendIcon"]')).toHaveCSS('mask-image', /^url\(/)
  const chatID: string = playhouse.cli('chat', 'open').id
  const composer = chatElement(page, 'message-composer')
  await expect(chatElement(page, 'model-prompt'), 'The empty main chat should finish loading before typing.').toBeVisible({ timeout: 15_000 })
  await expect(composer, 'The empty main chat shows its composer.').toBeVisible({ timeout: 15_000 })

  /** Sends in the chat and waits for the chat itself to finish, whatever bubbles still run. */
  async function sendInChat(prompt: string, expecting: string[]) {
    await expect(composer, 'The main chat composer should be visible.').toBeVisible({ timeout: 15_000 })
    await composer.click()
    await page.keyboard.type(prompt)
    await expect(composer, 'The composer holds the typed message.').toHaveText(prompt)
    const send = chatElement(page, 'send-message-button')
    await expect(send, 'Send is enabled for the typed message.').toBeEnabled({ timeout: 10_000 })
    await send.click()
    await expect.poll(() => historyTexts(playhouse, chatID), { timeout: 30_000, message: `The chat turn ${prompt} should finish.` }).toEqual(expecting)
    await expect(chatElement(page, 'pause-response-button'), `The chat itself is free after ${prompt}.`).toHaveCount(0, { timeout: 30_000 })
  }
  async function closeOf(prompt: string) {
    const close = bubbleClose(page, prompt)
    await expect(close, `The bubble ${prompt} has its close button.`).toBeAttached({ timeout: 15_000 })
    return close
  }
  const firstMessage = async (text: string) => (await chatMessages(page, text))[0]
  const lastMessage = async (text: string) => (await chatMessages(page, text)).at(-1)
  /** The placeholder ends above the first rendered message with `text`. */
  async function placeholderAbove(mark: Locator, text: string) {
    const message = await firstMessage(text)
    const [markFrame, messageFrame] = [await box(mark), message && await box(message)]
    return !!markFrame && !!messageFrame && markFrame.y + markFrame.height < messageFrame.y
  }

  await sendInChat(jupiterPrompt, [jupiterPrompt, jupiterAnswer])
  const suggestionChip = chatElement(page, 'prompt-suggestion-chip')
  await expect(suggestionChip).toHaveAttribute('aria-label', 'Send suggested prompt: ' + longPrompt, { timeout: 40_000 })
  const label = chatElement(page, 'prompt-suggestion-text')
  await expect(label).toHaveText(longPrompt)
  expect(await label.evaluate(el => el.clientHeight / parseFloat(getComputedStyle(el).lineHeight))).toBeCloseTo(2, 1)
  const chipPanel = suggestionChip.locator('xpath=ancestor::*[@data-atom="Panel"][1]')
  const bounds = await box(chipPanel)
  const arrow = await box(chatElement(page, 'prompt-suggestion-send-icon'))
  const edit = await box(chatElement(page, 'prompt-suggestion-edit-button'))
  const sidebarFrame = await box(chatSidebar(page))
  if (!bounds || !arrow || !edit || !sidebarFrame) throw new Error("Missing suggestion controls or sidebar")
  expect(bounds.x).toBeGreaterThanOrEqual(sidebarFrame.x)
  expect(bounds.x + bounds.width).toBeLessThanOrEqual(sidebarFrame.x + sidebarFrame.width)
  expect(arrow.x + arrow.width).toBeLessThanOrEqual(edit.x)
  expect(edit.x + edit.width).toBeLessThanOrEqual(bounds.x + bounds.width + 1)
  expect(playhouse.cli('conversation', 'suggestion', chatID)?.source, 'The standalone chat keeps a native Claude suggestion.').toBe('native')
  await attachScreenshot(page, CASE, 'Standalone Claude suggestion')
  await attachElementScreenshot(chipPanel, CASE, 'Standalone suggestion chip')
  const jupiterPageID: string = chatStatus(playhouse).activePage.id
  const firstJupiterTurn: string = (playhouse.cli('conversation', 'history', chatID).messages as any[]).at(-1).turnID
  expect(firstJupiterTurn).toBeTruthy()

  // Send in parallel: the bubble floats right of the chat with a spinner, and the chat keeps
  // a placeholder where its page will return: above the current page.
  writeFileSync(executable + '.hold-parallel-salad-lunch', 'Hold the salad bubble.\n')
  await sendInParallelFromChat(page, saladPrompt, async button => {
    await attachScreenshot(page, CASE, 'parallel-send-beside-send')
    await attachElementScreenshot(button, CASE, 'parallel-send-icon')
  })
  await expect.poll(() => existsSync(executable + '.parallel-salad-lunch-active'), {
    timeout: 30_000, message: 'The parallel turn is held.'
  }).toBe(true)
  const salad = bubbleButton(page, saladPrompt)
  await expect(salad, 'The bubble shows its question.').toBeVisible({ timeout: 10_000 })
  const saladClose = await closeOf(saladPrompt)
  const chatFrame = (await box(chatSidebar(page)))!
  const saladFrame = (await box(salad))!
  expect(saladFrame.x, "The bubble floats out of the chat's right edge.").toBeGreaterThanOrEqual(chatFrame.x + chatFrame.width)
  const header = (await box(page.getByRole('group', { name: 'Kanban header', exact: true })))!
  expect(saladFrame.y, `The bubble floats below the board header: bubble=${JSON.stringify(saladFrame)}`).toBeGreaterThanOrEqual(header.y + header.height)
  await expect(page.getByTestId('parallel-chat-bubble-progress').first(), 'The bubble shows a spinner while it answers.').toBeVisible({ timeout: 5_000 })
  expect(await valueOf(salad)).toBe('Answering')
  await expect(saladClose, "A bubble that is still answering can't close.").toBeDisabled()
  await expect(composer, 'The question leaves the composer.').toHaveText('')
  const listed = parallelBubbles(playhouse)[0]
  expect(listed.prompt).toBe(saladPrompt)
  expect(listed.isRunning).toBe(true)
  expect(listed.anchorTurnID, "The bubble returns relative to the chat's last turn when it was sent.").toBe(firstJupiterTurn)
  const saladID = listed.id
  const saladPlaceholder = placeholder(page, saladPrompt)
  await expect(saladPlaceholder, "The chat shows the bubble's placeholder.").toBeAttached({ timeout: 10_000 })
  await expect(saladPlaceholder.getByTestId('parallel-chat-placeholder-prompt'), "The placeholder shows the bubble's question.").toHaveText(saladPrompt)
  await expect.poll(() => placeholderAbove(saladPlaceholder, jupiterPrompt), { timeout: 10_000, message: "The placeholder sits above the chat's current page, where the bubble's page will return." }).toBe(true)
  await revealInChat(page, saladPlaceholder)
  expect(await insideChat(page, saladPlaceholder), 'The placeholder is visible after scrolling to it.').toBe(true)
  await attachScreenshot(page, CASE, 'parallel-bubble-1-running-with-placeholder')
  await attachElementScreenshot(page.getByTestId('parallel-chat-bubble').first(), CASE, 'parallel-bubble-1-running-close-up')
  await attachElementScreenshot(saladPlaceholder, CASE, 'parallel-bubble-1-placeholder-element')
  const currentPageQuestion = await firstMessage(jupiterPrompt)
  expect(currentPageQuestion, "The current page's question shows under the placeholder.").toBeTruthy()
  await attachRegionScreenshot(page, CASE, [saladPlaceholder, currentPageQuestion!], 'parallel-bubble-1-placeholder-close-up')

  // The chat answers at once while the bubble is still running, and the placeholder stays
  // above the page the chat goes on with.
  await sendInChat(jupiterPrompt, [jupiterPrompt, jupiterAnswer, jupiterPrompt, jupiterAnswer])
  await expect(page.getByTestId('parallel-chat-bubble-progress').first(), 'The bubble still answers.').toBeVisible()
  await expect.poll(async () => (await chatMessages(page, jupiterAnswer)).length, { timeout: 10_000 }).toBe(2)
  expect(await scrollChatUntilExists(page, saladPlaceholder)).toBe(true)
  await expect.poll(() => placeholderAbove(saladPlaceholder, jupiterPrompt), { timeout: 10_000, message: "The placeholder stays above the page's first turn." }).toBe(true)

  writeFileSync(executable + '.parallel-salad-lunch-release', '')
  await expect(page.getByTestId('parallel-chat-bubble-done'), 'The answered bubble shows it is done.').toBeVisible({ timeout: 30_000 })
  await expect(saladClose).toBeEnabled({ timeout: 10_000 })
  await expect(salad).toHaveAttribute('data-accessibility-value', 'Answered', { timeout: 10_000 })
  const fresh = fixtureTurns(executable, saladPrompt).at(-1)!
  expect(fresh, 'The fixture recorded the bubble turn.').toBeTruthy()
  expect(fresh.arguments as string[]).not.toContain('--prompt-suggestions')
  const jupiterSession = fixtureTurns(executable, jupiterPrompt).at(-1)?.sessionID
  expect(jupiterSession).toBeTruthy()
  expect(fresh.resumed, 'The bubble starts a provider session of its own.').toBe(false)
  expect(fresh.sessionID).not.toBe(jupiterSession)

  // The answered bubble opens into its own conversation; a follow-up stays on its page.
  await salad.click()
  const panel = page.getByTestId('parallel-chat-panel')
  await expect(panel, 'The bubble opens into a larger view.').toBeVisible({ timeout: 10_000 })
  const panelShows = (text: string) => panel.locator(`[role="group"][aria-label*=${JSON.stringify(text)}]`).first()
  await expect(panelShows(saladAnswer), "The larger view shows the bubble's answer.").toBeVisible({ timeout: 15_000 })
  const panelComposer = panelElement(page, 'message-composer')
  await expect(panelComposer, 'The expanded page has its own composer.').toBeVisible({ timeout: 10_000 })
  await expect(panelElement(page, 'composer-send-in-parallel-button'), "A bubble doesn't open bubbles of its own.").toHaveCount(0)
  const back = panelElement(page, 'back-to-board-button')
  await expect(back).toBeVisible({ timeout: 10_000 })
  await expect(panelElement(page, 'conversation-title')).toBeVisible()
  await expect(back).toHaveAttribute('aria-label', 'Back to the bubble')
  for (const identifier of ['parallel-chat-panel-title', 'parallel-chat-panel-collapse', 'parallel-chat-panel-close']) {
    await expect(panelElement(page, identifier), 'The expanded page uses only its page header.').toHaveCount(0)
  }
  await attachScreenshot(page, CASE, 'parallel-bubble-page-navigation')
  await attachElementScreenshot(panel, CASE, 'parallel-bubble-page-navigation-detail')
  await back.click()
  await expect(panel, 'Back returns to the bubble.').toHaveCount(0, { timeout: 10_000 })
  await expect(salad).toBeVisible()
  await expect(saladPlaceholder, 'Back keeps its placeholder.').toBeAttached()
  await salad.click()
  await expect(panel).toBeVisible({ timeout: 10_000 })
  await expect(panelComposer).toBeVisible({ timeout: 10_000 })
  await panelComposer.click()
  await page.keyboard.type(dressingPrompt)
  const panelSend = panelElement(page, 'send-message-button')
  await expect(panelSend, "The expanded page's Send button fits on the display.").toBeVisible({ timeout: 10_000 })
  await expect(panelSend).toBeEnabled({ timeout: 10_000 })
  expect(await insideViewport(page, panelSend), "The expanded page's Send button fits on the display.").toBe(true)
  await panelSend.click()
  await expect.poll(() => historyTexts(playhouse, saladID), { timeout: 30_000, message: "The follow-up continues the bubble's conversation." })
    .toEqual([saladPrompt, saladAnswer, dressingPrompt, dressingAnswer])
  await expect(panelShows(dressingAnswer), "The larger view shows the follow-up's answer.").toBeVisible({ timeout: 15_000 })
  const followUp = fixtureTurns(executable, dressingPrompt).at(-1)!
  expect(followUp.resumed).toBe(true)
  expect(followUp.sessionID).toBe(fresh.sessionID)
  await attachScreenshot(page, CASE, 'parallel-bubble-3-follow-up')
  await back.click()
  await expect(panel).toHaveCount(0, { timeout: 15_000 })
  await expect(saladClose, 'The answered page returns to a bubble with an available close action.').toBeVisible()
  await expect(saladClose).toBeEnabled()
  expect(await waitForStableFrame(saladClose)).toBe(true)

  // Closing the bubble returns the page above the page the chat kept adding to.
  await saladClose.click()
  await expect(salad, 'The bubble goes away.').toHaveCount(0, { timeout: 20_000 })
  await expect(saladPlaceholder, 'Its placeholder goes away.').toHaveCount(0, { timeout: 20_000 })
  await expect(panel, 'Its larger view goes away.').toHaveCount(0)
  const saladTexts = [saladPrompt, saladAnswer, dressingPrompt, dressingAnswer]
  await expect.poll(() => historyTexts(playhouse, chatID), { timeout: 20_000, message: "The bubble's page returns above the chat's page." })
    .toEqual([...saladTexts, jupiterPrompt, jupiterAnswer, jupiterPrompt, jupiterAnswer])
  expect(parallelBubbles(playhouse)).toEqual([])
  const pages = chatPages(playhouse)
  const saladPage = pages.find(item => item.title === 'Salad lunch')
  expect(saladPage).toBeTruthy()
  const saladPageID: string = saladPage!.id
  expect(saladPage!.chatID).toBe('default')
  expect(pages.map(item => item.id)).toEqual([jupiterPageID, saladPageID])

  // The page labels list it above the chat's page, and jumping to it shows its window.
  const handle = anchorsHandle(page)
  await expect(handle).toBeVisible({ timeout: 5_000 })
  await handle.hover()
  await expect(handle).toHaveAttribute('data-accessibility-value', 'open', { timeout: 5_000 })
  // Keep the labels open while clicking the bubble stack: hover-only labels change the
  // sidebar width as the pointer leaves them.
  await handle.click()
  await expect(handle).toHaveAttribute('data-accessibility-value', 'locked', { timeout: 5_000 })
  const saladLabel = pageLabel(page, saladPageID)
  const jupiterLabel = pageLabel(page, jupiterPageID)
  await expect(saladLabel, 'The page labels show the returned page.').toBeVisible({ timeout: 10_000 })
  await expect(jupiterLabel).toBeVisible({ timeout: 5_000 })
  const [saladLabelFrame, jupiterLabelFrame] = [(await box(saladLabel))!, (await box(jupiterLabel))!]
  expect(saladLabelFrame.y + saladLabelFrame.height / 2, "The returned page's label sits above the chat's page.")
    .toBeLessThan(jupiterLabelFrame.y + jupiterLabelFrame.height / 2)
  expect(await valueOf(saladLabel), 'The chat opens on its newest page.').not.toBe('current')
  await attachScreenshot(page, CASE, 'parallel-bubble-4-returned-with-labels')
  await attachElementScreenshot(page.getByTestId('chat-page-anchors'), CASE, 'parallel-bubble-4-labels-close-up')
  await attachElementScreenshot(saladLabel, CASE, 'parallel-bubble-4-returned-label-element')
  await saladLabel.click()
  await expect.poll(async () => {
    const saladMessage = await firstMessage(saladPrompt)
    return !!saladMessage && await valueOf(saladLabel) === 'current' && await chatPageSeparatorIsVisible(page, 'Salad lunch')
      && await intersectsChat(page, saladMessage)
  }, { timeout: 15_000, message: 'Jumping to the returned page shows it from its first message.' }).toBe(true)
  await expect.poll(async () => {
    const [prompt, reply] = [await firstMessage(saladPrompt), await firstMessage(saladAnswer)]
    if (!prompt || !reply) return false
    const [promptFrame, replyFrame] = [(await box(prompt))!, (await box(reply))!]
    return promptFrame.y + promptFrame.height < replyFrame.y && await intersectsChat(page, reply)
  }, { timeout: 10_000, message: 'The returned page displays its question and answer in order.' }).toBe(true)
  await attachScreenshot(page, CASE, 'parallel-bubble-4-jumped-to-returned-page')

  // A bubble whose page the chat goes on with and then leaves returns above that page; a
  // bubble sent at the end of a page the chat then leaves returns between the two pages.
  await page.getByTestId(`chat-page-recall-${saladPageID}`).click()
  const chip = page.getByTestId(`composer-recalled-page-${saladPageID}`)
  await expect(chip).toBeVisible()
  await sendInParallelFromChat(page, soupPrompt)
  await expect(chip).toHaveCount(0)
  const soup = bubbleButton(page, soupPrompt)
  await expect(soup).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => parallelBubbles(playhouse)[0]?.isRunning, { timeout: 30_000, message: 'The soup bubble answers.' }).toBe(false)
  expect(fixtureTurns(executable, soupPrompt).at(-1)?.userText).toContain(saladAnswer)
  const jupiterTexts = [jupiterPrompt, jupiterAnswer, jupiterPrompt, jupiterAnswer, jupiterPrompt, jupiterAnswer]
  await sendInChat(jupiterPrompt, [...saladTexts, ...jupiterTexts])
  expect(fixtureTurns(executable, jupiterPrompt).at(-1)?.userText).not.toContain(saladAnswer)
  await sendInParallelFromChat(page, tacoPrompt)
  const taco = bubbleButton(page, tacoPrompt)
  await expect(taco).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => {
    const bubbles = parallelBubbles(playhouse)
    return bubbles.length === 2 && bubbles.every(bubble => bubble.isRunning === false)
  }, { timeout: 30_000, message: 'The taco bubble answers.' }).toBe(true)
  const newPage = chatElement(page, 'new-chat-page-button')
  await expect(newPage).toBeVisible({ timeout: 10_000 })
  await newPage.click()
  await expect(chatElement(page, 'new-chat-page-separator'), 'The next message starts a new page.').toBeVisible()
  await sendInChat(pastaPrompt, [...saladTexts, ...jupiterTexts, pastaPrompt, pastaAnswer])
  const soupPlaceholder = placeholder(page, soupPrompt)
  const tacoPlaceholder = placeholder(page, tacoPrompt)
  // At the bottom, the taco placeholder sits between the page it was sent at the end of and
  // the new page.
  expect(await scrollChatUntilExists(page, tacoPlaceholder)).toBe(true)
  await expect.poll(async () => {
    const [mark, lastJupiter, pasta] = [await box(tacoPlaceholder), await lastMessage(jupiterAnswer), await firstMessage(pastaPrompt)]
    if (!mark || !lastJupiter || !pasta) return false
    const [jupiterFrame, pastaFrame] = [(await box(lastJupiter))!, (await box(pasta))!]
    return mark.y > jupiterFrame.y + jupiterFrame.height && mark.y + mark.height < pastaFrame.y
  }, { timeout: 15_000, message: 'The taco placeholder sits between the two pages.' }).toBe(true)
  const pastaQuestion = await firstMessage(pastaPrompt)
  expect(pastaQuestion, "The new page's question shows under the taco placeholder.").toBeTruthy()
  await attachRegionScreenshot(page, CASE, [tacoPlaceholder, pastaQuestion!], 'parallel-bubble-5-taco-placeholder-close-up')
  // Jumping to the page the chat went on with shows the soup placeholder above it.
  if (await handle.isVisible()) await handle.hover()
  await expect(jupiterLabel).toBeVisible({ timeout: 10_000 })
  await jupiterLabel.click()
  await expect.poll(async () => {
    const [mark, firstJupiter] = [await box(soupPlaceholder), await firstMessage(jupiterPrompt)]
    if (!mark || !firstJupiter) return false
    return await valueOf(jupiterLabel) === 'current' && mark.y + mark.height < (await box(firstJupiter))!.y
  }, { timeout: 15_000, message: 'The soup placeholder sits above the page the chat went on with.' }).toBe(true)
  await attachScreenshot(page, CASE, 'parallel-bubble-5-soup-placeholder-above-page')
  // Unlock and fold the labels before closing the bubbles, so their extra width doesn't move them.
  expect(await valueOf(handle), 'The labels are still locked open from the jump above.').toBe('locked')
  await handle.click()
  await expect.poll(() => valueOf(handle), { timeout: 5_000, message: 'Clicking the locked handle unlocks the labels.' }).not.toBe('locked')
  await chatElement(page, 'message-composer').hover()
  await expect(handle, 'Moving off the unlocked labels folds them.').toHaveAttribute('data-accessibility-value', 'folded', { timeout: 5_000 })
  for (const prompt of [soupPrompt, tacoPrompt]) {
    const close = await closeOf(prompt)
    await expect(close).toBeEnabled({ timeout: 10_000 })
    await expect(close).toBeVisible()
    expect(await waitForStableFrame(close)).toBe(true)
    await close.click()
    await expect(bubbleButton(page, prompt), `Closing ${prompt} returns its page.`).toHaveCount(0, { timeout: 20_000 })
  }
  await expect.poll(async () => parallelBubbles(playhouse).length === 0 && await soupPlaceholder.count() === 0 && await tacoPlaceholder.count() === 0,
    { timeout: 20_000 }).toBe(true)
  await expect.poll(() => historyTexts(playhouse, chatID), { timeout: 20_000, message: 'Both pages return to their spots.' })
    .toEqual([...saladTexts, soupPrompt, soupAnswer, ...jupiterTexts, tacoPrompt, tacoAnswer, pastaPrompt, pastaAnswer])
  const finalPages = chatPages(playhouse)
  const titles = finalPages.map(item => item.title as string)
  expect(titles.length).toBe(5)
  expect(titles[0]).toBe('Pasta dinner')
  expect(titles[1]).toBe('Taco breakfast')
  expect(finalPages[2].id).toBe(jupiterPageID)
  expect(titles.slice(3)).toEqual(['Soup supper', 'Salad lunch'])
  const tacoPageID: string = finalPages[1].id
  await openReturnedParallelPage(page, tacoPageID, 'Taco breakfast')
  expect(await chatScroll(page).count()).toBe(1)
  await attachScreenshot(page, CASE, 'parallel-bubble-6-returned-in-order')
})

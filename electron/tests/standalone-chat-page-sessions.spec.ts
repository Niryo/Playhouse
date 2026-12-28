import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  answerTurns, appendedSystemPrompt, chatID, chatScroll, openChatSidebar, pageMessages, scanChat, sendChatFromComposer, separatorShows, turnEndingWith,
  turnsHolding, waitForActivePage
} from './support/chatTurns'
import { addCommentFromSelection, selectText } from './support/comments'
import { revealInConversation } from './support/transcript-history'
import { revealWholeTranscript } from './support/transcript'
import { transcriptMessage, noTurnIsRunning } from './support/transcript-live'

const CASE = 'test_standalone_chat_page_sessions_isolate_context'

// case-contract: test_standalone_chat_page_sessions_isolate_context | Each standalone chat page is its own provider session: the first turn of a page starts a fresh session carrying the system prompt, which explains the page metadata header and tells the agent to run chat page read only for a page the message continues, plus a Playhouse page metadata header, never a User line, that names the current page by title and ID with a shortened excerpt of its latest exchange and lists recent pages newest first by title and ID only. Later turns on that page resume it without repeating the header, and a different page never shares it, so an earlier page's turns never reach a later page. An annotation that quotes an earlier page carries that whole page into the current turn, marked as a Playhouse page. A page whose latest answer is long sends only the start of that answer, and the agent loads the whole page itself with the real chat page read command. Rotating sessions still leaves every page's messages visible in the transcript.
test('test_standalone_chat_page_sessions_isolate_context', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-chat-page-sessions')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  const chat = chatID(playhouse)
  const userText = (turn: Record<string, any>) => String(turn.userText ?? '')

  const sendFromSidebar = (text: string) => sendChatFromComposer(page, playhouse, text, () => turnsHolding(executable, text))
  await sendFromSidebar('Tell me about volcanoes')
  const volcanoes = await waitForActivePage(playhouse, 'Volcanoes')
  await sendFromSidebar("Tell me about Saturn's rings")
  const saturn = await waitForActivePage(playhouse, 'Saturn Rings')
  await sendFromSidebar('One more thought about Saturn')
  await waitForActivePage(playhouse, 'Saturn Rings')

  const first = turnEndingWith(executable, 'Tell me about volcanoes')
  const second = turnEndingWith(executable, "Tell me about Saturn's rings")
  const third = turnEndingWith(executable, 'One more thought about Saturn')
  // The turn that opens a page still answers in the page it was sent into; only once the
  // classifier moves it does the next turn get that new page's own session.
  expect(second.sessionID, 'One page answers in one session.').toBe(first.sessionID)
  expect(third.sessionID, "A different page must never share another page's provider session.").not.toBe(first.sessionID)
  for (const pageTurn of [first, third]) {
    expect(pageTurn.resumed, "A page's first turn starts that page's own session.").toBe(false)
    expect(appendedSystemPrompt(pageTurn), 'Every page session must carry the standalone chat system prompt.').toContain('chat page close-turn')
  }
  expect(second.resumed, 'A turn sent into an existing page resumes its session.').toBe(true)
  const volcanoesID: string = volcanoes.id, saturnID: string = saturn.id
  const thirdInstructions = appendedSystemPrompt(third)
  expect(thirdInstructions, 'The chat instructions explain the page metadata header.').toContain('Playhouse page metadata block')
  expect(thirdInstructions, 'The chat instructions tell the agent to load a continued page itself.')
    .toContain('chat page read <page-id> to load that page before answering')
  const thirdText = userText(third)
  expect(thirdText, "A fresh page session gets its own page's latest exchange as an excerpt.").toContain("User: Tell me about Saturn's rings")
  expect(thirdText).toContain("Playhouse chat page metadata, not part of the user's message.")
  expect(thirdText, 'The header names the current page by title and ID.').toContain(`Current page: "Saturn Rings" (id: ${saturnID}, `)
  expect(thirdText, 'The header lists earlier pages by title and ID.').toContain(`Recent pages, newest first:\n- "Volcanoes" (id: ${volcanoesID}, `)
  expect(thirdText, 'A page title is never written as a user line.').not.toContain('[Page:')
  expect(thirdText, "An earlier page's turns are never sent as context for a later page, only its title and ID.").not.toContain('Tell me about volcanoes')

  await sendFromSidebar('Another thought about Mars')
  await waitForActivePage(playhouse, 'Saturn Rings')
  const fourth = turnEndingWith(executable, 'Another thought about Mars')
  expect(fourth.sessionID, 'The same page keeps one session.').toBe(third.sessionID)
  expect(fourth.resumed, 'A continuing turn resumes the page\'s session.').toBe(true)
  expect(userText(fourth), 'A resumed page session must not repeat its page context.').not.toContain('<playhouse-handoff-context>')

  // Commenting on a message from an earlier page must carry that page into this turn.
  expect(pageMessages(playhouse, volcanoesID).length, 'The earlier page should still hold its own turns.').toBeGreaterThan(0)
  const historyMessages: any[] = playhouse.cli('conversation', 'history', chat).messages ?? []
  const volcanoMessage = historyMessages.find(message => message.text === 'Tell me about volcanoes')
  expect(volcanoMessage, "The earlier page's message should still be in the visible transcript.").toBeTruthy()
  const volcanoView = page.getByTestId(`user-message-${volcanoMessage.id}`)
  expect(await scanChat(page, async () => (await volcanoView.count()) > 0), "An earlier page's message stays visible after rotation.").toBe(true)
  // Driven through the visible select -> Add comment -> send flow, so the composer's own
  // annotation-to-page mapping is what is exercised.
  expect(await revealInConversation(page, volcanoView), "The earlier page's message should scroll fully into view before it is selected.").toBe(true)
  await selectText(page, volcanoView, undefined, { scroll: false })
  // The selection pill's Comment opens the comment popover; its arrow adds a comment on a user message.
  await addCommentFromSelection(page, 'What did we say before?')
  await expect(page.getByTestId('send-message-button'), 'A comment alone should be sendable.').toBeEnabled({ timeout: 5_000 })
  await expect(page.getByTestId('pending-comment-count'), 'The arrow adds exactly one comment on a user message.').toContainText('1 comment', { timeout: 5_000 })
  const annotatedBefore = turnsHolding(executable, 'What did we say before?')
  await page.getByTestId('send-message-button').click()
  await expect.poll(async () => turnsHolding(executable, 'What did we say before?') > annotatedBefore && await noTurnIsRunning(playhouse, page), {
    timeout: 30_000, message: 'The annotated turn should finish.'
  }).toBe(true)
  await waitForActivePage(playhouse, 'Saturn Rings')
  const annotated = answerTurns(executable).filter(turn => userText(turn).includes('What did we say before?')).at(-1)
  expect(annotated, 'The annotated turn never reached the provider.').toBeTruthy()
  const annotatedText = userText(annotated!)
  expect(annotatedText, 'A page quoted by a comment travels whole with the turn that quotes it.').toContain('User: Tell me about volcanoes')
  expect(annotatedText, 'An attached page is marked as a Playhouse page, not as a user line.').toContain(`Playhouse page "Volcanoes" (id: ${volcanoesID}, `)
  expect(annotatedText).not.toContain('[Page:')

  // A page whose answer is long: the next turn, in that page's fresh session, gets only a
  // shortened excerpt of the latest exchange, and loads the whole page with chat page read.
  await sendFromSidebar('Open a lava page long-answer-page:Lava-Flows')
  const lavaID: string = (await waitForActivePage(playhouse, 'Lava Flows')).id
  const recall = `recall-earlier-pages page-id:${lavaID}`
  await sendFromSidebar(recall)
  await waitForActivePage(playhouse, 'Lava Flows')
  const recalled = turnEndingWith(executable, recall)
  expect(recalled.resumed, "The new page's first turn starts that page's own session.").toBe(false)
  const header = userText(recalled)
  expect(header).toContain(`Current page: "Lava Flows" (id: ${lavaID}, `)
  const saturnLine = header.indexOf(`- "Saturn Rings" (id: ${saturnID}, `)
  const volcanoesLine = header.indexOf(`- "Volcanoes" (id: ${volcanoesID}, `)
  expect(saturnLine, 'Recent pages are listed.').toBeGreaterThanOrEqual(0)
  expect(volcanoesLine).toBeGreaterThanOrEqual(0)
  expect(saturnLine, 'Recent pages are listed newest first.').toBeLessThan(volcanoesLine)
  expect(header, 'The excerpt keeps the start of the latest answer.').toContain('Claude: Lava Flows full answer: lava detail')
  expect(header, 'A long answer is shortened in the excerpt.').toContain(' […]')
  expect(header, 'The whole answer is not sent until the agent reads the page.').not.toContain('END-OF-LONG-ANSWER')
  expect(header, 'Only the latest exchange is excerpted.').not.toContain('Lava Flows opening note.')
  expect(header, "Another page's turns never travel with the header.").not.toContain('One more thought about Saturn')
  expect(header.length - recall.length, 'The header stays small however long the page is.').toBeLessThan(3_500)
  const reads = ((recalled.reportCommands ?? []) as any[]).filter(entry => String(entry.command ?? '').includes(' chat page read '))
  expect(reads.length, 'The agent loads the continued page itself.').toBe(1)
  const loaded = JSON.parse(String(reads[0].output)).result
  expect(loaded.page?.id).toBe(lavaID)
  expect((loaded.messages ?? []).some((message: any) => String(message.text ?? '').endsWith('END-OF-LONG-ANSWER')),
    'chat page read returns the whole page, long answer included.').toBe(true)

  // The transcript renders a window that starts at the latest turn, so earlier pages are
  // revealed before checking that rotating sessions kept every one of them.
  await expect(chatScroll(page)).toBeAttached()
  await revealWholeTranscript(page)
  // Earlier pages render only near the viewport, so each check scans the transcript.
  expect(await scanChat(page, () => separatorShows(page, 'Volcanoes')), 'Rotating sessions must not hide earlier pages.').toBe(true)
  expect(await scanChat(page, () => separatorShows(page, 'Saturn Rings'))).toBe(true)
  expect(await scanChat(page, () => separatorShows(page, 'Lava Flows'))).toBe(true)
  expect(await scanChat(page, async () => (await transcriptMessage(page, 'Tell me about volcanoes').count()) > 0),
    'Earlier pages stay visible in the chat transcript.').toBe(true)
  await attachScreenshot(page, CASE, 'Standalone chat pages keep separate sessions')
})

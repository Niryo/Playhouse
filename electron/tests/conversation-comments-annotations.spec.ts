import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import {
  addCommentFromSelection, commentText, expectGrayBorderedUserBubble, orangeFillRatio, orangePixels, paintedRanges, selectText,
  waitForSelectionActionsPill
} from './support/comments'
import { blueGlyphExtent } from './support/b-conversation'
import { expect, test } from './support/playhouse'
import { useDefaultParent } from './support/panels'
import { openTask, ordinaryMessages, returnToBoard, revealWholeTranscript, scrollView } from './support/transcript'
import { frame, revealInConversation, scrollTranscriptUntilExists } from './support/transcript-history'
import { waitForStableFrame } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'

/**
 * Ordered comments on conversation text and the numbered replies to them (PlayhouseUITests+Cases14).
 *
 * Selections, the selection pill, the comment popover, the side chat bubble, the composer chip,
 * the restored highlights and the reply's numbered comment labels with their hover hint are the
 * native steps in the window, and the composer sends the pending comments (in Goal-entry mode
 * first, which they take precedence over, then a comment-only send). The hint's timing is measured in the page (the pointer entering the label
 * and the hint appearing) rather than from the window server's window list.
 */

const CASE = 'test_conversation_adds_ordered_text_annotations'

// case-contract: test_conversation_adds_ordered_text_annotations | Selecting text in assistant and user messages, including wrapped multiline selections, shows a divided pill above the selected lines, Comment on the left and Side chat on the right, which opens nothing until clicked; Side chat opens the side chat bubble at the selected lines, and Comment opens a comment popover whose field, with the placeholder "Add an optional comment…", adds what is typed as a comment on the selection with its arrow or Return, closes, and never sends it to a side chat. Added ranges render orange and persist after reopening. The composer shows the pending comment count. Structurally recognized comment context is hidden while similar ordinary text remains visible; comments are sent in insertion order with source ranges alongside ordinary composer text. Multiple comments can be added before one send, comment-only sends are enabled, and closing the popover with Escape leaves none to submit. Pending comments take precedence over Goal-entry mode: submission sends them to the conversation, exits Goal-entry mode, and does not store the comment payload as a Goal objective. The agent is instructed to start each comment response line with the provider-neutral indexed protocol marker; the transcript renders that marker as a numbered prefix (1., 2.) whose hover opens a medium-sized hint with highlighted text and the user's comment, truncating long values while keeping them identifiable. The serialized payload and ordered response survive CLI/XPC history reload. Legacy Codex markers, response-annotations payloads, and annotation fields still restore their reply details. Consecutive paragraphs, headings, and list items of a reply form one selectable text: the comment reply's lines share one text with a paragraph each, and selecting across them adds one comment that highlights every covered paragraph, records the block it ends in alongside its start block and offsets (a comment inside one block keeps the original source fields), and is restored after reopening the conversation; the cross-block source survives CLI/XPC history reload. User messages render in a neutral gray, input-style bubble with a thin light border and light text rather than the blue accent fill.
test('test_conversation_adds_ordered_text_annotations', async ({ playhouse }) => {
  test.setTimeout(420_000) // It walks thirteen comment, popover and restore states.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('goal-success')
  const fixtureState = join(playhouse.dataDirectory, 'comment-goal-fixture-state')
  mkdirSync(fixtureState, { recursive: true })
  playhouse.env.PLAYHOUSE_E2E_FIXTURE_STATE_DIRECTORY = fixtureState
  const parent = useDefaultParent(playhouse)
  let app = await playhouse.launch()
  let page: Page = await app.firstWindow()
  const taskID = playhouse.createTaskFixture('Comment source', { roots: [join(parent, 'primary')] })
  const sourceText = 'Long response fixture input. A user message with selectable words. Literal # Response comments: stays visible. ' +
    'Additional context spans across multiple visual lines. '.repeat(5)
  playhouse.cli('conversation', 'send', taskID, '--message', sourceText)
  const legacyComment = 'A detail from older saved history'
  const legacyPayload = JSON.stringify([{
    text: 'legacy highlighted words', annotation: legacyComment, source: { messageId: 'legacy-source', blockID: 0, startOffset: 0, endOffset: 24 }
  }])
  const legacyPrompt = '# Response annotations:\nThe following JSON contains comments on selected conversation text, in array order.\n' +
    `<response-annotations>${legacyPayload}</response-annotations>`
  playhouse.cli('conversation', 'send', taskID, '--message', legacyPrompt)
  const messages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const sourceID: string = messages.find(message => message.role === 'user').id
  const assistantMessage = messages.find(message => message.role === 'assistant')
  const assistantID: string = assistantMessage.id
  expect(String(assistantMessage.text ?? '')).not.toBe('')
  // Double-clicking the first word selects it in one step.
  const userSelection = 'Long'
  let assistantSelection = ''
  await openTask(page, 'Comment source')
  const legacyID: string = messages.find(message => message.role === 'assistant' && String(message.text ?? '').includes('legacy highlighted words')).id
  const legacyLink = () => page.getByTestId(`assistant-message-${legacyID}`).getByTestId('response-comment-label')
  const hint = () => page.getByTestId('response-comment-hover-card')
  await expect(legacyLink()).toHaveText('Comment 1', { timeout: 5_000 })
  // The opened transcript is still pinning its latest turn; a moving row misses the pointer.
  expect(await waitForStableFrame(legacyLink()), 'The seeded comment link should stop moving before it is hovered.').toBe(true)
  expect((await blueGlyphExtent(legacyLink())).height, 'The comment label should render in blue glyphs.').toBeGreaterThan(3)
  const center = async (element: Locator) => { const box = (await frame(element))!; return { x: box.x + box.width / 2, y: box.y + box.height / 2, box } }
  const marker = await center(legacyLink())
  const legacyReply = (await frame(page.getByTestId(`assistant-message-${legacyID}`)))!
  // Outside the label, on the reply's own text.
  const offComment = { x: legacyReply.x + legacyReply.width * 0.1, y: marker.y }

  // The pointer entering a label and the hint appearing, timed in the page.
  async function startHintProbe() {
    await page.evaluate(() => {
      const probe = { entered: undefined as number | undefined, shown: undefined as number | undefined }
      ;(window as any).__hintProbe = probe
      const card = () => document.querySelector('[data-testid="response-comment-hover-card"]')
      document.addEventListener('mouseover', event => {
        if (probe.entered === undefined && (event.target as Element | null)?.closest?.('[data-testid="response-comment-label"]')) probe.entered = performance.now()
      }, true)
      const observer = new MutationObserver(() => { if (probe.shown === undefined && card()) { probe.shown = performance.now(); observer.disconnect() } })
      observer.observe(document.body, { childList: true, subtree: true })
    })
  }
  const hintProbe = () => page.evaluate(() => (window as any).__hintProbe as { entered?: number; shown?: number })

  await page.mouse.move(offComment.x, offComment.y)
  await expect(hint()).toHaveCount(0)
  await startHintProbe()
  await page.mouse.move(marker.x, marker.y)
  await expect(hint(), 'Hovering the comment label should open its hint.').toBeVisible({ timeout: 5_000 })
  const timed = await hintProbe()
  expect(timed.entered, 'The pointer must reach the comment label.').toBeDefined()
  expect(timed.shown, 'The probe must observe the hint.').toBeDefined()
  expect(timed.shown! - timed.entered!, 'The hint should wait about 200 ms after pointer entry.').toBeGreaterThanOrEqual(190)
  await attachScreenshot(page, CASE, 'Focused seeded response comment hover popover')
  await expect(hint()).toHaveAttribute('aria-label', /legacy highlighted words/)
  await expect(hint()).toHaveAttribute('aria-label', new RegExp(legacyComment))
  const hintBox = (await frame(hint()))!
  const labelBox = (await frame(legacyLink()))!
  expect(Math.abs(hintBox.y + hintBox.height - labelBox.y), 'The hint should open just above its label.').toBeLessThanOrEqual(4)
  expect(Math.abs(hintBox.x + hintBox.width / 2 - (labelBox.x + labelBox.width / 2)), 'The hint should be centred on its label.').toBeLessThanOrEqual(16)
  await page.mouse.move(offComment.x, offComment.y)
  await expect(hint(), 'The comment hint should close as soon as the pointer leaves its link.').toHaveCount(0, { timeout: 200 })
  // A brief hover, left before the delay expires, shows no late hint.
  await startHintProbe()
  await page.mouse.move(marker.x, marker.y)
  await page.waitForTimeout(40)
  await page.mouse.move(offComment.x, offComment.y)
  const left = await page.evaluate(() => performance.now())
  await page.waitForTimeout(250)
  const brief = await hintProbe()
  expect(brief.entered, 'Brief hover must reach the comment label.').toBeDefined()
  expect(left - brief.entered!, 'The pointer must leave before the hover delay expires.').toBeLessThan(200)
  expect(brief.shown, 'A brief hover should not show a late hint.').toBeUndefined()
  await expect(hint(), 'A brief hover should not show a late hint after exit.').toHaveCount(0)
  // The label's whole line box takes the hover, up to its top and bottom edges.
  for (const edgeY of [marker.box.y + 1, marker.box.y + marker.box.height - 1]) {
    await page.mouse.move(marker.x, edgeY)
    await expect(hint(), "The label's edge should trigger the comment hint.").toBeVisible({ timeout: 5_000 })
    await page.mouse.move(offComment.x, offComment.y)
    await expect(hint(), 'The comment hint should close after leaving its label.').toHaveCount(0, { timeout: 200 })
  }

  await attachScreenshot(page, CASE, 'Comment test conversation before hover')
  await revealWholeTranscript(page)
  const userView = () => page.getByTestId(`user-message-${sourceID}`)
  expect(await scrollTranscriptUntilExists(page, userView())).toBe(true)
  // The message is the transcript's first, so its top is the transcript's.
  await scrollView(page).evaluate(element => { element.scrollTop = 0 })
  expect(await waitForStableFrame(userView()), "The first message should settle at the transcript's top.").toBe(true)
  const transcriptBox = (await scrollView(page).boundingBox())!
  const userBox = (await frame(userView()))!
  expect(userBox.y + userBox.height / 2, 'The earlier user message should be visible before selecting its text.').toBeGreaterThan(transcriptBox.y + 20)
  const userBubble = commentText(userView())
  await attachElementScreenshot(userView(), CASE, 'User message bubble element')
  await expectGrayBorderedUserBubble(userBubble)
  await attachScreenshot(page, CASE, 'User message gray bordered bubble')
  await selectText(page, userView())
  expect((await frame(userBubble))!.height, 'The selected text should wrap across multiple lines.').toBeGreaterThan(40)
  // The multiline selection's divided pill is centred above it; this message is the transcript's
  // first, at its top edge, where the pill is pinned inside the transcript's top edge instead.
  const selectionTop = await page.evaluate(() => window.getSelection()!.getRangeAt(0).getBoundingClientRect().top)
  expect(selectionTop, "The transcript's first message should start at its top edge.").toBeLessThan(transcriptBox.y + 45)
  const initialPill = await waitForSelectionActionsPill(page)
  const pillBox = (await frame(initialPill.pill))!
  expect(pillBox.y + pillBox.height, 'The selection pill should sit above the selected text.').toBeLessThanOrEqual(selectionTop + 8)
  expect(pillBox.y >= transcriptBox.y && pillBox.y + pillBox.height <= transcriptBox.y + transcriptBox.height,
    `The pill should be pinned inside the transcript (pill ${JSON.stringify(pillBox)}, transcript ${JSON.stringify(transcriptBox)}).`).toBe(true)
  await page.waitForTimeout(800)
  await expect(page.getByTestId('side-chat-bubble'), 'A selection alone opens nothing.').toHaveCount(0)
  await expect(page.getByTestId('comment-popover'), 'A selection alone opens nothing.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'Comment and Side chat pill above a multiline selection')
  await expect(initialPill.pill, 'The Comment and Side chat actions should be one pill.').toBeVisible()
  await attachElementScreenshot(initialPill.pill, CASE, 'Divided Comment and Side chat pill')
  await attachElementScreenshot(scrollView(page), CASE, "Selection pill pinned above the transcript's first message (transcript)")
  const selectionBox = await page.evaluate(() => { const rect = window.getSelection()!.getRangeAt(0).getBoundingClientRect(); return { left: rect.left, right: rect.right } })
  await initialPill.sideChat.click()
  const initialBubble = page.getByTestId('side-chat-bubble')
  await expect(initialBubble, "The pill's Side chat should open the side chat bubble.").toBeVisible({ timeout: 8_000 })
  await expect(initialPill.pill, 'Opening the bubble hides the pill.').toHaveCount(0)
  const bubbleBox = (await frame(initialBubble))!
  expect(bubbleBox.x < selectionBox.right && bubbleBox.x + bubbleBox.width > selectionBox.left, 'The bubble should open at the selected lines.').toBe(true)
  expect(Math.abs(bubbleBox.x + bubbleBox.width / 2 - (selectionBox.left + selectionBox.right) / 2), 'The bubble should be centred on the selection.').toBeLessThanOrEqual(24)
  await expect(page.getByTestId('side-chat-input')).toBeVisible({ timeout: 5_000 })
  await page.keyboard.press('Escape')
  await expect(initialBubble, 'Escape should close the side chat bubble.').toHaveCount(0, { timeout: 5_000 })
  // Comment opens the comment popover instead; Escape closes it without adding anything.
  await selectText(page, userView())
  await (await waitForSelectionActionsPill(page)).comment.click()
  const initialPopover = page.getByTestId('comment-popover')
  await expect(initialPopover, "The pill's Comment button should open the comment popover.").toBeVisible({ timeout: 8_000 })
  await expect(page.getByTestId('side-chat-bubble'), 'Comment must not open the side chat bubble.').toHaveCount(0)
  const initialCommentField = page.getByTestId('comment-input-field')
  await expect(initialCommentField).toBeVisible({ timeout: 5_000 })
  await initialCommentField.click()
  await initialCommentField.pressSequentially('Discard this comment')
  await page.keyboard.press('Escape')
  await expect(initialPopover, 'Escape should close the comment popover.').toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId('send-message-button'), 'Closing the popover should leave no pending comment to submit.').toBeDisabled()
  await expect(page.getByTestId('pending-comment-count'), 'Closing the popover adds no comment.').toHaveCount(0)
  expect(playhouse.cli('task', 'get', taskID).pendingCommentCount).toBe(0)

  const longComment = 'Please clarify this response in detail, including how each part connects to the question. '.repeat(8)
  for (const [sourceView, comment, selectAll] of [
    [userView, 'Explain this phrase', false],
    [() => page.getByTestId(`assistant-message-${assistantID}`), longComment, true]
  ] as const) {
    expect(await scrollTranscriptUntilExists(page, sourceView())).toBe(true)
    const orangeBefore = await orangePixels(sourceView())
    if (selectAll) {
      assistantSelection = await selectText(page, sourceView())
      expect(assistantSelection, 'The assistant paragraph should expose its selectable text.').not.toBe('')
    } else {
      expect(await selectText(page, sourceView(), userSelection, { doubleClick: true })).toBe(userSelection)
    }
    // The popover's arrow adds the comment on both message kinds; Return is covered by the
    // comment-only selection below.
    await addCommentFromSelection(page, comment, {
      screenshot: comment === 'Explain this phrase' ? () => attachScreenshot(page, CASE, 'Comment popover with a comment typed before Add comment') : undefined
    })
    await expect(page.getByTestId('send-message-button'), 'A comment without freeform text should enable sending.').toBeEnabled({ timeout: 5_000 })
    await expect(page.getByTestId('pending-comment-count'), 'The composer should indicate the number of pending comments.')
      .toContainText(comment === 'Explain this phrase' ? '1 comment' : '2 comments', { timeout: 5_000 })
    await expect.poll(async () => (await paintedRanges(sourceView())).comments, { timeout: 5_000 }).toBe(1)
    expect(await orangePixels(sourceView()), 'The selected range should visibly render in orange.').toBeGreaterThan(orangeBefore + 5)
    expect(await orangeFillRatio(sourceView()), 'Orange should cover the glyphs, not form a selection background marker.').toBeLessThan(0.55)
  }
  expect(await scrollTranscriptUntilExists(page, userView())).toBe(true)
  expect(await orangePixels(userView()), 'Adding a second comment should preserve the first orange comment highlight.').toBeGreaterThan(5)
  const goalButton = page.getByTestId('conversation-goal-button')
  await goalButton.click()
  await expect(goalButton, 'The composer should enter Goal mode before sending pending comments.').toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
  const freeform = 'Keep this freeform follow-up.'
  const composer = page.getByTestId('message-composer')
  await composer.click()
  await page.keyboard.type(freeform)
  await expect(composer, 'The freeform follow-up should be present in the editable composer before sending.').toContainText(freeform)
  await page.getByTestId('send-message-button').click()
  await expect(goalButton, 'Sending pending comments should exit temporary Goal-entry mode.').toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
  const goal = playhouse.cli('conversation', 'goal', taskID, 'get')
  expect(goal === undefined || goal === null,
    `Submitting pending comments in Goal mode should not create a Goal from the serialized comment payload: ${JSON.stringify(goal)}`).toBe(true)
  await expect.poll(() => { const saved = String(playhouse.cli('task', 'get', taskID).savedPrompt ?? ''); return saved.includes(freeform) && saved.includes('<response-comments>') },
    { timeout: 10_000, message: 'The submitted prompt should be the freeform text with its comments.' }).toBe(true)
  const savedPrompt: string = playhouse.cli('task', 'get', taskID).savedPrompt
  const sentUser = (): string => ordinaryMessages(playhouse.cli('conversation', 'history', taskID).messages)
    .filter((message: any) => message.role === 'user').at(-1)?.text ?? ''
  await expect.poll(sentUser, { timeout: 15_000, message: 'The sent message should be the composer text with its comments.' }).toBe(savedPrompt)
  const firstComment = savedPrompt.indexOf('Explain this phrase')
  const secondComment = savedPrompt.indexOf('Please clarify this response in detail')
  expect(firstComment).toBeGreaterThanOrEqual(0)
  expect(secondComment, 'Comments should be sent in the order they were added.').toBeGreaterThan(firstComment)
  expect(savedPrompt.includes(freeform)).toBe(true)
  expect(savedPrompt.includes(`"messageId":"${sourceID}"`)).toBe(true)
  expect(savedPrompt.includes(`"messageId":"${assistantID}"`)).toBe(true)
  expect(savedPrompt.includes('"startOffset":0')).toBe(true)
  expect(savedPrompt.includes('"endOffset":4')).toBe(true)
  expect(savedPrompt.includes(`"text":"${userSelection}"`)).toBe(true)
  expect(savedPrompt.includes(`"text":${JSON.stringify(assistantSelection).replace(/\//g, '\\/')}`)).toBe(true)
  expect(savedPrompt.includes('"comment":"Explain this phrase"')).toBe(true)
  expect(savedPrompt.includes('start a separate response line with :playhouse-annotation{index="N"}')).toBe(true)
  expect(savedPrompt.includes('Do not combine comment responses on one line')).toBe(true)
  await expect.poll(() => {
    if (playhouse.cli('task', 'get', taskID).status !== 'Waiting Response') return false
    const finalReply = ordinaryMessages(playhouse.cli('conversation', 'history', taskID).messages).filter((message: any) => message.role === 'assistant').at(-1)
    return String(finalReply?.text ?? '').includes(':playhouse-annotation{index="1"}')
  }, { timeout: 60_000, message: 'The fixture turn should finish before reopening to verify persisted comments.' }).toBe(true)

  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Comment source')
  const reloadedMessages: any[] = playhouse.cli('conversation', 'history', taskID).messages
  const annotatedUserID: string = ordinaryMessages(reloadedMessages).filter(message => message.role === 'user').at(-1).id
  const annotatedAssistantID: string = ordinaryMessages(reloadedMessages).filter(message => message.role === 'assistant').at(-1).id
  const renderedCommentResponse = () => page.getByTestId(`assistant-message-${annotatedAssistantID}`)
  await expect(renderedCommentResponse(), 'The reloaded conversation should finish loading before scrolling through history.').toBeVisible({ timeout: 10_000 })
  const restoredUserView = userView
  const restoredAssistantView = () => page.getByTestId(`assistant-message-${assistantID}`)
  expect(await scrollTranscriptUntilExists(page, restoredUserView())).toBe(true)
  expect(await revealInConversation(page, restoredUserView()), 'The restored user message should scroll into view.').toBe(true)
  await expect(restoredUserView(), 'Ordinary user text that resembles the comment heading should remain visible.')
    .toHaveAttribute('aria-label', /Literal # Response comments: stays visible\./)
  await expect.poll(async () => (await paintedRanges(restoredUserView())).comments, { timeout: 5_000 }).toBe(1)
  expect(await orangePixels(restoredUserView()), "Reloading history should restore the user's orange range.").toBeGreaterThan(5)
  expect(await scrollTranscriptUntilExists(page, restoredAssistantView())).toBe(true)
  expect(await revealInConversation(page, restoredAssistantView()), 'The restored reply should scroll into view.').toBe(true)
  await expect.poll(async () => (await paintedRanges(restoredAssistantView())).comments, { timeout: 5_000 }).toBe(1)
  expect(await orangePixels(restoredAssistantView()), "Reloading history should restore the assistant's orange range.").toBeGreaterThan(5)
  const legacyCommentLink = () => page.getByTestId(`assistant-message-${legacyID}`).getByTestId('response-comment-label')
  expect(await scrollTranscriptUntilExists(page, legacyCommentLink())).toBe(true)
  expect(await revealInConversation(page, legacyCommentLink()), 'The older comment link should scroll into view.').toBe(true)
  await legacyCommentLink().hover()
  await expect(hint(), 'Older saved comment payloads should still restore reply details.').toBeVisible({ timeout: 5_000 })
  await expect(hint()).toHaveAttribute('aria-label', /legacy highlighted words/)
  await expect(hint()).toHaveAttribute('aria-label', new RegExp(legacyComment))
  const renderedAnnotatedUserView = () => page.getByTestId(`user-message-${annotatedUserID}`)
  expect(await scrollTranscriptUntilExists(page, renderedAnnotatedUserView())).toBe(true)
  expect(await revealInConversation(page, renderedAnnotatedUserView()), 'The message sent with comments should scroll into view.').toBe(true)
  const renderedCommentText = (await renderedAnnotatedUserView().getAttribute('aria-label')) ?? ''
  expect(renderedCommentText.includes(freeform), 'Ordinary composer text should remain visible.').toBe(true)
  expect(renderedCommentText.includes('Response comments'), 'Comment guidance should be hidden in the transcript.').toBe(false)
  expect(renderedCommentText.includes('<response-comments>'), 'The comment payload should be hidden in the transcript.').toBe(false)
  expect(renderedCommentText.includes('Explain this phrase'), 'Comment details should be hidden in the transcript.').toBe(false)
  await expect(renderedAnnotatedUserView(), 'The comment payload should not render in the bubble.').not.toContainText('<response-comments>')

  // The reply's prose is one selectable text; each response line is its own paragraph in it.
  expect(await scrollTranscriptUntilExists(page, renderedCommentResponse())).toBe(true)
  await expect(renderedCommentResponse().locator('[data-selectable-region]'), "The reply's lines should share one selectable text.").toHaveCount(1)
  const responseLines = renderedCommentResponse().locator('[data-testid^="assistant-markdown-paragraph-"]')
  await expect(responseLines, 'Each comment response should render on its own line.').toHaveCount(2)
  const firstResponseLine = () => renderedCommentResponse().locator('[data-testid^="assistant-markdown-paragraph-"]').nth(0)
  const secondResponseLine = () => renderedCommentResponse().locator('[data-testid^="assistant-markdown-paragraph-"]').nth(1)
  expect((await firstResponseLine().innerText()).startsWith('1. '), 'The first response should begin with its numbered comment link.').toBe(true)
  expect((await secondResponseLine().innerText()).startsWith('2. '), 'The second response should begin with its numbered comment link.').toBe(true)
  await expect(renderedCommentResponse(), 'Protocol markers should be replaced by visible comment labels.').not.toContainText(':playhouse-annotation')
  const firstLabel = firstResponseLine().getByTestId('response-comment-label')
  await expect(firstLabel).toHaveText('1.')
  expect(await revealInConversation(page, firstResponseLine())).toBe(true)
  await firstLabel.hover()
  await expect(hint(), 'Hovering the first comment number should open its details hint.').toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, CASE, 'First response comment hover popover')
  expect(Math.abs((await frame(hint()))!.width - 320), 'The details hint is 320 points wide: wide enough to read both fields, still medium-sized.')
    .toBeLessThanOrEqual(2)
  await expect(hint().getByTestId('response-comment-highlighted-text'), 'The hint should identify the highlighted text.').toContainText(userSelection)
  await expect(hint().getByTestId('response-comment-content'), "The hint should show the user's comment.").toContainText('Explain this phrase')
  const offLine = async (line: Locator) => { const box = (await frame(line))!; return { x: box.x + box.width * 0.1, y: box.y + box.height / 2 } }
  const firstOff = await offLine(firstResponseLine())
  for (let round = 0; round < 2; round++) {
    await page.mouse.move(firstOff.x, firstOff.y)
    await expect(hint()).toHaveCount(0, { timeout: 1_000 })
    await firstLabel.hover()
    await expect(hint().getByTestId('response-comment-content'), 'The first comment link should reliably reopen after pointer reentry.')
      .toContainText('Explain this phrase', { timeout: 5_000 })
  }
  expect((await frame(secondResponseLine()))!.height, 'The second response should wrap while its numbered link stays at the start.').toBeGreaterThan(40)
  const secondLabel = secondResponseLine().getByTestId('response-comment-label')
  await expect(secondLabel).toHaveText('2.')
  expect(await revealInConversation(page, secondLabel)).toBe(true)
  expect((await blueGlyphExtent(secondLabel)).width, 'The visible wrapped reply should contain blue 2. glyphs.').toBeGreaterThan(0)
  await secondLabel.hover()
  await expect(hint().getByTestId('response-comment-content'), 'Hovering the second comment number should open its own details hint.')
    .toContainText('Please clarify this response', { timeout: 5_000 })
  await attachScreenshot(page, CASE, 'Second response comment hover popover')
  expect((await frame(hint()))!.height, 'Long comment details should remain within a medium-sized hint.').toBeLessThanOrEqual(240)
  await expect(hint().getByTestId('response-comment-highlighted-text'), 'Long highlighted text should remain identifiable in the hint.')
    .toContainText(assistantSelection.slice(0, 30))
  const secondLabelBox = (await frame(secondLabel))!
  const secondOff = { x: (await offLine(secondResponseLine())).x, y: secondLabelBox.y + secondLabelBox.height / 2 }
  for (let round = 0; round < 2; round++) {
    await page.mouse.move(secondOff.x, secondOff.y)
    await expect(hint(), 'The hint should close before hovering another comment.').toHaveCount(0, { timeout: 1_000 })
    await secondLabel.hover()
    await expect(hint().getByTestId('response-comment-content'), 'The second comment link should reliably reopen after pointer reentry.')
      .toContainText('Please clarify this response', { timeout: 5_000 })
  }
  await page.mouse.move(secondOff.x, secondOff.y)
  await expect(hint()).toHaveCount(0, { timeout: 1_000 })

  const emptyComposer = page.getByTestId('message-composer')
  await expect(emptyComposer).toHaveText('')
  // Selecting all of the reply's text spans both response paragraphs, so this comment covers
  // more than one block. Each paragraph is measured fully on screen.
  async function orangeIn(line: () => Locator) {
    expect(await revealInConversation(page, line()), 'The reply paragraph should scroll fully into view.').toBe(true)
    return orangePixels(line())
  }
  const firstLineOrangeBefore = await orangeIn(firstResponseLine)
  const secondLineOrangeBefore = await orangeIn(secondResponseLine)
  await selectText(page, renderedCommentResponse())
  const commentOnlyPill = await waitForSelectionActionsPill(page)
  await expect(commentOnlyPill.comment, 'The selection pill should show on screen.').toBeInViewport()
  await commentOnlyPill.comment.click()
  const commentOnlyPopover = page.getByTestId('comment-popover')
  await expect(commentOnlyPopover, "The pill's Comment button should open the comment popover.").toBeVisible({ timeout: 8_000 })
  await expect(commentOnlyPopover, 'The comment popover should open on screen.').toBeInViewport()
  const transcriptFrame = (await scrollView(page).boundingBox())!
  const popoverFrame = (await frame(commentOnlyPopover))!
  // The popover opens above the anchor, or below it without room, so one of its edges meets the
  // selection's visible part, inside the transcript.
  expect([popoverFrame.y, popoverFrame.y + popoverFrame.height].some(edge => edge >= transcriptFrame.y - 40 && edge <= transcriptFrame.y + transcriptFrame.height + 40),
    `The popover should point at the selection's visible part, inside the transcript (popover ${JSON.stringify(popoverFrame)}, transcript ${JSON.stringify(transcriptFrame)}).`).toBe(true)
  const commentOnlyField = page.getByTestId('comment-input-field')
  await expect(commentOnlyField).toBeVisible({ timeout: 5_000 })
  await commentOnlyField.click()
  await commentOnlyField.pressSequentially('Explain this reply')
  // Return adds the comment, like the popover's arrow.
  await page.keyboard.press('Enter')
  await expect(commentOnlyPopover, 'Return should add the comment and close the popover.').toHaveCount(0, { timeout: 5_000 })
  await expect(page.getByTestId('side-chat-bubble'), 'Adding a comment must not open a side chat.').toHaveCount(0)
  await expect(page.getByTestId('pending-comment-count'), 'The comment-only selection should become a pending comment.').toBeVisible({ timeout: 5_000 })
  await expect(page.getByTestId('pending-comment-count'), 'A selection across paragraphs should add one comment, not one per paragraph.').toContainText('1 comment')
  await expect.poll(async () => (await paintedRanges(renderedCommentResponse())).comments, { timeout: 5_000 }).toBe(1)
  expect(await orangeIn(firstResponseLine), 'A comment across paragraphs should highlight its first paragraph.').toBeGreaterThan(firstLineOrangeBefore + 5)
  expect(await orangeIn(secondResponseLine), 'A comment across paragraphs should highlight its last paragraph.').toBeGreaterThan(secondLineOrangeBefore + 5)
  await attachScreenshot(page, CASE, 'Comment spanning two reply paragraphs')
  await expect(emptyComposer).toHaveText('')
  await page.getByTestId('send-message-button').click()
  await expect.poll(() => {
    const answer = ordinaryMessages(playhouse.cli('conversation', 'history', taskID).messages).filter((message: any) => message.role === 'assistant').at(-1)
    return answer?.id !== annotatedAssistantID && String(answer?.text ?? '').includes(':playhouse-annotation{index="0"}')
  }, { timeout: 20_000, message: 'A comment-only turn should reach the provider and produce a linked reply.' }).toBe(true)
  const commentOnlyPayload = sentUser()
  expect(commentOnlyPayload.startsWith('<playhouse-comment-context>'), 'An empty-composer send should contain only the structured comment context.').toBe(true)
  expect(commentOnlyPayload.includes('Explain this reply')).toBe(true)
  const spanningComments: any[] = JSON.parse(commentOnlyPayload.split('<response-comments>').at(-1)!.split('</response-comments>')[0])
  expect(spanningComments.length, 'A selection across paragraphs should send one comment.').toBe(1)
  const spanningSource = spanningComments[0].source
  expect(spanningSource.messageId).toBe(annotatedAssistantID)
  expect(Number.isInteger(spanningSource.endBlockID), 'A comment across paragraphs should record the block it ends in.').toBe(true)
  expect(spanningSource.blockID).toBeLessThan(spanningSource.endBlockID)
  expect(spanningSource.startOffset).toBe(0)
  const spanningText: string = spanningComments[0].text
  expect(spanningText.includes('1. ') && spanningText.includes('2. '), 'The commented text should include both paragraphs.').toBe(true)

  // The cross-paragraph highlight is restored from the sent payload after reopening.
  await returnToBoard(page)
  await openTask(page, 'Comment source')
  // Reopening shows only the newest turn; the commented reply is in an earlier one.
  expect(await scrollTranscriptUntilExists(page, firstResponseLine()), 'The commented reply should be reachable after reopening.').toBe(true)
  expect(await orangeIn(firstResponseLine), 'Reopening should restore the cross-paragraph highlight on its first paragraph.').toBeGreaterThan(firstLineOrangeBefore + 5)
  expect(await orangeIn(secondResponseLine), 'Reopening should restore the cross-paragraph highlight on its last paragraph.').toBeGreaterThan(secondLineOrangeBefore + 5)
  await attachScreenshot(page, CASE, 'Restored comment spanning two reply paragraphs')
})

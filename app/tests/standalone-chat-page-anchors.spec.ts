import { existsSync, rmSync, writeFileSync } from 'node:fs'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  anchors, anchorsHandle, anchorsLock, box, chatContains, chatPageSeparatorIsVisible, chatScroll, chatSidebar, chatValue, chatWheel,
  contains, currentLabelTitle, exists, fixtureTurns, growWindow, inChatView, labelOf, labelsInView, lineSaturation, midX, midY,
  openChat, pagesByTitle, refreshStandaloneChatSidebar, renderedCount, scrollChatUntilExists, scrollLabels, sendAnchorPages, separatorTop,
  until, valueOf,
  newestTurnAtEnd, spaceUnderLoadedEnd,
} from './support/chatPages'
import { noTurnIsRunning } from './support/transcript-live'

/**
 * The standalone chat's page labels (PageAnchors.svelte): the folded handle, a quick pass, the
 * hover reveal that widens the chat, the lock that persists across a relaunch, label paging by
 * scrolling, jumps to a page's own window, Latest, Jump to bottom and Recall. As the native case,
 * the chat's 45 pages are built through the CLI before the window opens; the recalling message is
 * typed into the chat's composer and sent with its Send button, which carries the Recalling chip's
 * page as the turn's context page.
 */

const CASE = 'test_standalone_chat_page_anchors_jump_and_recall'

// case-contract: test_standalone_chat_page_anchors_jump_and_recall | The standalone chat's pages can be read one at a time: `conversation history --page <page-id> --limit N` returns the window that starts at that page's first message, with earlierMessageCount and laterMessageCount telling how much of the chat lies before and after it, and `--after <message-id>` continues the window forward, so jumping to an old page reads only that page's window rather than every page around it. The windows match the same slices of the full history; an unknown page or message is not_found, combining --before, --after and --page is invalid_argument, and --page on a board task is invalid_argument. In the chat, a compact column of page labels left of the transcript, centered on its height, lists the pages by title (long titles truncated), newest at the bottom, well apart, at most 10 in view at a time with no scroll bar, reading only the 10 newest labels at first and older ones, 10 at a time, only as the column is scrolled up, and shown as soon as the chat opens without waiting for the provider's model list, with the store's pages indexed by chat and age so reading the newest few never sorts the whole chat; clicking a label shows that page from its first message with only its window loaded (the transcript reports Showing earlier), scrolling down loads the following messages, the label of the page at the top of the transcript is marked current, and Latest returns to the newest messages, as does the Jump to bottom arrow centered below the labels, from an earlier page or after scrolling up the newest messages, at once and without the labels moving off the transcript's middle. Unlocked, which is the default, the labels are folded into a long thin handle at the transcript's leading edge halfway down it, and the messages keep their width: a quick pass over the handle leaves the labels folded, and resting the pointer on it slides the labels out and pushes the messages right without narrowing them, widening the chat sidebar by the labels' room, which pushes the board's columns right, instead of reflowing the messages' text, the handle's target reaches the chat's leading edge, so with the chat against the main board sidebar's border, a pointer pushed against that border beside the handle slides them out too, they stay out as the pointer moves from the handle onto them, and moving the pointer off them folds them back in, once, even when the pointer rests beside them where the folding labels pass. The handle stays beside the open labels, thicker, under a small open lock icon that is absent while they are folded, and clicking it locks them open after the pointer leaves, closing the lock while the handle keeps its color, which persists across a relaunch; clicking it again unlocks them, opening the lock, so they fold back into the handle when the pointer leaves; agent replies end at the same right edge as the user's messages. Every page offers Recall, including the newest page, and earlier pages remain recallable during a reply. A page separator's Recall button, with a hint that it references that conversation, returns to the bottom of the chat and shows Recalling <title> in the composer; the next message carries that page into the turn through the provider-neutral context-page seeding (the CLI's --context-page), and the indication can be removed and clears after sending. Page windows, labels and recall are Playhouse-owned and shared by Claude and Codex, so one representative provider (Claude) covers the case.
test('test_standalone_chat_page_anchors_jump_and_recall', async ({ playhouse }) => {
  test.setTimeout(600_000) // It walks 45 pages: jumps, Latest, Jump to bottom, recall, a turn and two relaunches.
  const executable = playhouse.claudeFixture('claude-fixture-chat-page-anchors')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const chatID: string = playhouse.cli('chat', 'open').id

  // Forty-two short pages, then three long ones: more pages than the labels read at once, and
  // more messages than the transcript loads at once.
  const longTitle = 'Deep ocean currents and the thermohaline circulation'
  const topics: [string, number][] = [
    ...Array.from({ length: 42 }, (_, index) => [`Topic ${String(index + 1).padStart(2, '0')}`, 1] as [string, number]),
    [longTitle, 19], ['Glaciers', 19], ['Harbor', 19]
  ]
  sendAnchorPages(playhouse, chatID, topics)
  const pageIDs = pagesByTitle(playhouse)
  expect(Object.keys(pageIDs).length, 'Each turn opens its own titled page.').toBe(45)
  const totalMessages: number = (playhouse.cli('conversation', 'history', chatID).messages ?? []).length

  // A cold start's model list can take seconds; this one takes 8. The chat's pages are read
  // without waiting for it.
  const modelsDelay = executable + '.models-delay'
  writeFileSync(modelsDelay, '')
  let app = await playhouse.launch()
  let page: Page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChat(page)

  const scrollView = () => chatScroll(page)
  const column = () => anchors(page)
  const handle = () => anchorsHandle(page)
  const lock = () => anchorsLock(page)
  const label = (title: string) => page.getByTestId(`chat-page-anchor-${pageIDs[title] ?? 'missing'}`)
  const frameOf = async (locator: Locator) => (await box(locator))!
  const hoverAt = (x: number, y: number) => page.mouse.move(x, y)
  const hoverMiddle = async (locator: Locator) => {
    const frame = await frameOf(locator)
    await hoverAt(midX(frame), midY(frame))
  }
  /** Scrolls the labels until `title`'s label can be clicked. */
  const revealLabel = async (title: string) => {
    const ready = async () => {
      const [target, area] = await Promise.all([box(label(title)), box(column())])
      return !!target && !!area && contains(area, target) && await label(title).isVisible()
    }
    for (const delta of [150, -150]) {
      for (let step = 0; step < 40; step++) {
        if (await ready()) break
        await scrollLabels(page, delta)
        await until(ready, 300)
      }
    }
    return ready()
  }
  const jump = async (title: string) => {
    expect(await revealLabel(title), `The label for ${title} should be reachable by scrolling the labels.`).toBe(true)
    await label(title).click()
    expect(await until(async () => ((await separatorTop(page, title)) ?? 1_000) < 80 && await currentLabelTitle(page) === title, 15_000),
      `Clicking ${title}'s label should show that page from its first message; transcript=${await chatValue(page)}, separator=${await separatorTop(page, title)}, current=${await currentLabelTitle(page)}.`)
      .toBe(true)
  }
  const wideReply = () => scrollView().locator('[data-testid^="assistant-message-"][aria-label^="Harbor reply 19."]')
  const replyInView = () => inChatView(page, wideReply())
  const moveOffLabels = async () => {
    const frame = await frameOf(scrollView())
    await hoverAt(frame.x + frame.width * 0.85, midY(frame))
  }

  // Unlocked by default, the labels fold into a thin handle halfway down the transcript's leading
  // edge, and the messages keep their width.
  await expect(handle(), "The chat offers its pages behind a handle at the transcript's edge as soon as it opens, while the model list is still read.")
    .toBeVisible({ timeout: 4_000 })
  rmSync(modelsDelay, { force: true })
  expect(await exists(lock()), 'The folded handle shows no lock.').toBe(false)
  expect(await exists(column()), 'Unlocked labels stay folded until the handle is hovered.').toBe(false)
  expect(await valueOf(handle())).toBe('folded')
  const transcriptFrame = await frameOf(scrollView())
  let handleFrame = await frameOf(handle())
  expect(handleFrame.width, 'The handle is thin.').toBeLessThanOrEqual(20)
  expect(Math.abs(handleFrame.height - 108), 'The handle is a long target.').toBeLessThanOrEqual(2)
  expect(handleFrame.x - transcriptFrame.x, "The handle sits at the transcript's leading edge.").toBeLessThan(40)
  expect(Math.abs(midY(handleFrame) - midY(transcriptFrame)), 'The handle sits halfway down the transcript.').toBeLessThanOrEqual(4)
  expect(await scrollChatUntilExists(page, wideReply()), "The newest page's last reply should be reachable.").toBe(true)
  const foldedReplyFrame = await frameOf(wideReply())
  const foldedReplyLeft = foldedReplyFrame.x
  const foldedSidebarWidth = (await frameOf(chatSidebar(page))).width
  const backlogColumn = () => page.getByTestId('column-backlog')
  await expect(backlogColumn(), "The board's columns show beside the chat.").toBeVisible()
  const foldedColumnLeft = (await frameOf(backlogColumn())).x
  const offHandle = () => page.getByTestId('board-title')

  // A quick pass over the handle leaves the labels folded. Each pass starts from folded labels
  // outside the handle; it is repeated until one is quick, as a slow runner can hold the pointer.
  let briefHoverDuration: number | undefined
  for (let attempt = 0; attempt < 3; attempt++) {
    await offHandle().hover()
    expect(await until(async () => await valueOf(handle()) === 'folded' && !(await exists(column())), 5_000),
      'The labels fold again once the pointer leaves the handle.').toBe(true)
    handleFrame = await frameOf(handle())
    const off = await frameOf(offHandle())
    const started = Date.now()
    await hoverAt(midX(handleFrame), midY(handleFrame))
    await hoverAt(midX(off), midY(off))
    briefHoverDuration = Date.now() - started
    if (briefHoverDuration < 350) break
  }
  expect(briefHoverDuration, 'One of three passes over the handle should be quick.').toBeLessThan(350)
  expect(await valueOf(handle()), 'A quick pass over the handle leaves the titles folded.').toBe('folded')
  expect(await until(() => exists(column()), 600), 'Leaving the handle cancels the pending reveal.').toBe(false)
  await attachScreenshot(page, CASE, 'chat-page-anchors-folded-into-handle')
  await attachElementScreenshot(handle(), CASE, 'chat-page-anchors-handle-folded-closeup')

  // Hovering the handle slides the labels out beside it and pushes the messages right; the handle
  // stays, thicker, as the way to lock them. Leaving folds them.
  await handle().hover()
  expect(await until(async () => await exists(column()) && (await frameOf(wideReply())).x > foldedReplyLeft + 60, 5_000),
    `Hovering the handle slides the labels out and pushes the messages right; reply left ${foldedReplyLeft} then ${(await box(wideReply()))?.x}.`).toBe(true)
  expect((await frameOf(wideReply())).x, 'The pushed messages start right of the labels.').toBeGreaterThan((await frameOf(column())).x + (await frameOf(column())).width)
  // The labels push the chat aside rather than squeeze it: the sidebar widens into the board,
  // pushing its columns right, and the reply keeps its width and height, so its text did not reflow.
  expect(await until(async () => (await frameOf(chatSidebar(page))).width > foldedSidebarWidth + 100 &&
    (await frameOf(backlogColumn())).x > foldedColumnLeft + 40, 3_000),
  `The open labels widen the chat sidebar and push the board's columns right; sidebar ${foldedSidebarWidth} then ${(await frameOf(chatSidebar(page))).width}, column left ${foldedColumnLeft} then ${(await frameOf(backlogColumn())).x}.`).toBe(true)
  const pushedReply = await frameOf(wideReply())
  expect(Math.abs(pushedReply.width - foldedReplyFrame.width), 'The pushed reply keeps its width.').toBeLessThanOrEqual(1)
  expect(Math.abs(pushedReply.height - foldedReplyFrame.height), "The pushed reply's text does not reflow.").toBeLessThanOrEqual(1)
  expect(await exists(handle()), 'The handle stays beside the open labels.').toBe(true)
  expect(await valueOf(handle())).toBe('open')
  expect(await labelOf(handle())).toBe('Lock chat pages open')
  handleFrame = await frameOf(handle())
  let labelsFrame = await frameOf(column())
  expect(handleFrame.x + handleFrame.width, 'The handle sits left of the labels.').toBeLessThanOrEqual(labelsFrame.x + 1)
  expect(Math.abs(midY(handleFrame) - midY(labelsFrame)), 'The handle stays centered on the labels.').toBeLessThanOrEqual(4)
  await expect(lock(), 'A lock shows above the handle beside the open labels.').toBeVisible({ timeout: 2_000 })
  expect(await valueOf(lock()), 'The lock shows open while the labels are unlocked.').toBe('unlocked')
  const lockFrame = await frameOf(lock())
  expect(lockFrame.y + lockFrame.height, "The lock sits above the handle's line.").toBeLessThanOrEqual(midY(handleFrame) - 32)
  expect(lockFrame.y, "The lock sits inside the handle's target.").toBeGreaterThanOrEqual(handleFrame.y - 1)
  expect(Math.abs(midX(lockFrame) - midX(handleFrame)), 'The lock is centered over the handle.').toBeLessThanOrEqual(3)
  expect(await exists(page.getByTestId('chat-page-anchors-pin')), 'The handle alone locks the labels; there is no separate pin.').toBe(false)
  await page.waitForTimeout(600)
  expect(await exists(column()) && await valueOf(handle()) === 'open', 'Labels slid out under a still pointer stay open past the collapse grace.').toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-anchors-revealed-from-handle')
  await attachElementScreenshot(handle(), CASE, 'chat-page-anchors-handle-open-closeup')
  // Crossing from the handle onto the labels keeps them out, past the collapse grace.
  await hoverMiddle(column())
  await page.waitForTimeout(600)
  expect(await exists(column()) && await valueOf(handle()) === 'open', 'Labels stay open while the pointer moves from the handle onto them.').toBe(true)
  // Folding, the labels slide across the strip beside them; a pointer resting there, off the open
  // labels, lets them fold without catching them and bringing them back out, over and over.
  labelsFrame = await frameOf(column())
  handleFrame = await frameOf(handle())
  expect(labelsFrame.y + 12, 'The labels reach above the handle.').toBeLessThan(handleFrame.y)
  await hoverAt(midX(handleFrame), labelsFrame.y + 12)
  const foldStates: string[] = []
  const foldStart = Date.now()
  while (Date.now() - foldStart < 3_000) {
    const value = (await valueOf(handle())) ?? '?'
    if (foldStates.at(-1) !== value) foldStates.push(value)
  }
  const afterOpen = foldStates.some(state => state !== 'open') ? foldStates.slice(foldStates.findIndex(state => state !== 'open')) : []
  expect(afterOpen,
    `Labels left with the pointer beside them fold once and stay folded; states ${JSON.stringify(foldStates)}.`).toEqual(['folded'])
  expect(await exists(column()), 'The folded labels stay folded.').toBe(false)
  await handle().hover()
  expect(await until(async () => await exists(column()) && await valueOf(handle()) === 'open', 5_000)).toBe(true)
  await hoverMiddle(column())
  await moveOffLabels()
  expect(await until(async () => !(await exists(column())) && await valueOf(handle()) === 'folded' &&
    Math.abs((await frameOf(wideReply())).x - foldedReplyLeft) < 2, 5_000),
  `Moving the pointer off the labels folds them back and returns the messages to their place; reply left ${(await box(wideReply()))?.x}.`).toBe(true)
  expect(await until(async () => Math.abs((await frameOf(chatSidebar(page))).width - foldedSidebarWidth) < 1 &&
    Math.abs((await frameOf(backlogColumn())).x - foldedColumnLeft) < 2, 3_000),
  "Folded labels return the chat sidebar to its width and the board's columns to their place.").toBe(true)

  // The chat opens beside the board's main sidebar, and the handle's target reaches the chat's
  // leading edge, so a pointer pushed against the sidebar's border beside the handle still slides
  // the labels out.
  const mainSidebar = page.locator('nav[aria-label="Kanban sidebar"]')
  await expect(mainSidebar, 'The main sidebar stays beside the chat.').toBeVisible()
  const sidebarFrame = await frameOf(mainSidebar)
  let chatFrame = await frameOf(chatSidebar(page))
  expect(Math.abs(chatFrame.x - (sidebarFrame.x + sidebarFrame.width + 1)), "The chat sits against the main sidebar's border.").toBeLessThanOrEqual(1.5)
  handleFrame = await frameOf(handle())
  expect(Math.abs(handleFrame.x - (await frameOf(scrollView())).x), "The handle's target reaches the transcript's leading edge.").toBeLessThanOrEqual(0.5)
  await hoverAt(chatFrame.x + 0.5, midY(handleFrame))
  // Waits for the slide to end, with the labels fully out beside the handle, before the screenshot.
  expect(await until(async () => {
    if (!(await exists(column())) || await valueOf(handle()) !== 'open') return false
    const [labels, now, chat] = [await frameOf(column()), await frameOf(handle()), await frameOf(chatSidebar(page))]
    return chat.width > foldedSidebarWidth + 100 && labels.x >= now.x + now.width - 1
  }, 5_000), `A pointer at the chat's leading edge beside the handle slides the labels out; handle ${JSON.stringify(await box(handle()))}, labels ${JSON.stringify(await box(column()))}, chat ${JSON.stringify(await box(chatSidebar(page)))}.`).toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-anchors-revealed-from-chat-edge')
  await moveOffLabels()
  expect(await until(async () => !(await exists(column())) && await valueOf(handle()) === 'folded', 5_000),
    "Labels revealed from the chat's edge fold back when the pointer leaves.").toBe(true)

  // Clicking the handle locks the labels open after the pointer leaves, and closes the lock above it.
  await handle().hover()
  expect(await until(async () => await exists(column()) && await valueOf(handle()) === 'open', 5_000)).toBe(true)
  await handle().click()
  expect(await until(async () => await valueOf(handle()) === 'locked', 5_000), 'Clicking the handle locks the labels open.').toBe(true)
  expect(await labelOf(handle())).toBe('Unlock chat pages')
  await moveOffLabels()
  expect(await until(async () => !(await exists(column())), 1_500), 'Locked labels stay open after the pointer leaves them.').toBe(false)
  expect(await valueOf(handle()), 'The handle stays, marked locked, beside the locked labels.').toBe('locked')
  expect(await valueOf(lock()), 'The lock above the handle closes when the labels are locked.').toBe('locked')
  expect(await lineSaturation(handle()), 'The locked handle keeps its gray line; the lock alone marks it locked.').toBeLessThan(0.12)
  await attachScreenshot(page, CASE, 'chat-page-anchors-locked-open')
  await attachElementScreenshot(handle(), CASE, 'chat-page-anchors-handle-locked-closeup')

  // The labels sit left of the transcript: newest pages only, compact, long titles cut.
  await expect(column(), 'The chat shows its page labels beside the transcript.').toBeVisible({ timeout: 10_000 })
  expect(await valueOf(column()), 'Only the 10 newest pages\' labels are read at first.').toBe('10 pages, older pages above')
  // The newest turn's 18 earlier replies fold into its Worked for row, leaving 126 of the 144.
  expect(totalMessages, 'The chat stores every reply.').toBe(144)
  expect(await until(async () => (await chatValue(page)).startsWith('Showing latest ') && (await chatValue(page)).endsWith(' of 126 messages'), 10_000),
    await chatValue(page)).toBe(true)
  expect(await until(async () => await exists(label('Harbor')) && await exists(label(longTitle)), 5_000), "The newest pages' labels are in view.").toBe(true)
  expect(await labelOf(label('Harbor')), "A label is its page's title.").toBe('Harbor')
  expect(await labelOf(label(longTitle))).toBe(longTitle)
  labelsFrame = await frameOf(column())
  expect(labelsFrame.width, 'The labels stay compact.').toBeLessThanOrEqual(130)
  expect(labelsFrame.width, 'The labels have room for a short title.').toBeGreaterThanOrEqual(100)
  // A window tall enough that the 10 labels, not the transcript's height, bound the column. Room
  // for 11 labels (14 pt each, 20 pt apart, 6 pt padding above and below) plus the 26 pt above
  // and below them for the search and the arrow: 366 + 52.
  await growWindow(app, 400)
  expect(await until(async () => (await frameOf(scrollView())).height >= 418, 5_000),
    `The window should grow until the transcript has room for more than 10 labels; transcript height ${(await frameOf(scrollView())).height}.`).toBe(true)
  labelsFrame = await frameOf(column())
  let viewport = await frameOf(scrollView())
  expect(Math.abs(midY(labelsFrame) - midY(viewport)), 'The labels sit halfway down the transcript.').toBeLessThanOrEqual(4)
  expect(await labelsInView(page), 'Exactly the 10 newest labels are in view.').toBe(10)
  expect(Math.abs(labelsFrame.height - 332), 'The column is as tall as 10 labels.').toBeLessThanOrEqual(3)
  expect(labelsFrame.height, 'The column stops at 10 labels with transcript height to spare.').toBeLessThan(viewport.height - 52 - 8)
  expect(await column().evaluate((element: HTMLElement) => element.offsetWidth - element.clientWidth), 'The labels scroll without a scroll bar.').toBe(0)
  expect(await column().evaluate(element => getComputedStyle(element).scrollbarWidth), 'Not even an overlay scroll bar is drawn over the labels.').toBe('none')
  const longFrame = await frameOf(label(longTitle))
  const harborFrame = await frameOf(label('Harbor'))
  expect(longFrame.x + longFrame.width, 'A long title is cut to the labels\' width instead of running under the messages.').toBeLessThanOrEqual(labelsFrame.x + labelsFrame.width + 1)
  expect(Math.abs(longFrame.height - harborFrame.height), 'A long title stays on one line, cut with an ellipsis.').toBeLessThanOrEqual(1)
  expect(await label(longTitle).locator('.text').evaluate(element => getComputedStyle(element).textOverflow), 'A long title is cut with an ellipsis.').toBe('ellipsis')
  const glaciersFrame = await frameOf(label('Glaciers'))
  expect(Math.abs(harborFrame.y - (glaciersFrame.y + glaciersFrame.height) - 20), 'Labels are well apart from each other, newest lowest.').toBeLessThanOrEqual(1)
  expect(await exists(label('Topic 03')), 'An older page has no label until the labels are scrolled up to it.').toBe(false)
  expect(await until(async () => await currentLabelTitle(page) === 'Harbor', 10_000), `The label of the page in view is marked; current=${await currentLabelTitle(page)}; view ${await scrollView().evaluate(pane => {
    const top = pane.getBoundingClientRect().top
    const first = [...pane.querySelectorAll<HTMLElement>('[role="group"][aria-label]')].find(element => element.getBoundingClientRect().bottom > top + 1)
    const rows = [...pane.querySelectorAll<HTMLElement>('[data-row]')].map(row => {
      const frame = row.getBoundingClientRect()
      const name = row.querySelector('[aria-label]')?.getAttribute('aria-label')?.slice(0, 24) ?? row.dataset.row?.slice(0, 24)
      return `${row.dataset.index}:${name}@${Math.round(frame.top - top)}+${Math.round(frame.height)}`
    })
    return `scroll ${pane.scrollTop}/${pane.scrollHeight - pane.clientHeight} (client ${pane.clientHeight}), top row "${first?.getAttribute('aria-label')?.slice(0, 40)}", rows ${rows.join(' | ')}`
  })}.`).toBe(true)
  expect(await scrollView().evaluate(pane => pane.scrollHeight - pane.clientHeight - pane.scrollTop), 'The transcript stays at its end as the window grows.').toBeLessThanOrEqual(2)
  expect(await exists(page.getByTestId('chat-jump-to-latest'))).toBe(false)
  expect(await valueOf(column()), 'Growing the window reads no more labels.').toBe('10 pages, older pages above')
  await attachScreenshot(page, CASE, 'chat-page-anchors-newest-ten')
  await attachElementScreenshot(column(), CASE, 'chat-page-anchors-newest-ten-closeup')
  // Scrolling up past the oldest label read so far reads the next 10, and no more.
  await scrollLabels(page, 60)
  expect(await until(async () => await valueOf(column()) === '20 pages, older pages above', 5_000),
    `Scrolling the labels up reads 10 older ones; labels ${await valueOf(column())}.`).toBe(true)
  expect(await until(async () => await valueOf(column()) !== '20 pages, older pages above', 1_000),
    `One scroll reads one batch; labels ${await valueOf(column())}.`).toBe(false)
  // With 20 read, and the transcript room for 11, the column still holds at most 10.
  expect(Math.abs((await frameOf(column())).height - 332), 'With more labels read, the column stays as tall as 10 labels.').toBeLessThanOrEqual(3)
  expect(await labelsInView(page), 'At most 10 labels are in view with more read.').toBeLessThanOrEqual(10)

  // Agent replies end where the user's messages end, which is the room the labels use.
  const question = () => scrollView().locator('[data-testid^="user-message-"][aria-label*="anchor-page:Harbor:19"]')
  expect(await scrollChatUntilExists(page, wideReply()), "The newest page's last reply should be reachable.").toBe(true)
  const replyFrame = await frameOf(wideReply())
  labelsFrame = await frameOf(column())
  expect(replyFrame.x, 'Messages start right of the labels.').toBeGreaterThan(labelsFrame.x + labelsFrame.width)
  await attachScreenshot(page, CASE, 'chat-page-anchors-beside-latest-messages')
  expect(await scrollChatUntilExists(page, question()), "The newest page's question should be reachable.").toBe(true)
  const questionFrame = await frameOf(question())
  expect(Math.abs(questionFrame.x + questionFrame.width - (replyFrame.x + replyFrame.width)),
    `A wrapped agent reply should reach the user's messages' right edge; question=${JSON.stringify(questionFrame)}, reply right=${replyFrame.x + replyFrame.width}.`).toBeLessThan(60)

  // An old page is read on its own: the labels first read the older pages' titles.
  await jump('Topic 03')
  expect(await valueOf(column()), "Scrolling the labels up reads the older pages' labels.").toBe('45 pages')
  let value = await chatValue(page)
  expect(value.startsWith('Showing earlier ') && value.endsWith(' of 126 messages'), value).toBe(true)
  expect(await renderedCount(page), "A jump renders the page's own window of its first messages, not the pages around it.").toBeLessThanOrEqual(6)
  expect(await chatContains(page, 'Topic 03 reply 1.'), "The page's messages are shown.").toBe(true)
  expect(await chatPageSeparatorIsVisible(page, 'Harbor'), 'The newest page is not rendered below a page jumped to.').toBe(false)
  expect(await chatPageSeparatorIsVisible(page, 'Topic 02'), 'The page before it is not rendered until the reader scrolls up to it.').toBe(false)
  const latest = () => page.getByTestId('chat-jump-to-latest')
  expect(await exists(latest()), 'An earlier page offers a way back to the newest messages.').toBe(true)
  const newPageButton = page.getByTestId('new-chat-page-button')
  expect(await exists(newPageButton), 'The New page plus stays on the line below the transcript.').toBe(true)
  const latestFrame = await frameOf(latest())
  expect(latestFrame.y + latestFrame.height, 'Latest floats clear of the New page plus.').toBeLessThanOrEqual((await frameOf(newPageButton)).y)
  await attachScreenshot(page, CASE, 'chat-page-anchors-jumped-to-old-page')

  // Scrolling on from there loads what follows, and the labels follow the transcript.
  const renderedAfterJump = await renderedCount(page)
  for (let step = 0; step < 80 && await renderedCount(page) <= 44; step++) {
    const before = await renderedCount(page)
    await chatWheel(page, 400)
    await until(async () => await renderedCount(page) !== before, 500)
  }
  expect(await renderedCount(page), `Scrolling down past the page's window should load the messages after it; rendered ${renderedAfterJump} then ${await renderedCount(page)}.`).toBeGreaterThan(44)
  value = await chatValue(page)
  expect(value.startsWith('Showing earlier '), value).toBe(true)
  // The following messages arrive in one read, before the reader has moved far; reading on takes
  // the page out of the top of the view.
  for (let step = 0; step < 20 && ((await currentLabelTitle(page)) ?? 'Topic 03') <= 'Topic 03'; step++) await chatWheel(page, 400)
  expect(await until(async () => ((await currentLabelTitle(page)) ?? 'Topic 03') > 'Topic 03', 10_000),
    `The marked label follows the page at the top of the transcript; current=${await currentLabelTitle(page)}.`).toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-anchors-scrolled-on-from-old-page')

  const labelIsInView = async (title: string) => {
    const [frame, area] = await Promise.all([box(label(title)), box(column())])
    return !!frame && !!area && contains(area, frame)
  }
  expect(await labelIsInView('Harbor'), "With an old page in view, the newest page's label is scrolled out of the labels.").toBe(false)
  await latest().click()
  expect(await until(async () => (await chatValue(page)).startsWith('Showing latest ') && !(await exists(latest())), 10_000),
    `Latest returns to the newest messages; transcript=${await chatValue(page)}.`).toBe(true)
  expect(await until(async () => await currentLabelTitle(page) === 'Harbor' && await labelIsInView('Harbor'), 10_000),
    `The labels scroll by themselves to the page now in view; current=${await currentLabelTitle(page)}.`).toBe(true)
  expect(await until(replyInView, 10_000), 'The newest reply is in view again.').toBe(true)

  // Below the labels, Jump to bottom takes an earlier page straight to the chat's end.
  const jumpToBottom = () => page.getByTestId('chat-page-anchors-jump-to-bottom')
  expect(await exists(jumpToBottom()), 'The labels end with a Jump to bottom arrow.').toBe(true)
  expect(await labelOf(jumpToBottom())).toBe('Jump to bottom of chat')
  const bottomFrame = await frameOf(jumpToBottom())
  labelsFrame = await frameOf(column())
  viewport = await frameOf(scrollView())
  expect(bottomFrame.y, 'The button sits below the labels.').toBeGreaterThanOrEqual(labelsFrame.y + labelsFrame.height)
  expect(bottomFrame.y - (labelsFrame.y + labelsFrame.height), 'The button sits right under the last label.').toBeLessThan(16)
  expect(Math.abs(midX(bottomFrame) - midX(labelsFrame)), 'The arrow is centered across the labels.').toBeLessThanOrEqual(2)
  expect(bottomFrame.width, 'The button is an arrow alone, without text.').toBeLessThanOrEqual(30)
  expect(bottomFrame.y + bottomFrame.height, 'The button stays over the transcript.').toBeLessThan(viewport.y + viewport.height)
  expect(Math.abs(midY(labelsFrame) - midY(viewport)), 'The button leaves the labels halfway down the transcript.').toBeLessThanOrEqual(4)
  await jump('Topic 40')
  value = await chatValue(page)
  expect(value.startsWith('Showing earlier '), value).toBe(true)
  // An earlier page shown on its own doesn't hold the newest turn, so no latest-turn space is kept
  // under its short last turn (TranscriptLayout's filler applies only with the newest turn loaded).
  const endReadings: Awaited<ReturnType<typeof spaceUnderLoadedEnd>>[] = []
  for (let attempt = 0; attempt < 4; attempt++) {
    if (attempt > 0) await jump('Topic 40')
    const reading = await spaceUnderLoadedEnd(page)
    endReadings.push(reading)
    if (!reading.loadedNewer) break
  }
  const loadedEnd = endReadings.at(-1)!
  expect(!loadedEnd.loadedNewer && loadedEnd.space !== undefined && loadedEnd.space <= 30,
    `An earlier page's window ends at its last row; readings=${JSON.stringify(endReadings)}, transcript=${await chatValue(page)}.`).toBe(true)
  await jump('Topic 40')
  expect(await replyInView(), 'An earlier page is in view, away from the bottom.').toBe(false)
  await attachScreenshot(page, CASE, 'chat-page-anchors-jump-to-bottom-button')
  await attachElementScreenshot(column(), CASE, 'chat-page-anchors-labels-closeup')
  await attachElementScreenshot(jumpToBottom(), CASE, 'chat-page-anchors-jump-to-bottom-button-closeup')
  await jumpToBottom().click()
  expect(await until(async () => (await chatValue(page)).startsWith('Showing latest ') && !(await exists(latest())) && await replyInView(), 3_000),
    `Jump to bottom shows the chat's last reply at once; transcript=${await chatValue(page)}.`).toBe(true)
  expect(await until(async () => await currentLabelTitle(page) === 'Harbor', 10_000),
    `The newest page's label is marked again; current=${await currentLabelTitle(page)}.`).toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-anchors-after-jump-to-bottom')
  // It also returns from the newest messages scrolled up, where Latest is not offered.
  await chatWheel(page, -3_000)
  for (let step = 0; step < 5 && await replyInView(); step++) await chatWheel(page, -1_500)
  expect(await replyInView(), 'Scrolling up should take the last reply out of view.').toBe(false)
  value = await chatValue(page)
  expect(value.startsWith('Showing latest '), value).toBe(true)
  expect(await exists(latest()), 'Latest is only offered on an earlier page.').toBe(false)
  await jumpToBottom().click()
  expect(await until(replyInView, 3_000),
    `Jump to bottom returns from the scrolled-up newest messages to the last reply at once; transcript=${await chatValue(page)}.`).toBe(true)

  // A page whose messages are already loaded is shown without reading it again, and its title
  // offers Recall.
  await jump('Glaciers')
  value = await chatValue(page)
  expect(value.startsWith('Showing earlier '), value).toBe(true)
  const recallGlaciers = () => page.getByTestId(`chat-page-recall-${pageIDs['Glaciers']}`)
  await expect(recallGlaciers(), "An earlier page's title carries a Recall button.").toBeVisible({ timeout: 5_000 })
  expect(await labelOf(recallGlaciers())).toBe('Recall this conversation')
  // The hint is the button's tooltip, which a screenshot can't show; its text is read instead.
  expect(await recallGlaciers().getAttribute('title'), 'The Recall hint says it references that conversation.').toContain('Reference this conversation')
  await recallGlaciers().hover()
  await page.waitForTimeout(2_000)
  await attachScreenshot(page, CASE, 'chat-page-recall-button-hint')
  await recallGlaciers().click()
  const glaciersChip = () => page.getByTestId(`composer-recalled-page-${pageIDs['Glaciers']}`)
  expect(await until(async () => await exists(glaciersChip()) && (await chatValue(page)).startsWith('Showing latest ') && !(await exists(latest())), 10_000),
    `Recall returns to the bottom of the chat and notes the page in the composer; transcript=${await chatValue(page)}.`).toBe(true)
  expect(await labelOf(glaciersChip())).toBe('Recalling Glaciers')
  expect(await until(replyInView, 10_000), 'The chat is at its newest reply.').toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-recalling-in-composer')
  await page.getByTestId(`composer-recalled-page-remove-${pageIDs['Glaciers']}`).click()
  expect(await until(async () => !(await exists(glaciersChip())), 5_000), 'The recalled page can be dropped before sending.').toBe(true)

  await jump('Harbor')
  const recallHarbor = page.getByTestId(`chat-page-recall-${pageIDs['Harbor']}`)
  await expect(recallHarbor).toBeVisible()
  await attachScreenshot(page, CASE, 'newest-page-recall')
  await recallHarbor.click()
  await expect(page.getByTestId(`composer-recalled-page-${pageIDs['Harbor']}`)).toBeVisible()
  await page.getByTestId(`composer-recalled-page-remove-${pageIDs['Harbor']}`).click()

  // Recalling an old page sends it, and only it, with the next message.
  await jump('Topic 03')
  const recallTopic = () => page.getByTestId(`chat-page-recall-${pageIDs['Topic 03']}`)
  await expect(recallTopic()).toBeVisible({ timeout: 5_000 })
  await recallTopic().click()
  const topicChip = () => page.getByTestId(`composer-recalled-page-${pageIDs['Topic 03']}`)
  expect(await until(async () => await exists(topicChip()) && (await chatValue(page)).startsWith('Showing latest '), 10_000), await chatValue(page)).toBe(true)
  expect(await labelOf(topicChip())).toBe('Recalling Topic 03')
  // The turn is held while it starts, so the transcript shows a turn running.
  const launchPause = executable + '.launch-pause', launchReady = executable + '.launch-ready', launchRelease = executable + '.launch-release'
  writeFileSync(launchPause, '')
  const composer = chatSidebar(page).getByTestId('message-composer')
  await composer.click()
  await page.keyboard.type('What did we say before?')
  await expect(composer, 'The composer holds the typed message.').toHaveText('What did we say before?')
  const sendButton = chatSidebar(page).getByTestId('send-message-button')
  await expect(sendButton, 'Send is enabled for the typed message.').toBeEnabled({ timeout: 5_000 })
  await sendButton.click()
  expect(await until(() => existsSync(launchReady), 30_000), 'The recalling turn starts and is held.').toBe(true)
  expect(await until(async () => !(await exists(topicChip())), 5_000), "The composer's note clears once the message is sent.").toBe(true)
  await jump('Glaciers')
  await expect(recallGlaciers(), 'Recall is available before the running turn finishes.').toBeVisible()
  await attachScreenshot(page, CASE, 'chat-page-recall-visible-while-turn-runs')
  writeFileSync(launchRelease, '')
  expect(await until(async () => fixtureTurns(executable, 'What did we say before?').length > 0 && await noTurnIsRunning(playhouse, page), 60_000),
    'The recalling turn should finish.').toBe(true)
  rmSync(launchPause, { force: true })
  // At the chat's end its newest turn follows TranscriptLayout, as a task's conversation does: a
  // turn that fits keeps its question at the top with room under it, a taller one ends at its last row.
  await latest().click()
  expect(await until(async () => (await chatValue(page)).startsWith('Showing latest '), 10_000), 'Latest returns to the newest messages.').toBe(true)
  let newest: Awaited<ReturnType<typeof newestTurnAtEnd>>
  expect(await until(async () => {
    newest = await newestTurnAtEnd(page)
    return !!newest && newest.text.includes('What did we say before?') && newest.holds
  }, 10_000), `The chat's newest turn sits at its end as TranscriptLayout places it; ${JSON.stringify(newest)}.`).toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-anchors-newest-turn-at-end')
  await jump('Glaciers')
  await expect(recallGlaciers(), 'An earlier page still offers Recall once the turn settles.').toBeVisible({ timeout: 10_000 })
  // The page classifier's own turns quote the message too; the chat's turn is not one of them.
  const recalled = String(fixtureTurns(executable, 'What did we say before?').at(-1)?.userText ?? '')
  expect(recalled.includes('anchor-page:Topic-03:1'), 'The recalled page travels with the turn.').toBe(true)
  expect(recalled.includes('Topic 03 reply 1.')).toBe(true)
  expect(recalled.includes('Topic 04 reply 1.'), 'Only the recalled page is carried.').toBe(false)
  expect(recalled.includes('Glaciers reply 1.'), 'A page dropped from the composer is not carried.').toBe(false)

  // The lock persists across a relaunch; unlocked from the handle, the labels fold into it once
  // the pointer leaves them, and stay folded after a relaunch.
  ;({ app, page } = await refreshStandaloneChatSidebar(playhouse, app))
  expect(await until(async () => await exists(column()) && await valueOf(handle()) === 'locked', 10_000), 'Locked labels stay open after a relaunch.').toBe(true)
  expect(await valueOf(lock()), 'The lock stays closed after a relaunch.').toBe('locked')
  expect(await until(() => exists(label('Harbor')), 5_000)).toBe(true)
  await handle().click()
  expect(await until(async () => await valueOf(handle()) === 'open', 5_000), 'Clicking the locked handle unlocks the labels.').toBe(true)
  expect(await labelOf(handle())).toBe('Lock chat pages open')
  expect(await until(async () => await valueOf(lock()) === 'unlocked', 2_000), 'Unlocking opens the lock above the handle.').toBe(true)
  expect(await exists(column()), 'Unlocking under the pointer leaves the labels open until it leaves them.').toBe(true)
  await moveOffLabels()
  expect(await until(async () => !(await exists(column())) && await valueOf(handle()) === 'folded', 5_000), 'Unlocked labels fold back into the handle when the pointer leaves.').toBe(true)
  expect(await until(async () => !(await exists(lock())), 2_000), 'The lock goes with the folded labels.').toBe(true)
  await attachScreenshot(page, CASE, 'chat-page-anchors-unlocked-folded')
  ;({ app, page } = await refreshStandaloneChatSidebar(playhouse, app))
  expect(await until(async () => await exists(handle()) && await valueOf(handle()) === 'folded', 10_000), 'Unlocked labels stay folded into the handle after a relaunch.').toBe(true)
  expect(await exists(column())).toBe(false)
})

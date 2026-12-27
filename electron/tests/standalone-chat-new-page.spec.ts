import { existsSync, writeFileSync } from 'node:fs'
import type { Locator } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { decodePNG, pixel, type Bitmap } from './support/pixels'
import { expect, test } from './support/playhouse'
import {
  attachRegionScreenshot, box, chatPageSeparatorIsVisible, chatScroll, chatShowsBelowPage, exists, fixtureTurns, midX, midY, openChat, separators, until
} from './support/chatPages'
import { noTurnIsRunning } from './support/transcript-history'

/**
 * A standalone chat's New page (the plus on the line between the chat and its composer, and the
 * CLI's `conversation send --new-page`). Every New page control is driven in the window: the plus,
 * its separator and its remove button. The chat composer's Send is Electron 09's, so each message
 * the native case sends from the composer goes through `conversation send <chat-id>` here, with
 * `--new-page` when the composer showed the New page separator, as the composer's send would pass
 * it. A real composer then consumes that separator; the CLI send can't, so after such a send the
 * case removes it with its own remove button, standing in for the composer (marked below), and
 * the native assertions about the composer's own clearing are marked as not ported.
 */

const CASE = 'test_standalone_chat_new_page_skips_last_page_context'

// case-contract: test_standalone_chat_new_page_skips_last_page_context | A standalone chat's next message can start a new page, so it runs without the last page's context. Without it, a message continues the active page and resumes that page's provider session. The CLI's conversation send --new-page, and in the chat the small New page plus button, centered on the line between the chat and its composer (absent from an empty chat), open a page titled "New page" that Playhouse marks as the user's own, before the turn, whose turn starts a fresh provider session, never resuming the last page's: its prompt carries a Playhouse page header naming that "New page" as the current page, telling the agent the user started it for a new topic and to name it in close-turn, and listing the earlier page by title and ID only so it can still be read, while none of the last page's turns travel with it. While the turn runs it is already on that page, still titled "New page" with no messages, and the chat shows a "New page" separator without a remove button above the sent message and no plus button. The agent's close-turn --new-title names that page instead of opening another one, so the chat gains exactly one page, holding the turn, the earlier page keeps its own messages, and the next message without New page resumes the new page's session; a close-turn with --continues true and no title leaves the page to the fallback classifier, which names it from the message, so it never keeps its placeholder title. A New page send that fails leaves its empty page, which another New page send reuses, running there in a fresh session that opens with the New page header again and names it, and a send without New page instead removes it and continues the page before it, resuming that page's session; in the chat, a New page send that fails keeps its removable New page separator, so the next message still starts that page. In the chat, pressing the button replaces it with a "New page" separator with a remove button; removing it brings the button back and the next message continues the active page, and once a message is sent with it the turn sits under the page's separator showing its real title and the button comes back; no plus button shows while any turn runs, a plain one included. --new-page on a board task is invalid_argument. The page is opened in Playhouse's provider-neutral turn path before the provider session is chosen and the header reaches either provider as the same seeded context, so one representative provider (Claude) covers the case.
test('test_standalone_chat_new_page_skips_last_page_context', async ({ playhouse }) => {
  test.setTimeout(400_000)
  const executable = playhouse.claudeFixture('claude-fixture-ui-chat-new-page')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChat(page)
  const chatID: string = playhouse.cli('chat', 'open').id
  const firstPrompt = 'Name the largest moon of Jupiter.'
  const newPagePrompt = 'Suggest a quick pasta dinner.'
  const newPageAnswer = 'Cacio e pepe takes fifteen minutes.'
  const headerLine = 'The user started this new page for their message'
  const composer = page.getByTestId('message-composer')
  const button = page.getByTestId('new-chat-page-button')
  const separator = page.getByTestId('new-chat-page-separator')
  const remove = page.getByTestId('new-chat-page-remove')
  const frameOf = async (locator: Locator) => (await box(locator))!
  await expect(composer).toBeVisible({ timeout: 10_000 })
  expect(await exists(button), 'An empty chat has no page to leave, so it offers no New page button.').toBe(false)

  const status = () => playhouse.cli('chat', 'status')
  const activePage = (): Record<string, any> => status().activePage
  const pageTexts = (id: string): string[] => ((playhouse.cli('chat', 'page', 'read', id).messages ?? []) as any[]).map(message => message.text).filter(Boolean)
  const pageIDs = (): string[] => ((playhouse.cli('chat', 'page', 'list').pages ?? []) as any[]).map(page => page.id)
  /**
   * send(_:): the composer's message, through the CLI (Electron 09 composer), with `--new-page`
   * when the composer showed the New page separator; waits for the turn to finish.
   */
  const send = async (prompt: string, newPage = false) => {
    const before = fixtureTurns(executable, prompt).length
    const turn = playhouse.startCLI({}, 'conversation', 'send', chatID, '--message', prompt, ...(newPage ? ['--new-page'] : []))
    expect(await until(() => fixtureTurns(executable, prompt).length > before && noTurnIsRunning(playhouse), 30_000),
      `The chat turn ${prompt} should finish.`).toBe(true)
    return turn.finish()
  }

  // Electron 09 composer: sent through the CLI.
  expect((await send(firstPrompt)).status).toBe(0)
  const firstPage = activePage()
  const firstSession = String(fixtureTurns(executable, firstPrompt).at(-1)?.sessionID ?? '')
  expect(firstSession).not.toBe('')
  await expect(button, 'The New page button shows right above the composer.').toBeVisible({ timeout: 10_000 })
  const buttonFrame = await frameOf(button)
  expect(buttonFrame.y + buttonFrame.height, 'The button sits above the composer.').toBeLessThan((await frameOf(composer)).y)
  const buttonRule = page.getByTestId('new-chat-page-rule')
  expect(await exists(buttonRule), 'The button sits on a page rule.').toBe(true)
  const ruleFrame = await frameOf(buttonRule)
  expect(ruleFrame.width, 'The rule runs across the chat on both sides of the button.').toBeGreaterThan(buttonFrame.width * 4)
  // The composer's box sits inside 28 points of side padding; the line between the chat and the
  // composer runs past it on both sides, which a rule inside the composer could not.
  await expect(page.getByTestId('chat-composer'), "The composer's box is the chat-composer element.").toBeVisible()
  const composerBox = await frameOf(page.getByTestId('chat-composer'))
  expect(ruleFrame.x, 'The plus sits on the line between the chat and its composer, which runs past the composer\'s left edge.').toBeLessThanOrEqual(composerBox.x - 20)
  expect(ruleFrame.x + ruleFrame.width, 'The plus sits on the line between the chat and its composer, which runs past the composer\'s right edge.')
    .toBeGreaterThanOrEqual(composerBox.x + composerBox.width + 20)
  expect(Math.abs(midX(ruleFrame) - midX(buttonFrame)), 'The button sits centered on its rule.').toBeLessThan(2)
  expect(Math.abs(midY(ruleFrame) - midY(buttonFrame)), "The rule passes through the button's middle.").toBeLessThan(2)
  // The rule's hairlines are drawn: halfway between each end of the rule and the button, the
  // pixel column holds one line that stands out from the background, level with the button's middle.
  const luminance = (bitmap: Bitmap, x: number, y: number) => {
    const [r, g, b] = pixel(bitmap, x, y)
    return (0.299 * r + 0.587 * g + 0.114 * b) / 255
  }
  const ruleBitmap = decodePNG(await buttonRule.screenshot({ scale: 'css', animations: 'disabled' }))
  const ruleScale = ruleBitmap.width / ruleFrame.width
  const sideColumns: [string, number][] = [['left', (ruleFrame.x + buttonFrame.x) / 2], ['right', (buttonFrame.x + buttonFrame.width + ruleFrame.x + ruleFrame.width) / 2]]
  for (const [side, pointX] of sideColumns) {
    const x = Math.floor((pointX - ruleFrame.x) * ruleScale)
    const background = luminance(ruleBitmap, x, 0)
    const column = Array.from({ length: ruleBitmap.height }, (_, y) => Math.abs(luminance(ruleBitmap, x, y) - background))
    const lineRow = column.indexOf(Math.max(...column))
    expect(column[lineRow], `The ${side} hairline of the page rule is drawn.`).toBeGreaterThan(0.03)
    const lineY = ruleFrame.y + lineRow / ruleScale
    expect(Math.abs(lineY - midY(buttonFrame)), `The ${side} hairline passes through the button's middle.`).toBeLessThan(1.5)
    expect(column.filter(change => change > 0.03).length, `The ${side} side shows one thin line, not a filled band.`).toBeLessThanOrEqual(Math.ceil(2 * ruleScale))
  }
  // That line is the only one: in the same columns, nothing is drawn between it and the top
  // border of the composer's box, where the chat-composer element's frame begins.
  const boxTop = (await frameOf(page.getByTestId('chat-composer'))).y
  const firstRow = Math.floor(midY(buttonFrame) + 2)
  const lastRow = Math.floor(boxTop - 3)
  expect(lastRow, "The composer's box sits below the plus's line.").toBeGreaterThan(firstRow)
  const left = Math.floor(Math.min(...sideColumns.map(([, x]) => x)))
  const strip = decodePNG(await page.screenshot({
    scale: 'css', clip: { x: left, y: firstRow, width: Math.ceil(Math.max(...sideColumns.map(([, x]) => x))) - left + 1, height: lastRow - firstRow + 1 }
  }))
  for (const [side, pointX] of sideColumns) {
    const x = Math.floor(pointX) - left
    const background = luminance(strip, x, strip.height - 1)
    const strongest = Math.max(...Array.from({ length: strip.height }, (_, y) => Math.abs(luminance(strip, x, y) - background)))
    expect(strongest, `No second line sits on the ${side} between the plus's line and the composer.`).toBeLessThanOrEqual(0.03)
  }
  await attachScreenshot(page, CASE, 'standalone-chat-new-page-button')
  await attachRegionScreenshot(page, CASE, [buttonRule, composer], 'standalone-chat-new-page-button-close-up')

  // Pressing it adds the New page separator in its place; removing it brings the button back.
  await button.click()
  await expect(separator, 'Pressing New page adds a page separator.').toBeVisible({ timeout: 5_000 })
  expect((await page.getByTestId('new-chat-page-title').innerText()).trim()).toBe('New page')
  expect(await exists(remove), 'The new page can be removed.').toBe(true)
  expect(await exists(button), 'The button gives way to the new page\'s separator.').toBe(false)
  const separatorFrame = await frameOf(separator)
  expect(separatorFrame.y + separatorFrame.height, 'The separator sits above the composer.').toBeLessThan((await frameOf(composer)).y)
  await attachScreenshot(page, CASE, 'standalone-chat-new-page-separator')
  await attachRegionScreenshot(page, CASE, [separator, composer], 'standalone-chat-new-page-separator-close-up')
  await remove.click()
  await expect(button, 'Removing the new page brings the button back.').toBeVisible({ timeout: 5_000 })
  expect(await exists(separator)).toBe(false)

  // With the page removed, the message continues the active page in its session.
  // Electron 09 composer: sent through the CLI.
  await send(newPagePrompt)
  const continued = fixtureTurns(executable, newPagePrompt).at(-1)!
  expect(continued.resumed, "A message without New page resumes the active page's session.").toBe(true)
  expect(continued.sessionID).toBe(firstSession)
  expect(String(continued.userText ?? '')).not.toContain(headerLine)
  expect(activePage().id).toBe(firstPage.id)

  // New page, then a message: a fresh session without the last page's turns. While the turn
  // runs, its page's separator stays above it, without a remove button or the plus.
  await expect(button).toBeVisible({ timeout: 10_000 })
  await button.click()
  await expect(separator).toBeVisible({ timeout: 5_000 })
  const hold = executable + '.hold-new-page', active = executable + '.new-page-active', release = executable + '.new-page-release'
  writeFileSync(hold, 'Hold the New page turn.\n')
  const before = fixtureTurns(executable, newPagePrompt).length
  // Electron 09 composer: sent through the CLI, with the composer's New page as --new-page.
  const held = playhouse.startCLI({}, 'conversation', 'send', chatID, '--message', newPagePrompt, '--new-page')
  expect(await until(() => existsSync(active), 30_000), 'The New page turn is held.').toBe(true)
  // Stand-in for the composer: its send consumes the New page above it, which the CLI send can't.
  await remove.click()
  const sentMessages = () => chatScroll(page).locator(`[data-testid^="user-message-"][aria-label*=${JSON.stringify(newPagePrompt)}]`)
  const newestSentMessage = async () => {
    let newest: { y: number; locator: Locator } | undefined
    for (const row of await sentMessages().all()) {
      const frame = await row.boundingBox()
      if (frame && (!newest || frame.y > newest.y)) newest = { y: frame.y, locator: row }
    }
    return newest
  }
  // The native composer moves its New page separator above the sent message; here that is the
  // transcript's page separator, still titled New page, which has no remove button.
  const runningSeparator = separators(page, 'New page')
  expect(await until(async () => await exists(runningSeparator) && !!(await newestSentMessage()), 10_000), 'The running turn shows the new page\'s separator.').toBe(true)
  expect(await exists(chatScroll(page).getByTestId('new-chat-page-remove')), 'A sent message\'s page can no longer be removed.').toBe(false)
  expect(await exists(button), 'No New page button while the turn runs.').toBe(false)
  const running = activePage()
  expect((await frameOf(runningSeparator)).y + (await frameOf(runningSeparator)).height, 'The separator sits above the sent message.')
    .toBeLessThan((await newestSentMessage())!.y)
  expect(running.title, "The running turn is on the user's page.").toBe('New page')
  expect(running.messageCount).toBe(0)
  await attachScreenshot(page, CASE, 'standalone-chat-new-page-turn-running')
  await attachRegionScreenshot(page, CASE, [runningSeparator, (await newestSentMessage())?.locator ?? sentMessages().last()], 'standalone-chat-new-page-turn-running-close-up')
  writeFileSync(release, 'Release the New page turn.\n')
  expect(await until(() => fixtureTurns(executable, newPagePrompt).length > before && noTurnIsRunning(playhouse), 30_000), 'The New page turn should finish.').toBe(true)
  await held.finish()
  const fresh = fixtureTurns(executable, newPagePrompt).at(-1)!
  const freshText = String(fresh.userText ?? '')
  expect(fresh.resumed, "A New page message never resumes the last page's session.").toBe(false)
  expect(fresh.sessionID).not.toBe(firstSession)
  expect(freshText.includes('Current page: "New page" (id: '), "The header names the user's new page.").toBe(true)
  expect(freshText.includes(headerLine), 'The header tells the agent the user started a new topic.').toBe(true)
  expect(freshText.includes(`- "${firstPage.title ?? ''}" (id: ${firstPage.id ?? ''}, `), 'The earlier page stays listed by title and ID.').toBe(true)
  for (const earlier of ['Ganymede', newPageAnswer, firstPrompt]) {
    expect(freshText.includes(earlier), "None of the last page's turns travel with a New page message.").toBe(false)
  }
  expect(status().missedPreviousPageSignal).toBe(false)
  const newPage = activePage()
  expect(newPage.id, 'The turn is filed on the page it ran on.').toBe(running.id)
  expect(newPage.title, "close-turn names the user's page.").toBe('Pasta dinner')
  expect(pageIDs(), "close-turn names the user's page rather than opening another one.").toEqual([newPage.id, firstPage.id])
  expect(pageTexts(newPage.id), 'The New page turn is filed on the new page.').toEqual([newPagePrompt, newPageAnswer])
  expect(pageTexts(firstPage.id).length, 'The earlier page keeps its own messages.').toBe(4)
  expect(playhouse.cli('chat', 'page', 'read', firstPage.id).page.closedAt, 'The earlier page is closed.').toBeTruthy()
  expect(await until(() => chatPageSeparatorIsVisible(page, 'Pasta dinner'), 10_000),
    "The sent turn sits under its page's separator, showing the page's real title.").toBe(true)
  expect(await chatShowsBelowPage(page, newPageAnswer, 'Pasta dinner')).toBe(true)
  // Not ported: 'Sending the message uses up the new page'. The composer's send takes the New page
  // marker (Electron 09); here the CLI sends, so the marker's removal would be the test's own.
  await expect(button, 'The button comes back once the message is sent.').toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, CASE, 'standalone-chat-new-page-titled-after-send')
  await attachRegionScreenshot(page, CASE, [separators(page, 'Pasta dinner'), (await newestSentMessage())?.locator ?? sentMessages().last(), button], 'standalone-chat-new-page-titled-close-up')

  // The next message without New page continues the new page's session. No plus button shows
  // while any turn runs, a plain one included.
  writeFileSync(hold, 'Hold the plain turn.\n')
  const beforeFollowUp = fixtureTurns(executable, newPagePrompt).length
  // Electron 09 composer: sent through the CLI.
  const plain = playhouse.startCLI({}, 'conversation', 'send', chatID, '--message', newPagePrompt)
  expect(await until(() => existsSync(active), 30_000), 'The plain turn is held.').toBe(true)
  expect(await until(async () => !(await exists(button)), 10_000), 'No New page button while a plain turn runs.').toBe(true)
  expect(await exists(separator), 'A plain turn starts no new page.').toBe(false)
  writeFileSync(release, 'Release the plain turn.\n')
  expect(await until(() => fixtureTurns(executable, newPagePrompt).length > beforeFollowUp && noTurnIsRunning(playhouse), 30_000), 'The plain turn should finish.').toBe(true)
  await plain.finish()
  const followUp = fixtureTurns(executable, newPagePrompt).at(-1)!
  expect(followUp.resumed).toBe(true)
  expect(followUp.sessionID).toBe(fresh.sessionID)
  expect(activePage().id).toBe(newPage.id)

  // A New page send that fails leaves its empty page; trying New page again reuses it.
  const failedNewPageSend = () => {
    writeFileSync(executable + '.fail-new-page', 'Fail the New page turn.\n')
    expect(playhouse.cliFailure('conversation', 'send', chatID, '--message', newPagePrompt, '--new-page').status).toBe(1)
    return activePage()
  }
  const failed = failedNewPageSend()
  expect(failed.title).toBe('New page')
  expect(failed.messageCount).toBe(0)
  expect(failedNewPageSend().id, 'Retrying New page reuses its unfilled page.').toBe(failed.id)
  expect(pageIDs().length).toBe(3)
  // Sending from the chat without New page then undoes that page and continues the page before it.
  await expect(button).toBeVisible({ timeout: 10_000 })
  expect(await exists(separator)).toBe(false)
  // Electron 09 composer: sent through the CLI.
  await send(newPagePrompt)
  const undone = fixtureTurns(executable, newPagePrompt).at(-1)!
  expect(undone.resumed, "Without New page the message continues the earlier page's session.").toBe(true)
  expect(undone.sessionID).toBe(fresh.sessionID)
  expect(String(undone.userText ?? '')).not.toContain(headerLine)
  expect(activePage().id).toBe(newPage.id)
  expect(pageIDs(), 'The unfilled New page is gone.').toEqual([newPage.id, firstPage.id])

  // A New page send from the chat that fails keeps its New page, so the next message still
  // starts it, on the same page, in a fresh session.
  writeFileSync(executable + '.fail-new-page', 'Fail the New page turn.\n')
  await expect(button).toBeVisible({ timeout: 10_000 })
  await button.click()
  await expect(separator).toBeVisible({ timeout: 5_000 })
  // Electron 09 composer: sent through the CLI, with the composer's New page as --new-page.
  expect((await send(newPagePrompt, true)).status, 'The failed New page send reports its failure.').not.toBe(0)
  // Not ported faithfully: the native composer takes the New page into its send and puts it back
  // when the send fails. Without that send it never leaves; the separator and its remove button
  // are still checked.
  await expect(separator, 'The failed send keeps its New page separator.').toBeVisible({ timeout: 10_000 })
  await expect(remove, 'The kept New page can still be removed.').toBeVisible({ timeout: 10_000 })
  expect(await exists(button)).toBe(false)
  const failedInChat = activePage()
  expect(failedInChat.title).toBe('New page')
  expect(failedInChat.messageCount).toBe(0)
  await attachScreenshot(page, CASE, 'standalone-chat-new-page-kept-after-failed-send')
  // Electron 09 composer: sent through the CLI, with the kept New page as --new-page.
  await send(newPagePrompt, true)
  // Stand-in for the composer: its send consumes the New page, which the CLI send can't.
  await remove.click()
  const retried = fixtureTurns(executable, newPagePrompt).at(-1)!
  expect(retried.resumed, 'The retried New page message starts a fresh session.').toBe(false)
  expect(retried.sessionID).not.toBe(fresh.sessionID)
  expect(String(retried.userText ?? ''), 'The retry opens with the New page header again.').toContain(headerLine)
  expect(String(retried.userText ?? '')).not.toContain(newPageAnswer)
  const retriedPage = activePage()
  expect(retriedPage.id, 'The retry lands on the kept page.').toBe(failedInChat.id)
  expect(retriedPage.title).toBe('Pasta dinner')
  expect(pageIDs().length).toBe(3)

  // An agent that closes a New page turn with --continues true and no title leaves the page to
  // the fallback classifier, which names it from the message.
  writeFileSync(executable + '.continue-new-page', 'Continue the New page turn.\n')
  await expect(button).toBeVisible({ timeout: 10_000 })
  await button.click()
  await expect(separator).toBeVisible({ timeout: 5_000 })
  // Electron 09 composer: sent through the CLI, with the composer's New page as --new-page.
  await send(newPagePrompt, true)
  // Stand-in for the composer: its send consumes the New page, which the CLI send can't.
  await remove.click()
  expect(await until(() => status().missedPreviousPageSignal === false && activePage()?.title === 'Classified pasta', 30_000),
    'The user\'s page never keeps its placeholder title.').toBe(true)
  const named = activePage()
  expect(named.id).not.toBe(retriedPage.id)
  expect(pageTexts(named.id)).toEqual([newPagePrompt, newPageAnswer])
  expect(pageIDs().length).toBe(4)
  expect(await until(() => chatPageSeparatorIsVisible(page, 'Classified pasta'), 10_000), "The classifier's title replaces New page in the transcript.").toBe(true)

  // Chat pages belong to the standalone chat only.
  const boardTask: string = playhouse.cli('task', 'create', '--title', 'New page rejection', '--prompt', 'Fixture task description.').id
  const rejected = playhouse.cliFailure('conversation', 'send', boardTask, '--message', 'Hello', '--new-page')
  expect(rejected.status).toBe(2)
  expect(rejected.code).toBe('invalid_argument')
})

import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  chatSidebar, chatStatus, classifierTurns, fixtureTurns, openChatSidebar, pageMessages, refreshChatSidebar, separatorShows
} from './support/chatTurns'
import { noTurnIsRunning } from './support/transcript-history'
import { fixtureTurnCount, transcriptMessage } from './support/transcript-live'
import { cliResponse } from './support/transcript-turns'

const CASE = 'test_standalone_chat_claude_fallback_classifier'

// case-contract: test_standalone_chat_claude_fallback_classifier | When a standalone chat uses Claude, a missed page signal invokes the Haiku helper at low effort; a malformed result is rejected and retried, an unrelated later question and its assistant reply move to a new titled page, the UI keeps page evaluation visually quiet without blocking the primary answer, updates the transcript separator when classification completes, and holds a following send until the decision resolves, and appends the related follow-up in chronological order. The Claude-specific model and effort arguments are verified through the real CLI/XPC path. An explicit page start during a pending fallback cancels its stale result, keeps the missed turn on its original page, and clears the warning. If all helper results are invalid, the pending decision remains durable, blocks the next provider send, and retries after the helper recovers; the UI keeps the unresolved state visually quiet and sends successfully once recovery completes.
test('test_standalone_chat_claude_fallback_classifier', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-chat-page-fallback')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  const opened = playhouse.cli('chat', 'open')
  expect(opened.id).toBeTruthy()
  expect(opened.conversationProvider).toBe('claude')
  const chat: string = opened.id
  const firstPage = playhouse.cli('chat', 'page', 'new', '--title', 'General chat').page
  const hold = executable + '.hold-classifier', active = executable + '.classifier-active', release = executable + '.classifier-release'
  const texts = (pageID: string) => pageMessages(playhouse, pageID).map(message => message.text)
  const quietPageEvaluation = async (moment: string) => {
    await expect(page.getByTestId('chat-active-page-title'), `Page titles should appear in transcript separators, not the header (${moment}).`).toHaveCount(0)
    await expect(page.getByTestId('chat-missed-page-signal-notice'), `Page evaluation should stay visually quiet (${moment}).`).toHaveCount(0)
    await expect(chatSidebar(page).getByRole('progressbar'), `Page evaluation should not show a loader in the chat sidebar (${moment}).`).toHaveCount(0)
  }
  // Electron 09 composer: sent through the CLI. The native case also checks the composer's Send
  // is enabled without a repository parent; the composer's Send is Electron 09's.
  const send = (text: string) => playhouse.startCLI({}, 'conversation', 'send', chat, '--message', text)

  // The first turn's page decision is held after the primary answer.
  writeFileSync(hold, '')
  const volcanoes = send('Tell me about volcanoes')
  await expect.poll(() => existsSync(active), { timeout: 15_000, message: 'The Haiku fallback should remain held after the primary Claude turn finishes.' }).toBe(true)
  await quietPageEvaluation('while the fallback is held')
  await expect(transcriptMessage(page, 'OK.'), 'The primary Claude answer should be visible while fallback classification is pending.').toBeAttached({ timeout: 10_000 })
  await expect.poll(() => noTurnIsRunning(playhouse), { timeout: 10_000, message: 'A background classifier must not keep the chat turn running.' }).toBe(true)
  await expect.poll(() => separatorShows(page, 'General chat'), { timeout: 10_000, message: 'The pending turn shows under its current page.' }).toBe(true)
  await attachScreenshot(page, CASE, 'Page evaluation stays quiet while the fallback is held')
  await volcanoes.finish(30_000)

  // A following send waits for the held decision.
  const saturn = send("Tell me about Saturn's rings")
  await page.waitForTimeout(3_000)
  expect(fixtureTurnCount(executable, "Tell me about Saturn's rings"), 'The queued Claude turn should wait for the prior page decision.').toBe(0)
  writeFileSync(release, 'Release classifier.\n')
  await expect.poll(async () => await separatorShows(page, 'Saturn Rings') && chatStatus(playhouse)?.missedPreviousPageSignal === false, {
    timeout: 30_000, message: 'The Haiku fallback should persist and visibly show the title Saturn Rings.'
  }).toBe(true)
  await expect(page.getByTestId('chat-missed-page-signal-notice')).toHaveCount(0)
  await saturn.finish(60_000)

  const more = send('One more thought about Saturn')
  await expect.poll(() => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Saturn Rings') return false
    return JSON.stringify(texts(status.activePage.id)) === JSON.stringify(["Tell me about Saturn's rings", 'OK.', 'One more thought about Saturn', 'OK.'])
  }, { timeout: 30_000, message: 'The related follow-up must finish on the selected page in transcript order.' }).toBe(true)
  await more.finish(30_000)
  await expect.poll(() => separatorShows(page, 'Saturn Rings'), { timeout: 10_000 }).toBe(true)

  const activePage = chatStatus(playhouse)!.activePage
  expect(activePage.id).not.toBe(firstPage.id)
  const firstMessages = pageMessages(playhouse, firstPage.id)
  expect(firstMessages.some(message => message.role === 'user' && message.text === 'Tell me about volcanoes')).toBe(true)
  expect(firstMessages.some(message => message.role === 'assistant' && message.text === 'OK.')).toBe(true)
  expect(firstMessages.filter(message => message.role === 'assistant' && message.text === 'OK.').length,
    'The Saturn assistant reply must not remain duplicated on the Volcanoes page.').toBe(1)
  expect(texts(activePage.id), 'A related turn after fallback must append in chronological order.')
    .toEqual(["Tell me about Saturn's rings", 'OK.', 'One more thought about Saturn', 'OK.'])
  expect(firstMessages.some(message => message.text === "Tell me about Saturn's rings")).toBe(false)
  const pages: any[] = playhouse.cli('chat', 'page', 'list').pages
  expect(pages.length).toBe(2)
  expect(new Set(pages.map(entry => entry.title))).toEqual(new Set(['Volcanoes', 'Saturn Rings']))
  const classifications = classifierTurns(executable)
  expect(classifications.length, 'The fallback should retry one malformed result and classify a later follow-up.').toBe(4)
  for (const turn of classifications) {
    expect(turn.effort).toBe('low')
    const args: string[] = turn.arguments ?? []
    expect(args[args.indexOf('--model') + 1]).toBe('haiku')
  }
  await attachScreenshot(page, CASE, 'Fallback classifier titled the Saturn page')

  // An explicit page start during a pending fallback cancels its stale result.
  const priorPageID: string = activePage.id
  rmSync(active, { force: true })
  rmSync(release, { force: true })
  writeFileSync(hold, '')
  const neptune = send('Tell me about Neptune')
  await expect.poll(() => existsSync(active), { timeout: 15_000 }).toBe(true)
  const explicitPage = playhouse.cli('chat', 'page', 'new', '--title', 'Explicit topic').page
  ;({ app, page } = await refreshChatSidebar(playhouse, app))
  // A page's title separator is drawn before its first message, so the new page shows
  // once a turn lands on it (asserted after the Mars send below).
  await expect(page.getByTestId('chat-missed-page-signal-notice')).toHaveCount(0)
  writeFileSync(release, 'Release classifier.\n')
  await expect.poll(() => chatStatus(playhouse)?.activePage?.id, { timeout: 30_000 }).toBe(explicitPage.id)
  await neptune.finish(30_000)
  expect(pageMessages(playhouse, explicitPage.id)).toEqual([])
  const oldPageMessages = pageMessages(playhouse, priorPageID)
  expect(oldPageMessages.some(message => message.text === 'Tell me about Neptune')).toBe(true)
  expect(oldPageMessages.some(message => message.role === 'assistant' && message.text === 'OK.')).toBe(true)

  // Every helper result invalid: the decision stays durable and blocks the next send.
  const classifierFailure = executable + '.fail-classifier'
  writeFileSync(classifierFailure, '')
  const mars = send('Tell me about Mars')
  await expect.poll(() => chatStatus(playhouse)?.missedPreviousPageSignal, { timeout: 30_000 }).toBe(true)
  await expect.poll(() => separatorShows(page, 'Explicit topic'), {
    timeout: 10_000, message: "The explicit page's title should appear with its first message."
  }).toBe(true)
  await expect.poll(() => noTurnIsRunning(playhouse), { timeout: 10_000, message: 'The Mars turn should finish before the next send.' }).toBe(true)
  await mars.finish(30_000)
  await quietPageEvaluation('while the decision is unresolved')
  // Electron 09 composer: sent through the CLI. Not ported: the composer's error banner
  // (codex-chat-error), Electron 09's; the CLI send reports the same refusal.
  const blocked = cliResponse(playhouse, {}, 'conversation', 'send', chat, '--message', 'Do not overtake Mars')
  expect(blocked.status, 'Claude chat should refuse a send while a prior page decision is still unresolved.').not.toBe(0)
  expect(String(blocked.response.error?.message ?? '')).toContain('still pending')
  expect(fixtureTurns(executable).some(turn => turn.userText === 'Do not overtake Mars'), 'The blocked follow-up must not reach the provider.').toBe(false)
  rmSync(classifierFailure, { force: true })
  playhouse.cli('chat', 'status')
  const retryStatus = playhouse.cli('chat', 'status')
  expect(retryStatus.missedPreviousPageSignal ?? true).toBe(false)
  expect(retryStatus.activePage?.title).toBe('Mars')
  ;({ app, page } = await refreshChatSidebar(playhouse, app))
  await expect.poll(() => separatorShows(page, 'Mars'), { timeout: 10_000 }).toBe(true)
  await expect(page.getByTestId('chat-missed-page-signal-notice')).toHaveCount(0)
  await attachScreenshot(page, CASE, 'Recovered fallback titled the Mars page')
  // Electron 09 composer: sent through the CLI.
  const another = send('Another thought about Mars')
  await expect.poll(() => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Mars') return false
    return texts(status.activePage.id).includes('Another thought about Mars')
  }, { timeout: 30_000, message: 'A new send should work once the pending page decision has recovered.' }).toBe(true)
  await another.finish(30_000)
})

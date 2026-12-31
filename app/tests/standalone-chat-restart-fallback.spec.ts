import { readFileSync, rmSync, writeFileSync } from 'node:fs'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  activePage, chatEvents, chatStatus, launchRestartFixtureChat, openChatSidebar, pageTexts, scanChat, sendFiledRestartChatTurn, separators, showsBelowPage,
  startRestartChatTurn
} from './support/chatTurns'
import { killDaemon } from './support/transcript-resume'

const CASE = 'test_standalone_chat_reattached_turn_without_close_turn_uses_fallback'

/**
 * Every message is sent from the chat's composer, and the window's send is in flight when its
 * daemon dies. The open window starts the next daemon while it reconnects, which follows the turn
 * (or its nudge) to its end.
 */
// case-contract: test_standalone_chat_reattached_turn_without_close_turn_uses_fallback | A standalone chat turn that is still running when its daemon dies and then ends without close-turn is filed by the daemon that followed it on the active page, marked as a missed page signal, and handed to the background page classifier, which moves it to the new page it titles; the earlier page keeps only its own turn and nothing stays pending. When the daemon instead dies during the close-turn nudge that follows a turn without close-turn, the daemon that follows the nudge files the user's turn, never the nudge, hands it to the classifier the same way, and the chat keeps accepting sends. The missed-signal and classifier path is shared by Claude and Codex once a reattached turn ends, so one representative provider (Claude) covers this case.
test('test_standalone_chat_reattached_turn_without_close_turn_uses_fallback', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const launched = await launchRestartFixtureChat(playhouse)
  const { executable, chat } = launched
  let page = launched.page
  await sendFiledRestartChatTurn(page, playhouse, executable, 'Name a moon of Mars.')
  const earlierID: string = activePage(playhouse)?.id
  const settledOn = (expected: string[], exclude?: string) => {
    let texts: string[] = []
    let id = ''
    return {
      check: () => {
        const status = chatStatus(playhouse)
        if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Restart fallback' || status.activePage.id === exclude) return false
        id = status.activePage.id
        texts = pageTexts(playhouse, id)
        return JSON.stringify(texts) === JSON.stringify(expected)
      },
      texts: () => texts, id: () => id
    }
  }

  const question = 'How do I rotate a signing key?'
  await startRestartChatTurn(page, executable, question)
  await attachScreenshot(page, CASE, 'standalone-chat-restart-fallback-1-turn-in-flight')
  await killDaemon(playhouse)
  page = await (await playhouse.launch()).firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  writeFileSync(executable + '.reattach-release-quiet', '')
  const first = settledOn([question, 'Before restart.', 'After restart.'])
  await expect.poll(first.check, { timeout: 40_000, message: 'The background classifier moves the reattached turn to its new page.' }).toBe(true)
  await expect.poll(async () => (await separators(page, 'Restart fallback').count()) > 0, {
    timeout: 20_000, message: 'The transcript shows the classifier\'s page above the reattached turn.'
  }).toBe(true)
  await expect.poll(() => showsBelowPage(page, 'After restart.', 'Restart fallback'), {
    timeout: 20_000, message: "The window shows the reattached turn's answer under the classifier's page."
  }).toBe(true)
  expect(pageTexts(playhouse, earlierID)).toEqual(['Name a moon of Mars.', 'Before restart.', 'After restart.'])
  expect(chatEvents(playhouse, chat, 'chat.page.reattached_turn.filed').map(event => event.signal),
    'No close-turn ran, so the filing marks a missed signal.').toEqual(['missed'])
  expect(chatEvents(playhouse, chat, 'chat.page.fallback.scheduled').length, 'The missed signal schedules the background classifier.').toBeGreaterThan(0)
  await expect.poll(() => showsBelowPage(page, 'Before restart.', 'Restart fallback')).toBe(true)
  const recoveredReplies = page.getByTestId('chat-sidebar').locator('[data-testid^="assistant-message-"]')
  await expect.poll(async () => (await recoveredReplies.allTextContents()).slice(-2).map(text => text.trim())).toEqual(['Before restart.', 'After restart.'])
  await expect(page.getByTestId('chat-sidebar').getByTestId('model-picker-menu')).toContainText('Sonnet')
  await expect(page.getByTestId('chat-sidebar')).not.toContainText('Worked for 0s')
  await attachScreenshot(page, CASE, 'standalone-chat-restart-fallback-2-classified')

  // The next turn skips close-turn in a live daemon, which then dies during the nudge.
  const firstFallbackID: string = activePage(playhouse)?.id
  const nudgedQuestion = 'Which key size should I use?'
  writeFileSync(executable + '.reattach-hold-nudge', '')
  await startRestartChatTurn(page, executable, nudgedQuestion)
  rmSync(executable + '.reattach-ready', { force: true })
  writeFileSync(executable + '.reattach-release-quiet', '')
  await expect.poll(() => {
    try { return readFileSync(executable + '.reattach-ready', 'utf8').toLowerCase().includes('outcome nudge') } catch { return false }
  }, { timeout: 20_000, message: 'The turn without close-turn gets its nudge, which holds.' }).toBe(true)
  await attachScreenshot(page, CASE, 'standalone-chat-restart-fallback-3-nudge-in-flight')
  await killDaemon(playhouse)
  page = await (await playhouse.launch()).firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  writeFileSync(executable + '.reattach-release-quiet', '')
  const nudged = settledOn([nudgedQuestion, 'Before restart.', 'After restart.'], firstFallbackID)
  await expect.poll(nudged.check, {
    timeout: 40_000, message: 'The user\'s turn behind the followed nudge is filed and classified, never the nudge.'
  }).toBe(true)
  const nudgedPageID = nudged.id()
  // The transcript renders only rows near the view, so the two separators are counted as the chat
  // is scanned from its end, by the row each one starts.
  const separatorRows = new Set<string>()
  const bothSeparators = async () => {
    for (const row of await separators(page, 'Restart fallback').evaluateAll(elements =>
      elements.map(element => element.closest<HTMLElement>('[data-row]')?.dataset.row ?? ''))) if (row) separatorRows.add(row)
    return separatorRows.size === 2
  }
  await expect.poll(async () => { separatorRows.clear(); return await scanChat(page, bothSeparators) }, {
    timeout: 20_000, message: "The window shows the classifier's second page as its own separator."
  }).toBe(true)
  await expect.poll(() => showsBelowPage(page, nudgedQuestion, 'Restart fallback'), {
    timeout: 20_000, message: 'The user\'s turn shows under the new page, below its separator.'
  }).toBe(true)
  expect(chatEvents(playhouse, chat, 'chat.page.reattached_turn.filed').map(event => event.signal)).toEqual(['missed', 'missed'])
  await sendFiledRestartChatTurn(page, playhouse, executable, 'Thanks, that settles it.')
  expect(pageTexts(playhouse, nudgedPageID).slice(-3), 'The chat keeps accepting sends.')
    .toEqual(['Thanks, that settles it.', 'Before restart.', 'After restart.'])
  await attachScreenshot(page, CASE, 'standalone-chat-restart-fallback-4-chat-keeps-sending')
})

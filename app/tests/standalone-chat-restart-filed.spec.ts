import { writeFileSync } from 'node:fs'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  activePage, chatEvents, chatStatus, closeHeldChatTurn, launchRestartFixtureChat, openChatSidebar, pageTexts, sendFiledRestartChatTurn, separatorShows,
  showsBelowPage, startRestartChatTurn
} from './support/chatTurns'
import { transcriptMessage } from './support/transcript-live'
import { killDaemon } from './support/transcript-resume'

const CASE = 'test_standalone_chat_turn_filed_after_daemon_restart'

/**
 * Every message is sent from the chat's composer, and the window's send is in flight when its
 * daemon dies. The open window starts the next daemon while it reconnects, which follows the turn.
 */
// case-contract: test_standalone_chat_turn_filed_after_daemon_restart | A standalone chat turn that is still running when its daemon dies is followed by the next daemon, and when it ends with close-turn --continues false that daemon files the turn's question and answers on the new titled page the close-turn opened, exactly once, leaving the earlier page as it was and no page decision pending. The page's first session is seeded with that turn, so the next question reaches the provider with the turn's question and answer. Filing reads Playhouse's own close-turn record and turn transcript, shared by Claude and Codex once a reattached turn ends, so one representative provider (Claude) covers this case.
test('test_standalone_chat_turn_filed_after_daemon_restart', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const launched = await launchRestartFixtureChat(playhouse)
  const { executable, chat } = launched
  let page = launched.page
  await sendFiledRestartChatTurn(page, playhouse, executable, 'Name a moon of Mars.')
  const earlierID: string = activePage(playhouse)?.id
  expect(earlierID).toBeTruthy()
  const earlierTexts = ['Name a moon of Mars.', 'Before restart.', 'After restart.']
  expect(pageTexts(playhouse, earlierID), 'The daemon that sent the first turn files it.').toEqual(earlierTexts)

  const question = 'Could the Android build be split into parallel steps?'
  await startRestartChatTurn(page, executable, question)
  await attachScreenshot(page, CASE, 'standalone-chat-restart-1-turn-in-flight')
  await killDaemon(playhouse)
  page = await (await playhouse.launch()).firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  // The relaunched app reconnects to the provider, which follows the turn: its agent opens a
  // new page with close-turn and finishes the answer.
  await closeHeldChatTurn(executable, 'Parallel Android build')
  writeFileSync(executable + '.reattach-release-quiet', '')
  await expect.poll(() => separatorShows(page, 'Parallel Android build'), {
    timeout: 30_000, message: 'The reattached turn shows under the page its close-turn opened.'
  }).toBe(true)
  await expect.poll(() => showsBelowPage(page, 'After restart.', 'Parallel Android build'), {
    timeout: 20_000, message: "The window shows the reattached turn's answer under its new page."
  }).toBe(true)
  let pageID = ''
  let texts: string[] = []
  await expect.poll(() => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Parallel Android build') return false
    pageID = status.activePage.id
    texts = pageTexts(playhouse, pageID)
    return JSON.stringify(texts) === JSON.stringify([question, 'Before restart.', 'After restart.'])
  }, { timeout: 20_000, message: `The reattached turn is filed once on the page its close-turn opened: ${texts}` }).toBe(true)
  expect(pageTexts(playhouse, earlierID), 'The earlier page keeps only its own turn.').toEqual(earlierTexts)
  const filed = chatEvents(playhouse, chat, 'chat.page.reattached_turn.filed')
  expect(filed.map(event => [event.pageID ?? '', event.signal ?? '']), 'The reattached filing is recorded in diagnostics.').toEqual([[pageID, 'close-turn']])
  await attachScreenshot(page, CASE, 'standalone-chat-restart-2-turn-filed-on-new-page')

  // The new page's first session is seeded with the turn that opened it.
  const seeded = await sendFiledRestartChatTurn(page, playhouse, executable, 'Which step would be slowest?')
  expect(seeded, "The new page's session carries the reattached turn's question.").toContain(question)
  expect(seeded, "The new page's session carries the reattached turn's answer.").toContain('After restart.')
  expect(seeded, "An earlier page never reaches the new page's session.").not.toContain('Name a moon of Mars.')
  expect(pageTexts(playhouse, pageID).slice(0, 3), 'A later turn never files the reattached turn again.').toEqual([question, 'Before restart.', 'After restart.'])
  await expect(transcriptMessage(page, 'Which step would be slowest?')).toBeAttached({ timeout: 10_000 })
  await attachScreenshot(page, CASE, 'standalone-chat-restart-3-next-turn-seeded')
})

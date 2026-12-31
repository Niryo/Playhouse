import { writeFileSync } from 'node:fs'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  activePage, chatEvents, chatStatus, closeHeldChatTurn, launchRestartFixtureChat, openChatSidebar, pageTexts, pageTitled,
  sendFiledRestartChatTurn, separatorShows, showsBelowPage, startRestartChatTurn
} from './support/chatTurns'
import { agentIsAlive, agentManifest, killDaemon } from './support/transcript-resume'

const CASE = 'test_standalone_chat_codex_turns_survive_daemon_restart'

/**
 * Every message is sent from the chat's composer, and the window's send is in flight when its
 * daemon dies. The open window starts the next daemon while it reconnects, which follows the turn
 * in its shared app-server.
 */
// case-contract: test_standalone_chat_codex_turns_survive_daemon_restart | A Codex standalone chat turn survives daemon restarts, each of its agent messages stored on its own as the turn streamed it. A turn still running in its shared app-server when its daemon dies is followed by the next daemon, and when it ends with close-turn --continues false that daemon files its question and answers once on the new titled page, found from the turn's durable in-flight record and close-turn record, with no page decision left pending. A turn whose daemon and app-server both die after its close-turn opened a new page is filed on that page, with what its stored transcript holds, by the next daemon as it starts, before the next send seeds; that send's fresh page session carries the recovered turn, and the recovery is recorded in diagnostics.
test('test_standalone_chat_codex_turns_survive_daemon_restart', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const launched = await launchRestartFixtureChat(playhouse, 'codex')
  const { executable, chat } = launched
  let app: ElectronApplication = launched.app
  let page: Page = launched.page
  await sendFiledRestartChatTurn(page, playhouse, executable, 'Name a moon of Mars.')
  const earlierID: string = activePage(playhouse)?.id
  // Each agent message is stored on its own, as the turn streamed it.
  const answer = ['Before restart.', 'After restart.']
  const earlierTexts = ['Name a moon of Mars.', ...answer]
  expect(pageTexts(playhouse, earlierID), 'The daemon that sent the first turn files it.').toEqual(earlierTexts)

  // The relaunched app reconnects to the provider, which follows the running turn; its agent
  // opens a new page with close-turn and finishes.
  const question = 'Could the Android build be split into parallel steps?'
  await startRestartChatTurn(page, executable, question)
  await attachScreenshot(page, CASE, 'standalone-chat-codex-restart-1-turn-in-flight')
  await killDaemon(playhouse)
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  await closeHeldChatTurn(executable, 'Parallel Android build')
  writeFileSync(executable + '.reattach-release-quiet', '')
  await expect.poll(() => separatorShows(page, 'Parallel Android build'), {
    timeout: 40_000, message: 'The reattached Codex turn shows under the page its close-turn opened.'
  }).toBe(true)
  await expect.poll(() => showsBelowPage(page, 'After restart.', 'Parallel Android build'), {
    timeout: 20_000, message: "The window shows the reattached turn's answer under its new page."
  }).toBe(true)
  let pageID = ''
  await expect.poll(() => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== 'Parallel Android build') return false
    pageID = status.activePage.id
    return JSON.stringify(pageTexts(playhouse, pageID)) === JSON.stringify([question, ...answer])
  }, { timeout: 20_000, message: 'The daemon that followed the Codex turn files it once on the page its close-turn opened.' }).toBe(true)
  expect(pageTexts(playhouse, earlierID), 'The earlier page keeps only its own turn.').toEqual(earlierTexts)
  const filed = chatEvents(playhouse, chat, 'chat.page.reattached_turn.filed')
  expect(filed.map(event => [event.pageID ?? '', event.signal ?? '']), 'The reattached filing is recorded in diagnostics.').toEqual([[pageID, 'close-turn']])
  const recoveredReplies = page.getByTestId('chat-sidebar').locator('[data-testid^="assistant-message-"]')
  await expect.poll(async () => (await recoveredReplies.allTextContents()).slice(-2).map(text => text.trim())).toEqual(['Before restart.', 'After restart.'])
  await attachScreenshot(page, CASE, 'standalone-chat-codex-restart-2-turn-filed-on-new-page')

  // A turn opens a new page with close-turn; then the window closes, its daemon dies, and
  // its app-server too.
  const lostQuestion = 'Could the iOS build run its tests in parallel?'
  await startRestartChatTurn(page, executable, lostQuestion)
  await closeHeldChatTurn(executable, 'Parallel iOS tests')
  const server = agentManifest(playhouse, 'codex')?.manifest.process
  expect(server, "The chat's turns run on a shared Codex app-server.").toBeTruthy()
  await killDaemon(playhouse)
  writeFileSync(executable + '.reattach-die', '')
  await expect.poll(() => agentIsAlive(server), { timeout: 15_000, message: 'The Codex app-server exits with the turn unfinished.' }).toBe(false)
  app = await playhouse.launch()
  page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  const lostPage = pageTitled(playhouse, 'Parallel iOS tests')
  expect(lostPage).toBeTruthy()
  const lostPageID: string = lostPage!.id

  // The next daemon files the lost turn from its stored transcript as it starts, before the
  // next send seeds its page's session.
  const seeded = await sendFiledRestartChatTurn(page, playhouse, executable, 'Which suite is slowest?')
  expect(pageTexts(playhouse, lostPageID).slice(0, 2), 'The lost Codex turn is filed on the page its close-turn opened.').toEqual([lostQuestion, 'Before restart.'])
  expect(seeded.includes(lostQuestion) && seeded.includes('Before restart.'), "The recovered turn seeds its page's first session.").toBe(true)
  expect(seeded, "Another page's turn never reaches this page's session.").not.toContain(question)
  await expect.poll(() => separatorShows(page, 'Parallel iOS tests'), {
    timeout: 20_000, message: 'The recovered turn shows under the page its close-turn opened.'
  }).toBe(true)
  await expect.poll(() => showsBelowPage(page, lostQuestion, 'Parallel iOS tests'), { timeout: 20_000 }).toBe(true)
  const recovered = chatEvents(playhouse, chat, 'chat.page.turn_recovered')
  expect(recovered.map(event => [event.pageID ?? '', event.source ?? '', event.reason ?? '']), "The daemon's startup recovery is recorded once.")
    .toEqual([[lostPageID, 'close-turn', 'startup']])
  await attachScreenshot(page, CASE, 'standalone-chat-codex-restart-3-lost-turn-recovered')
})

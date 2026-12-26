import { writeFileSync } from 'node:fs'
import type { ElectronApplication, Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import {
  activePage, chatEvents, closeHeldChatTurn, launchRestartFixtureChat, openChatSidebar, pageTexts, pageTitled, sendFiledRestartChatTurn,
  separatorShows, startRestartChatTurn, unfileChatPageForLegacyState
} from './support/chatTurns'
import { agentIsAlive, agentManifest, killDaemon } from './support/transcript-resume'

const CASE = 'test_standalone_chat_orphaned_turn_recovered_on_startup'

/**
 * The native case sends from the chat's composer (Electron 09); here the CLI sends the same
 * messages. The window closes before its daemon is killed, so the next daemon is the one the
 * relaunched window starts, as the native case's relaunched app does.
 */
// case-contract: test_standalone_chat_orphaned_turn_recovered_on_startup | A standalone chat turn that ran close-turn --continues false and then lost both its daemon and its agent before it was filed is filed, question included, by the next daemon on the page that close-turn opened, found from Playhouse's durable close-turn record. An answered turn that an earlier build left unfiled after its close-turn opened a new page, with no close-turn record, is filed by the next daemon as it starts onto the page opened while that turn ran. Both recoveries are recorded in diagnostics, a further daemon restart files nothing again, and the next question's fresh page session is seeded with the recovered turn. Recovery reads only Playhouse's own transcript, close-turn record and page store, so provider selection cannot change it; one representative provider (Claude) covers this case.
test('test_standalone_chat_orphaned_turn_recovered_on_startup', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const launched = await launchRestartFixtureChat(playhouse)
  const { executable, chat } = launched
  let app: ElectronApplication = launched.app
  let page: Page = launched.page
  await sendFiledRestartChatTurn(playhouse, executable, chat, 'Name a moon of Mars.')
  const earlierID: string = activePage(playhouse)?.id
  const earlierTexts = ['Name a moon of Mars.', 'Before restart.', 'After restart.']
  const recoveries = (reason: string) => chatEvents(playhouse, chat, 'chat.page.turn_recovered')
    .filter(event => event.reason === reason).map(event => [event.pageID ?? '', event.source ?? ''])
  const pageID = (title: string): string => {
    const found = pageTitled(playhouse, title)
    expect(found, `A page titled ${title} exists.`).toBeTruthy()
    return found!.id
  }
  const openChat = async () => {
    app = await playhouse.launch()
    page = await app.firstWindow()
    page.on('pageerror', error => console.error(error))
    await openChatSidebar(page)
  }

  // The turn opens a new page with close-turn; then the window closes, its daemon dies,
  // and its agent too.
  const question = 'Could the iOS build run its tests in parallel?'
  await startRestartChatTurn(playhouse, executable, chat, question)
  await closeHeldChatTurn(executable, 'Parallel iOS tests')
  const agent = agentManifest(playhouse, 'claude')?.manifest.process
  expect(agent, "The chat turn's agent runs from a recorded run.").toBeTruthy()
  await attachScreenshot(page, CASE, 'standalone-chat-orphan-1-turn-in-flight')
  await app.close()
  await killDaemon(playhouse)
  writeFileSync(executable + '.reattach-exit', '')
  await expect.poll(() => agentIsAlive(agent), { timeout: 15_000, message: "The chat turn's agent exits without a result." }).toBe(false)
  await openChat()
  await expect.poll(() => separatorShows(page, 'Parallel iOS tests'), {
    timeout: 20_000, message: 'The next daemon files the lost turn on the page its close-turn opened.'
  }).toBe(true)
  const lostPageID = pageID('Parallel iOS tests')
  await expect.poll(() => pageTexts(playhouse, lostPageID), { timeout: 10_000 }).toEqual([question])
  await expect.poll(() => recoveries('reattach-lost').length, { timeout: 10_000, message: "The lost turn's filing is recorded." }).toBeGreaterThan(0)
  expect(recoveries('reattach-lost')).toEqual([[lostPageID, 'close-turn']])
  await attachScreenshot(page, CASE, 'standalone-chat-orphan-2-lost-turn-filed')

  // An answered turn an earlier build left unfiled, as in the incident: its close-turn
  // opened a page, but no page holds the turn and no close-turn record names it.
  const legacyQuestion = 'Could the Android build be split into parallel steps?'
  await startRestartChatTurn(playhouse, executable, chat, legacyQuestion)
  await closeHeldChatTurn(executable, 'Parallel Android build')
  writeFileSync(executable + '.reattach-release-quiet', '')
  await expect.poll(() => agentManifest(playhouse, 'claude'), { timeout: 30_000 }).toBeUndefined()
  const legacyPageID = pageID('Parallel Android build')
  const legacyTexts = [legacyQuestion, 'Before restart.', 'After restart.']
  await expect.poll(() => pageTexts(playhouse, legacyPageID), { timeout: 10_000 }).toEqual(legacyTexts)
  await app.close()
  await killDaemon(playhouse)
  unfileChatPageForLegacyState(playhouse, legacyPageID)
  await openChat()
  await expect.poll(() => separatorShows(page, 'Parallel Android build'), {
    timeout: 20_000, message: 'The starting daemon files the unfiled turn on the page opened while it ran.'
  }).toBe(true)
  expect(pageTexts(playhouse, legacyPageID)).toEqual(legacyTexts)
  await expect.poll(() => recoveries('startup').length, { timeout: 10_000, message: 'The startup recovery is recorded.' }).toBeGreaterThan(0)
  expect(recoveries('startup')).toEqual([[legacyPageID, 'page-opened-in-turn']])
  expect(pageTexts(playhouse, earlierID), 'The earlier page keeps only its own turn.').toEqual(earlierTexts)
  expect(pageTexts(playhouse, lostPageID)).toEqual([question])
  await attachScreenshot(page, CASE, 'standalone-chat-orphan-3-recovered-on-startup')

  // Another restart recovers nothing more.
  await app.close()
  await killDaemon(playhouse)
  await openChat()
  expect(pageTexts(playhouse, legacyPageID), 'A later daemon never files the recovered turn twice.').toEqual(legacyTexts)
  await page.waitForTimeout(1_000)
  expect(recoveries('startup').length + recoveries('reattach-lost').length, 'Recovery is idempotent across restarts.').toBe(2)

  const seeded = await sendFiledRestartChatTurn(playhouse, executable, chat, 'Which step would be slowest?')
  expect(seeded.includes(legacyQuestion) && seeded.includes('After restart.'), "The recovered turn seeds its page's first session.").toBe(true)
  expect(seeded, "Another page's turn never reaches this page's session.").not.toContain(question)
  expect(pageTexts(playhouse, legacyPageID).slice(0, 3)).toEqual(legacyTexts)
  await attachScreenshot(page, CASE, 'standalone-chat-orphan-4-next-turn-seeded')
})

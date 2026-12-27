import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { attachScreenshot } from './support/board'
import {
  bubbleButton, bubbleClose, chatPages, chatPageTexts, chatScroll, chatSidebar, chatStatus, historyTexts, insideChat,
  openReturnedParallelPage, parallelBubbles, placeholder, revealInChat, sendInParallelFromChat, valueOf
} from './support/chat'
import { expect, test, type Playhouse } from './support/playhouse'
import { agentManifest, jsonLines, killDaemon, touch } from './support/transcript-resume'

/**
 * Open parallel bubbles survive a relaunch and a killed daemon (ParallelChatBubbles' stored
 * bubbles and the chat's reattached restart path).
 *
 * The native case runs the chat on a private bridge service so its daemon can be killed; each
 * Electron profile already has a daemon of its own, which `killDaemon` kills. Its first chat
 * turn is sent from the composer's Send, which Electron 09 ports: here `conversation send`
 * sends it and the restart fixture holds it as natively. Send in parallel is the chat
 * composer's, as natively.
 */

const CASE = 'test_parallel_chat_bubbles_persist_across_restart'

/** closeHeldChatTurn: has the restart fixture's held turn run its real close-turn, and waits for it. */
async function closeHeldChatTurn(executable: string, newTitle?: string) {
  const output = executable + '.reattach-close-turn-output'
  const before = jsonLines(output).length
  writeFileSync(executable + '.reattach-close-turn', newTitle ?? '')
  await expect.poll(() => jsonLines(output).length, { timeout: 20_000, message: 'The held chat turn runs close-turn.' }).toBeGreaterThan(before)
  const result = jsonLines(output).at(-1)
  expect(result?.returncode, `close-turn succeeds: ${JSON.stringify(result)}`).toBe(0)
}

/** sendFiledRestartChatTurn: one ordinary chat turn that runs close-turn and is filed by the daemon that sent it. */
async function sendFiledRestartChatTurn(playhouse: Playhouse, executable: string, chatID: string, text: string) {
  rmSync(executable + '.reattach-ready', { force: true })
  // Electron 09 composer: sent through the CLI.
  const send = playhouse.startCLI({}, 'conversation', 'send', chatID, '--message', text)
  await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: `The chat turn ${text} runs.` }).toBe(true)
  await closeHeldChatTurn(executable)
  touch(executable + '.reattach-release-quiet')
  await expect.poll(() => {
    const runtime = playhouse.cli('conversation', 'runtime')
    return (runtime?.activeThreadIDs ?? []).length === 0 && agentManifest(playhouse, 'claude') === undefined
  }, { timeout: 30_000, message: 'The chat turn finishes.' }).toBe(true)
  await send.finish(30_000)
}

// case-contract: test_parallel_chat_bubbles_persist_across_restart | Open parallel bubbles survive a restart: after the bridge daemon is killed while one bubble is still answering and another has answered (in the app, after a relaunch), chat bubble list still reports both with their questions and the chat turn each returns after, and the app shows both bubbles again with their placeholders. The new daemon follows the bubble turn that was running and files it on the bubble's own page, named by its close-turn, never on a page of the chat, which keeps its own messages. Both bubbles then close into place above the chat's current page, oldest first, with all their messages. The bubble is a standalone chat conversation of its own, so it recovers through the chat's provider-neutral restart path; one representative provider (Claude) covers the case.
test('test_parallel_chat_bubbles_persist_across_restart', async ({ playhouse }) => {
  test.setTimeout(300_000)
  // launchRestartFixtureChat
  const executable = playhouse.claudeFixture('claude-fixture-reattach')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  const chatID: string = playhouse.cli('chat', 'open').id
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  await page.getByTestId('chat-sidebar-button').click()
  await expect(chatSidebar(page)).toBeVisible({ timeout: 10_000 })

  const mainQuestion = 'Name a moon of Mars.'
  await sendFiledRestartChatTurn(playhouse, executable, chatID, mainQuestion)
  const mainPageID: string = chatStatus(playhouse).activePage?.id
  expect(mainPageID).toBeTruthy()
  const mainTexts = [mainQuestion, 'Before restart.', 'After restart.']

  // One bubble answers before the restart.
  const hikeQuestion = 'Plan a weekend hike.'
  rmSync(executable + '.reattach-ready', { force: true })
  await sendInParallelFromChat(page, hikeQuestion)
  await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: "The first bubble's turn runs." }).toBe(true)
  await closeHeldChatTurn(executable, 'Weekend hike')
  touch(executable + '.reattach-release-quiet')
  await expect.poll(() => {
    const bubbles = parallelBubbles(playhouse)
    return bubbles.length === 1 && bubbles[0].isRunning === false && agentManifest(playhouse, 'claude') === undefined
  }, { timeout: 30_000, message: 'The first bubble answers.' }).toBe(true)

  // The other is still answering when the app closes and its daemon dies.
  const packingQuestion = 'Write a packing list for the hike.'
  rmSync(executable + '.reattach-ready', { force: true })
  await sendInParallelFromChat(page, packingQuestion)
  await expect.poll(() => existsSync(executable + '.reattach-ready'), {
    timeout: 20_000, message: "The second bubble's turn runs before the daemon dies."
  }).toBe(true)
  await expect(bubbleButton(page, packingQuestion)).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, CASE, 'parallel-bubbles-restart-1-before')
  await app.close()
  await killDaemon(playhouse)

  app = await playhouse.launch()
  page = await app.firstWindow()
  await page.getByTestId('chat-sidebar-button').click()
  await expect(chatSidebar(page)).toBeVisible({ timeout: 10_000 })
  const bubbles = parallelBubbles(playhouse)
  expect(bubbles.map(bubble => bubble.prompt)).toEqual([hikeQuestion, packingQuestion])
  expect(bubbles.every(bubble => typeof bubble.anchorTurnID === 'string')).toBe(true)
  await expect(bubbleButton(page, hikeQuestion), 'The answered bubble is back after the relaunch.').toBeVisible({ timeout: 15_000 })
  await expect(bubbleButton(page, packingQuestion), 'The running bubble is back after the relaunch.').toBeVisible({ timeout: 15_000 })
  await expect(bubbleButton(page, hikeQuestion), 'The answered bubble shows it is done.')
    .toHaveAttribute('data-accessibility-value', 'Answered', { timeout: 10_000 })
  expect(await valueOf(bubbleButton(page, packingQuestion)), 'The followed bubble still shows its spinner.').toBe('Answering')
  const restoredPlaceholder = placeholder(page, hikeQuestion)
  await expect(restoredPlaceholder).toBeAttached({ timeout: 10_000 })
  await expect(placeholder(page, packingQuestion)).toBeAttached()
  await revealInChat(page, restoredPlaceholder)
  expect(await insideChat(page, restoredPlaceholder)).toBe(true)
  expect(await insideChat(page, placeholder(page, packingQuestion))).toBe(true)
  expect(await chatScroll(page).count()).toBe(1)
  await attachScreenshot(page, CASE, 'parallel-bubbles-restart-2-restored')

  const packingID = bubbles[1].id
  await closeHeldChatTurn(executable, 'Packing list')
  touch(executable + '.reattach-release-quiet')
  await expect.poll(() => historyTexts(playhouse, packingID).includes('After restart.'), {
    timeout: 40_000, message: 'The followed bubble turn finishes.'
  }).toBe(true)
  await expect.poll(() => parallelBubbles(playhouse).at(-1)?.isRunning, { timeout: 40_000 }).toBe(false)
  expect(chatPages(playhouse).map(item => item.id), 'The followed bubble turn is never filed on a page of the chat.').toEqual([mainPageID])
  expect(chatPageTexts(playhouse, mainPageID)).toEqual(mainTexts)

  for (const question of [hikeQuestion, packingQuestion]) {
    const close = bubbleClose(page, question)
    await expect(close).toBeEnabled({ timeout: 15_000 })
    await close.click()
    await expect(bubbleButton(page, question)).toHaveCount(0, { timeout: 20_000 })
  }
  await expect.poll(() => historyTexts(playhouse, chatID), { timeout: 20_000, message: "Both bubbles return above the chat's page, oldest first." })
    .toEqual([hikeQuestion, 'Before restart.', 'After restart.', packingQuestion, 'Before restart.', 'After restart.', ...mainTexts])
  const pages = chatPages(playhouse)
  expect(pages.map(item => item.title).slice(1)).toEqual(['Packing list', 'Weekend hike'])
  const packingPageID: string = pages.find(item => item.title === 'Packing list')?.id
  expect(packingPageID).toBeTruthy()
  expect(chatPageTexts(playhouse, packingPageID)).toEqual([packingQuestion, 'Before restart.', 'After restart.'])
  expect(parallelBubbles(playhouse)).toEqual([])
  await openReturnedParallelPage(page, packingPageID, 'Packing list')
  await attachScreenshot(page, CASE, 'parallel-bubbles-restart-3-returned')
})

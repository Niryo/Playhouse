import { existsSync, writeFileSync } from 'node:fs'
import type { Page } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { box, exists, labelOf, newestTurnAtEnd, openChat, refreshStandaloneChatSidebar, revealWholeChat, until } from './support/chatPages'
import { fixtureTurnCount, noTurnIsRunning } from './support/transcript-live'

/**
 * The "Recalling <page title>" line a standalone chat's turn shows for each earlier page its agent
 * loads with `chat page read` (ChatPageRecallRow). Both messages are typed into the chat's
 * composer and sent with its Send button, as the native case does, and every line is checked in
 * the window as the native case checks it: live while the turn is held, after it settles, after a
 * later turn and after a relaunch.
 */

const CASE = 'test_standalone_chat_recalls_loaded_pages'

// case-contract: test_standalone_chat_recalls_loaded_pages | When a standalone chat's agent loads an earlier page into its context with `chat page read`, the conversation renders one deterministic "Recalling <page title>" line per loaded page, titled from the page archive rather than from anything the agent wrote, in the order the pages were read. The lines are visible in the turn that read them without opening the Worked for disclosure, stay once the turn settles and after a later turn and a reopen, and the read commands really run and succeed so the history carries each call and the page's own title. The line is derived from Playhouse's own provider-neutral command activity (a shell call titled "Running <command>" for both Claude and Codex) and the page store, so provider selection cannot change it; one representative provider (Claude) covers the shared path.
test('test_standalone_chat_recalls_loaded_pages', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-chat-recall')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  let app = await playhouse.launch()
  let page: Page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChat(page)
  playhouse.cli('chat', 'open')
  const titles = ['Volcano research', 'Saturn notes']
  const pageIDs = titles.map(title => String(playhouse.cli('chat', 'page', 'new', '--title', title).page.id))
  playhouse.cli('chat', 'page', 'new', '--title', 'Current topic')

  const recallRow = (index: number) => page.getByTestId(`conversation-chat-page-recall-toolu_recall_${index}`)
  const waitForRecallLabel = (index: number, title: string) =>
    until(async () => await exists(recallRow(index)) && await labelOf(recallRow(index)) === `Recalling ${title}`, 10_000)
  const send = async (prompt: string) => {
    const composer = page.getByTestId('chat-sidebar').getByTestId('message-composer')
    await expect(composer, 'The chat shows its composer.').toBeVisible({ timeout: 10_000 })
    await composer.click()
    await page.keyboard.type(prompt)
    await expect(composer, 'The composer holds the typed message.').toHaveValue(prompt)
    const button = page.getByTestId('chat-sidebar').getByTestId('send-message-button')
    await expect(button, 'Send is enabled for the typed message.').toBeEnabled({ timeout: 10_000 })
    await button.click()
  }

  const hold = executable + '.recall-hold', ready = executable + '.recall-ready', release = executable + '.recall-release'
  writeFileSync(hold, '')
  const prompt = 'recall-earlier-pages ' + pageIDs.map(id => `page-id:${id}`).join(' ')
  await send(prompt)
  expect(await until(() => existsSync(ready), 30_000), 'The recalling turn should be held open after its reads.').toBe(true)
  expect(await noTurnIsRunning(playhouse, page), 'The turn is still running while the lines are checked.').toBe(false)
  for (const [index, title] of titles.entries()) {
    expect(await waitForRecallLabel(index, title), `A Recalling line for ${title} should render the moment its read is seen, while the turn runs.`).toBe(true)
  }
  expect((await box(recallRow(0)))!.y, 'Lines render in the order the pages were read.').toBeLessThan((await box(recallRow(1)))!.y)
  expect(await recallRow(0).count(), 'A live page read renders as one Recalling line, not again as a command row in the work list.').toBe(1)
  expect(await page.getByTestId('codex-activity-details').getByTestId('conversation-chat-page-recall-toolu_recall_0').count(),
    'The line stands on its own rather than inside the work disclosure.').toBe(0)
  await attachScreenshot(page, CASE, 'standalone-chat-recalling-lines-live')
  writeFileSync(release, '')
  expect(await until(async () => fixtureTurnCount(executable, 'recall-earlier-pages') > 0 && await noTurnIsRunning(playhouse, page), 30_000),
    'The recalling turn should finish.').toBe(true)
  for (const [index, title] of titles.entries()) {
    expect(await waitForRecallLabel(index, title), `The line for ${title} stays once the turn settles.`).toBe(true)
  }
  const disclosure = page.getByTestId('codex-activity-disclosure')
  await expect(disclosure, 'The settled turn shows its Worked for summary.').toBeVisible({ timeout: 20_000 })
  // The window learns the turn ended from the runtime state, a moment after the daemon settles it.
  await expect(disclosure.first(), 'Worked for stays collapsed while the lines are visible.')
    .toHaveAttribute('data-accessibility-value', /^Collapsed/, { timeout: 10_000 })
  await attachScreenshot(page, CASE, 'standalone-chat-recalling-lines')

  await send('recall-earlier-pages')
  expect(await until(async () => fixtureTurnCount(executable, 'recall-earlier-pages') > 1 && await noTurnIsRunning(playhouse, page), 30_000),
    'A later turn should finish.').toBe(true)
  // The later turn is short: at the chat's end its question stays at the top of the transcript with
  // room held under it (TranscriptLayout's latest-turn filler), as in a task's conversation.
  let newest: Awaited<ReturnType<typeof newestTurnAtEnd>>
  expect(await until(async () => {
    newest = await newestTurnAtEnd(page)
    return !!newest && newest.text.startsWith('recall-earlier-pages') && newest.fits && newest.holds
  }, 10_000), `The short newest turn keeps its question at the top of the chat with room under it; ${JSON.stringify(newest)}.`).toBe(true)
  await attachScreenshot(page, CASE, 'standalone-chat-short-newest-turn-at-top')
  expect(await revealWholeChat(page, 20_000), 'The earlier turn should load as the reader scrolls up.').toBe(true)
  for (const [index, title] of titles.entries()) {
    expect(await waitForRecallLabel(index, title), `The Recalling line for ${title} should stay after a later turn.`).toBe(true)
  }
  await attachScreenshot(page, CASE, 'standalone-chat-recalling-lines-after-later-turn')

  ;({ app, page } = await refreshStandaloneChatSidebar(playhouse, app))
  expect(await revealWholeChat(page, 20_000), 'The reopened chat should load its earlier turn as the reader scrolls up.').toBe(true)
  for (const [index, title] of titles.entries()) {
    expect(await waitForRecallLabel(index, title), `The Recalling line for ${title} should survive reopening the chat.`).toBe(true)
  }
})

import { spawnSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'
import { noTurnIsRunning } from './transcript-live'
import { agentManifest, jsonLines, relaunch } from './transcript-resume'

/**
 * The native standalone chat turn helpers (PlayhouseUITestSupport02/03): the chat's status and
 * pages through the CLI, the provider fixtures' recorded turns, the transcript's page separators
 * and where a message shows relative to them, the automatic message bubble, and the restart
 * fixture's chat turns (launchRestartFixtureChat, startRestartChatTurn, closeHeldChatTurn,
 * sendFiledRestartChatTurn, unfileChatPageForLegacyState).
 *
 * As natively, chat messages are typed into the chat's composer and sent with its Send button.
 */

export const chatSidebar = (page: Page) => page.getByTestId('chat-sidebar')
export const chatScroll = (page: Page) => chatSidebar(page).getByTestId('conversation-scroll-view')

/** Opens the standalone chat from the board sidebar's Chat entry and waits for its transcript. */
export async function openChatSidebar(page: Page) {
  const entry = page.getByTestId('chat-sidebar-button')
  await expect(entry, 'The board sidebar offers a Chat entry.').toBeVisible({ timeout: 20_000 })
  await entry.click()
  await expect(chatSidebar(page), 'Clicking Chat opens the standalone chat.').toBeVisible({ timeout: 10_000 })
  await expect(chatScroll(page), 'The chat shows its transcript.').toBeAttached({ timeout: 15_000 })
}

/**
 * refreshStandaloneChatSidebar: the Chat entry hides the chat, the app relaunches on the same
 * profile and daemon, and the entry shows the chat again.
 */
export async function refreshChatSidebar(playhouse: Playhouse, app: ElectronApplication): Promise<{ app: ElectronApplication; page: Page }> {
  const current = app.windows()[0]
  await current.getByTestId('chat-sidebar-button').click()
  await expect(chatSidebar(current), 'Pressing the Chat entry hides the chat.').toHaveCount(0, { timeout: 5_000 })
  const next = await relaunch(playhouse, app)
  await openChatSidebar(next.page)
  return next
}

/** chat status from a fresh read, or undefined while the daemon doesn't answer. */
export function chatStatus(playhouse: Playhouse): Record<string, any> | undefined {
  try { return playhouse.cli('chat', 'status') } catch { return undefined }
}

/** The active page from a fresh read. */
export function activePage(playhouse: Playhouse): Record<string, any> | undefined {
  return chatStatus(playhouse)?.activePage ?? undefined
}

/** The chat's ID (`chat open`, which returns the existing chat). */
export const chatID = (playhouse: Playhouse): string => playhouse.cli('chat', 'open').id

/** The messages `chat page read` returns for a page. */
export function pageMessages(playhouse: Playhouse, pageID: string): Record<string, any>[] {
  try { return playhouse.cli('chat', 'page', 'read', pageID).messages ?? [] } catch { return [] }
}

/** restartChatPageTexts: the text of every message on a page. */
export const pageTexts = (playhouse: Playhouse, pageID: string): string[] =>
  pageMessages(playhouse, pageID).map(message => message.text).filter((text): text is string => typeof text === 'string')

/** The page titled `title` from `chat page list`. */
export function pageTitled(playhouse: Playhouse, title: string): Record<string, any> | undefined {
  return (playhouse.cli('chat', 'page', 'list').pages ?? []).find((page: any) => page.title === title)
}

/** Polls until the chat settles, with no missed signal, on a page titled `title`; returns it. */
export async function waitForActivePage(playhouse: Playhouse, title: string, timeout = 30_000, message?: string): Promise<Record<string, any>> {
  let settled: Record<string, any> | undefined
  await expect.poll(() => {
    const status = chatStatus(playhouse)
    if (status?.missedPreviousPageSignal !== false || status.activePage?.title !== title) return false
    settled = status.activePage
    return true
  }, { timeout, message: message ?? `The chat never settled on page ${title}.` }).toBe(true)
  return settled!
}

/** A provider fixture's recorded turns (`<executable>.history`), oldest first. */
export function fixtureTurns(executable: string): Record<string, any>[] {
  const path = executable + '.history'
  if (!existsSync(path)) return []
  try { return JSON.parse(readFileSync(path, 'utf8')).turns ?? [] } catch { return [] }
}

const promptOf = (turn: Record<string, any>) => String(turn.userText ?? turn.userMessage ?? '')

/** The fixture's turns without the page classifier's prompts. */
export const answerTurns = (executable: string) =>
  fixtureTurns(executable).filter(turn => !promptOf(turn).startsWith('Classify the latest user message'))

/** The page classifier's prompts the fixture received. */
export const classifierTurns = (executable: string) =>
  fixtureTurns(executable).filter(turn => promptOf(turn).startsWith("Classify the latest user message for Playhouse's continuous chat page index."))

/** The Playhouse nudges the fixture received. */
export const nudgeTurns = (executable: string) =>
  answerTurns(executable).filter(turn => promptOf(turn).toLowerCase().includes('playhouse internal outcome nudge:'))

/** The newest answer turn whose prompt ends with `text`. */
export function turnEndingWith(executable: string, text: string): Record<string, any> {
  const turn = answerTurns(executable).filter(candidate => promptOf(candidate).endsWith(text)).at(-1)
  expect(turn, `The fixture never received a turn ending with ${text}.`).toBeTruthy()
  return turn!
}

/** The `--append-system-prompt` value a Claude turn was started with. */
export function appendedSystemPrompt(turn: Record<string, any>): string {
  const args: string[] = turn.arguments ?? []
  const index = args.indexOf('--append-system-prompt')
  expect(index, 'The turn carries the chat system prompt.').toBeGreaterThanOrEqual(0)
  return args[index + 1] ?? ''
}

/** The chat composer's Stop button, which shows while the window has a turn running. */
const chatStop = (page: Page) => chatSidebar(page).getByTestId('pause-response-button')

/** noTurnIsRunning: the daemon runs no turn and the chat's composer shows no Stop button. */
export const chatIsIdle = async (page: Page, playhouse: Playhouse) => await noTurnIsRunning(playhouse, page) && await chatStop(page).count() === 0

/**
 * sendFromComposer for the chat: once its history has loaded and no turn runs in the window (typed
 * text would steer that turn), types `text` into the chat's composer and presses Send. It doesn't
 * wait for the turn.
 */
export async function typeAndSendInChat(page: Page, text: string) {
  const composer = chatSidebar(page).getByTestId('message-composer')
  await expect(composer, 'The chat shows its composer.').toBeVisible({ timeout: 15_000 })
  await expect(chatScroll(page), 'The chat has loaded its history.')
    .not.toHaveAttribute('data-accessibility-value', 'Loading conversation history', { timeout: 15_000 })
  await expect(chatStop(page), `The chat is ready for ${text}: its last turn has ended in the window.`).toHaveCount(0, { timeout: 10_000 })
  await expect(composer, 'No earlier message came back to the composer.').toHaveValue('')
  await composer.click()
  await composer.pressSequentially(text)
  await expect(composer, 'The composer holds the typed message.').toHaveValue(text)
  const send = chatSidebar(page).getByTestId('send-message-button')
  await expect(send, 'Send is enabled for the typed message.').toBeEnabled({ timeout: 5_000 })
  await send.click()
}

/**
 * sendFromSidebar: sends `text` from the chat's composer and waits until the provider fixture
 * received the turn (`received` counts the fixture's turns holding it; without it, the chat's
 * history holding it) and no turn runs.
 */
export async function sendChatFromComposer(page: Page, playhouse: Playhouse, text: string, received?: () => number) {
  const before = received?.() ?? 0
  await typeAndSendInChat(page, text)
  const id = chatID(playhouse)
  const arrived = () => received ? received() > before
    : (playhouse.cli('conversation', 'history', id).messages ?? []).some((message: any) => message.role === 'user' && String(message.text ?? '').includes(text))
  await expect.poll(async () => arrived() && await chatIsIdle(page, playhouse), { timeout: 45_000, message: `The chat turn ${text} should finish.` }).toBe(true)
}

/** The turns the fixture received whose prompt holds `text`. */
export const turnsHolding = (executable: string, text: string) => answerTurns(executable).filter(turn => promptOf(turn).includes(text)).length

/** The separators titling a page in the chat's transcript. */
export const separators = (page: Page, title: string) =>
  chatScroll(page).locator(`[data-testid="chat-page-separator"][aria-label=${JSON.stringify(title)}]`)

/** chatPageSeparatorIsVisible: the transcript renders a separator titled `title`. */
export const separatorShows = async (page: Page, title: string) => (await separators(page, title).count()) > 0

/** The text of every rendered message group and separator in the chat, top to bottom. */
async function chatRows(page: Page): Promise<{ kind: 'separator' | 'message'; text: string; top: number }[]> {
  if (!(await chatScroll(page).count())) return []
  return chatScroll(page).evaluate(pane => {
    const rows: { kind: 'separator' | 'message'; text: string; top: number }[] = []
    for (const element of pane.querySelectorAll<HTMLElement>('[data-testid="chat-page-separator"], [role="group"][aria-label]')) {
      const box = element.getBoundingClientRect()
      if (box.height === 0) continue
      const separator = element.dataset.testid === 'chat-page-separator'
      rows.push({ kind: separator ? 'separator' : 'message', text: element.getAttribute('aria-label') ?? '', top: box.top })
    }
    return rows.sort((a, b) => a.top - b.top)
  })
}

/**
 * chatTranscriptShows(_:belowPage:): a message containing `text` shows below the newest separator
 * titled `title`, so an identical message of an earlier page can't stand in for it.
 */
export async function showsBelowPage(page: Page, text: string, title: string): Promise<boolean> {
  const rows = await chatRows(page)
  const separator = rows.filter(row => row.kind === 'separator' && row.text === title).at(-1)
  return !!separator && rows.some(row => row.kind === 'message' && row.text.includes(text) && row.top > separator.top)
}

/** chatTranscriptShows(_:after:): `text` shows below `earlier` with no page separator between them. */
export async function showsAfter(page: Page, text: string, earlier: string): Promise<boolean> {
  const rows = await chatRows(page)
  const first = rows.find(row => row.kind === 'message' && row.text.includes(earlier))
  if (!first) return false
  const later = rows.find(row => row.kind === 'message' && row.text.includes(text) && row.top > first.top)
  return !!later && !rows.some(row => row.kind === 'separator' && row.top > first.top && row.top < later.top)
}

/**
 * Scrolls the chat transcript up a step at a time until `condition` holds (transcriptScan), from
 * the bottom; earlier pages render only near the viewport.
 */
export async function scanChat(page: Page, condition: () => Promise<boolean>, attempts = 60): Promise<boolean> {
  await chatScroll(page).evaluate(pane => { pane.scrollTop = pane.scrollHeight })
  for (let attempt = 0; attempt < attempts; attempt++) {
    if (await condition()) return true
    const atTop = await chatScroll(page).evaluate(pane => {
      pane.scrollTop = Math.max(0, pane.scrollTop - 300)
      return pane.scrollTop === 0
    })
    await page.waitForTimeout(120)
    if (atTop && attempt > 2 && await condition()) return true
  }
  return condition()
}

/**
 * assertAutomaticMessageBubble: the newest history message containing `text` renders as an
 * automatic message from `sender`, with its label, and not as the user's own bubble.
 */
export async function expectAutomaticMessageBubble(page: Page, playhouse: Playhouse, chat: string, text: string, sender = 'Playhouse'): Promise<Locator> {
  const messages: any[] = playhouse.cli('conversation', 'history', chat).messages ?? []
  const sent = messages.filter(message => message.role === 'user' && String(message.text ?? '').includes(text)).at(-1)
  expect(sent, `History should hold the automatic message containing: ${text}`).toBeTruthy()
  const bubble = page.getByTestId(`playhouse-message-${sent.id}`)
  await expect(bubble, 'The message renders as an automatic message.').toBeAttached({ timeout: 10_000 })
  const label = page.getByTestId(`playhouse-message-label-${sent.id}`)
  await expect(label, 'The automatic message carries its label.').toBeAttached({ timeout: 5_000 })
  await expect(label, `The label says the message is automatic from ${sender}.`).toContainText(`Automatic message from ${sender}`)
  await expect(page.getByTestId(`user-message-${sent.id}`), "An automatic message is not rendered as the user's own bubble.").toHaveCount(0)
  return bubble
}

/** The rendered top of the first element matching `locator`. */
export async function topOf(locator: Locator): Promise<number> {
  const box = await locator.first().boundingBox()
  expect(box, 'The element is rendered.').toBeTruthy()
  return box!.y
}

/** Diagnostics events of a kind for the chat (its ID compared without case). */
export function chatEvents(playhouse: Playhouse, chat: string, event: string): Record<string, any>[] {
  return playhouse.diagnostics().filter(entry => entry.event === event && String(entry.taskID ?? '').toUpperCase() === chat.toUpperCase())
}

// The restart fixture's chat turns.

export type RestartChat = { executable: string; chat: string; app: ElectronApplication; page: Page }

/** clearReattachMarkers: removes every marker and log beside the fixture. */
export function clearReattachMarkers(executable: string) {
  const folder = dirname(executable), name = basename(executable)
  for (const file of readdirSync(folder)) if (file.startsWith(name + '.')) rmSync(join(folder, file), { force: true })
}

/**
 * launchRestartFixtureChat: the chat's turns run in the restart fixture (`<provider>-fixture-reattach`)
 * with the chat open in the sidebar. The profile's bridge service is already private to the test.
 */
export async function launchRestartFixtureChat(playhouse: Playhouse, provider: 'claude' | 'codex' = 'claude'): Promise<RestartChat> {
  const executable = provider === 'codex' ? playhouse.codexFixture('reattach') : playhouse.claudeFixture('claude-fixture-reattach')
  if (provider === 'codex') playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  else playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  clearReattachMarkers(executable)
  playhouse.cli('settings', 'set-default-provider', provider)
  playhouse.cli('settings', 'clear-parent')
  const chat = chatID(playhouse)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await openChatSidebar(page)
  return { executable, chat, app, page }
}

/**
 * startRestartChatTurn: sends a chat message from the composer and waits for the restart fixture
 * to hold its turn. The window's send stays in flight.
 */
export async function startRestartChatTurn(page: Page, executable: string, text: string) {
  rmSync(executable + '.reattach-ready', { force: true })
  await typeAndSendInChat(page, text)
  await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: `The chat turn ${text} runs.` }).toBe(true)
}

/**
 * closeHeldChatTurn: the held turn runs its real close-turn (a new titled page when `newTitle` is
 * set) and the test waits for it; the turn itself keeps running.
 */
export async function closeHeldChatTurn(executable: string, newTitle?: string) {
  const output = executable + '.reattach-close-turn-output'
  const before = jsonLines(output).length
  writeFileSync(executable + '.reattach-close-turn', newTitle ?? '')
  await expect.poll(() => jsonLines(output).length > before, { timeout: 20_000, message: 'The held chat turn runs close-turn.' }).toBe(true)
  const result = jsonLines(output).at(-1)
  expect(result?.returncode, `close-turn succeeds: ${JSON.stringify(result)}`).toBe(0)
}

/**
 * sendFiledRestartChatTurn: one ordinary chat turn that runs close-turn (opening a new page titled
 * `newTitle` when set) and is filed by the daemon that sent it. Returns the text the provider received.
 */
export async function sendFiledRestartChatTurn(page: Page, playhouse: Playhouse, executable: string, text: string, newTitle?: string): Promise<string> {
  await startRestartChatTurn(page, executable, text)
  const ready = readFileSync(executable + '.reattach-ready', 'utf8')
  // Claude's ready file holds the prompt itself, Codex's a JSON record with it.
  let received = ready
  try { received = JSON.parse(ready).text ?? ready } catch {}
  await closeHeldChatTurn(executable, newTitle)
  writeFileSync(executable + '.reattach-release-quiet', '')
  await expect.poll(() => {
    try {
      return (playhouse.cli('conversation', 'runtime').activeThreadIDs ?? []).length === 0 && agentManifest(playhouse, 'claude') === undefined
    } catch { return false }
  }, { timeout: 30_000, message: 'The chat turn finishes.' }).toBe(true)
  await expect(chatStop(page), "The window's send ends with its turn.").toHaveCount(0, { timeout: 10_000 })
  return received
}

/** The Codex restart fixture's ready record (`.reattach-ready`): the thread and text of the held turn. */
export function codexReadyRecord(executable: string): Record<string, any> {
  return JSON.parse(readFileSync(executable + '.reattach-ready', 'utf8'))
}

/**
 * unfileChatPageForLegacyState: puts a filed chat page back in the state an earlier build left
 * after losing its turn: no message on the page and no close-turn record naming it.
 */
export function unfileChatPageForLegacyState(playhouse: Playhouse, pageID: string) {
  const result = spawnSync('python3', ['-I', '-c', `
import sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
page = sys.argv[2]
db.execute("DELETE FROM chat_messages WHERE page_id = ?", (page,))
db.execute("UPDATE chat_pages SET message_count = 0 WHERE id = ?", (page,))
db.execute("DELETE FROM chat_turn_signals WHERE page_id = ?", (page,))
db.commit()
`, join(playhouse.dataDirectory, 'StandaloneChat-v1.sqlite'), pageID], { encoding: 'utf8' })
  expect(result.status, `The legacy page state is seeded: ${result.stderr}`).toBe(0)
}

/** Runs a statement against the standalone chat store (StandaloneChat-v1.sqlite). */
export function chatStoreExecute(playhouse: Playhouse, sql: string) {
  const result = spawnSync('python3', ['-I', '-c', `
import sqlite3, sys
db = sqlite3.connect(sys.argv[1], timeout=30)
db.executescript(sys.argv[2])
db.commit()
`, join(playhouse.dataDirectory, 'StandaloneChat-v1.sqlite'), sql], { encoding: 'utf8' })
  expect(result.status, `The chat store statement runs: ${result.stderr}`).toBe(0)
}

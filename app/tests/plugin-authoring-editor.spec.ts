import { existsSync, rmSync, writeFileSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Page } from '@playwright/test'
import { alertNamed, attachElementScreenshot, attachScreenshot } from './support/board'
import { clearReattachMarkers } from './support/chatTurns'
import { holdLock, taskOperationLock } from './support/locks'
import { expect, test, type Playhouse } from './support/playhouse'
import { pluginContextSource, pluginsFolder, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { clickPluginAction, draftsFolder, expectPluginRow, markMenu, menuRebuilt, pluginSessions } from './support/pluginMenus'
import { scrollValue } from './support/transcript'
import { seedLongHistory } from './support/transcript-history'
import { replyContaining, transcriptMessage } from './support/transcript-live'
import { killDaemon, touch } from './support/transcript-resume'
import { sendFromComposer } from './support/turns'

/**
 * A plugin editor's conversation (PlayhouseUITests+Cases31): following a turn across a daemon
 * restart, Edit… while its turn runs, and a long history read behind its operation lock. The
 * Plugins menu is the app's real menu, clicked through the main process.
 */

/** The plugin editors of `pluginID` in `plugin sessions`. */
const editorIDs = (playhouse: Playhouse, pluginID: string) =>
  pluginSessions(playhouse).filter(session => session.authoredPluginID === pluginID).map(session => session.id)

/** The window's plugin.edit requests (GUI requests carry __guiRuntime). */
const editRequests = (playhouse: Playhouse) => playhouse.diagnostics().filter(event =>
  event.event === 'bridge.request.started' && event.command === 'plugin.edit' && event['argument.__guiRuntime'] === 'true').length

/** Edit… in the plugin's submenu, which reaches the app as its plugin.edit request. */
async function clickEdit(playhouse: Playhouse, app: ElectronApplication, row: string) {
  const before = editRequests(playhouse)
  await clickPluginAction(app, row, 'Edit\u2026')
  await expect.poll(() => editRequests(playhouse), { timeout: 5_000, message: 'Edit\u2026 reaches the app.' }).toBeGreaterThan(before)
}

async function launch(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title'), 'The app opens on the board.').toBeVisible({ timeout: 20_000 })
  return { app, page }
}

const REATTACH = 'test_plugin_editor_reattaches_after_daemon_restart'
// case-contract: test_plugin_editor_reattaches_after_daemon_restart | A plugin editor follows a running Claude turn after a daemon restart, restores its answer once alongside the preview, and settles without a task outcome nudge. Claude represents the shared reattachment settlement used by both providers.
test('test_plugin_editor_reattaches_after_daemon_restart', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.claudeFixture('claude-fixture-reattach-plugin')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  clearReattachMarkers(executable)
  playhouse.cli('settings', 'set-default-provider', 'claude')
  const { app, page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  playhouse.cli('plugin', 'author', '--placement', 'mainSidebar', '--name', 'Restart plugin', '--presentation', 'modal', '--provider', 'claude')
  expect(existsSync(draftsFolder(playhouse)), 'The working folder exists before reopening the editor or sending.').toBe(true)
  await expectPluginRow(app, 'Restart plugin \u2014 Main sidebar (Unsaved)')
  await clickPluginAction(app, 'Restart plugin \u2014 Main sidebar (Unsaved)', 'Edit\u2026')
  const preview = el('plugin-creation-preview')
  await expect(preview).toBeVisible({ timeout: 10_000 })
  const composer = el('message-composer')
  await composer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  touch(executable + '.reattach-hold-nudge')
  // startRestartChatTurn: the turn runs and holds.
  rmSync(executable + '.reattach-ready', { force: true })
  await sendFromComposer(page, 'Continue this plugin after restart.')
  await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: 'The editor turn runs.' }).toBe(true)
  await killDaemon(playhouse)
  touch(executable + '.reattach-release-quiet')
  const reopened = await launch(playhouse)
  await clickPluginAction(reopened.app, 'Restart plugin — Main sidebar (Unsaved)', 'Edit…')
  const next = reopened.page
  const nextComposer = next.getByTestId('message-composer')
  await expect(transcriptMessage(next, 'After restart.')).toBeVisible({ timeout: 30_000 })
  await expect(next.getByTestId('pause-response-button')).toHaveCount(0, { timeout: 30_000 })
  await expect(next.getByRole('group', { name: 'After restart.', exact: true }), 'The recovered answer is shown once.').toHaveCount(1)
  expect(existsSync(executable + '.reattach-hold-nudge'), 'The editor did not request a task outcome.').toBe(true)
  await expect(next.getByTestId('plugin-creation-preview')).toBeVisible()
  await expect(next.getByTestId('codex-chat-error'), 'A successful reconnect clears the transient bridge error.').toHaveCount(0, { timeout: 15_000 })
  await nextComposer.click()
  await next.keyboard.type('Continue working')
  await expect(nextComposer, 'The composer accepts the next request.').toHaveAttribute('data-accessibility-value', /Continue working/, { timeout: 5_000 })
  await attachScreenshot(next, REATTACH, 'Plugin editor after app restart')
})

const MID_TURN = 'test_plugin_edit_opens_editor_mid_turn'
// case-contract: test_plugin_edit_opens_editor_mid_turn | Edit on a plugin whose editor conversation has a turn running opens that conversation at once: while the editor's Claude turn has streamed its first answer and still holds its turn, the editor that sent it shows the turn running, `conversation runtime` lists the editor's task ID in activeTaskIDs (and drops it once the turn ends), and `plugin edit --id` returns within seconds with the same editor ID and the turn keeps running, and in the window the plugin submenu's Edit…, from the board and again with the editor already open, shows the editor with its preview and the running turn's pause button without closing it, the plugin submenu stays open under the pointer while the turn runs, and the output the turn streams next appears live in the reopened editor, as it does for `conversation watch` on the editor. Once the turn finishes its reply follows in the same conversation; `plugin sessions` lists the editor, `plugin discard --id` resets the saved plugin's draft and keeps its editor, and deleting the plugin removes its editor from `plugin sessions`. Opening an editor is Playhouse-owned and provider neutral, so Claude represents both providers.
test('test_plugin_edit_opens_editor_mid_turn', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-plugin-editor-hold')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  for (const marker of ['ready', 'continue', 'release']) rmSync(`${executable}.plugin-editor-turn-${marker}`, { force: true })
  const { app, page } = await launch(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const row = 'Busy editor \u2014 Main sidebar'
  playhouse.cli('settings', 'set-default-provider', 'claude')
  writeInstalledPlugin(playhouse, 'busy-editor', pluginContextSource, { placement: 'mainSidebar', name: 'Busy editor' })
  refreshPlugins(playhouse)
  await expectPluginRow(app, row, 'The Plugins menu lists the installed plugin.')
  await clickEdit(playhouse, app, row)
  const preview = el('plugin-creation-preview')
  await expect(preview).toBeVisible({ timeout: 10_000 })
  const editorID = editorIDs(playhouse, 'busy-editor')[0]
  expect(editorID).toBeTruthy()
  const same = (a: string | undefined, b: string) => a?.toUpperCase() === b.toUpperCase()

  await sendFromComposer(page, 'plugin-editor-hold-fixture')
  await expect.poll(() => existsSync(executable + '.plugin-editor-turn-ready'), { timeout: 20_000, message: 'The editor turn streams and keeps running.' }).toBe(true)
  const streamed = replyContaining(page, 'Working on the busy plugin.')
  await expect(streamed, "The running turn's streamed answer shows in the editor.").toBeVisible({ timeout: 10_000 })
  const runtimeActive = (): string[] => { try { return playhouse.cli('conversation', 'runtime').activeTaskIDs ?? [] } catch { return [] } }
  expect(runtimeActive().some(id => same(id, editorID)), "The runtime reports the editor's turn running by its task ID.").toBe(true)
  await expect(el('pause-response-button'), 'The editor that sent the turn shows it running.').toBeVisible({ timeout: 5_000 })

  // The bridge's edit returns at once with the same editor while the turn holds its reservation.
  const started = Date.now()
  const reopened = playhouse.cli('plugin', 'edit', '--id', 'busy-editor').task
  expect(Date.now() - started, "plugin edit does not wait for the editor's running turn.").toBeLessThan(10_000)
  expect(reopened.id).toBe(editorID)
  expect(reopened.status).toBe('In Progress')

  // From the board, Edit… opens the editor mid-turn instead of waiting for the turn to end.
  await el('back-to-board-button').click()
  await expect(preview, 'Back closes the editor.').toHaveCount(0, { timeout: 5_000 })
  await expect(el('board-title')).toBeVisible({ timeout: 5_000 })
  await expectPluginRow(app, row)
  const subscribed = () => playhouse.diagnostics().filter(event => event.event === 'bridge.request.started'
    && event.command === 'conversation.events.subscribe' && same(event['argument.taskID'], editorID)).length
  // The editor that sent the turn subscribed too.
  const subscriptions = subscribed()
  await clickEdit(playhouse, app, row)
  await expect(preview, 'Edit\u2026 opens the editor while its turn is still running.').toBeVisible({ timeout: 5_000 })
  await expect(el('pause-response-button'), 'The reopened editor shows its turn still running.').toBeVisible({ timeout: 5_000 })
  // The reopened editor follows the running turn: what it streams next shows live. Nothing
  // streamed before it subscribed is replayed, so the turn continues once it has.
  await expect.poll(subscribed, { timeout: 10_000, message: 'The reopened editor subscribes to its running turn.' }).toBeGreaterThan(subscriptions)
  touch(executable + '.plugin-editor-turn-continue')
  const live = replyContaining(page, 'Still building the busy plugin.')
  await expect(live, "The reopened editor shows the running turn's live output.").toBeVisible({ timeout: 10_000 })
  await expect(el('pause-response-button'), 'The turn is still running.').toBeVisible()
  await attachScreenshot(page, MID_TURN, 'Plugin editor opened mid-turn')

  // The window's runtime and CPU feeds keep changing while the turn runs (CPU every 4 seconds). The menu
  // bar must not be rebuilt for them, or a plugin submenu open under the pointer closes before its click.
  await markMenu(app, row)
  await page.waitForTimeout(5_000)
  expect(await menuRebuilt(app), "The plugin submenu stays open under the pointer while the editor's turn runs.").toBe(false)

  // With the editor already open, Edit… keeps it open on the live turn.
  await clickEdit(playhouse, app, row)
  const closed = async () => (await preview.count()) === 0 || (await live.count()) === 0
  for (let index = 0; index < 6; index++) {
    expect(await closed(), 'Edit\u2026 on the open editor never closes it.').toBe(false)
    await page.waitForTimeout(500)
  }
  await expect(el('pause-response-button'), 'The open editor still shows its running turn.').toBeVisible()
  await attachScreenshot(page, MID_TURN, 'Open plugin editor after Edit mid-turn')

  touch(executable + '.plugin-editor-turn-release')
  await expect(replyContaining(page, 'The busy plugin turn finished.'), 'The reply follows in the same conversation.').toBeVisible({ timeout: 30_000 })
  await expect(el('pause-response-button')).toHaveCount(0, { timeout: 30_000 })
  await expect.poll(() => runtimeActive().some(id => same(id, editorID)), { timeout: 10_000, message: 'The runtime drops the editor once its turn ends.' }).toBe(false)
  expect(editorIDs(playhouse, 'busy-editor'), 'plugin sessions lists the editor once.').toEqual([editorID])

  const draftScript = join(draftsFolder(playhouse), 'busy-editor', 'index.js')
  writeFileSync(draftScript, "Playhouse.render(h(Text, {}, 'Unsaved change'));")
  playhouse.cli('plugin', 'discard', '--id', 'busy-editor')
  expect(readFileSync(draftScript, 'utf8'), "Discard resets the saved plugin's draft.").toBe(readFileSync(join(pluginsFolder(playhouse), 'busy-editor', 'index.js'), 'utf8'))
  expect(editorIDs(playhouse, 'busy-editor'), "Discarding a saved plugin's draft keeps its editor.").toEqual([editorID])
  await clickPluginAction(app, row, 'Delete\u2026')
  const confirmation = alertNamed(page, 'Delete the plugin Busy editor?')
  await expect(confirmation.getByRole('button', { name: 'Delete' })).toBeVisible({ timeout: 5_000 })
  await confirmation.getByRole('button', { name: 'Delete' }).click()
  await expect(preview, 'Deleting the plugin closes its open editor.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(() => editorIDs(playhouse, 'busy-editor').length, { timeout: 10_000, message: 'Deleting the plugin removes its editor conversation.' }).toBe(0)
})

const LONG = 'test_plugin_editor_opens_long_conversation_with_loader'
// case-contract: test_plugin_editor_opens_long_conversation_with_loader | A plugin editor whose conversation is long opens at once and shows that it is loading until its history arrives: the editor's sixty settled turns, held in Playhouse's own store, are read as the newest page of 80 messages with the 40 before them counted, ending on the newest question and answer, and `plugin edit --id` returns the same editor. While the editor's operation lock is held, as a Save, Discard or starting turn holds it, that history read waits and returns the same page once the lock is released. In the window, the plugin submenu's Edit… opens the editor with its preview while that read waits, and its transcript shows Loading conversation… in place of the empty plugin prompt; once the lock is released the loader goes away and the newest question and answer show. Opening an editor and its loader are Playhouse-owned and provider neutral, so Claude represents both providers.
test('test_plugin_editor_opens_long_conversation_with_loader', async ({ playhouse }) => {
  test.setTimeout(300_000)
  const executable = playhouse.claudeFixture('claude-fixture-plugin-long-editor')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  let { app, page } = await launch(playhouse)
  const row = 'Long editor \u2014 Main sidebar'
  playhouse.cli('settings', 'set-default-provider', 'claude')
  writeInstalledPlugin(playhouse, 'long-editor', pluginContextSource, { placement: 'mainSidebar', name: 'Long editor' })
  refreshPlugins(playhouse)
  await expectPluginRow(app, row, 'The Plugins menu lists the installed plugin.')
  await clickEdit(playhouse, app, row)
  await expect(page.getByTestId('plugin-creation-preview')).toBeVisible({ timeout: 10_000 })
  await sendFromComposer(page, 'Start the long plugin.')
  await expect(transcriptMessage(page, 'OK.'), "The editor's first turn answers.").toBeVisible({ timeout: 30_000 })
  await expect(page.getByTestId('pause-response-button'), "The editor's first turn settles.").toHaveCount(0, { timeout: 30_000 })
  const editorID = editorIDs(playhouse, 'long-editor')[0]
  expect(editorID).toBeTruthy()

  // Earlier sessions' turns are already in Playhouse's own store; the provider holds none of them.
  await app.close()
  seedLongHistory(playhouse, editorID)
  ;({ app, page } = await launch(playhouse))
  const el = (id: string) => page.getByTestId(id)
  await expectPluginRow(app, row, 'The Plugins menu lists the installed plugin.')
  // Opening the editor reads its history behind its operation lock, which a Save, Discard or
  // starting turn holds; held here, the read waits and the editor shows that it is loading.
  const operationLock = await holdLock(taskOperationLock(playhouse.dataDirectory, editorID))
  let released = false
  try {
    await clickEdit(playhouse, app, row)
    const preview = el('plugin-creation-preview')
    await expect(preview, 'Edit\u2026 opens the editor while its history read waits.').toBeVisible({ timeout: 10_000 })
    const loader = el('conversation-history-loading')
    await expect(loader, "The editor's transcript shows that its conversation is loading.").toBeVisible({ timeout: 10_000 })
    await expect(loader).toHaveAttribute('aria-label', 'Loading conversation\u2026')
    await expect(el('empty-conversation'), 'A loading editor does not offer the empty plugin prompt.').toHaveCount(0)
    await expect(transcriptMessage(page, 'Long history assistant 60.'), 'The history has not arrived while the lock is held.').toHaveCount(0)
    await attachScreenshot(page, LONG, 'Plugin editor loading its long conversation')
    await attachElementScreenshot(el('conversation-scroll-view'), LONG, 'Loading conversation indicator')

    await operationLock.release()
    released = true
    await expect(transcriptMessage(page, 'Long history assistant 60.'), 'The newest answer shows once the history arrives.').toBeVisible({ timeout: 20_000 })
    const newestQuestion = page.locator('[data-testid^="user-message-"][aria-label="Long history user 60."]').first()
    await expect(newestQuestion, 'The newest question shows above it.').toBeVisible({ timeout: 5_000 })
    await expect(loader, 'The loader goes away with the history.').toHaveCount(0, { timeout: 5_000 })
    await expect(el('empty-conversation')).toHaveCount(0)
    await expect.poll(() => scrollValue(page), { timeout: 10_000, message: 'The editor holds its whole long conversation.' }).toMatch(/ of 120 messages$/)
    expect(playhouse.cli('plugin', 'edit', '--id', 'long-editor').task?.id, '`plugin edit --id` returns the same editor.').toBe(editorID)
    await attachScreenshot(page, LONG, 'Plugin editor showing its long conversation')
  } finally {
    if (!released) await operationLock.release()
  }
})

import { sendAnchorPages } from './support/chatPages'
import { execFileSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { pluginText, writeInstalledPlugin } from './support/plugins'
import { clickPluginAction, expectPluginRow, markMenu, menuRebuilt, pluginsMenu } from './support/pluginMenus'
import { openTask } from './support/transcript'
import { relaunch } from './support/transcript-resume'

/**
 * Built-in and installed plugins enabled, disabled and keeping their state
 * (PlayhouseUITests+Cases31). The Plugins menu is the app's real menu, read and clicked through
 * the main process; that an open submenu stays open across an unchanged refresh is that the menu
 * bar isn't rebuilt, which is what closes an open Electron menu.
 */

/** PlayhouseUITests.pluginWorkspaceSource: an inline conversation sidebar probe. */
const pluginWorkspaceSource = `function Probe() {
  var props = Playhouse.useProps();
  var workspace = props.workspace || {};
  var state = React.useState("idle");
  function report(promise, label) {
    promise.then(function () { state[1](label + ": ok"); }, function (error) { state[1](label + ": " + error.code); });
  }
  function openFirst() {
    if (!props.task) { report(Playhouse.ui.openDiff({ repository: "none", path: "none.txt", group: "unviewed" }), "openDiff"); return; }
    Playhouse.bridge("task.changes.list", { taskID: props.task.id }).then(function (inventory) {
      var entry = inventory.unviewed[0] || { repository: "none", path: "none.txt", group: "unviewed" };
      report(Playhouse.ui.openDiff(entry), "openDiff");
    });
  }
  return h(Stack, { spacing: 4, align: "leading", group: true, testID: "probe" },
    h(Text, { testID: "probe-revision" }, workspace.revision === undefined ? "no workspace" : "revision " + workspace.revision),
    h(Text, { testID: "probe-open" }, workspace.openDiff ? "open " + workspace.openDiff.path : "no diff"),
    h(Text, { testID: "probe-rail" }, props.sidebar ? (props.sidebar.collapsed ? "rail" : "expanded") : "no sidebar"),
    h(Text, { testID: "probe-status" }, state[0]),
    h(Text, { testID: "probe-state" }, "saved " + ((props.state || {}).clicks || 0)),
    h(Button, { testID: "probe-refresh", onPress: function () { report(Playhouse.ui.refreshWorkspace(), "refresh"); } }, h(Text, null, "Refresh")),
    h(Button, { testID: "probe-open-diff", onPress: openFirst }, h(Text, null, "Open first diff")),
    h(Button, { testID: "probe-chat", onPress: function () { report(Playhouse.ui.toggleChat(), "chat"); } }, h(Text, null, "Chat")),
    h(Button, { testID: "probe-save", onPress: function () { report(Playhouse.setState("clicks", ((props.state || {}).clicks || 0) + 1), "save"); } }, h(Text, null, "Save")));
}
Playhouse.render(h(Probe));
`

type Listed = { id: string; name?: string; placement?: string; presentation?: string; builtIn?: boolean; enabled?: boolean; valid?: boolean; errors?: string[]; state?: Record<string, unknown> }
const listed = (playhouse: Playhouse): Record<string, Listed> =>
  Object.fromEntries(playhouse.cli<{ plugins: Listed[] }>('plugin', 'list').plugins.map(plugin => [plugin.id, plugin]))
const listedAfterRefresh = (playhouse: Playhouse): Record<string, Listed> =>
  Object.fromEntries(playhouse.cli<{ plugins: Listed[] }>('plugin', 'refresh').plugins.map(plugin => [plugin.id, plugin]))

async function expectText(page: Page, testID: string, text: string, message?: string, timeout = 10_000) {
  await expect.poll(() => pluginText(page.getByTestId(testID).first()), { timeout, message }).toBe(text)
}

const CASE = 'test_plugin_enable_disable_and_builtins'
// case-contract: test_plugin_enable_disable_and_builtins | `plugin list` reports the built-in Changes plugin first (builtIn, valid and enabled, at the conversation sidebar with the inline presentation), then the task card's built-in Pull request mode and Pull requests plugins (inline at the taskItem placement), the board sidebar's built-in Agents info (a section at the mainSidebarBottom placement) and its built-in Scheduled Tasks (a popover at the mainSidebar placement), and the composer's built-in Built-in Commands (headless at the composerActions placement, with its / commands), before the installed plugins. A built-in can't be deleted, edited or rendered headlessly (invalid_argument), and an installed folder with a built-in's id is invalid. An inline plugin is valid only at the conversation sidebar or on the task card. `plugin disable --id` and `plugin enable --id` work on built-in and installed plugins, bump the plugins revision and persist across fresh CLI reads. A `plugin refresh` with nothing changed still bumps the revision and lists identical plugins, and in the window it leaves an open plugin submenu open. A disabled plugin is listed with enabled false, is not run when plugins are refreshed, and `plugin render` refuses it as unavailable until it is enabled again. An unknown id is not_found, a malformed or missing one invalid_argument, and a deleted plugin installed again starts enabled with no saved state. An inline conversation sidebar plugin receives `workspace` (its revision and the open diff) and `sidebar` (whether it is on the rail) props, and its Playhouse.ui.refreshWorkspace and openDiff calls are recorded headlessly, while the board's sidebar refuses them as unavailable. In the window, the Plugins menu has a Built-in Plugins section whose Changes submenu offers Disable but no Edit or Delete, and which labels Built-in Commands Headless (slash commands only), its submenu also offering Disable but no Edit or Delete. Disabling Changes removes the task sidebar's Changes section and labels it Disabled, and enabling it brings the section back. An installed plugin's submenu offers Disable beside Edit and Delete, and disabling it removes its button until it is enabled again. An installed inline plugin renders in place in the task sidebar with no entry button: its refreshWorkspace raises the workspace revision, its openDiff opens the window's diff view for a real change and the open diff reaches its props, and on the hidden sidebar's rail it reads that it is on the rail. Each plugin keeps its own saved values: `plugin state --id` reads them and `plugin state --id --key --value <json>` stores one (null removes it) and bumps the plugins revision; `plugin list` reports each plugin's `state`, which an installed plugin gets as `props.state` and stores with Playhouse.setState (recorded headlessly), and the built-in Changes keeps its state the same way. An unknown id is not_found, and an empty key, a missing value or a value that is not JSON is invalid_argument without bumping the revision. A fresh daemon reads the disabled ids and saved states back from settings, and authoring an inline plugin outside the conversation sidebar or the task card is invalid_argument. In the window, the inline plugin's Playhouse.setState comes back as its props.state, and collapsing the Changes section saves its collapsed state as its plugin state. After a relaunch a disabled Changes stays hidden and labeled Disabled while the plugin keeps its saved state, and enabled again, Changes comes back collapsed. An open page plugin receives its newly saved state, and disabling a plugin closes its open surface. A board page can toggle the native chat beside its content with Playhouse.ui.toggleChat, while a conversation sidebar or a board popover cannot (unavailable). The chat survives state updates and closes with the page, which reopens without it. The native chat offers New chat and a History menu listing its chats that shows the chosen one. A Card can supply dragText for a drop into the unsent draft. A page with one full-height root owns its scroll areas, and both inputs stay inside the window beside a long list.
test('test_plugin_enable_disable_and_builtins', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const initial = playhouse.cli<{ plugins: Listed[] }>('plugin', 'list').plugins
  expect(initial.map(plugin => plugin.id), 'Only the built-ins are listed before any plugin is installed.')
    .toEqual(['changes', 'pull-request-mode', 'pull-requests', 'agents-info', 'scheduled-tasks', 'built-in-commands'])
  // The board sidebar's Scheduled Tasks popover.
  expect([initial[4].name, initial[4].placement, initial[4].presentation, initial[4].builtIn]).toEqual(['Scheduled Tasks', 'mainSidebar', 'popover', true])
  // The board sidebar's built-in: Agents info, a section at its bottom.
  expect([initial[3].placement, initial[3].presentation, initial[3].builtIn]).toEqual(['mainSidebarBottom', 'section', true])
  // The task card's built-ins: the mode pill and the pull request controls.
  for (const cardPlugin of initial.slice(1, 3)) {
    expect([cardPlugin.placement, cardPlugin.presentation, cardPlugin.builtIn, cardPlugin.valid], JSON.stringify(cardPlugin)).toEqual(['taskItem', 'inline', true, true])
  }
  const changes = initial[0]
  expect([changes.builtIn, changes.enabled, changes.valid, changes.placement, changes.presentation]).toEqual([true, true, true, 'conversationSidebar', 'inline'])

  // A task whose root has one real change.
  const repository = join(playhouse.root, 'inline-plugin-changes')
  mkdirSync(repository, { recursive: true })
  writeFileSync(join(repository, 'notes.txt'), 'Baseline.\n')
  const git = (...args: string[]) => execFileSync('git', args, { cwd: repository, encoding: 'utf8' })
  git('init', '--initial-branch=main')
  git('config', 'user.name', 'Playhouse UI Test')
  git('config', 'user.email', 'playhouse-ui-test@example.invalid')
  git('add', 'notes.txt')
  git('commit', '-m', 'Baseline')
  writeFileSync(join(repository, 'notes.txt'), 'Edited by the fixture.\n')
  playhouse.cli('task', 'create', '--title', 'Inline plugin task', '--prompt', 'Fixture task description.', '--root', repository)

  const hello = 'Playhouse.render(h(Text, { testID: "hello" }, "Hello"));'
  const savedPage = 'function Saved() { var props = Playhouse.useProps(); return h(Stack, { fillHeight: true }, h(Card, { testID: "drag-card", label: "Task reference", dragText: "Task 41", onPress: function () {} }, h(Text, null, "Task reference")), h(Text, { testID: "page-state" }, "page saved " + ((props.state || {}).clicks || 0)), h(Button, { testID: "page-toggle", onPress: function () { return Playhouse.ui.toggleChat(); } }, h(Text, null, "Toggle chat")), h(Scroll, { fillHeight: true, testID: "page-list" }, Array.from({length: 100}, function (_, i) { return h(Text, {key: i, testID: "entry-" + i}, "Entry " + i); })), h(TextField, {testID: "page-draft", text: "", placeholder: "Message", onChange: function () {} })); } Playhouse.render(h(Saved));'
  writeInstalledPlugin(playhouse, 'hello-board', savedPage, { placement: 'mainSidebar', presentation: 'page', name: 'Hello Board', icon: 'hand.wave' })
  writeInstalledPlugin(playhouse, 'workspace-probe', pluginWorkspaceSource, { placement: 'conversationSidebar', presentation: 'inline', name: 'Workspace Probe', icon: 'eye' })
  writeInstalledPlugin(playhouse, 'inline-composer', hello, { placement: 'composerActions', presentation: 'inline' })
  writeInstalledPlugin(playhouse, 'card-badge', hello, { placement: 'taskItem', presentation: 'inline' })
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-chat-page-anchors')
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('settings', 'clear-parent')
  sendAnchorPages(playhouse, playhouse.cli('chat', 'open').id, [['Prior chat', 1], ['Latest chat', 24]])
  let app = await playhouse.launch()
  let page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const refreshed = listedAfterRefresh(playhouse)
  expect(refreshed['workspace-probe']?.valid, JSON.stringify(refreshed)).toBe(true)
  expect(refreshed['card-badge']?.valid, 'An inline plugin is valid on the task card too.').toBe(true)
  expect(refreshed['inline-composer']?.valid, 'An inline plugin is valid only at the conversation sidebar.').toBe(false)
  expect((refreshed['inline-composer']?.errors ?? []).some(error => error.includes('only in the conversation sidebar'))).toBe(true)

  // An installed inline plugin renders in place beside the built-in Changes section.
  await openTask(page, 'Inline plugin task')
  await expect(el('workspace-changes-title'), 'The built-in Changes section shows.').toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-unviewed-notes.txt')).toBeVisible({ timeout: 10_000 })
  const probe = el('plugin-surface-workspace-probe')
  await expect(probe, 'The inline plugin renders as a section of the task sidebar.').toBeVisible({ timeout: 10_000 })
  await expect(el('plugin-entry-workspace-probe'), 'An inline plugin has no entry button.').toHaveCount(0)
  await expect(probe.getByTestId('plugin-surface-title'), 'An inline plugin has no surface header.').toHaveCount(0)
  await expectText(page, 'probe-rail', 'expanded')
  await expectText(page, 'probe-open', 'no diff')
  const revisionText = await pluginText(el('probe-revision'))
  const startRevision = Number(revisionText.replace('revision ', ''))
  expect(Number.isFinite(startRevision), revisionText).toBe(true)
  await el('probe-refresh').click()
  await expectText(page, 'probe-status', 'refresh: ok')
  await expect.poll(async () => Number((await pluginText(el('probe-revision'))).replace('revision ', '')) || 0, {
    timeout: 10_000, message: 'refreshWorkspace raises the workspace revision.'
  }).toBeGreaterThan(startRevision)
  await attachScreenshot(page, CASE, 'plugin-builtins-1-inline-plugin-below-changes')
  // A plugin's saved values come back as props.state.
  await expectText(page, 'probe-state', 'saved 0')
  await el('probe-chat').click()
  await expectText(page, 'probe-status', 'chat: unavailable')
  await el('probe-save').click()
  await expectText(page, 'probe-state', 'saved 1', 'Playhouse.setState comes back as props.state.')
  await expectText(page, 'probe-status', 'save: ok')
  const probeState = playhouse.cli<{ state: Record<string, unknown>; enabled: boolean }>('plugin', 'state', '--id', 'workspace-probe')
  expect(probeState.state, 'The saved state is stored.').toEqual({ clicks: 1 })
  expect(probeState.enabled, "Reading a plugin's state also says whether it is enabled.").toBe(true)
  // Changes keeps whether its section is collapsed in its plugin state.
  const toggle = el('toggle-workspace-changes-section-button')
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await toggle.click()
  await expect(el('workspace-change-unviewed-notes.txt'), 'Collapsing Changes hides its list.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => JSON.stringify(listed(playhouse).changes?.state), { timeout: 10_000, message: 'Changes saves its collapsed state as its plugin state.' })
    .toBe(JSON.stringify({ collapsed: true }))
  await el('probe-open-diff').click()
  await expect(el('workspace-diff-overlay'), "openDiff opens the window's diff view.").toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-diff-title')).toHaveText('notes.txt')
  await expectText(page, 'probe-open', 'open notes.txt', "The open diff reaches the plugin's props.")
  await expectText(page, 'probe-status', 'openDiff: ok')
  await attachScreenshot(page, CASE, 'plugin-builtins-2-open-diff')
  await page.keyboard.press('Escape')
  await expect(el('workspace-diff-overlay')).toHaveCount(0, { timeout: 5_000 })
  await expectText(page, 'probe-open', 'no diff')
  await el('hide-task-sidebar-button').click()
  await expect(el('task-sidebar-collapsed')).toBeVisible({ timeout: 5_000 })
  await expectText(page, 'probe-rail', 'rail', "On the hidden sidebar's rail the plugin reads that it is on the rail.")
  await el('show-task-sidebar-button').click()
  await expect(el('workspace-changes-title')).toBeVisible({ timeout: 10_000 })
  await expect(toggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await toggle.click()
  await expect(el('workspace-change-unviewed-notes.txt'), 'Expanding Changes shows its list again.').toBeVisible({ timeout: 10_000 })

  // The Plugins menu: a built-in offers only Disable.
  expect((await pluginsMenu(app)).some(row => row.label === 'Built-in Plugins' && !row.enabled), 'The Plugins menu has a Built-in Plugins section.').toBe(true)
  // A headless built-in has no placement surface: its row says so.
  const commandsRow = await expectPluginRow(app, 'Built-in Commands \u2014 Headless (slash commands only)', 'The Built-in Commands plugin is labeled headless.')
  const labels = (row: { submenu?: { label: string; enabled: boolean }[] }) => (row.submenu ?? []).map(item => item.label)
  expect(labels(commandsRow), 'Its submenu offers Disable but no Delete or Edit.').toEqual(['Disable'])
  const changesRow = await expectPluginRow(app, 'Changes \u2014 Conversation sidebar')
  expect(labels(changesRow), "A built-in's submenu offers Disable, and can't be deleted or edited.").toEqual(['Disable'])
  await clickPluginAction(app, 'Changes \u2014 Conversation sidebar', 'Disable')
  await expect(el('workspace-changes-title'), 'Disabling Changes removes its section.').toHaveCount(0, { timeout: 10_000 })
  await expect(probe, 'Other inline plugins stay.').toBeVisible()
  expect(listed(playhouse).changes?.enabled, 'The disabled state is stored.').toBe(false)
  await expectPluginRow(app, 'Changes \u2014 Conversation sidebar (Disabled)', 'The menu labels a disabled plugin.')
  await attachScreenshot(page, CASE, 'plugin-builtins-3-changes-disabled')
  await clickPluginAction(app, 'Changes \u2014 Conversation sidebar (Disabled)', 'Enable')
  await expect(el('workspace-changes-title'), 'Enabling Changes brings its section back.').toBeVisible({ timeout: 10_000 })
  await expect(el('workspace-change-unviewed-notes.txt')).toBeVisible({ timeout: 10_000 })
  expect(listed(playhouse).changes?.enabled).toBe(true)

  // An installed plugin offers Disable beside Edit and Delete.
  await clickPluginAction(app, 'Workspace Probe \u2014 Conversation sidebar', 'Disable')
  await expect(probe, 'Disabling an installed inline plugin removes its section.').toHaveCount(0, { timeout: 10_000 })
  await expect(el('workspace-changes-title')).toBeVisible()
  const probeRow = await expectPluginRow(app, 'Workspace Probe \u2014 Conversation sidebar (Disabled)')
  expect(labels(probeRow), 'An installed plugin keeps Edit and Delete beside Enable.').toEqual(['Enable', 'Edit\u2026', 'Delete\u2026', 'Settings\u2026'])
  // A refresh with nothing changed bumps the revision, and the window's reload finds the same
  // plugins: the menu isn't rebuilt, so a submenu open in it stays open.
  await markMenu(app, 'Workspace Probe \u2014 Conversation sidebar (Disabled)')
  const before = playhouse.cli<{ revision: number }>('plugin', 'list').revision
  expect(playhouse.cli<{ revision: number }>('plugin', 'refresh').revision).toBeGreaterThan(before)
  await page.waitForTimeout(2_000)
  expect(await menuRebuilt(app), 'An unchanged plugin refresh leaves the open submenu open.').toBe(false)
  await attachScreenshot(page, CASE, 'plugin-builtins-4-installed-disabled')
  await clickPluginAction(app, 'Workspace Probe \u2014 Conversation sidebar (Disabled)', 'Enable')
  await expect(probe, 'Enabling restores the inline plugin.').toBeVisible({ timeout: 10_000 })

  // Disabled plugins and plugin states persist across a relaunch.
  playhouse.cli('plugin', 'state', '--id', 'changes', '--key', 'collapsed', '--value', 'true')
  await clickPluginAction(app, 'Changes \u2014 Conversation sidebar', 'Disable')
  await expect(el('workspace-changes-title')).toHaveCount(0, { timeout: 10_000 })
  ;({ app, page } = await relaunch(playhouse, app))
  await openTask(page, 'Inline plugin task')
  await expect(el('plugin-surface-workspace-probe')).toBeVisible({ timeout: 10_000 })
  await expectText(page, 'probe-state', 'saved 1', "A plugin's saved state survives a relaunch.")
  await expect(el('workspace-changes-title'), 'A disabled built-in stays hidden after a relaunch.').toHaveCount(0)
  await expectPluginRow(app, 'Changes \u2014 Conversation sidebar (Disabled)', 'The menu still labels it Disabled after a relaunch.')
  await attachScreenshot(page, CASE, 'plugin-builtins-5-after-relaunch')
  await clickPluginAction(app, 'Changes \u2014 Conversation sidebar (Disabled)', 'Enable')
  await expect(el('workspace-changes-title')).toBeVisible({ timeout: 10_000 })
  await expect(el('toggle-workspace-changes-section-button')).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await expect(el('workspace-change-unviewed-notes.txt'), 'Changes comes back collapsed, as its state saved.').toHaveCount(0)
  await expect(el('collapsed-workspace-changes-section-count')).toHaveAttribute('aria-label', 'Changes to review: 1')
  await attachScreenshot(page, CASE, 'plugin-builtins-6-changes-back-collapsed')
  await el('toggle-workspace-changes-section-button').click()
  await expect(el('workspace-change-unviewed-notes.txt')).toBeVisible({ timeout: 10_000 })

  // An open page receives its newly saved state, and disabling a plugin closes its open surface.
  await el('back-to-board-button').click()
  const boardEntry = el('plugin-entry-hello-board')
  await expect(boardEntry).toBeVisible({ timeout: 10_000 })
  await boardEntry.click()
  const boardSurface = el('plugin-surface-hello-board')
  await expect(boardSurface, "The plugin's page opens.").toBeVisible({ timeout: 10_000 })
  await expectText(page, 'page-state', 'page saved 0')
  const panel = el('plugin-page-chat')
  const input = panel.getByTestId('message-composer')
  await el('page-toggle').click()
  await expect(input).toBeVisible()
  await attachScreenshot(page, CASE, 'page-chat-opened')
  await expect(input).toBeInViewport()
  await expect(el('page-draft')).toBeInViewport()
  const bounds = async (id: string) => (await el(id).boundingBox())!
  const draftY = (await bounds('page-draft')).y, chatBox = (await input.boundingBox())!
  const state = await bounds('page-state'), close = await bounds('plugin-surface-close')
  expect(state.x + state.width).toBeLessThanOrEqual(chatBox.x)
  expect(await page.evaluate(() => innerWidth) - close.x - close.width / 2).toBeLessThan(80)
  const list = await bounds('page-list')
  expect((await bounds('entry-99')).y).toBeGreaterThan(list.y + list.height)
  await el('page-list').hover()
  await page.mouse.wheel(0, 8000)
  await expect.poll(async () => {
    const row = await bounds('entry-99')
    return row.y >= list.y - 1 && row.y + row.height <= list.y + list.height + 1
  }).toBe(true)
  expect(Math.abs((await bounds('page-draft')).y - draftY)).toBeLessThanOrEqual(2)
  expect(Math.abs((await input.boundingBox())!.y - chatBox.y)).toBeLessThanOrEqual(2)
  await expect(el('entry-99')).toBeInViewport()
  await expect(el('entry-0')).not.toBeInViewport()
  await attachScreenshot(page, CASE, 'board-page-chat')
  await el('page-toggle').click()
  await expect(panel).toHaveCount(0)
  await el('page-toggle').click()
  await el('page-new-chat').click()
  await expect(el('new-chat-page-separator')).toBeVisible()
  const history = el('page-chat-history')
  const drop = await bounds('page-chat-drop')
  const menu = await bounds('page-chat-history')
  expect(Math.abs(menu.y + menu.height / 2 - drop.y - drop.height / 2)).toBeLessThan(2)
  expect(drop.y).toBeGreaterThan(chatBox.y - 180)
  await history.click()
  await attachScreenshot(page, CASE, 'Page chat History menu')
  await expect(page.getByRole('menuitemcheckbox', { name: 'Latest chat' })).toBeVisible()
  await page.getByRole('menuitemcheckbox', { name: 'Prior chat' }).click()
  await expect(el('new-chat-page-separator')).toHaveCount(0)
  await expect(panel.locator('[data-testid^="user-message-"][aria-label*="anchor-page:Prior-chat:1"]')).toBeInViewport()
  await el('page-new-chat').click()
  await input.fill('Draft from the page')
  // The identifier belongs to the background button. Its parent carries
  // dragText and contains the visible label that receives the pointer.
  const dragCard = el('drag-card').locator('..')
  await expect(dragCard).toHaveAttribute('draggable', 'true')
  await dragCard.dragTo(el('page-chat-drop'))
  await expect(input).toHaveText(/Draft from the page.*Task 41/)
  await attachScreenshot(page, CASE, 'card-in-page-draft')
  await attachElementScreenshot(input, CASE, 'card-text-in-composer')
  playhouse.cli('plugin', 'state', '--id', 'hello-board', '--key', 'clicks', '--value', '2')
  await expectText(page, 'page-state', 'page saved 2', 'An open page receives its newly saved state.')
  await expect(boardSurface, 'Saving state keeps the page open.').toBeVisible()
  await expect(input).toHaveText(/Draft from the page.*Task 41/)
  await attachScreenshot(page, CASE, 'plugin-builtins-7-page-with-saved-state')
  playhouse.cli('plugin', 'disable', '--id', 'hello-board')
  await expect(boardSurface, 'Disabling a plugin closes its open surface.').toHaveCount(0, { timeout: 10_000 })
  await expect(boardEntry, 'A plugin disabled through the CLI loses its button.').toHaveCount(0, { timeout: 10_000 })
  playhouse.cli('plugin', 'enable', '--id', 'hello-board')
  await expect(boardEntry, 'Enabling it through the CLI restores its button.').toBeVisible({ timeout: 10_000 })
  await boardEntry.click()
  await expect(boardSurface).toBeVisible({ timeout: 10_000 })
  await expect(panel).toHaveCount(0)
  await boardSurface.getByTestId('plugin-surface-close').click()
  await expect(boardSurface).toHaveCount(0, { timeout: 10_000 })

  const failure = (status: number, code: string, ...args: string[]) => expect(playhouse.cliFailure(...args), args.join(' ')).toMatchObject({ status, code })
  failure(2, 'invalid_argument', 'plugin', 'delete', '--id', 'changes')
  failure(2, 'invalid_argument', 'plugin', 'edit', '--id', 'changes')
  failure(2, 'invalid_argument', 'plugin', 'render', '--plugin', 'changes')
  playhouse.cli('plugin', 'disable', '--id', 'workspace-probe')
  failure(1, 'unavailable', 'plugin', 'render', '--plugin', 'workspace-probe')
  failure(3, 'not_found', 'plugin', 'disable', '--id', 'no-such-plugin')
  failure(2, 'invalid_argument', 'plugin', 'enable', '--id', '../plugins')
  failure(3, 'not_found', 'plugin', 'state', '--id', 'no-such-plugin')
  failure(2, 'invalid_argument', 'plugin', 'state', '--id', 'workspace-probe', '--key', ' ', '--value', '1')
  failure(2, 'invalid_argument', 'plugin', 'author', '--placement', 'composerActions', '--name', 'Inline', '--presentation', 'inline')
  playhouse.cli('plugin', 'delete', '--id', 'workspace-probe')
  writeInstalledPlugin(playhouse, 'workspace-probe', pluginWorkspaceSource, { placement: 'conversationSidebar', presentation: 'inline', name: 'Workspace Probe', icon: 'eye' })
  const reinstalled = listedAfterRefresh(playhouse)['workspace-probe']
  expect(reinstalled?.enabled, 'A deleted plugin installed again starts enabled.').toBe(true)
  expect(Object.keys(reinstalled?.state ?? {}), 'A deleted plugin installed again has no saved state.').toEqual([])
  await expectPluginRow(app, 'Workspace Probe \u2014 Conversation sidebar', 'The reinstalled plugin is listed enabled again.')
})

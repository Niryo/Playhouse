import { existsSync } from 'node:fs'
import { join } from 'node:path'
import { alertNamed, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginsFolder, writeInstalledPlugin } from './support/plugins'
import { clickPluginsMenuItem, clickPluginAction, expectNoPluginRow, expectPluginRow, expectTitleBarSubmenu, installedPluginIDs, pluginRow } from './support/pluginMenus'

/**
 * Installing, refreshing and deleting plugins (PlayhouseUITests+Cases31). The Plugins menu is the
 * app's real menu bar menu, read and clicked through the main process: each row's label, whether
 * it is a submenu, and its items' labels and enabled state are what the native case checks by
 * hovering. A menu dropped from the menu bar isn't part of a window capture, so the screenshots
 * show the window.
 */

const CASE = 'test_plugin_install_refresh_and_delete'
// case-contract: test_plugin_install_refresh_and_delete | Each plugin is a folder in the data directory's plugins folder holding plugin.json (id, name, icon, placement, presentation) and its script. `plugin list` reports only the built-in plugins at first; after plugins are written, `plugin refresh` validates every folder, bumps the plugins revision, and reports the valid plugin beside invalid ones with their errors (an unknown placement or presentation, a manifest id that does not match its folder, a missing manifest or script, and a script that throws or uses an unknown atom when rendered once with sample context), which a fresh `plugin list` reports the same way without bumping the revision. The CLI reports each plugin's name, icon, placement, validity and first validation errors, and deleting through `plugin delete --id` removes only that plugin's folder. In the window, each plugin has its own submenu labeled with its placement, containing Edit, Delete and a disabled Settings placeholder; an invalid plugin's first error is inside its submenu. The Plugins menu visibly lists each plugin with a submenu indicator and opens a submenu with Edit, Delete and disabled Settings actions; an invalid plugin's first error is visible in its submenu. After a refresh the window shows the valid plugin's button at its placement. Deleting a plugin from its submenu after confirming, or with `plugin delete --id`, removes its folder, its button and its menu entry; an unknown id is not_found and an id that is not a plugin folder name is invalid_argument.
test('test_plugin_install_refresh_and_delete', async ({ playhouse }) => {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  const scheduled = el('plugin-entry-scheduled-tasks')
  await expect(scheduled).toBeVisible({ timeout: 15_000 })
  expect(installedPluginIDs(playhouse)).toEqual([])
  const hello = 'Playhouse.render(h(Text, { testID: "hello" }, "Hello from a plugin"));'
  writeInstalledPlugin(playhouse, 'hello-board', hello, { placement: 'mainSidebar', presentation: 'page', name: 'Hello Board', icon: 'hand.wave' })
  writeInstalledPlugin(playhouse, 'throws', 'throw new Error("Plugin exploded");')
  writeInstalledPlugin(playhouse, 'bad-placement', hello, { placement: 'titleBar' })
  await expect(el('plugin-entry-hello-board'), 'A plugin shows only after a refresh.').toHaveCount(0)

  const refreshed = playhouse.cli<{ revision: number }>('plugin', 'refresh')
  expect(refreshed.revision).toBe(1)
  const entry = el('plugin-entry-hello-board')
  await expect(entry, "After a refresh the valid plugin's button shows at its placement.").toBeVisible({ timeout: 10_000 })
  await expect(entry).toHaveAccessibleName('Hello Board')
  const [entryFrame, scheduledFrame] = [(await entry.boundingBox())!, (await scheduled.boundingBox())!]
  expect(entryFrame.y, 'Its button sits below Scheduled Tasks.').toBeGreaterThanOrEqual(scheduledFrame.y + scheduledFrame.height - 1)
  await expect(el('plugin-entry-throws'), 'An invalid plugin shows no button.').toHaveCount(0)
  await attachScreenshot(page, CASE, 'plugin-install-1-board-button')

  // Each plugin is its own submenu labeled with its placement.
  const helloRow = await expectPluginRow(app, 'Hello Board \u2014 Main sidebar', 'The Plugins menu lists the installed plugin with its placement.')
  const throwsRow = await pluginRow(app, 'Throws \u2014 Chat input actions')
  expect(throwsRow, 'The Plugins menu lists an invalid plugin too.').toBeTruthy()
  expect(await pluginRow(app, 'Bad Placement \u2014 titleBar')).toBeTruthy()
  expect(helloRow.enabled, 'The plugin row is an enabled submenu trigger, not a command that runs the plugin.').toBe(true)
  expect(helloRow.submenu, 'The plugin row opens a submenu.').toBeTruthy()
  const item = (row: typeof helloRow, label: string) => row.submenu?.find(entry => entry.label === label)
  expect(item(helloRow, 'Edit\u2026')?.enabled && item(helloRow, 'Delete\u2026')?.enabled, 'The plugin submenu offers Edit and Delete.').toBe(true)
  expect(item(helloRow, 'Settings\u2026'), 'The plugin submenu reserves Settings for later.').toBeTruthy()
  expect(item(helloRow, 'Settings\u2026')!.enabled, 'Plugin Settings is a placeholder until settings are implemented.').toBe(false)

  // An invalid plugin's first error is inside its submenu, above its actions.
  const error = throwsRow!.submenu?.find(entry => entry.label.includes('Plugin exploded'))
  expect(error, "The invalid plugin's error is in its submenu.").toBeTruthy()
  expect(error!.enabled, 'The error is informational.').toBe(false)
  expect(item(throwsRow!, 'Edit\u2026')?.enabled && item(throwsRow!, 'Delete\u2026')?.enabled, "The invalid plugin's actions are in its submenu.").toBe(true)
  expect(item(throwsRow!, 'Settings\u2026')?.enabled).toBe(false)
  await expectTitleBarSubmenu(app, 'Hello Board \u2014 Main sidebar', () => attachScreenshot(page, CASE, 'plugin-install-title-bar-submenu'))
  await expectTitleBarSubmenu(app, 'Throws \u2014 Chat input actions', () => attachScreenshot(page, CASE, 'plugin-install-title-bar-invalid-submenu'))

  // Two independently mounted sessions. A script-only refresh replaces just the broken one.
  const section = { placement: 'mainSidebarBottom', presentation: 'section' }
  const broken = 'Playhouse.render(h(Button, {testID:"throw-now", onPress: function(){ throw new Error("Handler exploded"); }}, h(Text,null,"Throw")));'
  const sibling = 'function Counter(){ const [n,set] = React.useState(0); return h(Button,{testID:"sibling-count",onPress:function(){set(n+1)}},h(Text,null,"Count "+n)); } Playhouse.render(h(Counter));'
  writeInstalledPlugin(playhouse, 'throwing-handler', broken, section)
  writeInstalledPlugin(playhouse, 'counter', sibling, section)
  await clickPluginsMenuItem(app, 'Reload Plugins')
  await el('throw-now').click()
  await expect(el('plugin-error').first()).toContainText('Handler exploded')
  await el('sibling-count').click()
  await expect(el('sibling-count')).toContainText('Count 1')
  await attachScreenshot(page, CASE, 'handler-error-and-working-sibling')
  writeInstalledPlugin(playhouse, 'throwing-handler', hello, section)
  await clickPluginsMenuItem(app, 'Reload Plugins')
  await expect(el('hello')).toHaveText('Hello from a plugin')
  await expect(el('plugin-error')).toHaveCount(0)
  await expect(el('sibling-count')).toContainText('Count 1')
  await attachScreenshot(page, CASE, 'reloaded-script-preserves-sibling')
  for (const id of ['throwing-handler', 'counter']) playhouse.cli('plugin', 'delete', '--id', id)

  // Delete from the submenu asks first, then removes the folder, the button and the row.
  await clickPluginAction(app, 'Hello Board \u2014 Main sidebar', 'Delete\u2026')
  const confirmation = alertNamed(page, 'Delete the plugin Hello Board?')
  await expect(confirmation, 'Deleting from the Plugins menu asks for confirmation, naming the plugin.').toBeVisible({ timeout: 5_000 })
  const confirm = confirmation.getByRole('button', { name: 'Delete' })
  await expect(confirm).toBeVisible()
  await attachScreenshot(page, CASE, 'plugin-install-2-delete-confirmation')
  await confirm.click()
  await expect(entry, "Deleting removes the plugin's button.").toHaveCount(0, { timeout: 10_000 })
  expect(existsSync(join(pluginsFolder(playhouse), 'hello-board')), 'Deleting removes its folder.').toBe(false)
  expect(installedPluginIDs(playhouse)).not.toContain('hello-board')

  playhouse.cli('plugin', 'delete', '--id', 'throws')
  await expectPluginRow(app, 'Bad Placement \u2014 titleBar')
  await expectNoPluginRow(app, 'Hello Board \u2014 Main sidebar', 'The menu drops deleted plugins.')
  await expectNoPluginRow(app, 'Throws \u2014 Chat input actions', 'CLI deletion also removes the plugin entry.')
  await attachScreenshot(page, CASE, 'plugin-install-3-after-deleting')
  const missing = playhouse.cliFailure('plugin', 'delete', '--id', 'throws')
  expect([missing.status, missing.code]).toEqual([3, 'not_found'])
  const invalid = playhouse.cliFailure('plugin', 'delete', '--id', '../plugins')
  expect([invalid.status, invalid.code]).toEqual([2, 'invalid_argument'])
})

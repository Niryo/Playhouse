import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { alertNamed, attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginContextSource, pluginsFolder, pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { clickPluginAction, draftsFolder, expectNoPluginRow, expectPluginRow, pluginRow, pluginSessions, pluginsMenu } from './support/pluginMenus'

/**
 * A plugin's draft in its editor (PlayhouseUITests+Cases31): Publish, Discard changes and Restore
 * version over the draft the daemon keeps beside the published plugin, and an unsaved plugin
 * discarded or deleted with its editor conversation. The Plugins menu is the app's real menu,
 * read and clicked through the main process; a native menu dropped from the menu bar is outside
 * the window's capture, so the menu's screenshots the native case takes are its rows' assertions here.
 */

const read = (path: string) => { try { return readFileSync(path, 'utf8') } catch { return undefined } }
/** The preview's `plugin-placement` text, or undefined while the preview shows none. */
async function previewPlacement(page: Page): Promise<string | undefined> {
  const text = page.getByTestId('plugin-creation-preview').getByTestId('plugin-placement')
  return (await text.count()) ? pluginText(text.first()) : undefined
}

const VERSIONS = 'test_plugin_draft_versions_and_restore'
// case-contract: test_plugin_draft_versions_and_restore | Plugin edits persist as an isolated draft, saving publishes a new version and preserves history, discard restores the saved preview, and restoring an older version publishes it as a new revision. A draft with no unpublished changes can't be published: `plugin save` refuses it as invalid_argument and adds no version, and `plugin versions` reports `hasChanges`. In the editor, Publish is disabled and Discard changes is hidden until the draft differs from the published plugin, and both return to that state after publishing or discarding.
test('test_plugin_draft_versions_and_restore', async ({ playhouse }) => {
  test.setTimeout(240_000)
  writeInstalledPlugin(playhouse, 'versioned', pluginContextSource, { placement: 'mainSidebar', name: 'Versioned' })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  await expect(el('board-title'), 'The app opens on the board.').toBeVisible({ timeout: 20_000 })
  refreshPlugins(playhouse)
  await clickPluginAction(app, 'Versioned \u2014 Main sidebar', 'Edit\u2026')
  const preview = el('plugin-creation-preview')
  await expect(preview).toBeVisible({ timeout: 15_000 })
  const publish = el('plugin-publish-button')
  const discard = el('plugin-discard-changes-button')
  async function expectPublishable(publishable: boolean, message: string) {
    await expect.poll(async () => (await publish.count()) > 0 && (await publish.isEnabled()) === publishable && ((await discard.count()) > 0) === publishable,
      { timeout: 10_000, message }).toBe(true)
  }
  const placementShows = (text: string, message?: string) =>
    expect.poll(() => previewPlacement(page), { timeout: 10_000, message }).toBe(text)
  // An unchanged draft can't be published and has nothing to discard.
  await expectPublishable(false, 'Publish is disabled and Discard changes hidden while the draft matches the plugin.')
  await attachScreenshot(page, VERSIONS, 'Plugin editor without changes: Publish disabled, no Discard changes')
  await attachElementScreenshot(preview, VERSIONS, 'Plugin controls without changes')
  const draft = join(draftsFolder(playhouse), 'versioned', 'index.js')
  const installed = join(pluginsFolder(playhouse), 'versioned', 'index.js')
  const original = readFileSync(draft, 'utf8')
  const changed = original.replace('props.plugin.placement', '"draft change"')
  writeFileSync(draft, changed)
  await placementShows('draft change')
  expect(readFileSync(installed, 'utf8')).toBe(original)
  await expectPublishable(true, 'A changed draft can be published or discarded.')
  await attachScreenshot(page, VERSIONS, 'Plugin draft preview')
  await attachElementScreenshot(preview, VERSIONS, 'Plugin draft controls')
  await el('back-to-board-button').click()
  const saved = alertNamed(page, 'Draft saved')
  await expect(saved.getByRole('button', { name: 'OK' })).toBeVisible({ timeout: 5_000 })
  await attachScreenshot(page, VERSIONS, 'Plugin draft saved notice')
  await saved.getByRole('button', { name: 'OK' }).click()
  await clickPluginAction(app, 'Versioned \u2014 Main sidebar', 'Edit\u2026')
  await expect(preview).toBeVisible({ timeout: 10_000 })
  await placementShows('draft change')
  await expectPublishable(true, 'The reopened draft still has changes.')
  await publish.click()
  await expect(el('plugin-version-label')).toHaveText('Version 1', { timeout: 10_000 })
  await expect.poll(() => read(installed), { timeout: 10_000 }).toBe(changed)
  await expectPublishable(false, 'After publishing, there is nothing left to publish or discard.')
  await attachScreenshot(page, VERSIONS, 'Plugin published: Publish disabled again')
  await attachElementScreenshot(preview, VERSIONS, 'Plugin controls after publishing')
  await page.keyboard.press('ControlOrMeta+s')
  await page.waitForTimeout(2_000)
  await expect(page.getByRole('alertdialog'), 'Command-S on a disabled Publish does nothing.').toHaveCount(0)
  await expect(el('plugin-version-label'), 'Command-S without changes publishes nothing.').toHaveText('Version 1')
  const unchanged = playhouse.cli('plugin', 'versions', '--id', 'versioned')
  expect(unchanged.versions).toEqual([0])
  expect(unchanged.hasChanges).toBe(false)
  writeFileSync(draft, original)
  await placementShows('mainSidebar')
  await expectPublishable(true, 'Editing the published plugin shows Discard changes again.')
  await discard.click()
  const confirmDiscard = alertNamed(page, 'Discard changes?')
  await expect(confirmDiscard.getByText('The preview will be reset to the published plugin.'), "A saved plugin's discard only resets its draft.").toBeVisible({ timeout: 5_000 })
  await confirmDiscard.getByRole('button', { name: 'Discard' }).click()
  await expect.poll(() => read(draft), { timeout: 10_000 }).toBe(changed)
  await expectPublishable(false, 'Discarding leaves no unpublished changes.')
  await placementShows('draft change')
  writeFileSync(draft, 'invalid javascript !')
  await expectPublishable(true, 'An invalid draft is still a change.')
  await publish.click()
  const operation = alertNamed(page, 'Plugin operation')
  await expect(operation.getByRole('button', { name: 'OK' })).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, VERSIONS, 'Plugin invalid draft error')
  await operation.getByRole('button', { name: 'OK' }).click()
  await discard.click()
  await alertNamed(page, 'Discard changes?').getByRole('button', { name: 'Discard' }).click()
  await expect.poll(() => read(draft), { timeout: 10_000 }).toBe(changed)
  const unsaved = original.replace('props.plugin.placement', '"unsaved draft"')
  writeFileSync(draft, unsaved)
  await placementShows('unsaved draft')
  await el('plugin-restore-version-menu').click()
  const oldVersion = page.getByRole('menuitem', { name: 'Version 0', exact: true })
  await expect(oldVersion).toBeVisible({ timeout: 5_000 })
  // assertMenuRowsUnique: each saved version is one row, with no separator.
  const rows = await page.getByRole('menuitem').allInnerTexts()
  expect(rows.map(row => row.trim()), 'The version history lists each saved version once.').toEqual(['Version 0'])
  await expect(page.getByRole('menu').getByRole('separator')).toHaveCount(0)
  await attachElementScreenshot(oldVersion, VERSIONS, 'Plugin version history item')
  await oldVersion.click()
  await expect.poll(() => read(installed), { timeout: 10_000 }).toBe(original)
  expect(readFileSync(draft, 'utf8'), 'Restore preserves the dirty draft.').toBe(unsaved)
  await placementShows('unsaved draft')
  await expectPublishable(true, 'The draft kept through a restore still differs from the restored plugin.')
  await discard.click()
  await alertNamed(page, 'Discard changes?').getByRole('button', { name: 'Discard' }).click()
  await expect(el('plugin-version-label')).toHaveText('Version 2', { timeout: 10_000 })
  await placementShows('mainSidebar')
  await attachScreenshot(page, VERSIONS, 'Plugin restored version')
  writeFileSync(draft, changed)
  const draftDirectory = draftsFolder(playhouse)
  chmodSync(draftDirectory, 0o500)
  try {
    await expectPublishable(true, 'The changed draft can be published.')
    await publish.click()
    await expect(alertNamed(page, 'Plugin operation')
      .getByText('The plugin was published, but the draft could not be refreshed. Your existing draft was preserved.')).toBeVisible({ timeout: 10_000 })
    await attachScreenshot(page, VERSIONS, 'Plugin published with draft refresh warning')
    expect(readFileSync(draft, 'utf8')).toBe(changed)
    const manifest = JSON.parse(readFileSync(join(pluginsFolder(playhouse), 'versioned', 'plugin.json'), 'utf8'))
    expect(manifest.version).toBe(3)
    await alertNamed(page, 'Plugin operation').getByRole('button', { name: 'OK' }).click()
  } finally {
    chmodSync(draftDirectory, 0o700)
  }
})

const UNSAVED = 'test_plugin_unsaved_discard_removes_plugin_and_menu_lists_it'
// case-contract: test_plugin_unsaved_discard_removes_plugin_and_menu_lists_it | A plugin that was never saved is discarded entirely: `plugin discard --id` on a new authoring session, before any prompt and after a turn wrote its draft, removes its draft folder and its editor conversation, so `plugin sessions` no longer lists it, `plugin edit --id` is not_found, and the plugins revision is bumped; `plugin delete --id` removes an unsaved plugin the same way. Discarding or deleting an unknown id is not_found, a saved plugin's discard still only resets its draft and keeps its editor, and when its draft can't be removed an unsaved plugin keeps its editor conversation for a retry. In the window, the Plugins menu lists each unsaved plugin as its own submenu labeled with its name, placement and (Unsaved), offering Edit and Delete, with no Edit item at the menu's root. Discard changes in an unsaved plugin's editor, shown even before it has a draft, asks to discard the plugin, then closes the editor and removes the plugin from the menu; Delete in its submenu, after confirming, removes another one the same way.
test('test_plugin_unsaved_discard_removes_plugin_and_menu_lists_it', async ({ playhouse }) => {
  test.setTimeout(180_000)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  await expect(el('board-title'), 'The app opens on the board.').toBeVisible({ timeout: 20_000 })
  const sessions = () => pluginSessions(playhouse).map(session => session.authoredPluginID)
  const drafts = draftsFolder(playhouse)
  playhouse.cli('plugin', 'mode', '--on')
  const placeholder = el('plugin-add-here-mainSidebar')
  await expect(placeholder).toBeVisible({ timeout: 15_000 })
  await placeholder.click()
  await expect(el('plugin-creation-name')).toBeVisible({ timeout: 10_000 })
  await el('plugin-creation-name').click()
  await page.keyboard.type('Blamos')
  await el('plugin-creation-continue').click()
  await expect(el('plugin-creation-start')).toBeVisible({ timeout: 5_000 })
  await el('plugin-creation-start').click()
  const preview = el('plugin-creation-preview')
  await expect(preview).toBeVisible({ timeout: 15_000 })
  const emptyPreview = preview.getByText('Your plugin preview will appear here')
  await expect(emptyPreview, 'A plugin with no draft shows the empty-preview prompt.').toBeVisible({ timeout: 10_000 })
  const middle = async (locator: Locator) => { const frame = (await locator.boundingBox())!; return frame.x + frame.width / 2 }
  expect(Math.abs(await middle(emptyPreview) - await middle(preview)), 'The empty-preview prompt is centered across the preview, not pushed to its leading edge.').toBeLessThan(4)
  await attachScreenshot(page, UNSAVED, 'Empty plugin preview prompt centered')
  const blamosID = sessions()[0]
  expect(blamosID).toBeTruthy()

  // The unsaved plugin is its own submenu, never a root Edit item.
  const row = await expectPluginRow(app, 'Blamos \u2014 Main sidebar (Unsaved)', 'The unsaved plugin has its own row in the Plugins menu.', 10_000)
  const root = await pluginsMenu(app)
  expect(root.some(entry => entry.label === 'Edit Blamos\u2026'), "No Edit item sits at the menu's root.").toBe(false)
  expect(root.some(entry => entry.label === 'Edit\u2026'), "Edit is only inside a plugin's submenu.").toBe(false)
  const edit = row.submenu?.find(entry => entry.label === 'Edit\u2026')
  expect(edit?.enabled, 'The submenu offers Edit.').toBe(true)
  expect(row.submenu?.find(entry => entry.label === 'Delete\u2026')?.enabled, 'The submenu offers Delete.').toBe(true)
  await expect(el('plugin-discard-changes-button'), 'Discard changes shows for a plugin that was never saved.').toBeVisible({ timeout: 5_000 })

  // Discarding an unsaved plugin removes its draft and conversation and closes its editor.
  const blamosDraft = join(drafts, blamosID)
  mkdirSync(blamosDraft, { recursive: true })
  writeFileSync(join(blamosDraft, 'index.js'), 'draft')
  expect(existsSync(join(blamosDraft, 'index.js'))).toBe(true)
  await el('plugin-discard-changes-button').click()
  const confirmation = alertNamed(page, 'Discard plugin?')
  await expect(confirmation).toBeVisible({ timeout: 5_000 })
  await expect(confirmation.getByRole('button', { name: 'Discard' }), 'No menu covers the confirmation.').toBeVisible()
  await expect(confirmation.getByText('This plugin was never saved. Its draft and this conversation will be deleted.')).toBeVisible()
  await attachScreenshot(page, UNSAVED, 'Discard unsaved plugin confirmation')
  await confirmation.getByRole('button', { name: 'Discard' }).click()
  await expect(preview, 'The editor closes.').toHaveCount(0, { timeout: 10_000 })
  await expect.poll(() => sessions().includes(blamosID), { timeout: 10_000, message: 'Its editor conversation is deleted.' }).toBe(false)
  expect(existsSync(blamosDraft)).toBe(false)
  expect(existsSync(join(pluginsFolder(playhouse), blamosID))).toBe(false)
  await attachScreenshot(page, UNSAVED, 'Editor closed after discarding')
  expect(await pluginRow(app, 'Reload Plugins')).toBeTruthy()
  await expectNoPluginRow(app, 'Blamos \u2014 Main sidebar (Unsaved)', 'The discarded plugin leaves the menu.', 10_000)

  // Delete in an unsaved plugin's submenu removes it the same way.
  const second = playhouse.cli('plugin', 'author', '--placement', 'mainSidebar', '--name', 'Second', '--presentation', 'popover').task
  const secondID: string = second.authoredPluginID
  expect(secondID).toBeTruthy()
  mkdirSync(join(drafts, secondID), { recursive: true })
  writeFileSync(join(drafts, secondID, 'index.js'), 'draft')
  await clickPluginAction(app, 'Second \u2014 Main sidebar (Unsaved)', 'Delete\u2026')
  const deletion = alertNamed(page, 'Delete the plugin Second?')
  await expect(deletion.getByText('It was never saved. Its draft and editor conversation are removed.')).toBeVisible({ timeout: 5_000 })
  await deletion.getByRole('button', { name: 'Delete' }).click()
  await expect.poll(() => sessions().includes(secondID), { timeout: 10_000 }).toBe(false)
  expect(existsSync(join(drafts, secondID))).toBe(false)
  expect(await pluginRow(app, 'Reload Plugins')).toBeTruthy()
  await expectNoPluginRow(app, 'Second \u2014 Main sidebar (Unsaved)', 'The deleted plugin leaves the menu.', 10_000)
})

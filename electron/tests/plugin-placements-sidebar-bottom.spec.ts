import type { ElectronApplication, Page } from '@playwright/test'
import { alertNamed, attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test, type Playhouse } from './support/playhouse'
import { pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { box, pluginRecords, sidebarSectionSource, sleep, waitForStableFrame } from './support/pluginServices'

/**
 * The board sidebar's bottom (PlayhouseUITests+Cases32): section plugins under collapsible
 * headers, their props.agents from the daemon's plugin context, app.launched once per launch, and
 * ui.confirm and ui.openURL answered by the board. Neither agent CLI is installed (the profile's
 * provider executables are `none`), so the built-in Agents info section is not there and no
 * provider takes part.
 */

async function open(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  return { app, page }
}

const CASE = 'test_plugin_sidebar_bottom_sections_and_agents_context'
// case-contract: test_plugin_sidebar_bottom_sections_and_agents_context | The board sidebar's bottom is the mainSidebarBottom placement, whose plugins always use the section presentation: a manifest or an authoring request with any other presentation there, or with section anywhere else, is invalid with an error naming the rule. A section plugin gets `props.agents` with the last-known agent usage report (the same providers `usage get` reports, each with whether its CLI is installed) and `runningTasks`, each provider's count of In Progress tasks, which counts a running Codex turn. The app.launched event reaches a plugin once per launch, and the first listener a plugin adds after it was emitted still hears it once; a later listener does not. ui.confirm and ui.openURL are host calls: confirm is answered only by the board (unavailable at the conversation sidebar; in `plugin render` it resolves null), and openURL accepts only http and https URLs (anything else is invalid_argument). In the window, sections stack at the bottom of the sidebar, each under a collapsible header with the plugin's name, open by default: collapsed, they sit one above the other at the bottom, and expanding the lower one grows it upward and pushes the upper one up. A section's collapsed state is its plugin state `collapsed` and survives a relaunch. The section's plugin hears app.launched, reads both providers' running counts, gets true from ui.confirm when the user confirms the board's dialog (showing its title, message and confirm button) and false when they cancel, opens http URLs and is refused other URLs, and the built-in Agents info section is not shown when no agent CLI is installed. Authoring a plugin there starts it as a section without asking how it opens: `plugin author --placement mainSidebarBottom` with a name and the section presentation records both and the placement, and in the window Add Plugin mode shows an Add here button below the sections whose setup goes from the name straight to the editor, which says it opens as a collapsible section.
test('test_plugin_sidebar_bottom_sections_and_agents_context', async ({ playhouse }) => {
  writeInstalledPlugin(playhouse, 'section-a', sidebarSectionSource, { placement: 'mainSidebarBottom', presentation: 'section', name: 'Section A' })
  writeInstalledPlugin(playhouse, 'section-b', sidebarSectionSource, { placement: 'mainSidebarBottom', presentation: 'section', name: 'Section B' })
  writeInstalledPlugin(playhouse, 'bottom-popover', sidebarSectionSource, { placement: 'mainSidebarBottom', presentation: 'popover' })
  writeInstalledPlugin(playhouse, 'sidebar-section', sidebarSectionSource, { placement: 'mainSidebar', presentation: 'section' })
  let { app, page } = await open(playhouse)
  const el = (id: string) => page.getByTestId(id)
  const byID = Object.fromEntries(refreshPlugins(playhouse).map(plugin => [plugin.id, plugin as Record<string, any>]))
  expect(byID['section-a']?.valid, JSON.stringify(byID['section-a'])).toBe(true)
  expect(byID['section-b']?.presentation).toBe('section')
  expect(byID['bottom-popover']?.valid).toBe(false)
  expect((byID['bottom-popover']?.errors ?? []).some((error: string) => error.includes('always a collapsible section; its presentation must be "section"')),
    JSON.stringify(byID['bottom-popover']?.errors)).toBe(true)
  expect(byID['sidebar-section']?.valid).toBe(false)
  expect((byID['sidebar-section']?.errors ?? []).some((error: string) => error.includes('only at the Main sidebar bottom')), JSON.stringify(byID['sidebar-section']?.errors)).toBe(true)
  for (const [placement, presentation] of [['mainSidebarBottom', 'popover'], ['mainSidebar', 'section']]) {
    const failure = playhouse.cliFailure('plugin', 'author', '--placement', placement, '--name', 'Bottom', '--presentation', presentation)
    expect(failure.status).toBe(2)
    expect(failure.code).toBe('invalid_argument')
  }

  // Both sections are open by default, stacked at the sidebar's bottom.
  let headerA = el('plugin-section-section-a-toggle')
  let headerB = el('plugin-section-section-b-toggle')
  await expect(headerA, "Section A's header shows at the sidebar's bottom.").toBeVisible({ timeout: 15_000 })
  await expect(headerB).toBeVisible({ timeout: 5_000 })
  await expect(el('section-a-running'), 'A section is open by default.').toBeVisible({ timeout: 10_000 })
  await expect(el('section-b-running')).toBeVisible({ timeout: 5_000 })
  expect((await box(headerA)).y, 'Section A sits above Section B.').toBeLessThan((await box(headerB)).y)
  expect((await box(headerB)).y + (await box(headerB)).height, "A section's content is below its header.").toBeLessThan((await box(el('section-b-running'))).y + 1)
  expect((await box(el('section-a-running'))).y + (await box(el('section-a-running'))).height, "The upper section's content sits above the lower header.")
    .toBeLessThan((await box(headerB)).y + 1)
  await expect(el('plugin-section-bottom-popover'), 'An invalid plugin has no section.').toHaveCount(0)
  await expect(el('plugin-section-agents-info'), 'Agents info is not shown when no agent CLI is installed.').toHaveCount(0)

  // The plugin's context: launches, running agents, and the usage report.
  await expect.poll(() => pluginText(el('section-a-launches')), { timeout: 10_000, message: 'The section hears app.launched once.' }).toBe('launches 1, late 0')
  expect(await pluginText(el('section-b-launches'))).toBe('launches 1, late 0')
  expect(await pluginText(el('section-a-running')), "Both providers' running counts are listed.").toBe('claude 0, codex 0')
  const usage = playhouse.cli<{ providers: { provider: string; installed: boolean }[] }>('usage', 'get')
  const expectedUsage = (usage.providers ?? []).map(entry => `${entry.provider} ${entry.installed ? 'installed' : 'missing'}`).join(', ')
  await expect.poll(() => pluginText(el('section-a-usage')), { timeout: 15_000, message: 'props.agents.usage is the usage report.' }).toBe(expectedUsage)
  await el('section-a-listen').click()
  await sleep(2_000)
  expect(await pluginText(el('section-a-launches')), 'A launch that was heard is not heard again.').toBe('launches 1, late 0')
  await attachScreenshot(page, CASE, 'Sidebar bottom: two open sections stacked above each other')
  await attachElementScreenshot(el('plugin-section-section-a'), CASE, 'Sidebar bottom: Section A open')

  // ui.confirm asks with the board's dialog; ui.openURL opens only web pages.
  await el('section-a-confirm').click()
  const sheet = alertNamed(page, 'Run section-a?')
  await expect(sheet, 'ui.confirm asks with a dialog.').toBeVisible({ timeout: 10_000 })
  await expect(sheet.getByText('Run section-a?', { exact: true }), 'The dialog shows the title.').toBeVisible()
  await expect(sheet.getByText('Asked from the sidebar bottom.', { exact: true }), 'The dialog shows the message.').toBeVisible()
  await expect(sheet.getByRole('button', { name: 'Run It', exact: true }), 'The dialog shows the confirm button.').toBeVisible()
  await attachScreenshot(page, CASE, "Sidebar bottom: a section's ui.confirm dialog")
  await sheet.getByRole('button', { name: 'Run It', exact: true }).click()
  await expect(sheet).toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(el('section-a-result')), { timeout: 5_000, message: 'Confirming answers true.' }).toBe('confirm: true')
  await el('section-a-confirm').click()
  await expect(sheet).toBeVisible({ timeout: 10_000 })
  await sheet.getByRole('button', { name: 'Cancel', exact: true }).click()
  await expect(sheet).toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(el('section-a-result')), { timeout: 5_000, message: 'Cancelling answers false.' }).toBe('confirm: false')
  await el('section-a-open').click()
  await expect.poll(() => pluginText(el('section-a-result')), { timeout: 5_000, message: 'An https URL opens.' }).toBe('open: null')
  await el('section-a-open-file').click()
  await expect.poll(() => pluginText(el('section-a-result')), { timeout: 5_000, message: 'A file URL is refused.' }).toBe('open-file: invalid_argument')

  // Collapsed, they sit one above the other at the bottom.
  await page.bringToFront()
  await headerA.click()
  await expect(el('section-a-running'), "Collapsing hides Section A's content.").toBeHidden({ timeout: 5_000 })
  await headerB.click()
  await expect(el('section-b-running')).toBeHidden({ timeout: 5_000 })
  await waitForStableFrame(headerB, 'The collapsed sections settle.')
  const frameA = await box(headerA), frameB = await box(headerB)
  expect(Math.abs(frameA.y + frameA.height - frameB.y), "Collapsed, Section A's header sits right above Section B's.").toBeLessThan(24)
  const sidebar = await box(el('kanban-sidebar'))
  expect(sidebar.y + sidebar.height - (frameB.y + frameB.height), "The collapsed sections sit at the sidebar's bottom.").toBeLessThan(60)
  const collapsedA = frameA, collapsedB = frameB
  await attachScreenshot(page, CASE, 'Sidebar bottom: both sections collapsed at the bottom')
  await expect.poll(() => {
    const records = pluginRecords(playhouse)
    return ['section-a', 'section-b'].every(id => records[id]?.state?.collapsed === true)
  }, { timeout: 10_000, message: "Each section's collapsed state is its plugin state." }).toBe(true)

  // Expanding the lower one grows it upward and pushes the upper one up.
  await headerB.click()
  await expect(el('section-b-running'), "Expanding shows Section B's content.").toBeVisible({ timeout: 5_000 })
  await waitForStableFrame(headerB, 'Section B finishes growing.')
  expect((await box(headerB)).y, "Section B's header moves up as it grows.").toBeLessThan(collapsedB.y - 40)
  expect((await box(headerA)).y, 'Section A is pushed up.').toBeLessThan(collapsedA.y - 40)
  expect((await box(el('section-b-running'))).y, "The lower section's content is below its header.").toBeGreaterThan((await box(headerB)).y + (await box(headerB)).height - 1)
  await expect(el('section-a-running'), 'Section A stays collapsed.').toBeHidden()
  await attachScreenshot(page, CASE, 'Sidebar bottom: the lower section expanded pushes the upper one up')

  // The collapsed state survives a relaunch, and the next launch is heard again.
  await expect.poll(() => pluginRecords(playhouse)['section-b']?.state?.collapsed, { timeout: 10_000 }).toBe(false)
  await app.close()
  ;({ app, page } = await open(playhouse))
  headerA = el('plugin-section-section-a-toggle')
  headerB = el('plugin-section-section-b-toggle')
  await expect(el('section-b-running'), 'Section B is still open after a relaunch.').toBeVisible({ timeout: 15_000 })
  await expect(headerA).toBeVisible({ timeout: 5_000 })
  await expect(el('section-a-running'), 'Section A is still collapsed after a relaunch.').toBeHidden()
  await expect.poll(() => pluginText(el('section-b-launches')), { timeout: 10_000, message: 'The new launch is heard once.' }).toBe('launches 1, late 0')
  await attachScreenshot(page, CASE, 'Sidebar bottom: sections keep their collapsed state after a relaunch')

  // Authoring there starts it as a section: Add Plugin mode's placeholder sits below the sections.
  playhouse.cli('plugin', 'mode', '--on')
  const placeholder = el('plugin-add-here-mainSidebarBottom')
  await expect(placeholder, "Add Plugin mode shows the sidebar bottom's placeholder.").toBeVisible({ timeout: 10_000 })
  expect((await box(placeholder)).y, 'The placeholder sits below the sections.').toBeGreaterThanOrEqual((await box(headerB)).y + (await box(headerB)).height - 1)
  await attachScreenshot(page, CASE, 'Sidebar bottom: Add here below the sections')
  await placeholder.click()
  const name = el('plugin-creation-name')
  await expect(name).toBeVisible({ timeout: 10_000 })
  await name.click()
  await page.keyboard.type('Usage')
  await el('plugin-creation-continue').click()
  await expect(el('plugin-creation-preview'), 'Continue opens the editor at once.').toBeVisible({ timeout: 15_000 })
  await expect(el('plugin-creation-presentation'), 'A section never asks how it opens.').toHaveCount(0)
  await expect(el('plugin-detail-placement'), "The editor's empty state lists the new plugin's details.").toBeVisible({ timeout: 15_000 })
  await expect(el('plugin-detail-placement')).toHaveAttribute('aria-label', 'Placement: Main sidebar bottom')
  await expect(el('plugin-detail-presentation')).toHaveAttribute('aria-label', 'Opens as: Collapsible section')
  const sessions = playhouse.cli<{ sessions: Record<string, any>[] }>('plugin', 'sessions').sessions
  const usageSession = sessions.find(session => session.title === 'Usage')
  expect(usageSession, JSON.stringify(sessions)).toBeTruthy()
  expect(usageSession!.pluginPlacement).toBe('mainSidebarBottom')
  expect(usageSession!.pluginAuthoringPresentation).toBe('section')
  await attachElementScreenshot(el('plugin-details'), CASE, 'Sidebar bottom: a new plugin there opens as a collapsible section')
})

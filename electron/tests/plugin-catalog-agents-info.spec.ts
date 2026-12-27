import type { Locator } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { lastCommit, openCatalog, selectExample } from './support/catalog'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's Agents Info example (PlayhouseUITests+Cases30): AgentsInfo.js running live
 * beside the board sidebar's Agents info blocks (agents/model.ts agentsInfoTree) built from the
 * same sample, under the section's Disclosure title.
 */

const box = async (locator: Locator) => (await locator.boundingBox())!
/** accessibleLabelOrValue: an element's label, else its value, else what it shows. */
const readable = async (locator: Locator) =>
  (await locator.getAttribute('aria-label')) ?? (await locator.getAttribute('data-accessibility-value')) ?? (await locator.innerText()).replace(/\s+/g, ' ').trim()

const CASE = 'test_plugin_agents_info_renders_from_atoms_like_native'
// case-contract: test_plugin_agents_info_renders_from_atoms_like_native | The Plugin Catalog's Agents Info page shows the Agents info section composed in JavaScript from atoms beside the native SwiftUI section the board uses, built from the same atoms and sample data: both show the Agents info title button (Expanded), a Claude block above a Codex block with the same account and plan rows, window rows (label, percent, usage bar and reset time), Codex's credits, its Near limit status and the updated hints, each at the same size in both, and the JavaScript tree uses only atoms (Disclosure, Panel, Meter, Stack, Text, Icon, Button, Spacer) with the board section's identifiers. Collapsing is the Disclosure atom's own: clicking the JavaScript title runs onToggle, whose state change is one commit that updates only the Disclosure's props and the readout (Last: collapse) while the blocks stay in the tree, the JavaScript blocks go away and its title reads Collapsed while the native section stays open, the native title collapses its own section to the same size, and expanding brings the blocks back (Last: expand). Signing Claude out in the JavaScript example replaces its window rows with a Log in button the same size as the native one, whose onPress runs in JavaScript (Last: login claude) and brings the rows back, and Codex's switch-account button runs its JavaScript handler with its provider (Last: switch codex) without re-rendering any block.
test('test_plugin_agents_info_renders_from_atoms_like_native', async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-agents-info'), 'Plugins ▸ Plugin Catalog lists the Agents Info example.').toBeVisible()
  await selectExample(catalog, 'agents-info')
  const jsSide = catalog.getByTestId('plugin-catalog-js-agents-info')
  const nativeSide = catalog.getByTestId('plugin-catalog-native-agents-info')
  await expect(jsSide, 'The page shows the JavaScript Agents info section.').toBeVisible()
  await expect(nativeSide, 'The page shows the native Agents info section.').toBeVisible()
  await expect(catalog.getByTestId('plugin-error'), 'The JavaScript section renders without errors.').toHaveCount(0)

  const js = (id: string) => jsSide.getByTestId(id)
  const native = (id: string) => nativeSide.getByTestId(id)
  const pair = (suffix: string) => ({ js: js(`agents-info${suffix}`), native: native(`native-agents-info${suffix}`) })
  async function assertSameSize(suffix: string) {
    const { js, native } = pair(suffix)
    await expect(js, `The JavaScript section has agents-info${suffix}.`).toBeVisible({ timeout: 10_000 })
    await expect(native, `The native section has agents-info${suffix}.`).toBeVisible({ timeout: 10_000 })
    const [a, b] = [await box(js), await box(native)]
    expect(Math.abs(a.width - b.width), `agents-info${suffix} has the same width in both.`).toBeLessThanOrEqual(1)
    expect(Math.abs(a.height - b.height), `agents-info${suffix} has the same height in both.`).toBeLessThanOrEqual(1)
  }
  for (const suffix of ['', '-toggle', '-claude', '-codex', '-claude-account', '-codex-account', '-switch-claude', '-switch-codex',
    '-claude-window-five_hour', '-claude-window-seven_day', '-codex-window-overage', '-codex-credits', '-codex-status', '-claude-updated', '-codex-updated']) {
    await assertSameSize(suffix)
  }
  const jsToggle = pair('-toggle').js, nativeToggle = pair('-toggle').native
  await expect(jsToggle, 'The section is open by default.').toHaveAttribute('data-accessibility-value', 'Expanded')
  await expect(nativeToggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  const [claude, codex] = [await box(pair('-claude').js), await box(pair('-codex').js)]
  expect(claude.y + claude.height, "Claude's block sits above Codex's.").toBeLessThanOrEqual(codex.y)
  for (const side of [pair('').js, pair('').native]) {
    await expect(side.getByRole('button', { name: 'Agents info' }), 'The title reads Agents info.').toBeVisible()
  }
  for (const suffix of ['-claude-account', '-codex-status', '-codex-credits', '-claude-updated']) {
    expect(await pluginText(pair(suffix).js), 'Both show the same text.').toBe(await pluginText(pair(suffix).native))
  }
  expect(await pluginText(pair('-claude-account').js), 'The account and plan share the row below the name.').toBe('claude@example.com Team')
  expect(await pluginText(pair('-codex-status').js)).toBe('Near limit')
  expect(await pluginText(pair('-codex-credits').js)).toBe('Credits available')
  const fiveHour = await readable(pair('-claude-window-five_hour').js)
  expect(fiveHour.includes('5h') && fiveHour.includes('5%') && fiveHour.includes('Resets in 3h 24m'), `A window row reads as one element: ${fiveHour}`).toBe(true)
  expect(await readable(pair('-claude-window-five_hour').native), 'Both window rows read the same.').toBe(fiveHour)
  await attachScreenshot(catalog, CASE, 'Agents info: JavaScript beside native')

  // Collapsing is the Disclosure atom's own; each side keeps its own state.
  const commit = lastCommit(jsSide)
  const expandedHeight = (await box(pair('').js)).height
  await jsToggle.click()
  await expect(js('agents-info-claude'), 'Collapsing hides the JavaScript blocks.').toBeHidden({ timeout: 5_000 })
  await expect(js('agents-info-codex')).toBeHidden()
  await expect(jsToggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await expect.poll(async () => (await box(pair('').js)).height, { message: 'The collapsed section is only its title.' }).toBeLessThan(expandedHeight)
  await expect(pair('-claude').native, 'The native section stays open.').toBeVisible()
  await expect(nativeToggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000, message: 'The title ran onToggle.' }).toBe('Last: collapse')
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: "Collapsing changed only the Disclosure's props and the readout." })
    .toMatch(/^Commit 2: update, text → nodes /)
  await attachScreenshot(catalog, CASE, 'Agents info: JavaScript section collapsed, native open')
  await nativeToggle.click()
  await expect(native('native-agents-info-claude'), 'The native title collapses its own section.').toBeHidden({ timeout: 5_000 })
  await expect(nativeToggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  await assertSameSize('')
  await attachScreenshot(catalog, CASE, 'Agents info: both sections collapsed')
  await jsToggle.click()
  await nativeToggle.click()
  await expect(js('agents-info-claude'), 'Expanding brings the JavaScript blocks back.').toBeVisible({ timeout: 5_000 })
  await expect(native('native-agents-info-claude'), 'Expanding brings the native blocks back.').toBeVisible({ timeout: 5_000 })
  await expect(jsToggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000 }).toBe('Last: expand')
  await expect.poll(() => pluginText(commit), { timeout: 5_000 }).toMatch(/^Commit 3: update, text → nodes /)
  await expect.poll(async () => Math.abs((await box(pair('').js)).height - expandedHeight), { message: 'Expanded again, the section is its full height.' }).toBeLessThanOrEqual(1)

  // A signed-out agent shows Log in instead of its usage.
  await js('js-toggle-signed-out').click()
  await native('native-toggle-signed-out').click()
  await expect(js('agents-info-login-claude'), 'A signed-out Claude shows Log in.').toBeVisible({ timeout: 5_000 })
  await expect(native('native-agents-info-login-claude')).toBeVisible({ timeout: 5_000 })
  await expect(js('agents-info-claude-window-five_hour'), 'A signed-out agent shows no usage.').toHaveCount(0)
  await assertSameSize('-login-claude')
  await assertSameSize('-claude')
  await attachScreenshot(catalog, CASE, 'Agents info: Claude signed out in both')
  await js('agents-info-login-claude').click()
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000, message: 'Log in ran its JavaScript handler.' }).toBe('Last: login claude')
  await expect(js('agents-info-claude-window-five_hour'), "Logged in again, Claude's usage is back.").toBeVisible({ timeout: 5_000 })
  await expect(js('agents-info-login-claude')).toHaveCount(0)
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: 'Log in is one commit.' }).toMatch(/^Commit 5: /)
  await attachScreenshot(catalog, CASE, 'Agents info: Claude logged in again in JavaScript')

  await pair('-switch-codex').js.click()
  await expect.poll(() => pluginText(js('js-last-action')), { timeout: 5_000, message: 'The switch-account button ran its JavaScript handler with its provider.' })
    .toBe('Last: switch codex')
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: 'Switching changed only the readout.' }).toMatch(/^Commit 6: text → node /)
  expect(await pluginText(native('native-last-action')), 'The native section keeps its own state.').toBe('Last: expand')
})

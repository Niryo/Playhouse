import type { Locator } from '@playwright/test'
import { attachScreenshot } from './support/board'
import { lastCommit, openCatalog, selectExample } from './support/catalog'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'
import { expectHoverEmphasis } from './support/usage'

/**
 * The Plugin Catalog's Token Stats example (PlayhouseUITests+Cases31): TokenStats.js running live
 * above the board's Token Stats modal content (usage/tokenStats.ts) built from the same sample,
 * each opened by the task item's token counter and keeping its own section.
 */

const box = async (locator: Locator) => (await locator.boundingBox())!

const CASE = 'test_plugin_token_stats_renders_from_atoms_like_native'
// case-contract: test_plugin_token_stats_renders_from_atoms_like_native | The Plugin Catalog's Token Stats page shows the Token Stats modal composed in JavaScript from atoms above the native SwiftUI modal the board presents, built from the same atoms and sample data, each opened by the task item's token counter (the same overhanging Button atom, labelled with its description and hinted Open Token Stats). Both show the title and the task's title, the View raw input… button, a section bar of Overview, Wasters, Tools & MCP and Overhead with Overview selected, the call headlines (Final transcript size, Total sent (incl. subagents), Excluding cache reads (incl. subagents)), the main-agent and subagent split, the call and output lines, the total, the four buckets, the context compaction and resume cache miss lines, the per-tool rollup and the per-turn rows, each at the same size in both, and the JavaScript tree uses only atoms (Panel, Stack, Text, Label, Button, Spacer, ChoiceBar, Divider, Scroll, Meter) with the board modal's identifiers. Choosing Wasters in the JavaScript section bar runs onChange with its value (Last: section wasters) and shows the largest items, each with a 72-point share bar, its kind, the removed-by-compaction flag, its request count and a small Show button, then the repeated result and the cache miss, while the native modal stays on Overview until its own bar moves it, after which both show the same rows at the same size. Show runs its JavaScript handler with the item's raw input target (Last: raw input claude #14) and View raw input… with the final transcript (Last: raw input final transcript), without re-rendering any row. Tools & MCP lists each tool's bar, calls and total and the MCP server, and Overhead lists what every request carries and each agent. The overview scrolls within at most 320 points and each map section within a fixed 420. Done closes the JavaScript modal (Last: done) and leaves the native one open, and the counter opens it again (Last: open). The section bar raises no onPress, so pressing it is refused as invalid_argument.
test('test_plugin_token_stats_renders_from_atoms_like_native', async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-token-stats'), 'Plugins ▸ Plugin Catalog lists the Token Stats example.').toBeVisible()
  await selectExample(catalog, 'token-stats')
  const jsSide = catalog.getByTestId('plugin-catalog-js-token-stats')
  const nativeSide = catalog.getByTestId('plugin-catalog-native-token-stats')
  await expect(jsSide, 'The page shows the JavaScript Token Stats modal.').toBeVisible()
  await expect(nativeSide, 'The page shows the native Token Stats modal.').toBeVisible()
  await expect(catalog.getByTestId('plugin-error'), 'The JavaScript modal renders without errors.').toHaveCount(0)

  const js = (id: string) => jsSide.getByTestId(id)
  const native = (id: string) => nativeSide.getByTestId(id)
  const pair = (suffix: string) => ({ js: js(`token-stats${suffix}`), native: native(`native-token-stats${suffix}`) })
  async function assertSameSize(a: Locator, b: Locator, name: string) {
    await expect(a, `The JavaScript modal has ${name}.`).toBeAttached({ timeout: 10_000 })
    await expect(b, `The native modal has ${name}.`).toBeAttached({ timeout: 10_000 })
    const [x, y] = [await box(a), await box(b)]
    expect(Math.abs(x.width - y.width), `${name} has the same width in both.`).toBeLessThanOrEqual(1)
    expect(Math.abs(x.height - y.height), `${name} has the same height in both.`).toBeLessThanOrEqual(1)
  }
  const sameSize = (suffix: string) => assertSameSize(pair(suffix).js, pair(suffix).native, `token-stats${suffix}`)
  /** The modals are 720 points wide, so the native one sits below and the page scrolls to reach either. */
  async function reveal(element: Locator) {
    await expect(element, `${element} should exist before scrolling to it.`).toBeAttached({ timeout: 10_000 })
    await element.scrollIntoViewIfNeeded()
    await expect(element, `${element} should be on screen after scrolling the catalog page.`).toBeInViewport()
    return element
  }
  const commit = lastCommit(jsSide)
  const lastAction = js('js-last-action')

  // The task item's token counter opens the modal: the same Button atom as on the card.
  const jsCounter = js('token-stats-counter'), nativeCounter = native('native-token-stats-counter')
  await assertSameSize(jsCounter, nativeCounter, 'the token counter')
  await expect(jsCounter, 'The counter is labelled with its description.').toHaveAttribute('aria-label', '3.7K tokens sent · 8 calls · 650 final transcript')
  await expect(nativeCounter).toHaveAttribute('aria-label', '3.7K tokens sent · 8 calls · 650 final transcript')
  expect((await box(jsCounter)).height, "The counter's hit area is taller than its small text.").toBeGreaterThanOrEqual(20)
  await expectHoverEmphasis(catalog, jsCounter)

  for (const suffix of ['-modal', '-title', '-task-title', '-raw-input-button', '-sections', '-section-overview', '-section-wasters', '-section-tools',
    '-section-overhead', '-final-transcript', '-total-sent', '-excluding-cache', '-excluding-cache-split', '-total-calls',
    '-output', '-total', '-compaction-0', '-resume-cache-miss-0', '-overview', '-tool-Bash', '-tool-Read', '-turn-turn-1', '-turn-turn-2']) {
    await sameSize(suffix)
  }
  await assertSameSize(js('close-token-stats-button'), native('close-native-token-stats-button'), 'Done')
  for (const [suffix, text] of [['-title', 'Token stats'], ['-task-title', 'Refactor the login flow'], ['-final-transcript', '650'], ['-total-sent', '3,680'],
    ['-excluding-cache', '1,710'], ['-excluding-cache-split', 'Excluding cache reads: 720 main agent · 990 subagents'],
    ['-total-calls', '8 model calls · 4 main, 4 across 2 subagents'], ['-output', 'Output 170'], ['-total', '3,200'],
    ['-compaction-0', 'Requested with /compact · 2,900 → 900 tokens'],
    ['-resume-cache-miss-0', 'Resume cache miss · Cache read 0 tokens · cache rewritten with 390 tokens']]) {
    expect(await pluginText(pair(suffix).js), `token-stats${suffix} reads ${text}.`).toBe(text)
    expect(await pluginText(pair(suffix).native), `native-token-stats${suffix} reads ${text}.`).toBe(text)
  }
  const selected = (option: Locator) => option.evaluate(node => node.getAttribute('aria-selected') === 'true' || node.getAttribute('aria-pressed') === 'true' ||
    node.getAttribute('aria-checked') === 'true')
  expect(await selected(pair('-section-overview').js), 'Token Stats opens on its Overview section.').toBe(true)
  expect(await selected(pair('-section-wasters').js)).toBe(false)
  await expect(pair('-raw-input-button').js, 'The sample has a token map, so its raw input opens.').toBeEnabled()
  const [jsModal, nativeModal] = [await box(pair('-modal').js), await box(pair('-modal').native)]
  expect(jsModal.y + jsModal.height, 'The JavaScript modal sits above the native one.').toBeLessThanOrEqual(nativeModal.y)
  expect(Math.abs(jsModal.width - 720), 'The modal is 720 points wide, as on the board.').toBeLessThanOrEqual(1)
  for (const side of [pair('-overview').js, pair('-overview').native]) {
    const height = (await box(side)).height
    expect(height, "The overview's rollups show in its scroll view.").toBeGreaterThan(80)
    expect(height, 'The overview scrolls within at most 320 points.').toBeLessThanOrEqual(321)
  }
  await attachScreenshot(catalog, CASE, 'Token Stats: JavaScript above native, both on Overview')

  // Each side keeps its own section; the ChoiceBar is controlled.
  await (await reveal(pair('-section-wasters').js)).click()
  await expect(js('token-stats-waster-0'), 'Choosing Wasters shows the largest items.').toBeAttached({ timeout: 5_000 })
  await expect(pair('-total').js, 'Wasters replaces the overview.').toHaveCount(0)
  await expect.poll(() => pluginText(lastAction), { timeout: 5_000, message: 'The section bar ran onChange with its value.' }).toBe('Last: section wasters')
  await expect.poll(async () => await selected(pair('-section-wasters').js) && !await selected(pair('-section-overview').js), { timeout: 5_000 }).toBe(true)
  await expect(pair('-total').native, 'The native modal stays on Overview.').toBeAttached()
  expect(await selected(pair('-section-overview').native)).toBe(true)
  expect(await pluginText(js('token-stats-waster-0-label'))).toBe('fixturelogs/query_logs')
  expect(await pluginText(js('token-stats-waster-0-removed'))).toBe('removed by compaction')
  expect(await pluginText(js('token-stats-waster-0-requests'))).toBe('×63')
  expect(await pluginText(js('token-stats-waster-0-tokens'))).toBe('18,000')
  await expect(js('token-stats-waster-1-removed'), "An item still in the final transcript isn't flagged.").toHaveCount(0)
  expect(await pluginText(js('token-stats-duplicate-0-copies'))).toBe('2 copies of 2,400')
  expect(await pluginText(js('token-stats-cache-miss-0-request'))).toBe('Request 34')
  await attachScreenshot(catalog, CASE, 'Token Stats: JavaScript on Wasters, native still on Overview')
  await (await reveal(pair('-section-wasters').native)).click()
  await expect(native('native-token-stats-waster-0'), 'The native section bar moves its own modal.').toBeAttached({ timeout: 5_000 })
  for (const side of [pair('-map').js, pair('-map').native]) {
    expect(Math.abs((await box(side)).height - 420), 'Each map section scrolls within a fixed 420 points.').toBeLessThanOrEqual(1)
  }
  for (const suffix of ['-map', '-waster-0', '-waster-1', '-waster-2', '-waster-0-label', '-waster-0-removed', '-waster-0-requests', '-waster-0-tokens',
    '-waster-0-show', '-duplicate-0', '-cache-miss-0']) {
    await sameSize(suffix)
  }
  await attachScreenshot(catalog, CASE, 'Token Stats: both on Wasters')

  // Show and View raw input… run their JavaScript handlers with their targets.
  await (await reveal(js('token-stats-waster-0-show'))).click()
  await expect.poll(() => pluginText(lastAction), { timeout: 5_000, message: "Show passes the item's raw input target." }).toBe('Last: raw input claude #14')
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: 'Show changed only the readout.' }).toMatch(/^Commit 3: text → node /)
  await (await reveal(pair('-raw-input-button').js)).click()
  await expect.poll(() => pluginText(lastAction), { timeout: 5_000, message: 'View raw input… opens the final transcript.' }).toBe('Last: raw input final transcript')

  await (await reveal(pair('-section-tools').js)).click()
  await expect(js('token-stats-measured-tool-Bash'), 'Tools & MCP lists each tool.').toBeAttached({ timeout: 5_000 })
  await (await reveal(pair('-section-tools').native)).click()
  for (const suffix of ['-measured-tool-fixturelogs/query_logs', '-measured-tool-Read', '-measured-tool-Bash', '-measured-tool-Read-calls', '-server-fixturelogs']) {
    await sameSize(suffix)
  }
  expect(await pluginText(js('token-stats-measured-tool-fixturelogs/query_logs-total'))).toBe('18,000')
  expect(await pluginText(js('token-stats-server-fixturelogs-detail'))).toBe('2 tools · 1 calls · definitions 1,200')
  await reveal(pair('-section-tools').js)
  await attachScreenshot(catalog, CASE, 'Token Stats: Tools & MCP')

  await (await reveal(pair('-section-overhead').js)).click()
  await expect(js('token-stats-overhead-0'), 'Overhead lists what every request carries.').toBeAttached({ timeout: 5_000 })
  await (await reveal(pair('-section-overhead').native)).click()
  for (const suffix of ['-overhead-0', '-overhead-1', '-overhead-2', '-agent-claude', '-agent-claude/fxw']) await sameSize(suffix)
  expect(await pluginText(js('token-stats-overhead-0-requests'))).toBe('× every request')
  expect(await pluginText(js('token-stats-agent-claude/fxw-sent'))).toBe('31,200')
  await reveal(pair('-section-overhead').js)
  await attachScreenshot(catalog, CASE, 'Token Stats: Overhead and agents')

  // Done closes the JavaScript modal; the counter opens it again.
  await (await reveal(js('close-token-stats-button'))).click()
  await expect(pair('-modal').js, 'Done closed the JavaScript modal.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(lastAction), { timeout: 5_000 }).toBe('Last: done')
  await expect(pair('-modal').native, 'The native modal stays open.').toBeAttached()
  await attachScreenshot(catalog, CASE, 'Token Stats: JavaScript modal closed by Done, native open')
  await (await reveal(jsCounter)).click()
  await expect(pair('-modal').js, 'The counter opened the modal again.').toBeAttached({ timeout: 5_000 })
  await expect.poll(() => pluginText(lastAction), { timeout: 5_000 }).toBe('Last: open')
  expect(await pluginText(native('native-last-action')), 'The native modal keeps its own state.').toBe('Last: section overhead')
  await attachScreenshot(catalog, CASE, 'Token Stats: the counter reopened the JavaScript modal')
})

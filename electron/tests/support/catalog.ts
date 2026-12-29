import AxeBuilder from '@axe-core/playwright'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { captureDirectory, expect, type Playhouse } from './playhouse'
import { captureScreen, chooseMenuItem, ownsMenuBar } from './screen'

/**
 * The Linux title bar's path to each menu bar command: Linux has no menu bar, so a person opens
 * the title bar's menu and picks the item there (or presses Settings).
 */
const titleBarPaths: Record<string, string[]> = {
  'highlight-native-atoms': ['debug-menu', 'debug-highlight-native-atoms'],
  settings: ['open-workspace-settings'],
  'plugin-catalog': ['plugins-menu', 'open-plugin-catalog']
}

/**
 * Picks a menu bar command by its menu item ID, as a person does: from the macOS menu bar, or
 * from the board window's title bar on Linux. A case that holds the app-focus lock uses the real
 * menu bar; the others, which run beside other apps, have the menu's own item clicked.
 */
export async function clickMenuItem(app: ElectronApplication, id: string) {
  if (process.platform === 'linux') {
    const board = app.windows().find(window => !window.url().endsWith('#catalog'))
    if (!board || !titleBarPaths[id]) throw Error(`No title bar path to ${id}`)
    for (const testID of titleBarPaths[id]) await board.getByTestId(testID).click()
    return
  }
  if (ownsMenuBar()) {
    const path = await app.evaluate(({ Menu }, itemID) => {
      const find = (items: Electron.MenuItem[], above: string[]): string[] | undefined => {
        for (const item of items) {
          if (item.id === itemID) return [...above, item.label]
          const found = item.submenu && find(item.submenu.items, [...above, item.label])
          if (found) return found
        }
        return undefined
      }
      return find(Menu.getApplicationMenu()?.items ?? [], [])
    }, id)
    if (!path) throw Error(`No menu item ${id}`)
    await chooseMenuItem(app, path)
    return
  }
  await app.evaluate(({ BrowserWindow, Menu }, itemID) => {
    const item = Menu.getApplicationMenu()?.getMenuItemById(itemID)
    if (!item) throw Error(`No menu item ${itemID}`)
    const window = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0]
    item.click(undefined, window, window?.webContents)
  }, id)
}

/** Whether the Debug ▸ Highlight Native Atoms item is checked. */
export async function highlightChecked(app: ElectronApplication) {
  return app.evaluate(({ Menu }) => Menu.getApplicationMenu()?.getMenuItemById('highlight-native-atoms')?.checked === true)
}

/** Whether the item gets the given check within 5 seconds: a press in the real menu bar reaches the app a moment later. */
export async function highlightSettles(app: ElectronApplication, checked: boolean) {
  for (const deadline = Date.now() + 5_000; Date.now() < deadline; await new Promise(resolve => setTimeout(resolve, 50)))
    if (await highlightChecked(app) === checked) return true
  return false
}

/** Plugins ▸ Plugin Catalog: opens (or focuses) the catalog window and returns its page. */
export async function openCatalog(app: ElectronApplication): Promise<Page> {
  const existing = app.windows().find(window => window.url().endsWith('#catalog'))
  if (existing) {
    await clickMenuItem(app, 'plugin-catalog')
    return existing
  }
  const [catalog] = await Promise.all([app.waitForEvent('window'), clickMenuItem(app, 'plugin-catalog')])
  catalog.on('pageerror', error => console.error(error))
  await expect(catalog.getByTestId('plugin-catalog-atom-Card')).toBeVisible({ timeout: 15_000 })
  return catalog
}

/** Selects an atom's catalog page and waits until it has rendered. */
export async function selectAtom(catalog: Page, atom: string) {
  await catalog.getByTestId(`plugin-catalog-atom-${atom}`).click()
  await expect(catalog.getByTestId('plugin-catalog-title')).toHaveText(atom)
  await expect(catalog.getByTestId('plugin-last-commit')).toBeVisible({ timeout: 10_000 })
}

/** Selects a composite example's page (plugin-catalog-<id>) and waits until its JavaScript side has rendered. */
export async function selectExample(catalog: Page, id: string) {
  await catalog.getByTestId(`plugin-catalog-${id}`).click()
  await expect(catalog.getByTestId(`plugin-catalog-js-${id}`)).toBeVisible({ timeout: 10_000 })
  await expect(catalog.getByTestId(`plugin-catalog-js-${id}`).getByTestId('plugin-last-commit')).toBeVisible({ timeout: 10_000 })
}

/** A catalog page's commit readout ("Commit 2: text → node 7"), within `scope`. */
export const lastCommit = (scope: Page | Locator) => scope.getByTestId('plugin-last-commit').first()

/** Scrolls the catalog's detail until `target` is wholly inside it (the native showInCatalog). */
export async function showInCatalog(catalog: Page, target: Locator) {
  await target.scrollIntoViewIfNeeded()
  const detail = (await catalog.getByTestId('plugin-catalog-scroll').boundingBox())!
  const box = (await target.boundingBox())!
  expect(box.y >= detail.y - 1 && box.y + box.height <= detail.y + detail.height + 1, 'The example is inside the catalog\'s visible area.').toBe(true)
}

/** The debug highlight's outlines, optionally only those naming one atom type. */
export function outlines(page: Page, atom?: string) {
  const all = page.locator('[data-testid="atom-highlight-container"], [data-testid="atom-highlight-leaf"]')
  return atom ? all.and(page.locator(`[aria-label="${atom}"]`)) : all
}

/**
 * Accessibility violations axe finds on an element, serious and critical only. Color contrast is
 * left out: the atoms keep AppKit's label colors, whose secondary and tertiary text the native
 * app draws below WCAG AA contrast on purpose.
 */
export async function accessibilityViolations(page: Page, selector: string) {
  const results = await new AxeBuilder({ page }).setLegacyMode(true).include(selector).disableRules(['color-contrast']).analyze()
  return results.violations
    .filter(violation => violation.impact === 'serious' || violation.impact === 'critical')
    .map(violation => `${violation.id}: ${violation.nodes.map(node => node.target.join(' ')).join(', ')}`)
}

/** Whether an element carries the selected trait: a selected Button, a chosen option, radio or segment. */
export async function isSelected(locator: Locator): Promise<boolean> {
  return locator.evaluate(element => element.getAttribute('aria-pressed') === 'true' || element.getAttribute('aria-checked') === 'true' ||
    element.getAttribute('aria-selected') === 'true' || element.getAttribute('data-state') === 'checked' || element.getAttribute('data-state') === 'on')
}

export type PluginRender = { errors: string[]; tree: any; commits: { step: string; number: number; ops: string[]; touchedNodes: number[] }[]; [key: string]: any }

/**
 * `plugin render --file` of a plugin source, as the native cases write one to the data directory
 * and run it. A failing render still reports its result, with exit status 1.
 */
export function renderPluginSource(playhouse: Playhouse, source: string, failing = false, extra: string[] = []): PluginRender {
  const file = join(playhouse.root, `plugin-surface-${Math.random().toString(36).slice(2, 10)}.js`)
  writeFileSync(file, source)
  if (!failing) return playhouse.cli<PluginRender>('plugin', 'render', '--file', file, ...extra)
  const result = spawnSync(join(playhouse.bin, 'playhouse-cli'), ['plugin', 'render', '--file', file, ...extra], { env: playhouse.env, encoding: 'utf8' })
  expect(result.status, `${source} exits 1: ${result.stdout}`).toBe(1)
  return JSON.parse(result.stdout.trim().split('\n').pop() ?? '{}').result as PluginRender
}

/** Every `[source, message]` renders with errors, one of which contains its message. */
export function expectRenderErrors(playhouse: Playhouse, cases: [string, string][]) {
  for (const [source, message] of cases) {
    const failed = renderPluginSource(playhouse, source, true)
    expect(failed.errors.some(error => error.includes(message)), `${source} reports ${message}: ${JSON.stringify(failed.errors)}`).toBe(true)
  }
}

/** Include the system title bar at the same frame as the native catalog reference. */
export async function captureCatalogFrame(app: ElectronApplication, catalog: Page, id: string, name: string) {
  if (process.platform !== 'darwin') return
  const bounds = await app.evaluate(({ BrowserWindow }) => {
    const win = BrowserWindow.getAllWindows().find(win => win.webContents.getURL().endsWith('#catalog'))!
    win.setSize(1114, 680)
    win.focus()
    return win.getBounds()
  })
  await expect.poll(() => catalog.evaluate(() => globalThis.innerWidth)).toBe(1114)
  await catalog.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  captureScreen(bounds, join(captureDirectory(id), name + '.png'))
}

import AxeBuilder from '@axe-core/playwright'
import type { ElectronApplication, Page } from '@playwright/test'
import { expect } from './playhouse'

/** Clicks an application menu item by its ID, as a person picks it from the menu bar. */
export async function clickMenuItem(app: ElectronApplication, id: string) {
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

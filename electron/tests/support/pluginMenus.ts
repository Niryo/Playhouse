/**
 * The Plugins menu as the plugin authoring and management cases read and drive it
 * (PlayhouseUITestSupport01's clickInstalledPluginAction and the cases' menu assertions). The
 * Electron menu is the app's real application menu, read through the main process and clicked in the
 * menu bar by a case that holds the app-focus lock, or else through the main process too.
 */
import type { ElectronApplication } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'
import { chooseMenuItem, ownsMenuBar } from './screen'

export type MenuRow = { id?: string; label: string; enabled: boolean; checked: boolean; separator: boolean; submenu?: MenuRow[] }

/** The Plugins menu's rows, each plugin row with its submenu. */
export async function pluginsMenu(app: ElectronApplication): Promise<MenuRow[]> {
  return app.evaluate(({ Menu }) => {
    type Row = { id?: string; label: string; enabled: boolean; checked: boolean; separator: boolean; submenu?: Row[] }
    const rows = (items: Electron.MenuItem[]): Row[] => items.map(item => ({
      id: item.id || undefined, label: item.label, enabled: item.enabled, checked: item.checked, separator: item.type === 'separator',
      submenu: item.submenu ? rows(item.submenu.items) : undefined
    }))
    const menu = Menu.getApplicationMenu()?.items.find(item => item.label === 'Plugins')?.submenu
    return menu ? rows(menu.items) : []
  })
}

/** The Plugins menu's row labeled `label`, or undefined. */
export async function pluginRow(app: ElectronApplication, label: string): Promise<MenuRow | undefined> {
  return (await pluginsMenu(app)).find(row => row.label === label)
}

/** Waits for the Plugins menu to list `label` (it follows the plugins list, which the app polls). */
export async function expectPluginRow(app: ElectronApplication, label: string, message?: string, timeout = 15_000): Promise<MenuRow> {
  await expect.poll(async () => (await pluginRow(app, label)) !== undefined, { timeout, message: message ?? `The Plugins menu lists ${label}.` }).toBe(true)
  return (await pluginRow(app, label))!
}

/** Waits for the Plugins menu to drop `label`. */
export async function expectNoPluginRow(app: ElectronApplication, label: string, message?: string, timeout = 15_000) {
  await expect.poll(async () => (await pluginRow(app, label)) === undefined, { timeout, message: message ?? `The Plugins menu drops ${label}.` }).toBe(true)
}

/**
 * clickInstalledPluginAction: chooses `action` in the submenu of the Plugins menu's `row`, as a
 * reader picks it from the menu bar, for the focused board window.
 */
export async function clickPluginAction(app: ElectronApplication, row: string, action: string) {
  const found = await expectPluginRow(app, row)
  const item = found.submenu?.find(entry => entry.label === action)
  expect(item, `The ${row} submenu offers ${action}.`).toBeTruthy()
  expect(item!.enabled, `${action} in the ${row} submenu is enabled.`).toBe(true)
  if (ownsMenuBar()) return chooseMenuItem(app, ['Plugins', row, action])
  await app.evaluate(({ BrowserWindow, Menu }, { row, action }) => {
    const plugins = Menu.getApplicationMenu()?.items.find(item => item.label === 'Plugins')?.submenu
    const entry = plugins?.items.find(item => item.label === row)?.submenu?.items.find(item => item.label === action)
    if (!entry) throw Error(`No ${action} in ${row}`)
    const window = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0]
    entry.click(undefined, window, window?.webContents)
  }, { row, action })
}

/** Clicks the Plugins menu's top-level item labeled `label` (Add Plugin Mode, Reload Plugins). */
export async function clickPluginsMenuItem(app: ElectronApplication, label: string) {
  await app.evaluate(({ BrowserWindow, Menu }, label) => {
    const plugins = Menu.getApplicationMenu()?.items.find(item => item.label === 'Plugins')?.submenu
    const entry = plugins?.items.find(item => item.label === label)
    if (!entry) throw Error(`No ${label} in the Plugins menu`)
    const window = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0]
    entry.click(undefined, window, window?.webContents)
  }, label)
}

/**
 * Marks the menu bar as it is now; `menuRebuilt` then tells whether the app has set a new one since,
 * which would close a menu or submenu open in the old one (as an open native submenu stays open
 * only while its menu isn't rebuilt).
 */
export async function markMenu(app: ElectronApplication) {
  await app.evaluate(({ Menu }) => { (Menu.getApplicationMenu() as unknown as Record<string, unknown>).__playhouseMark = true })
}
export async function menuRebuilt(app: ElectronApplication): Promise<boolean> {
  return app.evaluate(({ Menu }) => (Menu.getApplicationMenu() as unknown as Record<string, unknown> | null)?.__playhouseMark !== true)
}

/** `plugin mode`'s saved state, from a fresh CLI process. */
export const pluginMode = (playhouse: Playhouse): boolean => playhouse.cli<{ enabled: boolean }>('plugin', 'mode').enabled

/** The installed (not built-in) plugins' IDs (installedPluginIDs). */
export const installedPluginIDs = (playhouse: Playhouse): string[] =>
  playhouse.cli<{ plugins: { id: string; builtIn?: boolean }[] }>('plugin', 'list').plugins.filter(plugin => !plugin.builtIn).map(plugin => plugin.id)

/** `plugin sessions`: the plugin editor conversations. */
export const pluginSessions = (playhouse: Playhouse): { id: string; title: string; authoredPluginID: string; pluginPlacement?: string; status?: string }[] =>
  playhouse.cli<{ sessions: any[] }>('plugin', 'sessions').sessions

/** The plugins folder's draft of `pluginID` (`.drafts/plugins/<id>`). */
export const draftsFolder = (playhouse: Playhouse) => `${playhouse.dataDirectory}/plugins/.drafts/plugins`

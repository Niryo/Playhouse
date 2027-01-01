import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './board'
import { clickMenuItem } from './catalog'
import { accentShare, decodePNG, type Bitmap } from './pixels'
import { captureDirectory, expect, type Playhouse } from './playhouse'
import { repositoryFixture } from './repositories'
import {
  appPID, captureScreen, changedBox, contentBounds, menuBarMenuOpen, movePointer, ownsMenuBar, pressCommandKey, pressEscape, systemUI, type Rect
} from './screen'
import { cancelPanel, folderPanel } from './systemPanels'

/**
 * Settings' helpers: opening and closing it as the native cases do and reading its controls. On
 * macOS it is a window of its own over the board (Command-comma, closed with Command-W); on Linux
 * a page of the board's window, which Back closes. `openSettings` returns the page that shows it.
 */

const mac = process.platform === 'darwin'
export const settingsPage = (settings: Page) => settings.getByTestId('workspace-settings-page')
const settingsWindow = (app: ElectronApplication) => app.windows().find(window => window.url().endsWith('#settings'))

export async function openSettings(app: ElectronApplication, page: Page): Promise<Page> {
  if (mac) {
    const shortcut = await app.evaluate(({ Menu }) => Menu.getApplicationMenu()?.getMenuItemById('settings')?.accelerator)
    expect(shortcut, 'Command-comma opens Settings.').toBe('Cmd+,')
  }
  if (ownsMenuBar()) await pressCommandKey(app, ',')
  else await clickMenuItem(app, 'settings')
  if (mac) await expect.poll(() => settingsWindow(app) !== undefined, { message: 'Workspace Settings did not open.', timeout: 10_000 }).toBe(true)
  const settings = settingsWindow(app) ?? page
  await expect(settingsPage(settings), 'Workspace Settings did not open.').toBeVisible({ timeout: 10_000 })
  if (mac) await expect.poll(() => settingsFrame(app), { message: 'The Settings window shows.' }).toBeTruthy()
  return settings
}

export async function closeSettings(app: ElectronApplication, settings: Page) {
  if (!mac) {
    await settings.getByTestId('close-workspace-settings').click()
    await expect(settingsPage(settings), 'Settings should close.').toBeHidden({ timeout: 5_000 })
    return
  }
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#settings'))?.focus())
  if (ownsMenuBar()) await pressCommandKey(app, 'w')
  else await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#settings'))?.close())
  await expect.poll(() => settingsWindow(app) === undefined, { message: 'Settings should close.', timeout: 5_000 }).toBe(true)
}

/** The macOS Settings window's frame on the screen, once it shows. */
export const settingsFrame = (app: ElectronApplication): Promise<Rect | undefined> => app.evaluate(({ BrowserWindow }) => {
  const window = BrowserWindow.getAllWindows().find(candidate => candidate.webContents.getURL().endsWith('#settings'))
  return window?.isVisible() ? window.getBounds() : undefined
})

type PopUpMenu = { menu: Rect; rows: (Rect & { name: string; checked: boolean })[] }

/** Opens the Theme pop-up's menu: the system's own on macOS, whose frames are on the screen. */
export async function openThemeMenu(app: ElectronApplication, settings: Page): Promise<PopUpMenu | undefined> {
  await themeButton(settings).click()
  if (!mac) {
    await expect(settings.getByRole('menuitemcheckbox', { name: 'Light', exact: true })).toBeVisible({ timeout: 2_000 })
    return undefined
  }
  return systemUI<PopUpMenu>('pop-up-menu', await appPID(app))
}

/** Dismisses the open Theme menu with Escape, which leaves Settings open. */
async function dismissThemeMenu(app: ElectronApplication, settings: Page) {
  if (mac) {
    pressEscape()
    const pid = await appPID(app)
    await expect.poll(() => menuBarMenuOpen(pid), { message: 'Escape closes the menu.' }).toBe(false)
  } else {
    await settings.keyboard.press('Escape')
    await expect(settings.getByRole('menuitemcheckbox')).toHaveCount(0)
  }
  await expect(settingsPage(settings), 'Escape closes the menu, not Settings.').toBeVisible()
}

/** Chooses a theme in the Theme pop-up's menu. */
export async function chooseTheme(app: ElectronApplication, settings: Page, theme: 'Dark' | 'Light') {
  await openThemeMenu(app, settings)
  if (mac) systemUI('pop-up-item', await appPID(app), theme)
  else await settings.getByRole('menuitemcheckbox', { name: theme, exact: true }).click()
}

/**
 * Attaches Settings as it shows, or only `part` of it. The macOS window draws over the system's window
 * material, which a page capture leaves out, so it is captured as the window server draws it, whatever covers it.
 */
export async function attachSettings(app: ElectronApplication, settings: Page, caseID: string, name: string, part?: Locator) {
  if (!mac) return part ? attachElementScreenshot(part, caseID, name) : attachScreenshot(settings, caseID, name)
  await settle(settings)
  const id = await app.evaluate(({ BrowserWindow }) =>
    BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#settings'))!.getMediaSourceId().split(':')[1])
  const file = join(captureDirectory(caseID), `${name}.png`)
  const run = (command: string, args: string[]) => {
    const result = spawnSync(command, args, { encoding: 'utf8', timeout: 30_000 })
    expect(result.status, `${command}: ${result.stderr}`).toBe(0)
  }
  run('screencapture', ['-x', '-o', '-l', id, file])
  if (!part) return
  const frame = await box(part)
  const scale = await settings.evaluate(() => devicePixelRatio)
  const [top, left, height, width] = [frame.y, frame.x, frame.height, frame.width].map(value => String(Math.round(value * scale)))
  run('sips', ['-c', height, width, '--cropOffset', top, left, file])
}

/** The Theme pop-up's button, which shows the chosen theme. */
export const themeButton = (page: Page) => page.getByTestId('appearance-picker').locator('.ph-segmented-popup')

/** The text field or editor inside an atom field. */
export const fieldInput = (page: Page, testID: string) => page.getByTestId(testID).locator('input, textarea')

/** Replaces a field's text as a reader would: select all, then type (or delete). */
export async function replaceFieldText(page: Page, testID: string, text: string) {
  const input = fieldInput(page, testID)
  await input.scrollIntoViewIfNeeded()
  await input.click()
  await page.keyboard.press(process.platform === 'darwin' ? 'Meta+A' : 'Control+A')
  if (text) await page.keyboard.insertText(text)
  else await page.keyboard.press('Backspace')
}

export const settingsValue = <T = unknown>(playhouse: Playhouse, key: string): T =>
  playhouse.cli<Record<string, unknown>>('settings', 'get')[key] as T

export type Box = { x: number; y: number; width: number; height: number; right: number; bottom: number; midY: number }
export async function box(locator: Locator): Promise<Box> {
  const found = await locator.boundingBox()
  expect(found, `${locator} has a frame`).toBeTruthy()
  const { x, y, width, height } = found!
  return { x, y, width, height, right: x + width, bottom: y + height, midY: y + height / 2 }
}

/**
 * test_whole_screen_appearance's Settings surfaces in one theme, as the native case shows them
 * after saving the theme: Settings with its Theme row labelled from the row's leading edge and
 * the on Sounds switch in the accent color, and its Theme menu open. On macOS Settings is a
 * floating window whose menu opens over its pop-up, the checked row on the button's own.
 * `capture` saves a capture of the board's window and what is over it under the fixture's name.
 */
export async function showSettingsSurfaces(app: ElectronApplication, page: Page, playhouse: Playhouse, theme: 'dark' | 'light',
  capture: (surface: string) => Promise<unknown>, captureSheet?: (surface: string) => Promise<unknown>) {
  useFixtureParent(playhouse)
  const settings = await openSettings(app, page)
  if (mac) await expectFloatingSettings(app, page, settings, theme === 'dark')
  const picker = settings.getByTestId('appearance-picker')
  await expect.poll(() => picker.getAttribute('data-accessibility-value'), { timeout: 10_000 }).toBe(theme === 'dark' ? 'Dark' : 'Light')
  const label = await box(picker.getByText('Theme', { exact: true }))
  const button = await box(themeButton(settings))
  expect(label.right, 'Theme labels the pop-up from its leading side.').toBeLessThan(button.x)
  expect(Math.abs(label.midY - button.midY), 'Theme and its pop-up share a row.').toBeLessThanOrEqual(6)
  expect(button.x - label.right, 'Theme and its pop-up sit at the row\'s two edges.').toBeGreaterThan(150)
  const toggle = settings.getByTestId('status-sounds-toggle').locator('.track')
  expect(accentShare(decodePNG(await toggle.screenshot({ scale: 'css' }))), 'The on Sounds switch is drawn in the accent color.').toBeGreaterThan(0.02)
  await settle(settings)
  if (mac) {
    await expect(themeButton(settings)).toBeFocused()
    await expect(themeButton(settings)).toHaveCSS('outline-style', 'none')
    await settings.keyboard.press('Tab')
    await expect(themeButton(settings)).not.toBeFocused()
    await settings.keyboard.press('Shift+Tab')
    await expect(themeButton(settings)).toHaveCSS('outline-style', 'solid')
    await expect(themeButton(settings), 'Shift+Tab returns to Theme.').toBeFocused()
    await expectNativeBackdrop(app, settings, theme)
  }
  await capture('settings')
  const menu = await openThemeMenu(app, settings)
  if (menu) {
    const chosen = theme === 'dark' ? 'Dark' : 'Light'
    expect(menu.rows.map(row => [row.name, row.checked]), 'The Theme menu lists both themes with the saved one checked.')
      .toEqual([['Dark', chosen === 'Dark'], ['Light', chosen === 'Light']])
    const frame = (await settingsFrame(app))!
    const row = menu.rows.find(candidate => candidate.checked)!
    expect(Math.abs(row.y + row.height / 2 - (frame.y + button.midY)), `The checked row opens over the pop-up: ${JSON.stringify({ row, button, frame })}`).toBeLessThanOrEqual(2)
    expect(Math.abs(menu.menu.x - (frame.x + button.x - 13)), `The menu starts 13 points before the pop-up: ${JSON.stringify({ menu: menu.menu, button, frame })}`).toBeLessThanOrEqual(2)
  }
  await settle(settings)
  await capture('theme-menu')
  await dismissThemeMenu(app, settings)
  // Match XCTest while the initial board and the same Settings window are still visible.
  if (captureSheet) await inspectFolderChooser(app, settings, playhouse, captureSheet)
  await closeSettings(app, settings)
}

/** Where Settings sits over the reference board window: its corner in the macOS reference captures. */
const referenceOffset = { x: 440, y: 310 }

/**
 * macOS's Settings window: 560 × 508 points, titled by its tab, over a board that is still drawn
 * and usable. It is then moved to where the native reference shows it, with the pointer away.
 */
async function expectFloatingSettings(app: ElectronApplication, page: Page, settings: Page, first: boolean) {
  const frame = (await settingsFrame(app))!
  expect([frame.width, frame.height], 'Settings is a 560 × 508 window.').toEqual([560, 508])
  if (first) {
    // Settings has not been moved yet. On the reference's 1920 × 1200 display the native window opens at
    // (680, 410) with 584 points spare in the work area, 380 of them above it. The Dock grows and shrinks
    // with its icons, so the same share of the current work area is what the native window would leave.
    const { bounds, workArea } = await app.evaluate(({ screen }) => screen.getPrimaryDisplay())
    const placed = JSON.stringify({ frame, bounds, workArea })
    expect(Math.abs(frame.x + frame.width / 2 - (workArea.x + workArea.width / 2)), `Settings opens centered across the display: ${placed}`).toBeLessThanOrEqual(1)
    if (bounds.width === 1920 && bounds.height === 1200) expect(Math.abs(frame.y - (workArea.y + (workArea.height - 508) * 380 / 584)), `Settings opens as high as the native window: ${placed}`).toBeLessThanOrEqual(2)
  }
  await expect(settings.getByTestId('workspace-settings-title')).toHaveText('General')
  await expect(page.getByTestId('board-title'), 'The board stays behind Settings.').toBeVisible()
  expect(await page.getByTestId('board-title').evaluate(element => element.closest('[inert]') === null), 'The board stays live.').toBe(true)
  const board = await contentBounds(app)
  await app.evaluate(({ BrowserWindow }, [x, y]) =>
    BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#settings'))!.setPosition(x, y),
  [board.x + referenceOffset.x, board.y + referenceOffset.y])
  movePointer(board.x + 840, board.y + 4)
}

/**
 * The window's material shows through the page, tinted as in the native reference: at bare points
 * of the toolbar and form, and under a group's fill. These colors are too close to an ordinary dark or light
 * window's for the whole-canvas gate to tell apart.
 */
async function expectNativeBackdrop(app: ElectronApplication, settings: Page, theme: 'dark' | 'light') {
  expect(await settings.evaluate(() => getComputedStyle(document.body).backgroundColor), 'The page paints no background of its own.').toBe('rgba(0, 0, 0, 0)')
  const reference = decodePNG(readFileSync(join(__dirname, `../../../scripts/screen-snapshots/macos/screen-settings-${theme}.png`)))
  const color = ({ rgba, width }: Bitmap, x: number, y: number) => [0, 1, 2].map(channel => rgba[(y * width + x) * 4 + channel])
  const points = { toolbar: [60, 60], 'form between groups': [270, 200], 'form below a group': [300, 485], group: [300, 153] }
  await expect.poll(async () => {
    const drawn = captureScreen((await settingsFrame(app))!)
    return Object.entries(points).map(([name, [x, y]]) => ({ name, drawn: color(drawn, x, y), native: color(reference, referenceOffset.x + x, referenceOffset.y + y) }))
      .filter(point => point.drawn.some((value, channel) => Math.abs(value - point.native[channel]) > 4))
  }, { message: "Settings' backdrop is drawn in the native window's colors.", timeout: 5_000 }).toEqual([])
}

/** The native case launches with the fixture's suggestions folder, which Settings shows. */
function useFixtureParent(playhouse: Playhouse) {
  const parent = repositoryFixture(playhouse).parent
  if (settingsValue(playhouse, 'defaultParentFolder') !== parent) playhouse.cli('settings', 'set-parent', parent)
}

/**
 * Settings' folder chooser in the current theme: the system's open panel, a sheet over the window (a
 * dialog of its own on Linux), which a page capture doesn't show. `systemPanels.ts` opens and
 * dismisses it, and `captureSheet` captures it from the screen. On GTK the
 * case reopens Settings after relaunching for each theme.
 */
export async function showFolderChooser(app: ElectronApplication, page: Page, playhouse: Playhouse,
  captureSheet: (surface: string) => Promise<unknown>) {
  useFixtureParent(playhouse)
  const settings = await openSettings(app, page)
  await inspectFolderChooser(app, settings, playhouse, captureSheet)
  await closeSettings(app, settings)
}

async function inspectFolderChooser(app: ElectronApplication, settings: Page, playhouse: Playhouse,
  captureSheet: (surface: string) => Promise<unknown>) {
  const choose = settings.getByTestId('choose-default-parent-folder-button')
  await expect(choose).toHaveText('Change…')
  const folder = settingsValue(playhouse, 'defaultParentFolder')
  await cancelPanel(app, folderPanel, () => choose.click(), async () => {
    await waitForStableScreen(await contentBounds(app))
    await captureSheet('settings-folder-sheet')
  })
  expect(settingsValue(playhouse, 'defaultParentFolder'), 'Cancelling the folder chooser keeps the folder.').toBe(folder)
}

/** Waits until two screen captures of `rect` a moment apart match (a sheet has finished sliding in). */
async function waitForStableScreen(rect: Rect) {
  let previous = captureScreen(rect)
  for (let attempt = 0; attempt < 20; attempt++) {
    await new Promise(resolve => setTimeout(resolve, 300))
    const next = captureScreen(rect)
    if (!changedBox(previous, next, 8)) return
    previous = next
  }
  throw Error('The screen did not settle.')
}

/** Waits until nothing animates, so a capture shows the settled state. */
async function settle(page: Page) {
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  await page.waitForFunction(() => document.getAnimations()
    .every(animation => animation.playState !== 'running' || animation.effect?.getTiming().iterations === Infinity))
}

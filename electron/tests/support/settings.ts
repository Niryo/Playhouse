import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { clickMenuItem } from './catalog'
import { accentShare, decodePNG } from './pixels'
import { expect, type Playhouse } from './playhouse'
import { repositoryFixture } from './repositories'
import { appPID, bringToFront, captureScreen, changedBox, contentBounds, ownsMenuBar, pressCommandKey, sheetCount, systemUI, type Rect } from './screen'

/**
 * The Settings page's helpers: opening and closing it as the native cases open the Settings
 * window (Command-comma) and close it, and reading its controls. Settings is a page of the board's
 * window here, so its Back button closes it: Command-W would close the board.
 */

export const settingsPage = (page: Page) => page.getByTestId('workspace-settings-page')

export async function openSettings(app: ElectronApplication, page: Page) {
  if (process.platform === 'darwin') {
    const shortcut = await app.evaluate(({ Menu }) => Menu.getApplicationMenu()?.getMenuItemById('settings')?.accelerator)
    expect(shortcut, 'Command-comma opens Settings.').toBe('Cmd+,')
  }
  if (ownsMenuBar()) await pressCommandKey(app, ',')
  else await clickMenuItem(app, 'settings')
  await expect(settingsPage(page), 'Workspace Settings did not open.').toBeVisible({ timeout: 10_000 })
}

export async function closeSettings(page: Page) {
  await page.getByTestId('close-workspace-settings').click()
  await expect(settingsPage(page), 'Settings should close.').toBeHidden({ timeout: 5_000 })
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
 * the on Sounds switch in the accent color, and its Theme menu open.
 * `capture` saves a window capture under the fixture's name on a reference display.
 */
export async function showSettingsSurfaces(app: ElectronApplication, page: Page, playhouse: Playhouse, theme: 'dark' | 'light',
  capture: (surface: string) => Promise<unknown>) {
  useFixtureParent(playhouse)
  await openSettings(app, page)
  const picker = page.getByTestId('appearance-picker')
  await expect.poll(() => picker.getAttribute('data-accessibility-value'), { timeout: 10_000 }).toBe(theme === 'dark' ? 'Dark' : 'Light')
  const label = await box(picker.getByText('Theme', { exact: true }))
  const button = await box(themeButton(page))
  expect(label.right, 'Theme labels the pop-up from its leading side.').toBeLessThan(button.x)
  expect(Math.abs(label.midY - button.midY), 'Theme and its pop-up share a row.').toBeLessThanOrEqual(6)
  expect(button.x - label.right, 'Theme and its pop-up sit at the row\'s two edges.').toBeGreaterThan(150)
  const toggle = page.getByTestId('status-sounds-toggle').locator('.track')
  expect(accentShare(decodePNG(await toggle.screenshot({ scale: 'css' }))), 'The on Sounds switch is drawn in the accent color.').toBeGreaterThan(0.02)
  await settle(page)
  await capture('settings')
  await themeButton(page).click()
  const other = theme === 'dark' ? 'Light' : 'Dark'
  await expect(page.getByRole('menuitemcheckbox', { name: other, exact: true })).toBeVisible({ timeout: 2_000 })
  await settle(page)
  await capture('theme-menu')
  await page.keyboard.press('Escape')
  await expect(page.getByRole('menuitemcheckbox', { name: other, exact: true })).toHaveCount(0)
  await expect(settingsPage(page), 'Escape closes the menu, not Settings.').toBeVisible()
  await closeSettings(page)
}

/** The native case launches with the fixture's suggestions folder, which Settings shows. */
function useFixtureParent(playhouse: Playhouse) {
  const parent = repositoryFixture(playhouse).parent
  if (settingsValue(playhouse, 'defaultParentFolder') !== parent) playhouse.cli('settings', 'set-parent', parent)
}

/**
 * Settings' folder chooser in the current theme: the system's open panel, a sheet over the window,
 * which a page capture doesn't show. It is read and dismissed through the Accessibility API, and
 * `captureSheet` captures it from the screen. While it is open it blocks the whole window, so the
 * case shows it after everything else: a panel that stays open costs only the other theme's.
 */
export async function showFolderChooser(app: ElectronApplication, page: Page, playhouse: Playhouse,
  captureSheet: (surface: string) => Promise<unknown>) {
  useFixtureParent(playhouse)
  await openSettings(app, page)
  const choose = page.getByTestId('choose-default-parent-folder-button')
  await expect(choose).toHaveText('Change…')
  const pid = await appPID(app)
  const folder = settingsValue(playhouse, 'defaultParentFolder')
  await bringToFront(app)
  await choose.click()
  await expect.poll(() => sheetCount(pid), { timeout: 10_000, message: 'Change… opens the folder chooser over the window.' }).toBe(1)
  await waitForStableScreen(await contentBounds(app))
  await captureSheet('settings-folder-sheet')
  await expect.poll(() => systemUI<boolean>('panel-confirm', pid, 'Cancel'), { timeout: 5_000, message: 'The folder chooser has a Cancel button.' }).toBe(true)
  await expect.poll(() => sheetCount(pid), { timeout: 10_000, message: 'Cancel closes the folder chooser.' }).toBe(0)
  expect(settingsValue(playhouse, 'defaultParentFolder'), 'Cancelling the folder chooser keeps the folder.').toBe(folder)
  await closeSettings(page)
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

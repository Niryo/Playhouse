/**
 * What the system draws outside the page, read from the screen as the native case reads it with
 * XCUIScreen and its accessibility tree: the menu bar's Plugins and Debug menus (NSMenus), the
 * Chat row's hover hint (AppKit's help tag for the element's title) and the system folder chooser
 * (an NSOpenPanel sheet). A page capture shows none of these, so they are taken with screencapture
 * and driven through the Accessibility API (systemUI.swift), which the Tart guest's agent is allowed
 * to use (macOS only).
 * Rectangles are in screen points with a top-left origin, as Electron's window bounds are.
 */
import { test, type ElectronApplication, type Locator, type Page } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { decodePNG, pixel, type Bitmap } from './pixels'
import { refocusApp } from './pluginServices'

export type Rect = { x: number; y: number; width: number; height: number }

function run(command: string, args: string[], timeout = 30_000) {
  const result = spawnSync(command, args, { encoding: 'utf8', timeout })
  if (result.status !== 0) throw Error(`${command} ${args.join(' ')} failed: ${result.stderr || result.error}`)
  return result.stdout
}

/**
 * Runs a JavaScript for Automation script whose last value is JSON.stringify'd, and parses it. Only
 * for the system's own functions: scripting another app needs a permission no one grants in the VM.
 */
export function automation<T>(script: string): T {
  const output = run('osascript', ['-l', 'JavaScript', '-e', script]).trim()
  return JSON.parse(output || 'null') as T
}

let systemUIHelper: string | undefined
/** Runs a systemUI.swift command on a process's menus, sheets or keys; the helper is compiled once per source. */
export function systemUI<T>(command: string, pid: number, ...args: string[]): T {
  if (!systemUIHelper) {
    const source = join(__dirname, 'systemUI.swift')
    const cache = join(tmpdir(), 'playhouse-electron-seeders')
    mkdirSync(cache, { recursive: true, mode: 0o700 })
    const executable = join(cache, `system-ui-${createHash('sha256').update(readFileSync(source)).update(process.arch).digest('hex').slice(0, 16)}`)
    if (!existsSync(executable)) {
      const partial = `${executable}.${process.pid}`
      run('xcrun', ['swiftc', '-parse-as-library', '-swift-version', '5', '-O', source, '-o', partial], 300_000)
      renameSync(partial, executable)
    }
    systemUIHelper = executable
  }
  return JSON.parse(run(systemUIHelper, [command, String(pid), ...args])) as T
}

/** The screen in `rect` at one pixel per point, optionally saved as a PNG at `save`. */
export function captureScreen(rect: Rect, save?: string, pixels: 'points' | 'display' = 'points'): Bitmap {
  const directory = mkdtempSync(join(tmpdir(), 'ph-screen-'))
  const [x, y, width, height] = [rect.x, rect.y, rect.width, rect.height].map(Math.round)
  const raw = join(directory, 'raw.png'), scaled = join(directory, 'scaled.png')
  try {
    run('screencapture', ['-x', '-t', 'png', '-R', `${x},${y},${width},${height}`, raw])
    // screencapture takes the display's pixels (two per point on Tart); the fixtures are one per point.
    // Scaling averages thin text with what is behind it; its real brightness is in the display's pixels.
    run('sips', ['-s', 'format', 'png', ...(pixels === 'points' ? ['-z', String(height), String(width)] : []), raw, '--out', scaled])
    if (save) copyFileSync(scaled, save)
    return decodePNG(readFileSync(scaled))
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
}

/** The window's content area on the screen. */
export async function contentBounds(app: ElectronApplication): Promise<Rect> {
  return app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(window => !window.webContents.getURL().endsWith('#catalog'))!.getContentBounds())
}

/** An element's frame on the screen. */
export async function screenFrame(app: ElectronApplication, locator: Locator): Promise<Rect> {
  const [content, box] = [await contentBounds(app), await locator.boundingBox()]
  if (!box) throw Error(`${locator} has no frame`)
  return { x: content.x + box.x, y: content.y + box.y, width: box.width, height: box.height }
}

/** The main process's pid, which the system names the app's process by. */
export const appPID = (app: ElectronApplication) => app.evaluate(() => process.pid)

/** Brings the app to the front, so its menus are the menu bar's and its window is key. */
export async function bringToFront(app: ElectronApplication) {
  await app.evaluate(({ app: electron, BrowserWindow }) => {
    electron.focus({ steal: true })
    BrowserWindow.getAllWindows().find(window => !window.webContents.getURL().endsWith('#catalog'))?.focus()
  })
  systemUI('front', await appPID(app))
}

let finderPID = 0
/**
 * activateOtherAppThenReturn: Finder comes to the front and then the app does again, as a person
 * switches apps. Quick enough to repeat within a probe's cooldown, unlike minimizing the window
 * (refocusApp), which Linux uses as it has no other app to switch to. Returns whether the app came back.
 */
export async function activateOtherAppThenReturn(app: ElectronApplication): Promise<boolean> {
  if (process.platform !== 'darwin') {
    await refocusApp(app)
    return true
  }
  finderPID ||= automation<number>(`ObjC.import('AppKit')
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('com.apple.finder')
    JSON.stringify(apps.count ? apps.objectAtIndex(0).processIdentifier : 0)`)
  if (!finderPID) throw Error('Finder is not running.')
  systemUI('front', finderPID)
  const deadline = Date.now() + 5_000
  const focused = () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getFocusedWindow() !== null)
  while (await focused()) {
    if (Date.now() > deadline) throw Error('The app did not leave the front.')
    await new Promise(resolve => setTimeout(resolve, 30))
  }
  // The app counts as left once no window of its own takes the focus (main's 100 ms).
  await new Promise(resolve => setTimeout(resolve, 150))
  await bringToFront(app)
  const back = Date.now() + 5_000
  while (!(await focused()) && Date.now() < back) await new Promise(resolve => setTimeout(resolve, 30))
  return focused()
}

/** Brings the app to the front with the window it last had in front, which its menus then act on. */
async function bringForward(app: ElectronApplication) {
  await app.evaluate(({ app: electron }) => electron.focus({ steal: true }))
  systemUI('front', await appPID(app))
}

export type MenuFrames = { title: Rect; menu: Rect; rows: (Rect & { name: string | null })[] }

/** The frames of the menu bar titles named `titles`. */
export function menuBarTitles(pid: number, titles: string[]): Rect[] {
  return systemUI('menu-titles', pid, ...titles)
}

/** Opens the menu bar menu titled `title`, as a click on its title does, and reads its frames. */
export function openMenuBarMenu(pid: number, title: string): MenuFrames {
  return systemUI('open-menu', pid, title)
}

/** Whether a menu of the app is on the screen. */
export function menuBarMenuOpen(pid: number): boolean {
  return systemUI('menu-open', pid)
}

/** Presses Escape as the keyboard does, for whatever has the system's key focus (a menu, a sheet). */
export function pressEscape() {
  systemUI('escape', process.pid)
}

/** The key codes of the shortcuts the cases press. */
const commandKeys = { ',': '43', w: '13', v: '9' } as const

/** Presses Command and `key` as the keyboard does, for the app in front: its menu bar takes the shortcut. */
export async function pressCommandKey(app: ElectronApplication, key: keyof typeof commandKeys) {
  await bringForward(app)
  systemUI('command-key', process.pid, commandKeys[key])
}

/**
 * Whether the running case may use the real menu bar and keyboard: on macOS, with the app-focus
 * lock its annotation takes, so no other worker's app is in front.
 */
export const ownsMenuBar = () => process.platform === 'darwin' && test.info().annotations.some(annotation => annotation.type === 'app-focus')

/** Chooses an item of the app's menu bar, through its submenus, as a person does. */
export async function chooseMenuItem(app: ElectronApplication, path: string[]) {
  await bringForward(app)
  // macOS titles the app menu after the running bundle, whatever its label says.
  if (path[0] === 'Playhouse') systemUI('app-menu-item', await appPID(app), path[1])
  else systemUI('menu-item', await appPID(app), ...path)
}

/** Pastes `text` from the system clipboard into the field with the keyboard's focus. */
export async function pasteText(app: ElectronApplication, page: Page, text: string) {
  await app.evaluate(({ clipboard }, value) => clipboard.writeText(value), text)
  if (ownsMenuBar()) await pressCommandKey(app, 'v')
  else await page.keyboard.press('ControlOrMeta+V')
}

/** How many sheets the app's front window shows (the folder chooser). */
export function sheetCount(pid: number): number {
  return systemUI('sheets', pid)
}

/** Moves the system pointer to a screen point with a real mouse-moved event, as a person's mouse does. */
export function movePointer(x: number, y: number) {
  automation(`ObjC.import('CoreGraphics')
    const event = $.CGEventCreateMouseEvent(null, $.kCGEventMouseMoved, $.CGPointMake(${x}, ${y}), $.kCGMouseButtonLeft)
    $.CGEventPost($.kCGHIDEventTap, event)
    JSON.stringify(true)`)
}

/** The bounding box, in `bitmap`'s points, of what differs from `before` by more than `threshold`. */
export function changedBox(before: Bitmap, after: Bitmap, threshold = 48): Rect | undefined {
  let [minX, minY, maxX, maxY] = [Infinity, Infinity, -1, -1]
  for (let y = 0; y < Math.min(before.height, after.height); y++)
    for (let x = 0; x < Math.min(before.width, after.width); x++) {
      const [a, b] = [pixel(before, x, y), pixel(after, x, y)]
      if (Math.max(...a.map((channel, index) => Math.abs(channel - b[index]))) <= threshold) continue
      minX = Math.min(minX, x); minY = Math.min(minY, y); maxX = Math.max(maxX, x); maxY = Math.max(maxY, y)
    }
  return maxX < 0 ? undefined : { x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1 }
}

/**
 * A menu's, popover's or help tag's pixels, as the native case's popupPixels: the brightest
 * channel at its corners (a point in, outside its rounded corners), for each band (a row range in
 * the bitmap's points) where its runs of ink start, in points from its leading edge, and its
 * brightest channel anywhere. Ink is what differs from the popup's background 4 points in.
 */
export function popupPixels(bitmap: Bitmap, bands: [number, number][] = []): { corners: number[]; runs: number[][]; peak: number } {
  const { width, height } = bitmap
  if (width < 4 || height < 4) return { corners: [], runs: [], peak: 0 }
  const corners = [[1, 1], [width - 2, 1], [1, height - 2], [width - 2, height - 2]].map(([x, y]) => Math.max(...pixel(bitmap, x, y)))
  const runs = bands.map(([from, to]) => {
    const top = Math.max(0, Math.floor(from)), bottom = Math.min(height, Math.floor(to))
    if (top >= bottom) return []
    const background = pixel(bitmap, 4, Math.floor((top + bottom) / 2))
    // The popup's outer 3 points are its border, not its content.
    const ink = Array.from({ length: width }, (_, x) => x >= 3 && x < width - 3 && Array.from({ length: bottom - top }, (_, row) => top + row)
      .some(y => Math.max(...pixel(bitmap, x, y).map((channel, index) => Math.abs(channel - background[index]))) > 48))
    return ink.flatMap((inked, x) => inked && (x === 0 || !ink[x - 1]) ? [x] : [])
  })
  let peak = 0
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) peak = Math.max(peak, ...pixel(bitmap, x, y))
  return { corners, runs, peak }
}

/** A page region's pixels at one per CSS pixel: what lies under and around an in-window popup. */
export async function pageRegion(page: Page, rect: Rect): Promise<Bitmap> {
  return decodePNG(await page.screenshot({ clip: rect, scale: 'css', animations: 'disabled', caret: 'hide' }))
}

/**
 * The Linux half of support/screen.ts: what the system draws and hears outside the page, through
 * the X server the runner opens (Xvfb with Openbox). Windows are focused through the window
 * manager, keys and the pointer are real XTEST events (xdotool), and the screen is read from the
 * X root window with Pillow. Rectangles are in screen pixels, one per point at the runner's scale.
 */
import type { ElectronApplication } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pixel, type Bitmap } from './pixels'
import type { Rect } from './screen'

export function xdotool(args: string[], allowFailure = false): string {
  const result = spawnSync('xdotool', args, { encoding: 'utf8', timeout: 10_000 })
  if (result.status !== 0 && !allowFailure) throw Error(`xdotool ${args.join(' ')} failed: ${result.stderr || result.error || 'timed out'}`)
  return result.stdout.trim()
}

/** Presses a key or chord (`ctrl+comma`, `Escape`) as the keyboard does, for the window with the focus. */
export const pressKey = (...keys: string[]) => { xdotool(['key', '--clearmodifiers', ...keys]) }

export function movePointer(x: number, y: number) {
  const [column, row] = [Math.round(x), Math.round(y)]
  // --sync waits for the pointer to move, which it never does when it is there already.
  if (xdotool(['getmouselocation']).startsWith(`x:${column} y:${row} `)) return
  xdotool(['mousemove', '--sync', String(column), String(row)])
}

/** Clicks a screen point with real mouse events, leaving the pointer there. */
export function clickPointer(x: number, y: number) {
  movePointer(x, y)
  xdotool(['click', '1'])
}

/** The X window of the app's board, or of its catalog. */
export const appWindow = (app: ElectronApplication, catalog = false) => app.evaluate(({ BrowserWindow }, catalog) =>
  String(BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#catalog') === catalog)!
    .getNativeWindowHandle().readUInt32LE(0)), catalog)

/** Has the window manager raise a window and give it the focus, and waits until it has both. */
export function activateWindow(window: string) {
  xdotool(['windowactivate', '--sync', window])
  for (const deadline = Date.now() + 5_000; xdotool(['getactivewindow'], true) !== window;) {
    if (Date.now() > deadline) throw Error(`The window manager did not focus window ${window}.`)
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 30)
  }
}

/** The visible window titled `title` (a GTK dialog), or an empty string. */
export const windowTitled = (title: string) => xdotool(['search', '--onlyvisible', '--name', `^${title}$`], true).split('\n')[0]

/** Saves the screen in `rect` as a PNG at `path`. */
export function captureX11(rect: Rect, path: string) {
  const box = [rect.x, rect.y, rect.x + rect.width, rect.y + rect.height].map(Math.round)
  const script = 'import sys; from PIL import ImageGrab; ImageGrab.grab(bbox=tuple(map(int, sys.argv[2:]))).convert("RGB").save(sys.argv[1])'
  const result = spawnSync('python3', ['-c', script, path, ...box.map(String)], { encoding: 'utf8', timeout: 30_000 })
  if (result.status !== 0) throw Error(`The screen could not be read: ${result.stderr || result.error}`)
}

/**
 * installDesktopThemeProbe: a desktop GTK theme unlike GTK's own, which the desktop names as its
 * theme in the case's own XDG folders. Electron loads GTK 3, so the theme is written for it.
 * Returns the app's environment for it.
 */
export function desktopThemeProbe(directory: string): NodeJS.ProcessEnv {
  const name = 'PlayhouseDesktopThemeProbe', root = join(directory, 'desktop-theme')
  const theme = join(root, 'data/themes', name, 'gtk-3.0'), settings = join(root, 'config/gtk-3.0')
  for (const folder of [theme, settings]) mkdirSync(folder, { recursive: true })
  writeFileSync(join(theme, 'gtk.css'), `
    * { color: #ff00ff; caret-color: #ff00ff; }
    window, box, scrolledwindow, viewport, label, button, menu, menuitem, headerbar, tooltip { background-color: #00ff00; }
    label, button, menuitem { font-size: 22px; }
    switch, switch:checked, switch > slider { background: #ff8000; }
  `)
  writeFileSync(join(settings, 'settings.ini'), `[Settings]\ngtk-theme-name=${name}\n`)
  return {
    XDG_DATA_DIRS: `${join(root, 'data')}:${process.env.XDG_DATA_DIRS || '/usr/local/share:/usr/share'}`,
    XDG_CONFIG_HOME: join(root, 'config')
  }
}

/** How many pixels show one of the probe theme's colors. */
export function desktopThemePixels(bitmap: Bitmap): number {
  const probe = [[255, 0, 255], [0, 255, 0], [255, 128, 0]]
  let count = 0
  for (let y = 0; y < bitmap.height; y++) for (let x = 0; x < bitmap.width; x++) {
    const shown = pixel(bitmap, x, y)
    if (probe.some(color => color.every((channel, index) => Math.abs(channel - shown[index]) <= 12))) count++
  }
  return count
}

/** A title's ink: the pixel farthest from the bar behind it, sampled at the bitmap's corner. */
export function titleInk(bitmap: Bitmap): number[] {
  const bar = pixel(bitmap, 0, 0)
  const distance = (color: number[]) => color.reduce((sum, channel, index) => sum + (channel - bar[index]) ** 2, 0)
  let ink: number[] = bar
  for (let y = 0; y < bitmap.height; y++) for (let x = 0; x < bitmap.width; x++) {
    const shown = pixel(bitmap, x, y)
    if (distance(shown) > distance(ink)) ink = shown
  }
  return ink
}

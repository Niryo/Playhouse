import { screen, type BrowserWindow, type Rectangle } from 'electron'

/**
 * The main window's chrome and saved frame, as the native app's `Window(windowTitle, id: "main")`:
 * titled by PlayhouseAppIdentity.windowTitle, 1280 × 820 by default and at least 980 × 640 (the
 * board's minimum), with a 32-point title bar the renderer draws (TitleBar.svelte) under macOS's
 * traffic lights, or, on Linux, in place of any window-manager frame.
 */
export const defaultSize = { width: 1280, height: 820 }
export const minimumSize = { width: 980, height: 640 }
/** The native title bar's height: macOS's standard bar, or GTK's 31-point row and its divider. */
export const titleBarHeight = 32

/** PlayhouseAppIdentity.windowTitle: PLAYHOUSE_WINDOW_TITLE, else "Playhouse — <worktree label>", else Playhouse. */
export function windowTitle(environment: NodeJS.ProcessEnv = process.env, packaged = false): string {
  if (packaged) return 'Playhouse'
  const explicit = environment.PLAYHOUSE_WINDOW_TITLE?.trim()
  if (explicit) return explicit
  const label = environment.PLAYHOUSE_WORKTREE_LABEL?.trim()
  return label ? `Playhouse — ${label}` : 'Playhouse'
}

export type SavedFrame = { x: number; y: number; width: number; height: number; maximized: boolean }

export function parseFrame(value: unknown): SavedFrame | undefined {
  const frame = value as Partial<SavedFrame> | undefined
  if (!frame || typeof frame !== 'object') return undefined
  const numbers = [frame.x, frame.y, frame.width, frame.height]
  if (!numbers.every(number => typeof number === 'number' && Number.isFinite(number))) return undefined
  return { x: frame.x!, y: frame.y!, width: frame.width!, height: frame.height!, maximized: frame.maximized === true }
}

/**
 * The bounds to reopen at: the saved frame, at least the minimum size, if enough of it lands on a
 * connected display's work area to grab its title bar (as AppKit restores a frame autosave);
 * otherwise the default size, centered by Electron.
 */
export function restoredBounds(saved: SavedFrame | undefined, displays: Rectangle[] = screen.getAllDisplays().map(display => display.workArea)):
  Partial<Rectangle> & { width: number; height: number } {
  if (!saved) return { ...defaultSize }
  const width = Math.max(minimumSize.width, Math.round(saved.width))
  const height = Math.max(minimumSize.height, Math.round(saved.height))
  const titleBar = { x: Math.round(saved.x), y: Math.round(saved.y), width, height: titleBarHeight }
  const visible = displays.some(area => {
    const overlapX = Math.min(titleBar.x + titleBar.width, area.x + area.width) - Math.max(titleBar.x, area.x)
    const overlapY = Math.min(titleBar.y + titleBar.height, area.y + area.height) - Math.max(titleBar.y, area.y)
    return overlapX >= 80 && overlapY >= titleBarHeight / 2
  })
  return visible ? { x: titleBar.x, y: titleBar.y, width, height } : { width, height }
}

/** Saves the window's frame (its unmaximized bounds) whenever it settles after a move or resize, and as it closes. */
export function trackFrame(window: BrowserWindow, save: (frame: SavedFrame) => void) {
  let timer: NodeJS.Timeout | undefined
  const record = () => {
    clearTimeout(timer)
    if (window.isDestroyed() || window.isMinimized() || window.isFullScreen()) return
    const bounds = window.isMaximized() ? window.getNormalBounds() : window.getBounds()
    save({ ...bounds, maximized: window.isMaximized() })
  }
  const settle = () => { clearTimeout(timer); timer = setTimeout(record, 400) }
  for (const event of ['resize', 'move', 'maximize', 'unmaximize'] as const) window.on(event as 'resize', settle)
  window.on('close', record)
}

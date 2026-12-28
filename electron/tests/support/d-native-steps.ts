/**
 * Steps the native cases drive outside the page: the real pointer and its help tags, and the menu bar of an app no Playwright launch owns. The pointer and menu bar steps
 * are macOS only and need the app-focus lock, as support/screen.ts's do.
 */
import { spawnSync } from 'node:child_process'
import { automation, systemUI } from './screen'

/** Clicks a screen point with real mouse events, leaving the pointer there. */
export function clickPointer(x: number, y: number) {
  automation(`ObjC.import('CoreGraphics')
    for (const type of [$.kCGEventMouseMoved, $.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp]) {
      $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent(null, type, $.CGPointMake(${x}, ${y}), $.kCGMouseButtonLeft))
      delay(0.05)
    }
    JSON.stringify(true)`)
}

/** How many of a process's windows are on the screen; AppKit draws a help tag in a window of its own. */
export function onScreenWindowCount(pid: number): number {
  return automation(`ObjC.import('CoreGraphics')
    const windows = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID)))
    JSON.stringify(windows.filter(window => window.kCGWindowOwnerPID === ${pid} && window.kCGWindowAlpha > 0).length)`)
}

/** The process listening on a debugging port: an app the update installer reopened. */
export function processListeningOn(port: number): number {
  const result = spawnSync('lsof', ['-nP', `-iTCP:${port}`, '-sTCP:LISTEN', '-t'], { encoding: 'utf8' })
  const pid = Number(result.stdout.trim().split('\n')[0])
  if (!pid) throw Error(`No process listens on ${port}: ${result.stderr}`)
  return pid
}

/** Chooses Settings… from the app menu of a process, in the real menu bar. */
export function openSettingsFromMenuBar(pid: number) {
  systemUI('front', pid)
  systemUI('app-menu-item', pid, 'Settings…')
}

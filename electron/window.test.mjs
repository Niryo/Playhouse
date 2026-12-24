import { test } from 'node:test'
import assert from 'node:assert/strict'
import { defaultSize, minimumSize, parseFrame, restoredBounds, windowTitle } from './out/wire/src/main/window.js'

// The main window's saved-frame restoration (window.ts), which the Playwright window-chrome case
// checks end to end for a frame on a display; these check the frames no display shows.
const display = [{ x: 0, y: 0, width: 1920, height: 1175 }]

test('with no saved frame the window opens at the default size', () => {
  assert.deepEqual(restoredBounds(undefined, display), defaultSize)
})

test('a saved frame on a display reopens where and as large as it was', () => {
  assert.deepEqual(restoredBounds({ x: 40, y: 60, width: 1100, height: 700, maximized: false }, display),
    { x: 40, y: 60, width: 1100, height: 700 })
})

test('a saved frame below the minimum size grows to it', () => {
  assert.deepEqual(restoredBounds({ x: 10, y: 10, width: 200, height: 100, maximized: false }, display),
    { x: 10, y: 10, ...minimumSize })
})

test('a frame whose title bar no display shows reopens centered, keeping its size', () => {
  // On a display that has since been disconnected.
  assert.deepEqual(restoredBounds({ x: 3000, y: 100, width: 1100, height: 700, maximized: false }, display), { width: 1100, height: 700 })
  // Above the work area, with the title bar out of reach.
  assert.deepEqual(restoredBounds({ x: 100, y: -500, width: 1100, height: 700, maximized: false }, display), { width: 1100, height: 700 })
  // Only a sliver of its title bar on the display's edge.
  assert.deepEqual(restoredBounds({ x: 1860, y: 100, width: 1100, height: 700, maximized: false }, display), { width: 1100, height: 700 })
})

test('a malformed saved frame is ignored', () => {
  assert.equal(parseFrame({ x: 'a', y: 0, width: 1, height: 1 }), undefined)
  assert.equal(parseFrame(null), undefined)
  assert.deepEqual(parseFrame({ x: 1, y: 2, width: 3, height: 4, maximized: true }), { x: 1, y: 2, width: 3, height: 4, maximized: true })
})

test('the window title follows the app identity', () => {
  assert.equal(windowTitle({ PLAYHOUSE_WORKTREE_LABEL: 'Feature' }), 'Playhouse — Feature')
  assert.equal(windowTitle({ PLAYHOUSE_WINDOW_TITLE: 'Custom', PLAYHOUSE_WORKTREE_LABEL: 'Feature' }), 'Custom')
  assert.equal(windowTitle({}), 'Playhouse')
  assert.equal(windowTitle({ PLAYHOUSE_WORKTREE_LABEL: 'Feature' }, true), 'Playhouse')
})

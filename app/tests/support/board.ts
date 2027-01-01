import type { Locator, Page } from '@playwright/test'
import { join } from 'node:path'
import { decodePNG, pixel, type Bitmap } from './pixels'
import { captureDirectory, expect, type Playhouse } from './playhouse'

/**
 * The board helpers the native UI cases share (PlayhouseUITestSupport02/04): a column's key,
 * a card found by its title inside a column, the Waiting Response tint sample, card drags and
 * the luminance comparisons the native pixel checks use.
 */

/**
 * The status sounds a task has played, in order. Task IDs are compared without case, as
 * LinuxUISupportBoard.statusSounds does, since Linux Foundation may print UUIDs in lower case.
 */
export const statusSounds = (playhouse: Playhouse, taskID: string): string[] => playhouse.diagnostics()
  .filter(event => event.event === 'task.status_sound.played' && String(event.taskID).toUpperCase() === taskID.toUpperCase())
  .map(event => event.sound as string)

export const columnKey = (status: string) => status.toLowerCase().replaceAll(' ', '-')

/** A board card by its title: its accessible name, as XCUITest's `buttons[title]`. */
export const card = (scope: Page | Locator, title: string) => scope.getByRole('button', { name: title, exact: true })

/** assertTaskVisible: leaves an open task first, then finds the card in its column. */
export async function expectTaskIn(page: Page, title: string, status: string) {
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    // A back press the caller just made disables the button while the task saves and closes, then
    // removes it: press it only when no close is under way, and wait for the board either way.
    if (await back.isEnabled().catch(() => false)) await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
  const column = page.getByTestId(`column-${columnKey(status)}`)
  await expect(column, `Missing ${status} column.`).toBeVisible({ timeout: 5_000 })
  await expect(card(column, title), `${title} is not in ${status}.`).toBeVisible({ timeout: 8_000 })
}

/**
 * Waits for transitions to finish. Spinners never do, nor does a running task's CPU meter: each
 * one-second sample starts its 1.2-second transition again while the load changes.
 */
async function waitForTransitions(page: Page) {
  await page.waitForFunction(() => document.getAnimations().every(animation => animation.playState !== 'running' ||
    animation.effect?.getTiming().iterations === Infinity || (animation.effect as KeyframeEffect | null)?.target?.matches('.meter-fill')))
}

/** The window captured once transitions finish, for the case's evidence. */
export async function attachScreenshot(page: Page, caseID: string, name: string) {
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  await waitForTransitions(page)
  await page.screenshot({ path: join(captureDirectory(caseID), `${name}.png`) })
}

/**
 * The open popover with its arrow and shadow, which are drawn outside its body's box: the
 * body grown by `margin` on every side, kept inside the window.
 */
export async function attachPopoverScreenshot(page: Page, popover: Locator, caseID: string, name: string, margin = 44) {
  await waitForTransitions(page)
  const frame = (await popover.boundingBox())!
  const size = page.viewportSize() ?? await page.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  const x = Math.max(0, frame.x - margin), y = Math.max(0, frame.y - margin)
  const clip = { x, y, width: Math.min(size.width, frame.x + frame.width + margin) - x, height: Math.min(size.height, frame.y + frame.height + margin) - y }
  await page.screenshot({ path: join(captureDirectory(caseID), `${name}.png`), clip })
}

export async function attachElementScreenshot(locator: Locator, caseID: string, name: string) {
  // A view rebuilt while it is captured (a draft save renders its atoms again) is captured afresh.
  for (let attempt = 1; ; attempt++) {
    try {
      await locator.screenshot({ path: join(captureDirectory(caseID), `${name}.png`), animations: 'disabled' })
      return
    } catch (error) {
      if (attempt >= 3 || !String(error).includes('not attached to the DOM')) throw error
    }
  }
}

/** columnPurpleness: the mean of (red + blue) / 2 − green along a strip near the column's top. */
export async function columnPurpleness(column: Locator, container: Locator): Promise<number> {
  const box = (await column.boundingBox())!
  const area = (await container.boundingBox())!
  expect(box.y + 10 <= area.y + area.height && box.y >= area.y, `${await column.getAttribute('data-testid')}'s strip is visible.`).toBe(true)
  const bitmap = decodePNG(await column.screenshot({ scale: 'css' }))
  let total = 0, samples = 0
  for (let y = 4; y < 10; y++) {
    for (let fraction = 0.2; fraction <= 0.8001; fraction += 0.05) {
      const [r, g, b] = pixel(bitmap, Math.floor(bitmap.width * fraction), y)
      total += ((r + b) / 2 - g) / 255
      samples++
    }
  }
  return total / samples
}

/** The luminance of each pixel in a page region, 0…1, for the native largestLuminanceChange. */
export async function luminance(page: Page, clip: { x: number; y: number; width: number; height: number }): Promise<number[]> {
  const bitmap: Bitmap = decodePNG(await page.screenshot({ clip, scale: 'css' }))
  const values: number[] = []
  for (let y = 0; y < bitmap.height; y++) {
    for (let x = 0; x < bitmap.width; x++) {
      const [r, g, b] = pixel(bitmap, x, y)
      values.push((0.2126 * r + 0.7152 * g + 0.0722 * b) / 255)
    }
  }
  return values
}

export const largestLuminanceChange = (a: number[], b: number[]) =>
  a.reduce((largest, value, index) => Math.max(largest, Math.abs(value - (b[index] ?? value))), 0)

/**
 * Drags a card with the HTML drag and drop the board uses, onto `target` (a column or the Done
 * drawer, which opens as the drag starts), as the native dragTaskToDone and column drags.
 */
export async function dragCard(page: Page, source: Locator, target: () => Locator, ready?: (destination: Locator) => Promise<void>) {
  const from = (await source.boundingBox())!
  await page.mouse.move(from.x + from.width / 2, from.y + 16)
  await page.mouse.down()
  // Chromium starts the drag after the pointer moves a few points.
  await page.mouse.move(from.x + from.width / 2 + 8, from.y + 24, { steps: 4 })
  const destination = target()
  await expect(destination).toBeVisible()
  await ready?.(destination)
  const to = (await destination.boundingBox())!
  await page.mouse.move(to.x + to.width / 2, to.y + to.height / 2, { steps: 12 })
  await page.mouse.move(to.x + to.width / 2 + 2, to.y + to.height / 2 + 2, { steps: 2 })
  await page.mouse.up()
}

/** The board's alert or confirmation (shell/Alert.svelte), named by its title. */
export const alertNamed = (page: Page, title: string) => page.getByRole('alertdialog', { name: title, exact: true })

/** dragTaskToDone: drags the card to the window's trailing edge, where the Done drawer opens. */
export async function dragToDone(page: Page, source: Locator) {
  await expect(page.getByTestId('board-columns-scroll-view')).toBeVisible()
  await expect(page.getByTestId('task-done-drop-target'), 'The Done drawer should always be present at the board edge.').toBeAttached()
  await dragCard(page, source, () => page.getByTestId('task-done-drop-target'), async drawer => {
    // The drawer slides open once the drag starts; aim at where it comes to rest.
    await expect(drawer, 'Dragging a card the Done drawer accepts should open it.').toHaveAttribute('data-accessibility-value', 'Open')
    let previous = -1
    await expect.poll(async () => {
      const x = (await drawer.boundingBox())!.x
      const settled = Math.abs(x - previous) < 0.5
      previous = x
      return settled
    }, { timeout: 3_000, intervals: [60], message: 'The opening Done drawer should come to rest.' }).toBe(true)
  })
}

/** assertDoneDrawerResting: only a sliver near the window edge, left of the board's scroller. */
export async function expectDoneDrawerResting(page: Page, moment: string) {
  const drawer = page.getByTestId('task-done-drop-target')
  await expect(drawer, `The Done drawer should exist ${moment}.`).toBeAttached()
  await expect(drawer).toHaveAttribute('data-accessibility-value', 'Resting')
  const width = await page.evaluate(() => innerWidth)
  await expect.poll(async () => (await drawer.boundingBox())!.x, { timeout: 3_000, message: `The Done drawer should rest as a sliver near the window edge ${moment}.` })
    .toBeGreaterThanOrEqual(width - 24)
  expect((await drawer.boundingBox())!.x, `The Done drawer must leave the window edge to the board scroller ${moment}.`).toBeLessThanOrEqual(width - 14)
  const viewport = page.getByTestId('board-columns-scroll-view')
  const board = (await viewport.boundingBox())!
  expect(board.x + board.width, `The board, and so its vertical scroller, must reach the window edge ${moment}.`).toBeGreaterThanOrEqual(width - 1)
  // In a window narrower than the columns the board scrolls sideways; at its trailing end the
  // gutter left for the drawer keeps the last column clear of it. The scroll is put back after.
  const lastColumn = page.getByTestId('column-review')
  if (await lastColumn.count() === 0) return
  const restore = await viewport.evaluate(element => element.scrollLeft)
  await page.mouse.move(board.x + board.width / 2, board.y + board.height / 2)
  await page.mouse.wheel(4_000, 0)
  try {
    await expect.poll(async () => {
      const column = (await lastColumn.boundingBox())!
      return (await drawer.boundingBox())!.x - (column.x + column.width)
    }, { timeout: 3_000, message: `The Done drawer must sit beside the board columns, never over them ${moment}.` }).toBeGreaterThanOrEqual(0)
  } finally {
    await page.mouse.wheel(-8_000, 0)
    if (restore > 0) await page.mouse.wheel(restore, 0)
  }
}

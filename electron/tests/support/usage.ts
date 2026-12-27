import { existsSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { decodePNG } from './pixels'
import { card } from './board'
import { expect, type Playhouse } from './playhouse'

/**
 * Token Stats, raw input and the task card's usage indicators (PlayhouseUITests+Cases25, 26 and
 * 30): the helpers the native cases share (openTokenStats, showTokenStatsSection,
 * revealRawInputRow, isGreen/RedDominant, assertHoverEmphasis), ported to the Electron window.
 */

export async function open(playhouse: Playhouse): Promise<{ app: ElectronApplication; page: Page }> {
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 30_000 })
  return { app, page }
}

/** accessibleLabelOrValue: an element's accessible name, else its text. */
export async function textOf(locator: Locator): Promise<string> {
  if (!(await locator.count())) return ''
  return locator.first().evaluate(node => node.getAttribute('aria-label') ?? (node as HTMLElement).innerText.trim())
}

/** assertText: waits until the element reads `text`. */
export async function expectText(page: Page, id: string, text: string, timeout = 10_000) {
  await expect.poll(() => textOf(page.getByTestId(id)), { timeout, message: `${id} should read ${text}` }).toBe(text)
}

/** openTokenStats: the card's context menu's Token Stats, which opens on Overview. */
export async function openTokenStats(page: Page, title: string) {
  await card(page, title).click({ button: 'right' })
  const item = page.getByTestId('token-stats-task-menu-item')
  await expect(item, 'The task context menu should offer Token Stats.').toBeVisible({ timeout: 5_000 })
  await item.click()
  await expect(page.getByTestId('token-stats-section-overview'), 'Token Stats opens on its Overview section.').toBeVisible({ timeout: 10_000 })
}

/** showTokenStatsSection: wasters, tools, overhead or overview. */
export async function showSection(page: Page, section: string) {
  const tab = page.getByTestId(`token-stats-section-${section}`)
  await expect(tab, `Token Stats should offer its ${section} section.`).toBeVisible({ timeout: 5_000 })
  await tab.click()
}

/** revealRawInputRow: scrolls the raw input list until the row sits inside it. */
export async function revealRawInputRow(page: Page, id: string) {
  const row = page.getByTestId(id)
  const list = page.getByTestId('raw-input-list')
  await expect(list).toBeVisible({ timeout: 10_000 })
  for (let attempt = 0; attempt < 40 && !(await row.count()); attempt++) {
    await list.hover()
    await page.mouse.wheel(0, 600)
    await page.waitForTimeout(100)
  }
  await expect(row, `${id} should be on screen after scrolling the list.`).toBeAttached({ timeout: 5_000 })
  await row.scrollIntoViewIfNeeded()
  await expect(row).toBeInViewport()
}

/**
 * isGreenDominant / isRedDominant: more than four pixels of the element (or its left-hand
 * `leftEdgeFraction`) read clearly green (or red) on the heatmap.
 */
export async function dominantPixels(locator: Locator, hue: 'green' | 'red', leftEdgeFraction = 1): Promise<number> {
  if (!(await locator.count())) return 0
  const bitmap = decodePNG(await locator.screenshot({ scale: 'css', animations: 'disabled' }))
  const maxX = Math.max(1, Math.round(bitmap.width * leftEdgeFraction))
  let count = 0
  for (let y = 0; y < bitmap.height; y++) {
    for (let x = 0; x < maxX; x++) {
      const index = (y * bitmap.width + x) * 4
      const red = bitmap.rgba[index] / 255, green = bitmap.rgba[index + 1] / 255
      if (hue === 'green' ? green > red + 0.15 : red > green + 0.15) count++
    }
  }
  return count
}

export async function expectDominant(locator: Locator, hue: 'green' | 'red', message: string, leftEdgeFraction = 1) {
  await expect.poll(() => dominantPixels(locator, hue, leftEdgeFraction), { timeout: 10_000, message }).toBeGreaterThan(4)
}

/**
 * assertHoverEmphasis: with the pointer parked elsewhere, hovering just inside the control's
 * leading edge (its outer padding) visibly changes it (as pull-requests.spec.ts checks).
 */
export async function expectHoverEmphasis(page: Page, control: Locator) {
  await control.scrollIntoViewIfNeeded()
  const [width, height] = await page.evaluate(() => [innerWidth, innerHeight])
  await page.mouse.move(width / 2, height * 0.97)
  await page.waitForTimeout(300)
  const resting = await hoverFill(control)
  const before = decodePNG(await control.screenshot({ scale: 'css', animations: 'disabled' }))
  const box = (await control.boundingBox())!
  let changed = 0
  for (let attempt = 0; attempt < 6 && changed <= 5; attempt++) {
    if (attempt > 0) {
      await page.mouse.move(width / 2, height * 0.97)
      await page.waitForTimeout(250 * attempt)
      await control.hover({ position: { x: box.width * 0.06, y: box.height / 2 } })
    } else {
      await page.mouse.move(box.x + box.width * 0.06, box.y + box.height / 2)
    }
    await page.waitForTimeout(250)
    const hovered = await hoverFill(control)
    if (hovered.hovered && hovered.fill !== resting.fill) { changed = Infinity; break }
    const after = decodePNG(await control.screenshot({ scale: 'css', animations: 'disabled' }))
    changed = 0
    for (let index = 0; index < Math.min(before.rgba.length, after.rgba.length); index += 4) {
      const difference = Math.max(...[0, 1, 2].map(channel => Math.abs(before.rgba[index + channel] - after.rgba[index + channel])))
      if (difference / 255 > 0.08) changed++
    }
  }
  expect(changed, 'Hovering the control should visibly change its appearance.').toBeGreaterThan(5)
}

const hoverFill = (control: Locator) => control.evaluate(element => {
  const surface = element.querySelector('.emphasis') ?? element
  const style = getComputedStyle(surface)
  return { hovered: element.matches(':hover'), fill: `${style.backgroundColor} ${style.transform}` }
})

/** Reads the system clipboard in the main process. */
export const clipboardText = (app: ElectronApplication) => app.evaluate(({ clipboard }) => clipboard.readText())
export const clearClipboard = (app: ElectronApplication) => app.evaluate(({ clipboard }) => clipboard.clear())

/**
 * The Codex fixture holds an ordinary turn open until Playhouse reports its outcome, exactly as
 * complete_fixture_turn drives it in the CLI/XPC suite: hold, report completed, release.
 */
export async function completeHeldCodexTurn(playhouse: Playhouse, executable: string, taskID: string, message: string) {
  const hold = executable + '.hold-release', active = executable + '.turn-active', release = executable + '.turn-release'
  writeFileSync(hold, '')
  rmSync(active, { force: true }); rmSync(release, { force: true })
  const running = playhouse.startCLI({}, 'conversation', 'send', taskID, '--message', message, '--answer', 'color=Blue', '--answer', 'token=fixture-secret')
  try {
    await expect.poll(() => existsSync(active), { timeout: 10_000, message: 'The fixture should hold the turn open for a CLI outcome report.' }).toBe(true)
    expect(playhouse.cli('task', 'outcome', taskID, 'completed').outcome).toBe('completed')
    writeFileSync(release, 'Release the completed fixture turn.\n')
    const finished = await running.finish()
    expect(finished.status, `The held turn should finish: ${finished.stdout} ${finished.stderr}`).toBe(0)
  } finally {
    if (running.running) writeFileSync(release, 'Release the active turn.\n')
    for (const marker of [active, release, hold]) rmSync(marker, { force: true })
  }
}

/**
 * runClaudeTokenWasteTurn: one Claude fixture turn whose session file logs every request
 * (write_waste_session in scripts/fixtures/claude-code-fixture.py), with the window reading the
 * same Claude config folder the turn wrote to: the CLI forwards CLAUDE_CONFIG_DIR, the window's
 * own requests take PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR.
 */
export async function runClaudeTokenWasteTurn(playhouse: Playhouse, title: string, fixture = 'claude-fixture-ui-token-waste',
  message = 'Show token waste.') {
  useClaudeConfig(playhouse, fixture)
  const { app, page } = await open(playhouse)
  const taskID = playhouse.cli<{ id: string }>('task', 'create', '--title', title, '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  await expect(card(page, title)).toBeVisible({ timeout: 10_000 })
  playhouse.cli('conversation', 'send', taskID, '--message', message)
  return { app, page, taskID }
}

export function useClaudeConfig(playhouse: Playhouse, fixture: string) {
  const config = join(playhouse.dataDirectory, 'claude-config')
  Object.assign(playhouse.env, {
    PLAYHOUSE_E2E_CLAUDE_EXECUTABLE: playhouse.claudeFixture(fixture), CLAUDE_CONFIG_DIR: config, PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR: config
  })
}

/** WasteFixture.logLength: the fixture log's length as the app formats it (WASTE_LOG in the fixture). */
export function wasteLogLength(): string {
  let length = 0
  const two = (value: number) => String(value).padStart(2, '0'), four = (value: number) => String(value).padStart(4, '0')
  for (let index = 1; index <= 1000; index++) {
    const time = `2026-11-03T10:${two(Math.floor(index / 60) % 60)}:${two(index % 60)}Z`
    const marker = index === 900 ? 'NEEDLE-42 ' : ''
    length += [...`${time} INFO fixture log line ${four(index)} ${marker}request ok path=/api/orc/builds/${four(index)}\n`].length
  }
  return length.toLocaleString('en-US')
}

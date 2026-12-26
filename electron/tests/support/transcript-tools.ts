import { existsSync, writeFileSync } from 'node:fs'
import type { Locator, Page } from '@playwright/test'
import { expect, type Playhouse } from './playhouse'
import { revealWholeTranscript, wheel } from './transcript'

/**
 * The native tool-call and activity helpers (PlayhouseUITestSupport01/02) for the Electron
 * transcript: finding a row the virtualized transcript may not have mounted yet, bringing it into
 * view, opening a tool-call group or the latest turn's disclosure, and waiting on fixture markers.
 */

export const disclosure = (page: Page) => page.getByTestId('codex-activity-disclosure')
export const activityDetails = (page: Page) => page.getByTestId('codex-activity-details')
export const thinking = (page: Page) => page.getByTestId('codex-activity-thinking')

/** The disclosure's accessibility value: "Expanded, down chevron" or "Collapsed, right chevron". */
export const disclosureValue = async (page: Page) =>
  (await disclosure(page).count()) ? (await disclosure(page).first().getAttribute('data-accessibility-value')) ?? '' : ''

/** A control's accessibility value (a group's "collapsed" or "expanded"). */
export const valueOf = async (locator: Locator) =>
  (await locator.count()) ? (await locator.first().getAttribute('data-accessibility-value')) ?? '' : ''

/** An element's accessible label (aria-label), or its text when it has none (XCUIElement.label). */
export async function labelOf(locator: Locator): Promise<string> {
  if (!(await locator.count())) return ''
  const element = locator.first()
  return (await element.getAttribute('aria-label')) ?? (await element.innerText()).trim()
}

/** label + value + text, as the native `text(of:)` reads an element. */
export async function textOf(locator: Locator): Promise<string> {
  if (!(await locator.count())) return ''
  const element = locator.first()
  return [await element.getAttribute('aria-label'), await element.getAttribute('data-accessibility-value'), await element.innerText()]
    .filter(Boolean).join(' ')
}

/** A transcript message showing `text` (the native `visibleText`, a group whose label contains it). */
export const messageWithText = (page: Page, text: string) =>
  page.locator('[data-testid^="assistant-message-"], [data-testid^="user-message-"]').filter({ hasText: text }).first()

/** Scrolls the element into the transcript's view once it is mounted (bringIntoTranscriptViewport). */
export async function reveal(locator: Locator) {
  // A row the virtualizer remounts while the settled turn's page is applied detaches the element
  // being scrolled to; the locator finds the new one on the next try.
  for (let attempt = 0; ; attempt++) {
    try {
      await locator.first().scrollIntoViewIfNeeded({ timeout: 5_000 })
      break
    } catch (error) {
      if (attempt >= 2 || !String(error).includes('not attached')) throw error
    }
  }
  await locator.first().page().waitForTimeout(80)
}

/**
 * scrollTranscriptUntilExists: the virtualized transcript mounts only rows near the viewport, so
 * this scrolls down, then up, until the element is mounted, then brings it into view.
 */
export async function scrollTranscriptUntilExists(page: Page, locator: Locator, timeout = 1_000): Promise<boolean> {
  const found = async () => {
    try { await locator.first().waitFor({ state: 'attached', timeout }) } catch { return false }
    await reveal(locator)
    return (await locator.count()) > 0
  }
  if (await found()) return true
  for (const delta of [300, -300]) {
    for (let attempt = 0; attempt < 60; attempt++) {
      await wheel(page, delta)
      if (await locator.count() && await found()) return true
    }
  }
  return false
}

/** revealWholeTranscript as a check: true once every page is loaded. */
export async function revealAllMessages(page: Page, timeout = 60_000): Promise<boolean> {
  try { await revealWholeTranscript(page, timeout); return true } catch { return false }
}

/** openToolCallGroup: brings the group into view and expands it when collapsed. */
export async function openToolCallGroup(page: Page, testID: string) {
  const group = page.getByTestId(testID)
  expect(await scrollTranscriptUntilExists(page, group), `Tool call group should be in the transcript: ${testID}`).toBe(true)
  if (await valueOf(group) === 'collapsed') {
    await reveal(group)
    await group.first().click()
    await expect.poll(() => valueOf(group), { timeout: 5_000 }).toBe('expanded')
  }
}

/** expandActivityDetails: opens the latest turn's disclosure when it is collapsed. */
export async function expandActivityDetails(page: Page, timeout = 10_000): Promise<boolean> {
  const control = disclosure(page)
  if (!(await scrollTranscriptUntilExists(page, control))) return false
  const deadline = Date.now() + timeout
  while (Date.now() < deadline) {
    const value = await disclosureValue(page)
    if (value.startsWith('Expanded')) return true
    if (value.startsWith('Collapsed')) {
      await reveal(control)
      await control.first().click()
    }
    await page.waitForTimeout(150)
  }
  return (await disclosureValue(page)).startsWith('Expanded')
}

/** expandLatestWorkedFor: waits for Worked for, then opens it. */
export async function expandLatestWorkedFor(page: Page): Promise<boolean> {
  try {
    await expect(page.getByTestId('codex-worked-duration')).toBeAttached({ timeout: 15_000 })
  } catch { return false }
  if (!(await expandActivityDetails(page))) return false
  try {
    await expect(activityDetails(page)).toBeAttached({ timeout: 5_000 })
    return true
  } catch { return false }
}

export const exists = (path: string) => existsSync(path)
export const touch = (path: string, contents = '') => writeFileSync(path, contents)

/** Waits for a fixture's marker file. */
export async function waitForFile(path: string, timeout: number, message: string) {
  await expect.poll(() => existsSync(path), { timeout, message }).toBe(true)
}

/**
 * Whether the task's provider thread still runs (the native turnIsActive): true until the task
 * knows its thread, then while the runtime lists it.
 */
export function turnIsActive(playhouse: Playhouse, taskID: string, provider: 'claude' | 'codex'): boolean {
  const task = playhouse.cli('task', 'get', taskID)
  const thread = task?.[provider === 'claude' ? 'claudeSessionID' : 'codexThreadID']
  if (typeof thread !== 'string') return true
  const runtime = playhouse.cli('conversation', 'runtime')
  return (runtime?.activeThreadIDs ?? []).includes(thread)
}

/** noTurnIsRunning: the daemon runs no conversation turn. */
export const noTurnIsRunning = (playhouse: Playhouse) => (playhouse.cli('conversation', 'runtime').turns?.length ?? 0) === 0

/** Element frame helpers: the top and bottom of a locator's box (undefined when not laid out). */
export async function frame(locator: Locator) {
  return (await locator.first().boundingBox()) ?? undefined
}

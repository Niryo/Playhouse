import type { Page } from '@playwright/test'
import { expect } from './playhouse'

/**
 * openMonitors (PlayhouseUITestSupport): the board sidebar's Monitors entry opens its popover,
 * which lists each monitor's status (`monitor-status-<id>`) and unread badge (`monitor-unread-<id>`).
 */
export async function openMonitors(page: Page) {
  if (await page.getByTestId('monitor-new').isVisible()) return
  const back = page.getByTestId('back-to-board-button')
  if (await back.isVisible()) {
    await back.click()
    await expect(page.getByTestId('board-title')).toBeVisible()
  }
  const sidebar = page.getByTestId('monitors-sidebar')
  await expect(sidebar, 'The board sidebar shows the Monitors entry.').toBeVisible({ timeout: 10_000 })
  await sidebar.click()
  await expect(page.getByTestId('monitor-new'), 'The Monitors entry opens its popover.').toBeVisible({ timeout: 5_000 })
}

/** Closes the Monitors popover with its entry, as the native cases click the sidebar entry again. */
export async function closeMonitors(page: Page) {
  if (!(await page.getByTestId('monitor-new').isVisible())) return
  await page.getByTestId('monitors-sidebar').click()
  await expect(page.getByTestId('monitor-new')).toHaveCount(0, { timeout: 5_000 })
}

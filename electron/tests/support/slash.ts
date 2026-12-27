/** The composer's / command menu helpers the slash cases share (PlayhouseUITests+Cases32's slashRows, clickRow and clearComposer). */
import type { Page } from '@playwright/test'
import { expect } from './playhouse'

export const composer = (page: Page) => page.getByTestId('message-composer')
export const composerValue = async (page: Page) => (await composer(page).getAttribute('data-accessibility-value')) ?? ''
/** isModeOn: the Plan or Goal toggle reports itself on. */
export const isModeOn = async (page: Page, id: string) => (await page.getByTestId(id).getAttribute('data-accessibility-value')) === 'On'

/** The command menu's rows, top to bottom, by command name. */
export async function slashRows(page: Page): Promise<string[]> {
  const entries: { name: string; y: number }[] = []
  for (const row of await page.locator('[data-testid^="slash-command-"]').all()) {
    const box = await row.boundingBox()
    const id = await row.getAttribute('data-testid')
    if (box && id) entries.push({ name: id.slice('slash-command-'.length), y: box.y })
  }
  return entries.sort((a, b) => a.y - b.y).map(entry => entry.name)
}

export async function clearComposer(page: Page) {
  await composer(page).click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await expect.poll(() => composerValue(page), { timeout: 5_000 }).toBe('')
}

/** A real click at the row's center, as the native case clicks the floating menu's rows. */
export async function clickRow(page: Page, testID: string) {
  const row = page.getByTestId(testID)
  await expect(row, `${testID} shows.`).toBeVisible({ timeout: 10_000 })
  await row.click({ force: true })
}

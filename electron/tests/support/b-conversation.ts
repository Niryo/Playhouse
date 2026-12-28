import type { Locator, Page } from '@playwright/test'
import { decodePNG, pixel } from './pixels'
import { expect } from './playhouse'

/**
 * Steps the conversation specs share: an agent's read-only window over its parent conversation
 * (subagent-conversation-panel), and the blue glyphs of a reply's comment label.
 */

export const agentWindow = (page: Page) => page.getByTestId('subagent-conversation-panel')

/**
 * How many matches a reader or assistive technology can reach: neither inert nor hidden from
 * accessibility, as XCUITest's `exists` sees them. The native conversation is accessibilityHidden
 * under an open agent window (TaskConversationPanels.conversationPanel).
 */
const exposedCount = (locator: Locator) =>
  locator.evaluateAll(elements => elements.filter(element => !element.closest('[inert], [aria-hidden="true"]') && element.checkVisibility()).length)

/** The open agent window is read only: it says so, and neither the parent's composer nor its Send is exposed. */
export async function expectReadOnlyAgentWindow(page: Page) {
  await expect(agentWindow(page).getByText('Read only', { exact: true })).toBeVisible()
  await expect.poll(() => exposedCount(page.getByTestId('message-composer')), {
    timeout: 5_000, message: 'The child conversation must not expose the parent composer.'
  }).toBe(0)
  await expect.poll(() => exposedCount(page.getByTestId('send-message-button')), {
    timeout: 5_000, message: 'The child conversation must not expose a send action.'
  }).toBe(0)
}

/** Back returns to the parent conversation. */
export async function closeAgentWindow(page: Page) {
  await page.getByTestId('subagent-back-button').click()
  await expect(agentWindow(page), 'Back should return to the parent conversation.').toHaveCount(0, { timeout: 5_000 })
}

/** The width and height, in device pixels, of the blue link glyphs in the element's screenshot (0 with none). */
export async function blueGlyphExtent(element: Locator): Promise<{ width: number; height: number }> {
  const image = decodePNG(await element.screenshot({ animations: 'disabled', caret: 'hide' }))
  let minX = image.width, maxX = -1, minY = image.height, maxY = -1
  for (let y = 0; y < image.height; y++) for (let x = 0; x < image.width; x++) {
    const [red, green, blue] = pixel(image, x, y)
    if (!(blue > 0.6 * 255 && blue > red + 0.25 * 255 && blue > green + 0.08 * 255)) continue
    minX = Math.min(minX, x); maxX = Math.max(maxX, x); minY = Math.min(minY, y); maxY = Math.max(maxY, y)
  }
  return { width: Math.max(0, maxX - minX), height: Math.max(0, maxY - minY) }
}

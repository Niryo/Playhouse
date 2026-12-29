import { attachElementScreenshot } from './support/board'
import { openCatalog, selectAtom } from './support/catalog'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's Card page (PlayhouseUITests+Cases30), running live in the daemon's plugin
 * runtime: the default content padding against an explicit zero, and onHover beside onPress.
 */

const CASE = 'test_plugin_card_uses_default_content_padding'
// case-contract: test_plugin_card_uses_default_content_padding | The Plugin Catalog's Card page gives a Card with no padding prop its 14-point default, while `padding: 0` removes it. `plugin render --page Card` omits the default common padding but keeps the explicit zero override on the second Card, and in the UI two otherwise identical cards have the same width while the default-padded card is 28 points taller; each card keeps its own content inside the surface. The Card raises onHover without taking the clicks that press it: `plugin render` lists onPress, onMenu and onHover on the first Card, whose readout starts at Hover: idle; an onHover true event turns it to Hover: hovering and false back to Hover: idle, each one commit, and a press between them still runs onPress (Pressed 1 times). In the UI the pointer in the Card's padding shows Hover: hovering, a click on its content while hovered runs onPress (Pressed 1 times), and moving the pointer away shows Hover: idle.
test('test_plugin_card_uses_default_content_padding', async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await selectAtom(catalog, 'Card')
  const defaultCard = catalog.getByTestId('card-demo'), zeroCard = catalog.getByTestId('card-zero-padding')
  await expect(defaultCard, 'The catalog Card omits padding and uses the default.').toBeVisible({ timeout: 10_000 })
  await expect(zeroCard, 'The comparison Card explicitly sets padding to zero.').toBeVisible({ timeout: 10_000 })
  const [paddedBox, zeroBox] = [(await defaultCard.boundingBox())!, (await zeroCard.boundingBox())!]
  expect(Math.abs(paddedBox.width - zeroBox.width), 'Both Cards have the same width and one-line content.').toBeLessThanOrEqual(1)
  expect(Math.abs(paddedBox.height - zeroBox.height - 28), 'With identical one-line content, the default Card adds 14 points on each vertical edge.')
    .toBeLessThanOrEqual(2)
  await expect(defaultCard, 'The card casts its faint shadow 2 points down.').toHaveCSS('box-shadow', /rgba\(0, 0, 0, 0\.035\) 0px 2px 9\.5px 0px/)
  expect(Math.abs(zeroBox.height - 35), 'A 13-point line (16), 6 of spacing and a 10-point line (13) make the unpadded card.').toBeLessThanOrEqual(0.5)
  await expect(catalog.getByTestId('card-meter').locator('.meter-fill'), "The meter mixes its colors in Oklab, as SwiftUI's gradient does.").toHaveCSS('background-image', /in oklab/)
  await attachElementScreenshot(defaultCard, CASE, 'Card atom: default 14-point content padding')
  await attachElementScreenshot(zeroCard, CASE, 'Card atom: explicit zero padding')

  // The pointer over the Card, its padding included, runs onHover, and a click on its content still runs onPress.
  const hover = catalog.getByTestId('card-hover'), pressed = catalog.getByTestId('card-pressed')
  await expect(hover).toBeVisible({ timeout: 5_000 })
  const viewport = catalog.viewportSize() ?? await catalog.evaluate(() => ({ width: innerWidth, height: innerHeight }))
  await catalog.mouse.move(viewport.width / 2, viewport.height * 0.98)
  await expect.poll(() => pluginText(hover), { timeout: 5_000 }).toBe('Hover: idle')
  await defaultCard.hover({ position: { x: paddedBox.width * 0.02, y: paddedBox.height / 2 } })
  await expect.poll(() => pluginText(hover), { timeout: 5_000, message: "The pointer in the Card's padding runs onHover." }).toBe('Hover: hovering')
  await defaultCard.click({ position: { x: paddedBox.width / 2, y: paddedBox.height / 2 } })
  await expect.poll(() => pluginText(pressed), { timeout: 5_000, message: "A click on the hovered Card's content runs onPress." }).toBe('Pressed 1 times')
  await attachElementScreenshot(defaultCard, CASE, 'Card atom: hovered and pressed')
  await catalog.mouse.move(viewport.width / 2, viewport.height * 0.98)
  await expect.poll(() => pluginText(hover), { timeout: 5_000, message: 'Leaving the Card runs onHover again.' }).toBe('Hover: idle')
})

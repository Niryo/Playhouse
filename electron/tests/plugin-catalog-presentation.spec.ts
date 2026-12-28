import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { openCatalog, selectAtom, showInCatalog } from './support/catalog'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's Modal, Popover, Page and SidePanel pages (PlayhouseUITests+Cases30), running
 * live in the daemon's plugin runtime. The native sheet adds its own top margin (13.5 points with a
 * zero inset); the Electron sheet has none, so the zero-inset override sits flush with the sheet.
 */

type Box = { x: number; y: number; width: number; height: number }

/** The element's box once its open/slide animation has settled (two equal reads 80 ms apart). */
async function settledBox(locator: Locator): Promise<Box> {
  // A busy renderer can hold the opening animation at one frame across two reads, so let it finish first.
  await locator.evaluate(async element => {
    const opening = document.getAnimations().filter(animation => (animation.effect as KeyframeEffect | null)?.target?.contains(element))
    await Promise.all(opening.map(animation => animation.finished.catch(() => undefined)))
  })
  let previous: Box | null = null
  for (let attempt = 0; attempt < 40; attempt++) {
    const box = await locator.boundingBox()
    if (box && previous && ['x', 'y', 'width', 'height'].every(key => Math.abs(box[key as keyof Box] - previous![key as keyof Box]) < 0.5)) return box
    previous = box
    await new Promise(resolve => setTimeout(resolve, 80))
  }
  throw new Error('The element never settled')
}

/** Whether a click at the element's center reaches it (XCUIElement.isHittable). */
const hittable = (locator: Locator) => locator.evaluate(element => {
  const rect = element.getBoundingClientRect()
  const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2)
  return hit != null && (element === hit || element.contains(hit))
})

const near = (actual: number, expected: number, accuracy: number) => Math.abs(actual - expected) <= accuracy

const CASE = 'test_plugin_presentation_atoms_open_modal_page_and_side_panel'
// case-contract: test_plugin_presentation_atoms_open_modal_page_and_side_panel | Plugins present UI the three ways the board does, each a controlled atom whose first child is what it is presented from and stays laid out as usual. On the Plugin Catalog's Modal page, the Open modal button runs onPress (Last: open) and opens a 320-point sheet over the window that starts with the standard header its title props describe (its icon, the Modal title and its subtitle, and a close button) above content that brings no padding of its own yet sits 24 points in from the sheet's edges (the default inset) and a default spacing below the header, with a Done button; Done closes it (Last: done), the header's close button closes it through onDismiss (Last: dismiss), and Escape closes it again through onDismiss. A Required choice Modal on the same page sets dismissible false (`plugin render` reports it, and omits dismissible on the first Modal): opened (Last: required open), its header has no close button and Escape leaves it open without running onDismiss, and only its own Choose button closes it (Last: required choose). On the Popover page the anchor opens a popover whose content, again with no padding of its own, is inset 14 points by default and spaced apart, and Escape dismisses it; a titled Modal and a second Popover each override inset to 0 and spacing to 4, which the UI geometry and `plugin render` tree both confirm. On the Page page, Open page (Last: open) slides a page over the whole 420 by 220 point view below it, covering that view's frame and showing its title, and its Back button closes it (Last: back), uncovering the view. On the same page, a Page with replace true takes the place of the 420 by 120 point view it replaces: Replace with page (Last: replace) shows the 360 by 100 point page at the same origin, with the replaced view absent from accessible controls and a click at its old opener leaving Last: replace, and the page's Back button closes it (Last: replace back), bringing the view back. On the SidePanel page, Open trailing (Last: open trailing) slides a 200-point panel as tall as the 480 by 240 point view below it in over that view's trailing edge, Open leading (Last: open leading) over its leading edge, and the panel's close button closes it (Last: close). `plugin render` keeps each atom's presented content in the tree after its first child, and opening or closing is one commit that updates only the presentation atom's props and the readout. `plugin render` reports the Modal's title, subtitle and icon with no inset or spacing set and the Popover's content with no Stack of its own, and an explicit inset and spacing override the defaults with no errors. Only a Modal raises onDismiss: a Page or SidePanel given an onDismiss handler, or a Modal, Page or SidePanel without isPresented or with a mistyped width or edge, or a mistyped Modal title or inset, Page replace or Popover spacing, is reported in errors.
test('test_plugin_presentation_atoms_open_modal_page_and_side_panel', async ({ playhouse }) => {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  const open = async (atom: string) => {
    await selectAtom(catalog, atom)
    await expect(catalog.getByTestId('plugin-error'), `The ${atom} page renders without errors.`).toHaveCount(0)
  }
  const last = (id: string) => pluginText(catalog.getByTestId(id))

  // Modal: a sheet over the window with the standard header and padded content, closed by its Done
  // button, its close button or Escape.
  await open('Modal')
  const modalLast = catalog.getByTestId('modal-last')
  const modalTitle = catalog.getByTestId('modal-demo-title')
  await expect(modalTitle, 'The modal starts closed.').toHaveCount(0)
  expect((await catalog.getByTestId('modal-open').boundingBox())!.width, "The Modal's width sizes its sheet, not the button it is presented from.")
    .toBeLessThan(200)
  await catalog.getByTestId('modal-open').click()
  await expect(modalTitle, 'Open modal presents the sheet with its standard header.').toBeVisible({ timeout: 5_000 })
  expect(await pluginText(modalLast)).toBe('Last: open')
  expect(await pluginText(modalTitle), "The header shows the Modal's title.").toBe('Modal title')
  const sheet = catalog.getByTestId('modal-demo')
  await expect(sheet, 'The modal is a dialog over the catalog window.').toHaveAttribute('role', 'dialog')
  const sheetBox = await settledBox(sheet)
  expect(Math.abs(sheetBox.width - 320), `The sheet is the modal's 320-point width: ${sheetBox.width}`).toBeLessThanOrEqual(1)
  const doneBox = (await catalog.getByTestId('modal-done').boundingBox())!
  expect(doneBox.x >= sheetBox.x && doneBox.x + doneBox.width <= sheetBox.x + sheetBox.width + 0.5
    && doneBox.y >= sheetBox.y && doneBox.y + doneBox.height <= sheetBox.y + sheetBox.height + 0.5, 'The Done button is in the sheet.').toBe(true)
  const modalSubtitle = sheet.getByText('A standard header over padded content', { exact: true })
  await expect(modalSubtitle, 'The header shows the subtitle.').toBeVisible()
  const [bodyBox, titleBox, subtitleBox, closeBox] = await Promise.all([catalog.getByTestId('modal-body'), modalTitle, modalSubtitle,
    catalog.getByTestId('modal-demo-close')].map(async element => (await element.boundingBox())!))
  expect(near(bodyBox.x - sheetBox.x, 24, 1.5), `The content is inset 24 points by default: ${JSON.stringify(bodyBox)} in ${JSON.stringify(sheetBox)}`).toBe(true)
  expect(near(titleBox.y - sheetBox.y, 24, 4), `The header is inset from the top too: ${JSON.stringify(titleBox)} in ${JSON.stringify(sheetBox)}`).toBe(true)
  expect(titleBox.x, "The header's icon sits before the title.").toBeGreaterThan(bodyBox.x + 20)
  expect(near(bodyBox.y - (subtitleBox.y + subtitleBox.height), 16, 2), 'The content follows the subtitle by the default 16-point spacing.').toBe(true)
  expect(near(sheetBox.x + sheetBox.width - (closeBox.x + closeBox.width), 24, 8), `The close button sits at the header's trailing inset: ${JSON.stringify(closeBox)}`).toBe(true)
  await attachScreenshot(catalog, CASE, 'Modal atom: standard header over padded content')
  await attachElementScreenshot(sheet, CASE, 'Modal atom: sheet content')
  await catalog.getByTestId('modal-done').click()
  await expect(modalTitle, 'Done closes the sheet through its handler.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(modalLast), { timeout: 5_000 }).toBe('Last: done')
  await catalog.getByTestId('modal-open').click()
  await expect(modalTitle, 'The modal opens again.').toBeVisible({ timeout: 5_000 })
  await catalog.getByTestId('modal-demo-close').click()
  await expect(modalTitle, "The header's close button runs onDismiss, which closes the sheet.").toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(modalLast), { timeout: 5_000 }).toBe('Last: dismiss')
  await catalog.getByTestId('modal-open').click()
  await expect(modalTitle, 'The modal opens again.').toBeVisible({ timeout: 5_000 })
  await expect.poll(() => pluginText(modalLast), { timeout: 5_000 }).toBe('Last: open')
  await catalog.keyboard.press('Escape')
  await expect(modalTitle, 'Escape runs onDismiss, which closes the sheet.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(modalLast), { timeout: 5_000 }).toBe('Last: dismiss')

  // The explicit override: inset 0 and spacing 4. The Electron sheet has no native top margin, so
  // the header sits at the sheet's top edge and the body 4 points below the header row.
  await catalog.getByTestId('modal-override-open').click()
  const compactSheet = catalog.getByTestId('modal-override')
  const compactTitle = catalog.getByTestId('modal-override-title'), compactBody = catalog.getByTestId('modal-override-body')
  await expect(compactTitle, 'The explicit Modal override opens.').toBeVisible({ timeout: 5_000 })
  const compactBox = await settledBox(compactSheet)
  // The header row (icon, title column and close button) is the title's second Stack ancestor.
  const headerRow = compactTitle.locator('xpath=ancestor::*[@data-atom="Stack"][2]')
  const [headerBox, compactBodyBox] = [(await headerRow.boundingBox())!, (await compactBody.boundingBox())!]
  expect(near(headerBox.y - compactBox.y, 0, 1), `The zero inset puts the header at the sheet's top: ${headerBox.y - compactBox.y}`).toBe(true)
  expect(near(compactBodyBox.x - compactBox.x, 0, 1), 'The zero inset puts the content at the sheet\'s leading edge.').toBe(true)
  const compactGap = compactBodyBox.y - (headerBox.y + headerBox.height)
  expect(near(compactGap, 4, 1.5), `The 4-point spacing override separates the header row and the body: ${compactGap}`).toBe(true)
  await attachElementScreenshot(compactSheet, CASE, 'Modal atom: explicit inset and spacing overrides')
  await catalog.getByTestId('modal-override-close').click()
  await expect(compactTitle, "The overridden Modal's close button dismisses the sheet.").toHaveCount(0, { timeout: 5_000 })

  // A Modal with dismissible false: no close button, Escape leaves it open, and only its own Choose
  // button closes it.
  await catalog.getByTestId('modal-required-open').click()
  const requiredTitle = catalog.getByTestId('modal-required-title')
  await expect(requiredTitle, 'The required Modal opens.').toBeVisible({ timeout: 5_000 })
  await expect.poll(() => pluginText(modalLast), { timeout: 5_000 }).toBe('Last: required open')
  await expect(catalog.getByTestId('modal-required-close'), "A Modal that isn't dismissible has no close button.").toHaveCount(0)
  await settledBox(catalog.getByTestId('modal-required'))
  await attachElementScreenshot(catalog.getByTestId('modal-required'), CASE, 'Modal atom: dismissible false, no close button')
  await catalog.keyboard.press('Escape')
  await catalog.waitForTimeout(1_000)
  await expect(requiredTitle, "Escape leaves a Modal that isn't dismissible open.").toBeVisible()
  expect(await pluginText(modalLast), "Escape doesn't run its onDismiss.").toBe('Last: required open')
  await catalog.getByTestId('modal-required-choose').click()
  await expect(requiredTitle, 'Its own Choose button closes it.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => pluginText(modalLast), { timeout: 5_000 }).toBe('Last: required choose')

  // Popover: its content padded and spaced by default.
  await open('Popover')
  await catalog.getByTestId('popover-anchor').click()
  const popover = catalog.getByTestId('popover-demo')
  const popoverTitle = catalog.getByTestId('popover-title'), popoverBody = catalog.getByTestId('popover-body')
  await expect(popoverTitle, 'The anchor opens the popover.').toBeVisible({ timeout: 5_000 })
  const popoverBox = await settledBox(popover)
  const [popoverTitleBox, popoverBodyBox] = [(await popoverTitle.boundingBox())!, (await popoverBody.boundingBox())!]
  expect(near(popoverBodyBox.y - (popoverTitleBox.y + popoverTitleBox.height), 10, 2), "The popover's children use the 10-point default spacing.").toBe(true)
  expect(near(popoverTitleBox.x - popoverBox.x, 14, 1.5), `The popover's content is inset 14 points by default: ${popoverTitleBox.x - popoverBox.x}`).toBe(true)
  expect(near(popoverTitleBox.y - popoverBox.y, 14, 1.5), 'The inset applies at the top too.').toBe(true)
  await attachScreenshot(catalog, CASE, 'Popover atom: padded content')
  await attachElementScreenshot(popover, CASE, 'Popover atom: content inset 14 points')
  await catalog.keyboard.press('Escape')
  await expect(popoverTitle, 'Escape dismisses the popover.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => last('popover-last'), { timeout: 5_000 }).toBe('Last: dismiss')
  await catalog.getByTestId('popover-override-anchor').click()
  const overridePopover = catalog.getByTestId('popover-override')
  const overrideTitle = catalog.getByTestId('popover-override-title'), overrideBody = catalog.getByTestId('popover-override-body')
  await expect(overrideTitle, 'The second Popover opens with explicit inset and spacing overrides.').toBeVisible({ timeout: 5_000 })
  const overrideBox = await settledBox(overridePopover)
  expect(near(popoverBox.height - overrideBox.height, 34, 3),
    `Matching content and arrow edges isolate 28 points of default inset plus the 6-point spacing difference: ${popoverBox.height - overrideBox.height}`).toBe(true)
  const [overrideTitleBox, overrideBodyBox] = [(await overrideTitle.boundingBox())!, (await overrideBody.boundingBox())!]
  expect(near(overrideBodyBox.y - (overrideTitleBox.y + overrideTitleBox.height), 4, 2), 'The explicit spacing override is applied.').toBe(true)
  await attachElementScreenshot(overridePopover, CASE, 'Popover atom: explicit inset and spacing overrides')
  await catalog.keyboard.press('Escape')
  await expect(overrideTitle, 'Escape dismisses the overridden Popover too.').toHaveCount(0, { timeout: 5_000 })

  // Page: slides over all of the view below it, closed by its Back button.
  await open('Page')
  const pageBase = catalog.getByTestId('page-base'), page = catalog.getByTestId('page-demo')
  await expect(pageBase).toBeVisible({ timeout: 5_000 })
  const baseBox = (await pageBase.boundingBox())!
  expect(near(baseBox.width, 420, 1) && near(baseBox.height, 220, 1), `The view is 420 by 220: ${JSON.stringify(baseBox)}`).toBe(true)
  await expect(page, 'The page starts closed.').toHaveCount(0)
  await catalog.getByTestId('page-open').click()
  await expect(catalog.getByTestId('page-title'), 'Open page slides the page in.').toBeVisible({ timeout: 5_000 })
  await expect.poll(() => last('page-last'), { timeout: 5_000 }).toBe('Last: open')
  await expect.poll(async () => near((await page.boundingBox())?.x ?? -1000, baseBox.x, 1), { timeout: 5_000, message: 'The page finishes sliding in over the view.' })
    .toBe(true)
  const pageBox = await settledBox(page)
  expect(near(pageBox.width, baseBox.width, 1), "The page covers the view's width.").toBe(true)
  expect(near(pageBox.height, baseBox.height, 1), "The page covers the view's height.").toBe(true)
  expect(near(pageBox.y, baseBox.y, 1)).toBe(true)
  expect(await hittable(catalog.getByTestId('page-open')), 'The page covers the view it slid over.').toBe(false)
  await expect(page, 'The page casts its shadow toward the leading edge.').toHaveCSS('box-shadow', /rgba\(0, 0, 0, 0\.25\) -4px 0px 30\.2px 0px/)
  await attachScreenshot(catalog, CASE, 'Page atom: page over its view')
  await showInCatalog(catalog, catalog.getByTestId('page-last'))
  expect(await hittable(catalog.getByTestId('page-last')), 'The Last: open readout stays in view, uncovered by the page.').toBe(true)
  await attachScreenshot(catalog, CASE, 'Page atom: Last: open under the open page')
  await catalog.getByTestId('page-back').click()
  await expect(page, 'Back closes the page.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => last('page-last'), { timeout: 5_000 }).toBe('Last: back')
  await expect.poll(() => hittable(catalog.getByTestId('page-open')), { timeout: 5_000, message: 'The view is uncovered again.' }).toBe(true)

  // A replacing Page takes its view's place at once (an open task over the board), and Back brings the view back.
  const replaceBase = catalog.getByTestId('page-replace-base'), replacing = catalog.getByTestId('page-replace-surface')
  await expect(replaceBase).toBeVisible({ timeout: 5_000 })
  const replacedBox = (await replaceBase.boundingBox())!
  expect(near(replacedBox.width, 420, 1) && near(replacedBox.height, 120, 1), `The replaced view is 420 by 120: ${JSON.stringify(replacedBox)}`).toBe(true)
  await expect(replacing, 'The replacing page starts closed.').toHaveCount(0)
  const opener = catalog.getByTestId('page-replace-open')
  const openerBox = (await opener.boundingBox())!
  await opener.click()
  await expect(catalog.getByTestId('page-replace-title'), 'Replace with page shows the page.').toBeVisible({ timeout: 5_000 })
  await expect.poll(() => last('page-last'), { timeout: 5_000 }).toBe('Last: replace')
  await expect(replaceBase, 'The replaced view leaves while the page shows.').toHaveCount(0, { timeout: 5_000 })
  await expect(catalog.getByRole('button', { name: 'Replace with page' }), 'The replaced view is absent from accessible controls.').toHaveCount(0)
  const replacementBox = (await replacing.boundingBox())!
  expect(near(replacementBox.x, replacedBox.x, 1) && near(replacementBox.y, replacedBox.y, 1), 'The page sits where the view was.').toBe(true)
  expect(near(replacementBox.width, 360, 1) && near(replacementBox.height, 100, 1), `The page is 360 by 100: ${JSON.stringify(replacementBox)}`).toBe(true)
  await catalog.mouse.click(openerBox.x + openerBox.width / 2, openerBox.y + openerBox.height / 2)
  await catalog.waitForTimeout(500)
  expect(await last('page-last'), "A click at the replaced view's old opener does nothing.").toBe('Last: replace')
  await attachScreenshot(catalog, CASE, 'Page atom: page replacing its view')
  await attachElementScreenshot(replacing, CASE, 'Replacing Page detail')
  await catalog.getByTestId('page-replace-back').click()
  await expect(replacing, 'Back closes the replacing page.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => last('page-last'), { timeout: 5_000 }).toBe('Last: replace back')
  await expect.poll(() => hittable(catalog.getByTestId('page-replace-open')), { timeout: 5_000, message: 'The replaced view is back.' }).toBe(true)

  // SidePanel: slides in over either edge of the view below it; its controls are reachable.
  const pressPanelClose = async (scope: Page) => {
    const close = scope.getByTestId('side-panel-close')
    await expect(close).toBeVisible({ timeout: 5_000 })
    await expect.poll(() => hittable(close), { timeout: 5_000, message: "The panel's close button is hittable, so assistive clients reach it." }).toBe(true)
    await close.click()
  }
  await open('SidePanel')
  const panelBase = catalog.getByTestId('side-panel-base'), panel = catalog.getByTestId('side-panel-demo')
  await expect(panelBase).toBeVisible({ timeout: 5_000 })
  const panelBaseBox = (await panelBase.boundingBox())!
  expect(near(panelBaseBox.width, 480, 1) && near(panelBaseBox.height, 240, 1), `The view is 480 by 240: ${JSON.stringify(panelBaseBox)}`).toBe(true)
  await expect(panel, 'The panel starts closed.').toHaveCount(0)
  const bezel = (await catalog.getByTestId('side-panel-open-trailing').boundingBox())!
  expect(near(bezel.height, 23, 0.5), `A bordered Button's bezel is 8 points taller than its 12-point title's 15-point line: ${bezel.height}`).toBe(true)
  await catalog.getByTestId('side-panel-open-trailing').click()
  await expect(catalog.getByTestId('side-panel-title'), 'Open trailing slides the panel in.').toBeVisible({ timeout: 5_000 })
  await expect.poll(() => last('side-panel-last'), { timeout: 5_000 }).toBe('Last: open trailing')
  const trailingBox = await settledBox(panel)
  expect(near(trailingBox.x + trailingBox.width, panelBaseBox.x + panelBaseBox.width, 1), "The panel rests along the view's trailing edge.").toBe(true)
  expect(near(trailingBox.width, 200, 1), 'The panel is its 200-point width.').toBe(true)
  expect(near(trailingBox.height, panelBaseBox.height, 1), 'The panel is as tall as the view.').toBe(true)
  expect(near(trailingBox.y, panelBaseBox.y, 1)).toBe(true)
  await expect(panel, "The panel's shadow falls toward the view it covers.").toHaveCSS('box-shadow', /rgba\(0, 0, 0, 0\.16\) -6px 0px 34px 0px/)
  await attachScreenshot(catalog, CASE, 'SidePanel atom: trailing panel')
  await pressPanelClose(catalog)
  await expect(panel, 'The close button closes the panel.').toHaveCount(0, { timeout: 5_000 })
  await expect.poll(() => last('side-panel-last'), { timeout: 5_000 }).toBe('Last: close')
  await catalog.getByTestId('side-panel-open-leading').click()
  await expect(catalog.getByTestId('side-panel-title'), 'Open leading slides the panel in.').toBeVisible({ timeout: 5_000 })
  await expect.poll(() => last('side-panel-last'), { timeout: 5_000 }).toBe('Last: open leading')
  const leadingBox = await settledBox(panel)
  expect(near(leadingBox.x, panelBaseBox.x, 1), "The panel rests along the view's leading edge.").toBe(true)
  expect(near(leadingBox.width, 200, 1)).toBe(true)
  await expect(panel, "The leading panel's shadow falls the other way.").toHaveCSS('box-shadow', /rgba\(0, 0, 0, 0\.16\) 6px 0px 34px 0px/)
  await attachScreenshot(catalog, CASE, 'SidePanel atom: leading panel')
  await pressPanelClose(catalog)
  await expect(panel, 'The close button closes the leading panel too.').toHaveCount(0, { timeout: 5_000 })
})

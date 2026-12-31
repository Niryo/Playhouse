import { captureCatalogFrame } from './support/catalog'
import type { ElectronApplication, Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expectRenderErrors, isSelected, openCatalog, selectAtom, showInCatalog } from './support/catalog'
import { decodePNG, pixel, pixelAt, type Bitmap } from './support/pixels'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's layout and control atoms (PlayhouseUITests+Cases30), each page running
 * live in the daemon's plugin runtime: the Stack's surface props, the Panel beside the Stacks it
 * is shorthand for and the ChoiceBar composed from atoms, then the props and atoms the
 * composites are built of (layers, material, hover, frames, selectable text, secure and
 * multiline fields, the Segmented styles, ResizeHandle and DatePicker).
 */

type Box = { x: number; y: number; width: number; height: number }
const box = async (locator: Locator): Promise<Box> => (await locator.boundingBox())!
type RGB = [number, number, number]
const distance = (a: RGB, b: RGB) => Math.max(Math.abs(a[0] - b[0]), Math.abs(a[1] - b[1]), Math.abs(a[2] - b[2]))
const capture = async (locator: Locator) => decodePNG(await locator.screenshot({ scale: 'css', animations: 'disabled' }))
const rgb = (bitmap: Bitmap, x: number, y: number): RGB => pixelAt(bitmap, Math.min(x, 0.9999), Math.min(y, 0.9999))
/** A window point's color, read from one capture of the page. */
async function screenRGB(page: Page): Promise<(x: number, y: number) => RGB> {
  const bitmap = decodePNG(await page.screenshot({ scale: 'css', animations: 'disabled' }))
  return (x, y) => pixel(bitmap, Math.round(x), Math.round(y))
}

async function launchCatalog(playhouse: { launch: () => Promise<ElectronApplication> }) {
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  return { app, catalog }
}

async function open(catalog: Page, atom: string) {
  await selectAtom(catalog, atom)
  await expect(catalog.getByTestId('plugin-error'), `The ${atom} page renders without errors.`).toHaveCount(0)
}

const STACK_CASE = 'test_plugin_stack_surface_composes_panel_and_choice_bar'
// case-contract: test_plugin_stack_surface_composes_panel_and_choice_bar | The Plugin Catalog's Stack page draws a surface on a Stack in both axes, while its Stacks without surface props draw nothing: a column filled accent at 0.18 with an accent border and an 8-point radius keeps its children at its top leading corner, inside its padding, when its 220-point minWidth and 90-point minHeight are larger than they are; a capsule row filled #2E7D32 with a dashed border lays its icon and text out side by side on that green; and a border-only Stack with align unset (a Stack's default, center) and fillWidth stretches across the page, draws its border and no fill with rounded corners, and keeps its text centered both ways in its 60-point minHeight. The Panel page shows each Panel beside the Stack it is shorthand for (a column Stack with group, fill primary at 0.05, radius 8 and padding 12 unless set), and each pair is the same size, including a Panel with no padding prop beside a Stack padded 12, including the accent Log in Panel and the single decorated row Stack that replaces its nested row. `plugin render` reports the surface props on those nodes with no errors and none on the plain Stacks, and a mistyped surface prop on a Stack (fill, fillOpacity, cornerRadius, capsule, strokeWidth, dash or shadow) or an unknown one (axis on a Panel) is reported in errors with exit 1, naming the prop and what is wrong. The ChoiceBar page also composes the bar from atoms, a decorated row Stack of Buttons each marked selected (the Button's selected prop) around a decorated Stack with a Text: it is the same size as the ChoiceBar atom beside it, its Overview button carries the selected trait, and clicking Wasters runs its onPress, which moves the selected trait to it (Composed: wasters) while the ChoiceBar atom stays on Overview; a mistyped selected on a Button is reported with its path.
test('test_plugin_stack_surface_composes_panel_and_choice_bar', async ({ playhouse }) => {
  const { catalog } = await launchCatalog(playhouse)
  await expect(catalog.getByTestId('plugin-catalog-atom-Stack'), 'Plugins ▸ Plugin Catalog lists the Stack atom.').toBeVisible()
  await open(catalog, 'Stack')
  const column = catalog.getByTestId('stack-surface-column'), first = catalog.getByTestId('stack-surface-column-first')
  await expect(column, 'The Stack page shows a column Stack with a surface.').toBeVisible({ timeout: 10_000 })
  await expect(catalog.getByTestId('plugin-node-error'), 'Every surface prop decodes.').toHaveCount(0)
  const [columnBox, firstBox] = [await box(column), await box(first)]
  expect(Math.abs(columnBox.height - 90), `The column is its 90-point minHeight: ${JSON.stringify(columnBox)}`).toBeLessThanOrEqual(1)
  expect(Math.abs(columnBox.width - 220), `The column is its 220-point minWidth: ${JSON.stringify(columnBox)}`).toBeLessThanOrEqual(1)
  expect(Math.abs(firstBox.y - columnBox.y - 8), 'The children stay at the top, inside the padding.').toBeLessThanOrEqual(2)
  expect(Math.abs(firstBox.x - columnBox.x - 8), 'The children stay at the leading edge, inside the padding.').toBeLessThanOrEqual(2)

  // A Stack without surface props draws nothing: its empty part shows the page behind it.
  const plain = catalog.getByTestId('stack-fill'), page = catalog.getByTestId('plugin-catalog-surface')
  await showInCatalog(catalog, column)
  const [plainText, pageBox] = [await box(plain.getByText('Leading in full width')), await box(page)]
  expect(plainText.x + plainText.width, "The plain Stack's text ends well before the page's edge.").toBeLessThan(pageBox.x + pageBox.width - 60)
  const plainBox = await box(plain)
  let screen = await screenRGB(catalog)
  const background = screen(pageBox.x + pageBox.width - 6, plainBox.y + plainBox.height / 2)
  expect(distance(screen(pageBox.x + pageBox.width - 30, plainBox.y + plainBox.height / 2), background), 'A plain Stack draws no background.').toBeLessThanOrEqual(4)
  const columnBitmap = await capture(column)
  expect(distance(rgb(columnBitmap, 0.9, 0.85), background), 'The decorated column is filled.').toBeGreaterThan(8)
  expect(distance(rgb(columnBitmap, 0.5, 0.003), rgb(columnBitmap, 0.9, 0.85)), "The column's accent border is drawn along its edge, over its fill.").toBeGreaterThan(20)
  expect(distance(rgb(columnBitmap, 0, 0), background), "The column's corner is rounded: its outermost corner pixel is the page.").toBeLessThanOrEqual(6)
  await attachScreenshot(catalog, STACK_CASE, 'Stack atom: plain Stacks and a decorated column')

  const row = catalog.getByTestId('stack-surface-row'), rowText = catalog.getByTestId('stack-surface-row-text')
  const center = catalog.getByTestId('stack-surface-center'), centerText = catalog.getByTestId('stack-surface-center-text')
  await expect(row, 'The Stack page shows a row Stack with a surface.').toBeVisible()
  await expect(rowText).toBeVisible()
  await expect(center).toBeVisible()
  await showInCatalog(catalog, center)
  await showInCatalog(catalog, row)
  const [rowBox, rowTextBox] = [await box(row), await box(rowText)]
  expect(Math.abs(rowTextBox.y + rowTextBox.height / 2 - rowBox.y - rowBox.height / 2), 'The row lays its text out beside its icon, centered vertically.').toBeLessThanOrEqual(2)
  expect(rowTextBox.x - rowBox.x, 'The icon sits before the text in the row.').toBeGreaterThan(20)
  const rowBitmap = await capture(row)
  const green: RGB = [46, 125, 50]
  expect(distance(rgb(rowBitmap, 0.5, 0.14), green), 'The row is filled #2E7D32.').toBeLessThanOrEqual(25)
  screen = await screenRGB(catalog)
  const pageBackground = screen(pageBox.x + pageBox.width - 6, rowBox.y + rowBox.height / 2)
  expect(distance(rgb(rowBitmap, 0, 0), pageBackground), 'The row is a capsule: its corner is the page behind it.').toBeLessThanOrEqual(6)
  expect(distance(rgb(rowBitmap, 0.5, 0.86), green)).toBeLessThanOrEqual(25)

  const [centerBox, centerTextBox] = [await box(center), await box(centerText)]
  expect(Math.abs(centerBox.height - 60), 'The border-only Stack is its 60-point minHeight.').toBeLessThanOrEqual(1)
  expect(centerBox.width, 'fillWidth stretches it across the page.').toBeGreaterThan(columnBox.width + 40)
  expect(Math.abs(centerTextBox.x + centerTextBox.width / 2 - centerBox.x - centerBox.width / 2), 'An unset align (center) keeps the text centered across the stretched width.').toBeLessThanOrEqual(2)
  expect(Math.abs(centerTextBox.y + centerTextBox.height / 2 - centerBox.y - centerBox.height / 2), 'An unset align (center) keeps the text centered in the minHeight.').toBeLessThanOrEqual(2)
  const centerBitmap = await capture(center)
  expect(distance(rgb(centerBitmap, 0.5, 0.01), pageBackground), 'strokeWidth alone draws a primary border along the edge.').toBeGreaterThan(40)
  expect(distance(rgb(centerBitmap, 0.1, 0.5), pageBackground), 'A border alone draws no fill.').toBeLessThanOrEqual(4)
  expect(distance(rgb(centerBitmap, 0, 0), pageBackground), "The border-only Stack's corners are rounded.").toBeLessThanOrEqual(6)
  await attachScreenshot(catalog, STACK_CASE, 'Stack atom: decorated column, capsule row and border-only Stack')
  await attachElementScreenshot(row, STACK_CASE, 'Stack atom: dashed capsule')
  await attachElementScreenshot(center, STACK_CASE, 'Stack atom: inset solid border')

  await open(catalog, 'Panel')
  await expect(catalog.getByTestId('panel-default'), 'The Panel page shows its Panels.').toBeVisible({ timeout: 10_000 })
  for (const name of ['panel-padded', 'panel-default', 'panel-accent', 'panel-capsule']) {
    const panel = catalog.getByTestId(name), stack = catalog.getByTestId(`${name}-stack`)
    await expect(panel, `${name} sits beside the Stack it stands for.`).toBeVisible({ timeout: 5_000 })
    await expect(stack).toBeVisible({ timeout: 5_000 })
    await showInCatalog(catalog, panel)
    const [panelBox, stackBox] = [await box(panel), await box(stack)]
    expect(Math.abs(panelBox.width - stackBox.width), `${name} is as wide as its Stack.`).toBeLessThanOrEqual(0.5)
    expect(Math.abs(panelBox.height - stackBox.height), `${name} is as tall as its Stack.`).toBeLessThanOrEqual(0.5)
    expect(distance(rgb(await capture(panel), 0.97, 0.5), rgb(await capture(stack), 0.97, 0.5)), `${name} draws the same surface as its Stack.`).toBeLessThanOrEqual(3)
  }
  await attachScreenshot(catalog, STACK_CASE, 'Panel atom beside the Stacks it is shorthand for')

  await open(catalog, 'ChoiceBar')
  const atomBar = catalog.getByTestId('choice-bar'), composedBar = catalog.getByTestId('choice-bar-composed')
  await expect(atomBar, 'The ChoiceBar page shows the atom and the bar composed from atoms.').toBeVisible({ timeout: 10_000 })
  await expect(composedBar).toBeVisible({ timeout: 10_000 })
  const [atomBox, composedBox] = [await box(atomBar), await box(composedBar)]
  expect(Math.abs(composedBox.width - atomBox.width), 'The composed bar is as wide as the ChoiceBar atom.').toBeLessThanOrEqual(1)
  expect(Math.abs(composedBox.height - atomBox.height), 'The composed bar is as tall as the ChoiceBar atom.').toBeLessThanOrEqual(1)
  const composedOverview = catalog.getByTestId('choice-composed-overview'), composedWasters = catalog.getByTestId('choice-composed-wasters')
  expect(await isSelected(composedOverview), 'A Button marked selected carries the selected trait.').toBe(true)
  expect(await isSelected(composedWasters)).toBe(false)
  await composedWasters.click()
  await expect.poll(() => pluginText(catalog.getByTestId('choice-composed-selected')), { timeout: 5_000, message: 'Clicking Wasters ran its onPress.' }).toBe('Composed: wasters')
  await expect.poll(async () => await isSelected(composedWasters) && !await isSelected(composedOverview), { timeout: 5_000, message: 'The selected trait moved to Wasters.' }).toBe(true)
  expect(await isSelected(catalog.getByTestId('choice-overview')), 'The ChoiceBar atom stays on Overview.').toBe(true)
  await attachScreenshot(catalog, STACK_CASE, 'ChoiceBar atom beside the bar composed from Stack and Button atoms')

  expectRenderErrors(playhouse, [
    ['Playhouse.render(h(Stack, { fill: 3 }));', '<Stack> has an invalid prop: fill: expected a string, found 3'],
    ['Playhouse.render(h(Stack, { axis: "h", fillOpacity: "high" }));', '<Stack> has an invalid prop: fillOpacity: expected a number, found a string'],
    ['Playhouse.render(h(Stack, { cornerRadius: true }));', '<Stack> has an invalid prop: cornerRadius: expected a number, found a boolean'],
    ['Playhouse.render(h(Stack, { capsule: "yes" }));', '<Stack> has an invalid prop: capsule: expected a boolean, found a string'],
    ['Playhouse.render(h(Stack, { strokeWidth: "2" }));', '<Stack> has an invalid prop: strokeWidth: expected a number, found a string'],
    ['Playhouse.render(h(Stack, { dash: "4" }));', '<Stack> has an invalid prop: dash: expected an array, found a string'],
    ['Playhouse.render(h(Stack, { dash: [4, "3"] }));', '<Stack> has an invalid prop: dash.1: expected a number, found a string'],
    ['Playhouse.render(h(Stack, { shadow: "big" }));', '<Stack> has an invalid prop: shadow: expected a number, found a string'],
    ['Playhouse.render(h(Panel, { axis: "h" }));', '<Panel> has no prop "axis"'],
    ['Playhouse.render(h(Button, { selected: "yes" }));', '<Button> has an invalid prop: selected: expected a boolean, found a string']
  ])
})

/** Checks the catalog in light and in dark, then gives it its own appearance back. */
async function inEachAppearance(catalog: Page, check: (appearance: 'light' | 'dark') => Promise<void>) {
  const own = await catalog.evaluate(() => document.documentElement.style.colorScheme)
  for (const appearance of ['light', 'dark'] as const) {
    await catalog.evaluate(value => { document.documentElement.style.colorScheme = value }, appearance)
    await check(appearance)
  }
  await catalog.evaluate(value => { document.documentElement.style.colorScheme = value }, own)
}

const PROPS_CASE = 'test_plugin_composite_props_and_new_atoms'
// case-contract: test_plugin_composite_props_and_new_atoms | The atoms the native composites are built from cover their layout, styling and the two controls composition can't make. On the Plugin Catalog's Stack page, a Stack with axis z layers its children (a badge at the top trailing corner of the base it is drawn over), a Stack with material regular, a 12-point clip and an 8-point shadow draws its translucent surface, a row with an onHover handler reports the pointer entering it (its label turns hovering, and leaving turns it back to idle), and a stretched row capped by maxWidth 160 is 160 points wide and keeps its frameAlign trailing, paddingTop 6 and paddingLeading 12. The Text page's selectable text keeps selectable. The TextField page's secure field hides what is typed while onChange still reports it (Secret length), Escape in it runs onEscape (Key: escape), its multiline monospaced field keeps multiline, size and design, and each Focus the note press raises focusRequest, which moves the keyboard into the note. The Segmented page also shows the same choice as a pop-up menu (style menu) and radio buttons (style radio), each running onChange with the chosen value. The new ResizeHandle page's 9-point invisible handle along a pane's right edge raises onDrag with the drag's translation, which widens the pane (Width: 240 after 40 points, clamped at 320), and onDragEnd once the drag ends (Drags ended: 1); the DatePicker page shows a date and time field, a date field and a time field for the same value, and editing a field runs onChange with the new date in seconds since 1970. `plugin render` reports these props and events, each event one commit; a ResizeHandle given an onPress handler, a Stack given an onPress handler, a DatePicker without a date or with a mistyped one, a mistyped Segmented style or a mistyped Stack shadow is reported in errors.
test('test_plugin_composite_props_and_new_atoms', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  const { app, catalog } = await launchCatalog(playhouse)

  // Stack: layers, a translucent clipped shadowed surface, hover and the new frame props.
  await open(catalog, 'Stack')
  const layers = catalog.getByTestId('stack-layers'), base = catalog.getByTestId('stack-layers-base')
  await expect(layers).toBeVisible({ timeout: 10_000 })
  expect(Math.abs((await box(base)).width - 120), 'The base keeps its own 120-point size under the badge.').toBeLessThanOrEqual(1)
  await expect(catalog.getByTestId('stack-layers-badge'), 'The decorative badge is hidden from accessibility.').toHaveAttribute('aria-hidden', 'true')
  const material = catalog.getByTestId('stack-material')
  await expect(material).toBeVisible()
  await showInCatalog(catalog, layers)
  await attachScreenshot(catalog, PROPS_CASE, 'Stack atom: layers in the catalog')
  await attachElementScreenshot(layers, PROPS_CASE, 'Stack atom: layers with a top trailing badge')
  await showInCatalog(catalog, material)
  const materialBox = await box(material)
  const screen = await screenRGB(catalog)
  const [near, far] = [2, 24].map(offset => screen(materialBox.x + materialBox.width + offset, materialBox.y + materialBox.height / 2).reduce((sum, channel) => sum + channel, 0))
  expect(near, 'The Stack shadow darkens the background outside the material bounds.').toBeLessThan(far)
  await expect(material, "The shadow falls 3 points down with SwiftUI's radius of 8.").toHaveCSS('box-shadow', /rgba\(0, 0, 0, 0\.2\) 0px 3px 15\.1px 0px/)
  await inEachAppearance(catalog, async appearance => {
    await expect(material, `The regular material's ${appearance} tint lies over what is behind it.`)
      .toHaveCSS('background-color', appearance === 'light' ? /^rgba\(233, 233, 233, 0\.63\d*\)$/ : /^rgba\(41, 41, 41, 0\.61\d*\)$/)
  })
  await attachScreenshot(catalog, PROPS_CASE, 'Stack atom: translucent surface in the catalog')
  await attachElementScreenshot(material, PROPS_CASE, 'Stack atom: material, clip and shadow')

  const hoverRow = catalog.getByTestId('stack-hover')
  await expect(hoverRow).toBeVisible({ timeout: 5_000 })
  await showInCatalog(catalog, hoverRow)
  const sidebarStack = catalog.getByTestId('plugin-catalog-atom-Stack')
  await sidebarStack.hover()
  const shows = async (words: string) => (await hoverRow.innerText()).trim().toLowerCase() === words
  await expect.poll(() => shows('hover this row'), { timeout: 5_000, message: 'The row starts idle.' }).toBe(true)
  await expect(hoverRow).toHaveAttribute('aria-label', 'idle')
  await hoverRow.hover()
  await expect.poll(() => shows('pointer over the row'), { timeout: 5_000, message: 'Entering the row runs its onHover handler.' }).toBe(true)
  await expect(hoverRow).toHaveAttribute('aria-label', 'hovering')
  await attachScreenshot(catalog, PROPS_CASE, 'Stack atom: hovered row in the catalog')
  await attachElementScreenshot(hoverRow, PROPS_CASE, 'Stack atom: a hovered row')
  await sidebarStack.hover()
  await expect.poll(() => shows('hover this row'), { timeout: 5_000, message: 'Leaving the row turns it back to idle.' }).toBe(true)
  expect(Math.abs((await box(catalog.getByTestId('stack-edges'))).width - 160), 'maxWidth caps the stretched row at 160 points.').toBeLessThanOrEqual(1)
  const [edgesBox, edgesText] = [await box(catalog.getByTestId('stack-edges')), await box(catalog.getByTestId('stack-edges-text'))]
  expect(Math.abs(edgesText.x + edgesText.width - edgesBox.x - edgesBox.width), "frameAlign trailing puts the text at the capped row's trailing edge.").toBeLessThanOrEqual(1)

  // Text: selectable.
  await open(catalog, 'Text')
  const selectable = catalog.getByTestId('text-selectable')
  await expect(selectable, 'The selectable text is on the page.').toBeVisible({ timeout: 10_000 })
  await showInCatalog(catalog, selectable)
  await app.evaluate(({ clipboard }) => clipboard.writeText(''))
  const selectableBox = await box(selectable)
  await selectable.dblclick({ position: { x: selectableBox.width * 0.07, y: selectableBox.height / 2 } })
  await catalog.keyboard.press('ControlOrMeta+c')
  await expect.poll(async () => (await app.evaluate(({ clipboard }) => clipboard.readText())).trim(), { timeout: 5_000, message: 'Copy places the selected text on the pasteboard.' })
    .toBe('selectable')
  await attachScreenshot(catalog, PROPS_CASE, 'Text atom: selected text in the catalog')

  // Text: AppKit's metrics. A width frames the text as SwiftUI's frame does: it hugs its widest line,
  // rounded up to a whole pixel, in the middle of the frame, whatever `align` does to its lines.
  const textRow = (text: string) => catalog.locator('[data-atom=Text]').filter({ hasText: text })
  const inset = (text: string) => textRow(text).evaluate(element => {
    const range = document.createRange()
    range.selectNodeContents(element.querySelector('.shifted') ?? element.firstChild!)
    return Math.min(...[...range.getClientRects()].map(line => line.left)) - element.getBoundingClientRect().left
  })
  if (process.platform === 'darwin') {
    expect(await catalog.evaluate(() => document.fonts.check('11px "System SF Mono"')), "The system's SF Mono loads from its file.").toBe(true)
    expect(Math.abs((await box(selectable)).width - 266), 'Monospaced text has SF Mono\'s advance (0.618 em), not the bundled fallback\'s.').toBeLessThanOrEqual(1)
    const face = (text: string) => textRow(text).evaluate(element => {
      const style = getComputedStyle(element)
      return { axes: style.fontVariationSettings.replaceAll('"', "'"), smoothing: style.getPropertyValue('-webkit-font-smoothing') }
    })
    expect(await face('Label: 10 semibold'), "Semibold draws at AppKit's weight, with its smoothing.").toEqual({ axes: "'wght' 590", smoothing: 'auto' })
    const medium = (await face('1.2M (monospaced')).axes
    expect(medium, "Medium monospaced text draws at AppKit's weight and stroke.").toContain("'wght' 483.54")
    expect(medium).toContain("'YAXS' 320.7")
    expect((await face('Detail: 10 secondary')).axes, 'Regular text sets no axes.').toBe('normal')
    expect(Math.abs(await inset('wrap: true') - 3), 'Wrapped text sits in the middle of its 220-point frame.').toBeLessThanOrEqual(0.6)
    expect(Math.abs(await inset('lineLimit: 2') - 3), 'Cut-off text sits there too, its ellipsis included.').toBeLessThanOrEqual(0.6)
    for (const name of ['red', 'orange', 'blue', 'accent']) {
      const pixels = await catalog.locator('[data-atom=Text]').filter({ hasText: new RegExp(`^${name}$`) }).first()
        .evaluate(element => (element as HTMLElement).getBoundingClientRect().width * devicePixelRatio)
      expect(Math.abs(pixels - Math.round(pixels)), `The text "${name}" is a whole number of pixels wide.`).toBeLessThanOrEqual(0.05)
    }
  }
  const cut = await box(textRow('lineLimit: 2'))
  expect(Math.abs(cut.height - 26), 'lineLimit keeps two lines of a longer text.').toBeLessThanOrEqual(1)
  await showInCatalog(catalog, textRow('wrap: true'))
  await attachScreenshot(catalog, PROPS_CASE, 'Text atom: wrapped, cut-off and monospaced text')

  // TextField: secure, Escape, multiline, focus requests.
  await open(catalog, 'TextField')
  const secure = catalog.getByTestId('text-field-secure')
  await expect(secure).toBeVisible({ timeout: 10_000 })
  const secureInput = secure.locator('input').or(secure.and(catalog.locator('input'))).first()
  await secureInput.click()
  await catalog.keyboard.type('hunter2')
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-secure-length')), { timeout: 5_000, message: 'The secure field reports what is typed.' }).toBe('Secret length: 7')
  expect(await secureInput.getAttribute('type'), 'The secure field hides what is typed.').toBe('password')
  await catalog.keyboard.press('Escape')
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-key')), { timeout: 5_000, message: 'Escape runs onEscape.' }).toBe('Key: escape')
  const focusNote = catalog.getByTestId('text-field-focus')
  const note = catalog.getByTestId('text-field-multiline')
  await expect(note).toBeVisible({ timeout: 5_000 })
  const noteInput = note.locator('textarea, input').or(note.and(catalog.locator('textarea, input'))).first()
  const singleLineHeight = (await box(note)).height
  const singleLineSpacing = (await box(focusNote)).y - (await box(note)).y
  const wrappedNote = 'A long note that wraps across several lines in the narrow field.'
  await focusNote.click()
  await expect(noteInput, 'The first plugin focus request moves the keyboard to the multiline field.').toBeFocused({ timeout: 5_000 })
  await catalog.keyboard.type(wrappedNote)
  await expect.poll(() => noteInput.inputValue(), { timeout: 5_000, message: 'The focus request reaches the multiline field.' }).toBe(wrappedNote)
  await expect.poll(async () => (await box(note)).height, { message: 'The control expands to hold the wrapped lines.' }).toBeGreaterThan(singleLineHeight)
  expect((await box(focusNote)).y - (await box(note)).y, 'The following button moves down as the field grows.').toBeGreaterThan(singleLineSpacing)
  await attachScreenshot(catalog, PROPS_CASE, 'TextField atom: secure field and wrapped note')
  await secureInput.click()
  await expect(secureInput).toBeFocused()
  await focusNote.click()
  // The request goes through the plugin and back, so wait for the field to take the keyboard before
  // selecting its text (XCUITest's typeKey waits for the app to go idle first).
  await expect(noteInput, 'A second focus request moves the keyboard back from the secure field.').toBeFocused({ timeout: 5_000 })
  await catalog.keyboard.press('ControlOrMeta+a')
  await catalog.keyboard.type('focused again')
  await expect.poll(() => noteInput.inputValue(), { timeout: 5_000, message: 'A second focus request moves the keyboard back from the secure field.' }).toBe('focused again')

  // Segmented: the same choice as a pop-up menu and radio buttons.
  await open(catalog, 'Segmented')
  const menu = catalog.getByTestId('segmented-menu')
  await expect(menu).toBeVisible({ timeout: 10_000 })
  await menu.getByRole('button').or(menu.and(catalog.getByRole('button'))).first().click()
  const global = catalog.getByRole('menuitemcheckbox', { name: 'Global' }).or(catalog.getByRole('menuitem', { name: 'Global' })).first()
  await expect(global, 'The menu style is a pop-up menu of the options.').toBeVisible({ timeout: 5_000 })
  await global.click()
  await expect.poll(() => pluginText(catalog.getByTestId('segmented-selected')), { timeout: 5_000, message: 'Choosing in the pop-up runs onChange.' }).toBe('Selected: global')
  const builtIn = catalog.getByTestId('segmented-radio').getByRole('radio', { name: 'Built-in' })
  await expect(builtIn, 'The radio style shows a radio button per option.').toBeVisible({ timeout: 5_000 })
  await builtIn.click()
  await expect.poll(() => pluginText(catalog.getByTestId('segmented-selected')), { timeout: 5_000, message: 'Choosing a radio button runs onChange.' }).toBe('Selected: builtin')
  await attachScreenshot(catalog, PROPS_CASE, 'Segmented atom: segmented, menu and radio styles')

  // ResizeHandle: dragging the pane's right edge.
  await open(catalog, 'ResizeHandle')
  const pane = catalog.getByTestId('resize-handle-pane'), handle = catalog.getByTestId('resize-handle-demo')
  await expect(handle).toBeVisible({ timeout: 10_000 })
  const [paneBox, handleBox] = [await box(pane), await box(handle)]
  expect(Math.abs(paneBox.width - 200)).toBeLessThanOrEqual(1)
  await inEachAppearance(catalog, async appearance => {
    await expect(pane, `The pane fills with 12% of the accent, #007AFF in ${appearance} too.`).toHaveCSS('background-color', /^color\(srgb 0 0\.478\d* 1 \/ 0\.12\)$/)
  })
  expect(Math.abs(handleBox.width - 9), 'The handle is a 9-point grab strip.').toBeLessThanOrEqual(1)
  expect(Math.abs(handleBox.x + handleBox.width / 2 - paneBox.x - paneBox.width), "The handle sits on the pane's right edge.").toBeLessThanOrEqual(2)
  expect(await pluginText(catalog.getByTestId('resize-handle-width'))).toBe('Width: 200')
  async function drag(by: number) {
    const frame = await box(handle)
    const [x, y] = [frame.x + frame.width / 2, frame.y + frame.height / 2]
    await catalog.mouse.move(x, y)
    await catalog.mouse.down()
    await new Promise(resolve => setTimeout(resolve, 200))
    for (let step = 1; step <= 10; step++) await catalog.mouse.move(x + by * step / 10, y)
    await catalog.mouse.up()
  }
  await drag(40)
  await expect.poll(async () => Math.abs((await box(pane)).width - 240), { timeout: 5_000, message: 'Dragging the handle 40 points widens the pane.' }).toBeLessThanOrEqual(3)
  await expect.poll(() => pluginText(catalog.getByTestId('resize-handle-ended')), { timeout: 5_000, message: "The drag's end runs onDragEnd." }).toBe('Drags ended: 1')
  await attachScreenshot(catalog, PROPS_CASE, 'ResizeHandle atom: a pane widened by its edge')
  await drag(132)
  await expect.poll(async () => Math.abs((await box(pane)).width - 320), { timeout: 5_000, message: 'Dragging farther clamps the pane to 320 points.' }).toBeLessThanOrEqual(2)
  await expect.poll(() => pluginText(catalog.getByTestId('resize-handle-ended')), { timeout: 5_000 }).toBe('Drags ended: 2')
  await attachScreenshot(catalog, PROPS_CASE, 'ResizeHandle atom: pane at its maximum width')

  // DatePicker: one value in three fields; editing a field runs onChange.
  await open(catalog, 'DatePicker')
  const picker = catalog.getByTestId('date-picker-demo')
  await expect(picker).toBeVisible({ timeout: 10_000 })
  const date = catalog.getByTestId('date-picker-date'), time = catalog.getByTestId('date-picker-time')
  await expect(date, 'The date and time components each have a field.').toBeVisible()
  await expect(time).toBeVisible()
  const fieldValues = (field: Locator) => field.innerText()
  const [dateBefore, timeBefore] = [await fieldValues(date), await fieldValues(time)]
  const value = catalog.getByTestId('date-picker-value')
  expect(await pluginText(value)).toBe('Value: 1767261600')
  // The native case clicks at 13% and 71% across the field, on its month and hour; the Electron
  // field's parts are spin buttons, so it clicks those parts by role.
  const calendar = picker.getByRole('group', { name: 'Calendar' })
  await picker.getByRole('spinbutton', { name: 'Month', exact: true }).click()
  await expect(calendar).toBeVisible()
  await catalog.keyboard.press('ArrowUp')
  await expect.poll(() => pluginText(value), { timeout: 5_000, message: 'Editing the date portion raises onChange.' }).not.toBe('Value: 1767261600')
  await expect.poll(() => fieldValues(date), { timeout: 5_000, message: 'The date-only field updates to the edited date.' }).not.toBe(dateBefore)
  const dateValue = await pluginText(value)
  await picker.getByRole('spinbutton', { name: 'Hour', exact: true }).click()
  await catalog.keyboard.press('ArrowUp')
  await expect.poll(() => pluginText(value), { timeout: 5_000, message: 'Editing the time portion raises onChange.' }).not.toBe(dateValue)
  await expect.poll(() => fieldValues(time), { timeout: 5_000, message: 'The time-only field updates to the edited time.' }).not.toBe(timeBefore)
  await expect(picker.getByRole('group', { name: 'Calendar' })).toBeVisible()
  await attachScreenshot(catalog, PROPS_CASE, 'DatePicker atom: date and time, date and time fields')
  await captureCatalogFrame(app, catalog, PROPS_CASE, 'framed-stack')
  const beforeDay = await pluginText(value)
  await calendar.getByRole('button', { name: '15', exact: true }).click()
  await expect(calendar).toBeHidden()
  await expect.poll(() => pluginText(value)).not.toBe(beforeDay)

})

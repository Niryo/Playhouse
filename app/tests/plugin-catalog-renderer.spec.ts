import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { isSelected, lastCommit, openCatalog, renderPluginSource, selectAtom } from './support/catalog'
import { accentMean, accentShare, decodePNG, pixel, pixelAt, type Bitmap } from './support/pixels'
import { expect, repositoryRoot, test, type Playhouse } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's atom pages (PlayhouseUITests+Cases30), running live in the daemon's plugin
 * runtime: every page's first commit, then the handlers of the Button, Disclosure, ChoiceBar,
 * Scroll, Toggle, TextField, Segmented, Menu, Editor, PillPicker, PressArea and Overlay pages,
 * with the readout showing the minimal commit each event made.
 */

const ATOMS = ['Stack', 'Text', 'Markdown', 'Icon', 'Image', 'Label', 'Button', 'Link', 'Spinner', 'Spacer', 'PillPicker', 'Card', 'Disclosure', 'Panel', 'Meter',
  'Scroll', 'Divider', 'ChoiceBar', 'Toggle', 'TextField', 'Segmented', 'Menu', 'PressArea', 'Overlay', 'Editor', 'Popover', 'StepSlider',
  'Modal', 'Page', 'SidePanel', 'ResizeHandle', 'DatePicker']
const EXAMPLES = ['task-item', 'agents-info', 'token-stats', 'skills-page', 'repository-chips', 'composer', 'done-archive']
const LOGO_SAMPLES: [number, number, [number, number, number]][] =
  [[0.08, 0.18, [0, 152, 188]], [0.45, 0.46, [0, 152, 188]], [0.88, 0.16, [104, 61, 238]], [0.50, 0.66, [249, 157, 33]]]

type Box = { x: number; y: number; width: number; height: number }

const bitmapOf = async (locator: Locator) => decodePNG(await locator.screenshot({ animations: 'disabled' }))

/**
 * The ink drawn inside `region` (points, relative to the bitmap's origin), grown by `margin`: its
 * width and height in points and the share of its ink box that is inked, against `background`.
 */
function ink(bitmap: Bitmap, scale: number, region: Box, background: number[], margin = 3) {
  const [left, top] = [Math.max(0, Math.floor((region.x - margin) * scale)), Math.max(0, Math.floor((region.y - margin) * scale))]
  const right = Math.min(bitmap.width, Math.ceil((region.x + region.width + margin) * scale))
  const bottom = Math.min(bitmap.height, Math.ceil((region.y + region.height + margin) * scale))
  let [minX, minY, maxX, maxY] = [Infinity, Infinity, -1, -1]
  const inked: [number, number][] = []
  for (let y = top; y < bottom; y++)
    for (let x = left; x < right; x++) {
      const value = pixel(bitmap, x, y)
      if (Math.max(...value.map((channel, index) => Math.abs(channel - background[index]))) < 60) continue
      inked.push([x, y])
      minX = Math.min(minX, x); minY = Math.min(minY, y); maxX = Math.max(maxX, x); maxY = Math.max(maxY, y)
    }
  if (maxX < 0) return { width: 0, height: 0, coverage: 0 }
  const area = (maxX - minX + 1) * (maxY - minY + 1)
  return { width: (maxX - minX + 1) / scale, height: (maxY - minY + 1) / scale, coverage: inked.length / area }
}

/** Where an element's first line of text starts, as the native case finds a menu item's first inked title column. */
const textStart = (locator: Locator) => locator.evaluate(element => {
  const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (!node.textContent?.trim()) continue
    const range = document.createRange()
    range.selectNodeContents(node)
    return range.getBoundingClientRect().left
  }
  return null
})

/**
 * `plugin render` carries props, event values and commits as JavaScript values with JSON.stringify's
 * rules (assertPluginValuesCrossWithJSONRules).
 */
function expectValuesCrossWithJSONRules(playhouse: Playhouse) {
  const find = (testID: string, tree: any): any => {
    if (!tree || typeof tree !== 'object') return undefined
    if (tree.props?.testID === testID) return tree
    for (const child of tree.children ?? []) {
      const found = find(testID, child)
      if (found) return found
    }
  }
  const text = (node: any) => (node?.children ?? []).map((child: any) => child.text ?? '').join('')
  const source = `function App() {
  var picked = React.useState("none");
  return h(Stack, { testID: "values" },
    h(Text, { testID: "props-echo" }, JSON.stringify(Playhouse.props)),
    h(Text, { testID: "nan", size: NaN, label: new Date(0) }, "x"),
    h(PillPicker, { testID: "pill", selected: "a", onChange: function (value) { picked[1](typeof value + " " + value); },
      options: [{ value: "a", label: "A", help: undefined, extra: function () {}, gone: { toJSON: function () { return undefined; } }, selfish: { toJSON: function () { return this; } } }, inherits] }),
    h(Text, { testID: "picked" }, picked[0]));
}
var inherits = Object.create({ inherited: "x" });
inherits.value = "b";
inherits.label = "B";
inherits.extraData = Playhouse.props.nested;
Playhouse.render(h(App));`
  const props = '{"nested":{"list":[1,2.5,"two",true,null],"flag":false,"a\\u0000b":"c\\u0000d"},"title":"Hi"}'
  const values = renderPluginSource(playhouse, source, false, ['--props', props, '--event', 'pill:onChange:b'])
  expect(values.errors).toEqual([])
  const expected = JSON.parse(props)
  expect(JSON.parse(text(find('props-echo', values.tree))), "The plugin's props reach JavaScript with their types and nesting intact.").toEqual(expected)
  const nan = find('nan', values.tree).props
  expect(nan.size, 'NaN crosses as null, as JSON.stringify sends it.').toBeNull()
  expect(nan.label, 'A Date crosses as its toJSON() string.').toBe('1970-01-01T00:00:00.000Z')
  const pill = find('pill', values.tree).props
  expect(pill.options, 'Undefined, function, undefined-toJSON and inherited fields are left out of nested values, and toJSON runs once (a self-returning one gives {}).')
    .toEqual([{ value: 'a', label: 'A', selfish: {} }, { value: 'b', label: 'B', extraData: expected.nested }])
  expect(pill.selected).toBe('a')
  expect(text(find('picked', values.tree)), 'An event value arrives as a JavaScript string.').toBe('string b')

  const circular = renderPluginSource(playhouse, 'var loop = {}; loop.self = loop; Playhouse.render(h(PillPicker, { selected: "a", options: [{ value: "a", label: "A", extra: loop }] }));', true)
  expect(circular.errors.some(error => error.includes('circular')), `A circular prop is reported: ${JSON.stringify(circular.errors)}`).toBe(true)
  const outOfRange = renderPluginSource(playhouse, '__native.commit([{ op: "createText", id: 1e300, text: "x" }]);', true)
  expect(outOfRange.errors.some(error => error.includes('Invalid commit') && error.includes('integer')),
    `An op whose node id is out of range is reported, not a crash: ${JSON.stringify(outOfRange.errors)}`).toBe(true)
  for (const [invalid, message] of [
    ['Playhouse.render(h(Text, { size: "large" }, "x"));', '<Text> has an invalid prop: size: expected a number, found a string'],
    ['Playhouse.render(h(Text, { lineLimit: 1.5 }, "x"));', '<Text> has an invalid prop: lineLimit: expected a whole number, found 1.5'],
    ['Playhouse.render(h(Label, { icon: "clock" }));', '<Label> has an invalid prop: text: missing'],
    ['Playhouse.render(h(PillPicker, { selected: "a", options: [{ value: "a" }] }));', '<PillPicker> has an invalid prop: options.0.label: missing']
  ]) {
    const failed = renderPluginSource(playhouse, invalid, true)
    expect(failed.errors.some(error => error.includes(message)), `${invalid} reports ${message}: ${JSON.stringify(failed.errors)}`).toBe(true)
  }
}

/** Scrolls the pointer's wheel over `scroll` until `done` holds, at most `attempts` times. */
async function wheelUntil(page: Page, scroll: Locator, deltaY: number, attempts: number, done: () => Promise<boolean>) {
  const box = (await scroll.boundingBox())!
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  for (let attempt = 0; attempt < attempts && !(await done()); attempt++) {
    await page.mouse.wheel(0, deltaY)
    await page.waitForTimeout(120)
  }
}

const CASE = 'test_plugin_renderer_commits_minimal_ops_and_runs_handlers'
// case-contract: test_plugin_renderer_commits_minimal_ops_and_runs_handlers | The Plugins menu opens the Plugin Catalog, whose sidebar lists every atom (Stack, Text, Markdown, Icon, Image, Label, Button, Link, Spinner, Spacer, PillPicker, Card, Disclosure, Panel, Meter, Scroll, Divider, ChoiceBar, Toggle, TextField, Segmented, Menu, PressArea, Overlay, Editor, Popover, StepSlider, Modal, Page, SidePanel, ResizeHandle, DatePicker) and the Task Item, Agents Info, Token Stats, Skills Page, Repository Chips, Composer and Done Archive examples; each atom page renders its JavaScript page through the React renderer into native SwiftUI with no plugin error and lists the atom's props. Clicking a Button atom runs its JavaScript onPress handler, whose state change commits a single text op on that Text's string node, and clicking a Disclosure's title runs its onToggle handler, which collapses it (its children hide while staying in the tree: one commit updating only the Disclosure's props and the state readout) and expands it again, and clicking a ChoiceBar's option runs its onChange handler with that option's value, which selects it (one commit updating only the ChoiceBar's props and the readout), while clicking the option already selected commits nothing, and the Scroll page's scroll view shrinks to its four rows, then, once added rows pass its 120-point maxHeight, stays 120 points tall and scrolls to reach the last row. On the Skills page's controls' pages, clicking the Toggle runs its onToggle handler, which flips it (one commit updating only the Toggle's props and the readout), typing in the TextField runs onChange with the new text, Return in it runs onSubmit and an arrow key runs onArrow with its direction, choosing a Segmented segment runs onChange with its value, choosing a Menu item runs onMenu with that item's id, and the PressArea tells a click (onPress) from a press and hold (onLongPress). On the Overlay page, the badge drawn over the chip's top trailing corner leaves the chip its own size and runs its own onPress. `plugin render` runs a plugin headlessly through the same runtime and node tree: the first render is one commit, each event sent by testID runs its handler and commits only the ops for the nodes that changed (a toggled label is one text op on one node), an interval advanced with --advance updates only its own node, and every bundled catalog page renders without errors. An unknown atom, an unknown or mistyped prop, a missing required prop, an event the atom doesn't raise, a child the atom can't hold, a string outside a Text or Markdown, or a handler that throws is reported in errors with exit 1 (a mistyped or missing prop, decoded straight from the plugin's values, names its path and what is wrong, such as size: expected a number, found a string or options.0.label: missing), and an event for a missing testID, an event the atom has no handler for, or an unknown catalog page is refused as invalid_argument. Commits, the plugin's props and event values cross between JavaScript and Swift as JavaScript values with JSON.stringify's rules: props keep their types and nesting, NaN becomes null, a Date becomes its ISO string, undefined, function and inherited fields are left out of nested values, toJSON is called once per value (one that returns itself gives an empty object), an event value arrives as a string, and a circular prop or an op whose node id is out of range is reported in errors. The Button page also shows a link-style Button and a large one (taller than a regular Button), each running onPress, the Menu page's disabled Run Now item is shown but can't be chosen and its Edit… item shows its pencil icon before its title, and its text pull-down (Codex, with its chevron, as the composer's provider picker) opens its items and runs onMenu with the chosen id (Chosen: claude); its chevron follows the title, which, with no tint set, is drawn in the label color; the prominent Button's bezel (in the system accent, as the Catalog sets no tint), the on Toggle's track, the chosen Segmented segment and the chosen radio button draw in the accent color, while a bordered Button, the switched-off Toggle and a segment not chosen don't, and the Icon page draws the app logo asset in its own colors (original) in a 50-point frame with its accessibility label, and its gallery shows every Playhouse icon once, in order and labelled with its SF Symbol name, each at that symbol's frame and ink box (archivebox at 15 points takes an 18 by 16 frame and draws 15 by 14 points of ink, an outline in the text color rather than a filled silhouette) and drawn by a glyph the app bundles for Linux, whose shapes paint only in GTK's symbolic foreground, among them the built-in plugins' plusminus, arrow.triangle.pull and gauge.with.dots.needle.33percent, and an SF Symbol outside that set (textformat.123) reaches the Icon atom by its name, which macOS draws and Linux draws as the puzzlepiece.extension glyph at that symbol's frame rather than nothing; a mistyped original or Menu item disabled is reported with its path. The Scroll page's lazy paged list raises onEndReached each time its end scrolls into view: it starts at 1 pages loaded, and scrolling to its end appends a page and then, scrolled to the new end, another (2, then 3 pages loaded); in `plugin render` each onEndReached is one commit that adds the page's rows and changes the readout. The TextField page's plain field (style plain) draws no border on its rounded Stack, so it is shorter than the rounded field, and typing in it runs its onChange. On the Editor page, Return in the editor runs onSubmit with the typed text (Last: submit hi) and Command-Return runs onSteerSubmit (Last: steer), and on the PillPicker page choosing the PR option runs onChange with its value (Selected: pr).
test('test_plugin_renderer_commits_minimal_ops_and_runs_handlers', async ({ playhouse }) => {
  test.setTimeout(1_200_000) // It opens every Catalog page before exercising the individual controls.
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-atom-Stack'), 'Plugins ▸ Plugin Catalog opens the catalog.').toBeVisible({ timeout: 15_000 })
  for (const example of EXAMPLES)
    await expect(catalog.getByTestId(`plugin-catalog-${example}`), `The sidebar lists the ${example} example.`).toBeVisible()

  const rendered = playhouse.cli<{ atoms: string[] }>('plugin', 'render', '--page', 'Stack')
  expect(rendered.atoms).toEqual(ATOMS)
  expect(await catalog.locator('[data-testid^="plugin-catalog-atom-"]').evaluateAll(rows => rows.map(row => row.getAttribute('data-testid'))),
    'The sidebar lists every atom, in order.').toEqual(ATOMS.map(atom => `plugin-catalog-atom-${atom}`))
  expectValuesCrossWithJSONRules(playhouse)
  for (const atom of ATOMS) {
    await expect(catalog.getByTestId(`plugin-catalog-atom-${atom}`), `The sidebar lists the ${atom} atom.`).toBeVisible({ timeout: 10_000 })
    await catalog.getByTestId(`plugin-catalog-atom-${atom}`).click()
    await expect(catalog.getByTestId('plugin-catalog-title'), `Selecting ${atom} shows its page.`).toHaveText(atom, { timeout: 10_000 })
    await expect(catalog.getByTestId('plugin-catalog-surface'), `The ${atom} page renders its JavaScript page.`).toBeVisible({ timeout: 10_000 })
    await expect(lastCommit(catalog), `The ${atom} page committed its first render.`).toBeVisible({ timeout: 10_000 })
    expect(await pluginText(lastCommit(catalog))).toMatch(/^Commit 1: initial render/)
    await expect(catalog.getByTestId('plugin-error'), `The ${atom} page renders without a plugin error.`).toHaveCount(0)
    await expect(catalog.getByTestId('plugin-node-error'), `Every node on the ${atom} page has a registered atom.`).toHaveCount(0)
    expect(await pluginText(catalog.getByTestId('plugin-catalog-props')), `The ${atom} page lists its props.`).not.toBe('')
    await attachScreenshot(catalog, CASE, `Plugin Catalog — ${atom}`)
  }

  await selectAtom(catalog, 'Text')
  await expect(catalog.getByTestId('text-title'), 'Text atoms render from the JavaScript page.').toBeVisible({ timeout: 10_000 })
  expect(await pluginText(catalog.getByTestId('text-title'))).toBe('Title: 13 semibold, tracking 0.35')

  // Button: a press is one text op on one node; a disabled Button calls nothing.
  await selectAtom(catalog, 'Button')
  const pressCount = catalog.getByTestId('button-press-count')
  await expect(pressCount).toBeVisible({ timeout: 10_000 })
  expect(await pluginText(pressCount)).toBe('Pressed 0 times')
  await catalog.getByTestId('button-plain').click()
  await expect.poll(() => pluginText(pressCount), { timeout: 5_000, message: 'The tap ran the JavaScript onPress handler.' }).toBe('Pressed 1 times')
  await expect.poll(() => pluginText(lastCommit(catalog)), { timeout: 5_000, message: 'The press committed one text op on one node.' }).toMatch(/^Commit 2: text → node /)
  await attachScreenshot(catalog, CASE, 'Button atom after one press')
  await catalog.getByTestId('button-disabled').click({ force: true })
  await catalog.waitForTimeout(2_000)
  expect(await pluginText(pressCount), "A disabled Button doesn't call its handler.").toBe('Pressed 1 times')
  expect(await pluginText(lastCommit(catalog)), 'No commit followed the disabled tap.').toMatch(/^Commit 2: /)
  const linkStyled = catalog.getByTestId('button-link'), large = catalog.getByTestId('button-large')
  await expect(linkStyled, 'The Button page shows a link-style button.').toBeVisible()
  await expect(large, 'The Button page shows a large button.').toBeVisible()
  expect((await large.boundingBox())!.height, 'A large Button is taller than a regular one.')
    .toBeGreaterThan((await catalog.getByTestId('button-automatic').boundingBox())!.height)
  const prominent = await bitmapOf(catalog.getByTestId('button-prominent'))
  expect(accentShare(prominent), "The prominent Button's bezel is the accent color.").toBeGreaterThan(0.4)
  expect(accentMean(prominent)?.[2] ?? 0, 'With no tint, the Catalog draws it in the system accent.').toBeGreaterThanOrEqual(235)
  expect(accentShare(await bitmapOf(catalog.getByTestId('button-bordered'))), "A bordered Button's bezel isn't tinted.").toBeLessThan(0.05)
  await large.hover()
  await attachScreenshot(catalog, CASE, 'Button atom hovered bordered control')
  await linkStyled.click()
  await expect.poll(() => pluginText(pressCount), { timeout: 5_000, message: 'The link-style Button runs its onPress.' }).toBe('Pressed 2 times')
  await large.click()
  await expect.poll(() => pluginText(pressCount), { timeout: 5_000, message: 'The large Button runs its onPress.' }).toBe('Pressed 3 times')
  await attachScreenshot(catalog, CASE, 'Button atom link style and large control size')

  // Icon: the logo in its own colors, the gallery of every Playhouse icon, and a symbol outside the set.
  await selectAtom(catalog, 'Icon')
  const logo = catalog.getByTestId('icon-asset-original')
  await expect(logo, 'The Icon page draws the app logo in its own colors.').toBeVisible({ timeout: 10_000 })
  const logoBox = (await logo.boundingBox())!
  expect(Math.abs(Math.max(logoBox.width, logoBox.height) - 50), 'The logo keeps its 50-point frame, the board header\'s size.').toBeLessThanOrEqual(1)
  await expect(logo).toHaveAttribute('aria-label', 'Playhouse logo')
  await attachElementScreenshot(logo, CASE, 'Icon atom original-color logo at its 50-point size')
  const logoImage = await bitmapOf(logo)
  for (const [x, y, rgb] of LOGO_SAMPLES) {
    const value = pixelAt(logoImage, x, y)
    expect(value.every((channel, index) => Math.abs(channel - rgb[index]) <= 30), `The logo draws ${rgb} at (${x}, ${y}): ${value}`).toBe(true)
  }
  await attachScreenshot(catalog, CASE, 'Icon atom with an original-color asset')
  const gallery = catalog.getByTestId('icon-gallery')
  await expect(gallery, 'The Icon page shows its gallery of every Playhouse icon.').toBeVisible({ timeout: 10_000 })
  await gallery.scrollIntoViewIfNeeded()
  const galleryIcons = await gallery.getByRole('img').evaluateAll((icons, origin) => icons.map(icon => {
    const rect = icon.getBoundingClientRect()
    return { label: icon.getAttribute('aria-label') ?? '', frame: { x: rect.x - origin.x, y: rect.y - origin.y, width: rect.width, height: rect.height } }
  }), await gallery.evaluate(element => { const rect = element.getBoundingClientRect(); return { x: rect.x, y: rect.y } }))
  const galleryLabels = galleryIcons.map(icon => icon.label)
  const expectedLabels = JSON.parse(readFileSync(join(repositoryRoot, 'scripts/fixtures/icon-gallery.json'), 'utf8'))
  expect(galleryLabels, 'All icons appear in catalog order.').toEqual(expectedLabels)
  expect(galleryIcons.length).toBe(103)
  expect(new Set(galleryLabels).size, 'The gallery shows each icon once.').toBe(103)
  for (const name of ['archivebox', 'tray', 'bubble.left.and.bubble.right', 'arrow.up', 'arrow.triangle.branch', 'sparkle', 'lightbulb.max', 'person.2', 'pause',
    'plusminus', 'arrow.triangle.pull', 'gauge.with.dots.needle.33percent'])
    expect(galleryLabels, `The gallery labels the ${name} icon with its name.`).toContain(name)
  await attachElementScreenshot(gallery, CASE, 'Icon gallery with every Playhouse icon')
  const galleryImage = await bitmapOf(gallery)
  const galleryScale = galleryImage.width / (await gallery.boundingBox())!.width
  const galleryBackground = pixel(galleryImage, 1, 1)
  const archivebox = galleryIcons.find(icon => icon.label === 'archivebox')!
  const archiveboxInk = ink(galleryImage, galleryScale, archivebox.frame, galleryBackground)
  expect(Math.abs(archiveboxInk.width - 15), `archivebox at 15 points draws 15 points of ink across: ${archiveboxInk.width}`).toBeLessThanOrEqual(1.5)
  expect(Math.abs(archiveboxInk.height - 14), `archivebox at 15 points draws 14 points of ink down: ${archiveboxInk.height}`).toBeLessThanOrEqual(1.5)
  expect(archiveboxInk.coverage, 'archivebox draws its outline in the text color, not a filled silhouette.').toBeLessThan(0.6)
  const blank = galleryIcons.filter(icon => ink(galleryImage, galleryScale, icon.frame, galleryBackground, 0).width < 1).map(icon => icon.label)
  expect(blank, 'Every gallery icon draws its glyph.').toEqual([])
  const substituteExample = catalog.getByTestId('icon-substitute-example'), substitute = catalog.getByTestId('icon-substitute')
  await expect(substituteExample, 'The Icon page shows an icon outside the set.').toBeVisible({ timeout: 5_000 })
  const substituteImage = await bitmapOf(substituteExample)
  const [exampleBox, substituteBox] = [(await substituteExample.boundingBox())!, (await substitute.boundingBox())!]
  const substituteInk = ink(substituteImage, substituteImage.width / exampleBox.width,
    { x: substituteBox.x - exampleBox.x, y: substituteBox.y - exampleBox.y, width: substituteBox.width, height: substituteBox.height }, pixel(substituteImage, 0, 0), 0)
  expect(substituteInk.width, `textformat.123 is drawn by its name: ${JSON.stringify(substituteInk)}`).toBeGreaterThanOrEqual(8)
  await attachElementScreenshot(substituteExample, CASE, 'Icon outside the Playhouse set')

  // Disclosure: the title's onToggle collapses and expands it, one commit each.
  await selectAtom(catalog, 'Disclosure')
  const disclosureToggle = catalog.getByTestId('disclosure-toggle')
  await expect(disclosureToggle).toBeVisible({ timeout: 10_000 })
  await expect(disclosureToggle).toHaveAttribute('data-accessibility-value', 'Expanded')
  await expect(catalog.getByTestId('disclosure-first'), 'An expanded Disclosure shows its children.').toBeVisible()
  await disclosureToggle.click()
  await expect(catalog.getByTestId('disclosure-first'), 'Clicking the title ran onToggle, which collapsed it.').toBeHidden({ timeout: 5_000 })
  await expect(disclosureToggle).toHaveAttribute('data-accessibility-value', 'Collapsed')
  expect(await pluginText(catalog.getByTestId('disclosure-state'))).toBe('Collapsed')
  await expect.poll(() => pluginText(lastCommit(catalog)), { timeout: 5_000, message: "Collapsing changed only the Disclosure's props and the readout." })
    .toMatch(/^Commit 2: update, text → nodes /)
  await attachScreenshot(catalog, CASE, 'Disclosure atom collapsed')
  await disclosureToggle.click()
  await expect(catalog.getByTestId('disclosure-first'), 'Expanding brings the children back.').toBeVisible({ timeout: 5_000 })
  await expect(disclosureToggle).toHaveAttribute('data-accessibility-value', 'Expanded')

  // ChoiceBar: choosing an option selects it in one commit; the selected option commits nothing.
  await selectAtom(catalog, 'ChoiceBar')
  const overviewChoice = catalog.getByTestId('choice-overview'), wastersChoice = catalog.getByTestId('choice-wasters')
  await expect(wastersChoice).toBeVisible({ timeout: 10_000 })
  expect(await isSelected(overviewChoice), 'The selected option carries the selected trait.').toBe(true)
  expect(await isSelected(wastersChoice)).toBe(false)
  await wastersChoice.click()
  await expect.poll(() => pluginText(catalog.getByTestId('choice-selected')), { timeout: 5_000, message: 'Clicking an option ran onChange with its value.' })
    .toBe('Selected: wasters')
  await expect.poll(async () => await isSelected(wastersChoice) && !(await isSelected(overviewChoice)), { timeout: 5_000, message: 'The chosen option is now the selected one.' })
    .toBe(true)
  await expect.poll(() => pluginText(lastCommit(catalog)), { timeout: 5_000, message: "Choosing changed only the ChoiceBar's props and the readout." })
    .toMatch(/^Commit 2: update, text → nodes /)
  await attachScreenshot(catalog, CASE, 'ChoiceBar atom after choosing Wasters')
  await wastersChoice.click()
  await catalog.waitForTimeout(2_000)
  expect(await pluginText(lastCommit(catalog)), 'Clicking the selected option commits nothing.').toMatch(/^Commit 2: /)

  // Scroll: shrinks to four rows, caps at 120 points past them, and scrolls to its last row; the
  // lazy list loads a page each time its end scrolls into view.
  await selectAtom(catalog, 'Scroll')
  const scroll = catalog.getByTestId('scroll-demo')
  await expect(scroll).toBeVisible({ timeout: 10_000 })
  await expect(catalog.getByTestId('scroll-row-4')).toBeVisible({ timeout: 5_000 })
  expect((await scroll.boundingBox())!.height, 'Four rows fit, so the Scroll shrinks to them.').toBeLessThan(119)
  await catalog.getByTestId('scroll-add').click()
  await expect.poll(() => pluginText(catalog.getByTestId('scroll-count')), { timeout: 5_000 }).toBe('8 rows')
  const lastRow = catalog.getByTestId('scroll-row-8')
  await expect(lastRow).toBeAttached({ timeout: 5_000 })
  await expect.poll(async () => Math.abs((await scroll.boundingBox())!.height - 120), { timeout: 5_000, message: 'Past its maxHeight the Scroll stays 120 points tall.' })
    .toBeLessThanOrEqual(1)
  const below = async () => {
    const [row, view] = [(await lastRow.boundingBox())!, (await scroll.boundingBox())!]
    return row.y + row.height > view.y + view.height + 1
  }
  expect(await below(), "The last row starts below the Scroll's visible area.").toBe(true)
  await wheelUntil(catalog, scroll, 60, 10, async () => !(await below()))
  expect(await below(), 'Scrolling inside the Scroll brings its last row into view.').toBe(false)
  await attachScreenshot(catalog, CASE, 'Scroll atom capped at 120 points and scrolled to its last row')
  const paged = catalog.getByTestId('scroll-paged'), pages = catalog.getByTestId('scroll-pages')
  await paged.scrollIntoViewIfNeeded()
  expect(await pluginText(pages), "The paged list's end starts out of view.").toBe('1 pages loaded')
  for (const expected of ['2 pages loaded', '3 pages loaded']) {
    await wheelUntil(catalog, paged, 200, 40, async () => (await pluginText(pages)) === expected)
    await expect.poll(() => pluginText(pages), { timeout: 5_000, message: 'Scrolling to the end loads the next page.' }).toBe(expected)
  }
  const pagedLastRow = catalog.getByTestId('scroll-paged-row-60')
  await wheelUntil(catalog, paged, 200, 20, async () => (await pagedLastRow.count()) > 0)
  await expect(pagedLastRow, "The third page's rows are in the list.").toBeAttached()
  await attachScreenshot(catalog, CASE, 'Lazy Scroll appended two pages as its end scrolled into view')

  // The Skills page's controls.
  await selectAtom(catalog, 'Toggle')
  const toggle = catalog.getByTestId('toggle-demo')
  await expect(toggle).toBeVisible({ timeout: 10_000 })
  expect(await isSelected(toggle), "The Toggle page's switch starts on.").toBe(true)
  expect(accentShare(await bitmapOf(toggle)), "An on switch's track is the accent color.").toBeGreaterThan(0.25)
  await toggle.click()
  await expect.poll(async () => !(await isSelected(toggle)) && (await pluginText(catalog.getByTestId('toggle-state'))) === 'Off',
    { timeout: 5_000, message: 'onToggle flipped the switch off.' }).toBe(true)
  await expect.poll(async () => accentShare(await bitmapOf(toggle)), { timeout: 5_000, message: "An off switch's track is gray." }).toBeLessThan(0.05)
  await expect.poll(() => pluginText(lastCommit(catalog)), { timeout: 5_000, message: "Toggling updated only the Toggle's props and the readout." })
    .toMatch(/^Commit 2: update, text → nodes /)
  await attachScreenshot(catalog, CASE, 'Toggle atom switched off')

  await selectAtom(catalog, 'TextField')
  const field = catalog.getByTestId('text-field-demo'), input = field.locator('input')
  await expect(field).toBeVisible({ timeout: 10_000 })
  await input.click()
  await catalog.keyboard.type('release')
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-value')), { timeout: 5_000, message: 'onChange received the typed text.' }).toBe('Text: release')
  const plainField = catalog.getByTestId('text-field-plain')
  await expect(plainField).toBeVisible({ timeout: 5_000 })
  const [plainBox, fieldBox, plainBoxStack] = [(await plainField.boundingBox())!, (await field.boundingBox())!, (await catalog.getByTestId('text-field-plain-box').boundingBox())!]
  expect(plainBox.height, 'The plain field draws no border, so it is shorter than the rounded one.').toBeLessThan(fieldBox.height - 1)
  expect(plainBox.x >= plainBoxStack.x - 0.5 && plainBox.y >= plainBoxStack.y - 0.5 && plainBox.x + plainBox.width <= plainBoxStack.x + plainBoxStack.width + 0.5
    && plainBox.y + plainBox.height <= plainBoxStack.y + plainBoxStack.height + 0.5, 'The plain field sits inside its rounded Stack.').toBe(true)
  await plainField.locator('input').click()
  await catalog.keyboard.type('quiet')
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-plain-value')), { timeout: 5_000, message: 'Typing in the plain field runs its onChange.' })
    .toBe('Plain: quiet')
  await input.click()
  await catalog.keyboard.press('ArrowDown')
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-key')), { timeout: 5_000, message: 'Down ran onArrow with its direction.' }).toBe('Key: down')
  await catalog.keyboard.press('ArrowUp')
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-key')), { timeout: 5_000, message: 'Up ran onArrow with its direction.' }).toBe('Key: up')
  await catalog.keyboard.press('Enter')
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-key')), { timeout: 5_000, message: 'Return ran onSubmit.' }).toBe('Key: return')
  await expect(input, 'The handled keys leave the text alone.').toHaveValue('release')
  await attachScreenshot(catalog, CASE, 'TextField atom after typing')
  await catalog.getByTestId('text-field-clear').click()
  await expect(input, 'The field shows the text its owner sets.').toHaveValue('', { timeout: 5_000 })
  await expect.poll(() => pluginText(catalog.getByTestId('text-field-value')), { timeout: 5_000, message: 'The cleared text reaches the readout (Text: with nothing after it).' }).toBe('Text:')

  await selectAtom(catalog, 'Segmented')
  const globalSegment = catalog.getByTestId('segmented-demo-global'), repoSegment = catalog.getByTestId('segmented-demo-repo')
  await expect(globalSegment).toBeVisible({ timeout: 10_000 })
  await globalSegment.click()
  await expect.poll(() => pluginText(catalog.getByTestId('segmented-selected')), { timeout: 5_000, message: "onChange received the segment's value." })
    .toBe('Selected: global')
  await expect.poll(() => isSelected(globalSegment), { timeout: 5_000 }).toBe(true)
  await expect.poll(async () => accentShare(await bitmapOf(globalSegment)), { timeout: 5_000, message: 'The chosen segment is the accent color.' }).toBeGreaterThan(0.4)
  expect(accentShare(await bitmapOf(repoSegment)), "A segment not chosen isn't tinted.").toBeLessThan(0.05)
  const radioGlobal = catalog.getByTestId('segmented-radio-global')
  await expect.poll(async () => accentShare(await bitmapOf(radioGlobal)), { timeout: 5_000, message: 'The chosen radio button is the accent color.' }).toBeGreaterThan(0.05)
  await attachScreenshot(catalog, CASE, 'Segmented atom on Global')

  await selectAtom(catalog, 'Menu')
  const menu = catalog.getByTestId('menu-demo')
  await expect(menu).toBeVisible({ timeout: 10_000 })
  await menu.click()
  const deleteItem = catalog.getByTestId('menu-delete')
  await expect(deleteItem, 'The Menu opens its items.').toBeVisible({ timeout: 5_000 })
  const revealItem = catalog.getByRole('menuitem', { name: 'Reveal in Finder' })
  await expect(revealItem).toBeVisible()
  const disabledItem = catalog.getByTestId('menu-disabled')
  await expect(disabledItem, 'The Menu shows its disabled item.').toBeVisible()
  await expect(disabledItem, "A disabled Menu item can't be chosen.").toHaveAttribute('aria-disabled', 'true')
  await attachScreenshot(catalog, CASE, 'Menu atom open with its groups')
  expect(await textStart(revealItem), 'The Reveal item draws its title.').not.toBeNull()
  const pencil = catalog.getByTestId('menu-edit').locator('.icon').first()
  await expect(pencil, 'The Edit… item shows its pencil icon.').toBeVisible()
  const [pencilBox, editTitleStart] = [(await pencil.boundingBox())!, await textStart(catalog.getByTestId('menu-edit'))]
  expect(pencilBox.x + pencilBox.width, 'The pencil sits before the Edit… title.').toBeLessThanOrEqual(editTitleStart! + 0.5)
  await deleteItem.click()
  await expect.poll(() => pluginText(catalog.getByTestId('menu-chosen')), { timeout: 5_000, message: "onMenu received the item's id." }).toBe('Chosen: delete')
  const textMenu = catalog.getByTestId('menu-text')
  await expect(textMenu).toBeVisible({ timeout: 5_000 })
  await expect(textMenu, 'The text pull-down draws its title.').toContainText('Codex')
  const [chevronBox, menuTitleStart] = [(await textMenu.locator('.chevron').boundingBox())!, await textStart(textMenu)]
  expect(chevronBox.x, 'A chevron follows the title.').toBeGreaterThan(menuTitleStart! + 4)
  expect(accentShare(await bitmapOf(textMenu)), 'With no tint, the pull-down draws its title in the label color.').toBeLessThan(0.05)
  await textMenu.click()
  const claude = catalog.getByTestId('menu-text-claude')
  await expect(claude, 'The text pull-down opens its items.').toBeVisible({ timeout: 5_000 })
  await claude.click()
  await expect.poll(() => pluginText(catalog.getByTestId('menu-chosen')), { timeout: 5_000, message: "The text pull-down's onMenu received the item's id." })
    .toBe('Chosen: claude')
  await attachScreenshot(catalog, CASE, 'Menu atom text pull-down after choosing Claude')

  await selectAtom(catalog, 'Editor')
  const editorInput = catalog.getByTestId('editor-input')
  await expect(editorInput, 'The Editor page shows its text view.').toBeVisible({ timeout: 10_000 })
  await editorInput.click()
  await catalog.keyboard.type('hi')
  await expect.poll(() => pluginText(catalog.getByTestId('editor-text')), { timeout: 5_000, message: 'Typing ran onChange.' }).toBe('Text: hi')
  await catalog.keyboard.press('Enter')
  await expect.poll(() => pluginText(catalog.getByTestId('editor-last')), { timeout: 5_000, message: 'Return ran onSubmit with the typed text.' }).toBe('Last: submit hi')
  await catalog.keyboard.press('ControlOrMeta+Enter')
  await expect.poll(() => pluginText(catalog.getByTestId('editor-last')), { timeout: 5_000, message: 'Command-Return ran onSteerSubmit.' }).toBe('Last: steer')
  await attachScreenshot(catalog, CASE, 'Editor atom after Return and Command-Return')

  await selectAtom(catalog, 'PillPicker')
  const pill = catalog.getByTestId('pill-picker')
  await expect(pill).toBeVisible({ timeout: 10_000 })
  await expect(pill, 'The PillPicker starts on its selected option.').toHaveAttribute('data-value', 'autopilot')
  await pill.click()
  const prOption = catalog.getByTestId('pill-option-pr')
  await expect(prOption).toBeVisible({ timeout: 5_000 })
  await expect(catalog.getByTestId('pill-option-merge'), 'Clicking the PillPicker opens every option.').toBeVisible()
  await attachElementScreenshot(catalog.getByTestId('plugin-catalog-surface'), CASE, 'PillPicker atom open with every option')
  await prOption.click()
  await expect.poll(() => pluginText(catalog.getByTestId('pill-selected')), { timeout: 5_000, message: "onChange received the option's value." }).toBe('Selected: pr')
  await expect(catalog.getByTestId('pill-option-merge'), 'The PillPicker folds back.').toHaveCount(0, { timeout: 5_000 })
  await expect(pill, 'The PillPicker folds back onto PR.').toHaveAttribute('data-value', 'pr', { timeout: 5_000 })
  await attachElementScreenshot(catalog.getByTestId('plugin-catalog-surface'), CASE, 'PillPicker atom folded back on PR')

  await selectAtom(catalog, 'PressArea')
  const area = catalog.getByTestId('press-area-demo')
  await expect(area).toBeVisible({ timeout: 10_000 })
  await area.click()
  await expect.poll(() => pluginText(catalog.getByTestId('press-area-count')), { timeout: 5_000, message: 'A click runs onPress.' }).toBe('Clicked 1 · held 0')
  const areaBox = (await area.boundingBox())!
  await catalog.mouse.move(areaBox.x + areaBox.width / 2, areaBox.y + areaBox.height / 2)
  await catalog.mouse.down()
  await catalog.waitForTimeout(1_000)
  await catalog.mouse.up()
  await expect.poll(() => pluginText(catalog.getByTestId('press-area-count')), { timeout: 5_000, message: 'A press and hold runs onLongPress, not onPress.' })
    .toBe('Clicked 1 · held 1')
  await attachScreenshot(catalog, CASE, 'PressArea atom after a click and a press and hold')

  await selectAtom(catalog, 'Overlay')
  const overlaid = catalog.getByTestId('overlay-base'), overlayBadge = catalog.getByTestId('overlay-badge')
  await expect(overlaid).toBeVisible({ timeout: 10_000 })
  await expect(overlayBadge).toBeVisible({ timeout: 10_000 })
  const [baseBox, badgeBox, countBox] = [(await overlaid.boundingBox())!, (await overlayBadge.boundingBox())!, (await catalog.getByTestId('overlay-count').boundingBox())!]
  expect(Math.abs(countBox.y - (baseBox.y + baseBox.height + 12)), 'The badge drawn over the chip leaves it its own size.').toBeLessThanOrEqual(1.5)
  expect(Math.abs(badgeBox.width - 20)).toBeLessThanOrEqual(1)
  expect(Math.abs(badgeBox.x + badgeBox.width / 2 - (baseBox.x + baseBox.width + 6 - 10)), "The badge sits on the chip's trailing edge, moved 6 points out.")
    .toBeLessThanOrEqual(1.5)
  expect(Math.abs(badgeBox.y + badgeBox.height / 2 - (baseBox.y - 6 + 10)), "The badge sits on the chip's top edge, moved 6 points up.").toBeLessThanOrEqual(1.5)
  await overlayBadge.click()
  await expect.poll(() => pluginText(catalog.getByTestId('overlay-count')), { timeout: 5_000, message: 'The badge runs its own onPress.' }).toBe('Pressed the badge 1 times')
  await attachScreenshot(catalog, CASE, "Overlay atom: a badge on a chip's top trailing corner")
})

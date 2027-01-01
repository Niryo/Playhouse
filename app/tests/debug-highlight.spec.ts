import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { captureElement, expect, test } from './support/playhouse'
import { accessibilityViolations, clickMenuItem, highlightChecked, highlightSettles, openCatalog, outlines, selectAtom } from './support/catalog'

const CASE = 'test_debug_highlight_native_atoms_outlines_atoms'

// case-contract: test_debug_highlight_native_atoms_outlines_atoms | Debug ▸ Highlight Native Atoms outlines every atom view without moving it, so UI built from plugin atoms reads apart from plain SwiftUI. `plugin render` reports the container atoms (Stack, Panel, Card, Scroll, Disclosure, Overlay, Popover, Modal, Page, SidePanel), every one of them a known atom, and every other atom is a leaf. With the item off no atom carries an outline; turned on, the board's task card is outlined live, its Card as a container and its Text as a leaf, at the same frame as with it off, and the Plugin Catalog outlines each atom type it renders, including Spacer, Card and PillPicker, as a container or a leaf to match, the Card and the PillPicker keep the same frames as with it off, and hovering a Text atom shows a label naming its type that goes away when the pointer leaves. The setting persists: after a relaunch the reopened catalog is still outlined, and turning the item off removes every outline.
test('test_debug_highlight_native_atoms_outlines_atoms', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(360_000) // It opens and checks every atom's catalog page.
  const rendered = playhouse.cli<{ atoms: string[]; containerAtoms: string[] }>('plugin', 'render', '--page', 'Card')
  const atoms = rendered.atoms
  const containers = new Set(rendered.containerAtoms)
  expect([...containers].sort(), 'Only the structural atoms are containers.')
    .toEqual(['Card', 'Disclosure', 'Modal', 'Overlay', 'Page', 'Panel', 'Popover', 'Scroll', 'SidePanel', 'Stack'])
  for (const container of containers) expect(atoms, 'Every container is a known atom.').toContain(container)

  const taskID = playhouse.createTaskFixture('Highlighted card', { roots: [playhouse.repository()] })
  let app = await playhouse.launch()
  const board = await app.firstWindow()
  board.on('pageerror', error => console.error(error))
  await expect(board.getByTestId(`task-card-${taskID}`)).toBeVisible({ timeout: 15_000 })
  await expect(outlines(board), 'With the item off no atom carries an outline.').toHaveCount(0)
  expect(await highlightChecked(app)).toBe(false)
  await captureElement(board.locator('body'), CASE, 'highlight-off-board')

  // The board's task card is the task item built from atoms (model.ts cardTree): turned on, the
  // highlight outlines it live, its Card as a container and its Text as a leaf, at the same frame.
  const boardCard = board.getByTestId(`task-card-${taskID}`)
  // The card's test ID names its pressable chrome; the Card atom's root holds it, the content and the outline.
  const cardRoot = boardCard.locator('xpath=..')
  const cardOutlines = (atom: string) => cardRoot.locator(
    `[data-testid="atom-highlight-container"][aria-label="${atom}"], [data-testid="atom-highlight-leaf"][aria-label="${atom}"]`)
  const boardCardFrame = await boardCard.boundingBox()
  await clickMenuItem(app, 'highlight-native-atoms')
  expect(await highlightSettles(app, true), 'Choosing the item checks it.').toBe(true)
  await expect.poll(() => cardOutlines('Card').count(), { timeout: 5_000, message: "Turning the item on outlines the board's task card live." })
    .toBeGreaterThan(0)
  await expect(cardOutlines('Card').first(), "The task card's Card is outlined as a container.").toHaveAttribute('data-testid', 'atom-highlight-container')
  expect(await cardOutlines('Text').count(), "The task card's Text atoms are outlined.").toBeGreaterThan(0)
  await expect(cardOutlines('Text').first(), 'A Text atom is outlined as a leaf.').toHaveAttribute('data-testid', 'atom-highlight-leaf')
  expect(await boardCard.boundingBox(), "The outline doesn't move or resize the task card.").toEqual(boardCardFrame)
  await captureElement(board.locator('body'), CASE, 'highlight-on-board-task-card')
  await captureElement(cardRoot, CASE, 'highlight-on-board-task-card-close-up')
  await clickMenuItem(app, 'highlight-native-atoms')
  expect(await highlightSettles(app, false), 'Choosing it again clears its check.').toBe(true)
  await expect(outlines(board), "Turning the item off removes the board's outlines.").toHaveCount(0, { timeout: 5_000 })

  const catalog = await openCatalog(app)
  expect(await catalog.title(), 'The catalog has its own window.').toBe('Plugin Catalog')
  await selectAtom(catalog, 'Card')
  const card = catalog.getByTestId('card-demo')
  await expect(card).toBeVisible()
  await expect(outlines(catalog), "With the item off the catalog's atoms carry no outline.").toHaveCount(0)
  const cardFrame = await card.boundingBox()
  await selectAtom(catalog, 'PillPicker')
  const picker = catalog.getByTestId('pill-picker')
  await expect(picker).toBeVisible()
  await expect(outlines(catalog)).toHaveCount(0)
  const pickerFrame = await picker.boundingBox()
  // The atoms as they ship, without outlines, pass the accessibility checks on every page.
  for (const atom of atoms) {
    await selectAtom(catalog, atom)
    expect(await accessibilityViolations(catalog, '[data-testid="plugin-catalog-surface"]'),
      `The ${atom} page has no serious accessibility violation.`).toEqual([])
  }
  await selectAtom(catalog, 'PillPicker')
  await expect(picker).toBeVisible()
  expect(await picker.boundingBox()).toEqual(pickerFrame)
  await captureElement(catalog.locator('.catalog'), CASE, 'highlight-off-pill-picker')

  await clickMenuItem(app, 'highlight-native-atoms')
  expect(await highlightSettles(app, true), 'Choosing the item checks it.').toBe(true)
  await expect.poll(() => outlines(catalog).count(), { message: "Turning the item on outlines the catalog's atoms live." })
    .toBeGreaterThan(0)
  expect(await picker.boundingBox(), "The outline doesn't move or resize the PillPicker.").toEqual(pickerFrame)
  await captureElement(catalog.locator('.catalog'), CASE, 'highlight-on-pill-picker')

  for (const atom of atoms) {
    await selectAtom(catalog, atom)
    await expect(catalog.getByTestId('plugin-error'), `The ${atom} page renders without a plugin error.`).toHaveCount(0)
    const role = containers.has(atom) ? 'container' : 'leaf'
    const opposite = containers.has(atom) ? 'leaf' : 'container'
    await expect(outlines(catalog, atom).and(catalog.getByTestId(`atom-highlight-${role}`)).first(),
      `The ${atom} page outlines ${atom} as a ${role}.`).toBeAttached({ timeout: 5_000 })
    await expect(outlines(catalog, atom).and(catalog.getByTestId(`atom-highlight-${opposite}`)),
      `The ${atom} page never outlines ${atom} as a ${opposite}.`).toHaveCount(0)
    expect(await accessibilityViolations(catalog, '[data-testid="plugin-catalog-surface"]'),
      `The ${atom} page has no serious accessibility violation with its outlines.`).toEqual([])
    if (atom === 'Card') {
      await expect(card).toBeVisible()
      expect(await card.boundingBox(), "The outline doesn't move or resize the Card.").toEqual(cardFrame)
      await captureElement(catalog.locator('.catalog'), CASE, 'highlight-on-card')
    }
    if (atom === 'Spacer') await captureElement(catalog.locator('.catalog'), CASE, 'highlight-on-spacer')
  }
  expect(await accessibilityViolations(catalog, 'nav'), 'The catalog sidebar has no serious accessibility violation.').toEqual([])

  await selectAtom(catalog, 'Card')
  const pressed = catalog.getByTestId('card-pressed')
  await expect(pressed).toBeVisible()
  const hoverLabels = catalog.getByTestId('atom-hover-label')
  // The sidebar is a point outside the catalog's atoms.
  await catalog.getByTestId('plugin-catalog-atom-Card').hover()
  await expect(hoverLabels, 'No type label shows while the pointer is off the atoms.').toHaveCount(0)
  await pressed.hover()
  const pressedLabel = pressed.locator(':scope > .outline > [data-testid="atom-hover-label"]')
  await expect(pressedLabel, 'Hovering a Text atom shows a label naming its type.').toBeVisible()
  await expect(pressedLabel).toHaveText('Text')
  await captureElement(catalog.locator('.catalog'), CASE, 'highlight-on-hovering-text')
  await catalog.getByTestId('plugin-catalog-atom-Card').hover()
  await expect(hoverLabels, 'The type label goes away when the pointer leaves the atom.').toHaveCount(0)

  // The design system behind the atoms: keyboard through the catalog, the saved theme, reduced
  // motion and the platform's symbols (Electron-only checks; the native case relies on AppKit's).
  const selected = catalog.getByTestId('plugin-catalog-atom-Card')
  await selected.focus()
  await catalog.keyboard.press('ArrowDown')
  const next = atoms[atoms.indexOf('Card') + 1]
  await expect(catalog.getByTestId('plugin-catalog-title'), 'Down selects the next atom.').toHaveText(next)
  await expect(catalog.getByTestId(`plugin-catalog-atom-${next}`), 'The selected row takes the focus.').toBeFocused()
  await catalog.keyboard.press('Home')
  await expect(catalog.getByTestId('plugin-catalog-title'), 'Home selects the first atom.').toHaveText(atoms[0])
  await catalog.keyboard.press('End')
  await expect(catalog.getByTestId('plugin-catalog-title'), 'End selects the last atom.').toHaveText(atoms[atoms.length - 1])
  const ring = await catalog.getByTestId(`plugin-catalog-atom-${atoms[atoms.length - 1]}`).evaluate(row => {
    const style = getComputedStyle(row)
    return `${style.outlineStyle} ${style.outlineWidth}`
  })
  expect(ring, "The focused row shows the token focus ring, not the browser's default.").toBe('solid 3px')
  const windowColor = () => catalog.evaluate(() => getComputedStyle(document.querySelector('.catalog')!).backgroundColor)
  for (const [theme, color] of [['dark', 'rgb(30, 30, 30)'], ['light', 'rgb(255, 255, 255)']] as const) {
    expect(playhouse.cli<{ appearance: string }>('settings', 'set-appearance', theme).appearance).toBe(theme)
    await expect.poll(() => catalog.evaluate(() => document.documentElement.dataset.theme), {
      message: `The open catalog follows the saved ${theme} appearance by itself.`, timeout: 10_000
    }).toBe(theme)
    expect(await windowColor(), `The ${theme} window color comes from the tokens.`).toBe(color)
  }
  // The build may write the same duration as 200ms or .2s, so compare its length.
  const milliseconds = (name: string) => catalog.evaluate(value => {
    const duration = getComputedStyle(document.documentElement).getPropertyValue(value).trim()
    return parseFloat(duration) * (duration.endsWith('ms') ? 1 : 1_000)
  }, name)
  await catalog.emulateMedia({ reducedMotion: 'reduce' })
  expect(await milliseconds('--ph-duration-base'), 'Reduce Motion stops the token transitions.').toBe(0)
  await catalog.emulateMedia({ reducedMotion: 'no-preference' })
  expect(await milliseconds('--ph-duration-base')).toBe(200)
  await selectAtom(catalog, 'Icon')
  const hammer = catalog.locator('[data-testid="icon-hammer"] [data-icon="hammer"], [data-icon="hammer"][data-testid="icon-hammer"]').first()
  await expect(hammer).toBeVisible()
  const source = () => hammer.evaluate(icon => getComputedStyle(icon).maskImage || getComputedStyle(icon).webkitMaskImage)
  if (process.platform === 'darwin') await expect.poll(source, { message: 'macOS draws the SF Symbol itself.' }).toContain('data:image/png')
  else await expect.poll(source, { message: 'Linux draws the bundled hammer glyph.' }).toContain('data:image/svg+xml')

  // The setting persists in this profile's preferences across a relaunch.
  await app.close()
  const preferences = JSON.parse(readFileSync(join(playhouse.root, 'electron-preferences.json'), 'utf8'))
  expect(preferences.highlightNativeAtoms).toBe(true)
  app = await playhouse.launch()
  await app.firstWindow()
  expect(await highlightChecked(app), 'After a relaunch the item is still checked.').toBe(true)
  const relaunched = await openCatalog(app)
  await selectAtom(relaunched, 'Card')
  await expect(relaunched.getByTestId('card-demo')).toBeVisible()
  await expect.poll(() => outlines(relaunched).count(), { message: 'After a relaunch the catalog is still outlined.' }).toBeGreaterThan(0)
  await captureElement(relaunched.locator('.catalog'), CASE, 'highlight-still-on-after-relaunch')
  await clickMenuItem(app, 'highlight-native-atoms')
  for (const window of app.windows()) {
    await expect(outlines(window), 'Turning the item off removes every outline.').toHaveCount(0)
  }
  expect(JSON.parse(readFileSync(join(playhouse.root, 'electron-preferences.json'), 'utf8')).highlightNativeAtoms).toBe(false)
})

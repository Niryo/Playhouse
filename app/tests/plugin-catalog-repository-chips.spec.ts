import { captureCatalogFrame } from './support/catalog'
import type { Locator } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { lastCommit, openCatalog, selectExample } from './support/catalog'
import { decodePNG, pixel } from './support/pixels'
import { expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'

/**
 * The Plugin Catalog's Repository Chips example (PlayhouseUITests+Cases32): RepositoryChips.js
 * running live beside the task header's chips and Add repository picker (repositories/model.ts
 * chipsTree and pickerTree) built from the same sample models, every element the same size, and
 * each side keeping its own state through the search, the arrows, the +2 list and the chips' actions.
 */

type Box = { x: number; y: number; width: number; height: number }
const box = async (locator: Locator): Promise<Box> => (await locator.boundingBox())!
/** frame.insetBy(dx: -1, dy: -1).contains(inner) */
const contains = (outer: Box, inner: Box) =>
  inner.x >= outer.x - 1 && inner.y >= outer.y - 1 && inner.x + inner.width <= outer.x + outer.width + 1 && inner.y + inner.height <= outer.y + outer.height + 1
/** A row's accessible text as the native button joins it: its lines, comma separated. */
const rowLabel = async (row: Locator) => (await row.innerText()).split('\n').map(line => line.trim()).filter(Boolean).join(', ')
/** The pull request number's drawn colour, as red, green and blue from 0 to 1. */
async function numberColor(link: Locator): Promise<number[]> {
  const text = await link.locator('[data-atom="Text"]').first().evaluate(element => getComputedStyle(element).color)
  const numbers = (text.match(/[\d.]+/g) ?? []).map(Number)
  const scale = text.startsWith('color(') ? 1 : 255
  return numbers.slice(0, 3).map(value => value / scale)
}
/** inkWidth: the span of columns holding ink (pixels well off the button's corner colour), in CSS pixels. */
async function inkWidth(button: Locator): Promise<number> {
  const image = decodePNG(await button.screenshot({ scale: 'css', animations: 'disabled' }))
  const corner = pixel(image, 0, 0)
  let min = image.width, max = -1
  for (let y = 0; y < image.height; y++) for (let x = 0; x < image.width; x++) {
    const [r, g, b] = pixel(image, x, y)
    if (Math.max(Math.abs(r - corner[0]), Math.abs(g - corner[1]), Math.abs(b - corner[2])) > 0.1 * 255) { min = Math.min(min, x); max = Math.max(max, x) }
  }
  return max < 0 ? 0 : max - min + 1
}

const CASE = 'test_plugin_repository_chips_renders_from_atoms_like_native'
// case-contract: test_plugin_repository_chips_renders_from_atoms_like_native | The Plugin Catalog's Repository Chips page shows the task header's repository chips and the Add repository picker their GitHub button opens, composed in JavaScript from atoms beside the native SwiftUI chips and picker the task header uses, built from the same atoms and sample models. Both show a capsule chip per repository however many worktrees it has (the branch icon and its name, never a branch, then right of the name a link per pull request of all its worktrees: its number colored by state, #425 open on backend) carrying a 20-point circular remove badge on its top trailing corner, the first two chips (the sample's maxVisible) then a +2 capsule button labelled 2 more repositories whose popover lists the other chips (mre and packer), the 28-point circular GitHub button labelled Add repository with a 12-point plus badge at its bottom trailing corner, and the picker: Suggestions from the suggestion folder with its Change… button, the search with the saved repositories' placeholder, the Recent header and one row per recent repository (its name and path) with the first highlighted, in a 280-point list that stops growing at 180 points and scrolls, each at the same size in both, and the JavaScript tree uses only atoms (Overlay, Panel, Stack, Text, Icon, Button, Link, Spacer, Popover, TextField, Scroll) with the task header's identifiers. Typing in the JavaScript search runs onChange (Last: search pla); Down and Up run onArrow (Last: down, then Last: up) and move the highlight while the native picker's highlight stays put; Return runs onSubmit with the highlighted row (Last: submit mobile-app) and closes the picker; the GitHub button shows it again (Last: open picker) and hides it (Last: close picker); clicking a row runs its onPress (Last: select Website); Change… runs its handler (Last: choose folder); clicking a chip runs its onPress (Last: edit backend) without re-rendering the other chip; and its remove badge removes it (Last: remove backend) while the native chips keep theirs. The chip of a repository with two worktrees (Playhouse) shows only its name, at the same size in both, and its actions name the repository: clicking it runs Last: edit Playhouse, and its remove badge, whose help says it removes Playhouse and its 2 worktrees, removes the chip (Last: remove Playhouse). The +2 button opens its list (Last: open more), and pressing it again or Escape closes it (Last: close more); a listed chip acts like the others, clicking it runs Last: edit mre and closes the list, and removing a chip in the row brings the next one out of the list. A chip raises no onChange, so sending it one is refused as invalid_argument.
test('test_plugin_repository_chips_renders_from_atoms_like_native', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  const app = await playhouse.launch()
  await app.firstWindow()
  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-repository-chips'), 'Plugins ▸ Plugin Catalog lists the Repository Chips example.').toBeVisible({ timeout: 15_000 })
  await selectExample(catalog, 'repository-chips')
  const jsSide = catalog.getByTestId('plugin-catalog-js-repository-chips')
  const nativeSide = catalog.getByTestId('plugin-catalog-native-repository-chips')
  await expect(jsSide, 'The page shows the JavaScript chips and picker.').toBeVisible()
  await expect(nativeSide, 'The page shows the native chips and picker.').toBeVisible()
  await expect(catalog.getByTestId('plugin-error'), 'The JavaScript page renders without errors.').toHaveCount(0)
  await expect(catalog.getByTestId('plugin-node-error'), 'Every node on the JavaScript page has a registered atom.').toHaveCount(0)

  const js = (id: string) => jsSide.getByTestId(id).first()
  const native = (id: string) => nativeSide.getByTestId(id).first()
  /** The open +N list sits in a popover over the window, outside either side. */
  const listed = (id: string) => catalog.getByTestId(id).first()
  async function assertSameSize(id: string) {
    const [jsElement, nativeElement] = [js(id), native(`native-${id}`)]
    await expect(jsElement, `The JavaScript side has ${id}.`).toBeVisible({ timeout: 10_000 })
    await expect(nativeElement, `The native side has ${id}.`).toBeVisible({ timeout: 10_000 })
    const [a, b] = [await box(jsElement), await box(nativeElement)]
    expect(Math.abs(a.width - b.width), `${id} has the same width in both (${a.width} vs ${b.width}).`).toBeLessThanOrEqual(1)
    expect(Math.abs(a.height - b.height), `${id} has the same height in both (${a.height} vs ${b.height}).`).toBeLessThanOrEqual(1)
  }
  const commit = lastCommit(jsSide)
  const lastAction = js('js-last-action')
  const nativeLastAction = native('native-last-action')
  const expectLast = (label: Locator, text: string, message?: string) =>
    expect.poll(() => pluginText(label), { timeout: 5_000, message: message ?? `The readout reads ${text}.` }).toBe(text)

  for (const id of ['conversation-repository-badge-backend', 'remove-conversation-repository-backend', 'conversation-repository-badge-Playhouse',
    'remove-conversation-repository-Playhouse', 'conversation-repository-chip-Playhouse',
    'conversation-repository-overflow-button', 'add-conversation-repository-button',
    'conversation-repository-suggestion-parent', 'choose-repository-suggestion-parent-button', 'conversation-repository-search',
    'conversation-repository-recent-header', 'conversation-repository-list', 'conversation-repository-recent-mre',
    'conversation-repository-recent-mobile-app', 'conversation-repository-recent-Website',
    'conversation-repository-chip-backend', 'task-header-pr-link-425']) {
    await assertSameSize(id)
  }
  // The chip links its worktree's pull request right of the repository name, inside the capsule.
  for (const prefix of ['', 'native-']) {
    const side = prefix ? native : js
    const [capsule, badge, link] = [side(`${prefix}conversation-repository-chip-backend`), side(`${prefix}conversation-repository-badge-backend`), side(`${prefix}task-header-pr-link-425`)]
    await expect(link, 'The link names its pull request.').toHaveAttribute('aria-label', 'Pull request #425')
    await expect(link, 'The link reads its state.').toHaveAttribute('data-accessibility-value', 'open')
    const [capsuleBox, badgeBox, linkBox] = [await box(capsule), await box(badge), await box(link)]
    expect(linkBox.x, `${prefix}The pull request sits right of the repository name.`).toBeGreaterThanOrEqual(badgeBox.x + badgeBox.width - 1)
    expect(contains(capsuleBox, linkBox), `${prefix}The pull request sits inside the chip.`).toBe(true)
    expect(contains(capsuleBox, badgeBox), `${prefix}The chip holds the name too.`).toBe(true)
    const [red, green, blue] = await numberColor(link)
    expect(green > red + 0.1 && green > blue + 0.1, `${prefix}An open pull request's number is green: ${[red, green, blue]}`).toBe(true)
  }
  const [jsInk, nativeInk] = [await numberColor(js('task-header-pr-link-425')), await numberColor(native('native-task-header-pr-link-425'))]
  expect(Math.hypot(...jsInk.map((value, index) => value - nativeInk[index])), 'Both chips color the number alike.').toBeLessThan(0.08)
  await attachElementScreenshot(js('conversation-repository-chip-backend'), CASE, 'Repository chips: the JavaScript chip with its pull request link')
  await attachElementScreenshot(native('native-conversation-repository-chip-backend'), CASE, 'Repository chips: the native chip with its pull request link')
  const jsPicker = js('js-repository-picker-panel')
  const nativePicker = native('native-repository-picker-panel')
  const [jsPickerBox, nativePickerBox] = [await box(jsPicker), await box(nativePicker)]
  expect(Math.abs(jsPickerBox.width - nativePickerBox.width), 'The picker is the same width in both.').toBeLessThanOrEqual(1)
  expect(Math.abs(jsPickerBox.height - nativePickerBox.height), 'The picker is the same height in both.').toBeLessThanOrEqual(1)
  expect(Math.abs(jsPickerBox.width - 304), 'The picker is 304 points wide: a 280-point column inside 12 points of padding.').toBeLessThanOrEqual(1)
  // The chip and its remove badge, as the header's own chips are checked.
  const chip = js('conversation-repository-badge-backend')
  const remove = js('remove-conversation-repository-backend')
  const [chipBox, removeBox] = [await box(chip), await box(remove)]
  expect(chipBox.height, 'A chip is prominent.').toBeGreaterThanOrEqual(28)
  expect(Math.abs(removeBox.width - 20), 'The remove badge is a 20-point circle.').toBeLessThanOrEqual(1)
  expect(Math.abs(removeBox.height - 20)).toBeLessThanOrEqual(1)
  expect(removeBox.x + removeBox.width / 2, "The remove badge sits on the chip's trailing corner.").toBeGreaterThan(chipBox.x + chipBox.width / 2)
  expect(removeBox.y + removeBox.height / 2, "The remove badge sits on the chip's top corner.").toBeLessThan(chipBox.y + chipBox.height / 2)
  await expect(remove).toHaveAttribute('aria-label', 'Remove backend')
  const [addJS, addNative] = [js('add-conversation-repository-button'), native('native-add-conversation-repository-button')]
  const [addBox, sideBox] = [await box(addJS), await box(jsSide)]
  expect(Math.abs(addBox.width - 28), 'The GitHub button is a 28-point circle.').toBeLessThanOrEqual(1)
  expect(Math.abs(addBox.height - 28)).toBeLessThanOrEqual(1)
  await expect(addJS).toHaveAttribute('aria-label', 'Add repository')
  expect(addBox.x + addBox.width, `The chips, +2 and + fit the column untruncated: ${JSON.stringify(addBox)} in ${JSON.stringify(sideBox)}`).toBeLessThanOrEqual(sideBox.x + sideBox.width + 1)
  await expect(addNative).toHaveAttribute('aria-label', 'Add repository')
  for (const button of [addJS, addNative]) {
    expect(await inkWidth(button), 'The GitHub mark and trailing plus together span more than the 16-point icon.').toBeGreaterThan(17)
  }
  await attachScreenshot(catalog, CASE, 'GitHub Add repository buttons in the catalog')
  await attachElementScreenshot(addNative, CASE, 'GitHub Add repository button with plus badge')
  expect(await pluginText(js('conversation-repository-suggestion-parent'))).toBe('Suggestions from /Users/demo/git')
  const search = js('conversation-repository-search').locator('input')
  await expect(search, 'The search shows the saved repositories.').toHaveAttribute('placeholder', 'backend, Playhouse ↵')
  const listBox = await box(js('conversation-repository-list'))
  expect(Math.abs(listBox.height - 180), 'Five rows would be 210 points; the list stops at 180.').toBeLessThanOrEqual(1)
  expect(Math.abs(listBox.width - 280)).toBeLessThanOrEqual(1)
  // A row is one button whose text joins its name and the path under it.
  for (const row of [js('conversation-repository-recent-mobile-app'), native('native-conversation-repository-recent-mobile-app')]) {
    expect(await rowLabel(row), 'A row shows its path under its name.').toBe('mobile-app, /Users/demo/git/mobile-app')
  }
  expect(await catalog.locator('main').evaluate(node => node.scrollWidth - node.clientWidth)).toBe(0)
  expect((await box(jsSide)).y).toBe((await box(nativeSide)).y)
  await attachScreenshot(catalog, CASE, 'Repository chips: JavaScript beside native, the picker on Recent')
  await captureCatalogFrame(app, catalog, CASE, 'framed-repository-chips')
  // Five rows don't fit in 180 points: the last is below the fold until the list scrolls.
  const bottom = (value: Box) => value.y + value.height
  for (const [list, last] of [[js('conversation-repository-list'), js('conversation-repository-recent-dotfiles')],
    [native('native-conversation-repository-list'), native('native-conversation-repository-recent-dotfiles')]] as const) {
    await expect(last).toBeAttached({ timeout: 5_000 })
    expect(bottom(await box(last)), 'The last row starts below the list\'s bottom edge.').toBeGreaterThan(bottom(await box(list)) + 1)
    const resting = bottom(await box(last))
    const frame = await box(list)
    await catalog.mouse.move(frame.x + frame.width / 2, frame.y + frame.height / 2)
    await catalog.mouse.wheel(0, 200)
    await expect.poll(async () => bottom(await box(last)), { timeout: 5_000, message: 'The wheel scroll over the list moves it.' }).toBeLessThan(resting - 1)
    await expect.poll(async () => bottom(await box(last)) <= bottom(await box(list)) + 1, { timeout: 5_000, message: 'Scrolling the list reaches its last row.' }).toBe(true)
    expect(Math.abs((await box(list)).height - 180), 'Scrolling leaves the list 180 points tall.').toBeLessThanOrEqual(1)
    await catalog.mouse.wheel(0, -200)
    await expect.poll(async () => bottom(await box(last)) > bottom(await box(list)) + 1, { timeout: 5_000, message: 'Scrolling back up hides the last row again.' }).toBe(true)
  }
  await attachScreenshot(catalog, CASE, 'Repository chips: the picker lists scrolled back to the top')

  // The search: typing runs onChange, the arrows run onArrow, Return runs onSubmit.
  await search.click()
  await search.pressSequentially('pla')
  await expectLast(lastAction, 'Last: search pla', 'Typing in the search ran onChange with the text.')
  await search.press('ControlOrMeta+a')
  await search.press('Backspace')
  await expect(search, 'The search is empty again, so the recent rows show.').toHaveValue('', { timeout: 5_000 })
  await search.press('ArrowDown')
  await expectLast(lastAction, 'Last: down', 'Down ran onArrow.')
  await search.press('ArrowDown')
  await search.press('ArrowUp')
  await expectLast(lastAction, 'Last: up', 'Up ran onArrow.')
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: "Moving the highlight updated the rows' panels." }).toContain('update')
  await attachScreenshot(catalog, CASE, 'Repository chips: the JavaScript highlight moved to mobile-app')
  await search.press('Enter')
  await expectLast(lastAction, 'Last: submit mobile-app', 'Return added the highlighted row.')
  await expect(jsPicker, 'Adding closed the JavaScript picker.').toHaveCount(0, { timeout: 5_000 })
  await expect(nativePicker, 'The native picker stays open.').toBeVisible()
  // The native highlight never moved: its Return adds the first row.
  const nativeSearch = native('native-conversation-repository-search').locator('input')
  await nativeSearch.click()
  await nativeSearch.press('Enter')
  await expectLast(nativeLastAction, 'Last: submit mre', 'The native picker keeps its own highlight.')
  await expect(nativePicker).toHaveCount(0, { timeout: 5_000 })

  // The + button shows and hides the picker.
  await addJS.click()
  await expect(jsPicker, 'The + button showed the picker again.').toBeVisible({ timeout: 5_000 })
  await expectLast(lastAction, 'Last: open picker')
  await addJS.click()
  await expectLast(lastAction, 'Last: close picker', 'The + button hid the picker.')
  await expect(jsPicker).toHaveCount(0)
  await addJS.click()
  await expect(js('conversation-repository-recent-Website')).toBeVisible({ timeout: 5_000 })
  await js('conversation-repository-recent-Website').click()
  await expectLast(lastAction, 'Last: select Website', 'Clicking a row ran its onPress.')
  await addJS.click()
  await expect(js('choose-repository-suggestion-parent-button')).toBeVisible({ timeout: 5_000 })
  await js('choose-repository-suggestion-parent-button').click()
  await expectLast(lastAction, 'Last: choose folder', 'Change… ran its handler.')

  // The +2 button lists the other chips in a popover; a listed chip acts like the others.
  const jsOverflow = js('conversation-repository-overflow-button')
  await expect(jsOverflow).toHaveAttribute('aria-label', '2 more repositories')
  const overflowBox = await box(jsOverflow)
  expect(Math.abs(overflowBox.height - 28), `The +2 capsule is as tall as a chip: ${JSON.stringify(overflowBox)}`).toBeLessThanOrEqual(1)
  expect(overflowBox.width, `The +2 capsule hugs its count: ${JSON.stringify(overflowBox)}`).toBeLessThan(60)
  await jsOverflow.click()
  const jsListed = listed('conversation-repository-badge-mre')
  await expect(jsListed, 'The JavaScript +2 lists mre.').toBeVisible({ timeout: 5_000 })
  await expect(listed('conversation-repository-badge-packer')).toBeVisible()
  await expectLast(lastAction, 'Last: open more')
  await attachElementScreenshot(listed('conversation-repository-overflow-popover'), CASE, "Repository chips: the JavaScript +2 button's list")
  await jsListed.click()
  await expectLast(lastAction, 'Last: edit mre', 'A listed chip runs its onPress.')
  await expect(jsListed, 'A listed chip closes the list.').toHaveCount(0, { timeout: 5_000 })
  await jsOverflow.click()
  await expect(jsListed).toBeVisible({ timeout: 5_000 })
  await jsOverflow.click()
  await expectLast(lastAction, 'Last: close more', 'Pressing +2 again closes the list.')
  await expect(jsListed).toHaveCount(0, { timeout: 5_000 })
  await jsOverflow.click()
  await expect(jsListed).toBeVisible({ timeout: 5_000 })
  await catalog.keyboard.press('Escape')
  await expectLast(lastAction, 'Last: close more', 'Escape runs onDismiss and closes the list.')
  await expect(jsListed).toHaveCount(0, { timeout: 5_000 })

  // A chip opens its settings; its remove badge removes it.
  await chip.click()
  await expectLast(lastAction, 'Last: edit backend', 'Clicking a chip ran its onPress.')
  await expect.poll(() => pluginText(commit), { timeout: 5_000, message: 'Clicking a chip re-rendered no chip.' }).toContain(': text → node ')
  await remove.click()
  await expect(js('conversation-repository-badge-backend'), 'The remove badge removed its chip.').toHaveCount(0, { timeout: 5_000 })
  await expectLast(lastAction, 'Last: remove backend')
  await expect(js('conversation-repository-badge-Playhouse')).toBeVisible()
  await expect(js('conversation-repository-badge-mre'), 'Removing a chip in the row brings the next one out of the list.').toBeVisible({ timeout: 5_000 })
  await expect(js('conversation-repository-overflow-button')).toHaveAttribute('aria-label', '1 more repository', { timeout: 5_000 })
  await expect(native('native-conversation-repository-badge-backend'), 'The native chips keep theirs.').toBeVisible()
  await expect(catalog.getByTestId('native-conversation-repository-badge-mre'), 'The native mre chip stays behind +2.').toHaveCount(0)
  await attachScreenshot(catalog, CASE, 'Repository chips: the JavaScript backend chip removed, native kept')

  // A repository with two worktrees: one chip with only its name, its actions naming the repository.
  const worktreeChip = { js: js('conversation-repository-badge-Playhouse'), native: native('native-conversation-repository-badge-Playhouse') }
  for (const side of [worktreeChip.js, worktreeChip.native]) {
    expect(await pluginText(side), 'The chip names no branch.').toBe('Playhouse')
  }
  const [worktreeJS, worktreeNative] = [await box(worktreeChip.js), await box(worktreeChip.native)]
  expect(Math.abs(worktreeJS.height - worktreeNative.height)).toBeLessThanOrEqual(1)
  expect(Math.abs(worktreeJS.width - worktreeNative.width)).toBeLessThanOrEqual(1)
  await expect(js('remove-conversation-repository-Playhouse'), 'The badge removes the repository and its worktrees.')
    .toHaveAttribute('title', 'Remove Playhouse and its 2 worktrees from this task')
  await attachElementScreenshot(native('native-conversation-repository-chip-Playhouse'), CASE, "Repository chips: one native chip for Playhouse's two worktrees")
  await worktreeChip.js.click()
  await expectLast(lastAction, 'Last: edit Playhouse', "The repository's chip ran its onPress.")

  // The native +N button lists the other chips in a popover.
  const nativeOverflow = native('native-conversation-repository-overflow-button')
  await expect(nativeOverflow).toHaveAttribute('aria-label', '2 more repositories')
  await nativeOverflow.click()
  const nativeListed = listed('native-conversation-repository-badge-packer')
  await expect(nativeListed, 'The native +2 lists the other chips.').toBeVisible({ timeout: 5_000 })
  await expect(listed('native-conversation-repository-badge-mre')).toBeVisible()
  await expectLast(nativeLastAction, 'Last: open more')
  await attachScreenshot(catalog, CASE, "Repository chips: the native +2 button's list of the other chips")
  await attachElementScreenshot(listed('native-conversation-repository-overflow-popover'), CASE, 'Repository chips: the chips past maxVisible, listed by +2')
  await catalog.keyboard.press('Escape')
  await expectLast(nativeLastAction, 'Last: close more', 'Escape closes the list.')
  await expect(nativeListed).toHaveCount(0, { timeout: 5_000 })
  await js('remove-conversation-repository-Playhouse').click()
  await expectLast(lastAction, 'Last: remove Playhouse', "The remove badge removed the repository's chip.")
  await expect(worktreeChip.js).toHaveCount(0, { timeout: 5_000 })
  await expect(js('conversation-repository-badge-packer'), 'With two chips left the list empties into the row.').toBeVisible({ timeout: 5_000 })
  await expect(js('conversation-repository-overflow-button')).toHaveCount(0)
  await expect(worktreeChip.native, 'The native chips keep theirs.').toBeVisible()
})

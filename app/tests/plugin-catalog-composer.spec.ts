import type { Locator } from '@playwright/test'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { clickMenuItem, openCatalog, outlines, renderPluginSource, selectExample } from './support/catalog'
import { decodePNG, pixel } from './support/pixels'
import { captureDirectory, expect, test } from './support/playhouse'
import { pluginText } from './support/plugins'
import { openTask } from './support/transcript'

/**
 * The Plugin Catalog's Composer example (PlayhouseUITests+Cases32): a task's own composer box
 * outlined as atoms by Debug ▸ Highlight Native Atoms, then Composer.js running live above the
 * conversation's composer box (composer/model.ts composerTree) built from the same sample model,
 * every control the same size, and each side keeping its own draft, modes, provider and model.
 */

type Box = { x: number; y: number; width: number; height: number }
const box = async (locator: Locator): Promise<Box> => (await locator.boundingBox())!
/** isOrangePixel (PlayhouseUITestSupport03): the mode buttons' highlight and icon. */
const isOrange = ([r, g, b]: number[]) => r / 255 > 0.45 && r / 255 > g / 255 + 0.08 && g / 255 > b / 255 + 0.08
async function orangePixels(element: Locator): Promise<number> {
  const image = decodePNG(await element.screenshot({ scale: 'css', animations: 'disabled' }))
  let count = 0
  for (let y = 0; y < image.height; y++) for (let x = 0; x < image.width; x++) if (isOrange(pixel(image, x, y))) count++
  return count
}
/** modeBackgroundTintFraction: the share of a mode button's pixels carrying its faint orange fill. */
async function tintFraction(element: Locator): Promise<number> {
  const image = decodePNG(await element.screenshot({ scale: 'css', animations: 'disabled' }))
  let tinted = 0
  for (let y = 0; y < image.height; y++) for (let x = 0; x < image.width; x++) {
    const [r, , b] = pixel(image, x, y)
    const warmth = (r - b) / 255
    if (warmth > 0.06 && warmth < 0.35) tinted++
  }
  return tinted / Math.max(1, image.width * image.height)
}
const value = (element: Locator) => element.getAttribute('data-accessibility-value')

const CASE = 'test_plugin_composer_renders_from_atoms_like_native'
// case-contract: test_plugin_composer_renders_from_atoms_like_native | The Plugin Catalog's Composer page shows the conversation composer's box composed in JavaScript from atoms above the native SwiftUI box the conversation uses, built from the same atoms and sample data, each as wide as the page's 764-point column and with the composer's identifiers (the native side prefixed native-), and the JavaScript tree uses only atoms (Panel, Stack, Editor, Button, Icon, Menu, Spacer, Popover, Text, Divider, StepSlider). Both show the editor with its message placeholder, the attach button (a Button labelled Attach files with the paperclip icon), the Skills button (the plain Button atom with the sparkles icon, labelled Skills), the Plan button (labelled Plan mode, the lightbulb.max icon), the Optimized context button right after it (labelled Optimized context, the gauge with a curved arrow icon) and the Goal button (labelled Goal, the GoalIcon asset), all Off with no highlight, the Claude provider menu, the Sonnet 5.5 model button with its Medium effort, the schedule button and a send button that is disabled while the draft is empty, each at the same size in both. Typing in the JavaScript editor runs onChange (Last: edit) and enables Send, Send runs its handler (Last: send followed by the draft) and clears the editor, and the native editor keeps its own text. The attach button runs onPress (Last: attach). The Optimized context button runs onPress (Last: optimized context on), reads On with an orange highlight and icon while Plan and Goal stay off, and pressing it again turns it off (Last: optimized context off). The Plan button runs onPress (Last: plan on), reads On with an orange highlight and icon and shows the Start Implementing button, and pressing it again turns Plan off (Last: plan off) and hides Start Implementing; the Goal button (Last: goal on) reads On with an orange highlight and shows the goal placeholder, and turning Plan on turns Goal off and turning Goal on turns Plan off, so the two are never on together; choosing Codex in the provider menu runs onMenu (Last: provider codex) and shows its title. The model button runs onPress and opens its popover (Last: model picker open) listing the models with the current one checked and the effort slider; choosing a model runs onPress (Last: model claude-opus-5-5), checks it instead and changes the button's model name, moving the effort slider to its last step runs onChange with that effort's value (Last: effort xhigh) and changes the button's effort to Extra High, and Escape runs onDismiss (Last: model picker closed). The schedule button opens its popover (Last: schedule open), whose content stays native. The conversation's own composer is this box: with Debug ▸ Highlight Native Atoms on, a task's composer shows its editor as an Editor atom, its model button in a Popover atom and its provider menu as a Menu atom, with its attach, Skills, Plan, provider, model and send identifiers, and turning the highlight on or off keeps the task open. A Popover shows the children after its first (its anchor) in the popover, so one with only an anchor is valid.
test('test_plugin_composer_renders_from_atoms_like_native', async ({ playhouse }) => {
  test.setTimeout(300_000)
  // A task's conversation composes its composer box from atoms: with Highlight Native Atoms on,
  // its editor is an Editor atom and its model button sits in a Popover atom.
  // An installed provider (the Codex fixture, as the native launch has one) gives the composer its model button.
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  playhouse.createTaskFixture('Atom composer', { roots: [playhouse.repository()] })
  const app = await playhouse.launch()
  const board = await app.firstWindow()
  await openTask(board, 'Atom composer')
  const conversationEditor = board.getByTestId('message-composer')
  await expect(conversationEditor, 'The conversation shows its composer.').toBeVisible({ timeout: 15_000 })
  await clickMenuItem(app, 'highlight-native-atoms')
  const composer = board.getByTestId('chat-composer')
  const atomOutlines = (atom: string) => outlines(board, atom).and(composer.locator('[data-testid^="atom-highlight-"]'))
  await expect(outlines(board).first(), "The highlight outlines the window's atoms.").toBeAttached({ timeout: 5_000 })
  await expect(board.getByTestId('task-view-title'), 'Turning the highlight on keeps the task open.').toBeVisible()
  await expect(conversationEditor).toBeVisible()
  await expect(atomOutlines('Editor'), "The conversation's editor is the Editor atom.").toHaveCount(1, { timeout: 5_000 })
  await expect(atomOutlines('Editor').first()).toHaveAttribute('data-testid', 'atom-highlight-leaf')
  expect(await atomOutlines('Popover').count(), 'The model button sits in a Popover atom.').toBeGreaterThanOrEqual(1)
  await expect(atomOutlines('Popover').first()).toHaveAttribute('data-testid', 'atom-highlight-container')
  expect(await atomOutlines('Menu').count(), 'The provider menu is a Menu atom.').toBeGreaterThanOrEqual(1)
  for (const id of ['message-composer-scroll-view', 'composer-attach-button', 'open-skills-button', 'conversation-plan-button', 'conversation-provider-menu', 'model-picker-menu', 'send-message-button']) {
    await expect(board.getByTestId(id).first(), `The conversation's composer keeps ${id}.`).toBeVisible()
  }
  await attachScreenshot(board, CASE, "Composer: the conversation's composer outlined as atoms")
  await clickMenuItem(app, 'highlight-native-atoms')
  await expect(atomOutlines('Editor')).toHaveCount(0, { timeout: 5_000 })
  await expect(board.getByTestId('task-view-title'), 'Turning the highlight off keeps the task open.').toBeVisible()
  await expect(conversationEditor).toBeVisible()

  // A Popover shows the children after its anchor; one with only an anchor is valid.
  const lone = renderPluginSource(playhouse, 'Playhouse.render(h(Popover, { isPresented: false }, h(Text, null, "Anchor")));')
  expect(lone.errors, `A Popover with only an anchor renders without errors: ${JSON.stringify(lone)}`).toHaveLength(0)

  const catalog = await openCatalog(app)
  await expect(catalog.getByTestId('plugin-catalog-composer'), 'Plugins ▸ Plugin Catalog lists the Composer example.').toBeVisible({ timeout: 15_000 })
  await selectExample(catalog, 'composer')
  const jsSide = catalog.getByTestId('plugin-catalog-js-composer')
  const nativeSide = catalog.getByTestId('plugin-catalog-native-composer')
  await expect(jsSide, 'The page shows the JavaScript composer.').toBeVisible()
  await expect(nativeSide, 'The page shows the native composer.').toBeVisible()
  await expect(catalog.getByTestId('plugin-error'), 'The JavaScript composer renders without errors.').toHaveCount(0)
  await expect(catalog.getByTestId('plugin-node-error'), 'Every node of the JavaScript composer has a registered atom.').toHaveCount(0)

  const js = (id: string) => jsSide.getByTestId(id).first()
  const native = (id: string) => nativeSide.getByTestId(id).first()
  /** An open popover sits over the window, outside either side. */
  const popover = (id: string) => catalog.getByTestId(id).first()
  async function assertSameSize(id: string) {
    const [jsElement, nativeElement] = [js(id), native(`native-${id}`)]
    await expect(jsElement, `The JavaScript composer has ${id}.`).toBeVisible({ timeout: 10_000 })
    await expect(nativeElement, `The native composer has ${id}.`).toBeVisible({ timeout: 10_000 })
    // A control that just appeared may still be settling into its layout.
    await expect.poll(async () => {
      const [a, b] = [await box(jsElement), await box(nativeElement)]
      return Math.abs(a.width - b.width) <= 1 && Math.abs(a.height - b.height) <= 1
    }, { timeout: 5_000, message: `${id} has the same size in both (${JSON.stringify(await box(jsElement))} vs ${JSON.stringify(await box(nativeElement))}).` }).toBe(true)
  }
  const lastJS = js('js-last-action')
  const lastNative = native('native-last-action')
  const expectLast = (label: Locator, text: string, message?: string) =>
    expect.poll(() => pluginText(label), { timeout: 5_000, message: message ?? `The readout reads ${text}.` }).toBe(text)
  const placeholder = (side: Locator, text: string) => side.getByText(text, { exact: true })
  /** attachRegionScreenshot: the window's area spanning `elements`, with a small margin. */
  async function regionScreenshot(elements: Locator[], name: string) {
    const boxes = await Promise.all(elements.map(box))
    const [x, y] = [Math.min(...boxes.map(b => b.x)) - 6, Math.min(...boxes.map(b => b.y)) - 6]
    const clip = { x, y, width: Math.max(...boxes.map(b => b.x + b.width)) + 6 - x, height: Math.max(...boxes.map(b => b.y + b.height)) + 6 - y }
    await catalog.screenshot({ clip, path: join(captureDirectory(CASE), `${name}.png`), animations: 'disabled' })
  }

  for (const id of ['message-composer-scroll-view', 'composer-attach-button', 'open-skills-button', 'conversation-plan-button',
    'conversation-optimized-context-button', 'conversation-goal-button',
    'conversation-provider-menu', 'model-picker-menu',
    'schedule-task-button', 'send-message-button']) {
    await assertSameSize(id)
  }
  await expect(js('open-skills-button')).toHaveAttribute('aria-label', 'Skills')
  await expect(native('native-open-skills-button')).toHaveAttribute('aria-label', 'Skills')
  await expect(js('model-picker-menu')).toHaveAttribute('aria-label', 'Model: Sonnet 5.5, effort: Medium')
  await expect(native('native-model-picker-menu')).toHaveAttribute('aria-label', 'Model: Sonnet 5.5, effort: Medium')
  await expect(js('conversation-provider-menu')).toHaveAttribute('aria-label', 'Provider: Claude')
  await expect(js('send-message-button'), 'Send is disabled while the draft is empty.').toBeDisabled()
  await expect(native('native-send-message-button')).toBeDisabled()
  const [jsBox, nativeBox] = [await box(jsSide), await box(nativeSide)]
  expect(jsBox.y + jsBox.height, 'The JavaScript composer sits above the native one.').toBeLessThanOrEqual(nativeBox.y + 1)
  await expect(placeholder(jsSide, 'Message…'), 'The JavaScript editor shows its placeholder.').toBeVisible()
  await expect(placeholder(nativeSide, 'Message…'), 'The native editor shows its placeholder.').toBeVisible()
  // The box fills the 764-point column: its editor is the column less the box's 13-point padding.
  expect(Math.abs((await box(js('message-composer-scroll-view'))).width - 738), 'The JavaScript composer is 764 points wide.').toBeLessThanOrEqual(1)
  expect(Math.abs((await box(native('native-message-composer-scroll-view'))).width - 738), 'The native composer is 764 points wide.').toBeLessThanOrEqual(1)
  await attachScreenshot(catalog, CASE, 'Composer: JavaScript above native, both empty')

  // Typing runs onChange and enables Send; Send runs its handler and clears the editor. Each side keeps its own text.
  const jsEditor = js('message-composer')
  await expect(jsEditor, 'The JavaScript editor is a text view.').toBeVisible({ timeout: 10_000 })
  await jsEditor.click()
  await jsEditor.pressSequentially('hello')
  await expectLast(lastJS, 'Last: edit', 'Typing ran onChange.')
  await expect(js('send-message-button'), 'A draft enables Send.').toBeEnabled({ timeout: 5_000 })
  await expect(native('native-send-message-button'), 'The native composer keeps its own draft.').toBeDisabled()
  await expect(placeholder(jsSide, 'Message…'), 'A draft hides the placeholder.').toHaveCount(0)
  await attachScreenshot(catalog, CASE, 'Composer: text typed into the JavaScript editor')
  await js('send-message-button').click()
  await expectLast(lastJS, 'Last: send hello', 'Send ran its handler with the draft.')
  await expect(placeholder(jsSide, 'Message…'), 'Send cleared the editor.').toBeVisible({ timeout: 5_000 })
  await expect(js('send-message-button')).toBeDisabled()

  // The native box's editor is the conversation's own ChatEditor, inside native-message-composer-scroll-view.
  const nativeEditor = native('native-message-composer-scroll-view').getByTestId('message-composer')
  await nativeEditor.click()
  await nativeEditor.pressSequentially('hi')
  await expectLast(lastNative, 'Last: edit', 'The native editor ran its action too.')
  await expect(native('native-send-message-button')).toBeEnabled({ timeout: 5_000 })
  await native('native-send-message-button').click()
  await expectLast(lastNative, 'Last: send hi')

  await expect(js('composer-attach-button')).toHaveAttribute('aria-label', 'Attach files')
  await js('composer-attach-button').click()
  await expectLast(lastJS, 'Last: attach', 'The attach button ran onPress.')

  // The Plan and Goal buttons toggle, and turning one on turns the other off.
  for (const [side, prefix, last] of [[jsSide, '', lastJS], [nativeSide, 'native-', lastNative]] as const) {
    const control = (id: string) => side.getByTestId(prefix + id).first()
    const [attach, skills, plan, goal] = [await box(control('composer-attach-button')), await box(control('open-skills-button')),
      await box(control('conversation-plan-button')), await box(control('conversation-goal-button'))]
    expect(attach.x + attach.width, `${prefix}The attach button leads the toolbar.`).toBeLessThanOrEqual(skills.x)
    expect(skills.x + skills.width, `${prefix}Plan follows the Skills button.`).toBeLessThanOrEqual(plan.x)
    expect(plan.x + plan.width, `${prefix}Goal follows Plan.`).toBeLessThanOrEqual(goal.x)
    const optimized = control('conversation-optimized-context-button')
    const optimizedBox = await box(optimized)
    expect(plan.x + plan.width, `${prefix}Optimized context follows Plan.`).toBeLessThanOrEqual(optimizedBox.x + 1)
    expect(optimizedBox.x + optimizedBox.width, `${prefix}Goal follows Optimized context.`).toBeLessThanOrEqual(goal.x + 1)
    await expect(optimized).toHaveAttribute('aria-label', 'Optimized context')
    expect(await value(optimized), `${prefix}Optimized context starts off.`).toBe('Off')
    expect(await orangePixels(optimized), `${prefix}Optimized context has no orange highlight while off.`).toBeLessThan(5)
    await optimized.click()
    await expectLast(last, 'Last: optimized context on', `${prefix}The Optimized context button turns on.`)
    await expect(optimized).toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
    await expect.poll(() => orangePixels(optimized), { timeout: 3_000, message: `${prefix}Optimized context is highlighted orange while on.` }).toBeGreaterThan(20)
    expect(await value(control('conversation-plan-button')), `${prefix}Optimized context leaves Plan off.`).toBe('Off')
    expect(await value(control('conversation-goal-button')), `${prefix}Optimized context leaves Goal off.`).toBe('Off')
    await optimized.click()
    await expectLast(last, 'Last: optimized context off', `${prefix}Pressing Optimized context again turns it off.`)
    await expect(optimized).toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    await expect(control('conversation-plan-button')).toHaveAttribute('aria-label', 'Plan mode')
    expect(await value(control('conversation-plan-button')), 'Plan starts off.').toBe('Off')
    expect(await orangePixels(control('conversation-plan-button')), `${prefix}Plan has no orange highlight while off.`).toBeLessThan(5)
    await control('conversation-plan-button').click()
    await expectLast(last, 'Last: plan on', 'The Plan button turns Plan mode on.')
    await expect(control('conversation-plan-button')).toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
    await expect.poll(() => orangePixels(control('conversation-plan-button')), { timeout: 3_000, message: `${prefix}Plan is highlighted orange while on.` }).toBeGreaterThan(20)
    expect(await tintFraction(control('conversation-plan-button')), `${prefix}Plan's background is tinted orange while on.`).toBeGreaterThan(0.25)
    expect(await tintFraction(control('conversation-goal-button')), `${prefix}Goal's background has no orange tint while off.`).toBeLessThan(0.05)
    await expect(control('start-implementing-button'), 'Plan mode shows Start Implementing.').toBeVisible({ timeout: 5_000 })
    await control('conversation-plan-button').click()
    await expectLast(last, 'Last: plan off', 'Pressing Plan again turns it off.')
    await expect(control('conversation-plan-button')).toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
    await expect(control('start-implementing-button'), 'Leaving Plan mode hides Start Implementing.').toHaveCount(0, { timeout: 5_000 })
    await control('conversation-plan-button').click()
    await expect(control('conversation-plan-button')).toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
  }
  await assertSameSize('start-implementing-button')
  await assertSameSize('conversation-plan-button')
  await attachScreenshot(catalog, CASE, 'Composer: Plan on in both, highlighted orange, with Start Implementing')
  await regionScreenshot([js('composer-attach-button'), js('conversation-goal-button')], 'Composer: attach, Skills, Plan (on) and Goal, close up')
  await js('conversation-goal-button').click()
  await expectLast(lastJS, 'Last: goal on', 'The Goal button turns goal entry on.')
  await expect(js('conversation-goal-button')).toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
  expect(await value(js('conversation-plan-button')), 'Turning Goal on turns Plan off.').toBe('Off')
  await expect.poll(() => orangePixels(js('conversation-goal-button')), { timeout: 3_000, message: 'Goal is highlighted orange while on.' }).toBeGreaterThan(20)
  expect(await orangePixels(js('conversation-plan-button')), 'Plan loses its highlight when Goal turns on.').toBeLessThan(5)
  await expect(js('start-implementing-button'), 'Leaving Plan mode hides Start Implementing.').toHaveCount(0)
  await expect(placeholder(jsSide, 'Set a goal to keep pursuing'), 'Goal shows its placeholder.').toBeVisible()
  await attachScreenshot(catalog, CASE, 'Composer: Goal on, highlighted orange, Plan off')
  await regionScreenshot([js('composer-attach-button'), js('conversation-goal-button')], 'Composer: Goal on and Plan off, close up')
  await js('conversation-plan-button').click()
  await expect.poll(async () => `${await value(js('conversation-plan-button'))} ${await value(js('conversation-goal-button'))}`,
    { timeout: 5_000, message: 'Turning Plan on turns Goal off.' }).toBe('On Off')
  await js('conversation-goal-button').click()
  await expect(js('conversation-goal-button')).toHaveAttribute('data-accessibility-value', 'On', { timeout: 5_000 })
  await js('conversation-goal-button').click()
  await expectLast(lastJS, 'Last: goal off', 'Pressing Goal again turns it off.')
  await expect(js('conversation-goal-button')).toHaveAttribute('data-accessibility-value', 'Off', { timeout: 5_000 })
  expect(await value(js('conversation-plan-button'))).toBe('Off')
  await expect(placeholder(jsSide, 'Message…'), 'Leaving goal entry restores the message placeholder.').toBeVisible()
  await js('conversation-provider-menu').click()
  await catalog.getByRole('menuitem', { name: 'Codex' }).or(catalog.getByTestId('conversation-provider-codex')).first().click()
  await expectLast(lastJS, 'Last: provider codex', 'Choosing Codex ran onMenu.')
  await expect(js('conversation-provider-menu'), "Choosing Codex changed the provider's title.").toHaveAttribute('aria-label', 'Provider: Codex', { timeout: 5_000 })

  // The model popover.
  await js('model-picker-menu').click()
  await expectLast(lastJS, 'Last: model picker open', 'The model button ran onPress.')
  const option = popover('model-option-claude-opus-5-5')
  await expect(option, 'The popover lists the models.').toBeVisible({ timeout: 5_000 })
  await expect(popover('model-effort-slider'), 'The popover shows the effort slider.').toBeVisible()
  // A checked model's button reads Selected; its checkmark is part of the button.
  await expect(popover('model-option-claude-sonnet-5-5'), 'The current model is checked.').toHaveAttribute('data-accessibility-value', 'Selected')
  await expect(option).toHaveAttribute('data-accessibility-value', 'Not selected')
  await attachScreenshot(catalog, CASE, 'Composer: the JavaScript model popover')
  await option.click()
  await expectLast(lastJS, 'Last: model claude-opus-5-5', 'Choosing a model ran onPress.')
  await expect.poll(async () => (await js('model-picker-menu').getAttribute('aria-label')) ?? '', { timeout: 5_000, message: 'Choosing a model changed the model button.' })
    .toMatch(/^Model: Opus 5\.5/)
  await expect(option, 'The chosen model is checked instead.').toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
  await expect(popover('model-option-claude-sonnet-5-5')).toHaveAttribute('data-accessibility-value', 'Not selected')
  const slider = await box(popover('model-effort-slider'))
  await catalog.mouse.click(slider.x + slider.width * 0.95, slider.y + slider.height / 2)
  await expectLast(lastJS, 'Last: effort xhigh', "Moving the slider ran onChange with the effort's value.")
  await expect(js('model-picker-menu')).toHaveAttribute('aria-label', 'Model: Opus 5.5, effort: Extra High', { timeout: 5_000 })
  await catalog.keyboard.press('Escape')
  await expectLast(lastJS, 'Last: model picker closed', 'Escape ran onDismiss.')
  await expect(option, 'The popover closed.').toHaveCount(0, { timeout: 5_000 })
  expect(await native('native-model-picker-menu').getAttribute('aria-label'), 'The native composer keeps its own model.').toMatch(/^Model: Sonnet 5\.5/)

  await js('schedule-task-button').click()
  await expectLast(lastJS, 'Last: schedule open', 'The schedule button ran onPress.')
  await expect(popover('schedule-hint'), "Its popover shows the native hint's stand-in.").toBeVisible({ timeout: 5_000 })
  await attachScreenshot(catalog, CASE, 'Composer: the schedule popover')
})

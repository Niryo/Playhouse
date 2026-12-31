import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import type { Locator, Page } from '@playwright/test'
import { alertNamed, attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginContextSource, pluginsFolder, pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { clickPluginAction, draftsFolder, expectPluginRow, pluginMode, pluginSessions } from './support/pluginMenus'
import { openTask } from './support/transcript'
import { visibleText, noTurnIsRunning } from './support/transcript-live'
import { relaunch } from './support/transcript-resume'

/**
 * Starting a plugin (PlayhouseUITests+Cases31): Add Plugin mode's setup (a name, then how the
 * plugin opens), the editor conversation beside its live preview, and what Claude and Codex
 * receive for it. The Plugins menu is the app's real menu, read and clicked through the main
 * process; a menu dropped from the menu bar is outside the window's capture, so the native case's
 * menu screenshots are the rows' assertions here.
 */

/** TaskThreadDeveloperInstructions.pluginChangeRule: the editor's setup choices are a starting point. */
const pluginChangeRule = "When the user asks to change the plugin's name, icon, placement or presentation, update plugin.json to match and keep the plugin ID and folder"

const box = async (locator: Locator) => (await locator.boundingBox())!
/** The composer's whole text: its accessibility value (CodeMirror renders only nearby lines). */
const composerText = async (page: Page) => (await page.getByTestId('message-composer').getAttribute('data-accessibility-value')) ?? ''

const SETUP = 'test_plugin_authoring_task_starts_with_placement_and_skill'
// case-contract: test_plugin_authoring_task_starts_with_placement_and_skill | Plugin authoring starts with centered name and presentation setup, then opens a standalone conversation beside a live preview with an empty composer, guidance to describe the plugin, the chosen name, placement and presentation with a note that the user can ask to change any of them, no repository title, no provider turn, and no board card or task header. The editor header shows “Plugin editor” beside its back button. The user can choose a model and write an unsent description; the Plugins menu reopens the same conversation and preview with its draft and history. Name, presentation, placement and generated plugin identity persist in provider instructions, which let the user change any of those choices, even the name; a changed name, placement and presentation names the unsaved draft's editor and is published under the same plugin ID on save; invalid setup is rejected. Claude and Codex receive the setup and bundled skill without installing files in the user’s home.
test('test_plugin_authoring_task_starts_with_placement_and_skill', async ({ playhouse }) => {
  test.setTimeout(360_000)
  const executable = playhouse.claudeFixture('claude-fixture-plugin-author')
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = executable
  const turns = () => playhouse.claudeTurns(executable).filter(turn => typeof turn.userText === 'string' && turn.userText !== '')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  await expect(el('board-title'), 'The app opens on the board.').toBeVisible({ timeout: 20_000 })
  playhouse.cli('settings', 'set-default-provider', 'claude')
  playhouse.cli('task', 'create', '--title', 'Plugin source task', '--prompt', 'Fixture task description.', '--root', playhouse.repository('primary'))
  const tasksBefore = playhouse.tasks().length
  playhouse.cli('settings', 'clear-parent')
  const refused = playhouse.cliFailure('plugin', 'author', '--placement', 'titleBar')
  expect(refused.status).toBe(2)
  expect(refused.code).toBe('invalid_argument')
  expect(playhouse.tasks().length, 'A refused placement opens no task.').toBe(tasksBefore)

  // From the board's sidebar, setup is centered until both choices are made.
  playhouse.cli('plugin', 'mode', '--on')
  const boardPlaceholder = el('plugin-add-here-mainSidebar')
  await expect(boardPlaceholder).toBeVisible({ timeout: 15_000 })
  await boardPlaceholder.click()
  const name = el('plugin-creation-name')
  await expect(name).toBeVisible({ timeout: 10_000 })
  await expect(el('plugin-creation-preview')).toHaveCount(0)
  await expect(el('message-composer')).toHaveCount(0)
  const nameFrame = await box(name)
  const width = page.viewportSize()?.width ?? await page.evaluate(() => window.innerWidth)
  expect(Math.abs(nameFrame.x + nameFrame.width / 2 - width / 2), 'The setup is centered in the window.').toBeLessThanOrEqual(35)
  await expect(el('plugin-creation-continue')).toBeDisabled()
  await attachScreenshot(page, SETUP, 'Plugin creation name')
  await name.click()
  await page.keyboard.type('Timer')
  await el('plugin-creation-continue').click()
  await expect(el('plugin-creation-presentation')).toBeVisible({ timeout: 5_000 })
  await expect(el('plugin-creation-preview')).toHaveCount(0)
  await expect(el('message-composer')).toHaveCount(0)
  await page.getByRole('radio', { name: 'Modal' }).click()
  await attachScreenshot(page, SETUP, 'Plugin creation presentation')
  await el('plugin-creation-start').click()
  const preview = el('plugin-creation-preview')
  await expect(preview).toBeVisible({ timeout: 15_000 })
  const editorTitle = el('plugin-editor-title')
  const editorBack = el('back-to-board-button')
  await expect(editorTitle, 'The editor title appears.').toHaveText('Plugin editor', { timeout: 10_000 })
  const titleFrame = await box(editorTitle), backFrame = await box(editorBack)
  expect(titleFrame.x, 'The title sits to the right of the back button.').toBeGreaterThan(backFrame.x + backFrame.width)
  expect(Math.abs(titleFrame.y + titleFrame.height / 2 - backFrame.y - backFrame.height / 2), "The title shares the back button's header row.").toBeLessThanOrEqual(8)
  await attachScreenshot(page, SETUP, 'Plugin editor full app')
  await attachElementScreenshot(editorTitle, SETUP, 'Plugin editor title')
  expect(pluginMode(playhouse)).toBe(false)
  const boardTask = pluginSessions(playhouse).find(session => session.title === 'Timer')
  expect(boardTask).toBeTruthy()
  expect(playhouse.tasks().length, 'Creating a plugin adds no board card.').toBe(tasksBefore)
  await expect(el('task-view-title'), 'The editor has no regular task header.').toHaveCount(0)
  await expect(el('task-status-message')).toHaveCount(0)
  await expect(el('add-conversation-repository-button')).toHaveCount(0)
  await expect(el('task-header-status'), 'The editor has no task status in its header.').toHaveCount(0)
  const pluginID = boardTask!.authoredPluginID
  expect(pluginID).toBeTruthy()
  expect(boardTask!.pluginPlacement).toBe('mainSidebar')
  await expect(el('empty-conversation-repository-title'), 'The plugin editor has no repository title.').toHaveCount(0)
  await expect(el('model-prompt')).toHaveAttribute('aria-label', 'Describe your plugin in the prompt below.')
  await expect(el('plugin-detail-name'), 'The empty state shows the chosen name.').toHaveAttribute('aria-label', 'Name: Timer')
  await expect(el('plugin-detail-placement'), 'The empty state shows the chosen placement.').toHaveAttribute('aria-label', 'Placement: Main sidebar')
  await expect(el('plugin-detail-presentation'), 'The empty state shows how the plugin opens.').toHaveAttribute('aria-label', 'Opens as: Modal')
  await expect(el('plugin-details-change-hint'), 'The empty state says any detail can change by asking.').toBeVisible()
  expect(await pluginText(el('plugin-details-change-hint'))).toContain('even the name')
  await attachElementScreenshot(el('plugin-details'), SETUP, 'Plugin editor chosen details')
  expect(await composerText(page), 'The user starts with an empty composer.').toBe('')
  await expect(el('send-message-button'), 'Nothing is sent before the user describes the plugin.').toBeDisabled()
  await attachScreenshot(page, SETUP, 'Plugin editor empty state')
  const authoringDraft = 'A countdown timer with a start button.'
  await el('message-composer').click()
  await page.keyboard.type(authoringDraft)
  await expect(el('send-message-button'), 'The user can send when ready.').toBeEnabled({ timeout: 5_000 })
  const modelPicker = el('model-picker-menu')
  await expect(modelPicker, 'The user can choose a model before sending.').toBeVisible()
  await modelPicker.click()
  const opus = el('model-option-claude-opus-5-5')
  await expect(opus, 'The model picker offers a different Claude model.').toBeVisible({ timeout: 10_000 })
  await opus.click()
  await expect(opus).toHaveAttribute('data-accessibility-value', 'Selected', { timeout: 5_000 })
  await modelPicker.click() // Dismissing the picker commits the staged selection.
  await expect(modelPicker, 'The selected model changes before the first turn.').toHaveAttribute('aria-label', /Opus 5\.5/, { timeout: 5_000 })
  expect(await composerText(page), 'Changing models preserves the unsent authoring draft.').toBe(authoringDraft)
  expect(turns(), 'Creating the plugin does not start a provider turn.').toEqual([])
  await attachScreenshot(page, SETUP, 'Plugin authoring draft ready to review with selected model')
  await editorBack.click()
  await expect(preview).toHaveCount(0, { timeout: 10_000 })
  await clickPluginAction(app, 'Timer \u2014 Main sidebar (Unsaved)', 'Edit\u2026')
  await expect(preview, 'A draft can be reopened before its plugin folder exists.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => composerText(page), { timeout: 10_000, message: 'The user\u2019s authoring draft survives reopening unsent.' }).toBe(authoringDraft)
  await el('send-message-button').click()
  await expect.poll(() => turns().some(turn => turn.userText === authoringDraft), { timeout: 20_000, message: 'The user\u2019s description reaches the provider after Send.' }).toBe(true)
  const firstTurn = turns().find(turn => turn.userText === authoringDraft)!
  const instructionsIndex = firstTurn.arguments.indexOf('--append-system-prompt')
  expect(instructionsIndex).toBeGreaterThanOrEqual(0)
  const instructions = firstTurn.arguments[instructionsIndex + 1]
  expect(instructions).toContain('The chosen plugin name is Timer.')
  expect(instructions).toContain('The chosen presentation is modal.')
  expect(instructions, 'The agent may change every setup choice, even the name, on request.').toContain(pluginChangeRule)
  expect(instructions).toContain(pluginID)
  const composerFrame = await box(el('message-composer')), previewFrame = await box(preview)
  expect(composerFrame.width).toBeGreaterThan(0)
  expect(previewFrame.width).toBeGreaterThan(0)
  expect(composerFrame.x + composerFrame.width, 'The conversation sits beside the preview.').toBeLessThanOrEqual(previewFrame.x + 2)
  async function sendPreviewTurn(value: string) {
    const message = 'plugin-preview-fixture ' + JSON.stringify({ folder: join(draftsFolder(playhouse), pluginID), text: value })
    // A draft shows Send even while a turn runs, so wait for idle before typing it.
    await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 20_000, message: 'The previous preview turn should finish first.' }).toBe(true)
    await el('message-composer').click()
    await page.keyboard.press('ControlOrMeta+a')
    await page.keyboard.press('Backspace')
    await page.keyboard.insertText(message)
    await expect(el('send-message-button')).toBeEnabled({ timeout: 20_000 })
    await el('send-message-button').click()
    await expect.poll(() => turns().some(turn => turn.userText === message), { timeout: 20_000 }).toBe(true)
    await expect(visibleText(page, 'Plugin preview updated: ' + value)).toBeVisible({ timeout: 20_000 })
    await expect.poll(async () => {
      const content = preview.getByTestId('preview-content')
      return (await content.count()) ? pluginText(content.first()) : undefined
    }, { timeout: 20_000 }).toBe(value)
  }
  await sendPreviewTurn('First preview')
  await attachScreenshot(page, SETUP, 'Plugin creation live preview')
  await sendPreviewTurn('Updated preview')
  await el('message-composer').click()
  await page.keyboard.type('A saved draft')
  await editorBack.click()
  const saved = alertNamed(page, 'Draft saved')
  await expect(saved.getByText('Your changes are saved as a draft. You can return and continue editing later.')).toBeVisible({ timeout: 5_000 })
  await saved.getByRole('button', { name: 'OK' }).click()
  await clickPluginAction(app, 'Timer \u2014 Main sidebar (Unsaved)', 'Edit\u2026')
  await expect(preview).toBeVisible({ timeout: 10_000 })
  await expect.poll(async () => {
    const content = preview.getByTestId('preview-content')
    return (await content.count()) ? pluginText(content.first()) : undefined
  }, { timeout: 10_000 }).toBe('Updated preview')
  await expect.poll(() => composerText(page), { timeout: 10_000 }).toContain('A saved draft')
  await expect(visibleText(page, 'Plugin preview updated: Updated preview')).toBeVisible({ timeout: 10_000 })
  await attachScreenshot(page, SETUP, 'Reopened plugin editor')
  playhouse.cli('settings', 'set-parent', dirname(playhouse.repository('primary')))

  // The same setup opens from a conversation's composer.
  await editorBack.click()
  const notice = alertNamed(page, 'Draft saved').getByRole('button', { name: 'OK' })
  if (await notice.waitFor({ state: 'visible', timeout: 5_000 }).then(() => true, () => false)) await notice.click()
  await expect(preview).toHaveCount(0, { timeout: 10_000 })
  await openTask(page, 'Plugin source task')
  playhouse.cli('plugin', 'mode', '--on')
  const composerPlaceholder = el('plugin-add-here-composerActions')
  await expect(composerPlaceholder).toBeVisible({ timeout: 10_000 })
  await composerPlaceholder.click()
  await expect(name).toBeVisible({ timeout: 10_000 })
  await name.click()
  await page.keyboard.type('Composer plugin')
  await el('plugin-creation-continue').click()
  await el('plugin-creation-start').click()
  await expect(preview).toBeVisible({ timeout: 15_000 })
  const composerTask = pluginSessions(playhouse).find(session => session.title === 'Composer plugin')
  expect(composerTask).toBeTruthy()
  expect(composerTask!.pluginPlacement).toBe('composerActions')
  const composerPluginID = composerTask!.authoredPluginID
  writeInstalledPlugin(playhouse, composerPluginID, pluginContextSource, { placement: 'composerActions', name: 'Composer plugin' })
  playhouse.cli('plugin', 'discard', '--id', composerPluginID)
  const previewComposer = el('plugin-preview-composer')
  const previewValue = () => previewComposer.inputValue()
  const previewText = async (id: string) => {
    const text = preview.getByTestId(id)
    return (await text.count()) ? pluginText(text.first()) : undefined
  }
  await expect(previewComposer).toBeVisible({ timeout: 15_000 })
  await previewComposer.click()
  await page.keyboard.type('draft')
  await expect.poll(() => previewText('plugin-draft'), { timeout: 10_000 }).toBe('draft')
  await preview.getByTestId('plugin-set-draft').click()
  await expect.poll(previewValue, { timeout: 10_000 }).toBe('fresh draft')
  await previewComposer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await expect.poll(() => previewText('plugin-selection'), { timeout: 10_000 }).toBe('fresh draft')
  await preview.getByTestId('plugin-upper').click()
  await expect.poll(previewValue, { timeout: 10_000 }).toBe('FRESH DRAFT')
  await previewComposer.click()
  await page.keyboard.press(process.platform === 'darwin' ? 'Meta+ArrowLeft' : 'Home')
  for (let index = 0; index < 5; index++) await page.keyboard.press('Shift+ArrowRight')
  await expect.poll(() => previewText('plugin-selection'), { timeout: 10_000 }).toBe('FRESH')
  await preview.getByTestId('plugin-insert').click()
  await expect.poll(previewValue, { timeout: 10_000 }).toBe('FRESH! DRAFT')
  await el('message-composer').click()
  await page.keyboard.type('other')
  expect(await composerText(page)).toContain('other')
  await preview.getByTestId('plugin-focus').click()
  await expect(preview.getByRole('textbox', { name: 'Preview message' }), 'The plugin focuses its composer.').toBeFocused({ timeout: 10_000 })
  await page.keyboard.type('?')
  await expect.poll(async () => (await previewValue()).includes('?'), { timeout: 10_000 }).toBe(true)

  // Every setup choice can change later, even the name: the draft's manifest names its editor and wins on save.
  await editorBack.click()
  const renamedPluginID: string = playhouse.cli('plugin', 'author', '--placement', 'mainSidebar', '--name', 'Countdown', '--presentation', 'modal').task.authoredPluginID
  const renamedDraft = join(draftsFolder(playhouse), renamedPluginID)
  mkdirSync(renamedDraft, { recursive: true })
  writeFileSync(join(renamedDraft, 'plugin.json'), JSON.stringify({ id: renamedPluginID, name: 'Stopwatch', icon: 'stopwatch', placement: 'conversationToolbar', presentation: 'sidebar' }))
  writeFileSync(join(renamedDraft, 'index.js'), pluginContextSource)
  refreshPlugins(playhouse)
  await expectPluginRow(app, 'Stopwatch \u2014 Conversation sidebar toolbar (Unsaved)', "An unsaved draft's editor is listed under the name the agent changed it to.")
  playhouse.cli('plugin', 'save', '--id', renamedPluginID)
  await expectPluginRow(app, 'Stopwatch \u2014 Conversation sidebar toolbar', 'Saving publishes the changed name and placement.')
  const published = playhouse.cli<{ plugins: any[] }>('plugin', 'list').plugins.find(plugin => plugin.id === renamedPluginID)
  expect(published?.presentation, 'Saving publishes the changed presentation.').toBe('sidebar')

  // Editing an installed plugin creates its first editor session.
  writeInstalledPlugin(playhouse, 'installed-editor', pluginContextSource, { placement: 'mainSidebar', name: 'Installed editor' })
  refreshPlugins(playhouse)
  await clickPluginAction(app, 'Installed editor \u2014 Main sidebar', 'Edit\u2026')
  await expect(preview).toBeVisible({ timeout: 10_000 })
  expect(pluginSessions(playhouse).some(session => session.authoredPluginID === 'installed-editor')).toBe(true)
  await editorBack.click()
  await expect(preview).toHaveCount(0, { timeout: 10_000 })
  const folder = pluginsFolder(playhouse)
  chmodSync(folder, 0o500)
  try {
    await clickPluginAction(app, 'Installed editor \u2014 Main sidebar', 'Delete\u2026')
    const confirmation = alertNamed(page, 'Delete the plugin Installed editor?')
    await expect(confirmation.getByRole('button', { name: 'Delete' })).toBeVisible({ timeout: 5_000 })
    await confirmation.getByRole('button', { name: 'Delete' }).click()
    const failure = page.getByRole('alertdialog').getByRole('button', { name: 'OK' })
    await expect(failure, 'A failed folder removal reports an error.').toBeVisible({ timeout: 10_000 })
    await attachScreenshot(page, SETUP, 'Plugin delete failure')
    await failure.click()
    expect(pluginSessions(playhouse).some(session => session.authoredPluginID === 'installed-editor')).toBe(true)
  } finally {
    chmodSync(folder, 0o700)
  }
  expect(existsSync(join(folder, 'installed-editor'))).toBe(true)
  await clickPluginAction(app, 'Installed editor \u2014 Main sidebar', 'Delete\u2026')
  await alertNamed(page, 'Delete the plugin Installed editor?').getByRole('button', { name: 'Delete' }).click()
  await expect.poll(() => pluginSessions(playhouse).some(session => session.authoredPluginID === 'installed-editor'), { timeout: 10_000 }).toBe(false)
})

const CODEX = 'test_plugin_authoring_codex_instructions_resume'
// case-contract: test_plugin_authoring_codex_instructions_resume | A Codex plugin editor sends the user’s description with the chosen name, presentation, placement, generated plugin identity and permission to change any of those choices in thread instructions, points it at the CLI's plugin-editor help for its commands, automatically supplies the bundled plugin skill, and restores the same setup when the thread resumes on a fresh app-server. The composer starts empty and no turn starts until the user sends.
test('test_plugin_authoring_codex_instructions_resume', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('plugin-editor-unique-turns-success')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const history = (): Record<string, any> => { try { return JSON.parse(readFileSync(executable + '.history', 'utf8')) } catch { return {} } }
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  await expect(el('board-title'), 'The app opens on the board.').toBeVisible({ timeout: 20_000 })
  const created = playhouse.cli('plugin', 'author', '--placement', 'mainSidebar', '--name', 'Codex timer', '--presentation', 'modal', '--provider', 'codex')
  const pluginID: string = created.task.authoredPluginID
  expect(pluginID).toBeTruthy()
  await clickPluginAction(app, 'Codex timer \u2014 Main sidebar (Unsaved)', 'Edit\u2026')
  await expect(el('plugin-creation-preview')).toBeVisible({ timeout: 10_000 })
  const composer = el('message-composer')
  await expect(composer).toBeVisible({ timeout: 10_000 })
  expect(await composerText(page)).toBe('')
  expect(Object.keys(history()), 'Creating the editor starts no provider turn.').toEqual([])
  await composer.click()
  await page.keyboard.type('Build a countdown timer.')
  await el('send-message-button').click()
  await expect.poll(() => history().userMessage, { timeout: 20_000 }).toBe('Build a countdown timer.')
  const instructions: string = history().threadStartDeveloperInstructions
  expect(typeof instructions).toBe('string')
  expect(instructions, 'Codex validates the persistent draft without publishing it.').toContain('plugin render')
  expect(instructions, 'The editor finds its commands in its help.').toContain(`${playhouse.stored(join(playhouse.bin, 'playhouse-cli'))}' help --for plugin-editor`)
  const expected = ['The chosen plugin name is Codex timer.', 'The chosen presentation is modal.', 'Main sidebar placement (`mainSidebar`)', pluginChangeRule, pluginID]
  for (const text of expected) expect(instructions, `Codex receives ${text} in thread instructions.`).toContain(text)
  const first = (history().turns as any[]).find(turn => turn.userMessage === 'Build a countdown timer.')
  expect(first).toBeTruthy()
  expect((first.skillInputs as any[]).some(skill => skill.name === 'playhouse-plugin')).toBe(true)
  await expect.poll(() => {
    try { return playhouse.cli('plugin', 'edit', '--id', pluginID).task?.status } catch { return undefined }
  }, { timeout: 30_000, message: 'The first turn settles before resuming.' }).toBe('Waiting Response')
  await expect.poll(() => noTurnIsRunning(playhouse, page), { timeout: 30_000 }).toBe(true)
  await attachScreenshot(page, CODEX, 'Codex plugin editor after its first turn')
  const next = await relaunch(playhouse, app)
  await clickPluginAction(next.app, 'Codex timer — Main sidebar (Unsaved)', 'Edit…')
  await expect(next.page.getByTestId('plugin-creation-preview')).toBeVisible()
  await expect.poll(() => composerText(next.page)).toBe('')
  await next.page.getByTestId('message-composer').click()
  await next.page.keyboard.type('Make it blue.')
  const send = next.page.getByTestId('send-message-button')
  await expect(send).toBeEnabled({ timeout: 20_000 })
  await send.click()
  await expect.poll(() => history().userMessage, { timeout: 30_000 }).toBe('Make it blue.')
  const resumed: string | undefined = (history().threadResumeDeveloperInstructions as string[] | undefined)?.at(-1)
  expect(resumed).toBeTruthy()
  for (const text of expected) expect(resumed, `Resumed Codex instructions retain ${text}.`).toContain(text)
})

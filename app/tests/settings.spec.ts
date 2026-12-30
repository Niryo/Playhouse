import { waitForStableFrame } from './support/transcript-live'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Page } from '@playwright/test'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { decodePNG, pixelAt } from './support/pixels'
import { expect, test, type Playhouse } from './support/playhouse'
import { repositoryFixture, openNewTaskConversation } from './support/repositories'
import { cancelPanel, chooseInPanel, folderPanel } from './support/systemPanels'
import {
  attachSettings, box, chooseTheme, closeSettings, fieldInput, openSettings, replaceFieldText, settingsFrame, settingsPage, settingsValue, themeButton
} from './support/settings'

/**
 * Settings (WorkspaceSettingsView): on macOS a window of its own over the board, whose form is 420
 * points tall and sets its width, as the native cases check; on Linux a page over the board, whose
 * form fills it, as the GTK cases check.
 */
const mac = process.platform === 'darwin'

const PARENT = 'test_default_parent_settings_read_write_clear_and_validation'
const PROMPTS = 'test_settings_system_prompts_customize_and_reset'

/** The page's text that reads `text` exactly. */
const staticText = (page: Page, text: string) => settingsPage(page).getByText(text, { exact: true })

/** The path the Suggestions from row shows (its accessibility label, as the native assertText reads it). */
const shownFolder = async (page: Page) => (await page.getByTestId('default-parent-folder-path').getAttribute('aria-label')) ?? ''

/**
 * assertOrderedRoots (PlayhouseUITestSupport03): the open task's roots that aren't its repository
 * worktrees are named once each, in order, by the working-folders summary.
 */
async function expectOrderedRoots(page: Page, paths: string[]) {
  const summary = page.getByTestId('working-folders-summary')
  await expect(summary, 'Working folder summary is missing.').toBeVisible({ timeout: 10_000 })
  const text = [await summary.getAttribute('aria-label'), await summary.getAttribute('data-accessibility-value')]
    .filter((part): part is string => !!part).join(' ')
  let searchStart = 0
  for (const path of paths) {
    expect(text.split(path).length - 1, `Folder selection should contain each root once. Expected path: ${path}. Accessibility text: ${text}`).toBe(1)
    const index = text.indexOf(path, searchStart)
    expect(index, `Folders are missing or out of order: ${text}`).toBeGreaterThanOrEqual(0)
    searchStart = index + path.length
  }
}

// case-contract: test_default_parent_settings_read_write_clear_and_validation | The default parent can be read, changed, cleared, and an unavailable path is rejected; a fresh CLI read and repository discovery use the persisted parent. Dark and Light appearance choices persist, the removed PR conflict preference is absent from CLI/XPC and Settings, and appearance changes update the open Settings picker. Clearing the default parent does not change roots already saved on a task. Launching with no folder set opens the Suggestions from prompt, which asks for the folder that holds the user's Git repositories and can't be dismissed: it has no Not Now or close button and Escape leaves it open. Cancelling its folder panel returns to the prompt, and choosing a folder there saves it as the default parent and closes it. With the folder cleared again, no root notice sits above the composer, and a send or a schedule without a folder reopens the prompt, keeping the message as the draft and saving no schedule. Changing the suggestion folder from a conversation's repository picker reopens the picker on the new folder, and it never lists the previous folder's repositories, not even while the new list loads.
test('test_default_parent_settings_read_write_clear_and_validation', { annotation: { type: 'app-focus' } }, async ({ playhouse }) => {
  test.setTimeout(240_000)
  const fixture = repositoryFixture(playhouse)
  const initial = playhouse.cli<Record<string, unknown>>('settings', 'get')
  expect(initial.defaultParentFolder ?? null, 'A fresh profile has no suggestions folder.').toBeNull()
  const app = await playhouse.launch({ asksForFolder: true })
  const page = await app.firstWindow()
  await expect(page.getByTestId('board-title')).toBeVisible()

  expect(await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getBackgroundColor().toLowerCase())).toBe('#1e1e1e')
  // A launch with no folder asks where the repositories are.
  const promptTitle = page.getByTestId('suggestions-folder-prompt-title')
  const promptButton = page.getByTestId('suggestions-folder-prompt-choose-button')
  const prompt = page.getByRole('dialog', { name: 'Where do your repositories live?' })
  const chooseFolderInPrompt = async () => {
    await chooseInPanel(app, folderPanel, fixture.parent, () => promptButton.click())
    // The prompt is hidden while its panel is open, so wait for the saved folder first.
    await expect.poll(() => settingsValue(playhouse, 'defaultParentFolder'), { timeout: 10_000 }).toBe(playhouse.stored(fixture.parent))
    await expect(promptTitle, 'Choosing a folder should close the prompt.').toHaveCount(0, { timeout: 10_000 })
  }
  await expect(promptTitle, 'Launching without a suggestions folder should open the Suggestions from prompt.').toBeVisible({ timeout: 10_000 })
  await expect(promptTitle).toHaveText('Where do your repositories live?')
  await expect(prompt.getByText('Suggestions from', { exact: true }), "The prompt's question is its only title.").toHaveCount(0)
  await expect(page.getByTestId('suggestions-folder-prompt-message'), 'The prompt should explain which folder to choose.').toContainText('holds all of your Git repositories')
  // The prompt can't be dismissed: it offers only Choose Folder…, and Escape leaves it open.
  await expect(page.getByTestId('suggestions-folder-prompt-later-button'), 'The prompt has no Not Now button.').toHaveCount(0)
  await expect(page.getByTestId('suggestions-folder-prompt-close'), 'The prompt has no close button.').toHaveCount(0)
  await expect(promptButton).toBeVisible()
  await expect(prompt.getByRole('button'), "Choose Folder… is the prompt's only button.").toHaveCount(1)
  await attachScreenshot(page, PARENT, 'launch-asks-for-the-folder-repository-suggestions-come-from')
  await attachElementScreenshot(prompt, PARENT, 'suggestions-from-prompt-choose-folder-only')
  await page.keyboard.press('Escape')
  await page.waitForTimeout(1_000)
  await expect(promptTitle, 'Escape should leave the prompt open.').toBeVisible()
  // Cancelling the folder panel comes back to the prompt.
  await cancelPanel(app, folderPanel, () => promptButton.click())
  await expect(promptTitle, 'Cancelling the folder panel should return to the prompt.').toBeVisible({ timeout: 5_000 })
  await chooseFolderInPrompt()
  expect(settingsValue(playhouse, 'defaultParentFolder'), 'Choosing a folder in the prompt saves it as the default parent.').toBe(playhouse.stored(fixture.parent))
  playhouse.cli('settings', 'clear-parent')

  const settings = await openSettings(app, page)
  const picker = settings.getByTestId('appearance-picker')
  await expect(picker, 'Workspace Settings should expose the Dark and Light theme choices.').toBeVisible({ timeout: 5_000 })
  await expect(settings.getByTestId('pr-conflict-action-picker'), 'Workspace Settings should no longer expose automatic PR conflict behavior.').toHaveCount(0)
  expect(settingsValue(playhouse, 'appearance')).toBe('dark')
  await chooseTheme(app, settings, 'Light')
  await expect.poll(() => settingsValue(playhouse, 'appearance'), { timeout: 5_000 }).toBe('light')
  await expect.poll(() => page.evaluate(() => document.documentElement.style.colorScheme), { message: 'Choosing Light repaints the board.' }).toBe('light')
  await expect.poll(() => settings.evaluate(() => document.documentElement.style.colorScheme), { message: 'Choosing Light repaints Settings.' }).toBe('light')
  await attachSettings(app, settings, PARENT, 'workspace-settings-window-in-light-appearance')
  await attachSettings(app, settings, PARENT, 'workspace-settings-in-light-appearance', settings.getByTestId('workspace-settings'))
  playhouse.cli('settings', 'set-appearance', 'dark')
  await expect.poll(() => picker.getAttribute('data-accessibility-value'), { timeout: 5_000, message: 'An external CLI write should update the open appearance picker.' }).toBe('Dark')
  await expect(themeButton(settings)).toHaveAccessibleName('Theme: Dark')
  expect(settingsValue(playhouse, 'appearance')).toBe('dark')
  if (mac) await app.evaluate(({ BrowserWindow }) => BrowserWindow.getFocusedWindow()?.setPosition(60, 90))
  await closeSettings(app, settings)
  const canvas = page.getByTestId('board-columns-scroll-view')
  await expect(canvas, 'The board workspace should be visible.').toBeVisible({ timeout: 5_000 })
  await expect.poll(async () => {
    const rgb = pixelAt(decodePNG(await canvas.screenshot({ scale: 'css' })), 0.02, 0.5)
    return rgb.every(channel => Math.abs(channel - 30) <= 20)
  }, { message: 'The board is drawn dark again.' }).toBe(true)

  const reopened = await openSettings(app, page)
  if (mac) expect(await settingsFrame(app), 'Settings reopens where it was left.').toMatchObject({ x: 60, y: 90, width: 560 })
  const chooseParent = reopened.getByTestId('choose-default-parent-folder-button')
  await expect(chooseParent).toBeVisible({ timeout: 10_000 })
  await expect(chooseParent).toHaveText('Choose…')
  // Choose… opens the folder panel; the folder picked there is saved and shown.
  await chooseInPanel(app, folderPanel, fixture.parent, () => chooseParent.click())
  await expect.poll(() => shownFolder(reopened), { timeout: 10_000 }).toBe(playhouse.stored(fixture.parent))
  expect(settingsValue(playhouse, 'defaultParentFolder')).toBe(playhouse.stored(fixture.parent))
  await expect(chooseParent, 'With a folder chosen the button offers Change….').toHaveText('Change…')

  const missing = join(fixture.root, 'missing-parent')
  expect(playhouse.cliFailure('settings', 'set-parent', missing).code).toBe('invalid_argument')
  expect(await shownFolder(reopened)).toBe(playhouse.stored(fixture.parent))
  playhouse.createTaskFixture('Roots survive settings', { roots: [fixture.primary, fixture.secondary] })
  await reopened.getByTestId('clear-default-parent-folder-button').click()
  await expect.poll(() => settingsValue(playhouse, 'defaultParentFolder') ?? null).toBeNull()
  await expect.poll(() => shownFolder(reopened)).toBe('No folder selected')
  await expect(reopened.getByTestId('clear-default-parent-folder-button'), 'Clear goes once no folder is set.').toHaveCount(0)
  await expect(staticText(reopened, 'Suggestions from'), 'Settings names the folder Suggestions from.').toBeVisible()
  await expect(staticText(reopened, 'Repository root')).toHaveCount(0)
  await attachSettings(app, reopened, PARENT, 'workspace-settings-can-be-changed-and-cleared')
  await closeSettings(app, reopened)
  if (mac) {
    // Settings opens with its first control focused only while macOS's Keyboard navigation is on.
    try {
      for (const mode of [0, 2]) {
        await app.evaluate(({ systemPreferences }, value) => systemPreferences.setUserDefault('AppleKeyboardUIMode', 'integer', value), mode)
        const again = await openSettings(app, page)
        if (mode) await expect(themeButton(again), 'Keyboard navigation starts on the Theme pop-up.').toBeFocused()
        else {
          await expect(themeButton(again)).toBeVisible()
          await again.waitForTimeout(500)
          await expect(themeButton(again), 'Nothing is focused without Keyboard navigation.').not.toBeFocused()
        }
        await closeSettings(app, again)
      }
    } finally {
      await app.evaluate(({ systemPreferences }) => systemPreferences.removeUserDefault('AppleKeyboardUIMode'))
    }
  }
  await expect(page.getByTestId('board-title'), 'The main board should remain open when Settings closes.').toBeVisible()
  // Roots already saved on a task survive clearing the default parent.
  await card(page, 'Roots survive settings').click()
  await expect(page.getByTestId('task-view-title')).toBeVisible({ timeout: 10_000 })
  await expectOrderedRoots(page, [fixture.primary, fixture.secondary])
  const taskID = playhouse.taskID('Roots survive settings')
  expect(playhouse.cli<{ roots: string[] }>('task', 'roots', 'get', taskID).roots).toEqual([fixture.primary, fixture.secondary])
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })

  // With the folder cleared, New Task opens its conversation before folder discovery, with no root
  // notice above the composer, and Send stays available for a message.
  const tasksBefore = playhouse.tasks().length
  await openNewTaskConversation(page)
  await expect.poll(() => playhouse.tasks().length, { timeout: 10_000, message: 'New Task should create its pending conversation before folder discovery.' }).toBe(tasksBefore + 1)
  await expect(page.getByTestId('repository-root-required-notice'), 'No root notice sits above the composer.').toHaveCount(0)
  await expect(page.getByTestId('set-conversation-repository-root-button')).toHaveCount(0)
  const composer = page.getByTestId('message-composer')
  const composerText = async () => (await composer.getAttribute('data-accessibility-value')) ?? ''
  const draft = 'Needs a suggestions folder first.'
  await page.keyboard.type(draft)
  await expect.poll(composerText, { timeout: 5_000 }).toBe(draft)
  const send = page.getByTestId('send-message-button')
  await expect(send, 'Send stays available; it asks for the folder.').toBeEnabled({ timeout: 5_000 })
  // A send with no folder asks for one instead of sending.
  await send.click()
  await expect(promptTitle, 'Sending without a suggestions folder should open the prompt.').toBeVisible({ timeout: 5_000 })
  expect(await composerText(), 'The message waits in the composer while the folder is chosen.').toBe(draft)
  const draftTaskID = playhouse.taskID('Untitled task')
  await chooseFolderInPrompt()
  // Scheduling without a folder asks for it too, and saves no schedule.
  playhouse.cli('settings', 'clear-parent')
  const scheduleHint = page.getByTestId('schedule-hint')
  const openScheduleHint = async () => {
    await page.getByTestId('schedule-task-button').click()
    await expect(scheduleHint, 'The schedule button should open its hint.').toBeVisible({ timeout: 5_000 })
  }
  await openScheduleHint()
  await page.getByTestId('schedule-done-button').click()
  await expect(scheduleHint).toHaveCount(0, { timeout: 5_000 })
  await expect(send).toHaveAttribute('aria-label', 'Schedule task', { timeout: 5_000 })
  await send.click()
  await expect(promptTitle, 'Scheduling without a suggestions folder should open the prompt.').toBeVisible({ timeout: 5_000 })
  expect(playhouse.cli('task', 'get', draftTaskID).schedule, "A schedule refused for want of a folder isn't saved.").toBeUndefined()
  await chooseFolderInPrompt()
  await openScheduleHint()
  await page.getByTestId('schedule-remove-button').click()
  await expect(scheduleHint).toHaveCount(0, { timeout: 5_000 })
  await expect(send).toHaveAttribute('aria-label', 'Send message', { timeout: 5_000 })
  await expect(page.getByTestId('conversation-repository-search'), 'Choosing the folder should leave the repo picker closed.').toHaveCount(0)
  await composer.click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.press('Backspace')
  await expect.poll(composerText, { timeout: 5_000 }).toBe('')
  await page.getByTestId('add-conversation-repository-button').click()
  await expect(page.getByTestId('conversation-repository-suggestion-primary'), 'Choosing a suggestion folder should populate the conversation picker.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => settingsValue(playhouse, 'defaultParentFolder'), { timeout: 5_000, message: 'The selected parent folder should be visible through a fresh CLI/XPC read.' }).toBe(playhouse.stored(fixture.parent))
  const changeSuggestionParent = page.getByTestId('choose-repository-suggestion-parent-button')
  await expect(changeSuggestionParent, 'The picker should keep a Change parent action available after a valid parent has been selected.').toBeVisible({ timeout: 5_000 })
  await expect(changeSuggestionParent).toContainText(/change/i)
  await expect(page.getByTestId('conversation-repository-suggestion-parent'), 'The picker names the folder its suggestions come from.').toContainText(playhouse.stored(fixture.parent))
  await attachScreenshot(page, PARENT, 'the-conversation-picker-suggests-repositories-from-the-saved-folder')
  // Change… closes the picker for the folder panel and reopens it on the new folder. The alternate
  // parent sits inside the first parent, so `alternate` is listed for both; the reopened list must
  // never show the first parent's `primary`, not even while it loads.
  const suggestionParent = page.getByTestId('conversation-repository-suggestion-parent')
  const primarySuggestion = page.getByTestId('conversation-repository-suggestion-primary')
  const alternateSuggestion = page.getByTestId('conversation-repository-suggestion-alternate')
  await chooseInPanel(app, folderPanel, fixture.alternateParent, () => changeSuggestionParent.click())
  const alternateName = fixture.alternateParent.split('/').pop()!
  await expect.poll(async () => await suggestionParent.count() > 0 && ((await suggestionParent.textContent()) ?? '').includes(alternateName),
    { timeout: 10_000, message: 'The picker should reopen on the new suggestion folder.' }).toBe(true)
  // Watch the whole reload, until the new folder's list arrives, not just one moment of it.
  let stalePrimaryShown = false
  await expect.poll(async () => {
    if (await primarySuggestion.count() > 0) stalePrimaryShown = true
    return alternateSuggestion.count()
  }, { timeout: 5_000, intervals: [50], message: 'Changing the parent should refresh the repository suggestions.' }).toBeGreaterThan(0)
  expect(stalePrimaryShown, 'Suggestions from the previous parent should be replaced, never listed under the new folder while it loads.').toBe(false)
  await expect(primarySuggestion, "The previous parent's suggestions stay gone once the list reloads.").toHaveCount(0)
  await expect.poll(() => settingsValue(playhouse, 'defaultParentFolder'), { timeout: 5_000, message: 'The changed parent folder should be visible through a fresh CLI/XPC read.' })
    .toBe(playhouse.stored(fixture.alternateParent))
  await attachScreenshot(page, PARENT, 'the-picker-reopens-on-the-changed-suggestion-folder')
  // Back works with the picker still open.
  await page.getByTestId('back-to-board-button').click()
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  await expect.poll(() => playhouse.tasks().length, { timeout: 10_000, message: 'Backing out should discard the empty pending conversation.' }).toBe(tasksBefore)
  playhouse.cli('settings', 'set-appearance', 'light')
  await expect.poll(() => page.evaluate(() => document.documentElement.style.colorScheme)).toBe('light')
  await app.close()
  const relaunched = await playhouse.launch()
  const board = await relaunched.firstWindow()
  await expect(board.getByTestId('board-title')).toBeVisible()
  // The constructor background records the launch appearance even after settings arrive.
  expect(await relaunched.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].getBackgroundColor().toLowerCase())).toBe('#ffffff')
  await attachScreenshot(board, PARENT, 'light-board-after-relaunch')
})

type Prompt = { id: string; title: string; usage: string; text: string; defaultText: string; custom: boolean }
const prompts = (playhouse: Playhouse) => playhouse.cli<{ prompts: Prompt[] }>('settings', 'prompts').prompts
const prompt = (playhouse: Playhouse, id: string) => prompts(playhouse).find(item => item.id === id)!

// case-contract: test_settings_system_prompts_customize_and_reset | `settings prompts` lists the five prompts Playhouse sends on its own, in order pr-description, green, merge-conflicts, task-title and prompt-suggestion, each with its title, when it is used, its default text and its current text, all at their defaults. `settings set-prompt` saves a changed prompt from --text or from a --file (trimmed), which is reported as custom and persists across fresh reads; text equal to the default is stored as no change; blank text, text over 8,000 characters and an unknown prompt are invalid_argument and leave the stored prompt alone, and resetting an unknown prompt is invalid_argument too. A changed task title prompt is what the next title generation sends to the task's provider, followed by the task's request, and `settings reset-prompt` returns a prompt to its default, which the next title generation sends again. In the visible UI, Workspace Settings opens on General, whose grouped rows put a row's label at its leading inset and its control at its trailing one (the Theme label before the appearance picker, a toggle's label on one line before its switch), with a System Prompts tab beside General in one row of tabs; each tab's form scrolls inside the height its host gives it, the 420-point Settings window on macOS and the whole page below the tab row on Linux; choosing System Prompts shows, in place of General's form, each prompt in an editor with a Default status; editing the task title prompt and clicking Save stores it where the bridge reads it and shows Custom, a prompt changed through the CLI shows in the open tab, and Reset to Default returns a prompt to its default.
test('test_settings_system_prompts_customize_and_reset', async ({ playhouse }) => {
  test.setTimeout(240_000)
  const executable = playhouse.codexFixture('ui')
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = executable
  const fixture = repositoryFixture(playhouse)
  playhouse.cli('settings', 'set-parent', fixture.parent)
  const ids = prompts(playhouse).map(item => item.id)
  expect(ids).toEqual(['pr-description', 'green', 'merge-conflicts', 'task-title', 'prompt-suggestion'])
  const defaults = Object.fromEntries(prompts(playhouse).map(item => [item.id, item.defaultText]))
  const defaultTitle = defaults['task-title']
  expect(defaultTitle).toBeTruthy()

  const app = await playhouse.launch()
  const page = await app.firstWindow()
  await expect(page.getByTestId('board-title')).toBeVisible()
  // The General and System Prompts tabs sit in a row above the chosen tab's form.
  const settings = await openSettings(app, page)
  const general = settings.getByTestId('workspace-settings-tab-general')
  const promptsTab = settings.getByTestId('workspace-settings-tab-system-prompts')
  await expect(promptsTab, 'Settings should have a System Prompts tab.').toBeVisible({ timeout: 5_000 })
  await expect(general, 'The System Prompts tab sits beside General.').toBeVisible()
  await expect(general).toHaveAccessibleName('General')
  await expect(promptsTab).toHaveAccessibleName('System Prompts')
  expect(await waitForStableFrame(general), 'The Settings page settles.').toBe(true)
  const [generalBox, promptsBox] = [await box(general), await box(promptsTab)]
  expect(Math.abs(promptsBox.midY - generalBox.midY), 'The tabs share one row.').toBeLessThanOrEqual(2)
  expect(promptsBox.x, 'System Prompts comes after General in the row.').toBeGreaterThanOrEqual(generalBox.right)
  await expect(general, 'Settings opens on General.').toHaveAttribute('data-accessibility-value', 'selected')
  await expect(promptsTab).not.toHaveAttribute('data-accessibility-value', 'selected')
  const generalForm = settings.getByTestId('workspace-settings-general-form')
  await expect(generalForm, 'Settings opens on General.').toBeVisible({ timeout: 5_000 })
  // Each tab's form scrolls inside the height Settings gives it, below the tab row down to the
  // window's bottom: 420 points in macOS's Settings window.
  const windowHeight = await settings.evaluate(() => innerHeight)
  const form = await box(generalForm)
  expect(form.y, "General's form sits below the tabs.").toBeGreaterThanOrEqual(generalBox.bottom)
  expect(Math.abs(form.bottom - windowHeight), `General's form fills Settings to its bottom: ${JSON.stringify(form)}`).toBeLessThanOrEqual(4)
  if (mac) {
    expect(Math.abs(form.height - 420), `General's form fills the 420-point Settings window: ${JSON.stringify(form)}`).toBeLessThanOrEqual(2)
    expect((await settingsFrame(app))?.width, "General's form sets the window's width.").toBe(560)
    await expect(page.getByTestId('board-title'), 'The board stays in sight behind Settings.').toBeVisible()
  } else expect(form.height).toBeGreaterThan(420)
  // The sections come in the native order, Updates last.
  expect(await generalForm.locator('.section-title').allTextContents()).toEqual(
    ['Appearance', 'Sounds', 'Suggestions', 'Token usage', 'CPU usage', 'Context compaction', 'Suggestions from', 'Updates'])
  expect(await generalForm.locator('.form-viewport').evaluate(element => getComputedStyle(element).overflowY), "General's form scrolls inside its height.").toBe('auto')
  // General's rows are grouped form rows: a row's label at its leading inset and its control at
  // its trailing one, so the Theme label leads the appearance picker's row and a toggle's label
  // runs on one line to its switch.
  const picker = await box(themeButton(settings))
  const themeLabel = await box(settings.getByTestId('appearance-picker').getByText('Theme', { exact: true }))
  expect(Math.abs(themeLabel.midY - picker.midY), 'The Theme label shares the picker\'s row.').toBeLessThanOrEqual(4)
  expect(themeLabel.right, 'The Theme label leads the picker.').toBeLessThanOrEqual(picker.x)
  expect(themeLabel.x - form.x, 'The Theme label sits at the row\'s leading inset.').toBeLessThanOrEqual(40)
  expect(form.right - picker.right, 'The picker sits at the row\'s trailing edge.').toBeLessThanOrEqual(40)
  const soundsToggle = await box(settings.getByTestId('status-sounds-toggle').locator('.track'))
  const soundsLabel = await box(settings.getByTestId('status-sounds-toggle').getByText('Play a sound when a task needs attention', { exact: true }))
  expect(form.right - soundsToggle.right, 'The switch sits at the row\'s trailing edge.').toBeLessThanOrEqual(40)
  expect(soundsLabel.x - form.x, 'The toggle\'s label starts at the row\'s leading inset.').toBeLessThanOrEqual(40)
  expect(Math.abs(soundsLabel.midY - soundsToggle.midY), 'The toggle\'s label shares its switch\'s row.').toBeLessThanOrEqual(4)
  expect(soundsLabel.height, 'The toggle\'s label runs on one line.').toBeLessThanOrEqual(24)
  await attachSettings(app, settings, PROMPTS, 'general-tab-with-grouped-rows')
  await attachSettings(app, settings, PROMPTS, 'settings-tab-row', settings.getByTestId('workspace-settings-bar'))

  await promptsTab.click()
  await expect(promptsTab).toHaveAttribute('data-accessibility-value', 'selected')
  const promptsForm = settings.getByTestId('workspace-settings-system-prompts-form')
  await expect(promptsForm, 'The System Prompts tab shows its form.').toBeVisible({ timeout: 5_000 })
  await expect(generalForm, "The System Prompts form takes General's place.").toHaveCount(0, { timeout: 5_000 })
  const promptsFormBox = await box(promptsForm)
  expect(Math.abs(promptsFormBox.bottom - windowHeight), 'The System Prompts form fills Settings to its bottom.').toBeLessThanOrEqual(4)
  if (mac) {
    expect(Math.abs(promptsFormBox.height - 420), `The System Prompts form fills the 420-point Settings window: ${JSON.stringify(promptsFormBox)}`).toBeLessThanOrEqual(2)
    await expect(settings.getByTestId('workspace-settings-title'), 'The window takes the tab\'s title.').toHaveText('System Prompts')
    await expect.poll(async () => (await settingsFrame(app))?.width, { message: 'The wider System Prompts form widens the window.' }).toBe(640)
    const title = () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(window => window.webContents.getURL().endsWith('#settings'))!.getTitle())
    expect(await title()).toBe('System Prompts')
    const widened = (await settingsFrame(app))!
    await settings.getByTestId('workspace-settings-tab-general').click()
    await expect.poll(() => settingsFrame(app), { message: "General narrows the window again from the same top left corner." })
      .toEqual({ ...widened, width: 560 })
    expect(await title()).toBe('General')
    await promptsTab.click()
    await expect.poll(async () => (await settingsFrame(app))?.width).toBe(640)
  } else expect(promptsFormBox.height).toBeGreaterThan(420)
  const editorText = (id: string) => fieldInput(settings, `system-prompt-editor-${id}`).inputValue()
  const status = (id: string) => settings.getByTestId(`system-prompt-status-${id}`).textContent()
  for (const id of ids) {
    await expect(settings.getByTestId(`system-prompt-editor-${id}`), `The tab shows the ${id} prompt.`).toBeAttached({ timeout: 5_000 })
    expect(await editorText(id), `The ${id} editor shows its default.`).toBe(defaults[id])
    expect(await status(id)).toBe('Default')
  }
  await attachSettings(app, settings, PROMPTS, 'system-prompts-tab-with-every-prompt-at-its-default')

  // Editing the task title prompt and saving it stores it where the bridge reads it.
  const customTitle = 'Write a concise task title of at most 8 words, in the imperative mood, for this request. Return only the title:'
  await replaceFieldText(settings, 'system-prompt-editor-task-title', customTitle)
  const saveTitle = settings.getByTestId('system-prompt-save-task-title')
  await expect(saveTitle, 'An edited prompt can be saved.').toBeEnabled()
  await saveTitle.scrollIntoViewIfNeeded()
  await saveTitle.click()
  await expect.poll(() => prompt(playhouse, 'task-title').text, { timeout: 10_000, message: 'Saving should store the prompt through the settings the CLI reads.' })
    .toBe(customTitle)
  expect(prompt(playhouse, 'task-title').custom).toBe(true)
  await expect.poll(() => status('task-title'), { timeout: 5_000, message: 'A saved change shows Custom.' }).toBe('Custom')
  await expect(saveTitle, 'Nothing is left to save.').toBeDisabled()
  await attachSettings(app, settings, PROMPTS, 'task-title-prompt-edited-in-the-system-prompts-tab', settings.getByTestId('system-prompt-editor-task-title'))

  // A blank prompt is refused, and the saved one stays.
  await replaceFieldText(settings, 'system-prompt-editor-task-title', '')
  await saveTitle.click()
  const saveError = settings.getByRole('alertdialog')
  await expect(saveError, 'A blank prompt should be refused with an alert.').toBeVisible({ timeout: 5_000 })
  await expect(saveError).toContainText("Couldn't save system prompt")
  expect(await fieldInput(settings, 'system-prompt-editor-task-title').evaluate(field =>
    getComputedStyle(field.closest('[data-atom="TextField"]')!).backgroundColor)).not.toBe('rgba(0, 0, 0, 0)')
  await expect(saveError).toContainText('A system prompt must contain 1 to 8,000 characters. Reset it to go back to the default.')
  await expect(fieldInput(settings, 'system-prompt-editor-task-title')).toHaveCSS('font-family', /Mono/i)
  await attachSettings(app, settings, PROMPTS, 'a-blank-system-prompt-is-refused', saveError)
  await saveError.getByRole('button', { name: 'OK' }).click()
  await expect(saveError).toHaveCount(0)
  expect(prompt(playhouse, 'task-title').text, 'A refused prompt leaves the saved one alone.').toBe(customTitle)
  await fieldInput(settings, 'system-prompt-editor-task-title').click()
  await settings.keyboard.insertText(customTitle)
  await expect(saveTitle, 'The editor is back on the saved prompt.').toBeDisabled()

  // The saved prompt is what title generation sends, followed by the request.
  const taskID = playhouse.createTaskFixture('System prompt title', { roots: [fixture.primary] })
  const generatedTitlePrompt = (request: string) => {
    const generated = playhouse.cli<{ title: string }>('task', 'title', taskID, '--prompt', request)
    expect(generated.title).toBe('Generated fixture title')
    // The fixture logs every turn/start, helper turns such as title generation included.
    const texts = readFileSync(executable + '.turn-starts', 'utf8').split('\n').filter(Boolean)
      .map(line => { try { return JSON.parse(line).text as string | undefined } catch { return undefined } })
    const sent = texts.filter((text): text is string => typeof text === 'string' && text.startsWith('Write a concise task title')).pop()
    expect(sent, 'The title prompt reached the provider.').toBeTruthy()
    return sent!
  }
  expect(generatedTitlePrompt('Fix the flaky login test'), "Title generation sends the changed prompt, then the task's request.")
    .toBe(`${customTitle}\n\nFix the flaky login test`)

  // A prompt changed through the CLI shows in the open tab.
  const changelog = 'Write the pull request description as a short changelog.'
  playhouse.cli('settings', 'set-prompt', 'pr-description', '--text', changelog)
  await expect.poll(async () => await editorText('pr-description') === changelog && await status('pr-description') === 'Custom',
    { timeout: 5_000, message: 'The open tab follows a change made through the CLI.' }).toBe(true)
  await settings.getByTestId('system-prompt-status-pr-description').scrollIntoViewIfNeeded()
  await attachSettings(app, settings, PROMPTS, 'system-prompts-tab-showing-two-changed-prompts')

  // Reset to Default returns each prompt to its default.
  for (const id of ['pr-description', 'task-title']) {
    const reset = settings.getByTestId(`system-prompt-reset-${id}`)
    await reset.scrollIntoViewIfNeeded()
    await reset.click()
    await expect.poll(() => prompt(playhouse, id).custom, { timeout: 5_000, message: `Reset to Default clears the ${id} change.` }).toBe(false)
    await expect.poll(async () => await editorText(id) === defaults[id] && await status(id) === 'Default', { timeout: 5_000 }).toBe(true)
  }
  expect(generatedTitlePrompt('Add dark mode'), 'A reset prompt sends the default again.').toBe(`${defaultTitle}\n\nAdd dark mode`)
  expect(playhouse.cliFailure('settings', 'set-prompt', 'unknown', '--text', 'Anything').code).toBe('invalid_argument')
  await attachSettings(app, settings, PROMPTS, 'system-prompts-tab-after-reset-to-default')

  // The saved prompts persist across a relaunch of the window: a changed prompt reads Custom again.
  playhouse.cli('settings', 'set-prompt', 'green', '--text', 'Fix the failing checks briefly.')
  await closeSettings(app, settings)
  await app.close()
  const relaunched = await playhouse.launch()
  const second = await relaunched.firstWindow()
  await expect(second.getByTestId('board-title')).toBeVisible()
  const reopened = await openSettings(relaunched, second)
  await reopened.getByTestId('workspace-settings-tab-system-prompts').click()
  await expect.poll(() => fieldInput(reopened, 'system-prompt-editor-green').inputValue(), { timeout: 5_000 }).toBe('Fix the failing checks briefly.')
  await expect(reopened.getByTestId('system-prompt-status-green')).toHaveText('Custom')
  await expect(reopened.getByTestId('system-prompt-status-task-title')).toHaveText('Default')
  await closeSettings(relaunched, reopened)
})

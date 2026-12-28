import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { clickMenuItem } from './support/catalog'
import { closeSettings, settingsPage, settingsValue } from './support/settings'
import { completeTaskWithFixtureAnswers } from './support/turns'

/**
 * Task status sounds (WorkspaceSettingsView's Sounds toggle) in the Electron window. Port of
 * PlayhouseUITests+Cases30.test_settings_status_sounds_toggle_mutes_task_sounds: the daemon's
 * BoardTaskManager plays (or records as muted) Ping and Glass as a task waits for a response and
 * settles in Review, and records each in Diagnostics.jsonl, which this case reads as the native
 * diagnosticEvents() does. Electron shows Settings as a page over the board (closed with its Back
 * button) where the native macOS app opens a Settings window (Command-comma, Command-W).
 */

const CASE = 'test_settings_status_sounds_toggle_mutes_task_sounds'

// case-contract: test_settings_status_sounds_toggle_mutes_task_sounds | Task status sounds are on by default and turn off and back on through the CLI/XPC settings commands, persisting across a fresh read; an unknown value is rejected as invalid_argument without changing the stored setting. With sounds off, a task that waits for a response and then settles in Review after its turn plays no sound and records the Ping and Glass it would have played as muted; once sounds are back on, the next such task plays Ping then Glass, and because the test runner sets PLAYHOUSE_MUTE_SOUNDS=1 each played sound is recorded as muted by the environment (played at volume 0). In the visible UI, the Workspace Settings Sounds toggle shows the stored setting and turning it off or on changes the setting the bridge reads.
test('test_settings_status_sounds_toggle_mutes_task_sounds', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  const primary = playhouse.repository('primary')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 15_000 })

  const storedSounds = () => settingsValue<boolean>(playhouse, 'statusSounds')
  const events = (taskID: string, event: string) => playhouse.diagnostics()
    .filter(entry => entry.event === event && String(entry.taskID ?? '').toUpperCase() === taskID.toUpperCase())
  const sounds = (taskID: string, event: string) => events(taskID, event).map(entry => entry.sound).filter(sound => typeof sound === 'string')
  const toggle = page.getByTestId('status-sounds-toggle')
  async function soundsToggle() {
    // Command-comma: a menu click sent before the board window listens for it is lost, so it is retried.
    await expect(async () => {
      if (!await settingsPage(page).isVisible()) await clickMenuItem(app, 'settings')
      await expect(settingsPage(page), 'Workspace Settings did not open.').toBeVisible({ timeout: 3_000 })
    }).toPass({ timeout: 15_000 })
    await expect(settingsPage(page).getByTestId('status-sounds-toggle'), 'Settings should expose the status sounds toggle.').toBeVisible({ timeout: 5_000 })
    return toggle
  }

  expect(storedSounds(), 'Status sounds are on by default.').toBe(true)

  await soundsToggle()
  await expect(toggle, 'The toggle should show sounds on by default.').toHaveAttribute('aria-checked', 'true')
  await toggle.click()
  await expect.poll(storedSounds, { timeout: 10_000, message: 'The visible toggle should turn sounds off in the settings the CLI reads.' }).toBe(false)
  await expect(toggle).toHaveAttribute('aria-checked', 'false')
  await closeSettings(page)

  const rejected = playhouse.cliFailure('settings', 'set-status-sounds', 'maybe')
  expect(rejected.status).toBe(2)
  expect(rejected.code).toBe('invalid_argument')
  expect(storedSounds(), 'A rejected value should leave the stored setting alone.').toBe(false)

  const mutedID = playhouse.createTaskFixture('Muted status sound', { roots: [primary] })
  expect(playhouse.taskID('Muted status sound')).toBe(mutedID)
  // Opens the task from its card, runs the fixture turn and goes back to the board (back-to-board-button).
  await completeTaskWithFixtureAnswers(playhouse, page, mutedID)
  expect(sounds(mutedID, 'task.status_sound.played'), 'A muted task reaching Review plays no sound.').toEqual([])
  // The fixture turn asks a question first, so the task waits for a response (Ping) before settling in Review (Glass).
  await expect.poll(() => sounds(mutedID, 'task.status_sound.muted'), { timeout: 10_000 }).toEqual(['Ping', 'Glass'])
  expect(sounds(mutedID, 'task.status_sound.played'), 'Nor does it once both sounds were muted.').toEqual([])
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })

  await soundsToggle()
  await expect(toggle, 'The toggle should reopen showing sounds off.').toHaveAttribute('aria-checked', 'false')
  await attachScreenshot(page, CASE, 'Workspace Settings with task sounds turned off')
  await attachElementScreenshot(toggle, CASE, 'Task sounds toggle turned off')
  await toggle.click()
  await expect.poll(storedSounds, { timeout: 10_000, message: 'The visible toggle should turn sounds back on.' }).toBe(true)
  await expect(toggle).toHaveAttribute('aria-checked', 'true')
  playhouse.cli('settings', 'set-status-sounds', 'off')
  await expect(toggle, 'The open toggle should follow a change made through the CLI.').toHaveAttribute('aria-checked', 'false', { timeout: 5_000 })
  playhouse.cli('settings', 'set-status-sounds', 'on')
  await expect(toggle).toHaveAttribute('aria-checked', 'true', { timeout: 5_000 })
  await attachElementScreenshot(toggle, CASE, 'Task sounds toggle turned back on')
  await closeSettings(page)

  const audibleID = playhouse.createTaskFixture('Audible status sound', { roots: [primary] })
  expect(playhouse.taskID('Audible status sound')).toBe(audibleID)
  await completeTaskWithFixtureAnswers(playhouse, page, audibleID)
  await expect.poll(() => sounds(audibleID, 'task.status_sound.played'), { timeout: 10_000, message: 'Turning sounds back on restores them.' }).toEqual(['Ping', 'Glass'])
  expect(sounds(audibleID, 'task.status_sound.muted')).toEqual([])
  expect(events(audibleID, 'task.status_sound.played').map(entry => entry.environmentMuted),
    'PLAYHOUSE_MUTE_SOUNDS=1 should reach the process that plays the sounds, so they play at volume 0.').toEqual(['true', 'true'])
})

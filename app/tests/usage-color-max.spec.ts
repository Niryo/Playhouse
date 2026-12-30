import { cpus } from 'node:os'
import { attachElementScreenshot, attachScreenshot, card } from './support/board'
import { expect, test } from './support/playhouse'
import { attachSettings, closeSettings, fieldInput, openSettings, replaceFieldText, settingsValue } from './support/settings'
import { expectDominant, open, textOf } from './support/usage'

/**
 * The usage heatmaps' ceilings (WorkspaceSettingsView, PlayhouseUITests+Cases26 and 30): the
 * Settings page's Red at fields save through the same settings manager the CLI reads, and the
 * task card's token counter re-colors against the new ceiling.
 */

const TOKEN = 'test_settings_token_usage_color_max_round_trip'
const CPU = 'test_settings_cpu_usage_color_max_round_trip'

// case-contract: test_settings_token_usage_color_max_round_trip | The token usage color maximum defaults to twenty million, round-trips through the CLI/XPC settings commands, and rejects a non-positive value as invalid_argument without changing the stored setting. The settings window shows the stored maximum and saves an edited one, and a task card's token counter re-colors when the maximum changes so the same usage reads hotter against a smaller ceiling.
test('test_settings_token_usage_color_max_round_trip', async ({ playhouse }) => {
  test.setTimeout(180_000)
  playhouse.env.PLAYHOUSE_E2E_CLAUDE_EXECUTABLE = playhouse.claudeFixture('claude-fixture-ui-token-max')
  const { app, page } = await open(playhouse)
  const taskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Counter heat task', '--prompt', 'Fixture task description.',
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const taskCard = card(page, 'Counter heat task')
  await expect(taskCard).toBeVisible({ timeout: 10_000 })
  // "Tell me a story." reports a task outcome, so it ends in exactly one Claude result message.
  playhouse.cli('conversation', 'send', taskID, '--message', 'Tell me a story.')
  const counter = page.getByTestId(`task-token-usage-counter-${taskID}`)
  // One fixture turn sends 1,840 tokens over four calls (two of them a subagent's).
  await expect.poll(() => textOf(counter), { timeout: 15_000 }).toBe('1.8K tokens sent · 4 calls · 650 final transcript')

  expect(settingsValue(playhouse, 'tokenUsageColorMax'), "The counter's scale tops out at twenty million tokens by default.").toBe(20_000_000)
  await expectDominant(counter, 'green', '1,840 tokens of twenty million should still read as cool green.')
  await attachElementScreenshot(taskCard, TOKEN, 'token-counter-reads-green-against-the-default-twenty-million-ceiling')

  const settings = await openSettings(app, page)
  const field = fieldInput(settings, 'token-usage-color-max-field')
  await expect(field, 'Settings should expose the token usage maximum.').toBeVisible({ timeout: 5_000 })
  await expect(field, 'The field should show the stored maximum.').toHaveValue('20,000,000')
  await field.scrollIntoViewIfNeeded()
  await attachSettings(app, settings, TOKEN, 'workspace-settings-exposes-the-token-usage-color-maximum')
  await replaceFieldText(settings, 'token-usage-color-max-field', '1600')
  await settings.keyboard.press('Enter')
  await expect.poll(() => settingsValue(playhouse, 'tokenUsageColorMax'), { timeout: 10_000, message: 'An edited maximum should save through the same settings manager the CLI reads.' })
    .toBe(1_600)
  await closeSettings(app, settings)

  await expectDominant(counter, 'red', 'The same usage should read hot once it reaches the ceiling.')
  await attachElementScreenshot(taskCard, TOKEN, 'token-counter-turns-red-once-the-ceiling-drops-to-the-tasks-own-usage')
  await attachScreenshot(page, TOKEN, 'board-with-the-hot-token-counter')

  expect(playhouse.cliFailure('settings', 'set-token-usage-color-max', '0')).toMatchObject({ status: 2, code: 'invalid_argument' })
  expect(settingsValue(playhouse, 'tokenUsageColorMax'), 'A rejected maximum should leave the stored one alone.').toBe(1_600)
})

// case-contract: test_settings_cpu_usage_color_max_round_trip | The CPU usage color maximum defaults to one fully busy core per logical CPU, round-trips through the CLI/XPC settings commands, and rejects a non-positive value as invalid_argument without changing the stored setting.
test('test_settings_cpu_usage_color_max_round_trip', async ({ playhouse }) => {
  test.setTimeout(120_000)
  const { app, page } = await open(playhouse)
  const expectedDefault = cpus().length * 100
  expect(settingsValue(playhouse, 'cpuUsageColorMax'), "The bar's scale tops out at one busy core per logical CPU by default.").toBe(expectedDefault)

  const settings = await openSettings(app, page)
  const field = fieldInput(settings, 'cpu-usage-color-max-field')
  await expect(field, 'Settings should expose the CPU usage maximum.').toBeVisible({ timeout: 5_000 })
  await expect(field, 'The field should show the stored maximum.').toHaveValue(expectedDefault.toLocaleString('en-US'))
  await field.scrollIntoViewIfNeeded()
  await attachSettings(app, settings, CPU, 'workspace-settings-exposes-the-cpu-usage-color-maximum')
  await replaceFieldText(settings, 'cpu-usage-color-max-field', '250')
  await settings.keyboard.press('Enter')
  await expect.poll(() => settingsValue(playhouse, 'cpuUsageColorMax'), { timeout: 10_000, message: 'An edited maximum should save through the same settings manager the CLI reads.' })
    .toBe(250)
  await closeSettings(app, settings)

  expect(playhouse.cliFailure('settings', 'set-cpu-usage-color-max', '0')).toMatchObject({ status: 2, code: 'invalid_argument' })
  expect(settingsValue(playhouse, 'cpuUsageColorMax'), 'A rejected maximum should leave the stored one alone.').toBe(250)
})

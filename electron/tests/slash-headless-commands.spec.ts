import { attachElementScreenshot, attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { writeInstalledPlugin } from './support/plugins'
import { pluginRecords } from './support/pluginServices'
import { clearComposer, clickRow, composer, composerValue, isModeOn, slashRows } from './support/slash'
import { openTask } from './support/transcript'

/**
 * A headless plugin's / commands (PlayhouseUITests+Cases32): an installed composerActions plugin
 * with no surface, whose commands the daemon's SlashCommandManager lists after the built-in ones
 * and runs with the composer's context (slash.list / slash.run, the same path `slash-commands`
 * takes). No provider turn runs, so the Claude task needs no fixture.
 */

const source = `Playhouse.commands.register("greet", {
  run: function () { return { text: "Hello from " + Playhouse.props.task.title + " " }; }
});
Playhouse.commands.register("notes", {
  list: function () {
    return Playhouse.bridge("task.get", { taskID: Playhouse.props.task.id }).then(function (task) {
      return {
        title: "Notes", empty: "No notes", noMatch: "No note matches",
        items: [
          { id: "note-title", title: "Task title", detail: task.title, icon: "note.text", keywords: ["heading"],
            buttons: [{ id: "plan", label: "Plan it", help: "Plan from this note", icon: "list.bullet" }], data: { text: task.title } },
          { id: "note-plain", title: "Plain note", detail: "No buttons", data: { text: "plain" } }
        ]
      };
    });
  },
  choose: function (request) { return { text: "Note: " + request.item.data.text + " " }; },
  press: function () { return Playhouse.ui.composer.setMode("plan").then(function () { return {}; }); }
});
Playhouse.commands.register("later", {
  available: function () { return { enabled: false, reason: "Not yet" }; },
  run: function () { return { text: "never" }; }
});
Playhouse.commands.register("broken", {
  run: function () { throw new Error("Broken on purpose"); }
});
`
const commands = [
  { name: 'greet', detail: 'Greets the task', icon: 'hand.wave' },
  { name: 'notes', detail: "Lists the task's notes", list: true },
  { name: 'later', detail: 'Not ready' },
  { name: 'broken', detail: 'Always fails' }
]

const CASE = 'test_headless_plugin_exposes_slash_commands'
// case-contract: test_headless_plugin_exposes_slash_commands | An installed plugin whose presentation is headless and whose placement is composerActions has no button or surface, only the / commands its manifest's commands declare and its script registers with Playhouse.commands.register. They are listed after the built-in commands with the plugin's id, its icon for a command without one, and the composer and slash-commands run them alike with the composer's context: a command without a list runs at once and the text it returns replaces the typed command; a command with a list shows the items its list handler builds from bridge commands, narrowed by the typed filter, which also matches an item's keywords, choosing an item inserts the text its choose handler returns, and an item's button calls the press handler, whose host calls are reported; a command whose available handler says it can't run is listed disabled with its reason and can't be run. A command whose handler throws fails with its message, which the window shows under the composer after removing the typed command, and a plugin whose available handler fails lists its commands disabled with the error as the reason. A disabled plugin's commands aren't offered. A headless plugin without commands or at another placement, a command named like a built-in one, and a declared command its script never registers each make the plugin invalid, and an invalid plugin offers no commands.
test('test_headless_plugin_exposes_slash_commands', async ({ playhouse }) => {
  playhouse.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE = playhouse.codexFixture('ui')
  writeInstalledPlugin(playhouse, 'note-commands', source, { presentation: 'headless', commands, extra: { icon: 'star.fill' } })
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const el = (id: string) => page.getByTestId(id)
  const taskID = playhouse.cli<{ id: string }>('task', 'create', '--title', 'Headless task', '--prompt', fixtureTaskPrompt,
    '--root', playhouse.repository('primary'), '--provider', 'claude').id
  const record = pluginRecords(playhouse)['note-commands']
  expect(record?.presentation).toBe('headless')
  expect(record?.valid, JSON.stringify(record?.errors)).toBe(true)

  const menu = el('slash-menu')
  const allCommands = ['mcp', 'plan', 'goal', 'skill', 'login', 'plugin', 'greet', 'notes', 'later', 'broken']
  await openTask(page, 'Headless task')
  await expect(composer(page)).toBeVisible({ timeout: 10_000 })
  await expect(el('conversation-plan-button')).toBeVisible({ timeout: 10_000 })
  await expect(el('plugin-entry-note-commands'), 'A headless plugin has no button in the composer.').toHaveCount(0)
  await composer(page).click()
  await page.keyboard.type('/')
  await expect(menu, 'Typing / opens the command menu.').toBeVisible({ timeout: 10_000 })
  await expect.poll(() => slashRows(page), { timeout: 10_000, message: "The plugin's commands follow the built-in ones." }).toEqual(allCommands)
  const later = el('slash-command-later')
  await expect(later, 'The available handler disables /later.').toBeDisabled()
  await expect(later, 'The row shows the reason.').toHaveAttribute('data-accessibility-value', 'Not yet')
  await expect(page.getByTestId('conversation-provider-menu')).toHaveAttribute('aria-label', 'Provider: Codex')
  await attachScreenshot(page, CASE, "A headless plugin's commands follow the built-in ones")
  await attachElementScreenshot(menu, CASE, 'The command menu with /greet, /notes and a disabled /later')
  await clickRow(page, 'slash-command-later')
  await page.waitForTimeout(2_000)
  expect(await composerValue(page), 'A disabled command does nothing when clicked.').toBe('/')
  await expect(menu, 'and the menu stays open.').toBeVisible()

  // A command without a list runs at once; its text replaces the command.
  await page.keyboard.type('g')
  await expect.poll(() => slashRows(page), { timeout: 5_000, message: 'Typing narrows the commands by prefix.' }).toEqual(['goal', 'greet'])
  await clickRow(page, 'slash-command-greet')
  await expect.poll(() => composerValue(page), { timeout: 10_000, message: "/greet's text replaces the command." }).toBe('Hello from Headless task ')
  await expect(menu).toHaveCount(0, { timeout: 5_000 })
  await clearComposer(page)

  // A handler that throws shows its message under the composer and removes the typed command.
  await page.keyboard.type('Keep /bro')
  await clickRow(page, 'slash-command-broken')
  await expect.poll(() => composerValue(page), { timeout: 10_000, message: 'The failed command is removed.' }).toBe('Keep ')
  const failure = el('codex-chat-error')
  await expect(failure, 'The failure shows under the composer.').toBeVisible({ timeout: 10_000 })
  await expect(failure).toContainText('Broken on purpose')
  await attachScreenshot(page, CASE, 'A failing command shows its error under the composer')
  await clearComposer(page)

  // A command with a list shows the items its list handler builds through task.get.
  await page.keyboard.type('/notes')
  const titleNote = el('slash-item-note-title')
  await expect(titleNote, 'Typing /notes lists its items.').toBeVisible({ timeout: 10_000 })
  await expect(el('slash-item-note-plain')).toBeVisible()
  await expect(el('slash-item-note-plain').locator('[data-icon="star.fill"]')).toBeVisible()
  await expect(el('slash-menu-title')).toHaveText('Notes')
  await expect(titleNote, 'The item\'s detail is the task title the plugin read.').toHaveAttribute('data-accessibility-value', 'Headless task')
  await expect(el('slash-plan-note-title'), 'The item has its button.').toBeVisible()
  await expect(el('slash-plan-note-plain'), 'An item without buttons has none.').toHaveCount(0)
  await attachScreenshot(page, CASE, '/notes lists the items the plugin built from task.get')
  await attachElementScreenshot(menu, CASE, '/notes list with an item button')
  await page.keyboard.type(' heading')
  await expect(el('slash-item-note-plain'), "The filter matches the item's keywords.").toHaveCount(0, { timeout: 5_000 })
  await clickRow(page, 'slash-item-note-title')
  await expect.poll(() => composerValue(page), { timeout: 10_000, message: 'Choosing an item inserts its choose text.' }).toBe('Note: Headless task ')
  await expect(menu).toHaveCount(0, { timeout: 5_000 })
  await clearComposer(page)

  // An item's button calls the press handler, which turns plan mode on.
  expect(await isModeOn(page, 'conversation-plan-button'), 'The task starts outside plan mode.').toBe(false)
  await page.keyboard.type('/notes')
  await clickRow(page, 'slash-plan-note-title')
  await expect.poll(() => isModeOn(page, 'conversation-plan-button'), { timeout: 10_000, message: "The press handler's composer.setMode turns plan mode on." }).toBe(true)
  await expect.poll(() => composerValue(page), { timeout: 5_000, message: 'Pressing removes the typed command.' }).toBe('')
  await attachScreenshot(page, CASE, "The item's button turned plan mode on through the plugin")
  await clearComposer(page)

  // A disabled plugin's commands aren't offered.
  playhouse.cli('plugin', 'disable', '--id', 'note-commands')
  await page.keyboard.type('/')
  await expect.poll(() => slashRows(page), { timeout: 10_000, message: 'Disabling the plugin removes its commands.' }).toEqual(allCommands.slice(0, 6))
  await clearComposer(page)
  playhouse.cli('plugin', 'enable', '--id', 'note-commands')
  await page.keyboard.type('/')
  await expect.poll(() => slashRows(page), { timeout: 10_000, message: 'Enabling it restores them.' }).toEqual(allCommands)
  await clearComposer(page)

  // Invalid headless plugins and commands.
  writeInstalledPlugin(playhouse, 'no-commands', 'var x = 1;', { presentation: 'headless' })
  writeInstalledPlugin(playhouse, 'headless-board', source, { placement: 'mainSidebar', presentation: 'headless', commands })
  writeInstalledPlugin(playhouse, 'plan-again', "Playhouse.commands.register('plan', { run: function () { return {}; } });",
    { presentation: 'headless', commands: [{ name: 'plan', detail: 'Another plan' }] })
  writeInstalledPlugin(playhouse, 'never-registered', 'var x = 1;', { presentation: 'headless', commands: [{ name: 'ghost', detail: 'Never registered' }] })
  // A plugin whose available handler fails lists its commands disabled with the error.
  writeInstalledPlugin(playhouse, 'flaky-commands', `Playhouse.commands.register("flaky", {
  available: function () { throw new Error("Can't tell yet"); },
  run: function () { return { text: "never" }; }
});`, { presentation: 'headless', commands: [{ name: 'flaky', detail: "Can't tell" }] })
  // Refreshing bumps the plugins revision, so the window reads the new folders too.
  playhouse.cli('plugin', 'refresh')
  const records = pluginRecords(playhouse)
  const expectedErrors: Record<string, string> = {
    'no-commands': 'needs at least one command',
    'headless-board': 'its placement must be "composerActions"',
    'plan-again': '/plan is a built-in command.',
    'never-registered': 'never calls Playhouse.commands.register("ghost"'
  }
  for (const [pluginID, error] of Object.entries(expectedErrors)) {
    const errors: string[] = records[pluginID]?.errors ?? []
    expect(records[pluginID]?.valid, pluginID).toBe(false)
    expect(errors.some(entry => entry.includes(error)), `${pluginID}: ${JSON.stringify(errors)}`).toBe(true)
  }
  expect(records['flaky-commands']?.valid).toBe(true)
  await page.keyboard.type('/')
  const flaky = el('slash-command-flaky')
  await expect(flaky, 'The window read the refreshed plugins.').toBeVisible({ timeout: 10_000 })
  await expect(flaky, "A failing available handler disables the plugin's commands.").toBeDisabled()
  expect((await flaky.getAttribute('data-accessibility-value')) ?? '', 'The row shows the error.').toContain("Can't tell yet")
  const refreshedCommands = [...allCommands.slice(0, 6), 'flaky', ...allCommands.slice(6)]
  await expect.poll(() => slashRows(page), { timeout: 5_000, message: 'Invalid plugins offer no commands.' }).toEqual(refreshedCommands)
  await attachElementScreenshot(menu, CASE, 'A failing available handler lists /flaky disabled with its error')
  const entries = playhouse.cli<{ commands: Record<string, any>[] }>('slash-commands', 'list', '--task', taskID).commands
  expect(entries.find(entry => entry.name === 'plan')?.pluginID, '/plan stays the built-in one.').toBe('built-in-commands')

  await clearComposer(page)
  writeInstalledPlugin(playhouse, 'question-command', `Playhouse.commands.register("asktwice", {
  run: async function () {
    await Playhouse.setState("runs", ((Playhouse.props.state || {}).runs || 0) + 1);
    if (!await Playhouse.ui.confirm({title: "First question"})) return {text:"first declined"};
    return {text: await Playhouse.ui.confirm({title:"Second question"}) ? "both accepted" : "second declined"};
  }
});`, {
    presentation: 'headless', commands: [{ name: 'asktwice', detail: 'Ask two questions' }]
  })
  playhouse.cli('plugin', 'refresh')
  await composer(page).click()
  await page.keyboard.type('/asktwice')
  await clickRow(page, 'slash-command-asktwice')
  await expect(page.getByText('First question', { exact: true })).toBeVisible()
  await el('plugin-confirm-button').click()
  await expect(page.getByText('Second question', { exact: true })).toBeVisible()
  await attachScreenshot(page, CASE, 'second-independent-confirmation')
  await el('plugin-confirm-cancel').click()
  await expect.poll(() => composerValue(page)).toBe('second declined')
  expect(pluginRecords(playhouse)['question-command'].state.runs).toBe(1)
})

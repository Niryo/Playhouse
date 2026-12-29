import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { attachScreenshot } from './support/board'
import { expect, test } from './support/playhouse'
import { pluginText, refreshPlugins, writeInstalledPlugin } from './support/plugins'
import { pluginShellSource, waitForStableFrame } from './support/pluginServices'

/**
 * A plugin's bash commands (PlayhouseUITests+Cases31): the page plugin's Playhouse.shell.run calls
 * run for real in the daemon (shell.run), in the test's own plugin folder. No provider takes part.
 */

const CASE = 'test_plugin_shell_runs_bash_commands'
// case-contract: test_plugin_shell_runs_bash_commands | Plugins have Playhouse.shell.run(command, {args, cwd, env, stdin, timeout}), the bridge's shell.run and the CLI's shell run, which runs a bash command as the user in the daemon from every placement and from a plugin's background half. It resolves with {stdout, stderr, exitCode, truncated}: a command run on mount in the plugin's folder shows the file it read; args reach the command as $1 without being evaluated, beside an environment variable and standard input; a failing command still resolves, with its exit code and both outputs; and a command writes a real file. A command that outlives its timeout is stopped with everything it started and rejects with timeout, and a cwd that isn't a folder rejects with invalid_argument. A state change made from the plugin's surface or the CLI wakes its background half, which runs a command and saves its output. `plugin refresh` keeps a plugin that runs a command on mount valid without running it. `plugin render` records each call in hostCalls as shell.run, and --mock answers it without running anything. A command runs in the home folder unless told otherwise. shell.run reports a signal as 128 plus its number, cuts each output at 10 MB with truncated true, answers when bash ends though a background process still holds its output, stops running commands when the daemon stops, and refuses an empty command, a relative cwd, args or env that aren't strings, a NUL character and a timeout outside 0 to 600 seconds; the CLI resolves a relative --cwd against its own folder. In the window a page plugin from the board's sidebar shows the mount's output and each button's result.
test('test_plugin_shell_runs_bash_commands', async ({ playhouse }) => {
  const folder = writeInstalledPlugin(playhouse, 'shell-runner', undefined,
    { placement: 'mainSidebar', presentation: 'page', icon: 'terminal', extra: { events: ['plugin.stateChanged'] } })
  writeFileSync(join(folder, 'index.js'), `var FOLDER = ${JSON.stringify(folder)};\n` + pluginShellSource)
  writeFileSync(join(folder, 'greeting.txt'), 'hello from bash\n')
  const contents = (name: string) => readFileSync(join(folder, name), 'utf8')
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error(error))
  const plugins = refreshPlugins(playhouse).filter(plugin => plugin.builtIn !== true)
  expect(plugins.map(plugin => plugin.valid), `A plugin that runs a command on mount stays valid: ${JSON.stringify(plugins)}`).toEqual([true])
  expect(existsSync(join(folder, 'runs.txt')), 'Validating a plugin runs none of its commands.').toBe(false)

  const entry = page.getByTestId('plugin-entry-shell-runner')
  await expect(entry).toBeVisible({ timeout: 15_000 })
  await entry.click()
  const surface = page.getByTestId('plugin-surface-shell-runner')
  await expect(surface, 'The shell plugin opens.').toBeVisible({ timeout: 10_000 })
  await waitForStableFrame(surface, 'The page finishes sliding in before it is clicked.')
  await expect.poll(() => pluginText(surface.getByTestId('shell-greeting')), { timeout: 15_000, message: 'The command run on mount shows the file it read.' })
    .toBe('hello from bash')
  expect(contents('runs.txt'), "The mount's command ran once, in the plugin's folder.").toBe('ran\n')
  const status = surface.getByTestId('shell-status')
  const press = async (testID: string, expected: string, message: string) => {
    await surface.getByTestId(testID).click()
    await expect.poll(() => pluginText(status), { timeout: 15_000, message }).toBe(expected)
  }
  await press('shell-values', 'a b $(exit 9), hi, piped', 'An argument, a variable and standard input reach the command unevaluated.')
  await attachScreenshot(page, CASE, "A plugin page showing a bash command's output")
  await press('shell-fail', '3 partial broken', 'A failing command resolves with its exit code and both outputs.')
  await attachScreenshot(page, CASE, "A plugin page showing a failed command's exit code and output")
  await press('shell-write', 'wrote 0', 'A command writes a file.')
  expect(contents('made.txt')).toBe('made by bash\n')
  await press('shell-timeout', 'error: timeout', 'A command that outlives its timeout is stopped.')
  await press('shell-invalid', 'error: invalid_argument', "A folder that doesn't exist is refused.")
  const background = surface.getByTestId('shell-background')
  expect(await pluginText(background)).toBe('not asked')
  await press('shell-ask', 'asked', 'The surface saves a value.')
  await expect.poll(() => pluginText(background), { timeout: 20_000, message: "The background half's command output reaches the open page." }).toBe('background half')
  await attachScreenshot(page, CASE, "A plugin page showing what its background half's command printed")
})

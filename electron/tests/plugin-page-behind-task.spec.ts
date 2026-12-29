import { attachScreenshot } from './support/board'
import { expect, fixtureTaskPrompt, test } from './support/playhouse'
import { pluginText, writeInstalledPlugin } from './support/plugins'

/** A page plugin follows its record while a task it opened covers it (PlayhouseUITests+Cases31). */

const source = `function Target() {
  var state = Playhouse.useProps().state, target = state.target;
  React.useEffect(function () {
    if (!target) return;
    Playhouse.setState("target", null);
    Playhouse.ui.openTask(target);
  }, [target]);
  return h(Text, { testID: "target-state" }, (target ? "target " + target : "no target") + " note " + (state.note || "none"));
}
Playhouse.render(h(Target));
`

const CASE = 'test_plugin_page_follows_its_record_behind_a_task'
// case-contract: test_plugin_page_follows_its_record_behind_a_task | A page plugin that a task covers returns with its current record when the task closes. A page whose effect clears a saved one-time target with Playhouse.setState and opens that task at once records both calls headlessly, and with the target cleared it opens nothing. In the window, opening the page opens the target task and clears the target, closing the task returns to the page with no target and with a value saved while the task was open, and the task doesn't open again. A page opened from a task's card follows its record the same way. A page disabled or deleted while a task covers it doesn't come back when the task closes, and a disabled one stays closed when it is enabled again.
test('test_plugin_page_follows_its_record_behind_a_task', async ({ playhouse }) => {
  test.setTimeout(120_000)
  const taskID: string = playhouse.cli('task', 'create', '--title', 'Target item', '--prompt', fixtureTaskPrompt, '--root', playhouse.repository('primary')).id.toUpperCase()
  writeInstalledPlugin(playhouse, 'target-page', source, { placement: 'mainSidebar', presentation: 'page', name: 'Target Page' })
  writeInstalledPlugin(playhouse, 'target-card', source, { placement: 'taskItem', presentation: 'page', name: 'Target Card' })
  playhouse.cli('plugin', 'refresh')
  const save = (plugin: string, key: string, value: string) => playhouse.cli('plugin', 'state', '--id', plugin, '--key', key, '--value', JSON.stringify(value))
  const savedTarget = (plugin: string) => playhouse.cli<{ state: { target?: string } }>('plugin', 'state', '--id', plugin).state.target
  for (const plugin of ['target-page', 'target-card']) save(plugin, 'target', taskID)
  const app = await playhouse.launch()
  const page = await app.firstWindow()
  const el = (id: string) => page.getByTestId(id)
  const title = el('task-view-title'), back = el('back-to-board-button'), state = el('target-state')

  for (const plugin of ['target-page', 'target-card']) {
    const entry = el(`plugin-entry-${plugin}`)
    await expect(entry).toBeVisible({ timeout: 10_000 })
    await entry.click()
    await expect(title, `${plugin} opens its target.`).toBeVisible({ timeout: 10_000 })
    await expect.poll(() => savedTarget(plugin), { message: `${plugin} clears its target.` }).toBeUndefined()
    // The board, its page included, stays mounted but inert and hidden behind the task.
    await expect(state.and(page.locator('[inert] *'))).toHaveCount(1)
    save(plugin, 'note', 'changed')
    await page.waitForTimeout(1_000)
    await expect(back).toBeInViewport()
    await back.click()
    await expect.poll(() => pluginText(state), { message: `${plugin} returns with its current state.` }).toBe('no target note changed')
    await page.waitForTimeout(1_500)
    await expect(title, `${plugin} doesn't open its task again.`).toHaveCount(0)
    await expect(state).toBeVisible()
    expect(await pluginText(state)).toBe('no target note changed')
    await state.click({ trial: true })
    await attachScreenshot(page, CASE, `${plugin}-after-task`)

    save(plugin, 'target', taskID)
    await expect(title, 'An open page follows a new target.').toBeVisible({ timeout: 10_000 })
    await expect(state.and(page.locator('[inert] *'))).toHaveCount(1)
    const disables = plugin === 'target-page'
    playhouse.cli('plugin', disables ? 'disable' : 'delete', '--id', plugin)
    await page.waitForTimeout(1_000)
    await expect(back).toBeInViewport()
    await back.click()
    await expect(title).toHaveCount(0)
    await page.waitForTimeout(1_000)
    await expect(state, `${plugin}, disabled or deleted behind the task, doesn't come back.`).toHaveCount(0)
    await expect(entry).toHaveCount(0)
    if (!disables) continue
    playhouse.cli('plugin', 'enable', '--id', plugin)
    await expect(entry).toBeVisible({ timeout: 10_000 })
    await page.waitForTimeout(1_000)
    await expect(state, `${plugin} stays closed when it is enabled again.`).toHaveCount(0)
  }
})

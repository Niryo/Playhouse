import { development } from './dev-bin.mjs'
import { _electron } from 'playwright'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, realpathSync, readFileSync, rmSync, existsSync } from 'node:fs'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { profile } from './profile.mjs'


async function test_worktree_app_profiles_isolate_identity_and_store(name) {
  const root = mkdtempSync(join(tmpdir(), 'electron-test-'))
  const tools = development(root)
  const bin = tools.PLAYHOUSE_BIN
  const { env, request, socket } = profile(root, false, undefined, tools)
  assert.equal(env.PLAYHOUSE_BRIDGE_SERVICE_NAME, tools.PLAYHOUSE_ELECTRON_ID + '.bridge')
  const cli = (...args) => JSON.parse(execFileSync(join(bin, 'playhouse-cli'), args, { env })).result
  const launch = () => _electron.launch({ args: ['.'], env: { ...env, PLAYHOUSE_ELECTRON_PROFILE: root } })
  let app = await launch()
  app.on('console', msg => console.log(msg.text().slice(0, 240)))
  let pid
  try {
    const first = await app.firstWindow()
    first.on('pageerror', console.error)
    await first.getByRole('status').filter({ hasText: /^$/ }).waitFor({ state: 'attached', timeout: 10000 })
    assert.equal(await first.evaluate(() => typeof window.require), 'undefined')
    const prefs = await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].webContents.getLastWebPreferences())
    assert.ok(prefs.sandbox && prefs.contextIsolation && !prefs.nodeIntegration)
    assert.deepEqual(cli('task', 'list').tasks, [])
    pid = cli('status').processID
    assert.ok(existsSync(socket))
    const next = app.waitForEvent('window')
    await app.evaluate(({ Menu }) => Menu.getApplicationMenu().getMenuItemById('new-window').click())
    const second = await next
    const create = title => cli('task', 'create', '--title', title, '--prompt', title)
    const card = page => page.getByRole('button', { name, exact: true })
    const title = 'Worktree profile'
    const draft = 'Keep this draft after restart.'
    await first.getByRole('button', { name: /New Task/ }).click()
    await first.getByLabel('Title').fill(title)
    await first.getByLabel('Prompt').fill(draft)
    await first.getByText('Save to Backlog').click()
    await second.getByText(title).waitFor({ timeout: 6000 })
    assert.equal(cli('task', 'list').tasks.find(t => t.title === title).status, 'Backlog')
    create(name)
    await card(first).click({ timeout: 6000 })
    await card(second).waitFor({ timeout: 6000 })
    assert.equal(await card(second).getAttribute('aria-pressed'), 'false')
    assert.equal(await card(first).getAttribute('aria-pressed'), 'true')
    assert.ok(existsSync(join(request.dataDirectory, 'Playhouse-v3.sqlite')))
    await first.getByText('Close', { exact: true }).click()
    process.kill(pid, 'SIGKILL')
    // No CLI call here: only Electron may have relaunched the daemon.
    await first.waitForFunction(async () => {
      try { return (await window.playhouse.tasks()).length === 2 }
      catch { return false }
    }, null, { timeout: 12000, polling: 300 })
    const old = pid
    pid = cli('status').processID
    assert.notEqual(pid, old)
    create('After restart')
    for (const page of [first, second]) await page.getByText('After restart').waitFor({ timeout: 6000 })
    await first.screenshot({ path: name + '.png' })
    await app.close()
    app = await launch()
    const reopened = await app.firstWindow()
    await card(reopened).waitFor({ timeout: 8000 })
    await reopened.getByText(title).click()
    assert.equal(await reopened.locator('#message-composer').inputValue(), draft)
    const paths = readFileSync(join(request.dataDirectory, 'Diagnostics.jsonl'), 'utf8')
      .trim().split('\n').map(line => JSON.parse(line).storePath).filter(Boolean)
    assert.ok(paths.includes(join(request.dataDirectory, 'Playhouse-v3.sqlite')))
    assert.ok(paths.every(path => realpathSync(path).startsWith(request.dataDirectory + '/')))
    console.log('test_worktree_app_profiles_isolate_identity_and_store', name, 'passed')
    assert.deepEqual(cli('task', 'list').tasks.map(t => t.title).sort(),
      [name, title, 'After restart'].sort())
  } finally {
    await app.close()
    if (pid) { try { cli('daemon', 'shutdown') } catch {} }
    rmSync(root, { recursive: true, force: true })
  }
}

await Promise.all(['Alpha', 'Beta'].map(test_worktree_app_profiles_isolate_identity_and_store))

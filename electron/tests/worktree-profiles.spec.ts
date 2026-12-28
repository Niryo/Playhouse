import { _electron } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { copyFileSync, existsSync, mkdirSync, readFileSync, realpathSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import { attachScreenshot, card } from './support/board'
import { captureDirectory, electronRoot, expect, openProfile, repositoryRoot, test, type Playhouse } from './support/playhouse'
import { repositoryFixture } from './support/repositories'

// The Electron part of the native case, migrated from smoke.mjs: two concurrent isolated
// profiles, each with two windows on its own real store; then the primary and linked source
// checkouts' identities as Electron's development launcher (dev-bin.mjs, profile.mjs) resolves
// them, and the launcher ignoring another profile's inherited environment.
async function isolatedProfile(playhouse: Playhouse, name: string) {
  let app = await playhouse.launch()
  const first = await app.firstWindow()
  first.on('pageerror', error => console.error(name, error))
  await first.getByRole('status').filter({ hasText: /^$/ }).waitFor({ state: 'attached', timeout: 10_000 })
  expect(await first.evaluate(() => typeof (window as unknown as { require?: unknown }).require)).toBe('undefined')
  const prefs = await app.evaluate(({ BrowserWindow }) =>
    // getLastWebPreferences is public at runtime but missing from Electron's typings.
    (BrowserWindow.getAllWindows()[0].webContents as unknown as { getLastWebPreferences(): Electron.WebPreferences })
      .getLastWebPreferences())
  expect(prefs?.sandbox && prefs?.contextIsolation && !prefs?.nodeIntegration).toBe(true)
  expect(playhouse.tasks()).toEqual([])
  // The bridge belongs to this profile's own identity, and its log file and managed worktree
  // root sit inside its data directory.
  expect(playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME).toBe(playhouse.electronID + '.bridge')
  expect(playhouse.worktreeDirectory.startsWith(playhouse.dataDirectory + '/')).toBe(true)
  expect(playhouse.env.PLAYHOUSE_E2E_WORKTREE_DIRECTORY).toBe(playhouse.worktreeDirectory)
  let pid = playhouse.cli<{ processID: number }>('status').processID
  expect(existsSync(playhouse.socket)).toBe(true)
  const next = app.waitForEvent('window')
  await app.evaluate(({ Menu }) => Menu.getApplicationMenu()!.getMenuItemById('new-window')!.click())
  const second = await next
  const create = (title: string) => playhouse.cli('task', 'create', '--title', title, '--prompt', title)
  const card = (page: typeof first) => page.getByRole('button', { name, exact: true })
  // New Task opens the new pending task; Back saves its composer draft as the task's unsent prompt.
  // saveNewTaskPromptAndReturnToBoard("Worktree profile", …): the task is named first, so Back
  // doesn't start naming the Untitled task from its draft (task draft-title).
  const title = 'Worktree profile'
  const draft = 'Keep this draft after restart.'
  await first.getByRole('button', { name: /New Task/ }).click()
  await expect(first.getByTestId('empty-conversation'), 'New Task opens the new task.').toBeVisible({ timeout: 10_000 })
  const untitled = playhouse.tasks().find(task => task.title === 'Untitled task')
  expect(untitled, 'New Task creates an Untitled task.').toBeTruthy()
  playhouse.cli('task', 'rename', untitled!.id, '--title', title)
  await first.getByTestId('message-composer').fill(draft)
  await expect.poll(() => playhouse.cli('task', 'get', untitled!.id).savedPrompt, { timeout: 10_000, message: 'The draft saves as it is typed.' }).toBe(draft)
  await first.getByTestId('back-to-board-button').click()
  await second.getByText(title).waitFor({ timeout: 6000 })
  expect(playhouse.tasks().find(task => task.title === title)?.status).toBe('Backlog')
  create(name)
  await card(first).click({ timeout: 6000 })
  await card(second).waitFor({ timeout: 6000 })
  // Each window navigates on its own: the first shows the task, the second still shows the board.
  await expect(second.getByTestId('back-to-board-button')).toBeHidden()
  await expect(first.getByTestId('conversation-title')).toHaveText(name)
  expect(existsSync(join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'))).toBe(true)
  await first.getByTestId('back-to-board-button').click()
  process.kill(pid, 'SIGKILL')
  // No CLI call here: only Electron may have relaunched the daemon.
  await first.waitForFunction(async () => {
    try { return (await window.playhouse.tasks()).length === 2 }
    catch { return false }
  }, null, { timeout: 12_000, polling: 300 })
  const old = pid
  pid = playhouse.cli<{ processID: number }>('status').processID
  expect(pid).not.toBe(old)
  create('After restart')
  for (const page of [first, second]) await page.getByText('After restart').waitFor({ timeout: 6000 })
  await first.screenshot({ path: join(captureDirectory('test_worktree_app_profiles_isolate_identity_and_store'), `${name}.png`) })
  await app.close()
  app = await playhouse.launch()
  const reopened = await app.firstWindow()
  await card(reopened).waitFor({ timeout: 8000 })
  // The whole card is one button, as natively; its title passes the click to it.
  await reopened.getByRole('button', { name: title, exact: true }).click()
  // A saved conversation (the draft) remains visible after an app restart.
  expect(await reopened.getByTestId('message-composer').textContent()).toBe(draft)
  const paths = readFileSync(join(playhouse.dataDirectory, 'Diagnostics.jsonl'), 'utf8')
    .trim().split('\n').map(line => JSON.parse(line).storePath).filter(Boolean)
  expect(paths).toContain(join(playhouse.dataDirectory, 'Playhouse-v3.sqlite'))
  expect(paths.every((path: string) => realpathSync(path).startsWith(playhouse.dataDirectory + '/'))).toBe(true)
  expect(existsSync(join(playhouse.dataDirectory, 'Diagnostics.jsonl'))).toBe(true)
  // The identity is stable: resolving the same profile again gives the same bridge and store.
  const { profile } = await import('../profile.mjs')
  const again = profile(playhouse.root, false, undefined, { PLAYHOUSE_ELECTRON_ID: playhouse.electronID })
  expect([again.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, again.socket, again.request.dataDirectory])
    .toEqual([playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, playhouse.socket, playhouse.dataDirectory])
  expect(playhouse.tasks().map(task => task.title).sort()).toEqual([name, title, 'After restart'].sort())
}

/** scripts/app-profile.sh's profile of a source checkout, the identity dev-bin.mjs builds on. */
function appProfile(checkout: string): Record<string, string> {
  const result = spawnSync('bash', [join(repositoryRoot, 'scripts/app-profile.sh'), checkout], { encoding: 'utf8' })
  expect(result.status, `Failed to resolve the worktree app profile: ${result.stdout}${result.stderr}`).toBe(0)
  return JSON.parse(result.stdout)
}

/**
 * dev-bin.mjs's development() run from a source checkout's electron folder, as `pnpm start` runs
 * it there: the DEBUG test identity it gives `root` and the build folder it copies the CLI and
 * daemon into. It reads the checkout's identity through `../scripts/app-profile.sh`, so the
 * checkout gets a copy of the script beside an electron folder.
 */
function developmentIn(checkout: string, root: string): { PLAYHOUSE_BIN: string; PLAYHOUSE_ELECTRON_ID: string } {
  mkdirSync(join(checkout, 'scripts'), { recursive: true })
  mkdirSync(join(checkout, 'electron'), { recursive: true })
  copyFileSync(join(repositoryRoot, 'scripts/app-profile.sh'), join(checkout, 'scripts/app-profile.sh'))
  const script = 'const { development } = await import(process.argv[1]); console.log(JSON.stringify(development(process.argv[2])))'
  const result = spawnSync(process.execPath, ['--input-type=module', '-e', script, join(electronRoot, 'dev-bin.mjs'), root],
    { cwd: join(checkout, 'electron'), encoding: 'utf8', env: process.env, timeout: 60_000 })
  expect(result.status, `development() failed in ${checkout}: ${result.stdout}${result.stderr}`).toBe(0)
  return JSON.parse(result.stdout.trim().split('\n').pop()!)
}

/** A piece of scripts/app-profile.sh run for a checkout, with these variables inherited (or absent) in its environment. */
function profileScript(checkout: string, script: string, inherited: Record<string, string | undefined>) {
  const env: NodeJS.ProcessEnv = { ...process.env }
  for (const [name, value] of Object.entries(inherited)) {
    if (value === undefined) delete env[name]
    else env[name] = value
  }
  const result = spawnSync('/bin/bash', ['-c', `source "$1"; playhouse_load_app_profile "$2"; ${script}`, 'launch-check',
    join(repositoryRoot, 'scripts/app-profile.sh'), checkout], { encoding: 'utf8', env })
  return { status: result.status, output: result.stdout, error: result.stderr }
}

/** The native app's launcher (scripts/run.sh): the data directory it launches with, the bridge overrides it drops, and when it stops the running app. */
function runScriptLaunchRules(playhouse: Playhouse, primary: Record<string, string>, linked: Record<string, string>, checkouts: { primary: string; linked: string }) {
  const launchDirectory = (checkout: string, inherited?: string) =>
    profileScript(checkout, 'playhouse_resolve_launch_data_directory', { PLAYHOUSE_DATA_DIRECTORY: inherited })
  const worktrees = dirname(linked.dataDirectory)
  const accepted: [string, string, string | undefined, boolean][] = [
    [checkouts.linked, linked.dataDirectory, undefined, false],
    [checkouts.linked, linked.dataDirectory, linked.dataDirectory, false],
    [checkouts.linked, linked.dataDirectory, primary.dataDirectory, true],
    [checkouts.linked, linked.dataDirectory, primary.dataDirectory + '/', true],
    [checkouts.linked, linked.dataDirectory, join(worktrees, 'w0123456789abcdef'), true],
    [checkouts.primary, primary.dataDirectory, linked.dataDirectory, true]
  ]
  for (const [checkout, expected, inherited, ignored] of accepted) {
    const result = launchDirectory(checkout, inherited)
    expect(result.status, result.error).toBe(0)
    expect(result.output.trim(), `Inherited ${inherited ?? 'nil'}`).toBe(expected)
    expect(result.error.includes('inherited from another Playhouse app'), result.error).toBe(ignored)
  }
  for (const [checkout, inherited] of [
    [checkouts.linked, playhouse.dataDirectory], [checkouts.linked, join(worktrees, 'not-a-profile')], [checkouts.primary, playhouse.dataDirectory]
  ]) {
    const result = launchDirectory(checkout, inherited)
    expect(result.status, result.output).toBe(2)
    expect(result.output).toBe('')
    expect(result.error).toContain('PLAYHOUSE_DATA_DIRECTORY points elsewhere')
  }
  // `open -n` hands the app run.sh's whole environment, so run.sh drops a bridge daemon override
  // inherited from another Playhouse app.
  const ownBridge = linked.bridgeID
  const bridgeCases: [string | undefined, string | undefined, string, boolean][] = [
    [primary.bridgeID, '/tmp/parent-bridge.sock', '|', true],
    [undefined, '/tmp/parent-bridge.sock', '|', true],
    [ownBridge, '/tmp/own-bridge.sock', `${ownBridge}|/tmp/own-bridge.sock`, false],
    [undefined, undefined, '|', false]
  ]
  for (const [service, socket, expected, ignored] of bridgeCases) {
    const result = profileScript(checkouts.linked,
      'playhouse_clear_inherited_bridge_overrides; printf "%s|%s" "${PLAYHOUSE_BRIDGE_SERVICE_NAME:-}" "${PLAYHOUSE_BRIDGE_SOCKET_PATH:-}"',
      { PLAYHOUSE_BRIDGE_SERVICE_NAME: service, PLAYHOUSE_BRIDGE_SOCKET_PATH: socket })
    expect(result.status, result.error).toBe(0)
    expect(result.output, `Inherited ${service ?? 'nil'} / ${socket ?? 'nil'}`).toBe(expected)
    expect(result.error.includes('inherited from another Playhouse app'), result.error).toBe(ignored)
  }
  const runScript = readFileSync(join(repositoryRoot, 'scripts/run.sh'), 'utf8')
  const relaunchStop = 'terminate_running_playhouse "now that the new build is ready"'
  expect(runScript, 'run.sh must clear inherited bridge overrides right before it opens the app.').toContain('playhouse_clear_inherited_bridge_overrides\nopen -n')
  expect(runScript, 'run.sh must stop a daemon started from the previous build right before it opens the app.')
    .toContain(`${relaunchStop}\nplayhouse_clear_inherited_bridge_overrides\nopen -n`)
  const buildIndex = runScript.indexOf('xcodebuild build')
  expect(buildIndex).toBeGreaterThanOrEqual(0)
  expect(buildIndex, "run.sh must stop the previous build's processes after xcodebuild finishes.").toBeLessThan(runScript.indexOf(relaunchStop))
  expect(runScript.split('\nterminate_running_playhouse ').length - 1,
    'run.sh must keep the running app open during the build and stop it only once, after the build.').toBe(1)
}

/**
 * The primary and linked source worktrees resolve to stable, distinct identities (app-profile.sh,
 * which dev-bin.mjs reads), and Electron's development launcher gives each checkout's profiles
 * DEBUG identities under that checkout's own, with their own build folders, bridges, stores, logs
 * and managed worktree roots. The launcher's counterpart of run.sh's inherited-environment rules
 * is profile.mjs: it always replaces an inherited PLAYHOUSE_DATA_DIRECTORY, bridge service or
 * socket with the profile's own; only a packaged test build keeps the service it is given.
 */
async function sourceWorktreeProfiles(playhouse: Playhouse, other: Playhouse) {
  const fixture = repositoryFixture(playhouse)
  const primary = appProfile(fixture.primary)
  const linked = appProfile(fixture.existingWorktree)
  expect(primary.bundleID).toBe('com.playhouse.app')
  expect(primary.kind).toBe('primary')
  expect(linked.kind).toBe('linked')
  expect(appProfile(fixture.existingWorktree), "A linked worktree's profile is stable.").toEqual(linked)
  for (const key of ['bundleID', 'bridgeID', 'derivedData', 'dataDirectory', 'logFile', 'worktreeRoot']) {
    expect(primary[key], `Separate source worktrees must isolate ${key}.`).not.toBe(linked[key])
  }
  for (const resolved of [primary, linked]) {
    expect(resolved.worktreeRoot, "Task worktrees must live inside the profile's data directory.").toBe(join(resolved.dataDirectory, 'task-worktrees'))
    expect(resolved.logFile, "Diagnostics must live inside the profile's data directory.").toBe(join(resolved.dataDirectory, 'Diagnostics.jsonl'))
  }
  expect(linked.bridgeID).toBe(linked.bundleID + '.bridge')
  if (process.platform === 'darwin') {
    expect(linked.dataDirectory).toBe(join(homedir(), 'Library/Application Support/Playhouse/Worktrees', linked.key))
    // The launched test app uses the actual source checkout's identity, not a repository fixture's.
    expect(playhouse.electronID.startsWith(appProfile(repositoryRoot).bundleID + '.e2e.'),
      "The test app must use the actual source checkout's identity.").toBe(true)
  }
  for (const resolved of [primary, linked]) {
    expect(playhouse.dataDirectory, "A test profile never opens a source worktree's own store.").not.toBe(resolved.dataDirectory)
  }
  // The window's log names only its isolated store, never the primary's.
  const logged = readFileSync(join(playhouse.dataDirectory, 'Diagnostics.jsonl'), 'utf8').trim().split('\n')
    .map(line => JSON.parse(line).storePath).filter((path): path is string => typeof path === 'string')
  expect(logged.some(path => path.startsWith(primary.dataDirectory + '/') || path === primary.dataDirectory),
    "The test app's log must not route to the primary store.").toBe(false)

  const { profile } = await import('../profile.mjs')
  if (process.platform === 'darwin') {
    runScriptLaunchRules(playhouse, primary, linked, { primary: fixture.primary, linked: fixture.existingWorktree })
    // Electron's development launcher, run from each checkout: identities under the checkout's own.
    const launchRoot = (name: string) => {
      const root = join(playhouse.root, 'launchers', name)
      mkdirSync(root, { recursive: true })
      return realpathSync(root)
    }
    const fromPrimary = developmentIn(fixture.primary, launchRoot('primary'))
    const fromLinked = developmentIn(fixture.existingWorktree, launchRoot('linked'))
    expect(fromPrimary.PLAYHOUSE_ELECTRON_ID.startsWith(primary.bundleID + '.e2e.electron-'), fromPrimary.PLAYHOUSE_ELECTRON_ID).toBe(true)
    expect(fromLinked.PLAYHOUSE_ELECTRON_ID.startsWith(linked.bundleID + '.e2e.electron-'), fromLinked.PLAYHOUSE_ELECTRON_ID).toBe(true)
    expect(fromPrimary.PLAYHOUSE_ELECTRON_ID, 'Separate source worktrees must isolate the app identity.').not.toBe(fromLinked.PLAYHOUSE_ELECTRON_ID)
    expect(developmentIn(fixture.existingWorktree, launchRoot('linked')).PLAYHOUSE_ELECTRON_ID, 'The development identity is stable.').toBe(fromLinked.PLAYHOUSE_ELECTRON_ID)
    expect(fromPrimary.PLAYHOUSE_BIN, 'Separate source worktrees must isolate their build paths.').not.toBe(fromLinked.PLAYHOUSE_BIN)
    expect(fromPrimary.PLAYHOUSE_BIN.startsWith(launchRoot('primary') + '/')).toBe(true)
    expect(fromLinked.PLAYHOUSE_BIN.startsWith(launchRoot('linked') + '/')).toBe(true)
    const resolvedPrimary = profile(launchRoot('primary'), false, undefined, { PLAYHOUSE_ELECTRON_ID: fromPrimary.PLAYHOUSE_ELECTRON_ID })
    const resolvedLinked = profile(launchRoot('linked'), false, undefined, { PLAYHOUSE_ELECTRON_ID: fromLinked.PLAYHOUSE_ELECTRON_ID })
    for (const [resolved, id] of [[resolvedPrimary, fromPrimary.PLAYHOUSE_ELECTRON_ID], [resolvedLinked, fromLinked.PLAYHOUSE_ELECTRON_ID]] as const) {
      expect(resolved.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, "The bridge belongs to the launcher's own identity.").toBe(id + '.bridge')
      expect(resolved.request.worktreeDirectory, "Task worktrees must live inside the profile's data directory.").toBe(join(resolved.request.dataDirectory, 'task-worktrees'))
    }
    for (const key of ['dataDirectory', 'defaultsSuite', 'worktreeDirectory'] as const) {
      expect(resolvedPrimary.request[key], `Separate source worktrees must isolate ${key}.`).not.toBe(resolvedLinked.request[key])
    }
    expect(resolvedPrimary.socket).not.toBe(resolvedLinked.socket)
  }

  // run.sh's inherited-environment rules, as Electron's launcher applies them: an inherited data
  // directory (another profile's, with or without a trailing slash, or any other folder) and an
  // inherited bridge service or socket give way to the profile's own.
  const own = (overrides: Record<string, string | undefined>, testBuild = false) =>
    profile(playhouse.root, false, undefined, { PLAYHOUSE_ELECTRON_ID: playhouse.electronID, ...overrides }, { testBuild })
  const ownService = playhouse.electronID + '.bridge'
  for (const inherited of [undefined, playhouse.dataDirectory, other.dataDirectory, other.dataDirectory + '/', primary.dataDirectory, linked.dataDirectory, join(homedir(), 'not-a-profile')]) {
    expect(own({ PLAYHOUSE_DATA_DIRECTORY: inherited }).env.PLAYHOUSE_DATA_DIRECTORY, `Inherited ${inherited ?? 'nil'}`).toBe(playhouse.dataDirectory)
  }
  const otherService = other.env.PLAYHOUSE_BRIDGE_SERVICE_NAME!
  const bridgeCases: [string | undefined, string | undefined][] = [
    [otherService, other.socket], [undefined, '/tmp/parent-bridge.sock'], [ownService, playhouse.socket], [undefined, undefined]
  ]
  for (const [service, socket] of bridgeCases) {
    const resolved = own({ PLAYHOUSE_BRIDGE_SERVICE_NAME: service, PLAYHOUSE_BRIDGE_SOCKET_PATH: socket })
    expect([resolved.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, resolved.socket], `Inherited ${service ?? 'nil'} / ${socket ?? 'nil'}`)
      .toEqual([ownService, playhouse.socket])
  }
  // Only a packaged test build keeps the bridge it is given: the update installer reopens it there.
  const reopened = own({ PLAYHOUSE_BRIDGE_SERVICE_NAME: otherService, PLAYHOUSE_BRIDGE_SOCKET_PATH: other.socket }, true)
  expect([reopened.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, reopened.socket]).toEqual([otherService, other.socket])
}

/**
 * The real launcher with another profile's environment inherited (as an agent session started by
 * another Playhouse app passes it on): the window still opens on its own store and bridge.
 */
async function launchIgnoresInheritedProfile(playhouse: Playhouse, other: Playhouse) {
  // One app per profile (its single-instance lock): the profile's open window quits first.
  for (const open of playhouse.apps.splice(0)) await open.close()
  const app = await _electron.launch({
    args: ['.'], cwd: electronRoot, env: {
      ...playhouse.env, PLAYHOUSE_ELECTRON_PROFILE: playhouse.root,
      PLAYHOUSE_DATA_DIRECTORY: other.dataDirectory,
      PLAYHOUSE_BRIDGE_SERVICE_NAME: other.env.PLAYHOUSE_BRIDGE_SERVICE_NAME!,
      PLAYHOUSE_BRIDGE_SOCKET_PATH: other.socket,
      PLAYHOUSE_E2E_SKIP_LAUNCH_FOLDER_PROMPT: '1'
    } as Record<string, string>
  })
  playhouse.apps.push(app)
  const page = await app.firstWindow()
  page.on('pageerror', error => console.error('inherited', error))
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 20_000 })
  await expect(card(page, 'Alpha'), "The window opens on its own profile's board.").toBeVisible({ timeout: 10_000 })
  await expect(card(page, 'Beta'), "The window never shows the inherited profile's tasks.").toHaveCount(0)
  playhouse.cli('task', 'create', '--title', 'Own bridge', '--prompt', 'Own bridge')
  await expect(card(page, 'Own bridge'), "The window follows its own profile's daemon.").toBeVisible({ timeout: 10_000 })
  expect(other.tasks().map(task => task.title), "The inherited profile's store is untouched.").not.toContain('Own bridge')
  expect(other.tasks().map(task => task.title), "The other profile's daemon keeps serving its own board.").toContain('Beta')
  expect(other.diagnostics().some(event => typeof event.storePath === 'string' && event.storePath.includes(playhouse.stored(playhouse.root))),
    "The inherited profile's daemon never opens this profile's store.").toBe(false)
  await attachScreenshot(page, 'test_worktree_app_profiles_isolate_identity_and_store', 'launch-ignores-inherited-profile')
  await app.close()
  playhouse.apps.splice(playhouse.apps.indexOf(app), 1)
}

// case-contract: test_worktree_app_profiles_isolate_identity_and_store | The primary and linked source worktrees resolve to stable, distinct app and XPC identities, build paths, data stores, logs, and managed worktree roots, with each log file and worktree root inside its data directory. The run.sh launch resolver replaces a PLAYHOUSE_DATA_DIRECTORY inherited from another Playhouse app's profile directory with the launching worktree's own and rejects any other foreign data directory, and run.sh drops PLAYHOUSE_BRIDGE_SERVICE_NAME and PLAYHOUSE_BRIDGE_SOCKET_PATH inherited from another Playhouse app, saying so, while keeping the launching worktree's own bridge. run.sh keeps this worktree's running app open during its build and stops this worktree's app and bridge daemon only once, after the build and right before it opens the app, so a daemon started from the previous build during the build cannot serve the new app. A saved conversation remains visible after an app restart.
test('test_worktree_app_profiles_isolate_identity_and_store', async () => {
  test.setTimeout(300_000)
  const profiles = await Promise.all([openProfile(), openProfile()])
  try {
    // Two profiles run at once with distinct identities, sockets and stores.
    expect(new Set(profiles.map(profile => profile.env.PLAYHOUSE_BRIDGE_SERVICE_NAME)).size).toBe(2)
    expect(new Set(profiles.map(profile => profile.socket)).size).toBe(2)
    expect(new Set(profiles.map(profile => profile.dataDirectory)).size).toBe(2)
    await Promise.all(profiles.map((profile, index) => isolatedProfile(profile, ['Alpha', 'Beta'][index])))
    await sourceWorktreeProfiles(profiles[0], profiles[1])
    await launchIgnoresInheritedProfile(profiles[0], profiles[1])
  } finally {
    await Promise.all(profiles.map(profile => profile.close()))
  }
})

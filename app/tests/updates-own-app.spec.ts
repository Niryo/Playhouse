import type { Page } from '@playwright/test'
import { spawn, spawnSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { connect, type Socket } from 'node:net'
import { join } from 'node:path'
import { attachElementScreenshot, attachScreenshot } from './support/board'
import { settingsPage } from './support/settings'
import { openSettingsFromMenuBar, processListeningOn, onScreenWindowCount } from './support/d-native-steps'
import { captureDirectory, expect, fixtureTaskPrompt, test as base, type Playhouse } from './support/playhouse'
import { agentIsAlive, agentManifests, processRunning, touch } from './support/transcript-resume'
import { bundleVersion, cliOf, installedCLIVersion, restartServiceEnvironment, runningUpdateStatus, UpdateFixtures } from './support/updates'
import { captureScreen, movePointer, systemUI } from './support/screen'

/**
 * Updates that replace the app the window runs from (PlayhouseUITests+Cases33): the window is an
 * installed 0.1.0 copy of the packaged Electron test build on a private bridge service, with no
 * test target, so the installer stops that copy's own daemon, asks the app to quit (the
 * com.playhouse.app.update.quit notification main listens for), swaps the bundle and reopens the
 * new version on the same data folder and service. The test attaches to each copy over the
 * debugging port its environment names, which the installer passes on to the copy it reopens.
 */

const test = base.extend<{ updates: UpdateFixtures }>({
  updates: async ({ playhouse }, use) => {
    const updates = new UpdateFixtures(playhouse)
    try { await use(updates) } finally { await updates.close() }
  }
})

// These cases install macOS .app bundles, so playwright.config.ts runs them only on macOS. On Linux
// each has an installed-package port on the .deb: scripts/test-linux-electron-update-docker.sh
// (scripts/linux/electron-installed-cases/).

const pill = (page: Page) => page.getByTestId('update-pill')
/** A path as the installer logs it: macOS's /tmp and /var are /private's, and the app reports either. */
const withoutPrivate = (text: string) => text.replaceAll('/private/', '/')
/** The installer's log (Updates/Updater.log), its paths without /private. */
const installerLog = (playhouse: Playhouse) => withoutPrivate(readFileSync(join(playhouse.dataDirectory, 'Updates/Updater.log'), 'utf8'))
const notice = (page: Page) => page.getByTestId('update-notice')
const notes = 'Faster boards and a new update button.'

/**
 * The private service's live agent of a kind, newest first, as agentManifest(kind:service:) picks it;
 * with `key`, the one for that manifest key (a Codex server is shared per executable, Codex home and
 * store, and the reopened window, which `open` starts without the test's CODEX_HOME, starts its own).
 */
function serviceAgent(playhouse: Playhouse, kind: 'claude' | 'codex', service: string, key?: string) {
  const rank = (entry: { manifest: Record<string, any> }) => [agentIsAlive(entry.manifest.process) ? 1 : 0, Number(entry.manifest.createdAt ?? 0)]
  return agentManifests(playhouse).filter(entry => entry.kind === kind && entry.manifest.serviceName === service && (key === undefined || entry.manifest.keyHash === key))
    .sort((first, second) => { const [a, b] = [rank(first), rank(second)]; return b[0] - a[0] || b[1] - a[1] })[0]
}

/** Starts the installed copy's own CLI and collects its output until it exits. */
function startOwnCLI(playhouse: Playhouse, cli: string, environment: Record<string, string>, ...args: string[]) {
  const child = spawn(cli, args, { env: { ...playhouse.env, ...environment }, stdio: ['ignore', 'pipe', 'pipe'] })
  let stdout = ''
  child.stdout.on('data', chunk => { stdout += chunk })
  const exited = new Promise<number | null>(resolve => child.on('exit', status => resolve(status)))
  return {
    async finish(timeout = 60_000) {
      const status = await Promise.race([exited, new Promise<'timeout'>(resolve => setTimeout(() => resolve('timeout'), timeout))])
      expect(status, `${args.join(' ')} should finish: ${stdout}`).not.toBe('timeout')
      let response: any = {}
      try { response = JSON.parse(stdout.trim().split('\n').pop() ?? '') } catch {}
      return { status, response }
    },
    kill() { if (child.exitCode === null) child.kill() }
  }
}

function ownResult(playhouse: Playhouse, cli: string, environment: Record<string, string>, ...args: string[]): any {
  const { status, response } = cliOf(playhouse, cli, environment, ...args)
  expect(status, `${args.join(' ')}: ${JSON.stringify(response)}`).toBe(0)
  return response.result
}

const CASE_OWN = 'test_update_installs_over_its_own_app_and_daemon'
// case-contract: test_update_installs_over_its_own_app_and_daemon | The installed app's own command-line tool accepts its bundle with verify-bundle and refuses a copy changed after signing. Updating the app a request comes from, with no test target, stops that app's embedded worker on its private service and installs over it, so the app, its command-line tool and the next app process on that service report the new version; an app process another service started from the old bundle reports that it was replaced on disk and is retired by the next request, which starts one from the new bundle (the visible suite's sandboxed runner can't start a daemon itself, so only the headless suite starts one on another service). With the app's window running, the installer asks it to quit, the app quits by itself rather than being stopped, and the installer reopens the new version in the same data folder and bridge service, where it says it was updated and its What's new shows the release's notes, although its launch check found nothing newer and cleared the offer before the installer recorded the result; the headless suite runs no window, so nothing is reopened, and it makes that launch check from the command line before reading the notice.
test('test_update_installs_over_its_own_app_and_daemon', async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  const update = await updates.make()
  const ownCLI = join(update.installedApp, 'Contents/MacOS/playhouse-cli')
  // No test target: the update replaces the app the window runs from.
  const { PLAYHOUSE_E2E_UPDATE_TARGET_APP: _, ...feed } = update.environment
  const environment = { ...feed, ...restartServiceEnvironment(playhouse) }
  try {
    const verified = ownResult(playhouse, ownCLI, {}, 'update', 'verify-bundle', '--bundle', update.installedApp, '--version', '0.1.0')
    expect(verified.version).toBe('0.1.0')
    const altered = join(playhouse.root, 'altered/Playhouse.app')
    expect(spawnSync('ditto', [update.installedApp, altered]).status).toBe(0)
    writeFileSync(join(altered, 'Contents/Resources/added-after-signing.txt'), 'changed')
    const rejected = cliOf(playhouse, ownCLI, {}, 'update', 'verify-bundle', '--bundle', altered)
    expect(rejected.status).toBe(1)
    expect(rejected.response.error?.code).toBe('update_rejected')

    let { page, port } = await updates.launchInstalled(update.installedApp, environment)
    await expect(pill(page), 'The installed 0.1.0 copy should offer 0.2.0.').toBeVisible({ timeout: 30_000 })
    await expect(pill(page)).toHaveAttribute('aria-label', 'Update to 0.2.0')
    await attachScreenshot(page, CASE_OWN, 'installed-0.1.0-copy-offers-0.2.0')
    const before = ownResult(playhouse, ownCLI, environment, 'daemon', 'info')
    expect(before.appVersion).toBe('0.1.0')
    expect(before.replacedOnDisk).toBe(false)
    const daemonBefore = before.processID as number

    await pill(page).click()
    // The installer quits this window, swaps the bundle and opens the new version.
    await expect.poll(() => bundleVersion(update.installedApp), { timeout: 90_000, message: 'The bundle should be replaced.' }).toBe('0.2.0')
    let record: Record<string, any> = {}
    await expect.poll(() => Object.keys(record = runningUpdateStatus(playhouse, environment, ownCLI)?.lastInstall ?? {}).length > 0, {
      timeout: 90_000, message: 'The installer should record its result once the reopened app starts the next daemon.'
    }).toBe(true)
    expect(record.status, JSON.stringify(record)).toBe('installed')
    const log = installerLog(playhouse)
    expect(log).toContain('asking the running app to quit')
    expect(log, 'The app should quit when the installer asks, not be stopped.').not.toContain("didn't quit")
    expect(log).toContain(`stopping the app worker (${daemonBefore})`)
    expect(log).toContain(`opening ${withoutPrivate(update.installedApp)} on bridge service ${environment.PLAYHOUSE_BRIDGE_SERVICE_NAME}`)
    page = await updates.attach(port)
    await expect(notice(page), 'The reopened app should say it was updated.').toBeVisible({ timeout: 60_000 })
    await expect(notice(page)).toHaveAttribute('aria-label', 'Updated to 0.2.0')
    expect(await notice(page).getAttribute('data-accessibility-value')).toBe('installed')
    await expect(page.getByTestId('board-title'), 'The reopened app shows the same board.').toBeVisible()
    await attachScreenshot(page, CASE_OWN, 'reopened-as-0.2.0-after-updating-itself')
    await attachElementScreenshot(notice(page), CASE_OWN, 'reopened-updated-to-0.2.0-notice-close-up')
    // The reopened window's launch check ran before the installer recorded the result and
    // cleared the offer; the notice still opens the release's notes.
    expect(runningUpdateStatus(playhouse, environment, ownCLI)?.available, "The reopened version's launch check cleared the offer.").toBeUndefined()
    await notice(page).click()
    const notesBody = page.getByTestId('update-notes-body')
    await expect(notesBody, "Clicking the notice shows what's new.").toBeVisible({ timeout: 10_000 })
    await expect(page.getByTestId('update-notes-title')).toHaveText("What's new in Playhouse 0.2.0")
    await expect(notesBody, "The reopened app shows the release's notes.").toHaveText(notes)
    await attachScreenshot(page, CASE_OWN, 'reopened-0.2.0-shows-whats-new')
    await attachElementScreenshot(notesBody, CASE_OWN, 'whats-new-notes-close-up')
    await page.keyboard.press('Escape')
    expect(installedCLIVersion(update.installedApp)).toBe('0.2.0')
    expect(processRunning(daemonBefore), 'The installer stops the daemon of the app it replaces.').toBe(false)
    const after = ownResult(playhouse, ownCLI, environment, 'daemon', 'info')
    expect(after.appVersion).toBe('0.2.0')
    expect(after.replacedOnDisk).toBe(false)
    await expectQuits(port)
  } finally {
    await updates.close()
    cliOf(playhouse, ownCLI, environment, 'daemon', 'shutdown')
  }
})

/** terminateAppAndWait: the reopened copy quits when it is asked to. */
async function expectQuits(port: number) {
  const pid = processListeningOn(port)
  process.kill(pid, 'SIGTERM')
  await expect.poll(() => processRunning(pid), { timeout: 15_000, message: 'The reopened app should quit.' }).toBe(false)
}

/** Sends one framed request over a new bridge connection, without the CLI's retries. */
async function rawBridgeResponse(socketPath: string, command: string, timeout = 5_000): Promise<Record<string, any> | undefined> {
  return new Promise(resolve => {
    const socket = connect(socketPath)
    let buffer = Buffer.alloc(0)
    const done = (value?: Record<string, any>) => { socket.destroy(); resolve(value) }
    const timer = setTimeout(() => done(), timeout)
    socket.on('error', () => { clearTimeout(timer); done() })
    socket.on('close', () => { clearTimeout(timer); done() })
    socket.on('connect', () => {
      const payload = Buffer.from(JSON.stringify({ version: 1, id: randomUUID(), command, arguments: {} }))
      const length = Buffer.alloc(4)
      length.writeUInt32BE(payload.length)
      socket.write(Buffer.concat([length, payload]))
    })
    socket.on('data', chunk => {
      buffer = Buffer.concat([buffer, chunk])
      while (buffer.length >= 4) {
        const size = buffer.readUInt32BE(0)
        if (buffer.length < 4 + size) break
        const message = JSON.parse(buffer.subarray(4, 4 + size).toString('utf8'))
        buffer = buffer.subarray(4 + size)
        if (message?.kind === 'response') { clearTimeout(timer); done(message.value) }
      }
    })
  })
}

async function holdConnection(socketPath: string): Promise<Socket | undefined> {
  return new Promise(resolve => {
    const socket = connect(socketPath)
    socket.on('connect', () => resolve(socket))
    socket.on('error', () => resolve(undefined))
  })
}

/**
 * assertDaemonExitRefusesAndHandsOver: while a daemon stops it refuses new requests as exiting
 * rather than dropping them, the CLI and the window send them again to the daemon that follows,
 * and that daemon takes the agent back once.
 */
async function expectAppExitHandsOver(playhouse: Playhouse, updates: UpdateFixtures, page: Page, port: number, environment: Record<string, string>, cli: string,
  provider: 'claude' | 'codex', agent: Record<string, unknown>, key: string | undefined) {
  const socketPath = environment.PLAYHOUSE_BRIDGE_SOCKET_PATH
  const daemon = ownResult(playhouse, cli, environment, 'daemon', 'info').processID as number
  const checkedBefore = runningUpdateStatus(playhouse, environment, cli)?.lastCheckedAt
  const windowState = async () => page.evaluate(async () => JSON.parse(JSON.stringify(await window.playhouse.updates())))
  const windowCheckedBefore = (await windowState()).status?.lastCheckedAt
  // The window is the copy the installer reopened, whose Settings… is in the real menu bar.
  openSettingsFromMenuBar(processListeningOn(port))
  const settingsWindow = () => page.context().pages().find(candidate => candidate.url().endsWith('#settings'))
  await expect.poll(() => settingsWindow() !== undefined, { timeout: 10_000, message: 'Settings did not open.' }).toBe(true)
  let settings = settingsPage(settingsWindow()!)
  await expect(settings, 'Settings did not open.').toBeVisible({ timeout: 10_000 })
  const checkNow = settings.getByTestId('update-check-now-button')
  await expect(checkNow).toBeVisible({ timeout: 10_000 })
  await checkNow.scrollIntoViewIfNeeded()
  const daemonLog = () => existsSync(socketPath + '.log') ? readFileSync(socketPath + '.log', 'utf8') : ''
  const count = (needle: string) => daemonLog().split(needle).length - 1
  const shutdownRequests = () => count('shutdown requested')
  const refusals = (command: string) => count(`refused ${command}: exiting`)
  const socketReleases = () => count('released the socket, exiting')
  const retries = () => count('completed pending manual update.check')
  const previousRetries = retries()
  const windowRefusals = refusals('update.check')
  // An open connection keeps the stopping daemon draining for its full two seconds.
  const holder = await holdConnection(socketPath)
  expect(holder, 'The daemon should accept a connection.').toBeTruthy()
  await page.waitForTimeout(200)
  const requested = shutdownRequests()
  const released = socketReleases()
  const stopper = startOwnCLI(playhouse, cli, environment, 'daemon', 'shutdown')
  await expect.poll(shutdownRequests, { timeout: 20_000, intervals: [50], message: 'The daemon should log the shutdown request.' }).toBeGreaterThan(requested)
  // The window's own request reaches the stopping daemon too: Settings' Check Now. It is followed
  // here before the CLI's status below, which blocks this test until the next daemon.
  await checkNow.click()
  await expect.poll(() => refusals('update.check'), {
    timeout: 1_500, intervals: [50], message: "The window's check reached the stopping daemon and was refused."
  }).toBeGreaterThan(windowRefusals)
  let refusal: Record<string, any> | undefined
  await expect.poll(async () => (refusal = await rawBridgeResponse(socketPath, 'daemon.info', 1_000))?.error?.code, {
    timeout: 1_500, intervals: [50], message: 'A stopping daemon should refuse new requests as exiting.'
  }).toBe('daemon_exiting')
  expect(refusal?.ok).toBe(false)
  expect(refusals('daemon.info'), 'The daemon logs the requests it refuses.').toBeGreaterThanOrEqual(1)
  const next = ownResult(playhouse, cli, environment, 'status').processID as number
  holder?.destroy()
  expect(next, 'The refused request is answered by the next daemon.').not.toBe(daemon)
  await expect.poll(() => processRunning(daemon), { timeout: 25_000, message: 'The stopped daemon exits.' }).toBe(false)
  expect(socketReleases(), 'The stopping daemon gives up its socket before it exits, so callers queued on it are refused rather than dropped.').toBe(released + 1)
  const log = daemonLog()
  expect(log.lastIndexOf('listening at'), 'The next daemon starts only after the stopping daemon has exited.').toBeGreaterThan(log.lastIndexOf('released the socket, exiting'))
  const stopped = await stopper.finish()
  expect(stopped.status).toBe(0)
  expect(stopped.response.ok).toBe(true)
  page = await updates.attach(port)
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 30_000 })
  openSettingsFromMenuBar(processListeningOn(port))
  await expect.poll(() => settingsWindow() !== undefined).toBe(true)
  settings = settingsPage(settingsWindow()!)
  await expect.poll(() => {
    const checked = runningUpdateStatus(playhouse, environment, cli)?.lastCheckedAt
    return checked !== undefined && checked !== checkedBefore
  }, { timeout: 30_000, message: 'The window sends its refused check again, and the next daemon runs it.' }).toBe(true)
  // The window's own state behind Settings → Updates: the retried check's time, no error and
  // nothing on offer.
  await expect.poll(retries).toBe(previousRetries + 1)
  let shown: Record<string, any> = {}
  await expect.poll(async () => {
    shown = await windowState()
    return shown.status?.lastCheckedAt !== undefined && shown.status.lastCheckedAt !== windowCheckedBefore
  }, { timeout: 10_000, message: "The window shows the retried check's answer." }).toBe(true)
  expect(shown.lastError, "The window shows the retried check's answer, not an error.").toBeUndefined()
  expect(shown.status.error).toBeUndefined()
  expect(shown.status.available, 'The retried check found nothing newer than 0.2.0.').toBeUndefined()
  expect(shown.status.phase, 'Settings would read Up to date. for the retried check.').toBe('upToDate')
  await expect(settings.getByTestId('update-settings-summary'), "The window shows the retried check's answer, not an error.")
    .toHaveText(/^Up to date\./, { timeout: 10_000 })
  // The window's backdrop is the system's material, which a page capture leaves out.
  captureScreen(await settings.page().evaluate(() => ({ x: screenX, y: screenY, width: outerWidth, height: outerHeight })),
    join(captureDirectory(`test_update_restart_now_keeps_${provider}_turn_running`), `${provider}-the-windows-check-answered-by-the-next-daemon.png`), 'display')
  await settings.page().evaluate(() => window.close())
  await expect.poll(() => settingsWindow() === undefined, { timeout: 5_000, message: 'Settings closes.' }).toBe(true)
  await expect(page.getByTestId('board-title')).toBeVisible({ timeout: 10_000 })
  expect(serviceAgent(playhouse, provider, environment.PLAYHOUSE_BRIDGE_SERVICE_NAME, key)?.manifest.process, 'The next daemon takes the same agent back.').toEqual(agent)
  expect(agentIsAlive(agent)).toBe(true)
  return page
}

/** What explains a failed restart: the service's daemon log, the installer's log and the agents' manifests. */
async function attachBridgeDiagnostics(playhouse: Playhouse, environment: Record<string, string>, name: string) {
  const read = (path: string) => existsSync(path) ? readFileSync(path, 'utf8') : `(no ${path})`
  const body = [
    '== daemon log', read(environment.PLAYHOUSE_BRIDGE_SOCKET_PATH + '.log'),
    '== installer log', read(join(playhouse.dataDirectory, 'Updates/Updater.log')),
    '== agent manifests', JSON.stringify(agentManifests(playhouse), null, 2)
  ].join('\n')
  await base.info().attach(name, { body, contentType: 'text/plain' })
}

async function expectRestartNowKeepsTurnRunning(playhouse: Playhouse, updates: UpdateFixtures, provider: 'claude' | 'codex') {
  const CASE = `test_update_restart_now_keeps_${provider}_turn_running`
  const executable = provider === 'codex' ? playhouse.codexFixture('reattach') : playhouse.claudeFixture('claude-fixture-reattach')
  for (const marker of ['ready', 'release', 'raise', 'raised']) rmSync(`${executable}.reattach-${marker}`, { force: true })
  playhouse.env[provider === 'codex' ? 'PLAYHOUSE_E2E_CODEX_EXECUTABLE' : 'PLAYHOUSE_E2E_CLAUDE_EXECUTABLE'] = executable
  const update = await updates.make()
  const ownCLI = join(update.installedApp, 'Contents/MacOS/playhouse-cli')
  const { PLAYHOUSE_E2E_UPDATE_TARGET_APP: _, ...feed } = update.environment
  const environment = { ...feed, ...restartServiceEnvironment(playhouse, provider === 'codex' ? { PLAYHOUSE_E2E_CODEX_SERVER_IDLE_SECONDS: '3' } : {}) }
  const service = environment.PLAYHOUSE_BRIDGE_SERVICE_NAME
  try {
    const taskID = playhouse.cli('task', 'create', '--title', `Restart now with ${provider}`, '--prompt', fixtureTaskPrompt,
      '--root', playhouse.repository('primary'), '--provider', provider).id as string
    let { page, port } = await updates.launchInstalled(update.installedApp, environment)
    await expect(pill(page), 'The installed 0.1.0 copy should offer 0.2.0.').toBeVisible({ timeout: 30_000 })
    await expect(pill(page)).toHaveAttribute('aria-label', 'Update to 0.2.0')

    const sender = startOwnCLI(playhouse, ownCLI, environment, 'conversation', 'send', taskID, '--message', 'Keep working through the update.')
    await expect.poll(() => existsSync(executable + '.reattach-ready'), { timeout: 20_000, message: 'The turn should be running.' }).toBe(true)
    await expect.poll(() => (cliOf(playhouse, ownCLI, environment, 'conversation', 'runtime').response.result?.activeThreadIDs ?? []).length > 0, {
      timeout: 15_000, message: 'The turn is active.'
    }).toBe(true)
    const run = serviceAgent(playhouse, provider, service)
    const agent = run?.manifest.process
    const key: string | undefined = run?.manifest.keyHash
    expect(agent).toBeTruthy()
    const before = ownResult(playhouse, ownCLI, environment, 'daemon', 'info')
    expect(before.appVersion).toBe('0.1.0')
    const daemonBefore = before.processID as number

    await pill(page).click()
    await expect.poll(() => pill(page).getAttribute('data-accessibility-value'), { timeout: 60_000, message: 'The downloaded update should wait for the running agent.' }).toBe('waiting')
    await expect(pill(page)).toHaveAttribute('aria-label', 'Restart to update')
    expect(await pill(page).getAttribute('title')).toContain('running agents keep working')
    // Only the system pointer raises AppKit's help tag, a window of its own; page.click leaves that pointer alone.
    const windowPID = processListeningOn(port)
    systemUI('front', windowPID)
    movePointer(4, 4)
    await page.waitForTimeout(1_000)
    const windowsAlone = onScreenWindowCount(windowPID)
    const [origin, pillBox] = [await page.evaluate(() => ({ x: screenX, y: screenY + outerHeight - innerHeight })), (await pill(page).boundingBox())!]
    // As assertNativeHelpText: enter the button, keep moving inside it, rest, and try again from outside.
    let shown = false
    for (let attempt = 0; attempt < 3 && !shown; attempt++) {
      systemUI('front', windowPID)
      movePointer(Math.round(origin.x + pillBox.x + pillBox.width / 2), Math.round(origin.y + pillBox.y + pillBox.height + 60))
      await page.waitForTimeout(1_500)
      for (const across of [0.5, 0.35, 0.65, 0.45, 0.55]) {
        movePointer(Math.round(origin.x + pillBox.x + pillBox.width * across), Math.round(origin.y + pillBox.y + pillBox.height / 2))
        await page.waitForTimeout(150)
      }
      for (let waited = 0; waited < 6_000 && !shown; waited += 250) {
        await page.waitForTimeout(250)
        shown = onScreenWindowCount(windowPID) > windowsAlone
      }
    }
    if (!shown) captureScreen({ x: 0, y: 0, width: 1200, height: 800 }, join(captureDirectory(CASE), 'missing-help-tag.png'))
    expect(shown, 'Resting on the button shows its help tag.').toBe(true)
    await attachScreenshot(page, CASE, `${provider}-restart-to-update-while-the-agent-works`)
    await attachElementScreenshot(pill(page), CASE, `${provider}-restart-to-update-waiting-close-up`)
    await pill(page).click()
    await expect.poll(() => runningUpdateStatus(playhouse, environment, ownCLI)?.phase, { timeout: 20_000, message: 'Restarting now starts the installer.' }).toBe('installing')
    const busy = cliOf(playhouse, ownCLI, environment, 'update', 'install')
    expect(busy.status).toBe(1)
    expect(busy.response.error?.code).toBe('update_busy')
    await expect.poll(() => bundleVersion(update.installedApp), { timeout: 90_000, message: 'The bundle should be replaced.' }).toBe('0.2.0')
    let record: Record<string, any> = {}
    await expect.poll(() => Object.keys(record = runningUpdateStatus(playhouse, environment, ownCLI)?.lastInstall ?? {}).length > 0, {
      timeout: 90_000, message: 'The installer should record its result once the reopened app starts the next daemon.'
    }).toBe(true)
    expect(record.status, JSON.stringify(record)).toBe('installed')
    const log = installerLog(playhouse)
    expect(log).toContain(`stopping the app worker (${daemonBefore})`)
    expect(log).toContain('asking the running app to quit')
    expect(log, 'The app should quit when the installer asks, not be stopped.').not.toContain("didn't quit")
    expect(log).toContain(`opening ${withoutPrivate(update.installedApp)} on bridge service ${service}`)
    expect(processRunning(daemonBefore), 'The installer stops the daemon running the turn.').toBe(false)
    const sent = await sender.finish(60_000)
    expect(sent.status).toBe(69)
    expect(sent.response.error?.code).toBe('service_unavailable')
    expect(agentIsAlive(agent), 'The agent keeps working through the update.').toBe(true)

    page = await updates.attach(port)
    await expect(notice(page), 'The reopened app should say it was updated.').toBeVisible({ timeout: 60_000 })
    await expect(notice(page)).toHaveAttribute('aria-label', 'Updated to 0.2.0')
    expect(installedCLIVersion(update.installedApp)).toBe('0.2.0')
    expect(ownResult(playhouse, ownCLI, environment, 'daemon', 'info').appVersion).toBe('0.2.0')
    expect(serviceAgent(playhouse, provider, service, key)?.manifest.process, 'The new daemon reattaches the same agent process.').toEqual(agent)
    expect(ownResult(playhouse, ownCLI, environment, 'task', 'get', taskID).status).toBe('In Progress')
    await attachScreenshot(page, CASE, `${provider}-reopened-as-0.2.0-with-the-agent-still-working`)
    await attachElementScreenshot(notice(page), CASE, `${provider}-reopened-updated-notice-close-up`)
    page = await expectAppExitHandsOver(playhouse, updates, page, port, environment, ownCLI, provider, agent, key)

    touch(executable + '.reattach-release')
    await expect.poll(() => ownResult(playhouse, ownCLI, environment, 'task', 'get', taskID).status, { timeout: 40_000, message: 'The turn settles through its outcome.' })
      .toBe('Waiting Response')
    expect(String(ownResult(playhouse, ownCLI, environment, 'task', 'get', taskID).statusMessage ?? '')).not.toContain('restarting')
    const joined = ((ownResult(playhouse, ownCLI, environment, 'conversation', 'history', taskID).messages ?? []) as any[])
      .map(message => message.text).filter(text => typeof text === 'string').join('\n')
    expect(joined.split('After restart.').length - 1, joined).toBe(1)
    await attachScreenshot(page, CASE, `${provider}-the-agents-turn-finished-after-the-update`)
    await expectQuits(port)
  } catch (error) {
    await attachBridgeDiagnostics(playhouse, environment, `${provider}-bridge-diagnostics`)
    throw error
  } finally {
    await updates.close()
    cliOf(playhouse, ownCLI, environment, 'daemon', 'shutdown')
    // Every agent the service started, including a server the reopened window started for itself.
    for (const entry of agentManifests(playhouse).filter(entry => entry.manifest.serviceName === service)) {
      const pid = (entry.manifest.process as { pid?: number } | undefined)?.pid
      if (pid && processRunning(pid)) process.kill(pid)
    }
  }
}

// case-contract: test_update_restart_now_keeps_claude_turn_running | Restarting to update while a Claude Code turn is running doesn't wait for it: with the update waiting for the agent, installing now starts the installer, a second install while it runs is refused as busy, and the installer stops the app's own bridge daemon and installs over it; with the window running, the app quits by itself when the installer asks rather than being stopped. The send that was waiting on the stopped daemon fails as unavailable, the Claude Code process keeps running, the next daemon is the new version and reattaches the same run; when that daemon is stopped in turn, it refuses new requests as exiting instead of dropping them and logs each one, gives up its socket before it exits so callers already queued on it are refused rather than dropped, and the daemon that follows starts only once it has exited, the CLI and the window's update check send them again to the daemon that follows (the headless suite runs no window, so only the CLI's are sent), and that daemon takes the same run back; and when the turn finishes its answer is kept once and the task settles through its outcome.
test('test_update_restart_now_keeps_claude_turn_running', { annotation: { type: 'app-focus' } }, async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  await expectRestartNowKeepsTurnRunning(playhouse, updates, 'claude')
})

// case-contract: test_update_restart_now_keeps_codex_turn_running | Restarting to update while a Codex turn is running doesn't wait for it: with the update waiting for the agent, installing now starts the installer, a second install while it runs is refused as busy, and the installer stops the app's own bridge daemon and installs over it; with the window running, the app quits by itself when the installer asks rather than being stopped. The send that was waiting on the stopped daemon fails as unavailable, the shared Codex app-server keeps running, the next daemon is the new version and reconnects to the same server; when that daemon is stopped in turn, it refuses new requests as exiting instead of dropping them and logs each one, gives up its socket before it exits so callers already queued on it are refused rather than dropped, and the daemon that follows starts only once it has exited, the CLI and the window's update check send them again to the daemon that follows (the headless suite runs no window, so only the CLI's are sent), and that daemon takes the same server back; and when the turn finishes its answer is kept once and the task settles through its outcome.
test('test_update_restart_now_keeps_codex_turn_running', { annotation: { type: 'app-focus' } }, async ({ playhouse, updates }) => {
  test.setTimeout(15 * 60_000)
  await expectRestartNowKeepsTurnRunning(playhouse, updates, 'codex')
})

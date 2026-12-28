import { chromium, expect, type Browser, type ElectronApplication, type Page } from '@playwright/test'
import { spawn, spawnSync, type ChildProcess } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { electronRoot, repositoryRoot, type Playhouse } from './playhouse'

/**
 * The update cases' fixtures, as PlayhouseUITests+Cases33 makes them: a packaged test build of the
 * Electron app (electron-builder.cjs with PLAYHOUSE_ELECTRON_TEST_ID), a stable 0.1.0 copy of it
 * "installed" in the test's profile and a signed feed offering 0.2.0 served over HTTP on
 * 127.0.0.1 (scripts/make-update-fixture.py, scripts/serve-update-feed.py). The window under test
 * is the development Electron app, pointed at the installed copy with PLAYHOUSE_E2E_UPDATE_*
 * (main forwards them to the daemon as the native app does); the cases that update the app the
 * window runs from launch the installed copy itself and attach over its debugging port, since
 * the installer quits it and opens the new version, which no test launched.
 */

const builds = join(tmpdir(), 'playhouse-electron-packaged')

function digestTree(hash: ReturnType<typeof createHash>, path: string) {
  const stat = statSync(path)
  if (stat.isDirectory()) {
    for (const name of readdirSync(path).sort()) digestTree(hash, join(path, name))
  } else {
    hash.update(path.slice(electronRoot.length)).update(readFileSync(path))
  }
}

/** This checkout's DEBUG test identity prefix (scripts/app-profile.sh), as dev-bin.mjs reads it. */
function identityPrefix(): string {
  const profile = spawnSync('bash', [join(repositoryRoot, 'scripts/app-profile.sh'), repositoryRoot], { encoding: 'utf8' })
  if (profile.status !== 0) throw Error(`scripts/app-profile.sh failed: ${profile.stderr}`)
  return JSON.parse(profile.stdout).bundleID
}

let packaged: string | undefined
/**
 * The packaged test build of this checkout's Electron app around PLAYHOUSE_BIN's CLI and daemon,
 * built once for its inputs (the built out/ folder, the Swift tools and the builder config) and
 * kept under the temporary folder. Concurrent workers build into their own folder and the first
 * rename wins.
 */
export function packagedTestApp(): string {
  if (packaged) return packaged
  const bin = process.env.PLAYHOUSE_BIN
  if (!bin) throw Error('Set PLAYHOUSE_BIN to the directory with playhouse-cli and playhouse-daemon')
  const identity = identityPrefix() + '.e2e.electron-packaged'
  const hash = createHash('sha256').update(identity).update(process.arch)
  for (const path of ['out', 'electron-builder.cjs', 'package.json']) digestTree(hash, join(electronRoot, path))
  hash.update(readFileSync(join(repositoryRoot, 'scripts/write-scheduler-agent.py')))
  for (const tool of ['playhouse-cli', 'playhouse-daemon']) hash.update(readFileSync(join(bin, tool)))
  const key = hash.digest('hex').slice(0, 16)
  const app = join(builds, key, 'Playhouse Electron.app')
  if (!existsSync(app)) {
    const partial = join(builds, `${key}.${process.pid}`)
    rmSync(partial, { recursive: true, force: true })
    mkdirSync(partial, { recursive: true })
    const result = spawnSync(join(electronRoot, 'node_modules/.bin/electron-builder'),
      ['--config', 'electron-builder.cjs', '--dir', `-c.directories.output=${partial}`], {
        cwd: electronRoot, encoding: 'utf8', timeout: 600_000,
        env: { ...process.env, PLAYHOUSE_ELECTRON_TEST_ID: identity, PLAYHOUSE_VERSION: '0.1.0', CSC_IDENTITY_AUTO_DISCOVERY: 'false' }
      })
    if (result.status !== 0) throw Error(`The packaged test build failed: ${result.stdout}\n${result.stderr}`)
    const built = readdirSync(partial).map(name => join(partial, name, 'Playhouse Electron.app')).find(existsSync)
    if (!built) throw Error(`electron-builder made no app in ${partial}`)
    mkdirSync(join(builds, key), { recursive: true })
    try { renameSync(built, app) } catch (error) { if (!existsSync(app)) throw error }
    rmSync(partial, { recursive: true, force: true })
  }
  packaged = app
  return app
}

export type UpdateFixture = { installedApp: string; feed: string; manifest: string; environment: Record<string, string> }
export type UpdateOptions = {
  tamper?: string; root?: string; servedSeconds?: number; release?: Record<string, string>
  /** The installed and release copies' app identity, such as the window's, whose daemon the installer then stops. */
  bundleIdentifier?: string
}

/** The served feeds and launched apps of one case, stopped when it ends. */
export class UpdateFixtures {
  private readonly servers: ChildProcess[] = []
  private readonly launched: { child?: ChildProcess; browser?: Browser }[] = []
  /** The installed copies' executables, which the installer may have reopened as processes no test started. */
  private readonly executables = new Set<string>()
  constructor(readonly playhouse: Playhouse) {}

  /** makeUpdateFixture: the installed 0.1.0 copy, the served feed and the environment pointing the app at them. */
  async make({ tamper, root = 'update-fixture', servedSeconds = 0, release = {}, bundleIdentifier }: UpdateOptions = {}): Promise<UpdateFixture> {
    const base = await this.serve(join(this.playhouse.root, root, 'feed'), servedSeconds)
    const args = [join(repositoryRoot, 'scripts/make-update-fixture.py'), '--source-app', packagedTestApp(),
      '--root', join(this.playhouse.root, root), '--base-url', base]
    if (tamper) args.push('--tamper', tamper)
    if (bundleIdentifier) args.push('--bundle-identifier', bundleIdentifier)
    for (const [option, value] of Object.entries(release).sort()) args.push(`--${option}`, value)
    const made = spawnSync('python3', args, { encoding: 'utf8', timeout: 600_000, maxBuffer: 16 * 1024 * 1024 })
    expect(made.status, `The update fixture failed: ${made.stderr}`).toBe(0)
    const result = JSON.parse(made.stdout)
    return {
      installedApp: result.installedApp, feed: result.feed, manifest: join(result.feed, result.feedURL.split('/').pop()),
      environment: {
        PLAYHOUSE_E2E_UPDATE_FEED_URL: result.feedURL,
        PLAYHOUSE_E2E_UPDATE_API_URL: result.releaseAPIURL,
        PLAYHOUSE_E2E_UPDATE_PUBLIC_KEY: result.publicKey,
        PLAYHOUSE_E2E_UPDATE_TARGET_APP: result.installedApp
      }
    }
  }

  /** serveUpdateFeed: serves a feed folder on 127.0.0.1 until the case ends; returns its address. */
  private async serve(directory: string, seconds: number): Promise<string> {
    // make-update-fixture.py creates the folder; it refuses a root it didn't make.
    const server = spawn('python3', ['-u', join(repositoryRoot, 'scripts/serve-update-feed.py'), '--directory', directory, '--seconds', String(seconds)],
      { stdio: ['ignore', 'pipe', 'pipe'] })
    this.servers.push(server)
    let errors = ''
    server.stderr!.on('data', chunk => { errors += chunk })
    const port = await new Promise<number>((resolve, reject) => {
      let line = ''
      server.stdout!.on('data', chunk => {
        line += chunk
        if (line.includes('\n')) resolve(JSON.parse(line.split('\n')[0]).port)
      })
      server.on('exit', status => reject(Error(`The feed server didn't start (exit ${status}): ${errors}`)))
    })
    return `http://127.0.0.1:${port}/`
  }

  /**
   * Launches an installed copy (the app a request updates) with a debugging port and attaches to
   * its window; the port stays in the environment, so the copy the installer reopens opens it too.
   */
  async launchInstalled(app: string, environment: Record<string, string>): Promise<{ page: Page; port: number }> {
    // A packaged app always asks for a missing suggestions folder at launch, over the update button.
    // Saved through its own command line, so the daemon it starts is the one the window then uses.
    const saved = cliOf(this.playhouse, join(app, 'Contents/MacOS/playhouse-cli'), environment, 'settings', 'set-parent', this.playhouse.root)
    expect(saved.status, `The suggestions folder is saved: ${JSON.stringify(saved.response)}`).toBe(0)
    const port = await freePort()
    const executable = join(app, 'Contents/MacOS', readdirSync(join(app, 'Contents/MacOS')).find(name => name.startsWith('Playhouse '))!)
    const child = spawn(executable, [], {
      env: { ...this.playhouse.env, PLAYHOUSE_ELECTRON_PROFILE: this.playhouse.root, ...environment, PLAYHOUSE_E2E_REMOTE_DEBUGGING_PORT: String(port) },
      stdio: 'ignore'
    })
    this.launched.push({ child })
    this.executables.add(executable)
    return { page: await this.attach(port), port }
  }

  /** The board window of the app listening on a debugging port, once it answers. */
  async attach(port: number, timeout = 60_000): Promise<Page> {
    const deadline = Date.now() + timeout
    for (;;) {
      try {
        const browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`, { timeout: 5_000 })
        this.launched.push({ browser })
        for (let attempt = 0; attempt < 100; attempt++) {
          const page = browser.contexts().flatMap(context => context.pages()).find(page => !page.url().endsWith('#catalog'))
          if (page) {
            await page.waitForLoadState('domcontentloaded')
            return page
          }
          await new Promise(resolve => setTimeout(resolve, 100))
        }
        await browser.close().catch(() => {})
      } catch (error) {
        if (Date.now() > deadline) throw Error(`No app answered on debugging port ${port}: ${error}`)
      }
      await new Promise(resolve => setTimeout(resolve, 500))
    }
  }

  /** Quits the apps this case launched or attached to and stops its feed servers. */
  async close() {
    for (const { child, browser } of this.launched.splice(0)) {
      await browser?.close().catch(() => {})
      if (child && child.exitCode === null) child.kill()
    }
    for (const executable of this.executables) spawnSync('pkill', ['-f', executable])
    this.executables.clear()
    for (const server of this.servers.splice(0)) if (server.exitCode === null) server.kill()
  }
}

async function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = createServer()
    server.listen(0, '127.0.0.1', () => {
      const address = server.address()
      server.close(() => typeof address === 'object' && address ? resolve(address.port) : reject(Error('No port')))
    })
  })
}

/** The bundle's CFBundleShortVersionString, or undefined when it isn't there. */
export function bundleVersion(app: string): string | undefined {
  const plist = join(app, 'Contents/Info.plist')
  if (!existsSync(plist)) return undefined
  const read = spawnSync('plutil', ['-extract', 'CFBundleShortVersionString', 'raw', '-o', '-', plist], { encoding: 'utf8' })
  return read.status === 0 ? read.stdout.trim() : undefined
}

/** installedCLIVersion: the version the app's own command-line tool reports. */
export function installedCLIVersion(app: string): string | undefined {
  const result = spawnSync(join(app, 'Contents/MacOS/playhouse-cli'), ['version'], { encoding: 'utf8' })
  try { return JSON.parse(result.stdout.trim().split('\n').pop() ?? '').result?.version } catch { return undefined }
}

/** The copies the installer stages and keeps beside the installed app while it works. */
export const stagedCopy = (app: string) => join(dirname(app), '.Playhouse.app.update')
export const previousCopy = (app: string) => join(dirname(app), '.Playhouse.app.previous')

/** update status, read through the profile's CLI with the fixture's environment. */
export function updateStatus(playhouse: Playhouse, environment: Record<string, string> = {}): Record<string, any> {
  return playhouse.cliWith(environment, 'update', 'status')
}

/** runningUpdateStatus: the update status, or undefined while no daemon answers (the installer stopped it). */
export function runningUpdateStatus(playhouse: Playhouse, environment: Record<string, string>, cli = join(playhouse.bin, 'playhouse-cli')): Record<string, any> | undefined {
  const result = spawnSync(cli, ['update', 'status'], { env: { ...playhouse.env, ...environment }, encoding: 'utf8', timeout: 60_000 })
  try { return JSON.parse(result.stdout.trim().split('\n').pop() ?? '').result } catch { return undefined }
}

/** Runs another app's CLI (an installed copy's own) against the profile with extra environment. */
export function cliOf(playhouse: Playhouse, cli: string, environment: Record<string, string>, ...args: string[]): { status: number | null; response: any } {
  const result = spawnSync(cli, args, { env: { ...playhouse.env, ...environment }, encoding: 'utf8', timeout: 60_000 })
  let response: any = {}
  try { response = JSON.parse(result.stdout.trim().split('\n').pop() ?? '') } catch {}
  return { status: result.status, response }
}

/**
 * restartServiceEnvironment: a private bridge service (and its socket, as BridgeContract names
 * it) for an app the case runs from an installed copy, so its daemon is that copy's own.
 */
export function restartServiceEnvironment(playhouse: Playhouse, extra: Record<string, string> = {}): Record<string, string> {
  const service = `${playhouse.env.PLAYHOUSE_BRIDGE_SERVICE_NAME}.restart-${createHash('sha256').update(String(Math.random())).digest('hex').slice(0, 8)}`
  const key = createHash('sha256').update(service).digest('hex').slice(0, 32)
  return { PLAYHOUSE_BRIDGE_SERVICE_NAME: service, PLAYHOUSE_BRIDGE_SOCKET_PATH: `/tmp/playhouse-bridge/${process.getuid!()}/${key}.sock`, ...extra }
}

/** The app menu's Check for Updates… item, from main's menu. */
export async function checkForUpdatesItem(app: ElectronApplication): Promise<{ label: string; enabled: boolean } | undefined> {
  return app.evaluate(({ Menu }) => {
    const item = Menu.getApplicationMenu()?.getMenuItemById('check-for-updates')
    return item ? { label: item.label, enabled: item.enabled } : undefined
  })
}

export async function clickCheckForUpdates(app: ElectronApplication) {
  await app.evaluate(({ Menu }) => Menu.getApplicationMenu()?.getMenuItemById('check-for-updates')?.click())
}

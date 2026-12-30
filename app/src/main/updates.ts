import type { UpdateAction, UpdateInstall, UpdateRelease, UpdateState, UpdateStatus } from '../api'

/**
 * The window's side of updates, as the native UpdateController: the daemon's UpdateManager
 * checks, downloads and starts the installer; this asks it to, follows where it is for every
 * window, and main quits the app when the installer asks so the bundle can be replaced.
 * One controller serves the app, as natively, so a second window adds no second check.
 */

/** How often the app asks the daemon for its scheduled check, which reaches the network at most once a day. */
export const checkInterval = 60 * 60 * 1000
/** How often the app follows an update that is waiting for agents or installing. */
export const followInterval = 2000

/** The bridge's update command, with download progress for update.download. */
export type UpdateCall = (command: string, args?: Record<string, unknown>, progress?: (fraction: number) => void) => Promise<unknown>

const text = (value: unknown) => typeof value === 'string' && value ? value : undefined
const count = (value: unknown) => Number.isInteger(value) && (value as number) >= 0 ? value as number : undefined

/** A date the bridge encodes: an ISO 8601 string, or Foundation's seconds since 2001-01-01. */
export function bridgeDate(value: unknown): string | undefined {
  if (typeof value === 'string' && Number.isFinite(Date.parse(value))) return new Date(value).toISOString()
  if (typeof value === 'number' && Number.isFinite(value)) return new Date((value + 978_307_200) * 1000).toISOString()
  return undefined
}

/** ReleaseInfo.publishedDay: the day it was published in UTC, "November 18, 2026". */
export function publishedDay(publishedAt: unknown): string | undefined {
  const iso = bridgeDate(publishedAt)
  if (!iso) return undefined
  return new Intl.DateTimeFormat('en-US', { month: 'long', day: 'numeric', year: 'numeric', timeZone: 'UTC' }).format(new Date(iso))
}

function release(value: unknown): UpdateRelease | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const version = text(record.version)
  if (!version) return undefined
  return { version, notes: typeof record.notes === 'string' ? record.notes : '', publishedDay: publishedDay(record.publishedAt) }
}

/** The last install's record while its notice is shown (UpdateInstallRecord). */
export function updateInstall(value: unknown): UpdateInstall | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const status = text(record.status), fromVersion = text(record.fromVersion), toVersion = text(record.toVersion)
  if (!status || !fromVersion || !toVersion) return undefined
  return { status, fromVersion, toVersion, message: text(record.message), notes: typeof record.notes === 'string' ? record.notes : undefined }
}

/** The daemon's UpdateStatus, checked. */
export function updateStatus(value: unknown): UpdateStatus {
  const record = (value ?? {}) as Record<string, unknown>
  const phase = text(record.phase)
  if (!phase || typeof record.channel !== 'string' || typeof record.currentVersion !== 'string') throw Error('Invalid update status')
  const progress = typeof record.progress === 'number' && Number.isFinite(record.progress) ? Math.min(1, Math.max(0, record.progress)) : undefined
  return {
    channel: record.channel, currentVersion: record.currentVersion, phase, lastCheckedAt: bridgeDate(record.lastCheckedAt),
    available: release(record.available), progress, activeTurns: count(record.activeTurns), unsentDrafts: count(record.unsentDrafts),
    error: text(record.error)
  }
}

export const updateActions: UpdateAction[] = ['check', 'update', 'restart-now', 'cancel', 'dismiss-notice']

export class Updates {
  private status?: UpdateStatus
  private notice?: UpdateInstall
  private working = false
  private lastError?: string
  private stopped = false
  private wake?: () => void
  private watching = false

  /**
   * `desktop` is the Linux package's (linux-package.ts): what update.launched reports about this
   * app so the package installer can quit and reopen it.
   */
  constructor(
    private readonly call: UpdateCall, private readonly publish: (state: UpdateState) => void,
    private readonly desktop?: { launchedArguments(): Record<string, unknown>; launched(): void }
  ) {}

  /** Waits for the next scheduled check; stop() ends the wait. */
  private sleep(milliseconds: number) {
    return new Promise<void>(resolve => {
      const timer = setTimeout(resolve, milliseconds)
      this.wake = () => { clearTimeout(timer); resolve() }
    })
  }

  /** UpdateController.isRelease: a build that updates itself, from a folder it can replace. */
  get release(): boolean {
    return this.status !== undefined && this.status.phase !== 'development' && this.status.phase !== 'misplaced'
  }

  get state(): UpdateState {
    return { status: this.status, notice: this.notice, working: this.working, lastError: this.lastError, release: this.release }
  }

  private changed() { this.publish(this.state) }

  private get following() { return this.status?.phase === 'waiting' || this.status?.phase === 'installing' }

  /**
   * Reports the launch, then checks at launch (the feed, even within a day) and every hour after
   * (at most once a day on the network); an update waiting for agents or installing is followed.
   */
  async start() {
    await this.reportLaunched()
    let atLaunch = true
    while (!this.stopped) {
      if (this.release) {
        await this.run('update.check', { kind: atLaunch ? 'launch' : 'automatic' }, true)
        atLaunch = false
      }
      // An install the previous version started finishes after this launch, so its result arrives a little later.
      if (this.following) {
        await this.follow()
        continue
      }
      await this.sleep(checkInterval)
    }
  }

  stop() {
    this.stopped = true
    this.wake?.()
  }

  perform(action: UpdateAction): Promise<void> {
    switch (action) {
      case 'check': return this.run('update.check', { kind: 'manual' })
      case 'update': return this.update()
      case 'restart-now': return this.restartNow()
      case 'cancel': return this.cancelDownload()
      case 'dismiss-notice': return this.dismissNotice()
      default: throw Error('Invalid update action')
    }
  }

  /** Rereads the daemon's state after something outside this controller started an install, and follows it. */
  async refresh() {
    await this.run('update.status', {}, true)
    if (this.following) void this.watchInstall()
  }

  /** The notice was opened or dismissed; the daemon stops offering it. */
  private async dismissNotice() {
    this.notice = undefined
    this.changed()
    await this.run('update.dismiss-notice', {}, true)
  }

  /** Stops the download the button started; the release stays offered. */
  private async cancelDownload() {
    try {
      this.status = updateStatus(await this.call('update.cancel'))
      this.changed()
    } catch (error) {
      await this.fail(error)
    }
  }

  /** The button's action: download if needed, then restart into the new version once no agent is running a turn. */
  private async update() {
    if (this.working) return
    this.working = true
    this.lastError = undefined
    this.changed()
    try {
      if (this.status?.phase !== 'ready') {
        try {
          const value = await this.call('update.download', {}, fraction => {
            if (!this.status) return
            this.status = { ...this.status, phase: 'downloading', progress: fraction }
            this.changed()
          })
          this.status = updateStatus(value)
          this.changed()
        } catch (error) {
          if ((error as { code?: string })?.code === 'update_cancelled') {
            await this.run('update.status', {}, true)
          } else {
            await this.fail(error)
          }
          return
        }
      }
      await this.install(true)
    } finally {
      this.working = false
      this.changed()
    }
  }

  /** Restarts into the downloaded version now; running agents keep working and the new version reattaches them. */
  private async restartNow() {
    if (this.working) return
    this.working = true
    this.changed()
    try {
      await this.install(false)
    } finally {
      this.working = false
      this.changed()
    }
  }

  private async install(whenIdle: boolean) {
    try {
      const result = (await this.call('update.install', { whenIdle })) as Record<string, unknown> | undefined
      try { this.status = updateStatus(result?.status) } catch {}
      this.changed()
      void this.watchInstall()
    } catch (error) {
      await this.fail(error)
    }
  }

  /**
   * The daemon installs a waiting update once agents finish, and normally the installer quits
   * this app. When it can't get that far (the download fails its last check) or installs
   * somewhere else, the result arrives while this window is still open.
   */
  private async watchInstall() {
    if (this.watching) return
    this.watching = true
    try {
      while (!this.stopped && this.following) await this.follow()
    } finally {
      this.watching = false
    }
  }

  private async follow() {
    await new Promise(resolve => setTimeout(resolve, followInterval))
    if (this.stopped) return
    if (this.status?.phase === 'waiting') await this.run('update.status', {}, true)
    else await this.reportLaunched()
  }

  private async reportLaunched() {
    try {
      const value = await this.call('update.launched', this.desktop?.launchedArguments() ?? {}) as Record<string, unknown> | undefined
      this.desktop?.launched()
      this.status = updateStatus(value)
      const record = updateInstall(value?.lastInstall)
      if (record) this.notice = record
      this.changed()
    } catch (error) {
      console.warn('update.launched failed:', String(error))
    }
  }

  private async run(command: string, args: Record<string, unknown>, quietly = false) {
    try {
      this.status = updateStatus(await this.call(command, args))
      if (!quietly) this.lastError = undefined
      this.changed()
    } catch (error) {
      if (quietly) console.warn(`${command} failed:`, String(error))
      else await this.fail(error)
    }
  }

  private async fail(error: unknown) {
    this.lastError = error instanceof Error ? error.message : String(error)
    try { this.status = updateStatus(await this.call('update.status')) } catch {}
    this.changed()
  }
}

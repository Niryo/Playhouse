import { execFile } from 'node:child_process'
import { existsSync } from 'node:fs'
import { join } from 'node:path'

/**
 * The Electron package's side of a Linux package update, as the GTK app's LinuxUpdateController
 * does it (electron/README.md, "Packaging and updates"). The daemon's UpdateManager checks and
 * downloads; to install it queues a request beside its state (`pending-package-install.json`), and
 * the desktop app starts the polkit authorization from its own login session through
 * `playhouse-cli update start-pending`, since a daemon a terminal started may not share the
 * session's display and bus. The installer then quits this app (SIGTERM), installs with APT and
 * reopens it with PLAYHOUSE_UPDATE_HEALTH_MARKER, which `update.launched` answers with the
 * version that opened; without that answer it restores the previous package.
 */
export class LinuxPackageDesktop {
  /** How often the app looks for a queued install: one stat, as the GTK loop's once a second. */
  static readonly pendingInterval = 1000
  private timer?: ReturnType<typeof setInterval>
  private starting = false
  private healthMarker = process.env.PLAYHOUSE_UPDATE_HEALTH_MARKER || undefined

  constructor(
    private readonly cli: string,
    private readonly env: NodeJS.ProcessEnv,
    private readonly updatesDirectory: string,
    private readonly changed: () => void
  ) {}

  /**
   * update.launched's arguments: this process, so the installer can quit and reopen it, and on
   * the first report after an install the installer's health marker.
   */
  launchedArguments(): Record<string, unknown> {
    const args: Record<string, unknown> = { desktopProcessID: process.pid }
    if (this.healthMarker) args.healthMarker = this.healthMarker
    return args
  }

  /** The daemon has answered the health marker; later reports don't repeat it. */
  launched() {
    this.healthMarker = undefined
  }

  start() {
    if (this.timer) return
    this.timer = setInterval(() => this.startPending(), LinuxPackageDesktop.pendingInterval)
  }

  stop() {
    if (this.timer) clearInterval(this.timer)
    this.timer = undefined
  }

  private startPending() {
    if (this.starting || !existsSync(join(this.updatesDirectory, 'pending-package-install.json'))) return
    this.starting = true
    execFile(this.cli, ['update', 'start-pending'], { env: this.env, timeout: 20000 }, error => {
      this.starting = false
      if (error) console.warn('update start-pending failed:', String(error))
      this.changed()
    })
  }
}

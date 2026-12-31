/** The installed desktop acknowledges a replacement only after the app opens. */
export class LinuxPackageDesktop {
  private healthMarker = process.env.PLAYHOUSE_UPDATE_HEALTH_MARKER || undefined
  launchedArguments(): Record<string, unknown> {
    return { desktopProcessID: process.pid, healthMarker: this.healthMarker }
  }
  launched() { this.healthMarker = undefined }
}

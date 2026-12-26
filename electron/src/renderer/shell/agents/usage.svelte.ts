/**
 * The window's feed of the daemon's usage store for the Agents info section (AgentUsageModel):
 * the report main read as the app launched, then every report the daemon's usage watch pushes,
 * and the Agents info plugin's enabled and collapsed state. `prepared` is what the board waits
 * for before its first frame (BoardSidebarLaunch): both reads, 1.5 seconds at the most.
 */
import type { AgentsInfoPlugin, AgentUsageReport } from '../../../agents-types'

const launchLimit = 1500

class AgentUsageFeed {
  report = $state<AgentUsageReport | null>(null)
  plugin = $state<AgentsInfoPlugin>()
  private started?: Promise<void>

  /** Starts both reads once and follows the usage watch; resolves when both came, or at the limit. */
  prepared(): Promise<void> {
    this.started ??= this.start()
    return Promise.race([this.started, new Promise<void>(resolve => setTimeout(resolve, launchLimit))])
  }

  private start(): Promise<void> {
    const bridge = window.playhouse
    bridge.onAgentUsage(report => {
      this.report = report
      // A launch read that failed (the daemon was still starting) is tried again with the next report.
      if (!this.plugin) void this.readPlugin().catch(() => {})
    })
    return Promise.all([
      bridge.agentUsage().then(report => { if (report && !this.report) this.report = report }),
      this.readPlugin()
    ]).then(() => {}, error => console.warn(String(error)))
  }

  private readPlugin() {
    return window.playhouse.agentsInfoPlugin().then(plugin => { this.plugin = plugin })
  }

  /** The saved collapsed state once its save succeeded. */
  setCollapsed(collapsed: boolean) {
    if (this.plugin) this.plugin = { ...this.plugin, collapsed }
  }
}

export const agentUsage = new AgentUsageFeed()

import type { Outcome } from '../api'
import type {
  AgentAccountAction, AgentProviderUsage, AgentsInfoPlugin, AgentUsageReport, AgentUsageSnapshot, AgentUsageStatus, AgentUsageWindow
} from '../agents-types'

/**
 * The board sidebar's Agents info section (the built-in AgentsInfoPlugin and the native window's
 * AgentUsageModel): the daemon's `usage.get`, its `usage.subscribe` watch, which pushes every change
 * to the usage store and refreshes both accounts periodically while it is open, `usage.login` and
 * `usage.switch-account`, the CLI's own, and the plugin's `collapsed` state, shared with the native
 * app. What the daemon reports is checked here before a window sees it.
 */

type Request = (command: string, changed: undefined, args: Record<string, unknown>, timeout?: number) => Promise<unknown>
type Stream = (command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void) => { done: Promise<unknown> }

export const agentProviders = ['claude', 'codex', 'opencode'] as const
export const agentsInfoPluginID = 'agents-info'
/** A refresh reads every installed agent's account and usage, each through its CLI. */
const refreshTimeout = 120_000
/** A sign-in or sign-out waits for its CLI (Claude's logout, Codex's app-server). */
const accountTimeout = 120_000

const finite = (value: unknown) => typeof value === 'number' && Number.isFinite(value) ? value : undefined
const short = (value: unknown, maximum = 500) => typeof value === 'string' && value.length <= maximum ? value : undefined

function usageWindow(value: unknown): AgentUsageWindow | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const id = short(record.id, 100), label = short(record.label, 200)
  if (!id || label === undefined) return undefined
  return { id, label, usedPercent: finite(record.usedPercent), resetsAt: finite(record.resetsAt), isReset: record.isReset === true }
}

function snapshot(value: unknown): AgentUsageSnapshot | undefined {
  if (!value || typeof value !== 'object') return undefined
  const record = value as Record<string, unknown>
  const status = ['allowed', 'warning', 'rejected'].includes(record.status as string) ? record.status as AgentUsageStatus : undefined
  const credits = record.credits && typeof record.credits === 'object' ? record.credits as Record<string, unknown> : undefined
  return {
    windows: (Array.isArray(record.windows) ? record.windows : []).slice(0, 20).map(usageWindow)
      .filter((window): window is AgentUsageWindow => window !== undefined),
    status,
    credits: credits && { hasCredits: credits.hasCredits === true, unlimited: credits.unlimited === true, balance: short(credits.balance, 100) },
    updatedAt: finite(record.updatedAt) ?? 0
  }
}

function providerUsage(value: unknown): AgentProviderUsage | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const provider = short(record.provider, 40)
  if (!provider) return undefined
  return {
    provider,
    installed: record.installed !== false,
    loggedIn: typeof record.loggedIn === 'boolean' ? record.loggedIn : undefined,
    account: short(record.account), plan: short(record.plan, 100),
    snapshot: snapshot(record.snapshot),
    loginInProgress: record.loginInProgress === true,
    authError: short(record.authError, 2000)
  }
}

/** The report `usage get` returns and the watch pushes. */
export function agentUsageReport(value: unknown): AgentUsageReport {
  const record = (value ?? {}) as Record<string, unknown>
  if (!Array.isArray(record.providers)) throw Error('Invalid usage report')
  return {
    providers: record.providers.slice(0, 10).map(providerUsage).filter((usage): usage is AgentProviderUsage => usage !== undefined),
    generatedAt: finite(record.generatedAt) ?? 0
  }
}

export function requireAgentProvider(provider: unknown): string {
  if (typeof provider !== 'string' || !(agentProviders as readonly string[]).includes(provider)) throw Error('Invalid provider')
  return provider
}

const delay = (milliseconds: number) => new Promise(resolve => setTimeout(resolve, milliseconds))

export function agentsOperations(request: Request, stream: Stream, ready: () => Promise<unknown>,
  outcome: <T>(operation: () => Promise<T>) => Promise<Outcome<T>>) {
  const read = async (refresh: boolean) => {
    await ready()
    return agentUsageReport(await request('usage.get', undefined, { refresh }, refresh ? refreshTimeout : 15_000))
  }
  return {
    /** The usage store's report; `refresh` reads every agent's account and usage first. */
    agentUsage: read,
    /**
     * Follows the usage store as AgentUsageModel.start does: reads the saved report (a daemon that
     * restarted knows nothing until a read loads it), then follows the watch, which the daemon also
     * refreshes on its interval while it is open, and reconnects with backoff when it drops.
     * `firstRead` hears when the first connection's read is done, so the launch can wait for it.
     */
    async watchAgentUsage(changed: (report: AgentUsageReport) => void, firstRead?: () => void) {
      let wait = 200
      for (;;) {
        const start = Date.now()
        try {
          changed(await read(false))
        } catch (error) {
          console.warn(String(error))
        }
        firstRead?.()
        firstRead = undefined
        try {
          await ready()
          const watch = stream('usage.subscribe', {}, (type, payload) => {
            if (type !== 'usage_state') return
            try { changed(agentUsageReport(payload)) } catch (error) { console.warn(String(error)) }
          })
          await watch.done
        } catch (error) {
          console.warn(String(error))
        }
        if (Date.now() - start > 5000) wait = 200
        await delay(wait)
        wait = Math.min(wait * 2, 5000)
      }
    },
    /** Starts a sign-in, or signs out and starts one (`usage login`, `usage switch-account`). */
    agentAccount(action: AgentAccountAction, provider: string): Promise<Outcome<{ loginURL?: string }>> {
      if (action !== 'login' && action !== 'switch-account') throw Error('Invalid account action')
      const name = requireAgentProvider(provider)
      return outcome(async () => {
        await ready()
        const result = await request(`usage.${action}`, undefined, { provider: name }, accountTimeout) as { loginURL?: unknown }
        return { loginURL: short(result?.loginURL, 4096) }
      })
    },
    async agentsInfoPlugin(): Promise<AgentsInfoPlugin> {
      await ready()
      const result = await request('plugin.state.get', undefined, { pluginID: agentsInfoPluginID }) as { state?: Record<string, unknown>; enabled?: unknown }
      return { enabled: result?.enabled !== false, collapsed: result?.state?.collapsed === true }
    },
    /** Minimizes or expands the section, as its title saves it (`plugin.state.set`). */
    setAgentsInfoCollapsed(collapsed: boolean): Promise<Outcome<unknown>> {
      if (typeof collapsed !== 'boolean') throw Error('Invalid state')
      return outcome(async () => {
        await ready()
        return request('plugin.state.set', undefined, { pluginID: agentsInfoPluginID, key: 'collapsed', value: collapsed })
      })
    }
  }
}

/**
 * What the board sidebar's Agents info section reads from the daemon: `usage get` and the
 * `usage.subscribe` watch's `usage_state` events, as PlayhouseCore encodes AgentUsageReport (times
 * are seconds since 1970), and the built-in `agents-info` plugin's state.
 */

/** One usage window (AgentUsageWindow): `usedPercent` is 0…100. */
export type AgentUsageWindow = { id: string; label: string; usedPercent?: number; resetsAt?: number; isReset: boolean }
export type AgentUsageStatus = 'allowed' | 'warning' | 'rejected'
export type AgentUsageCredits = { hasCredits: boolean; unlimited: boolean; balance?: string }
export type AgentUsageSnapshot = { windows: AgentUsageWindow[]; status?: AgentUsageStatus; credits?: AgentUsageCredits; updatedAt: number }
/** One agent CLI's account and usage (AgentProviderUsage); `loggedIn` is unset until it is read once. */
export type AgentProviderUsage = {
  provider: string; installed: boolean; loggedIn?: boolean; account?: string; plan?: string
  snapshot?: AgentUsageSnapshot; loginInProgress: boolean; authError?: string
}
export type AgentUsageReport = { providers: AgentProviderUsage[]; generatedAt: number }
/** The built-in Agents info plugin: whether it is enabled and its section minimized (its `collapsed` state). */
export type AgentsInfoPlugin = { enabled: boolean; collapsed: boolean }
/** The section's account buttons: Log in, and Switch account (sign out, then in). */
export type AgentAccountAction = 'login' | 'switch-account'

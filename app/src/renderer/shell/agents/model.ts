/**
 * The board sidebar's Agents info section, ported from the built-in AgentsInfoPlugin: what it
 * shows, derived from the usage report at one moment (AgentsInfoModel), and the atom tree that
 * draws it (AgentsInfoSection under PluginSectionSlot's collapsible header): the Agents info
 * title, then a Panel per installed agent, Claude above Codex, with the provider's name, its
 * account and plan on the row beneath (shortened in the middle), the switch-account button, and
 * either Log in, its window rows (label, percent, bar and reset time), credits, limit status and
 * the updated hint, or No data yet; a failed account action's reason sits inside its card.
 */
import type { Task } from '../../../api'
import type { AgentProviderUsage, AgentUsageReport, AgentUsageSnapshot, AgentUsageWindow } from '../../../agents-types'
import type { PluginNode } from '../../atoms/types'
import { TreeBuilder } from '../board/model'

export type AgentsInfoWindow = {
  id: string; label: string
  /** "22%", or "–" when the provider reported no percent. */
  percent: string; percentColor: string
  /** 0…1. */
  fraction: number; barColor: string; reset: string; help: string
}
export type AgentsInfoAgent = {
  provider: string; name: string; icon: string
  /** The account and plan on the row beneath the name. */
  identity?: string; identityHelp?: string
  canSwitch: boolean; signedOut: boolean; loginPending: boolean; hasUsage: boolean
  windows: AgentsInfoWindow[]; credits?: string; status?: { text: string; color: string }; updated?: string
}
export type AgentsInfoModel = { agents: AgentsInfoAgent[]; errors: Record<string, string> }

const order = ['claude', 'codex', 'opencode']
const names: Record<string, string> = { claude: 'Claude', codex: 'Codex', opencode: 'OpenCode' }
const icons: Record<string, string> = { claude: 'sparkle', codex: 'chevron.left.forwardslash.chevron.right', opencode: 'square.dashed.inset.filled' }
export const providerName = (provider: string) => names[provider] ?? provider
/** AgentUsageSnapshot.warningPercent. */
const warningPercent = 80

/** AgentUsageFormat.duration: "2h 14m", "3d 4h", "45m", the two largest units, at least a minute. */
export function duration(seconds: number): string {
  const minutes = Math.max(1, Math.floor(seconds / 60))
  const days = Math.floor(minutes / 1440), hours = Math.floor((minutes % 1440) / 60), mins = minutes % 60
  if (days > 0) return hours > 0 ? `${days}d ${hours}h` : `${days}d`
  if (hours > 0) return mins > 0 ? `${hours}h ${mins}m` : `${hours}h`
  return `${mins}m`
}

/**
 * AgentUsageSnapshot.effective: a window whose reset time has passed reads as reset (empty, no
 * reset time) without asking the provider, and a limit state only those windows held lifts with them.
 */
export function effective(snapshot: AgentUsageSnapshot, now: number): AgentUsageSnapshot {
  const windows = snapshot.windows.map(window => window.resetsAt != null && window.resetsAt <= now
    ? { ...window, usedPercent: 0, resetsAt: undefined, isReset: true } : window)
  const live = windows.filter(window => !window.isReset)
  const worstLive = Math.max(0, ...live.map(window => window.usedPercent ?? 0))
  let status = snapshot.status
  if (live.some(window => (window.usedPercent ?? 0) >= 100)) status = 'rejected'
  else if ((status === 'rejected' || status === 'warning') && windows.some(window => window.isReset)) status = worstLive >= warningPercent ? 'warning' : 'allowed'
  else if (status == null) status = worstLive >= warningPercent ? 'warning' : 'allowed'
  return { ...snapshot, windows, status }
}

const resetDate = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' })

function windowRow(window: AgentUsageWindow, now: number): AgentsInfoWindow {
  const percent = Math.min(100, Math.max(0, window.usedPercent ?? 0))
  const level = percent >= 100 ? 'red' : percent >= warningPercent ? 'orange' : undefined
  const reset = window.isReset ? 'Reset' : window.resetsAt != null ? `Resets in ${duration(window.resetsAt - now)}` : 'Reset time unknown'
  const help = window.resetsAt != null ? `${window.label} resets ${resetDate.format(new Date(window.resetsAt * 1000))}`
    : window.isReset ? `${window.label} window has reset` : window.label
  return {
    id: window.id, label: window.label,
    percent: window.usedPercent == null ? '–' : `${Math.round(percent)}%`, percentColor: level ?? 'primary',
    fraction: percent / 100, barColor: level ?? 'accent', reset, help
  }
}

function creditsText(credits: NonNullable<AgentUsageSnapshot['credits']>): string | undefined {
  if (credits.unlimited) return 'Credits: unlimited'
  if (credits.balance) return `Credits: ${credits.balance}`
  return credits.hasCredits ? 'Credits available' : undefined
}

function agent(usage: AgentProviderUsage, hasRunningTask: boolean, now: number): AgentsInfoAgent {
  const identity = [usage.account, usage.plan].filter((part): part is string => !!part)
  const result: AgentsInfoAgent = {
    provider: usage.provider, name: providerName(usage.provider), icon: icons[usage.provider] ?? 'puzzlepiece.extension',
    identity: identity.length ? identity.join(' ') : undefined, identityHelp: identity.length ? identity.join(' · ') : undefined,
    canSwitch: usage.loggedIn != null, signedOut: usage.loggedIn === false, loginPending: usage.loginInProgress,
    hasUsage: false, windows: []
  }
  const snapshot = usage.snapshot && effective(usage.snapshot, now)
  if (result.signedOut || !snapshot || (!snapshot.windows.length && !snapshot.credits)) return result
  result.hasUsage = true
  result.windows = snapshot.windows.map(window => windowRow(window, now))
  result.credits = snapshot.credits && creditsText(snapshot.credits)
  if (snapshot.status && snapshot.status !== 'allowed') {
    result.status = snapshot.status === 'rejected' ? { text: 'Limit reached', color: 'red' } : { text: 'Near limit', color: 'orange' }
  }
  // Shown when the numbers are not being kept live by a running task.
  const age = now - snapshot.updatedAt
  if (age > 120 && !hasRunningTask) result.updated = `Updated ${duration(age)} ago`
  return result
}

/** Installed agents in display order; none until the first read. */
export function visibleProviders(report: AgentUsageReport | null | undefined): AgentProviderUsage[] {
  if (!report) return []
  return order.flatMap(provider => report.providers.filter(usage => usage.provider === provider && usage.installed).slice(0, 1))
}

/** KanbanBoardView.runningTaskCountByProvider: In Progress tasks per provider. */
export function runningProviders(tasks: Task[]): Record<string, number> {
  const running: Record<string, number> = {}
  for (const task of tasks) if (task.status === 'In Progress') running[task.provider ?? 'codex'] = (running[task.provider ?? 'codex'] ?? 0) + 1
  return running
}

/** `now` is seconds since 1970; `errors` are the section's own failed account actions, by provider. */
export function agentsInfoModel(report: AgentUsageReport | null | undefined, running: Record<string, number>,
  errors: Record<string, string>, now: number): AgentsInfoModel {
  const visible = visibleProviders(report)
  const all = { ...errors }
  for (const usage of visible) if (all[usage.provider] == null && usage.authError) all[usage.provider] = usage.authError
  return { agents: visible.map(usage => agent(usage, (running[usage.provider] ?? 0) > 0, now)), errors: all }
}

export type AgentsInfoActions = { toggle(): void; login(provider: string): void; switchAccount(provider: string): void }

/**
 * PluginSection with the AgentsInfoSection inside: the section's Disclosure title (Agents info,
 * Expanded or Collapsed) over one Panel per agent. Accessibility identifiers are the native ones.
 */
export function agentsInfoTree(model: AgentsInfoModel, collapsed: boolean, actions: AgentsInfoActions): { tree: PluginNode; builder: TreeBuilder } {
  const builder = new TreeBuilder()
  const id = 'agents-info'
  // A node with an identifier keeps its ID whatever changes before it (a block gaining its usage
  // rows, an error appearing), so the section's blocks and rows are never remounted by an update.
  const b = {
    node: (type: string, props: Record<string, unknown> = {}, children: PluginNode[] = [], handler?: (event: string, value?: string) => void, events?: string[]) => {
      const key = props.testID ?? props.toggleTestID
      return typeof key === 'string' ? builder.keyed(key, type, props, children, handler, events) : builder.node(type, props, children, handler, events)
    }
  }
  const press = (handler: () => void) => (event: string) => { if (event === 'onPress') handler() }

  function header(agent: AgentsInfoAgent): PluginNode {
    return b.node('Stack', { axis: 'h', spacing: 5, align: 'top', fillWidth: true }, [
      b.node('Icon', { name: agent.icon, size: 9, weight: 'semibold', color: 'secondary' }),
      b.node('Stack', { axis: 'v', spacing: 1, align: 'leading', minWidth: 0 }, [
        b.node('Text', { text: agent.name, size: 11, weight: 'semibold' }),
        ...(agent.identity ? [b.node('Text', {
          text: agent.identity, size: 9, color: 'secondary', lineLimit: 1, truncation: 'middle',
          testID: `${id}-${agent.provider}-account`, help: agent.identityHelp
        })] : [])
      ]),
      b.node('Spacer', { minLength: agent.canSwitch ? 8 : 0 }),
      ...(agent.canSwitch ? [b.node('Button', {
        testID: `${id}-switch-${agent.provider}`, label: `Switch ${agent.name} account`, help: `Switch ${agent.name} account`, width: 16, height: 16
      }, [b.node('Icon', { name: 'person.2', size: 9, color: 'secondary' })], press(() => actions.switchAccount(agent.provider)), ['onPress'])] : [])
    ])
  }

  function windowRow(window: AgentsInfoWindow, prefix: string): PluginNode {
    return b.node('Stack', { axis: 'v', spacing: 2, align: 'leading', combine: true, testID: `${prefix}-window-${window.id}`, help: window.help, fillWidth: true }, [
      b.node('Stack', { axis: 'h', spacing: 4, fillWidth: true }, [
        b.node('Text', { text: window.label, size: 10, lineLimit: 1 }),
        b.node('Spacer', { minLength: 0 }),
        b.node('Text', { text: window.percent, size: 10, weight: 'medium', color: window.percentColor, monospacedDigits: true })
      ]),
      b.node('Meter', { fraction: window.fraction, color: window.barColor, fillWidth: true }),
      b.node('Text', { text: window.reset, size: 9, color: 'secondary' })
    ])
  }

  function block(agent: AgentsInfoAgent): PluginNode {
    const prefix = `${id}-${agent.provider}`
    const message = model.errors[agent.provider]
    const body: PluginNode[] = []
    if (agent.signedOut) {
      body.push(b.node('Stack', { axis: 'v', spacing: 4, align: 'leading', fillWidth: true }, [
        ...(agent.loginPending ? [b.node('Text', { text: 'Waiting for sign-in…', size: 9, color: 'secondary', testID: `${prefix}-login-pending` })] : []),
        b.node('Button', { testID: `${id}-login-${agent.provider}`, label: `Log in to ${agent.name}`, help: `Log in to ${agent.name}`, fillWidth: true }, [
          b.node('Panel', { fill: 'accent', fillOpacity: 0.18, cornerRadius: 5, fillWidth: true, padding: 3 }, [
            b.node('Stack', { axis: 'h', fillWidth: true }, [
              b.node('Spacer', { minLength: 0 }),
              b.node('Text', { text: 'Log in', size: 10, weight: 'medium' }),
              b.node('Spacer', { minLength: 0 })
            ])
          ])
        ], press(() => actions.login(agent.provider)), ['onPress'])
      ]))
    } else if (agent.hasUsage) {
      body.push(...agent.windows.map(window => windowRow(window, prefix)))
      if (agent.credits) body.push(b.node('Text', { text: agent.credits, size: 9, color: 'secondary', testID: `${prefix}-credits` }))
      if (agent.status) body.push(b.node('Text', { text: agent.status.text, size: 9, weight: 'semibold', color: agent.status.color, testID: `${prefix}-status` }))
      if (agent.updated) body.push(b.node('Text', { text: agent.updated, size: 9, color: 'tertiary', testID: `${prefix}-updated` }))
    } else {
      body.push(b.node('Text', { text: 'No data yet', size: 9, color: 'secondary', testID: `${prefix}-empty` }))
    }
    return b.node('Panel', { spacing: 4, testID: prefix, fillWidth: true, padding: 8 }, [
      header(agent),
      ...(message ? [b.node('Text', { text: message, size: 10, color: 'red', testID: `${prefix}-error` })] : []),
      ...body
    ])
  }

  const tree = b.node('Stack', { spacing: 0, align: 'leading', group: true, testID: `plugin-section-${id}`, paddingTop: 12, fillWidth: true }, [
    b.node('Disclosure', { title: 'Agents info', collapsed, toggleTestID: `plugin-section-${id}-toggle`, fillWidth: true }, [
      builder.keyed(`${id}-blocks`, 'Stack', { spacing: 6, align: 'leading', fillWidth: true }, model.agents.map(block))
    ], event => { if (event === 'onToggle') actions.toggle() }, ['onToggle'])
  ])
  return { tree, builder }
}

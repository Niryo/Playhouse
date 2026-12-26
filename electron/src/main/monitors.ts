import type { MonitorNotification, MonitorOperation, MonitorRecord } from '../api'

/**
 * The Monitors popover's operations (MonitorsSidebar and MonitorEditor): each is the daemon's
 * `monitor` bridge command the native sidebar and the CLI run, so the shared MonitorManager
 * validates and performs every change. This checks what the renderer sent and names the command.
 */
export function monitorRequest(operation: MonitorOperation): [string, Record<string, unknown>] {
  const value = (operation ?? {}) as Record<string, unknown>
  const monitorID = () => {
    if (typeof value.monitorID !== 'string' || !/^[0-9A-Fa-f-]{36}$/.test(value.monitorID)) throw Error('Invalid monitor')
    return value.monitorID
  }
  // The daemon decodes and validates the configuration (MonitorConfiguration); this bounds its size.
  const configuration = () => {
    const config = value.configuration
    if (!config || typeof config !== 'object' || Array.isArray(config) || JSON.stringify(config).length > 200_000) throw Error('Invalid configuration')
    return config
  }
  switch (value.op) {
    case 'list': return ['monitor.list', {}]
    case 'create': return ['monitor.create', { configuration: configuration() }]
    case 'edit': return ['monitor.edit', { monitorID: monitorID(), configuration: configuration() }]
    case 'enable': case 'disable': case 'remove': case 'run-now': case 'history':
      return [`monitor.${value.op}`, { monitorID: monitorID() }]
    case 'mark-read':
      if (!Number.isSafeInteger(value.through)) throw Error('Invalid notification')
      return ['monitor.mark-read', { monitorID: monitorID(), through: value.through }]
    case 'models':
      if (typeof value.provider !== 'string' || !['codex', 'claude', 'opencode'].includes(value.provider) ||
        typeof value.workingDirectory !== 'string' || value.workingDirectory.length > 4096) throw Error('Invalid model catalog')
      return ['monitor.models', { provider: value.provider, workingDirectory: value.workingDirectory }]
    default: throw Error('Invalid monitor operation')
  }
}

/** A date the bridge encodes (an ISO 8601 string, or seconds since the reference date). */
function date(value: unknown): string | undefined {
  if (typeof value === 'string' && Number.isFinite(Date.parse(value))) return new Date(value).toISOString()
  // Foundation's default JSON date: seconds since 2001-01-01.
  if (typeof value === 'number' && Number.isFinite(value)) return new Date((value + 978_307_200) * 1000).toISOString()
  return undefined
}

export function monitorNotification(value: unknown): MonitorNotification {
  const record = (value && typeof value === 'object' ? value : {}) as Record<string, unknown>
  if (!Number.isSafeInteger(record.id) || typeof record.message !== 'string') throw Error('Invalid monitor notification')
  return { id: record.id as number, message: record.message, createdAt: date(record.createdAt) ?? new Date(0).toISOString() }
}

export function monitorRecord(value: unknown): MonitorRecord {
  const record = (value && typeof value === 'object' ? value : {}) as Record<string, unknown>
  const configuration = record.configuration
  if (typeof record.id !== 'string' || !configuration || typeof configuration !== 'object') throw Error('Invalid monitor')
  return {
    id: record.id.toUpperCase(),
    configuration: configuration as MonitorRecord['configuration'],
    nextRun: date(record.nextRun), lastRun: date(record.lastRun),
    enabled: record.enabled === true, completed: record.completed === true, running: record.running === true,
    error: typeof record.error === 'string' && record.error ? record.error : undefined,
    unreadCount: Number.isSafeInteger(record.unreadCount) ? record.unreadCount as number : 0
  }
}

/** What a monitor operation returns to the renderer: the list, a history page, models, or nothing. */
export function monitorResult(op: unknown, result: unknown): unknown {
  if (op === 'list') {
    if (!Array.isArray(result)) throw Error('Invalid monitor list')
    return result.map(monitorRecord)
  }
  if (op === 'history') {
    if (!Array.isArray(result)) throw Error('Invalid monitor history')
    return result.map(monitorNotification)
  }
  if (op === 'models') {
    if (!Array.isArray(result)) throw Error('Invalid model catalog')
    return result.flatMap(item => {
      const model = (item && typeof item === 'object' ? item : {}) as Record<string, unknown>
      if (typeof model.id !== 'string' || typeof model.name !== 'string') return []
      const efforts = Array.isArray(model.supportedEfforts) ? model.supportedEfforts.filter((effort): effort is string => typeof effort === 'string') : undefined
      return [{ id: model.id, name: model.name, ...(efforts ? { supportedEfforts: efforts } : {}) }]
    })
  }
  return null
}

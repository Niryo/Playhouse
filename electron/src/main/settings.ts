import type { GeneralSettings, SettingsOperation, SystemPrompt } from '../api'

/**
 * The Settings page's reads and writes, each the daemon's `settings.*` command the CLI also runs
 * (PlayhouseBridgeSettings.swift), so the settings manager stays their only owner. Every argument
 * the renderer supplies is checked here before it reaches the daemon.
 */

const integer = (value: unknown, fallback = 0) => typeof value === 'number' && Number.isSafeInteger(value) ? value : fallback

/** `settings get`, narrowed to what the General tab shows. */
export function generalSettings(value: unknown): GeneralSettings {
  const record = (value ?? {}) as Record<string, any>
  if (record.appearance !== 'dark' && record.appearance !== 'light') throw Error('Invalid settings')
  const compaction = (record.autoCompaction ?? {}) as Record<string, unknown>
  return {
    appearance: record.appearance,
    defaultParentFolder: typeof record.defaultParentFolder === 'string' && record.defaultParentFolder ? record.defaultParentFolder : undefined,
    defaultParentAvailable: record.defaultParentAvailable === true,
    tokenUsageColorMax: integer(record.tokenUsageColorMax),
    cpuUsageColorMax: integer(record.cpuUsageColorMax),
    statusSounds: record.statusSounds !== false,
    promptSuggestions: record.promptSuggestions !== false,
    autoCompaction: {
      enabled: compaction.enabled === true, idleMinutes: integer(compaction.idleMinutes), minimumTokens: integer(compaction.minimumTokens)
    }
  }
}

/** One system prompt as `settings prompts` reports it. */
export function systemPrompt(value: unknown): SystemPrompt | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const strings = ['id', 'title', 'usage', 'text', 'defaultText'] as const
  if (!strings.every(key => typeof record[key] === 'string')) return undefined
  return {
    id: record.id as string, title: record.title as string, usage: record.usage as string, text: record.text as string,
    defaultText: record.defaultText as string, custom: record.custom === true
  }
}

export function systemPrompts(value: unknown): SystemPrompt[] {
  const prompts = (value as { prompts?: unknown } | undefined)?.prompts
  return (Array.isArray(prompts) ? prompts : []).map(systemPrompt).filter((prompt): prompt is SystemPrompt => prompt !== undefined)
}

const flag = (value: unknown) => {
  if (typeof value !== 'boolean') throw Error('Invalid setting')
  return value
}
/** A whole number the page parsed; its range is the settings manager's to judge, as the CLI's. */
const whole = (value: unknown) => {
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) throw Error('Invalid number')
  return value
}
const promptID = (value: unknown) => {
  if (typeof value !== 'string' || !/^[a-z-]{1,40}$/.test(value)) throw Error('Invalid prompt')
  return value
}

/** The daemon command and arguments for a Settings change, after checking the renderer's values. */
export function settingsRequest(operation: SettingsOperation): [string, Record<string, unknown>] {
  const value = (operation ?? {}) as Record<string, any>
  switch (value.op) {
    case 'set-appearance':
      if (value.appearance !== 'dark' && value.appearance !== 'light') throw Error('Invalid appearance')
      return ['settings.set-appearance', { appearance: value.appearance }]
    case 'set-parent':
      if (typeof value.path !== 'string' || !value.path.startsWith('/') || value.path.length > 4096) throw Error('Invalid folder')
      return ['settings.set-parent', { path: value.path }]
    case 'clear-parent': return ['settings.clear-parent', {}]
    case 'set-status-sounds': return ['settings.set-status-sounds', { enabled: flag(value.enabled) }]
    case 'set-prompt-suggestions': return ['settings.set-prompt-suggestions', { enabled: flag(value.enabled) }]
    case 'set-token-usage-color-max': return ['settings.set-token-usage-color-max', { max: whole(value.max) }]
    case 'set-cpu-usage-color-max': return ['settings.set-cpu-usage-color-max', { max: whole(value.max) }]
    case 'set-auto-compaction': {
      const args: Record<string, unknown> = {}
      if (value.enabled !== undefined) args.enabled = flag(value.enabled)
      if (value.idleMinutes !== undefined) args.idleMinutes = whole(value.idleMinutes)
      if (value.minimumTokens !== undefined) args.minimumTokens = whole(value.minimumTokens)
      if (Object.keys(args).length === 0) throw Error('Invalid setting')
      return ['settings.set-auto-compaction', args]
    }
    case 'set-prompt':
      if (typeof value.text !== 'string' || value.text.length > 100_000) throw Error('Invalid prompt text')
      return ['settings.set-prompt', { prompt: promptID(value.prompt), text: value.text }]
    case 'reset-prompt': return ['settings.reset-prompt', { prompt: promptID(value.prompt) }]
    default: throw Error('Invalid operation')
  }
}

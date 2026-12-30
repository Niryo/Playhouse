import type { Outcome } from '../api'
import type {
  CPUUsage, RawInputExport, RawInputExportQuery, RawInputPage, RawInputQuery, RawInputText, RawInputTextQuery, TokenCounter, TokenStatsData,
  TokenUsageSummary, TokenWasteReport, UsageScales
} from '../usage-types'

/**
 * Token Stats, the raw input sheet and the card's usage indicators: the daemon's `task
 * token-usage`, `task token-waste`, `task raw-input`, `task raw-input-text`, `task
 * raw-input-export`, `settings get` and `conversation cpuUsage` (PlayhouseBridgeRuntime), the
 * CLI's own. Every argument the renderer supplies is checked here before it reaches the daemon.
 */

type Request = (command: string, changed: undefined, args: Record<string, unknown>, timeout?: number) => Promise<unknown>
type Stream = (command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void) => { done: Promise<unknown> }

const isID = (value: unknown) => typeof value === 'string' && /^[0-9A-Fa-f-]{36}$/.test(value)
const wholeNumber = (value: unknown, minimum: number, maximum = Number.MAX_SAFE_INTEGER) =>
  typeof value === 'number' && Number.isSafeInteger(value) && value >= minimum && value <= maximum

/** A turn, an agent or a search: a bounded string, or absent. */
function optionalString(value: unknown, maximum: number): string | undefined {
  if (value === undefined) return undefined
  if (typeof value !== 'string' || value.length > maximum || value.includes('\0')) throw Error('Invalid argument')
  return value
}
function optionalNumber(value: unknown, minimum: number, maximum?: number): number | undefined {
  if (value === undefined) return undefined
  if (!wholeNumber(value, minimum, maximum)) throw Error('Invalid number')
  return value as number
}

/** The scope every read shares: the task, and the one turn a transcript's counter opened. */
function scope(value: { taskID?: unknown; turnID?: unknown; agent?: unknown }) {
  if (!isID(value?.taskID)) throw Error('Invalid task')
  const turn = optionalString(value.turnID, 200), agent = optionalString(value.agent, 500)
  return { taskID: value.taskID as string, ...(turn ? { turn } : {}), ...(agent ? { agent } : {}) }
}

export function rawInputArguments(value: RawInputQuery): Record<string, unknown> {
  const query = (value ?? {}) as RawInputQuery
  if (!['final', 'all', 'request'].includes(query.scope) || !['transcript', 'size', 'rent'].includes(query.order)) throw Error('Invalid raw input')
  const focus = optionalNumber(query.focus, 0), request = optionalNumber(query.request, 1)
  return {
    ...scope(query), scope: query.scope, order: query.order, query: optionalString(query.query, 1000) ?? '',
    offset: optionalNumber(query.offset, 0) ?? 0, limit: optionalNumber(query.limit, 1, 1000) ?? 100,
    ...(focus !== undefined ? { focus } : {}), ...(request !== undefined ? { request } : {})
  }
}

export function rawInputTextArguments(value: RawInputTextQuery): Record<string, unknown> {
  const query = (value ?? {}) as RawInputTextQuery
  const length = optionalNumber(query.length, 1, 64 * 1024 * 1024)
  if (!wholeNumber(query.item, 0)) throw Error('Invalid item')
  return {
    ...scope(query), item: query.item, offset: optionalNumber(query.offset, 0) ?? 0,
    ...(length !== undefined ? { length } : {})
  }
}

export function rawInputExportArguments(value: RawInputExportQuery): Record<string, unknown> {
  const query = (value ?? {}) as RawInputExportQuery
  if (!['text', 'json'].includes(query.format)) throw Error('Invalid format')
  return { ...scope(query), request: optionalNumber(query.request, 1) ?? 1, format: query.format }
}

/** settings get's two ceilings; a missing or non-positive one reads as the default, as the native heatmaps do. */
export function usageScales(value: unknown): UsageScales {
  const record = (value ?? {}) as Record<string, unknown>
  const positive = (number: unknown) => typeof number === 'number' && Number.isSafeInteger(number) && number > 0 ? number : 0
  return { tokenUsageColorMax: positive(record.tokenUsageColorMax), cpuUsageColorMax: positive(record.cpuUsageColorMax) }
}

/** A task record's TaskTokenCounterRecord, which the daemon leaves out while the task has sent nothing. */
export function tokenCounter(value: unknown): TokenCounter | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const count = (key: string) => typeof record[key] === 'number' && Number.isSafeInteger(record[key]) ? record[key] as number : 0
  if (count('counterTokens') <= 0) return undefined
  return {
    counterTokens: count('counterTokens'), hasCallUsage: record.hasCallUsage === true, totalSentTokens: count('totalSentTokens'),
    totalCalls: count('totalCalls'), finalTranscriptTokens: count('finalTranscriptTokens'), totalTokens: count('totalTokens')
  }
}

/** TaskCPUUsageSnapshot's percentages, by a thread or session ID. */
export function cpuUsage(value: unknown): CPUUsage {
  const percents = (value as { percentByThreadID?: unknown } | undefined)?.percentByThreadID
  const result: CPUUsage = {}
  if (percents && typeof percents === 'object') {
    for (const [id, percent] of Object.entries(percents)) {
      if (id.length <= 200 && typeof percent === 'number' && Number.isFinite(percent)) result[id] = percent
    }
  }
  return result
}

const record = <T>(value: unknown, check: (value: Record<string, any>) => boolean): T => {
  if (!value || typeof value !== 'object' || !check(value as Record<string, any>)) throw Error('Invalid usage report')
  return value as T
}

/**
 * The usage operations on the daemon connection. `homes` carries the provider session folders the
 * window reads from (the native DaemonClient's codexHome and claudeConfigDirectory), so a test
 * profile's maps read the session files its fixture turns wrote.
 */
export function usageOperations(request: Request, stream: Stream, ready: () => Promise<unknown>, homes: Record<string, string>,
  outcome: <T>(operation: () => Promise<T>) => Promise<Outcome<T>>) {
  const read = async (command: string, args: Record<string, unknown>) => {
    await ready()
    return request(command, undefined, { ...args, ...homes }, 60_000)
  }
  return {
    /** Token Stats' usage summary and token map, read side by side; a failed read leaves its part out. */
    async tokenStats(taskID: string, turnID?: string): Promise<TokenStatsData> {
      const args = scope({ taskID, turnID })
      const [summary, waste] = await Promise.allSettled([read('task.token-usage', args), read('task.token-waste', args)])
      return {
        summary: summary.status === 'fulfilled' ? record<TokenUsageSummary>(summary.value, value => typeof value.totalTokens === 'number' && Array.isArray(value.turns)) : undefined,
        waste: waste.status === 'fulfilled' ? record<TokenWasteReport>(waste.value, value => typeof value.available === 'boolean' && Array.isArray(value.wasters)) : undefined
      }
    },
    rawInput(query: RawInputQuery): Promise<Outcome<RawInputPage>> {
      const args = rawInputArguments(query)
      return outcome(async () => record<RawInputPage>(await read('task.raw-input', args), value => Array.isArray(value.rows) && typeof value.total === 'number'))
    },
    rawInputText(query: RawInputTextQuery): Promise<Outcome<RawInputText>> {
      const args = rawInputTextArguments(query)
      return outcome(async () => record<RawInputText>(await read('task.raw-input-text', args), value => typeof value.text === 'string' && typeof value.totalLength === 'number'))
    },
    rawInputExport(query: RawInputExportQuery): Promise<Outcome<RawInputExport>> {
      const args = rawInputExportArguments(query)
      return outcome(async () => record<RawInputExport>(await read('task.raw-input-export', args), value => typeof value.text === 'string'))
    },
    async usageScales(): Promise<UsageScales> {
      await ready()
      return usageScales(await request('settings.get', undefined, {}))
    },
    /** The daemon's CPU samples of every turn-active task (conversation cpuUsage --watch), resubscribing with backoff. */
    async watchCPUUsage(changed: (usage: CPUUsage) => void) {
      let wait = 500
      for (;;) {
        await ready().catch(() => {})
        const start = Date.now()
        const watch = stream('conversation.cpuUsage.subscribe', {}, (type, payload) => {
          if (type === 'cpu_usage_state') changed(cpuUsage(payload))
        })
        await watch.done
        changed({})
        if (Date.now() - start > 5000) wait = 500
        await new Promise(resolve => setTimeout(resolve, wait))
        wait = Math.min(wait * 2, 5000)
      }
    }
  }
}

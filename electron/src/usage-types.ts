/**
 * What Token Stats, the raw input sheet and the card's usage indicators read from the daemon:
 * `task token-usage`, `task token-waste`, `task raw-input`, `task raw-input-text`,
 * `task raw-input-export` and `conversation cpuUsage`, as PlayhouseCore encodes them
 * (TaskTokenUsageSummary, TaskTokenWasteReport, TaskRawInputPage, TaskRawInputText,
 * TaskRawInputExport, TaskCPUUsageSnapshot). Dates are ISO 8601 strings.
 */
import type { TokenUsage } from './api'

/** The board card's token counter (TaskTokenCounterRecord), present once the task has sent tokens. */
export type TokenCounter = {
  counterTokens: number; hasCallUsage: boolean; totalSentTokens: number; totalCalls: number
  finalTranscriptTokens: number; totalTokens: number
}

export type TokenUsageSummary = {
  usage: TokenUsage
  turns: { id: string; provider: string; recordedAt: string; tools: string[]; totalTokens: number }[]
  tools: { id: string; turnCount: number; totalTokens: number }[]
  callUsage: {
    available: boolean; finalTranscriptTokens: number; totalSentTokens: number; totalCalls: number; totalOutputTokens: number
    totalTokensExcludingCacheReads?: number
    mainAgent: { calls: number; tokensExcludingCacheReads?: number }
    subagents: { count: number; calls: number; tokensExcludingCacheReads?: number }
  }
  contextCompactions: { trigger: string; preTokens?: number; postTokens?: number; succeeded: boolean }[]
  promptCacheMisses: { cacheReadTokens: number; cacheWriteTokens: number }[]
  totalTokens: number
}

export type TokenWasteAgent = {
  id: string; provider: string; label: string; isMain: boolean; requests: number; sentTokens: number
  finalTranscriptTokens: number; items: number; compactions: number
}
export type TokenWasteReport = {
  available: boolean
  agents: TokenWasteAgent[]
  wasters: { id: string; agent: string; item: number; kind: string; label: string; tokens: number; requests: number; inFinalTranscript: boolean; preview: string }[]
  tools: { id: string; calls: number; totalTokens: number; largestResultTokens: number; averageResultTokens: number }[]
  servers: { id: string; tools: number; calls: number; totalTokens: number; definitionTokens: number }[]
  overhead: { id: string; label: string; kind: string; tokens: number; requests: number; everyRequest: boolean }[]
  duplicates: { id: string; label: string; copies: number; tokensPerCopy: number; wastedTokens: number }[]
  cacheMisses: { id: string; agent: string; request: number; contextTokens: number; rewrittenTokens: number }[]
}
/** Token Stats' two reads; either is missing when the daemon couldn't give it (the native sheet's try?). */
export type TokenStatsData = { summary?: TokenUsageSummary; waste?: TokenWasteReport }

/** final is the final transcript, all everything sent, request one request in order. */
export type RawInputScope = 'final' | 'all' | 'request'
export type RawInputOrder = 'transcript' | 'size' | 'rent'
export type RawInputQuery = {
  taskID: string; turnID?: string; agent?: string; scope: RawInputScope; order: RawInputOrder; query: string
  offset: number; limit: number; focus?: number; request?: number
}
export type RawInputRow = {
  id: number; position?: number; kind: string; label: string; tokens: number; requests: number
  inFinalTranscript: boolean; preview: string; repeated?: { first: number; copy: number; copies: number }
}
export type RawInputRequestInfo = {
  number: number; count: number; latest: number; timestamp?: string; querySource?: string; itemTokens: number
  contextTokens?: number; inputTokens?: number; cacheReadTokens?: number; cacheWriteTokens?: number
  repeatedItems: number; exact: boolean; note: string; tokenNote: string
}
export type RawInputPage = {
  agent?: string; agents: TokenWasteAgent[]; query: string; total: number; totalTokens: number; maxTokens: number
  rows: RawInputRow[]; focusPosition?: number; request?: RawInputRequestInfo
}
export type RawInputTextQuery = { taskID: string; turnID?: string; agent?: string; item: number; offset: number; length?: number }
export type RawInputText = {
  agent: string; item: number; kind: string; label: string; tokens: number; requests: number; call?: string
  totalLength: number; offset: number; nextOffset?: number; text: string
}
export type RawInputExportQuery = { taskID: string; turnID?: string; agent?: string; request: number; format: 'text' | 'json' }
export type RawInputExport = { agent: string; request: number; format: string; exact: boolean; items: number; text: string }

/** The heatmaps' ceilings (settings get): the token counter's and the CPU bar's. */
export type UsageScales = { tokenUsageColorMax: number; cpuUsageColorMax: number }
/** Live CPU load of each turn-active conversation, by its thread or session ID. */
export type CPUUsage = Record<string, number>

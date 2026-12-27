/**
 * What the board's cards read for their usage indicators, shared by every card of the window: the
 * heatmaps' ceilings (settings get), re-read on the board's changes, on focus and every three
 * seconds while the window shows (a setting the CLI or another window saves sends no board
 * event), and the daemon's live CPU samples by conversation (TaskCPUUsageModel).
 */
import type { Task } from '../../../api'
import type { CPUUsage } from '../../../usage-types'
import { compact, cpuFraction, cpuLabel, legacyLabel, tokenColor } from './heatmap'

export const usage = $state<{ tokenUsageColorMax: number; cpuUsageColorMax: number; cpu: CPUUsage }>({
  tokenUsageColorMax: 0, cpuUsageColorMax: 0, cpu: {}
})

let watchers = 0
let stop: (() => void) | undefined

async function readScales() {
  try {
    const scales = await window.playhouse.usageScales()
    if (scales.tokenUsageColorMax !== usage.tokenUsageColorMax) usage.tokenUsageColorMax = scales.tokenUsageColorMax
    if (scales.cpuUsageColorMax !== usage.cpuUsageColorMax) usage.cpuUsageColorMax = scales.cpuUsageColorMax
  } catch {}
}

/** Starts following the ceilings and CPU samples while any card shows; returns the release. */
export function watchUsage(): () => void {
  if (watchers++ === 0) {
    void readScales()
    const offChange = window.playhouse.onChange(() => void readScales())
    const offCPU = window.playhouse.onCPUUsage(next => { usage.cpu = next })
    const focused = () => void readScales()
    window.addEventListener('focus', focused)
    const timer = setInterval(() => { if (document.visibilityState === 'visible') void readScales() }, 3000)
    stop = () => { offChange(); offCPU(); window.removeEventListener('focus', focused); clearInterval(timer) }
  }
  return () => {
    if (--watchers === 0) { stop?.(); stop = undefined }
  }
}

/** TaskItemModel.tokens: the counter's compact count, heat and description, once the task has sent tokens. */
export function tokenIndicator(task: Task, max: number): { compact: string; color: string; description: string } | undefined {
  const counter = task.tokenCounter
  if (!counter || counter.counterTokens <= 0) return undefined
  const description = counter.hasCallUsage
    ? `${compact(counter.totalSentTokens)} tokens sent · ${counter.totalCalls} ${counter.totalCalls === 1 ? 'call' : 'calls'} · ${compact(counter.finalTranscriptTokens)} final transcript`
    : legacyLabel(counter.totalTokens)
  return { compact: compact(counter.counterTokens), color: tokenColor(counter.counterTokens, max), description }
}

/** TaskItemModel.cpu: the bar's fill and label while the task's conversation runs a turn. */
export function cpuIndicator(task: Task, cpu: CPUUsage, max: number): { fraction: number; label: string } | undefined {
  const percent = task.conversationID ? cpu[task.conversationID] : undefined
  return percent === undefined ? undefined : { fraction: cpuFraction(percent, max), label: cpuLabel(percent) }
}

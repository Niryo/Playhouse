/**
 * The transcript's order, as the native TaskConversationTranscriptView builds it
 * (ConversationTranscriptNavigation, TaskConversationView): messages in order, each followed by
 * what it anchors (provider boundaries, the omitted-calls note, its inline tool-call groups and
 * compactions), the latest turn's activity disclosure above that turn's first reply, and the end
 * of the transcript (an unanchored disclosure, the running process, unordered compactions,
 * Thinking…). Each message is one virtual block keyed by its ID, so scroll anchoring follows it.
 */
import type { ConversationActivity, ConversationMessage, TokenUsage } from '../../api'
import { beforeFirstMessageID, type GoalAchievement } from './goalAchievements'

/** Consecutive calls sharing a message and turn (CallGroupDisclosure), or a deferred group's summary. */
export type ToolGroup = { id: string; calls: ConversationActivity[]; deferred?: ConversationActivity }

export type Block = {
  key: string
  message?: ConversationMessage
  /** Boundaries with no anchor, above the first message. */
  leadingBoundaries: Boundary[]
  /** The latest turn's activity disclosure sits above this message. */
  disclosure: boolean
  boundaries: Boundary[]
  /** Met goals after this message (goalAchievementTimelineRow); on the first block, those before any message. */
  goals: GoalAchievement[]
  /** Calls of the message's turn the read left out (`toolCallCounts` minus those returned). */
  omittedCalls: number
  groups: ToolGroup[]
  compactions: ConversationActivity[]
  subagents: ConversationActivity[]
  /** The turn's token line, under its last reply. */
  turnUsage?: TokenUsage
  /** The end of the transcript. */
  end?: EndBlock
}
export type Boundary = { id: string; provider: string }
export type EndBlock = {
  disclosure: boolean
  /** The latest turn's chat page recalls, each its own line the moment the call is seen (liveChatPageRecalls). */
  recalls: ConversationActivity[]
  running?: ConversationActivity
  compactions: ConversationActivity[]
  subagents: ConversationActivity[]
  thinking: boolean
}

export type TimelineInput = {
  messages: ConversationMessage[]
  /** Earlier turns' calls, each after the message it followed. */
  timelineActivities: ConversationActivity[]
  /** The latest turn's calls (live while it runs). */
  activities: ConversationActivity[]
  toolCallCounts: Record<string, number>
  providerBoundaries: { id: string; provider: string; afterMessageID?: string }[]
  /** Met goals' rows ("Goal achieved in …"), each after the message it names. */
  goalAchievements?: GoalAchievement[]
  /** Older messages the store still has: the first page message may continue a turn. */
  earlierCount: number
  stopping?: boolean
  recoveredTurn?: string
  responding: boolean
  /** Steers the window showed before they were recorded: they continue the running turn. */
  continuingIDs?: ReadonlySet<string>
}

export const isAutomatic = (message: ConversationMessage) => message.role === 'user' && message.display.automaticSender !== undefined

/** ConversationMessage.continuesTurn: a user message that joined a turn already under way (a steer, a runtime notice). */
function continuesTurn(index: number, messages: ConversationMessage[], continuing?: ReadonlySet<string>): boolean {
  const message = messages[index]
  if (message.role !== 'user') return false
  // A steer the window showed before the provider recorded it (liveSteerMessageIDs).
  if (continuing?.has(message.id)) return true
  if (!message.turnID) return false
  for (let earlier = index - 1; earlier >= 0; earlier--) {
    const turnID = messages[earlier].turnID
    if (!turnID) continue
    if (turnID !== message.turnID) return false
    if (messages[earlier].role === 'user') return true
  }
  return false
}

export const startsUserTurn = (index: number, messages: ConversationMessage[], continuing?: ReadonlySet<string>) =>
  messages[index].role === 'user' && !isAutomatic(messages[index]) && !continuesTurn(index, messages, continuing)

/** ConversationMessage.latestTurnStartIndex: where the newest turn the user started begins. */
export function latestTurnStartIndex(messages: ConversationMessage[], mayContinueFirstTurn: boolean, continuing?: ReadonlySet<string>): number | undefined {
  const leadingTurnID = mayContinueFirstTurn ? messages[0]?.turnID : undefined
  for (let index = messages.length - 1; index >= 0; index--) {
    const message = messages[index]
    if (message.role !== 'user') continue
    if (leadingTurnID && message.turnID === leadingTurnID && index !== 0) continue
    if (startsUserTurn(index, messages, continuing)) return index
  }
  if (leadingTurnID && messages.length) return 0
  for (let index = messages.length - 1; index >= 0; index--) if (messages[index].role === 'user') return index
  return messages.length ? messages.length - 1 : undefined
}

/** TaskConversationView.latestConversationTurnID. */
export function latestTurnID(messages: ConversationMessage[]): string | undefined {
  let latestUser = -1
  for (let index = messages.length - 1; index >= 0; index--) {
    if (messages[index].role === 'user' && !isAutomatic(messages[index])) { latestUser = index; break }
  }
  if (latestUser >= 0) {
    for (let index = latestUser + 1; index < messages.length; index++) {
      if (messages[index].role === 'assistant' && messages[index].turnID) return messages[index].turnID
    }
    return messages[latestUser].turnID
  }
  for (let index = messages.length - 1; index >= 0; index--) if (messages[index].turnID) return messages[index].turnID
  return undefined
}

/** Commentary of the latest turn once it has a final answer: it folds into the disclosure's Progress. */
export function progressMessageIDs(messages: ConversationMessage[], turnID: string | undefined, responding: boolean): Set<string> {
  if (!turnID) return new Set()
  const answered = messages.some(message => message.role === 'assistant' && message.phase === 'final_answer' && message.turnID === turnID)
  if (!answered || responding) return new Set()
  return new Set(messages.filter(message => message.role === 'assistant' && message.phase === 'commentary' && message.turnID === turnID)
    .map(message => message.id))
}

/** TaskConversationView.activityDisclosureAnchorID. */
function disclosureAnchor(messages: ConversationMessage[], turnID: string | undefined, continuing: ReadonlySet<string>): string | undefined {
  let turnStart = -1
  for (let index = messages.length - 1; index >= 0; index--) if (startsUserTurn(index, messages, continuing)) { turnStart = index; break }
  if (turnStart >= 0) {
    const candidates = messages.slice(turnStart + 1).filter(message => message.role === 'assistant' || (message.role === 'user' && !isAutomatic(message)))
    return (turnID ? candidates.find(message => message.turnID === turnID) : undefined)?.id ?? candidates[0]?.id
  }
  return messages.find(message => message.role === 'assistant')?.id
}

/** ConversationActivity.isActive: a call still running. */
export const isActive = (activity: ConversationActivity) => ['inprogress', 'running'].includes(activity.status.toLowerCase())

const isSubagent = (activity: ConversationActivity) => activity.childThreadID !== undefined && !activity.isContextCompaction
/** ConversationActivity.isTimelineToolCall. */
const isTimelineToolCall = (activity: ConversationActivity) => !isSubagent(activity) && !activity.isContextCompaction
/** TaskConversationTranscriptView.isToolActivity: not an agent delegation nor a compaction. */
const isToolActivity = (activity: ConversationActivity) =>
  activity.childThreadID === undefined && !(activity.toolKind === undefined && activity.tool === 'Agent') && !activity.isContextCompaction
/** ToolCallRun.canGroup. */
const canGroup = (first: ConversationActivity, second: ConversationActivity) =>
  !first.deferredToolCalls && !second.deferredToolCalls && isTimelineToolCall(first) && isTimelineToolCall(second) &&
  first.afterMessageID === second.afterMessageID && first.turnID === second.turnID

/**
 * TaskConversationView.hasCompletedAssistantResponse (without the provider-turn check): the newest
 * user turn already has its final answer.
 */
export function hasCompletedAssistantResponse(messages: ConversationMessage[]): boolean {
  let start = -1
  for (let index = messages.length - 1; index >= 0; index--) if (startsUserTurn(index, messages)) { start = index; break }
  return messages.slice(start + 1).some(message => message.role === 'assistant' && message.phase === 'final_answer')
}

/**
 * TaskConversationTranscriptView.activeProcess (without its one-second settle delay): the latest
 * running call on its own, unless it groups with a call beside it.
 */
function activeProcess(activities: ConversationActivity[]): ConversationActivity | undefined {
  let latest: ConversationActivity | undefined
  let latestOrder = -Infinity
  activities.forEach((activity, offset) => {
    if (isSubagent(activity) || activity.isContextCompaction || !isActive(activity)) return
    const order = activity.timelineOrder ?? offset
    if (order >= latestOrder) { latest = activity; latestOrder = order }
  })
  if (!latest) return undefined
  const calls = activities.filter(isTimelineToolCall)
  const index = calls.findIndex(call => call.id === latest!.id)
  if (index >= 0 && [index - 1, index + 1].some(neighbor => calls[neighbor] && canGroup(calls[neighbor], latest!))) return undefined
  return latest
}

/** Consecutive calls group when they share a message and turn and none is a deferred summary. */
/**
 * The standalone chat page a call loads into the agent's context, when the call is the agent's
 * `chat page read <page-id>` command (ConversationActivity.recalledChatPageID). Both providers name
 * a shell call "Running <command>", so this reads the same for Claude and Codex.
 */
export function recalledChatPageID(call: ConversationActivity): string | undefined {
  const command = call.input ?? call.title ?? ''
  if (!command.includes('playhouse-cli')) return undefined
  return /\schat page read\s+['"]?([A-Za-z0-9-]+)/.exec(command)?.[1]
}

export function groupCalls(calls: ConversationActivity[]): ToolGroup[] {
  const groups: ToolGroup[] = []
  for (const call of calls) {
    if (call.deferredToolCalls) { groups.push({ id: call.id, calls: [], deferred: call }); continue }
    const last = groups[groups.length - 1]
    const lastCall = last?.calls[last.calls.length - 1]
    // A page recall is its own line (ChatPageRecallRow), never folded into a group.
    const recall = recalledChatPageID(call) !== undefined
    if (!recall && last && !last.deferred && lastCall && recalledChatPageID(lastCall) === undefined &&
      lastCall.afterMessageID === call.afterMessageID && lastCall.turnID === call.turnID) last.calls.push(call)
    else groups.push({ id: call.id, calls: [call] })
  }
  return groups
}

export type Timeline = {
  blocks: Block[]
  /** Messages the transcript shows (the latest turn's folded commentary is in `progress`). */
  shown: ConversationMessage[]
  progress: ConversationMessage[]
  latestTurnID?: string
  /** The first shown message of the newest user turn: where the window opens. */
  latestTurnStartID?: string
  /** The latest turn's calls the disclosure lists (those not inline). */
  disclosureCalls: ConversationActivity[]
  /** The latest turn's finished agents, which the disclosure lists under Agents used. */
  disclosureAgents: ConversationActivity[]
  showsDisclosure: boolean
  /** TaskConversationView.isDisplayingActiveResponse: responding, and the turn has no final answer yet. */
  activeResponse: boolean
}

export function buildTimeline(input: TimelineInput): Timeline {
  const turnID = latestTurnID(input.messages)
  // A relaunched Electron window has no prior connection to compare with.
  const latest = input.messages.at(-1)
  const recovered = turnID && (input.recoveredTurn === turnID || (latest?.turnID === turnID && latest.reattached))
  const progressIDs = recovered ? new Set<string>() : progressMessageIDs(input.messages, turnID, input.responding)
  const shown = progressIDs.size ? input.messages.filter(message => !progressIDs.has(message.id)) : input.messages
  const progress = progressIDs.size ? input.messages.filter(message => progressIDs.has(message.id)) : []
  const continuing = input.continuingIDs ?? new Set<string>()
  const anchor = disclosureAnchor(shown, turnID, continuing)
  const activeResponse = input.responding && !hasCompletedAssistantResponse(shown)
  const shownIndex = new Map(shown.map((message, index) => [message.id, index]))
  const allIndex = new Map(input.messages.map((message, index) => [message.id, index]))

  /** The nearest shown message at or after `id` (a folded commentary anchors on the next shown one). */
  const nearestShown = (id: string | undefined): string | undefined => {
    if (!id) return undefined
    if (shownIndex.has(id)) return id
    const from = allIndex.get(id)
    if (from === undefined) return undefined
    for (let index = from; index >= 0; index--) if (shownIndex.has(input.messages[index].id)) return input.messages[index].id
    return undefined
  }

  // Inline calls (TaskConversationTranscriptView.inlineToolCalls): earlier turns' timeline calls by
  // message; the latest turn's calls anchored on a shown message at or below the disclosure anchor
  // go inline too, the rest stay in the disclosure. The latest turn's agents: a running one at the
  // end of the transcript, a finished one in the disclosure.
  const callsByMessage = new Map<string, ConversationActivity[]>()
  const compactionsByMessage = new Map<string, ConversationActivity[]>()
  const subagentsByMessage = new Map<string, ConversationActivity[]>()
  const unorderedCompactions: ConversationActivity[] = []
  const endSubagents: ConversationActivity[] = []
  const add = (map: Map<string, ConversationActivity[]>, key: string, activity: ConversationActivity) => {
    const list = map.get(key)
    if (list) list.push(activity)
    else map.set(key, [activity])
  }
  const seen = new Set<string>()
  const anchorIndex = anchor ? shownIndex.get(anchor) ?? -1 : -1
  const disclosureCalls: ConversationActivity[] = []
  const disclosureAgents: ConversationActivity[] = []
  const recalls: ConversationActivity[] = []
  const place = (activity: ConversationActivity, latest: boolean) => {
    if (seen.has(activity.id)) return
    // A provider-started Goal has no new user prompt. Its terminal calls can
    // be in both lists even though the latest user turn is an earlier one.
    // An unanchored history copy cannot render here. Let the live list place it.
    if (!latest && !activity.afterMessageID && isTimelineToolCall(activity)) return
    seen.add(activity.id)
    if (activity.isContextCompaction) {
      const target = compactionAnchor(activity, input.messages)
      const key = nearestShown(target)
      if (key) add(compactionsByMessage, key, activity)
      // Only a compaction with no place in the conversation goes to the end; one that has a place
      // among messages this view has not loaded (an older page) waits for that page, as natively
      // (TaskConversationTranscriptView's orderedContextCompactions).
      else if (activity.timelineOrder === undefined) unorderedCompactions.push(activity)
      return
    }
    const key = nearestShown(activity.afterMessageID)
    if (isSubagent(activity)) {
      if (latest) (isActive(activity) ? endSubagents : disclosureAgents).push(activity)
      else if (key) add(subagentsByMessage, key, activity)
      else endSubagents.push(activity)
      return
    }
    if (latest) {
      const index = activity.afterMessageID ? shownIndex.get(activity.afterMessageID) ?? -1 : -1
      if (index >= 0 && anchorIndex >= 0 && index >= anchorIndex) add(callsByMessage, activity.afterMessageID!, activity)
      else if (recalledChatPageID(activity) !== undefined) recalls.push(activity)
      else disclosureCalls.push(activity)
      return
    }
    if (key) add(callsByMessage, key, activity)
  }
  for (const activity of input.timelineActivities) if (activity.turnID !== turnID || !turnID) place(activity, false)
  const running = input.responding || input.stopping ? activeProcess(input.activities) : undefined
  if (running) seen.add(running.id)
  for (const activity of input.activities) place(activity, true)
  // The latest turn's timeline copies of the live calls, when the live list was not given them.
  for (const activity of input.timelineActivities) if (turnID && activity.turnID === turnID) place(activity, true)

  const boundaries = new Map<string, Boundary[]>()
  const leading: Boundary[] = []
  for (const boundary of input.providerBoundaries) {
    const key = boundaryAnchor(boundary.afterMessageID, shown, input.messages, allIndex)
    if (key) {
      const list = boundaries.get(key)
      if (list) list.push(boundary)
      else boundaries.set(key, [boundary])
    } else if (!boundary.afterMessageID) leading.push(boundary)
    // A boundary recorded after a message this view has not loaded (an older page) is drawn
    // once that page is, never above the newest page (TaskConversationTranscriptView).
  }

  // A met goal sits after its message like a boundary: under the nearest shown message at or
  // before it, and only once that message's page is loaded (rowsByRenderedAnchor).
  const goals = new Map<string, GoalAchievement[]>()
  const leadingGoals: GoalAchievement[] = []
  for (const entry of input.goalAchievements ?? []) {
    if (entry.afterMessageID === beforeFirstMessageID) {
      if (input.earlierCount === 0) leadingGoals.push(entry)
      continue
    }
    const key = boundaryAnchor(entry.afterMessageID, shown, input.messages, allIndex)
    if (key) goals.set(key, [...(goals.get(key) ?? []), entry])
  }

  // The turn token line goes under each turn's last reply.
  const lastReplyOfTurn = new Map<string, string>()
  for (const message of shown) if (message.role === 'assistant' && message.turnID && message.turnTokenUsage) lastReplyOfTurn.set(message.turnID, message.id)

  const showsDisclosure = shown.length > 0 && (input.activities.length > 0 || progress.length > 0 || input.responding ||
    shown.some(message => message.role === 'assistant' && message.turnID === turnID && message.phase === 'final_answer'))
  const blocks: Block[] = shown.map((message, index) => {
    const returned = callsByMessage.get(message.id) ?? []
    const total = input.toolCallCounts[message.id]
    return {
      key: message.id, message,
      leadingBoundaries: index === 0 ? leading : [],
      disclosure: showsDisclosure && message.id === anchor,
      boundaries: boundaries.get(message.id) ?? [],
      goals: [...(index === 0 ? leadingGoals : []), ...(goals.get(message.id) ?? [])],
      omittedCalls: total !== undefined ? Math.max(0, total - returned.length) : 0,
      groups: groupCalls(returned),
      compactions: compactionsByMessage.get(message.id) ?? [],
      subagents: subagentsByMessage.get(message.id) ?? [],
      turnUsage: message.turnID && lastReplyOfTurn.get(message.turnID) === message.id ? message.turnTokenUsage : undefined
    }
  })
  const end: EndBlock = {
    disclosure: showsDisclosure && !anchor,
    recalls,
    running, compactions: unorderedCompactions, subagents: endSubagents,
    thinking: activeResponse && input.activities.some(activity => isActive(activity) && isToolActivity(activity))
  }
  if (end.disclosure || end.recalls.length || end.running || end.compactions.length || end.subagents.length || end.thinking || (!blocks.length && leading.length)) {
    blocks.push({
      key: 'transcript-end', leadingBoundaries: blocks.length ? [] : leading, disclosure: false, boundaries: [], goals: [], omittedCalls: 0,
      groups: [], compactions: [], subagents: [], end
    })
  }
  const start = latestTurnStartIndex(shown, input.earlierCount > 0, continuing)
  return {
    blocks, shown, progress, latestTurnID: turnID, latestTurnStartID: start !== undefined ? shown[start]?.id : undefined,
    disclosureCalls, disclosureAgents, showsDisclosure, activeResponse
  }
}

/** ConversationHistory.compactionAnchor: the message a compaction followed, else by timeline order. */
function compactionAnchor(activity: ConversationActivity, messages: ConversationMessage[]): string | undefined {
  // An open compaction follows text already streamed before its start, even
  // while the provider holds the last block without a durable timeline order.
  const last = messages.at(-1)
  if (isActive(activity) && last?.role === 'assistant' && last.id.startsWith('live-')) return last.id
  if (activity.afterMessageID) return activity.afterMessageID
  // As transcriptCompactions does: by timeline order alone, under the last ordered message
  // before it (a reply still streaming has no order yet, so the row stays above it).
  if (activity.timelineOrder === undefined) return undefined
  let best: ConversationMessage | undefined
  for (const message of messages) {
    if (message.timelineOrder !== undefined && message.timelineOrder < activity.timelineOrder) {
      if (!best || (best.timelineOrder ?? -1) < message.timelineOrder) best = message
    }
  }
  return best?.id
}

/** A boundary sits after its message, under the nearest shown message at or after it. */
function boundaryAnchor(afterID: string | undefined, shown: ConversationMessage[], all: ConversationMessage[], allIndex: Map<string, number>) {
  if (!afterID) return undefined
  const from = allIndex.get(afterID)
  if (from === undefined) return shown[0]?.id === undefined ? undefined : undefined
  const shownIDs = new Set(shown.map(message => message.id))
  for (let index = from; index >= 0; index--) if (shownIDs.has(all[index].id)) return all[index].id
  return undefined
}

/** TokenUsageHeatmap.compact. */
export function compactTokens(tokens: number): string {
  // Native formats with "%.1f", which rounds an exact binary tie (1,250 → 1.25) to the even digit
  // where toFixed rounds it up; only counts a quarter past a half unit are such ties.
  const trimmed = (unit: number) => {
    const tenths = tokens / (unit / 10)
    const even = tokens % (unit / 2) === unit / 4 && Math.floor(tenths) % 2 === 0
    const text = (even ? Math.floor(tenths) / 10 : tokens / unit).toFixed(1)
    return text.endsWith('.0') ? text.slice(0, -2) : text
  }
  if (tokens < 1000) return String(Math.max(0, tokens))
  if (tokens < 100_000) return trimmed(1000) + 'K'
  if (tokens < 999_500) return `${Math.round(tokens / 1000)}K`
  return trimmed(1_000_000) + 'M'
}

/** ConversationTokenUsage.line: "1.2K tokens (input 5 / 1.2K, output 8)". */
export function tokenLine(usage: TokenUsage, calls = 1): string {
  const fresh = usage.inputTokens + usage.cacheCreationTokens
  const total = fresh + usage.cacheReadTokens + usage.outputTokens
  return `${compactTokens(total)} tokens${calls > 1 ? ` in ${calls} calls` : ''} ` +
    `(input ${compactTokens(fresh)} / ${compactTokens(usage.cacheReadTokens)}, output ${compactTokens(usage.outputTokens)})`
}

/** Int.formatted() in the native en-US locale: "1,185". */
const exact = (count: number) => count.toLocaleString('en-US')

/** ConversationTokenUsage.lineDescription: the exact counts behind `tokenLine` and what its slash means, for its tooltip. */
export function tokenLineDescription(usage: TokenUsage, subject: string): string {
  const fresh = usage.inputTokens + usage.cacheCreationTokens
  const total = fresh + usage.cacheReadTokens + usage.outputTokens
  return `${subject} used ${exact(total)} tokens: input ${exact(fresh)} / ${exact(usage.cacheReadTokens)}, ` +
    `output ${exact(usage.outputTokens)}. In input, the number before the slash was sent fresh ` +
    `(${exact(usage.inputTokens)} new, ${exact(usage.cacheCreationTokens)} written to the cache) ` +
    'and the number after the slash was read from the cache.'
}

/** ConversationItemTokenUsage.description: a call line's tooltip. */
export const callTokenDescription = (usage: TokenUsage, calls = 1) =>
  tokenLineDescription(usage, calls > 1 ? `The ${calls} model calls that produced this` : 'The model call that produced this')

/** turnTokenUsageRow's counter label: the turn's description without its last period (the tooltip adds its own sentence). */
export const turnTokenDescription = (usage: TokenUsage) => tokenLineDescription(usage, 'This turn').replace(/\.$/, '')

/** The working duration's text: under a minute in seconds, otherwise in minutes (ConversationStateHandling). */
export function workDuration(seconds: number): string {
  const whole = Math.max(0, Math.floor(seconds))
  return whole < 60 ? `${whole}s` : `${Math.floor(whole / 60)}m`
}

/** A call's result note as its caption (ClaudeImageResizeNote.caption): "Image resized 3000×1800 → 2473×1484 (×1.21)"
 *  for Claude Code's image resize note, the note itself otherwise; undefined when the call has none. */
export function resultNoteCaption(note: string | undefined): { text: string; caption: string } | undefined {
  const text = note?.trim()
  if (!text) return undefined
  const match = /^\[Image: original (\d+)x(\d+), displayed at (\d+)x(\d+)\. Multiply coordinates by ([0-9]+(?:\.[0-9]+)?) to map to original image\.\]$/.exec(text)
  return { text, caption: match ? `Image resized ${match[1]}×${match[2]} → ${match[3]}×${match[4]} (×${match[5]})` : text }
}

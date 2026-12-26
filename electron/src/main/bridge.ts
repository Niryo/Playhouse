import { randomUUID } from 'node:crypto'
import { createConnection } from 'node:net'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import type {
  ConversationRuntime,
  CatalogRender, ConversationActivity, ConversationEvent, ConversationMessage, ConversationPage, Epic, HistoryRequest, Label, MemberTask,
  MoveOptions, Organize, Outcome, Schedule, ScheduleRequest, Settings, Task, TokenUsage
} from '../api'

import type { profile } from '../../profile.mjs'

/** The most interactions a catalog page replays (CatalogPage resets past it). */
export const maxCatalogEvents = 2000

const isID = (value: unknown) => typeof value === 'string' && /^[0-9A-Fa-f-]{36}$/.test(value)
const text = (value: unknown) => typeof value === 'string' && value ? value : undefined

/** A daemon refusal: its message, code and, for a move to Done it asks to confirm, its reason. */
export class BridgeError extends Error {
  constructor(message: string, readonly code?: string, readonly reason?: string) { super(message) }
}

/** Runs a board operation, turning the daemon's refusal into an Outcome the renderer shows. */
async function outcome<T>(operation: () => Promise<T>): Promise<Outcome<T>> {
  try {
    return { ok: true, value: await operation() }
  } catch (error) {
    if (error instanceof BridgeError) return { ok: false, message: error.message, code: error.code, reason: error.reason }
    return { ok: false, message: error instanceof Error ? error.message : String(error) }
  }
}

/** The pull requests a record links: its linked ones, then its worktrees' (current and past). */
function pullRequests(record: Record<string, unknown>): { number: number; url: string }[] {
  const found = new Map<string, number>()
  const add = (url: unknown, number: unknown) => {
    if (typeof url === 'string' && /^https:\/\//.test(url) && typeof number === 'number' && !found.has(url)) found.set(url, number)
  }
  for (const link of Array.isArray(record.linkedPullRequests) ? record.linkedPullRequests : []) add(link?.url, link?.number)
  for (const key of ['repositoryWorktrees', 'pastRepositoryWorktrees']) {
    for (const worktree of Array.isArray(record[key]) ? record[key] as any[] : []) add(worktree?.pullRequestURL, worktree?.pullRequestNumber)
  }
  return [...found].map(([url, number]) => ({ url, number }))
}

const ids = (value: unknown) => Array.isArray(value) ? value.filter(isID) as string[] : []
const presets = ['hourly', 'daily', 'weekdays', 'weekly']

/** A record's schedule (TaskScheduleRecord), narrowed. */
function schedule(value: unknown): Schedule | undefined {
  if (!value || typeof value !== 'object') return undefined
  const record = value as Record<string, any>
  if (record.kind !== 'once' && record.kind !== 'recurring') return undefined
  const recurrence = record.recurrence && presets.includes(record.recurrence.preset) ? {
    preset: record.recurrence.preset, hour: Number(record.recurrence.hour) || 0, minute: Number(record.recurrence.minute) || 0,
    weekday: typeof record.recurrence.weekday === 'number' ? record.recurrence.weekday : undefined
  } : undefined
  return {
    kind: record.kind, scheduledAt: text(record.scheduledAt), summary: text(record.summary) ?? '', prompt: text(record.prompt),
    paused: record.paused === true, lastRunTaskID: isID(record.lastRunTaskID) ? record.lastRunTaskID : undefined, recurrence
  }
}

/** An epic's or label's member (EpicTaskRecord). */
function member(value: unknown): MemberTask {
  const record = (value ?? {}) as Record<string, unknown>
  if (!isID(record.id) || typeof record.title !== 'string' || typeof record.status !== 'string') throw Error('Invalid member task')
  return { id: record.id as string, title: record.title, status: record.status }
}
const color = (value: unknown) => typeof value === 'string' && /^#[0-9A-Fa-f]{6}$/.test(value) ? value : '#8591A8'

export function epic(value: unknown): Epic {
  const record = (value ?? {}) as Record<string, any>
  if (!isID(record.id) || typeof record.title !== 'string') throw Error('Invalid epic')
  const count = (key: string) => Number.isInteger(record.progress?.[key]) ? record.progress[key] as number : 0
  return {
    id: record.id, title: record.title, color: color(record.color), isExpanded: record.isExpanded === true,
    progress: { waiting: count('waiting'), started: count('started'), done: count('done') },
    tasks: Array.isArray(record.tasks) ? record.tasks.map(member) : []
  }
}

export function label(value: unknown): Label {
  const record = (value ?? {}) as Record<string, any>
  if (!isID(record.id) || typeof record.name !== 'string') throw Error('Invalid label')
  return { id: record.id, name: record.name, color: color(record.color), tasks: Array.isArray(record.tasks) ? record.tasks.map(member) : [] }
}

/** The arguments `schedule set` takes for what the composer's hint chose. */
function scheduleArguments(request: ScheduleRequest): Record<string, unknown> {
  const prompt = request.prompt === undefined ? {} : { prompt: request.prompt }
  if (request.prompt !== undefined && (typeof request.prompt !== 'string' || request.prompt.length > 1_000_000)) throw Error('Invalid prompt')
  if (request.kind === 'once') {
    if (typeof request.at !== 'string' || Number.isNaN(Date.parse(request.at))) throw Error('Invalid schedule time')
    return { kind: 'once', at: request.at, ...prompt }
  }
  if (request.kind !== 'recurring' || typeof request.title !== 'string' || request.title.length > 10_000 || !presets.includes(request.repeat) ||
    typeof request.time !== 'string' || !/^\d{2}:\d{2}$/.test(request.time) || !Number.isInteger(request.minute) || request.minute < 0 || request.minute > 59 ||
    (request.weekday !== undefined && (!Number.isInteger(request.weekday) || request.weekday < 1 || request.weekday > 7))) throw Error('Invalid schedule')
  return {
    kind: 'recurring', title: request.title, repeat: request.repeat, time: request.time, minute: request.minute,
    ...(request.repeat === 'weekly' ? { weekday: String(request.weekday ?? 2) } : {}), ...prompt
  }
}

/** Checks an organizing operation and returns its bridge command and arguments. */
export function organizeRequest(operation: Organize): [string, Record<string, unknown>] {
  const value = (operation ?? {}) as Record<string, any>
  const requireIDs = (key: string, list: unknown) => {
    if (!Array.isArray(list) || list.length === 0 || list.length > 500 || !list.every(isID)) throw Error(`Invalid ${key}`)
    return list as string[]
  }
  const name = (key: string) => {
    if (typeof value[key] !== 'string' || value[key].length > 10_000) throw Error(`Invalid ${key}`)
    return value[key] as string
  }
  const id = (key: string) => {
    if (!isID(value[key])) throw Error(`Invalid ${key}`)
    return value[key] as string
  }
  switch (value.op) {
    case 'epic.create': return ['epic.create', { title: name('title'), taskIDs: value.taskIDs?.length ? requireIDs('taskIDs', value.taskIDs) : [] }]
    case 'epic.rename': return ['epic.rename', { epicID: id('epicID'), title: name('title') }]
    case 'epic.add': case 'epic.remove': return [value.op, { epicID: id('epicID'), taskIDs: requireIDs('taskIDs', value.taskIDs) }]
    case 'epic.expand': case 'epic.collapse': case 'epic.done': return [value.op, { epicID: id('epicID') }]
    case 'epic.delete': return ['epic.delete', { epicID: id('epicID'), deleteTasks: value.deleteTasks === true }]
    case 'label.create': return ['label.create', { name: name('name'), taskIDs: value.taskIDs?.length ? requireIDs('taskIDs', value.taskIDs) : [] }]
    case 'label.add': case 'label.remove': return [value.op, { labelID: id('labelID'), taskIDs: requireIDs('taskIDs', value.taskIDs) }]
    case 'task.dependency.add': return ['task.dependency.add', { taskID: id('taskID'), dependencyIDs: requireIDs('dependencyIDs', value.dependencyIDs) }]
    case 'schedule.set': return ['schedule.set', { taskID: id('taskID'), ...scheduleArguments(value.schedule) }]
    case 'schedule.clear': case 'schedule.pause': case 'schedule.resume': case 'schedule.run-now': return [value.op, { taskID: id('taskID') }]
    default: throw Error('Invalid operation')
  }
}

/** A task record as the renderer sees it: the fields the board and the conversation shell read. */
export function task(value: unknown): Task {
  const record = (value ?? {}) as Record<string, unknown>
  const { id, title, status, savedPrompt, conversationProvider, progressLabel, progressDetail, progressType, schedule: saved } = record
  if (!isID(id) || typeof title !== 'string' || typeof status !== 'string') throw Error('Invalid task')
  const once = saved && typeof saved === 'object' && (saved as any).kind === 'once' ? text((saved as any).scheduledAt) : undefined
  return {
    id: id as string, title, status,
    savedPrompt: typeof savedPrompt === 'string' ? savedPrompt : undefined,
    hasUnsentDraft: record.hasUnsentDraft === true,
    codexThreadID: text(record.codexThreadID),
    provider: typeof conversationProvider === 'string' ? conversationProvider : undefined,
    statusMessage: text(record.statusMessage),
    progress: text(progressLabel) ? { label: progressLabel as string, detail: text(progressDetail), type: text(progressType) } : undefined,
    createdAt: text(record.createdAt),
    inProgressStartedAt: text(record.inProgressStartedAt),
    totalInProgressSeconds: typeof record.totalInProgressSeconds === 'number' ? record.totalInProgressSeconds : 0,
    offersBacklogStart: record.offersBacklogStart === true,
    scheduledAt: once,
    pullRequests: pullRequests(record),
    epicID: isID(record.epicID) ? record.epicID as string : undefined,
    labelIDs: ids(record.labelIDs),
    dependencyIDs: ids(record.dependencyIDs),
    schedule: schedule(record.schedule),
    repositories: (Array.isArray(record.repositoryWorktrees) ? record.repositoryWorktrees as any[] : [])
      .map(worktree => typeof worktree?.repositoryPath === 'string' ? worktree.repositoryPath.split('/').filter(Boolean).pop() : undefined)
      .filter((name): name is string => typeof name === 'string'),
    // BoardTask.isExistingConversation, computed by the daemon.
    existingConversation: record.existingConversation === true
  }
}

const number = (value: unknown) => typeof value === 'number' && Number.isFinite(value) ? value : undefined
const string = (value: unknown) => typeof value === 'string' ? value : undefined
/** The most messages one history page reads (the native window pages 80 at a time). */
export const historyPageLimit = 400

function tokenUsage(value: unknown): TokenUsage | undefined {
  if (!value || typeof value !== 'object') return undefined
  const record = value as Record<string, unknown>
  const count = (key: string) => number(record[key]) ?? 0
  return {
    inputTokens: count('inputTokens'), outputTokens: count('outputTokens'),
    cacheReadTokens: count('cacheReadTokens'), cacheCreationTokens: count('cacheCreationTokens')
  }
}
function callUsage(value: unknown): { usage: TokenUsage; calls: number } | undefined {
  const record = value as Record<string, unknown> | undefined
  const usage = tokenUsage(record?.usage)
  return usage ? { usage, calls: number(record?.calls) ?? 1 } : undefined
}
/** An image the transcript may show: only inline data URLs, never a remote load. */
const images = (value: unknown) => Array.isArray(value)
  ? value.filter((url): url is string => typeof url === 'string' && /^data:image\/(png|jpeg|gif|webp|heic|tiff);base64,/i.test(url)) : []

/** A transcript message (ConversationMessage), narrowed. */
export function conversationMessage(value: unknown): ConversationMessage {
  const record = (value ?? {}) as Record<string, unknown>
  if (typeof record.id !== 'string' || (record.role !== 'user' && record.role !== 'assistant') || typeof record.text !== 'string') {
    throw Error('Invalid conversation message')
  }
  return {
    id: record.id, role: record.role, text: record.text, createdAt: string(record.createdAt),
    display: {
      text: string((record.display as any)?.text) ?? record.text,
      automaticSender: string((record.display as any)?.automaticSender)
    },
    imageDataURLs: images(record.imageDataURLs), imagesDeferred: record.imagesDeferred === true,
    phase: string(record.phase), turnID: string(record.turnID), timelineOrder: number(record.timelineOrder),
    provider: string(record.provider), modelID: string(record.modelID), submittedMode: string(record.submittedMode),
    turnTokenUsage: tokenUsage(record.turnTokenUsage), callTokenUsage: callUsage(record.callTokenUsage)
  }
}

/** A tool call, compaction or subagent (ConversationActivity), narrowed. */
export function conversationActivity(value: unknown): ConversationActivity {
  const record = (value ?? {}) as Record<string, any>
  if (typeof record.id !== 'string' || typeof record.title !== 'string' || typeof record.status !== 'string') throw Error('Invalid activity')
  const group = record.deferredToolCalls
  return {
    id: record.id, title: record.title, detail: string(record.detail) ?? '', status: record.status,
    childThreadID: string(record.childThreadID), agentPath: string(record.agentPath), model: string(record.model),
    reasoningEffort: string(record.reasoningEffort), toolKind: string(record.toolKind), server: string(record.server),
    tool: string(record.tool), durationMs: number(record.durationMs), startedAt: string(record.startedAt),
    isContextCompaction: record.isContextCompaction === true, turnID: string(record.turnID), timelineOrder: number(record.timelineOrder),
    backgroundTaskSummary: string(record.backgroundTaskSummary), summary: string(record.summary),
    input: string(record.input), output: string(record.output), afterMessageID: string(record.afterMessageID),
    compaction: record.compaction && typeof record.compaction.trigger === 'string'
      ? { trigger: record.compaction.trigger, preTokens: number(record.compaction.preTokens), postTokens: number(record.compaction.postTokens) }
      : undefined,
    callTokenUsage: callUsage(record.callTokenUsage),
    deferredToolCalls: group && typeof group.lastID === 'string' && number(group.count) !== undefined
      ? { count: group.count, lastID: group.lastID, usesTimelineOrder: group.usesTimelineOrder === true } : undefined
  }
}

/** A page of history (ConversationHistory), narrowed. */
export function conversationPage(value: unknown): ConversationPage {
  const record = (value ?? {}) as Record<string, any>
  if (!Array.isArray(record.messages) || !Array.isArray(record.activities)) throw Error('Invalid conversation history')
  const counts: Record<string, number> = {}
  for (const [id, count] of Object.entries(record.toolCallCounts && typeof record.toolCallCounts === 'object' ? record.toolCallCounts : {})) {
    if (typeof count === 'number') counts[id] = count
  }
  return {
    messages: record.messages.map(conversationMessage),
    activities: record.activities.map(conversationActivity),
    timelineActivities: Array.isArray(record.timelineActivities) ? record.timelineActivities.map(conversationActivity) : [],
    toolCallCounts: counts,
    omittedActivityCount: number(record.omittedActivityCount) ?? 0,
    providerBoundaries: (Array.isArray(record.providerBoundaries) ? record.providerBoundaries : [])
      .filter((boundary: any) => typeof boundary?.id === 'string' && typeof boundary?.provider === 'string')
      .map((boundary: any) => ({ id: boundary.id, provider: boundary.provider, afterMessageID: string(boundary.afterMessageID) })),
    earlierMessageCount: number(record.earlierMessageCount), laterMessageCount: number(record.laterMessageCount),
    task: record.task ? task(record.task) : undefined
  }
}

/** A live turn update (ConversationUpdate), narrowed to what the transcript follows. */
export function conversationEvent(type: string, value: unknown): ConversationEvent {
  const record = (value ?? {}) as Record<string, unknown>
  let activity: ConversationActivity | undefined
  try { activity = record.activity ? conversationActivity(record.activity) : undefined } catch {}
  return {
    type, text: string(record.text), itemID: string(record.itemID), phase: string(record.phase), message: string(record.message),
    taskStatus: string(record.taskStatus), activity, imageDataURLs: record.imageDataURLs ? images(record.imageDataURLs) : undefined
  }
}

const statuses = ['Review', 'Done']
/** The most Done tasks the archive reads at once. */
export const archivePage = 40
/**
 * How long a board operation may run: a move commits and syncs a pull request, and a delete
 * waits out a turn's stop and the task's lock before it fails with its own error.
 */
const operationTimeout = 120_000

export function bridge(bin: string, { request: fields, env, socket }: ReturnType<typeof profile>) {
  let startup: Promise<unknown> | undefined
  // A development profile's provider fixtures, which the window's requests carry as the CLI's
  // BridgeClient and the native app's DaemonClient do, so its turns and the CLI's match.
  const variables = env as Record<string, string | undefined>
  const fixture: Record<string, string> = {}
  if ('defaultsSuite' in fields) {
    for (const [name, argument] of [['PLAYHOUSE_E2E_CODEX_EXECUTABLE', '__codexExecutable'],
      ['PLAYHOUSE_E2E_CLAUDE_EXECUTABLE', '__claudeExecutable'], ['PLAYHOUSE_E2E_OPENCODE_EXECUTABLE', '__opencodeExecutable']]) {
      if (variables[name]) fixture[argument] = variables[name]!
    }
  }
  // As the native DaemonClient forwards them, a development profile's test overrides
  // (PLAYHOUSE_E2E_*, such as the history read delay) travel with each request; the daemon,
  // which launchd starts without the caller's environment, honors them only for a test identity.
  const testEnvironment = Object.fromEntries(Object.entries(variables)
    .filter((entry): entry is [string, string] => 'defaultsSuite' in fields && entry[0].startsWith('PLAYHOUSE_E2E_') && !!entry[1]))
  const routing = Object.keys(testEnvironment).length ? { ...fields, environment: testEnvironment } : fields
  function request(command: string, changed?: () => void, args: Record<string, unknown> = {}, timeout = 15000): Promise<unknown> {
    return new Promise((resolve, reject) => {
      const id = randomUUID()
      const payload = Buffer.from(JSON.stringify({ version: 1, id, command, arguments: { ...args, ...fixture }, ...routing }))
      const header = Buffer.alloc(4)
      header.writeUInt32BE(payload.length)
      const client = createConnection(socket)
      let buffer = Buffer.alloc(0)
      client.on('error', reject)
      client.on('close', () => reject(new Error('Bridge closed')))
      client.setTimeout(timeout, () => client.destroy(new Error('Bridge timeout')))
      client.on('connect', () => {
        client.write(Buffer.concat([header, payload]))
        if (changed) {
          client.setTimeout(0)
          changed()
        }
      })
      client.on('data', chunk => {
        try {
          buffer = Buffer.concat([buffer, chunk])
          while (buffer.length >= 4) {
            const size = buffer.readUInt32BE()
            if (size > 64 * 1024 * 1024) throw Error('Oversized bridge frame')
            if (buffer.length < size + 4) return
            const { kind, value } = JSON.parse(buffer.toString('utf8', 4, size + 4))
            buffer = buffer.subarray(size + 4)
            if (value.version !== 1) throw Error('Unsupported bridge version')
            if (kind === 'event' && value.requestID === id && typeof value.type === 'string') {
              changed?.()
              continue
            }
            if (kind !== 'response' || value.id !== id) throw Error('Invalid bridge response')
            if (value.ok !== true) {
              throw new BridgeError(value.error?.message ?? 'Bridge request failed', text(value.error?.code), text(value.error?.reason))
            }
            resolve(value.result)
            client.destroy()
            return
          }
        } catch (error) {
          reject(error)
          client.destroy()
        }
      })
    })
  }

  /**
   * A long-running request whose events go to `event` (conversation watch). `stop()` closes its
   * connection, which ends the daemon's subscription; `done` resolves with its result, or null.
   */
  function stream(command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void) {
    let client: ReturnType<typeof createConnection> | undefined
    let stopped = false
    const done = new Promise<unknown>(resolve => {
      const id = randomUUID()
      const payload = Buffer.from(JSON.stringify({ version: 1, id, command, arguments: { ...args, ...fixture }, ...routing }))
      const header = Buffer.alloc(4)
      header.writeUInt32BE(payload.length)
      client = createConnection(socket)
      let buffer = Buffer.alloc(0)
      client.on('error', () => resolve(null))
      client.on('close', () => resolve(null))
      client.on('connect', () => client!.write(Buffer.concat([header, payload])))
      client.on('data', chunk => {
        try {
          buffer = Buffer.concat([buffer, chunk])
          while (buffer.length >= 4) {
            const size = buffer.readUInt32BE()
            if (size > 64 * 1024 * 1024) throw Error('Oversized bridge frame')
            if (buffer.length < size + 4) return
            const { kind, value } = JSON.parse(buffer.toString('utf8', 4, size + 4))
            buffer = buffer.subarray(size + 4)
            if (value?.version !== 1) throw Error('Unsupported bridge version')
            if (kind === 'event' && value.requestID === id && typeof value.type === 'string') {
              if (!stopped) event(value.type, value.payload)
              continue
            }
            if (kind !== 'response' || value.id !== id) throw Error('Invalid bridge response')
            resolve(value.ok === true ? value.result : null)
            client!.destroy()
            return
          }
        } catch {
          resolve(null)
          client!.destroy()
        }
      })
    })
    return { done, stop: () => { stopped = true; client?.destroy() } }
  }

  async function list(args: Record<string, unknown>): Promise<Task[]> {
    await startup
    const result = await request('task.list', undefined, args) as { tasks: unknown[] }
    if (!Array.isArray(result?.tasks)) throw Error('Invalid task list')
    return result.tasks.map(task)
  }
  function requireID(taskID: unknown) {
    if (!isID(taskID)) throw Error('Invalid task')
  }

  return {
    /** The board's columns: every task but the Done ones, which the archive pages. */
    tasks: () => list({ active: true }),
    async doneTasks(offset: number, limit: number): Promise<Task[]> {
      if (!Number.isInteger(offset) || offset < 0 || !Number.isInteger(limit) || limit < 1 || limit > archivePage) throw Error('Invalid page')
      return list({ status: 'Done', offset, limit })
    },
    /** The archive's search, by title or conversation content, as the native Done archive runs it. */
    searchArchive(query: string, scope: 'titles' | 'content'): Promise<Outcome<Task[]>> {
      if (typeof query !== 'string' || !query.trim() || query.length > 1000 || !['titles', 'content'].includes(scope)) throw Error('Invalid search')
      return outcome(async () => {
        await startup
        const result = await request('archive.search', undefined, { query, scope })
        if (!Array.isArray(result)) throw Error('Invalid archive search')
        return result.map(task)
      })
    },
    /** New Task (Command-N): the shared manager's empty pending Untitled task, as the native window opens it. */
    newTask(): Promise<Outcome<Task>> {
      return outcome(async () => {
        await startup
        return task(await request('task.new'))
      })
    },
    /** A card's move to Review or Done (its menu, a drop on Review or the Done drawer). */
    moveTask(taskID: string, status: string, options: MoveOptions = {}): Promise<Outcome<Task>> {
      requireID(taskID)
      if (!statuses.includes(status)) throw Error('Invalid status')
      return outcome(async () => {
        await startup
        return task(await request('task.move', undefined, {
          taskID, status,
          allowUnmergedPullRequests: options.allowUnmergedPullRequests === true,
          allowDiscardingUncommittedChanges: options.allowDiscardingUncommittedChanges === true
        }, operationTimeout))
      })
    },
    renameTask(taskID: string, title: string): Promise<Outcome<Task>> {
      requireID(taskID)
      if (typeof title !== 'string' || title.length > 10_000) throw Error('Invalid title')
      return outcome(async () => {
        await startup
        return task(await request('task.rename', undefined, { taskID, title }, operationTimeout))
      })
    },
    /** A confirmed delete from the card's menu: the manager stops the turn and removes worktrees. */
    deleteTask(taskID: string): Promise<Outcome<boolean>> {
      requireID(taskID)
      return outcome(async () => {
        await startup
        const result = await request('task.delete', undefined, { taskID }, operationTimeout) as { deleted?: unknown }
        return result?.deleted === true
      })
    },
    /** A Backlog card's Send arrow: the daemon starts the task with its saved description. */
    startTask(taskID: string): Promise<Outcome<Task>> {
      requireID(taskID)
      return outcome(async () => {
        await startup
        return task(await request('task.start', undefined, { taskID }, operationTimeout))
      })
    },
    async epics(): Promise<Epic[]> {
      await startup
      const result = await request('epic.list')
      if (!Array.isArray(result)) throw Error('Invalid epic list')
      return result.map(epic)
    },
    async labels(): Promise<Label[]> {
      await startup
      const result = await request('label.list')
      if (!Array.isArray(result)) throw Error('Invalid label list')
      return result.map(label)
    },
    async scheduledTasks(): Promise<Task[]> {
      await startup
      const result = await request('schedule.list') as { tasks?: unknown }
      if (!Array.isArray(result?.tasks)) throw Error('Invalid schedule list')
      return result.tasks.map(task)
    },
    async task(taskID: string): Promise<Task | null> {
      requireID(taskID)
      await startup
      try {
        return task(await request('task.get', undefined, { taskID }))
      } catch (error) {
        if (error instanceof BridgeError && error.code === 'not_found') return null
        throw error
      }
    },
    async dependencies(taskID: string): Promise<MemberTask[]> {
      requireID(taskID)
      await startup
      const result = await request('task.dependency.list', undefined, { taskID }) as { dependencies?: unknown }
      if (!Array.isArray(result?.dependencies)) throw Error('Invalid dependencies')
      return result.dependencies.map(member)
    },
    dependencyChoices(taskID: string, search: string): Promise<Outcome<MemberTask[]>> {
      requireID(taskID)
      if (typeof search !== 'string' || search.length > 1000) throw Error('Invalid search')
      return outcome(async () => {
        await startup
        const result = await request('task.dependency.choices', undefined, { taskID, search }) as { choices?: unknown }
        if (!Array.isArray(result?.choices)) throw Error('Invalid dependency choices')
        return result.choices.map(member)
      })
    },
    /** An epic, label, dependency or schedule change from the board or the conversation, as the CLI runs it. */
    organize(operation: Organize): Promise<Outcome<unknown>> {
      const [command, args] = organizeRequest(operation)
      return outcome(async () => {
        await startup
        return await request(command, undefined, args, operationTimeout)
      })
    },
    /** The composer's draft (the task's saved prompt while unsent), as the native Back saves it. */
    async saveDraft(taskID: string, prompt: string): Promise<Task> {
      if (!isID(taskID) || typeof prompt !== 'string' || prompt.length > 1_000_000) throw Error('Invalid draft')
      await startup
      return task(await request('task.draft.save', undefined, { taskID, prompt }))
    },
    /** Back from a new task: the manager discards it only while nobody has added work to it. */
    async discardIfEmpty(taskID: string): Promise<boolean> {
      if (!isID(taskID)) throw Error('Invalid task')
      await startup
      const result = await request('task.delete', undefined, { taskID, ifEmpty: true }) as { deleted?: unknown }
      return result?.deleted === true
    },
    async settings(): Promise<Settings> {
      await startup
      const result = await request('settings.get') as { appearance?: unknown }
      if (result?.appearance !== 'dark' && result?.appearance !== 'light') throw Error('Invalid settings')
      return { appearance: result.appearance }
    },
    /** A catalog page rendered headlessly by the daemon's plugin runtime, with `events` replayed. */
    async renderCatalog(page: string, events: string[]): Promise<CatalogRender> {
      if (typeof page !== 'string' || !/^[A-Za-z][A-Za-z0-9]{0,63}$/.test(page)) throw Error('Invalid catalog page')
      // The catalog replays a page's whole interaction history on each render (its plugin state lives
      // only in the headless runtime), bounded so a long session can't send the daemon unbounded work.
      if (!Array.isArray(events) || events.length > maxCatalogEvents ||
        !events.every(event => typeof event === 'string' && event.length <= 4096)) throw Error('Invalid catalog events')
      await startup
      const result = await request('plugin.render', undefined, { page, events }) as CatalogRender
      if (!result || typeof result !== 'object' || !Array.isArray(result.atoms) || !result.tree) throw Error('Invalid catalog render')
      return {
        atoms: result.atoms, containerAtoms: result.containerAtoms ?? [], tree: result.tree,
        errors: result.errors ?? [], commits: result.commits ?? [], log: result.log ?? []
      }
    },
    /**
     * A page of the task's history, as the native window reads it: images and long tool groups
     * deferred, the task reconciled with the first read (includeTask). A refused read (a message
     * that is gone, a task that is gone) comes back as its failure.
     */
    history(taskID: string, options: HistoryRequest): Promise<Outcome<ConversationPage>> {
      requireID(taskID)
      const value = (options ?? {}) as HistoryRequest
      const limit = value.limit ?? 80
      const messageID = (key: 'before' | 'after') => {
        const id = value[key]
        if (id === undefined) return undefined
        if (typeof id !== 'string' || !id || id.length > 500) throw Error('Invalid message')
        return id
      }
      if (!Number.isInteger(limit) || limit < 1 || limit > historyPageLimit) throw Error('Invalid page')
      const before = messageID('before'), after = messageID('after')
      if (before && after) throw Error('Invalid page')
      return outcome(async () => {
        await startup
        return conversationPage(await request('conversation.history', undefined, {
          taskID, limit: String(limit), deferImages: true, deferToolCalls: true, presentation: true, includeTask: value.includeTask === true,
          ...(before ? { before } : {}), ...(after ? { after } : {})
        }, 60_000))
      })
    },
    async messageImages(taskID: string, messageIDs: string[]): Promise<{ id: string; imageDataURLs: string[] }[]> {
      requireID(taskID)
      if (!Array.isArray(messageIDs) || messageIDs.length < 1 || messageIDs.length > 200 ||
        !messageIDs.every(id => typeof id === 'string' && id.length > 0 && id.length <= 500)) throw Error('Invalid messages')
      await startup
      const result = await request('conversation.images', undefined, { taskID, messages: messageIDs }, 60_000)
      if (!Array.isArray(result)) throw Error('Invalid images')
      return result.filter((entry: any) => typeof entry?.id === 'string').map((entry: any) => ({ id: entry.id, imageDataURLs: images(entry.imageDataURLs) }))
    },
    /** A provider's saved model list for the task, read without discovery (conversation models --cached --provider). */
    async cachedModels(taskID: string, provider: string) {
      requireID(taskID)
      if (!['claude', 'codex', 'opencode'].includes(provider)) throw Error('Invalid provider')
      await startup
      const result = await request('conversation.models.cached', undefined, { taskID, provider }) as { models?: unknown }
      if (!Array.isArray(result?.models)) return []
      return result.models.flatMap((model: any) => typeof model?.id === 'string' && typeof model?.name === 'string' ? [{ id: model.id, name: model.name }] : [])
    },
    async toolCalls(taskID: string, group: { turnID: string; firstID: string; lastID: string; usesTimelineOrder: boolean }, offset: number) {
      requireID(taskID)
      const valid = (id: unknown) => typeof id === 'string' && id.length > 0 && id.length <= 500
      if (!group || !valid(group.turnID) || !valid(group.firstID) || !valid(group.lastID) || !Number.isInteger(offset) || offset < 0) {
        throw Error('Invalid tool call group')
      }
      await startup
      const result = await request('conversation.tool-calls', undefined, {
        taskID, turn: group.turnID, first: group.firstID, last: group.lastID, timelineOrder: group.usesTimelineOrder === true, offset: String(offset)
      }, 60_000) as { calls?: unknown; nextOffset?: unknown }
      if (!Array.isArray(result?.calls)) throw Error('Invalid tool calls')
      return { calls: result.calls.map(conversationActivity), nextOffset: number(result.nextOffset) }
    },
    /**
     * Follows the task's running turn, as a window that didn't send it does (conversation watch):
     * a turn a previous daemon held at a restart is waited for, and an idle task's next turn is
     * joined as it begins, so a turn a CLI send or a schedule starts streams from its first update.
     * Reports whether a turn was followed.
     */
    watchConversation(taskID: string, event: (update: ConversationEvent) => void) {
      requireID(taskID)
      let watch: ReturnType<typeof stream> | undefined
      let stopped = false
      return {
        stop: () => { stopped = true; watch?.stop() },
        watched: (async () => {
          await startup
          if (stopped) return false
          watch = stream('conversation.events.subscribe', { taskID, awaitHeldTurn: true, awaitNextTurn: true }, (type, payload) => {
            // "watching" says a running turn is followed, so a window opened mid-turn shows it as
            // responding before its next update arrives (a turn held by a tool sends none), and
            // "awaiting_turn" that a turn another process holds is waited for, so the window keeps
            // the output it streamed before its daemon died.
            event(conversationEvent(type, payload))
          })
          const result = await watch.done as { watched?: unknown } | null
          return result?.watched === true
        })()
      }
    },
    /** The standalone chat's task (chat open creates it once), whose transcript reads like any task's. */
    async standaloneChat(): Promise<string | null> {
      await startup
      try {
        return task(await request('chat.open')).id
      } catch {
        return null
      }
    },
    /**
     * The daemon's turn state (conversation runtime --watch), as the native window's
     * ConversationRuntime follows it: which tasks have a turn running and each conversation's
     * visible revision. Reconnects with backoff, like the store watch.
     */
    async watchRuntime(changed: (runtime: ConversationRuntime) => void) {
      let wait = 200
      for (let connection = 1; ; connection++) {
        await startup
        const start = Date.now()
        const watch = stream('conversation.runtime.subscribe', {}, (type, payload) => {
          if (type === 'runtime_state') changed(conversationRuntime(payload, connection))
        })
        await watch.done
        if (Date.now() - start > 5000) wait = 200
        await delay(wait)
        wait = Math.min(wait * 2, 5000)
      }
    },
    async watch(changed: () => void) {
      let wait = 200
      for (;;) {
        try {
          // Delegate startup locking and stale binary detection to the Swift launcher.
          startup = promisify(execFile)(join(bin, 'playhouse-cli'), ['status'], { env, timeout: 20000 })
          await startup
          startup = undefined
          const start = Date.now()
          try {
            // storeChanges: also writes no domain event names, such as a progress report.
            await request('events.subscribe', changed, { storeChanges: true })
          } finally {
            if (Date.now() - start > 5000) wait = 200
          }
        } catch (error) {
          console.warn(String(error))
        }
        changed()
        await delay(wait)
        wait = Math.min(wait * 2, 5000)
      }
    }
  }
}

/** The runtime snapshot's fields a transcript reads, keyed by task ID. */
export function conversationRuntime(value: unknown, connection = 1): ConversationRuntime {
  const record = (value && typeof value === 'object' ? value : {}) as Record<string, unknown>
  const ids = (list: unknown) => Array.isArray(list) ? list.filter((item): item is string => typeof item === 'string' && item.length <= 64) : []
  const counts = (map: unknown) => {
    const result: Record<string, number> = {}
    if (map && typeof map === 'object') {
      for (const [key, count] of Object.entries(map)) if (key.length <= 64 && Number.isFinite(count)) result[key] = Number(count)
    }
    return result
  }
  const goal = (record.goal && typeof record.goal === 'object' ? record.goal : {}) as Record<string, unknown>
  const revision = (value: unknown) => Number.isFinite(value) ? Number(value) : 0
  return {
    connection,
    activeTaskIDs: ids(record.activeTaskIDs),
    conversationRevisions: counts(record.conversationRevisions),
    unstreamedHistoryRevisions: counts(record.unstreamedHistoryRevisions),
    goal: {
      observedThreadIDs: ids(goal.observedThreadIDs),
      turnRevision: revision(goal.turnRevision),
      turnCompletedRevision: revision(goal.turnCompletedRevision)
    }
  }
}

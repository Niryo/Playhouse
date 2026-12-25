import { randomUUID } from 'node:crypto'
import { createConnection } from 'node:net'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import type { CatalogRender, Epic, Label, MemberTask, MoveOptions, Organize, Outcome, Schedule, ScheduleRequest, Settings, Task } from '../api'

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
  function request(command: string, changed?: () => void, args: Record<string, unknown> = {}, timeout = 15000): Promise<unknown> {
    return new Promise((resolve, reject) => {
      const id = randomUUID()
      const payload = Buffer.from(JSON.stringify({ version: 1, id, command, arguments: { ...args, ...fixture }, ...fields }))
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

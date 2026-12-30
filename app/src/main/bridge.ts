import { randomUUID } from 'node:crypto'
import { createConnection } from 'node:net'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { join } from 'node:path'
import { existsSync, statSync, realpathSync } from 'node:fs'
import { homedir } from 'node:os'
import { setTimeout as delay } from 'node:timers/promises'
import { monitorRequest, monitorResult } from './monitors'
import type {
  AsyncQuestion, CatalogRender, ConversationActivity, ConversationEvent, ConversationMessage, ConversationPage, ConversationRuntime, Epic, HistoryRequest,
  Label, LinkedPullRequest, MemberTask, MoveOptions, Organize, Outcome, PullRequestState, Schedule, ScheduleRequest,
  Settings, Task, TaskTodo, TokenUsage, WorkspaceOperation, WorkspaceSettings, Worktree, WorktreeSelector,
  PullRequestPlugins, ConversationOperation, TurnRequest, UserInputRequest, QueuedMessage, ModelOption, SlashEntry, SlashMenu,
  TurnResult,
  ChangeEntry, ChangeInventory, ChangeOperation, FileDiff, MonitorOperation, SchedulerAgent
} from '../api'

import type { GeneralSettings, SettingsOperation, SystemPrompt } from '../api'
import { generalSettings, settingsRequest, systemPrompts } from './settings'
import { tokenCounter, usageOperations } from './usage'
import { agentsOperations } from './agents'
import { pluginOperations } from './plugins'

import type { profile } from '../../profile.mjs'
import { panels } from './panels'
import { BridgeError, outcome } from './outcome'

/** The most interactions a catalog page replays (CatalogPage resets past it). */
export const maxCatalogEvents = 2000

const isID = (value: unknown) => typeof value === 'string' && /^[0-9A-Fa-f-]{36}$/.test(value)
/** The action a request carries (BridgeRequest.actionID): the click or key that started it, when it's a UUID. */
export const actionOf = (value: unknown): string | undefined =>
  typeof value === 'string' && /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/.test(value) ? value.toUpperCase() : undefined

/**
 * A window event the daemon records for it (diagnostics record): the composer's Send or Stop
 * press (ui.interaction.started, as PlayhouseDiagnostics.interaction records natively) or its
 * draft write requests (composer.draft), each a flat set of short string fields.
 */
export function windowDiagnostic(value: unknown): { event: string; fields: Record<string, string> } {
  const record = (value ?? {}) as Record<string, unknown>
  if (record.event !== 'ui.interaction.started' && record.event !== 'composer.draft') throw Error('Invalid diagnostic')
  const fields = record.fields && typeof record.fields === 'object' ? Object.entries(record.fields as Record<string, unknown>) : []
  if (fields.length > 24 || fields.some(([key, field]) => !/^[A-Za-z0-9._]{1,64}$/.test(key) || typeof field !== 'string' || field.length > 256)) {
    throw Error('Invalid diagnostic fields')
  }
  return { event: record.event, fields: Object.fromEntries(fields) as Record<string, string> }
}
const text = (value: unknown) => typeof value === 'string' && value ? value : undefined

/** A daemon refusal: its message, code and, for a move to Done it asks to confirm, its reason. */
export { BridgeError } from './outcome'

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

/** A worktree record (RepositoryWorktreeRecord), with what the native record derives from it. */
export function worktree(value: unknown): Worktree | undefined {
  const record = (value ?? {}) as Record<string, any>
  if (typeof record.repositoryPath !== 'string' || typeof record.worktreePath !== 'string' || typeof record.branch !== 'string') return undefined
  const isPending = record.isPending === true
  const number = Number.isInteger(record.pullRequestNumber) ? record.pullRequestNumber as number : undefined
  const url = typeof record.pullRequestURL === 'string' && /^https:\/\//.test(record.pullRequestURL) ? record.pullRequestURL as string : undefined
  const merged = record.isPullRequestMerged === true, closed = record.isPullRequestClosed === true
  const hasPullRequest = number !== undefined && url !== undefined
  return {
    repositoryPath: record.repositoryPath, worktreePath: record.worktreePath, branch: record.branch,
    branchFrom: typeof record.branchFrom === 'string' ? record.branchFrom : '', mergeTarget: text(record.mergeTarget),
    isPending, pullRequestNumber: hasPullRequest ? number : undefined, pullRequestURL: hasPullRequest ? url : undefined,
    isPullRequestMerged: merged, isPullRequestClosed: closed,
    // RepositoryWorktreeRecord.awaitsPullRequest
    awaitsPullRequest: !isPending && (!hasPullRequest || (closed && !merged)) && typeof record.pullRequestSkippedHead !== 'string'
  }
}
const worktrees = (value: unknown) => (Array.isArray(value) ? value : []).map(worktree).filter((item): item is Worktree => item !== undefined)

function linkedPullRequest(value: unknown): LinkedPullRequest | undefined {
  const record = (value ?? {}) as Record<string, any>
  if (!Number.isInteger(record.number) || typeof record.url !== 'string' || !/^https:\/\//.test(record.url)) return undefined
  return {
    number: record.number, url: record.url, repository: typeof record.repository === 'string' ? record.repository : '',
    merged: record.isPullRequestMerged === true, closed: record.isPullRequestClosed === true, problem: text(record.autopilotProblem)
  }
}

/** A probed pull request (PullRequestReviewState). */
function pullRequestState(value: unknown): PullRequestState | undefined {
  const record = (value ?? {}) as Record<string, any>
  const healths = ['green', 'red', 'pending', 'merged', 'closed']
  if (!Number.isInteger(record.number) || !healths.includes(record.health)) return undefined
  return {
    repositoryPath: typeof record.repositoryPath === 'string' ? record.repositoryPath : '',
    worktreePath: typeof record.worktreePath === 'string' ? record.worktreePath : '',
    number: record.number, url: text(record.url), merged: record.merged === true, closed: record.closed === true,
    hasConflicts: record.hasConflicts === true, headRefOid: text(record.headRefOid), localHeadOid: text(record.localHeadOid),
    health: record.health, linkOnly: record.linkOnly === true ? true : undefined, problem: text(record.problem)
  }
}

const paths = (value: unknown) => Array.isArray(value) ? value.filter((item): item is string => typeof item === 'string') : []
/** A folder path from the renderer: absolute, and short enough to be one. */
function requirePath(value: unknown, key = 'path'): string {
  if (typeof value !== 'string' || !value.startsWith('/') || value.length > 4096 || value.includes('\0')) throw Error(`Invalid ${key}`)
  return value
}
function selectorArguments(value: unknown): Record<string, unknown> {
  const selector = (value ?? {}) as WorktreeSelector
  const args: Record<string, unknown> = {}
  if (selector.worktreePath !== undefined) args.worktreePath = requirePath(selector.worktreePath, 'worktree')
  else args.repositoryPath = requirePath(selector.repositoryPath, 'repository')
  if (selector.worktreeBranch !== undefined) {
    if (typeof selector.worktreeBranch !== 'string' || selector.worktreeBranch.length > 1000) throw Error('Invalid worktree branch')
    args.worktreeBranch = selector.worktreeBranch
    // The branch tells a repository's worktrees apart; the bridge reads it with the repository.
    args.repositoryPath = requirePath(selector.repositoryPath, 'repository')
    delete args.worktreePath
  }
  return args
}
const field = (value: unknown, key: string, optional = false) => {
  if (optional && value === undefined) return undefined
  if (typeof value !== 'string' || value.length > 1000) throw Error(`Invalid ${key}`)
  return value
}
const modes = ['manual', 'pr', 'autopilot', 'merge']

/** Checks a repository, folder or pull request operation and returns its bridge command and arguments. */
export function workspaceRequest(operation: WorkspaceOperation): [string, Record<string, unknown>] {
  const value = (operation ?? {}) as Record<string, any>
  const taskID = () => {
    if (!isID(value.taskID)) throw Error('Invalid task')
    return value.taskID as string
  }
  const list = (key: string) => {
    const items = value[key]
    if (!Array.isArray(items) || items.length === 0 || items.length > 200) throw Error(`Invalid ${key}`)
    return items.map(item => requirePath(item, key))
  }
  switch (value.op) {
    case 'repository.restore': return ['task.repository.select', { taskID: taskID(), repositoryPaths: list('repositoryPaths') }]
    case 'repository.select': return ['task.repository.select', { taskID: taskID(), repositoryPaths: list('repositoryPaths') }]
    case 'repository.replace': return ['task.repository.replace', { taskID: taskID(), repositoryPaths: list('repositoryPaths') }]
    case 'repository.remove':
      // Every worktree of a repository is named by the repository alone, as `--repo <path>` does.
      return value.allWorktrees === true
        ? ['task.repository.remove', { taskID: taskID(), repositoryPath: requirePath((value.worktree as WorktreeSelector | undefined)?.repositoryPath, 'repository'), allWorktrees: true }]
        : ['task.repository.remove', { taskID: taskID(), ...selectorArguments(value.worktree), allWorktrees: false }]
    case 'repository.resolve': case 'repository.renew':
      return [`task.${value.op}`, { taskID: taskID(), ...selectorArguments(value.worktree) }]
    case 'repository.edit': {
      const mergeTarget = field(value.mergeTarget, 'merge target', true)
      return ['task.repository.edit', {
        taskID: taskID(), ...selectorArguments(value.worktree), branch: field(value.branch, 'branch'), branchFrom: field(value.branchFrom, 'branch from'),
        ...(mergeTarget ? { mergeTarget } : {})
      }]
    }
    case 'repository.add-worktree': {
      const branch = field(value.branch, 'branch', true)
      return ['task.repository.add-worktree', { taskID: taskID(), repositoryPath: requirePath(value.repositoryPath, 'repository'), ...(branch ? { branch } : {}) }]
    }
    case 'roots.set': return ['task.roots.set', { taskID: taskID(), roots: list('roots') }]
    case 'pr.create': return ['task.pr.create', { taskID: taskID() }]
    case 'pr.sync': return ['task.pr.sync', { taskID: taskID() }]
    case 'pr.mode':
      if (!modes.includes(value.mode)) throw Error('Invalid mode')
      return ['task.pr.mode.set', { taskID: taskID(), mode: value.mode === 'autopilot' ? 'green' : value.mode }]
    case 'settings.set-parent': return ['settings.set-parent', { path: requirePath(value.path) }]
    default: throw Error('Invalid operation')
  }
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

/** The most images a message carries (the native composer's limit). */
export const maxImages = 8
/** An encoded image's largest data URL: 10 MB of image, base64 encoded, plus its prefix. */
const maxImageURL = Math.ceil(10_000_000 / 3) * 4 + 64
const imageURL = /^data:image\/(png|jpeg|gif|webp|heic|tiff);base64,[A-Za-z0-9+/=]+$/
/** A message's images from the renderer: inline data URLs only, at most eight, each within 10 MB. */
function imageList(value: unknown): string[] {
  if (value === undefined) return []
  if (!Array.isArray(value) || value.length > maxImages ||
    !value.every(url => typeof url === 'string' && url.length <= maxImageURL && imageURL.test(url))) throw Error('Invalid images')
  return value as string[]
}
/** A message's text: a string up to a megabyte (task.draft.save's bound). */
function messageText(value: unknown, key = 'message'): string {
  if (typeof value !== 'string' || value.length > 1_000_000) throw Error(`Invalid ${key}`)
  return value
}
const conversationModes = ['default', 'plan']
const efforts = ['low', 'medium', 'high', 'xhigh']
const providers = ['codex', 'claude', 'opencode']
const goalActions = ['get', 'set', 'pause', 'resume', 'clear']
/** A queued message's or a question's ID: a UUID, or the provider's item ID. */
function itemID(value: unknown, key: string): string {
  if (typeof value !== 'string' || !value || value.length > 500) throw Error(`Invalid ${key}`)
  return value
}
/** A model ID as conversation.model.set takes it (ConversationManager.isValidModelID checks it again). */
function modelID(value: unknown): string {
  if (typeof value !== 'string' || !value || value.length > 200 || /\s/.test(value)) throw Error('Invalid model')
  return value
}

/** How long a request that changes the running turn may take: a stop waits for the provider to settle. */
const turnControlTimeout = 120_000

/** Checks a composer operation and returns its bridge command, arguments and timeout. */
export function conversationRequest(operation: ConversationOperation): [string, Record<string, unknown>, number] {
  const value = (operation ?? {}) as Record<string, any>
  if (!isID(value.taskID)) throw Error('Invalid task')
  const taskID = value.taskID as string
  switch (value.op) {
    case 'steer':
      // The composer queues a steer the turn missed itself (queueMissedSteer), as natively.
      return ['conversation.steer', { taskID, message: messageText(value.message), images: imageList(value.images), queueIfMissed: false, sentAt: Date.now() / 1000 }, turnControlTimeout]
    case 'queue': return ['conversation.queue', { taskID, message: messageText(value.message), images: imageList(value.images) }, 15_000]
    case 'queue.missed-steer': return ['conversation.queue.missed_steer', { taskID, message: messageText(value.message), images: imageList(value.images) }, turnControlTimeout]
    case 'queue.list': return ['conversation.queue.list', { taskID }, 15_000]
    case 'queue.edit': return ['conversation.queue.edit', { taskID, messageID: itemID(value.messageID, 'message'), message: messageText(value.message) }, 15_000]
    case 'queue.remove': return ['conversation.queue.remove', { taskID, messageID: itemID(value.messageID, 'message') }, 15_000]
    case 'queue.steer': return ['conversation.queue.steer', { taskID, messageID: itemID(value.messageID, 'message'), sentAt: Date.now() / 1000 }, turnControlTimeout]
    case 'stop': {
      const confirmation = value.confirmationID === undefined ? {} : { confirmationID: itemID(value.confirmationID, 'confirmation') }
      return ['conversation.stop', { taskID, ...confirmation }, turnControlTimeout]
    }
    // Discovery asks the provider, which can take a while on a cold start.
    case 'models': return ['conversation.models', { taskID }, 60_000]
    case 'models.cached': return ['conversation.models.cached', { taskID }, 15_000]
    case 'model.get': return ['conversation.model.get', { taskID }, 15_000]
    case 'model.set': return ['conversation.model.set', { taskID, modelID: modelID(value.modelID) }, 15_000]
    case 'effort.get': return ['conversation.effort.get', { taskID }, 15_000]
    case 'effort.set':
      if (!efforts.includes(value.effort)) throw Error('Invalid effort')
      return ['conversation.effort.set', { taskID, effort: value.effort }, 15_000]
    case 'provider.get': return ['conversation.provider.get', { taskID }, 15_000]
    // Capabilities ask each provider's CLI for its skills and servers.
    case 'provider.capabilities': return ['conversation.provider.capabilities', { taskID }, 60_000]
    case 'providers.list': return ['providers.list', {}, 15_000]
    case 'context-mode.get': return ['conversation.context-mode.get', { taskID }, 15_000]
    case 'context-mode.set':
      if (value.mode !== 'full' && value.mode !== 'optimized') throw Error('Invalid context mode')
      return ['conversation.context-mode.set', { taskID, mode: value.mode }, 15_000]
    case 'provider.set':
      if (!providers.includes(value.provider)) throw Error('Invalid provider')
      return ['conversation.provider.set', { taskID, provider: value.provider, remembersDefault: value.remembersDefault !== false }, turnControlTimeout]
    // An installer downloads the provider's CLI, which can take minutes.
    case 'providers.install':
      if (!providers.includes(value.provider)) throw Error('Invalid provider')
      return ['providers.install', { provider: value.provider }, 600_000]
    case 'goal': {
      if (!goalActions.includes(value.action)) throw Error('Invalid goal action')
      const objective = value.objective === undefined ? {} : { objective: messageText(value.objective, 'objective') }
      // A Claude goal's set and resume run the goal's turn and return when it ends.
      return ['conversation.goal', { taskID, action: value.action, observe: true, ...objective }, value.action === 'get' ? 15_000 : 0]
    }
    case 'answer-async': {
      if (!conversationModes.includes(value.mode)) throw Error('Invalid mode')
      if (!Array.isArray(value.answers) || value.answers.length > 50 || !value.answers.every((answer: unknown) => typeof answer === 'string' && answer.length <= 100_000)) {
        throw Error('Invalid answers')
      }
      return ['conversation.answer_async', {
        taskID, itemID: itemID(value.itemID, 'question'), answers: value.answers, mode: value.mode,
        historyLimit: '80', deferImages: true, deferToolCalls: true
      }, turnControlTimeout]
    }
    case 'answered-async': return ['conversation.answered_async', { taskID }, 15_000]
    case 'suggestion': return ['conversation.suggestion', { taskID }, 15_000]
    // Recovery starts the generated suggestion's call and answers at once (recoverPromptSuggestion).
    case 'suggestion.recover': return ['conversation.suggestion.recover', { taskID }, 15_000]
    case 'suggestion.dismiss': return ['conversation.suggestion.dismiss', { taskID }, 15_000]
    case 'mentions': return ['mentions.list', { taskID }, 30_000]
    case 'draft.save': {
      if (value.revision !== undefined && (typeof value.revision !== 'number' || !Number.isFinite(value.revision))) throw Error('Invalid draft revision')
      if (value.writeRevision !== undefined && (typeof value.writeRevision !== 'number' || !Number.isFinite(value.writeRevision))) throw Error('Invalid write revision')
      return ['task.draft.save', {
        taskID, prompt: messageText(value.prompt, 'draft'), images: imageList(value.images),
        ...(value.revision === undefined ? {} : { draftRevision: String(value.revision) }),
        ...(value.writeRevision === undefined ? {} : { writeRevision: String(value.writeRevision) })
      }, 15_000]
    }
    case 'draft.title': return ['task.draft.title', { taskID }, 15_000]
    case 'slash.list':
      return ['slash.list', {
        taskID, query: messageText(value.query, 'query'), draft: messageText(value.draft, 'draft'), complete: value.complete === true
      }, value.complete === true ? 60_000 : 30_000]
    case 'slash.run': {
      const name = value.command
      if (typeof name !== 'string' || !/^[a-z0-9][a-z0-9-]{0,63}$/i.test(name)) throw Error('Invalid command')
      return ['slash.run', {
        taskID, command: name, draft: messageText(value.draft, 'draft'),
        ...(value.item === undefined ? {} : { item: itemID(value.item, 'item') }),
        ...(value.button === undefined ? {} : { button: itemID(value.button, 'button') }),
        interactive: true
      }, 60_000]
    }
    default: throw Error('Invalid operation')
  }
}

/** Checks a request that runs a turn and returns its bridge command and arguments (each streams the turn's updates). */
export function turnRequest(request: TurnRequest): [string, Record<string, unknown>] {
  const value = (request ?? {}) as Record<string, any>
  if (!isID(value.taskID)) throw Error('Invalid task')
  const taskID = value.taskID as string
  // The window keeps its own paged transcript, so a finished turn brings back only its newest page.
  const page = { historyLimit: '80', deferImages: true, deferToolCalls: true }
  switch (value.op) {
    case 'send': {
      if (!conversationModes.includes(value.mode)) throw Error('Invalid mode')
      const submission = value.submission === undefined ? undefined : (() => {
        const record = value.submission as Record<string, unknown>
        const text = record?.text === undefined ? undefined : messageText(record.text, 'draft')
        const revision = record?.draftRevision
        if (revision !== undefined && (typeof revision !== 'number' || !Number.isFinite(revision))) throw Error('Invalid draft revision')
        return { ...(text === undefined ? {} : { text }), ...(revision === undefined ? {} : { draftRevision: revision }) }
      })()
      return ['conversation.send', {
        taskID, message: messageText(value.message), images: imageList(value.images), mode: value.mode, reportTurnStarting: true,
        ...(value.model === undefined ? {} : { model: modelID(value.model) }),
        ...(submission ? { composerSubmission: submission } : {}), ...page,
        // The standalone chat's Recalling chips and New page (ConversationManager.send's page bookkeeping).
        ...(value.contextPages === undefined ? {} : (() => {
          if (!Array.isArray(value.contextPages) || value.contextPages.length > 50) throw Error('Invalid pages')
          return { contextPages: value.contextPages.map((id: unknown) => itemID(id, 'page')) }
        })()),
        ...(value.newPage === true ? { newPage: true } : {})
      }]
    }
    case 'answer-user-input': {
      const answers = value.answers
      if (!answers || typeof answers !== 'object' || Array.isArray(answers) || Object.keys(answers).length > 50) throw Error('Invalid answers')
      for (const [key, list] of Object.entries(answers)) {
        if (key.length > 500 || !Array.isArray(list) || list.length > 50 || !list.every(answer => typeof answer === 'string' && answer.length <= 100_000)) {
          throw Error('Invalid answers')
        }
      }
      return ['conversation.answer_user_input', {
        taskID, requestID: itemID(value.requestID, 'request'), answers,
        ...(value.model === undefined ? {} : { model: modelID(value.model) })
      }]
    }
    case 'queue.retry': return ['conversation.queue.retry', { taskID, messageID: itemID(value.messageID, 'message') }]
    case 'suggestion.send':
      return ['conversation.suggestion.send', {
        taskID, ...(value.expectedWaitTurnID === undefined ? {} : { expectedWaitTurnID: itemID(value.expectedWaitTurnID, 'turn') }), ...page
      }]
    default: throw Error('Invalid operation')
  }
}

/** A question an agent asked (ConversationUserInputRequest), narrowed. */
export function userInputRequest(value: unknown): UserInputRequest | undefined {
  const record = (value ?? {}) as Record<string, any>
  if (typeof record.id !== 'string' || !Array.isArray(record.questions)) return undefined
  return {
    id: record.id, threadID: string(record.threadID) ?? '', isBlocking: record.isBlocking !== false,
    mode: record.mode === 'plan' ? 'plan' : 'default',
    questions: record.questions.filter((question: any) => typeof question?.id === 'string').map((question: any) => ({
      id: question.id, header: string(question.header) ?? '', question: string(question.question) ?? '',
      options: (Array.isArray(question.options) ? question.options : [])
        .filter((option: any) => typeof option?.label === 'string')
        .map((option: any) => ({ label: option.label, description: string(option.description) })),
      allowsOther: question.allowsOther === true, isSecret: question.isSecret === true
    }))
  }
}

/** A queued message (QueuedConversationMessage), narrowed. */
export function queuedMessage(value: unknown): QueuedMessage | undefined {
  const record = (value ?? {}) as Record<string, any>
  if (typeof record.id !== 'string' || typeof record.text !== 'string') return undefined
  const states = ['queued', 'dispatching', 'needsAction']
  return {
    id: record.id, text: record.text, imageDataURLs: images(record.imageDataURLs),
    state: states.includes(record.state) ? record.state : 'queued', asyncQuestionItemID: string(record.asyncQuestionItemID)
  }
}

/** A model option (ConversationModelOption), narrowed. */
export function modelOption(value: unknown): ModelOption | undefined {
  const record = (value ?? {}) as Record<string, any>
  if (typeof record.id !== 'string' || typeof record.name !== 'string') return undefined
  const supported = Array.isArray(record.supportedEfforts) ? record.supportedEfforts.filter((effort: unknown) => efforts.includes(effort as string)) : undefined
  return { id: record.id, name: record.name, isDefault: record.isDefault === true, supportedEfforts: supported?.length ? supported : undefined }
}

/** A composer operation's result, narrowed to what the composer reads. */
export function conversationResult(operation: string, value: unknown): unknown {
  const record = (value ?? {}) as Record<string, any>
  switch (operation) {
    case 'queue.list': return (Array.isArray(value) ? value : []).map(queuedMessage).filter(Boolean)
    case 'queue': case 'queue.edit': case 'queue.missed-steer': return queuedMessage(value) ?? null
    case 'models': case 'models.cached': return (Array.isArray(record.models) ? record.models : []).map(modelOption).filter(Boolean)
    case 'model.get': case 'model.set': return string(record.modelID) ?? null
    case 'effort.get': return efforts.includes(record.effort) ? record.effort : null
    case 'provider.get': return { provider: string(record.provider), supportsGoals: record.supportsGoals === true }
    case 'provider.set': case 'effort.set': case 'draft.save': case 'draft.title': return record.id ? task(value) : null
    case 'context-mode.get': return record.mode === 'optimized' ? 'optimized' : 'full'
    case 'context-mode.set': return null
    case 'provider.capabilities':
      return (Array.isArray(value) ? value : []).filter((item: any) => providers.includes(item?.provider)).map((item: any) => ({
        provider: item.provider, isAvailable: item.isAvailable === true, supportsGoals: item.supportsGoals === true,
        skills: Array.isArray(item.skills) ? item.skills.length : 0, mcpServers: Array.isArray(item.mcpServers) ? item.mcpServers.length : 0
      }))
    case 'providers.list':
      return (Array.isArray(value) ? value : []).filter((item: any) => providers.includes(item?.provider)).map((item: any) => ({
        provider: item.provider, productName: string(item.productName) ?? item.provider, isInstalled: item.isInstalled === true
      }))
    case 'providers.install':
      return providers.includes(record.provider)
        ? { provider: record.provider, productName: string(record.productName) ?? record.provider, isInstalled: record.isInstalled === true }
        : null
    case 'stop': return { interrupted: record.interrupted === true, confirmationID: string(record.confirmationID) }
    case 'steer': return { accepted: record.accepted === true, queued: record.queued === true }
    case 'queue.steer': return { text: string(record.text) ?? '', images: images(record.images), accepted: record.queued !== true }
    case 'answer-async': return { text: string(record.text) ?? '', queued: record.queued === true }
    case 'suggestion.recover': return { started: record.started === true }
    case 'answered-async': return (Array.isArray(record.itemIDs) ? record.itemIDs : []).filter((id: unknown) => typeof id === 'string')
    case 'suggestion':
      return value && typeof record.text === 'string' && record.text
        ? { text: record.text, source: ['native', 'inline', 'generated'].includes(record.source) ? record.source : 'generated', turnID: string(record.turnID) }
        : null
    case 'goal':
      return value && typeof record.objective === 'string'
        ? { objective: record.objective, status: string(record.status) ?? '', tokensUsed: number(record.tokensUsed), timeUsedSeconds: number(record.timeUsedSeconds) }
        : null
    case 'mentions': {
      const kinds = ['skill', 'mcp', 'agent', 'repository', 'task']
      return {
        items: (Array.isArray(record.items) ? record.items : []).filter((item: any) =>
          typeof item?.id === 'string' && kinds.includes(item.kind) && typeof item.handle === 'string').map((item: any) => ({
          id: item.id, kind: item.kind, handle: item.handle, title: string(item.title) ?? item.handle,
          detail: string(item.detail) ?? '', reference: string(item.reference) ?? item.handle
        })),
        recentIDs: (Array.isArray(record.recentIDs) ? record.recentIDs : []).filter((id: unknown) => typeof id === 'string')
      }
    }
    case 'slash.list': return slashMenu(value)
    case 'slash.run': {
      const outcome = (record.outcome ?? {}) as Record<string, any>
      return {
        text: string(outcome.text), notice: string(outcome.notice) ?? string(outcome.message),
        hostCalls: (Array.isArray(record.hostCalls) ? record.hostCalls : []).filter((call: any) => typeof call?.kind === 'string' && typeof call?.name === 'string')
          .map((call: any) => ({ kind: call.kind, name: call.name, arguments: call.arguments }))
      }
    }
    default: return value ?? null
  }
}

function slashEntry(value: unknown): SlashEntry | undefined {
  const record = (value ?? {}) as Record<string, any>
  if (typeof record.name !== 'string') return undefined
  return {
    name: record.name, title: string(record.title) ?? record.name, detail: string(record.detail) ?? string(record.description) ?? '',
    list: record.list === true, enabled: record.enabled !== false, plugin: string(record.pluginID) ?? string(record.plugin),
    icon: string(record.icon), disabledReason: string(record.disabledReason)
  }
}

/** The `/` menu (SlashCommandMenu), narrowed. */
export function slashMenu(value: unknown): SlashMenu {
  const record = (value ?? {}) as Record<string, any>
  const list = record.list && typeof record.list === 'object' ? record.list : undefined
  return {
    commands: (Array.isArray(record.commands) ? record.commands : []).map(slashEntry).filter((entry): entry is SlashEntry => entry !== undefined),
    // The listed command comes by name (SlashCommandMenu.command); an entry is accepted too.
    command: typeof record.command === 'string' && record.command
      ? { name: record.command, icon: string(record.commandIcon), title: record.command, detail: '', list: true, enabled: true }
      : slashEntry(record.command),
    filter: string(record.filter) ?? '',
    list: list ? {
      title: string(list.title) ?? '', empty: string(list.empty), noMatch: string(list.noMatch), pending: string(list.pending),
      items: (Array.isArray(list.items) ? list.items : []).filter((item: any) => typeof item?.id === 'string')
        .map((item: any) => ({
          id: item.id, title: string(item.title) ?? item.id, detail: string(item.detail) ?? string(item.subtitle), disabled: item.disabled === true,
          icon: string(item.icon), help: string(item.help),
          buttons: (Array.isArray(item.buttons) ? item.buttons : []).filter((button: any) => typeof button?.id === 'string' && typeof button?.label === 'string')
            .map((button: any) => ({
              id: button.id, label: button.label, help: string(button.help), icon: string(button.icon), text: string(button.text), style: string(button.style),
              disabled: button.disabled === true, destructive: button.destructive === true
            }))
        }))
    } : undefined
  }
}

/** A change's repository and relative path, checked before they reach the daemon. */
function changeArguments(value: unknown): { repository: string; path: string } {
  const record = (value ?? {}) as Record<string, unknown>
  const repository = requirePath(record.repository, 'repository')
  const path = record.path
  if (typeof path !== 'string' || !path || path.length > 4096 || path.startsWith('/') || path.includes('\0')) throw Error('Invalid path')
  return { repository, path }
}

function changeEntry(value: unknown): ChangeEntry | undefined {
  const record = (value ?? {}) as Record<string, unknown>
  const { repository, path, status, statusCode, group } = record
  if (typeof repository !== 'string' || typeof path !== 'string' || typeof status !== 'string' || typeof statusCode !== 'string') return undefined
  if (group !== 'unviewed' && group !== 'viewed') return undefined
  return {
    repository, path, originalPath: text(record.originalPath), status, statusCode, group,
    isUncommitted: record.isUncommitted === true, hasViewedSnapshot: record.hasViewedSnapshot === true
  }
}

export function changeInventory(value: unknown): ChangeInventory {
  const record = (value ?? {}) as Record<string, unknown>
  if (!Array.isArray(record.unviewed) || !Array.isArray(record.viewed)) throw Error('Invalid change list')
  const entries = (list: unknown[]) => list.map(changeEntry).filter((entry): entry is ChangeEntry => entry !== undefined)
  return { unviewed: entries(record.unviewed), viewed: entries(record.viewed), mergingRepositories: paths(record.mergingRepositories) }
}

export function fileDiff(value: unknown): FileDiff {
  const record = (value ?? {}) as Record<string, unknown>
  const { repository, path, group } = record
  if (typeof repository !== 'string' || typeof path !== 'string' || (group !== 'unviewed' && group !== 'viewed')) throw Error('Invalid diff')
  return {
    repository, path, group, original: string(record.original), modified: string(record.modified),
    isText: record.isText === true, message: text(record.message)
  }
}

/** TaskTerminalLaunch: the login shell, its arguments, Playhouse's variables and one pane per created worktree. */
export type TerminalLaunch = {
  directory: string; shell: string; arguments: string[]; environment: Record<string, string>
  panes: { repositoryPath: string; name: string; directory: string }[]
}

export function terminalLaunch(value: unknown): TerminalLaunch {
  const record = (value ?? {}) as Record<string, unknown>
  const shell = record.shell
  if (typeof shell !== 'string' || !shell.startsWith('/')) throw Error('Invalid terminal launch')
  const environment: Record<string, string> = {}
  for (const [name, setting] of Object.entries((record.environment ?? {}) as Record<string, unknown>)) {
    if (typeof setting === 'string' && /^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) environment[name] = setting
  }
  const panes = (Array.isArray(record.panes) ? record.panes : []).flatMap(item => {
    const pane = (item ?? {}) as Record<string, unknown>
    return typeof pane.directory === 'string' && pane.directory.startsWith('/') && typeof pane.name === 'string' &&
      typeof pane.repositoryPath === 'string' ? [{ repositoryPath: pane.repositoryPath, name: pane.name, directory: pane.directory }] : []
  })
  if (!panes.length) throw Error('Invalid terminal launch')
  return { directory: panes[0].directory, shell, arguments: paths(record.arguments), environment, panes }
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
    draftRevision: number(record.draftRevision),
    draftImageDataURLs: record.draftImageDataURLs == null ? undefined : images(record.draftImageDataURLs),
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
    existingConversation: record.existingConversation === true,
    worktrees: worktrees(record.repositoryWorktrees),
    pastWorktrees: worktrees(record.pastRepositoryWorktrees),
    linkedPullRequests: (Array.isArray(record.linkedPullRequests) ? record.linkedPullRequests : [])
      .map(linkedPullRequest).filter((item): item is LinkedPullRequest => item !== undefined),
    workspaceRoots: paths(record.workspaceRoots),
    scheduleSourceTaskID: isID(record.scheduleSourceTaskID) ? record.scheduleSourceTaskID as string : undefined,
    todos: todos(record.todos),
    pendingCommentCount: typeof record.pendingCommentCount === 'number' ? record.pendingCommentCount : 0,
    // The card's usage indicators: its token counter, and the conversation its CPU sample is keyed by.
    tokenCounter: tokenCounter(record.tokenCounter),
    conversationID: text(({ codex: record.codexThreadID, claude: record.claudeSessionID, opencode: record.openCodeSessionID } as Record<string, unknown>)[conversationProvider as string])
  }
}

const todoStatuses = ['pending', 'in_progress', 'completed', 'cancelled']
/** A task's todos (TaskTodo), dropping any the window couldn't show. */
function todos(value: unknown): TaskTodo[] {
  return (Array.isArray(value) ? value : []).flatMap((todo: any) =>
    Number.isInteger(todo?.id) && typeof todo.title === 'string' && todoStatuses.includes(todo.status)
      ? [{ id: todo.id, title: todo.title, status: todo.status }] : [])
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

/** Codex's asynchronous questions (ConversationAsyncQuestion), narrowed; undefined when the message asked none. */
export function asyncQuestions(value: unknown): AsyncQuestion[] | undefined {
  if (!Array.isArray(value)) return undefined
  return value.filter((question: any) => typeof question?.title === 'string').map((question: any) => ({
    title: question.title,
    options: Array.isArray(question.options) ? question.options.filter((option: unknown) => typeof option === 'string') : undefined
  }))
}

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
    turnTokenUsage: tokenUsage(record.turnTokenUsage), callTokenUsage: callUsage(record.callTokenUsage),
    asyncQuestions: asyncQuestions(record.asyncQuestions)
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
    input: string(record.input), output: string(record.output), resultNote: string(record.resultNote), afterMessageID: string(record.afterMessageID),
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
    task: record.task ? task(record.task) : undefined,
    pendingUserInputRequest: userInputRequest(record.pendingUserInputRequest),
    answeredAsyncQuestionIDs: (Array.isArray(record.answeredAsyncQuestionIDs) ? record.answeredAsyncQuestionIDs : []).filter((id: unknown) => typeof id === 'string'),
    submissionIsRecorded: typeof record.submissionIsRecorded === 'boolean' ? record.submissionIsRecorded : undefined,
    unrecordedSubmittedPrompt: string(record.unrecordedSubmittedPrompt)
  }
}

/** A live turn update (ConversationUpdate), narrowed to what the transcript follows. */
export function conversationEvent(type: string, value: unknown): ConversationEvent {
  const record = (value ?? {}) as Record<string, unknown>
  let activity: ConversationActivity | undefined
  try { activity = record.activity ? conversationActivity(record.activity) : undefined } catch {}
  return {
    type, text: string(record.text), itemID: string(record.itemID), phase: string(record.phase), message: string(record.message),
    taskStatus: string(record.taskStatus), activity, imageDataURLs: record.imageDataURLs ? images(record.imageDataURLs) : undefined,
    userInputRequest: userInputRequest(record.userInputRequest), asyncQuestions: asyncQuestions(record.asyncQuestions)
  }
}

/**
 * The executable a provider runs (CodexAppServerClient.findCodexExecutable, ClaudeCodeClient and
 * OpenCodeClient.findExecutable) identified as DaemonClient.checkModelCatalog does, or undefined
 * when it is not installed.
 */
export function executableVersion(provider: string, fixture: Record<string, string>, path: string): string | undefined {
  const home = homedir()
  const executable = (candidate: string) => { try { return statSync(candidate).isFile() && (statSync(candidate).mode & 0o111) !== 0 } catch { return false } }
  const onPath = (name: string) => path.split(':').filter(Boolean).map(entry => join(entry, name))
  let found: string | undefined
  if (provider === 'codex') {
    const override = fixture.__codexExecutable
    // ConversationProviderFixture.notInstalledOverride
    if (override === 'none') return undefined
    found = override && executable(override) ? override
      : [...onPath('codex'), '/opt/homebrew/bin/codex', '/usr/local/bin/codex', '/opt/local/bin/codex', `${home}/.local/bin/codex`, `${home}/.npm-global/bin/codex`].find(executable)
  } else if (provider === 'claude') {
    found = fixture.__claudeExecutable ?? [...onPath('claude'), `${home}/.local/bin/claude`, `${home}/.claude/local/claude`, '/opt/homebrew/bin/claude',
      '/usr/local/bin/claude', `${home}/.npm-global/bin/claude`].find(executable)
  } else if (provider === 'opencode') {
    found = fixture.__opencodeExecutable ?? [...onPath('opencode'), `${home}/.opencode/bin/opencode`, `${home}/.local/bin/opencode`, '/opt/homebrew/bin/opencode',
      '/usr/local/bin/opencode', `${home}/.npm-global/bin/opencode`, `${home}/.bun/bin/opencode`].find(executable)
  }
  if (!found || !executable(found)) return undefined
  try {
    const resolved = realpathSync(found)
    const info = statSync(resolved)
    return `${resolved}:${info.mtimeMs / 1000}:${info.size}`
  } catch {
    return undefined
  }
}

/** The update commands the window sends (UpdateController). */
const updateCommands = ['update.status', 'update.check', 'update.download', 'update.cancel', 'update.install', 'update.launched', 'update.dismiss-notice']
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
  /** The standalone chat, once a window opened it: task() reads its record with chat.open. */
  let chatID: string | undefined
  /**
   * The launcher's first `status`, which replaces a daemon an older binary left running before
   * anything reaches it (BridgeDaemonLauncher greets each socket once); unlike `startup`, a
   * reconnect never resets it.
   */
  let launch: Promise<unknown> | undefined
  // DaemonClient.warmModelCatalogs: each provider's model list is refreshed once the daemon first
  // runs, so a composer opened afterwards names its model from the cache.
  /**
   * Follows the task's turn on a fresh daemon after the one running the send went away (the
   * native send's `watch(taskID:awaitingHeldTurn:)`), retrying while the daemon restarts. Reports
   * whether a turn was followed.
   */
  async function followAfterDaemonLoss(taskID: string, event: (update: ConversationEvent) => void, stopped: () => boolean): Promise<boolean> {
    const deadline = Date.now() + 20_000
    while (!stopped() && Date.now() < deadline) {
      await delay(300)
      try { await startup } catch { continue }
      let refused = false
      const watch = stream('conversation.events.subscribe', { taskID, awaitHeldTurn: true }, (type, payload) => {
        if (type !== 'watching' && type !== 'awaiting_turn') event(conversationEvent(type, payload))
      }, error => { refused = error.code === 'invalid_argument' })
      const result = await watch.done as { watched?: unknown } | null
      // The daemon won't watch this conversation (the standalone chat, which is followed through its
      // history), so there is nothing to wait for. Any other error may pass while it restarts.
      if (refused) return false
      // No answer means the daemon is still restarting.
      if (result !== null) return result?.watched === true
    }
    return false
  }
  let warmed: Promise<unknown> | undefined
  function warmModelCatalogs() {
    warmed ??= Promise.allSettled(providers.map(provider => checkModelCatalog(provider, true)))
  }
  // DaemonClient.checkModelCatalog: the provider's executable is identified by its resolved path,
  // modification time and size; a launch refreshes the catalog, and so does a cached read once
  // the executable was replaced since it was last seen (an upgrade brings new models).
  const observedVersions = new Map<string, string>()
  const probes = new Map<string, Promise<void>>()
  function checkModelCatalog(provider: string, launching = false): Promise<void> {
    const running = probes.get(provider)
    if (running) return running
    const probe = (async () => {
      const version = executableVersion(provider, fixture, variables.PATH ?? process.env.PATH ?? '')
      if (!version) return
      const previous = observedVersions.get(provider)
      observedVersions.set(provider, version)
      if (!launching && (previous === undefined || previous === version)) return
      await request('monitor.models', undefined, { provider }, 120_000).catch(() => undefined)
    })().finally(() => probes.delete(provider))
    probes.set(provider, probe)
    return probe
  }
  // A development profile's provider fixtures, which the window's requests carry as the CLI's
  // BridgeClient and the native app's DaemonClient do, so its turns and the CLI's match.
  const variables = env as Record<string, string | undefined>
  const fixture: Record<string, string> = {}
  if ('defaultsSuite' in fields) {
    for (const [name, argument] of [['PLAYHOUSE_E2E_CODEX_EXECUTABLE', '__codexExecutable'],
      ['PLAYHOUSE_E2E_CLAUDE_EXECUTABLE', '__claudeExecutable'], ['PLAYHOUSE_E2E_OPENCODE_EXECUTABLE', '__opencodeExecutable']]) {
      if (variables[name]) fixture[argument] = variables[name]!
    }
    if (variables.PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR) fixture.__claudeConfigDirectory = variables.PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR
    // BridgeContract.updateOverrideArguments: a test's local release feed, listing, key and install
    // location, which only a test build's daemon honors.
    if (process.env.PLAYHOUSE_TEST_BUILD === '1') for (const [name, argument] of [['PLAYHOUSE_E2E_UPDATE_FEED_URL', '__updateFeedURL'], ['PLAYHOUSE_E2E_UPDATE_API_URL', '__updateReleaseAPIURL'],
      ['PLAYHOUSE_E2E_UPDATE_PUBLIC_KEY', '__updatePublicKey'], ['PLAYHOUSE_E2E_UPDATE_TARGET_APP', '__updateTargetApp']]) {
      if (variables[name]) fixture[argument] = variables[name]!
    }
    // A test's installer fixture, which the daemon runs instead of the network installer only in a test bundle.
    if (variables.PLAYHOUSE_E2E_PROVIDER_INSTALLER) fixture.__providerInstaller = variables.PLAYHOUSE_E2E_PROVIDER_INSTALLER
  }
  // The caller's provider homes, as DaemonClient sends them, so a window and the CLI read the
  // same Codex threads and Claude sessions (a side chat's fork, say) instead of each its own.
  for (const [name, argument] of [['CODEX_HOME', '__codexHome'], ['CLAUDE_CONFIG_DIR', '__claudeConfigDirectory']]) {
    // A development profile's own Claude configuration (above) stays the one its turns use.
    if (variables[name]) fixture[argument] ??= variables[name]!
  }
  // BridgeContract.environmentNamesToForward: the session's names and, from a development
  // profile, its PLAYHOUSE_E2E_* overrides, which the daemon applies to work a request starts
  // (a pull request mode's follow-up polls, for one) after checking its own identity.
  const sessionNames = ['HOME', 'LANG', 'LOGNAME', 'PATH', 'SHELL', 'SSH_AUTH_SOCK', 'TMPDIR', 'USER', '__CF_USER_TEXT_ENCODING',
    ...(process.platform === 'linux' ? ['XDG_DATA_HOME', 'XDG_RUNTIME_DIR'] : [])]
  const environment = Object.fromEntries(Object.entries(variables).filter((entry): entry is [string, string] =>
    typeof entry[1] === 'string' && (sessionNames.includes(entry[0]) || ('defaultsSuite' in fields && entry[0].startsWith('PLAYHOUSE_E2E_')))))
  function request(command: string, changed?: () => void, args: Record<string, unknown> = {}, timeout = 15000, actionID?: string, ask?: (id: string, question: unknown) => Promise<boolean>): Promise<unknown> {
    return new Promise((resolve, reject) => {
      const id = randomUUID()
      // The window is a GUI runtime, as DaemonClient's requests say: the daemon then follows the
      // Goal turns and Codex threads the window reads and sets (observesGoalTurns, observe).
      const payload = Buffer.from(JSON.stringify({ version: 1, id, command, ...(actionID ? { actionID } : {}), arguments: { ...args, ...fixture, __guiRuntime: true }, environment, ...fields }))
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
              if (ask && value.type === 'slash_confirm' && typeof value.payload?.questionID === 'string') {
                const { questionID, question } = value.payload
                void ask(questionID, question).then(answer => request('plugin.surface.confirm', undefined, { questionID, answer }))
                  .catch(error => client.destroy(error))
              }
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
  function stream(command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void,
    failed?: (error: BridgeError) => void, actionID?: string) {
    let client: ReturnType<typeof createConnection> | undefined
    let stopped = false
    let connected = false
    const done = new Promise<unknown>(resolve => {
      const id = randomUUID()
      const payload = Buffer.from(JSON.stringify({ version: 1, id, command, ...(actionID ? { actionID } : {}), arguments: { ...args, ...fixture }, environment, ...fields }))
      const header = Buffer.alloc(4)
      header.writeUInt32BE(payload.length)
      client = createConnection(socket)
      let buffer = Buffer.alloc(0)
      client.on('error', () => resolve(null))
      client.on('close', () => resolve(null))
      client.on('connect', () => { connected = true; client!.write(Buffer.concat([header, payload])) })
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
            if (value.ok !== true) failed?.(new BridgeError(text(value.error?.message) ?? 'Bridge request failed', text(value.error?.code), text(value.error?.reason)))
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
    /** `connected()`: the request reached the daemon (a refused connection never did). */
    return { done, stop: () => { stopped = true; client?.destroy() }, connected: () => connected }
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
  // Token Stats, the raw input sheet and the card's usage indicators (usage.ts). A development
  // profile names the provider session folders its fixture turns wrote, as the native window's
  // DaemonClient does from CODEX_HOME and PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR.
  const sessionHomes: Record<string, string> = {}
  if ('defaultsSuite' in fields) {
    if (variables.CODEX_HOME) sessionHomes.__codexHome = variables.CODEX_HOME
    if (variables.PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR) sessionHomes.__claudeConfigDirectory = variables.PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR
  }
  const usage = usageOperations(request, stream, async () => { await startup }, sessionHomes, outcome)
  // The board sidebar's Agents info section: plan usage and accounts (agents.ts).
  const agents = agentsOperations(request, stream, async () => { await startup }, outcome)
  // Installed plugins: the registry, the Plugins menu's commands and the live surfaces (plugins.ts).
  const plugins = pluginOperations(request, stream, async () => { await startup }, outcome)

  return {
    /** The conversation panels' operations (artifacts, comments, side chats, chat pages and bubbles). */
    panels: panels(async (command, args = {}, timeout = 15_000) => {
      await startup
      return request(command, undefined, args, timeout)
    }, async (command, args, event) => {
      await startup
      let error: BridgeError | undefined
      const watch = stream(command, args, event, failure => { error = failure })
      const result = await watch.done
      if (error) throw error
      if (result === null) throw Error('The daemon stopped answering.')
      return result
    }),
    ...usage,
    ...agents,
    ...plugins,
    /** The Skills, Rules & MCP page's commands, which skills.ts checks before they get here. */
    skills: {
      call: async (command: string, args: Record<string, unknown>, timeout = 30_000) => {
        await startup
        return request(command, undefined, args, timeout)
      },
      stream: async (command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void) => {
        await startup
        let error: BridgeError | undefined
        const result = await stream(command, args, event, failure => { error = failure }).done
        if (error) throw error
        if (result === null) throw Error('The daemon stopped answering.')
        return result
      }
    },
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
          allowDiscardingUncommittedChanges: options.allowDiscardingUncommittedChanges === true,
          skipMergeVerification: options.skipMergeVerification === true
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
    /** A Monitors popover operation (monitor list, create, edit, …) through the daemon's MonitorManager. */
    monitor(operation: MonitorOperation): Promise<Outcome<unknown>> {
      return outcome(async () => {
        // A refused operation is an outcome the popover shows, not a rejected call.
        const [command, args] = monitorRequest(operation)
        await startup
        // Listing models can refresh a provider's catalog, which takes as long as its CLI does.
        const result = await request(command, undefined, args, command === 'monitor.models' ? 120_000 : 15_000)
        return monitorResult((operation as { op?: unknown }).op, result)
      })
    },
    /** The login item that runs schedules and monitors while the app is closed (schedule agent). */
    async schedulerAgent(): Promise<SchedulerAgent> {
      await startup
      const result = await request('schedule.agent') as Record<string, unknown> | null
      return { status: text(result?.status) ?? 'unavailable', needsLoginItemsApproval: result?.needsLoginItemsApproval === true }
    },
    /**
     * Calls `changed` after each burst of monitor changes, as the native Monitors sidebar observes
     * MonitorChanges, and once on each new daemon connection (a restart can have changed them).
     * Reconnects with backoff, like the store watch.
     */
    async watchMonitors(changed: () => void) {
      let wait = 200
      for (;;) {
        await startup
        const start = Date.now()
        const watch = stream('events.subscribe', { monitorChanges: true, domainEvents: false }, type => { if (type === 'monitors_changed') changed() })
        changed()
        await watch.done
        if (Date.now() - start > 5000) wait = 200
        await delay(wait)
        wait = Math.min(wait * 2, 5000)
      }
    },
    async importConversation(path: string): Promise<string> {
      await startup
      const summary = await request('task.import-conversation', undefined, { path }, 300000)
      if (typeof summary !== 'string') throw Error('Invalid conversation import response')
      return summary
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
        // task.get reads board tasks only; the standalone chat's record comes from chat.open.
        if (taskID.toLowerCase() === chatID?.toLowerCase()) {
          const chat = task(await request('chat.open'))
          return chat.id.toLowerCase() === taskID.toLowerCase() ? chat : null
        }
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
    /** Settings ▸ General and System Prompts (main/settings.ts), through the same settings manager as the CLI. */
    async generalSettings(): Promise<GeneralSettings> {
      await startup
      return generalSettings(await request('settings.get'))
    },
    async systemPrompts(): Promise<SystemPrompt[]> {
      await startup
      return systemPrompts(await request('settings.prompts'))
    },
    changeSetting(operation: SettingsOperation): Promise<Outcome<unknown>> {
      const [command, args] = settingsRequest(operation)
      return outcome(async () => {
        await startup
        return await request(command, undefined, args)
      })
    },
    async workspaceSettings(): Promise<WorkspaceSettings> {
      await startup
      const result = await request('settings.get') as Record<string, unknown>
      return {
        parentFolder: result?.defaultParentAvailable === true ? text(result.defaultParentFolder) : undefined,
        lastSelectedRepositories: paths(result?.lastSelectedRepositories)
      }
    },
    async suggestedRepositories(parent: string): Promise<string[]> {
      requirePath(parent, 'folder')
      await startup
      const result = await request('workspace.suggest', undefined, { parent }, operationTimeout) as { repositories?: unknown }
      return paths(result?.repositories)
    },
    async recentRepositories(taskID: string): Promise<string[]> {
      requireID(taskID)
      await startup
      const result = await request('task.repository.recent', undefined, { taskID }) as { repositories?: unknown }
      return paths(result?.repositories)
    },
    /** A repository, folder or pull request change from the conversation or a card, as the CLI runs it. */
    workspace(operation: WorkspaceOperation): Promise<Outcome<Task | unknown>> {
      const [command, args] = workspaceRequest(operation)
      return outcome(async () => {
        await startup
        if (operation.op === 'repository.restore') {
          // As the native New Task: a saved repository whose folder is gone is skipped.
          const available = (args.repositoryPaths as string[]).filter(path => existsSync(join(path, '.git')))
          if (!available.length) return null
          args.repositoryPaths = available
        }
        const result = await request(command, undefined, args, operationTimeout) as Record<string, unknown>
        // Repository changes answer with the task; the rest with their own results.
        return result && typeof result === 'object' && isID(result.id) && typeof result.title === 'string' ? task(result) : result
      })
    },
    /** The task's Git changes, as the Changes section and the CLI read them (task changes list). */
    changes(taskID: string): Promise<Outcome<ChangeInventory>> {
      requireID(taskID)
      return outcome(async () => {
        await startup
        return changeInventory(await request('task.changes.list', undefined, { taskID }, operationTimeout))
      })
    },
    changeDiff(taskID: string, entry: { repository: string; path: string; group: string }): Promise<Outcome<FileDiff>> {
      requireID(taskID)
      const args = changeArguments(entry)
      if (entry?.group !== 'unviewed' && entry?.group !== 'viewed') throw Error('Invalid change group')
      return outcome(async () => {
        await startup
        return fileDiff(await request('task.changes.diff', undefined, { taskID, ...args, group: entry.group }, operationTimeout))
      })
    },
    changeOperation(operation: ChangeOperation): Promise<Outcome<unknown>> {
      requireID(operation?.taskID)
      const args = operation.op === 'mark-all-viewed' ? {} :
        operation.op === 'mark-viewed' || operation.op === 'mark-unviewed' ? changeArguments(operation) : undefined
      if (!args) throw Error('Invalid operation')
      return outcome(async () => {
        await startup
        return request(`task.changes.${operation.op}`, undefined, { taskID: operation.taskID, ...args }, operationTimeout)
      })
    },
    /** The built-in Changes section's saved `collapsed` state, shared with the native app. */
    async changesCollapsed(): Promise<boolean> {
      await startup
      const result = await request('plugin.state.get', undefined, { pluginID: 'changes' }) as { state?: Record<string, unknown> }
      return result?.state?.collapsed === true
    },
    setChangesCollapsed(collapsed: boolean): Promise<Outcome<unknown>> {
      if (typeof collapsed !== 'boolean') throw Error('Invalid state')
      return outcome(async () => {
        await startup
        return request('plugin.state.set', undefined, { pluginID: 'changes', key: 'collapsed', value: collapsed })
      })
    },
    /** How the task's terminal starts its shells (task terminal); a refusal is thrown as a BridgeError. */
    async terminalLaunch(taskID: string): Promise<TerminalLaunch> {
      requireID(taskID)
      await startup
      return terminalLaunch(await request('task.terminal', undefined, { taskID }))
    },
    pullRequestStatus(taskID: string): Promise<Outcome<PullRequestState[]>> {
      requireID(taskID)
      return outcome(async () => {
        await startup
        const result = await request('task.pr.status', undefined, { taskID, shared: true }, operationTimeout)
        if (!Array.isArray(result)) throw Error('Invalid pull request status')
        return result.map(pullRequestState).filter((item): item is PullRequestState => item !== undefined)
      })
    },
    async pullRequestModes(): Promise<PullRequestPlugins> {
      await startup
      type State = { state?: Record<string, unknown>; enabled?: boolean }
      const [mode, links] = await Promise.all([
        request('plugin.state.get', undefined, { pluginID: 'pull-request-mode' }) as Promise<State>,
        request('plugin.state.get', undefined, { pluginID: 'pull-requests' }) as Promise<State>
      ])
      const modes: Record<string, string> = {}
      for (const [key, value] of Object.entries(mode?.state ?? {})) if (typeof value === 'string') modes[key] = value
      // The card mounts each built-in plugin only while it is enabled, as PluginSlot does.
      return { modes, modeEnabled: mode?.enabled !== false, linksEnabled: links?.enabled !== false }
    },
    /**
     * An update command (UpdateController's), with update.download's progress. A daemon that is
     * stopping (an installer stopped it, or `daemon shutdown`) refuses it as exiting without running
     * it, so it is sent again, as BridgeDaemonLauncher.shouldRetry sends the CLI's, to the daemon
     * that follows, which the Swift launcher starts.
     */
    async update(command: string, args: Record<string, unknown> = {}, progress?: (fraction: number) => void): Promise<unknown> {
      if (!updateCommands.includes(command)) throw Error('Invalid update command')
      const deadline = Date.now() + 20_000
      for (let attempt = 0; ; attempt++) {
        try {
          // The first attempt goes to the daemon now rather than after a reconnect the window's
          // watch has started, as the native window's request does: a daemon that is exiting
          // refuses it, and it is sent again to the daemon that follows. It still waits for the
          // launch's greeting, so an older binary's daemon never answers it. A download waits for
          // the reconnect too: a stream that never connected ends without a refusal to retry on.
          await (attempt > 0 || command === 'update.download' ? startup : launch)
          if (command !== 'update.download') return await request(command, undefined, args, 60_000)
          let failure: { message: string; code?: string } | undefined
          const download = stream(command, args, (type, payload) => {
            const fraction = (payload as { progress?: unknown } | undefined)?.progress
            if (type === 'update_progress' && typeof fraction === 'number' && Number.isFinite(fraction)) progress?.(fraction)
          }, error => { failure = error })
          const result = await download.done
          if (result !== null) return result
          throw failure ? new BridgeError(failure.message, failure.code) : Error('Bridge closed')
        } catch (error) {
          const refused = error instanceof BridgeError && error.code === 'daemon_exiting'
          // A refused request never ran; one whose daemon went away before answering may have.
          const unreachable = !(error instanceof BridgeError) && /ECONNREFUSED|ENOENT/.test(String((error as { code?: string })?.code ?? error))
          if (!(refused || unreachable) || Date.now() > deadline) throw error
          await delay(100)
          startup = promisify(execFile)(join(bin, 'playhouse-cli'), ['status'], { env, timeout: 20000 }).catch(() => undefined)
        }
      }
    },
    /** An app event for the daemon's plugin services: the pull request mode follows Green and Merge tasks on app.focus. */
    async appEvent(name: 'app.focus' | 'app.launched'): Promise<void> {
      await startup
      await request('plugin.event', undefined, { name })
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
        errors: result.errors ?? [], commits: result.commits ?? [], log: result.log ?? [],
        atomSchema: result.atomSchema ?? {}, commonProps: result.commonProps ?? []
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
      const messageID = (key: 'before' | 'after' | 'page') => {
        const id = value[key]
        if (id === undefined) return undefined
        if (typeof id !== 'string' || !id || id.length > 500) throw Error('Invalid message')
        return id
      }
      if (!Number.isInteger(limit) || limit < 1 || limit > historyPageLimit) throw Error('Invalid page')
      const before = messageID('before'), after = messageID('after'), page = messageID('page')
      if ([before, after, page].filter(Boolean).length > 1) throw Error('Invalid page')
      const check = value.checkSubmission === undefined ? {} : {
        checkSubmission: messageText(value.checkSubmission, 'submission'),
        ...(value.submittedAfter === undefined ? {} : { submittedAfter: itemID(value.submittedAfter, 'message') })
      }
      return outcome(async () => {
        await startup
        return conversationPage(await request('conversation.history', undefined, {
          taskID, limit: String(limit), deferImages: true, deferToolCalls: true, presentation: true, includeTask: value.includeTask === true,
          ...(before ? { before } : {}), ...(after ? { after } : {}), ...(page ? { page } : {}), ...check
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
     * A subagent's own conversation, read only (conversation subagent-history): Codex's child
     * thread, OpenCode's child session or Claude Code's sidechain file, as the agent's window reads it.
     */
    async subagentHistory(taskID: string, activity: ConversationActivity): Promise<ConversationPage> {
      requireID(taskID)
      const record = (activity ?? {}) as Record<string, unknown>
      const field = (key: string) => typeof record[key] === 'string' && (record[key] as string).length <= 1_000_000 ? record[key] as string : undefined
      if (!field('id') || !field('title') || field('detail') === undefined || !field('status') || !field('childThreadID')) throw Error('Invalid subagent')
      const sent: Record<string, unknown> = {}
      for (const key of ['id', 'title', 'detail', 'status', 'childThreadID', 'agentPath', 'model', 'reasoningEffort', 'toolKind', 'server', 'tool', 'turnID']) {
        if (field(key) !== undefined) sent[key] = field(key)
      }
      if (number(record.durationMs) !== undefined) sent.durationMs = Math.round(number(record.durationMs)!)
      await startup
      return conversationPage(await request('conversation.subagent_history', undefined, { taskID, activity: sent }, 60_000))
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
    /** A composer operation (steer, queue, stop, model, effort, provider, goal, draft …), as the CLI runs it. */
    conversation(operation: ConversationOperation, ask?: (id: string, question: unknown) => Promise<boolean>): Promise<Outcome<unknown>> {
      const [command, args, timeout] = conversationRequest(operation)
      return outcome(async () => {
        await startup
        // The cached list waits (briefly) for the launch's refresh, as the native window reads it after.
        if (operation.op === 'models.cached' && warmed) await Promise.race([warmed, delay(10_000)])
        if (operation.op === 'models.cached' && operation.provider && providers.includes(operation.provider)) {
          await Promise.race([checkModelCatalog(operation.provider), delay(30_000)])
        }
        // A request with no time limit (a Claude goal's turn) streams events until it ends.
        return conversationResult(operation.op, await request(command, timeout === 0 ? () => {} : undefined, args, timeout || 15_000,
          actionOf((operation as { actionID?: unknown }).actionID), ask))
      })
    },
    /**
     * Runs a turn the composer started, as the native window's send does (RemoteConversationManager):
     * its updates go to `event` (turn_starting first, then the turn's), and `done` resolves with
     * the newest history page or the daemon's refusal. `stop()` only stops listening.
     */
    runTurn(turn: TurnRequest, event: (update: ConversationEvent) => void) {
      const [command, args] = turnRequest(turn)
      let watch: ReturnType<typeof stream> | undefined
      let stopped = false
      const done = (async (): Promise<TurnResult> => {
        try {
          await startup
        } catch (error) {
          return { ok: false, message: error instanceof Error ? error.message : String(error) }
        }
        if (stopped) return { ok: false, message: 'Stopped' }
        let failure: { message: string; code?: string } | undefined
        let result: Record<string, unknown> | null
        // DaemonClient starts the daemon a request needs: a send made while the daemon restarts
        // (the store watch starts the next one) never reached it, so it waits for that daemon.
        const restartDeadline = Date.now() + 20_000
        for (;;) {
          watch = stream(command, args, (type, payload) => event(conversationEvent(type, payload)), error => { failure = error },
            actionOf((turn as { actionID?: unknown }).actionID))
          result = await watch.done as Record<string, unknown> | null
          if (result !== null || failure || watch.connected() || stopped || Date.now() > restartDeadline) break
          await delay(300)
          try { await startup } catch {}
        }
        if (failure) return { ok: false, message: failure.message, code: failure.code }
        if (result === null) {
          // RemoteConversationManager.send: the agent outlives its daemon, so the fresh daemon
          // (which the store watch starts) reattaches a turn still running, or follows it once
          // the process still holding it lets go, and this send continues by following it.
          if (turn.op === 'send' && !stopped && await followAfterDaemonLoss(turn.taskID, event, () => stopped)) return { ok: true, value: {} }
          return { ok: false, message: 'The connection to Playhouse closed before the turn ended.', code: 'bridge_closed' }
        }
        let page: ConversationPage | undefined
        try { page = Array.isArray(result?.messages) ? conversationPage(result) : undefined } catch {}
        return { ok: true, value: { page, accepted: result?.accepted === true || result?.retried === true || undefined } }
      })()
      return { done, stop: () => { stopped = true; watch?.stop() } }
    },
    /** Records a window event (windowDiagnostic) under `actionID`, best effort: a log line never fails the action. */
    async recordDiagnostic(value: unknown, actionID?: unknown): Promise<void> {
      const { event, fields } = windowDiagnostic(value)
      await startup
      try { await request('diagnostics.record', undefined, { event, fields }, 5_000, actionOf(actionID)) } catch {}
    },
    /** The standalone chat's task (chat open creates it once), whose transcript reads like any task's. */
    async standaloneChat(): Promise<string | null> {
      await startup
      try {
        chatID = task(await request('chat.open')).id
        return chatID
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
          const own = startup = promisify(execFile)(join(bin, 'playhouse-cli'), ['status'], { env, timeout: 20000 })
          launch ??= own.catch(() => undefined)
          await own
          // A request's own retry may have started a newer one meanwhile.
          if (startup === own) startup = undefined
          warmModelCatalogs()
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
      turnCompletedRevision: revision(goal.turnCompletedRevision),
      turnCompletedTurnID: typeof goal.turnCompletedTurnID === 'string' && goal.turnCompletedTurnID.length <= 256 ? goal.turnCompletedTurnID : undefined,
      stateRevision: revision(goal.stateRevision),
      stateThreadID: typeof goal.stateThreadID === 'string' && goal.stateThreadID.length <= 256 ? goal.stateThreadID : undefined
    },
    waitingReplyTurns: Object.fromEntries(Object.entries(record.waitingReplyTurns && typeof record.waitingReplyTurns === 'object' ? record.waitingReplyTurns : {})
      .filter((entry): entry is [string, string] => entry[0].length <= 64 && typeof entry[1] === 'string' && entry[1].length <= 256)),
    activeTurnGenerations: Object.fromEntries(Object.entries(record.activeTurnGenerations && typeof record.activeTurnGenerations === 'object'
      ? record.activeTurnGenerations as Record<string, unknown> : {})
      .filter((entry): entry is [string, string] => entry[0].length <= 64 && typeof entry[1] === 'string' && entry[1].length <= 64))
  }
}

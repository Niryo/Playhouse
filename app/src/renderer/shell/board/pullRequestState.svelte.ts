/**
 * What every card showing a task shares about its pull requests, kept across card rebuilds as the
 * native plugin keeps its static probes: the last probe, an alerted failure, a create or sync in
 * flight, the list's open state, and the pull request modes (the pull-request-mode plugin's state,
 * read once and again on the daemon's change events).
 */
import type { PullRequestMode, PullRequestState, Task } from '../../../api'
import { shouldProbe } from './pullRequests'

type Probe = {
  states?: PullRequestState[]; alerted?: string; creating: boolean; syncing: boolean; listOpen: boolean
  attemptedSync?: string; pollScheduled: boolean; lastProbe: number; probing: boolean
}

const probes = $state<Record<string, Probe>>({})
const idle: Readonly<Probe> = Object.freeze({ creating: false, syncing: false, listOpen: false, pollScheduled: false, lastProbe: 0, probing: false })
/** A task's shared state to change, created on first use (never from a template or `$derived`). */
export function probeOf(taskID: string): Probe {
  probes[taskID] ??= { ...idle }
  return probes[taskID]
}
/** A task's shared state to read, which views may call while rendering. */
export function probeState(taskID: string): Readonly<Probe> {
  return probes[taskID] ?? idle
}

/**
 * The saved modes by task ID, a choice not yet saved, which the pill shows at once, and whether
 * the pull-request-mode and pull-requests plugins are enabled (a disabled one isn't mounted).
 */
export const modes = $state<{
  saved: Record<string, string>; pending: Record<string, PullRequestMode>; modeEnabled: boolean; linksEnabled: boolean
}>({ saved: {}, pending: {}, modeEnabled: true, linksEnabled: true })
let modesLoaded = false
let modesTimer: ReturnType<typeof setTimeout> | undefined
async function loadModes() {
  const plugins = await window.playhouse.pullRequestModes().catch(() => undefined)
  if (!plugins) return
  modes.saved = plugins.modes
  modes.modeEnabled = plugins.modeEnabled
  modes.linksEnabled = plugins.linksEnabled
  for (const taskID of Object.keys(modes.pending)) delete modes.pending[taskID]
}
/** Starts reading the modes, once, and again shortly after each change the daemon reports. */
export function watchModes() {
  if (modesLoaded) return
  modesLoaded = true
  void loadModes()
  window.playhouse.onChange(() => {
    clearTimeout(modesTimer)
    modesTimer = setTimeout(() => void loadModes(), 150)
  })
}

export type Alerter = (title: string, message: string) => void

/** PullRequestModePlugin.choose: the same value `task pr mode set` saves; a refusal is alerted and undone. */
export async function chooseMode(task: Task, mode: PullRequestMode, alert: Alerter) {
  modes.pending[task.id] = mode
  const result = await window.playhouse.workspace({ op: 'pr.mode', taskID: task.id, mode })
  if (!result.ok) {
    delete modes.pending[task.id]
    alert("Couldn't change the pull request mode", result.message)
    return
  }
  await loadModes()
}

/** The create button: task pr create, its failure alerted. */
export async function createPullRequests(task: Task, alert: Alerter) {
  const probe = probeOf(task.id)
  if (probe.creating) return
  probe.creating = true
  const result = await window.playhouse.workspace({ op: 'pr.create', taskID: task.id })
  probe.creating = false
  if (!result.ok && result.code !== 'not_found') alert('Pull request operation failed', result.message)
}

/**
 * PluginThrottle: a probe runs at once, or, while one runs or the last started within the cooldown
 * (20 seconds; tests shorten it with PLAYHOUSE_E2E_PR_CHECK_COOLDOWN_SECONDS), exactly once more
 * when it allows, with the latest call's task. Polls wait three minutes while checks run
 * (PLAYHOUSE_E2E_PR_AUTOPILOT_POLL_SECONDS in tests, as the autopilot's own passes do).
 */
let cooldown = 20_000
let pollInterval = 180_000
const cooldownRead = window.playhouse.windowInfo()
  .then(info => { cooldown = info.prCheckCooldownSeconds * 1000; pollInterval = info.prPollSeconds * 1000 }, () => undefined)
type Call = { task: Task; current: () => Task | undefined; alert: Alerter }
const latestCalls: Record<string, Call> = {}
const trailingTimers: Record<string, ReturnType<typeof setTimeout>> = {}
const pendingCalls = new Set<string>()

/**
 * PullRequestsPlugin.probe: asks GitHub (task pr status --shared) when the card appears, its task
 * moves and the app comes to the front; keeps the colours, syncs a Review task whose branch and pull
 * request diverged, polls while checks run, and alerts a failure once while in Review. `force`
 * forgets the cooldown (after a push makes the last answer stale).
 */
export async function probe(task: Task, current: () => Task | undefined, alert: Alerter, force = false) {
  const state = probeOf(task.id)
  if (!shouldProbe(task)) {
    if (!task.worktrees.some(record => record.pullRequestNumber !== undefined) && !task.linkedPullRequests.length) state.states = undefined
    return
  }
  latestCalls[task.id] = { task, current, alert }
  await cooldownRead
  if (force) state.lastProbe = 0
  if (state.probing) { pendingCalls.add(task.id); return }
  const remaining = cooldown - (Date.now() - state.lastProbe)
  if (remaining > 0) {
    pendingCalls.add(task.id)
    trailingTimers[task.id] ??= setTimeout(() => {
      delete trailingTimers[task.id]
      if (!pendingCalls.has(task.id) || state.probing) return
      const call = latestCalls[task.id]
      void run(call.current() ?? call.task, call.current, call.alert)
    }, remaining)
    return
  }
  await run(task, current, alert)
}

async function run(task: Task, current: () => Task | undefined, alert: Alerter) {
  const state = probeOf(task.id)
  pendingCalls.delete(task.id)
  state.probing = true
  state.lastProbe = Date.now()
  try {
    await check(task, current, alert)
  } finally {
    state.probing = false
  }
  if (pendingCalls.has(task.id)) {
    const call = latestCalls[task.id]
    void probe(call.current() ?? call.task, call.current, call.alert)
  }
}

async function check(task: Task, current: () => Task | undefined, alert: Alerter) {
  const state = probeOf(task.id)
  const result = await window.playhouse.pullRequestStatus(task.id)
  if (!result.ok) {
    // A task that left Review meanwhile stays quiet (the card may be gone, so ask the store);
    // one failure is alerted once.
    if (result.code === 'not_found' || state.alerted === result.message) return
    const now = await window.playhouse.task(task.id).catch(() => null)
    if (now?.status !== 'Review') return
    state.alerted = result.message
    alert('Pull request operation failed', result.message)
    return
  }
  state.alerted = undefined
  // An empty answer is a store that hasn't caught up yet; keep the colours.
  if (result.value.length) state.states = result.value
  if (current()?.status === 'Review') void syncIfNeeded(task, result.value, current, alert)
  if (result.value.some(item => item.health === 'pending') && !state.pollScheduled) {
    state.pollScheduled = true
    setTimeout(() => {
      state.pollScheduled = false
      const latest = current()
      if (latest) void probe(latest, current, alert)
    }, pollInterval)
  }
}

/** A reviewed task's diverged branch and pull request are synced once per pairing (task pr sync). */
async function syncIfNeeded(task: Task, states: PullRequestState[], current: () => Task | undefined, alert: Alerter) {
  const state = probeOf(task.id)
  const needsSync = states.some(item => !item.merged && !item.hasConflicts && item.localHeadOid && item.headRefOid && item.headRefOid !== item.localHeadOid)
  if (!needsSync || state.syncing) return
  const signature = states.map(item => `${item.number}:${item.headRefOid ?? '-'}:${item.localHeadOid ?? '-'}`).sort().join('|')
  if (state.attemptedSync === signature) return
  state.attemptedSync = signature
  state.syncing = true
  const result = await window.playhouse.workspace({ op: 'pr.sync', taskID: task.id })
  state.syncing = false
  if (!result.ok) {
    state.attemptedSync = undefined
    if (result.code !== 'not_found') alert('Pull request operation failed', result.message)
    return
  }
  const outcome = result.value as { skipped?: string; records?: { action?: string }[] }
  // An active turn owns the worktree; a later probe retries.
  if (outcome?.skipped) { state.attemptedSync = undefined; return }
  if (outcome?.records?.some(record => record.action?.endsWith('pushed'))) {
    const latest = current()
    if (latest) void probe(latest, current, alert, true)
  }
}

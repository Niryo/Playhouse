/**
 * A card's pull request row as atom trees, ported from the built-in task card plugins that draw it
 * natively (composed only of atoms there too): PullRequestModePlugin (the mode pill) and
 * PullRequestsPlugin (the create button, the merged check and the linked pull requests, past two
 * in a list), laid out as TaskItemPluginRow lays them.
 */
import type { PullRequestMode, PullRequestState, Task } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import { folderName } from '../repositories/model'
import type { TreeBuilder } from './model'

/** PullRequestMode: its label and help, in the pill's order. */
export const pullRequestModes: { value: PullRequestMode; label: string; help: string }[] = [
  { value: 'manual', label: 'Manual', help: 'Manual: you open the pull request yourself' },
  { value: 'pr', label: 'PR', help: 'PR: open the pull request when the task reaches Review' },
  { value: 'autopilot', label: 'Green', help: "Green: open the PR, then fix failing checks and review comments until it's green" },
  { value: 'merge', label: 'Merge', help: "Merge: like Green, then merge the PR once it's green" }
]

/** PullRequestMode.resolve: the task's own mode, else its schedule's, else Manual. */
export function resolveMode(saved: Record<string, string>, task: Task): PullRequestMode {
  for (const key of [task.id, task.scheduleSourceTaskID]) {
    const mode = key ? saved[key] : undefined
    if (mode && pullRequestModes.some(option => option.value === mode)) return mode as PullRequestMode
  }
  return 'manual'
}

/** A linked pull request as the plugin's props carry it (a worktree's, or one linked by URL alone). */
type Link = { repositoryPath: string; worktreePath: string; branch: string; number: number; url: string; merged: boolean; closed: boolean }

const worktreeLinks = (task: Task): Link[] => task.worktrees.filter(record => record.pullRequestNumber !== undefined && record.pullRequestURL)
  .map(record => ({
    repositoryPath: record.repositoryPath, worktreePath: record.worktreePath, branch: record.branch,
    number: record.pullRequestNumber!, url: record.pullRequestURL!, merged: record.isPullRequestMerged, closed: record.isPullRequestClosed
  }))
const linkOnly = (task: Task): Link[] => task.linkedPullRequests.map(record => ({
  repositoryPath: '', worktreePath: '', branch: '', number: record.number, url: record.url, merged: record.merged, closed: record.closed
}))
const linked = (task: Task) => [...worktreeLinks(task), ...linkOnly(task)]

/**
 * PullRequestModePlugin.isVisible: on a Backlog task in a repository; once started, until every
 * linked pull request has merged (or while it has none, in a repository).
 */
export function showsModePill(task: Task): boolean {
  if (task.status === 'Backlog') return task.worktrees.length > 0
  const pullRequests = [...task.worktrees.filter(record => record.pullRequestNumber !== undefined), ...task.linkedPullRequests]
  if (!pullRequests.length) return task.worktrees.length > 0
  return task.worktrees.some(record => record.pullRequestNumber !== undefined && !record.isPullRequestMerged) ||
    task.linkedPullRequests.some(record => !record.merged)
}

export function modePill(b: TreeBuilder, task: Task, mode: PullRequestMode, choose: (mode: PullRequestMode) => void): PluginNode {
  return b.keyed(`task-pr-mode-slot-${task.id}`, 'Stack', { axis: 'h', spacing: 0 }, showsModePill(task) ? [b.keyed(`task-pr-mode-${task.id}`, 'PillPicker', {
    options: pullRequestModes.map(option => ({ ...option, testID: `task-pr-mode-${option.value}-${task.id}` })), selected: mode,
    testID: `task-pr-mode-${task.id}`, label: 'Pull request mode',
    help: "How Playhouse handles this task's pull request. {help}. Click to choose another mode."
  }, [], (event, value) => { if (event === 'onChange' && value) choose(value as PullRequestMode) }, ['onChange'])] : [])
}

/** What the card last knew of its pull requests and what it is doing about them. */
export type PullRequestCardState = { states?: PullRequestState[]; creating: boolean; listOpen: boolean }
export type PullRequestActions = { create: () => void; complete: () => void; toggleList: () => void; dismissList: () => void }

/** The linked pull requests still open or merged, which a probe asks about. */
export const activeLinks = (task: Task) => linked(task).filter(link => !link.closed)
/** Started worktrees with no pull request yet (or a closed one): a probe looks one up for each. */
export const undetected = (task: Task) => task.worktrees.filter(record => !record.isPending && (record.pullRequestNumber === undefined || record.isPullRequestClosed))

/** PullRequestsPlugin.shouldProbe: open ones are worth asking about; in Review merged ones too, and branches without one. */
export function shouldProbe(task: Task): boolean {
  if (task.status === 'Backlog' || task.status === 'Done') return false
  const active = activeLinks(task)
  return undetected(task).length > 0 || (task.status === 'Review' ? active.length > 0 : active.some(link => !link.merged))
}

/** What decides when to probe: the task, its column, its linked pull requests and its worktrees. */
export const probeKey = (task: Task) => `${task.id}:${task.status}:${linked(task).map(link => `${link.number}${link.merged}${link.closed}`).join(',')}:` +
  task.worktrees.map(record => record.branch).join(',')

/** PullRequestsPlugin.allMerged: in Review, every linked pull request merged as recorded or as last probed. */
export function allMerged(task: Task, states: PullRequestState[] | undefined): boolean {
  const links = linked(task)
  if (task.status !== 'Review' || !links.length) return false
  if (!states?.length) return links.every(link => link.merged)
  return links.every(link => link.merged || states.some(state => state.merged && state.url === link.url))
}

type Health = PullRequestState['health']
const healthColor = (health?: Health) => ({ green: 'green', red: 'red', pending: 'blue', merged: 'purple', closed: 'secondary' } as Record<string, string>)[health ?? ''] ?? 'accent'
const healthDescription = (health: Health) => ({
  green: 'checks passing', red: 'checks failing or conflicted', pending: 'checks running', merged: 'merged', closed: 'closed'
})[health]

/** A link keeps its last probed colour, and shows merged once the task recorded it so. */
function health(link: Link, states?: PullRequestState[]): Health | undefined {
  if (link.merged) return 'merged'
  return (states?.find(state => state.number === link.number && state.worktreePath === link.worktreePath)
    ?? states?.find(state => state.number === link.number && state.repositoryPath === link.repositoryPath)
    ?? states?.find(state => state.number === link.number))?.health
}

type Shown = { link: Link; health?: Health; past: boolean }
const isActive = (shown: Shown) => !shown.past && !shown.link.closed && shown.health !== 'merged'

/** The create button's title and help: PR or PRs by how many repositories still await one; none while worked on. */
function createButton(task: Task): { title: string; label: string; help: string } | undefined {
  const awaiting = task.worktrees.filter(record => record.awaitsPullRequest)
  const started = task.worktrees.filter(record => !record.isPending)
  const plural = (awaiting.length ? awaiting : started).length > 1
  if (!linked(task).length) {
    if (['In Progress', 'Blocked', 'Waiting Response'].includes(task.status)) return undefined
    return {
      title: plural ? 'PRs' : 'PR',
      label: plural ? 'PRs. Create pull requests for each repository linked to this task' : 'PR. Create a pull request for each repository linked to this task',
      help: 'Create a pull request for each repository linked to this task'
    }
  }
  if (!awaiting.length) return undefined
  return {
    title: plural ? 'PRs' : 'PR',
    label: plural ? 'PRs. Create pull requests for repositories without a linked pull request' : 'PR. Create a pull request for the repository without a linked pull request',
    help: 'Create pull requests for repositories without a linked pull request'
  }
}

/** PullRequestsPlugin's controls: the create button, then the merged check or the pull request links. */
export function pullRequestControls(b: TreeBuilder, task: Task, state: PullRequestCardState, actions: PullRequestActions): PluginNode {
  const id = task.id
  const repositories = task.worktrees
  const current = new Set(linked(task).map(link => link.url))
  // Pull requests of worktrees the task renewed or removed, merged ones purple.
  const past: Link[] = task.pastWorktrees.filter(record => record.pullRequestNumber !== undefined && record.pullRequestURL && !current.has(record.pullRequestURL))
    .map(record => ({
      repositoryPath: record.repositoryPath, worktreePath: record.worktreePath, branch: record.branch,
      number: record.pullRequestNumber!, url: record.pullRequestURL!, merged: record.isPullRequestMerged, closed: record.isPullRequestClosed
    }))
  const displayName = (link: Link) => {
    if (!link.repositoryPath) return task.linkedPullRequests.find(record => record.url === link.url)?.repository ?? ''
    const name = folderName(link.repositoryPath)
    const siblings = [...repositories, ...task.pastWorktrees].filter(record => record.repositoryPath === link.repositoryPath)
    return siblings.length > 1 && link.branch ? `${name} (${link.branch})` : name
  }
  const problem = (link: Link) => link.worktreePath ? undefined : state.states?.find(item => item.linkOnly && item.url === link.url)?.problem

  const shown: Shown[] = [
    ...past.map(link => ({ link, health: link.closed ? undefined : link.merged ? 'merged' as const : undefined, past: true })),
    ...[...(task.status !== 'Backlog' && repositories.length ? worktreeLinks(task) : []), ...linkOnly(task)]
      .map(link => ({ link, health: link.closed ? undefined : health(link, state.states), past: false }))
  ]
  // Two numbers fit; past that, a single active one stays beside a list of the rest, several active ones all move in.
  let inline = shown, listed: Shown[] = []
  if (shown.length > 2) {
    const active = shown.filter(isActive)
    const inactive = shown.filter(item => !isActive(item))
    ;[inline, listed] = active.length > 1 ? [[], [...active, ...inactive]] : [active, inactive]
  }
  const linkView = (item: Shown, inList: boolean) => {
    const { link } = item
    const description = link.closed ? 'closed' : item.health ? healthDescription(item.health) : item.past ? 'past' : ''
    const color = link.closed ? 'secondary' : healthColor(item.health)
    const trouble = problem(link)
    // Keyed by URL: two repositories' pull requests can share a number.
    return b.keyed(`task-pr-link-${link.url}${inList ? '-listed' : ''}`, 'Link', {
      url: link.url, width: inList ? 256 : undefined, emphasis: inList ? undefined : 2, testID: `task-pr-link-${id}-${link.number}`, label: `#${link.number}`,
      value: link.closed ? 'closed' : item.health ?? 'unknown',
      help: displayName(link) + (description ? ` · ${description}` : '') + (trouble ? ` · ${trouble}` : ''),
      minWidth: 30, minHeight: inList ? 22 : 30
    }, [b.node('Stack', { axis: 'h', width: inList ? 256 : undefined, spacing: 8 }, [
      b.node('Text', { text: `#${link.number}`, size: inList ? 12 : 10, weight: 'semibold', design: 'monospaced', color }),
      ...(inList ? [
        b.node('Text', { text: displayName(link), fillWidth: true, frameAlign: 'leading', size: 12, color: 'primary', lineLimit: 1 }),
        b.node('Text', { text: description, fixedSize: true, size: 11, color: 'secondary', lineLimit: 1 })
      ] : [])
    ])])
  }
  const links = (): PluginNode[] => {
    const nodes = inline.map(item => linkView(item, false))
    if (listed.length) {
      const pastOnly = !listed.some(isActive)
      const title = pastOnly ? `${listed.length} past` : `${listed.length} PRs`
      nodes.push(b.node('Popover', { isPresented: state.listOpen, arrowEdge: 'bottom', width: 280, inset: 12, testID: `task-pr-list-popover-${id}` }, [
        b.node('Button', {
          style: 'borderless', emphasis: 3, testID: `task-pr-list-button-${id}`,
          label: pastOnly ? `${title}. Show past pull requests` : `${title}. Show pull requests`, value: pastOnly ? 'past' : 'all',
          help: pastOnly ? "Show the task's merged, closed and earlier pull requests" : "Show the task's pull requests", height: 30, minWidth: 30
        }, [b.node('Text', { text: title, size: 10, weight: 'semibold', color: pastOnly ? 'purple' : 'accent', lineLimit: 1 })],
        event => { if (event === 'onPress') actions.toggleList() }, ['onPress']),
        b.node('Stack', { axis: 'v', spacing: 8, align: 'leading' }, [
          b.node('Text', { text: pastOnly ? 'Past pull requests' : 'Pull requests', size: 11, weight: 'semibold', color: 'secondary' }),
          b.node('Stack', { axis: 'v', spacing: 4, align: 'leading', group: true, testID: `task-pr-list-${id}` }, listed.map(item => linkView(item, true)))
        ])
      ], event => { if (event === 'onDismiss') actions.dismissList() }, ['onDismiss']))
    }
    return nodes
  }

  const controls: PluginNode[] = []
  if (task.status !== 'Backlog') {
    const create = repositories.length ? createButton(task) : undefined
    if (create) {
      controls.push(b.node('Stack', { axis: 'h', width: 30, height: 30 }, [b.keyed(`task-create-pr-${id}`, 'Button', {
        style: 'borderless', width: 30, height: 30, emphasis: 2, disabled: state.creating, testID: `task-create-pr-${id}`, label: create.label, help: create.help
      }, [state.creating ? b.node('Spinner', { size: 'mini' }) : b.node('Text', { text: create.title, size: 10, weight: 'semibold' })],
      event => { if (event === 'onPress') actions.create() }, ['onPress'])]))
    }
    if (allMerged(task, state.states)) {
      // The whole slot is clickable even though the checkmark is small.
      controls.push(b.keyed(`task-complete-merged-pr-slot-${id}`, 'Stack', { axis: 'h', width: 30, height: 30 }, [b.keyed(`task-complete-merged-pr-${id}`, 'Button', {
        style: 'borderless', width: 30, height: 30, emphasis: 2, testID: `task-complete-merged-pr-${id}`,
        label: 'Green checkmark. Complete task, all linked pull requests merged', help: 'Complete task: all linked pull requests have merged'
      }, [b.node('Icon', { name: 'checkmark', size: 11, weight: 'bold', color: 'green' })], event => { if (event === 'onPress') actions.complete() }, ['onPress'])]))
    } else {
      controls.push(...links())
    }
  } else {
    controls.push(...links())
  }
  return b.keyed(`task-pr-controls-${id}`, 'Stack', { axis: 'h', spacing: 5 }, controls)
}

/** TaskItemModel.hasPluginRow: a task in a repository, or with a pull request linked by URL alone. */
export const hasPluginRow = (task: Task) => task.worktrees.length > 0 || task.linkedPullRequests.length > 0

/**
 * TaskItemPluginRow: the mode pill and the pull request controls, right-aligned on a row of their
 * own, or (`inline`, a Backlog card that can start) laid on the time row before the Send arrow.
 */
export function pluginRow(b: TreeBuilder, task: Task, inline: boolean, pill: PluginNode, controls: PluginNode, installed = false): PluginNode {
  // SwiftUI's Spacer stretches the native row to the card's width; this one says so, keeping the
  // controls at the trailing edge.
  return b.keyed(`task-card-plugins-${task.id}`, 'Stack', { axis: 'h', spacing: 8, minHeight: inline ? undefined : 30, fillWidth: inline ? undefined : true, frameAlign: inline ? undefined : 'trailing', testID: `task-card-plugins-${task.id}`, group: false }, [
    ...(inline || installed ? [] : [b.node('Spacer', { minLength: 8 })]),
    // The installed plugins' entry buttons and inline surfaces follow the built-ins (PluginSlot, PluginInlineSlot).
    b.keyed(`task-card-plugin-controls-${task.id}`, 'Stack', { axis: 'h', spacing: 5, fillWidth: installed, fillOpacity: installed ? 0 : undefined }, [pill, controls, ...(installed ? [b.slot('plugins', true)] : [])])
  ])
}

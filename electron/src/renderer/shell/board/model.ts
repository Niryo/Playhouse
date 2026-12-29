/**
 * The board's columns and cards as atom trees, ported from the native composites so they draw
 * the same way: KanbanColumnModel and KanbanColumnSection (a column's frame, header, Blocked
 * notice and empty state) and TaskItemModel and TaskItemView (a card's rows and context menu).
 * The trees render through AtomNode; a column's cards arrive through its `cards` slot.
 */
import type { Task } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import { tagRow, type CardTags } from './organize'
import { relativeTime } from './schedule'

export type Status = 'Backlog' | 'In Progress' | 'Blocked' | 'Waiting Response' | 'Review' | 'Done'

/** The statuses a user may move to Review, and to Done, by hand (TaskStatus.manual…Sources). */
export const manualReviewSources: ReadonlySet<string> = new Set(['Waiting Response', 'Blocked'])
export const manualDoneSources: ReadonlySet<string> = new Set(['Review', 'Waiting Response', 'Blocked'])

/** The column's accent (TaskStatus.accentRGB as #RRGGBB). */
export const accents: Record<Status, string> = {
  Backlog: '#8591A8', 'In Progress': '#BF7A33', Blocked: '#D14D4D', 'Waiting Response': '#A370CC', Review: '#4782D1', Done: '#339E73'
}

/** TaskStatus.accessibilityKey: "in-progress". */
export const statusKey = (status: string) => status.toLowerCase().replaceAll(' ', '-')

/** The SF Symbol a card shows beside a progress report of each type (TaskProgressType.icon). */
const progressIcons: Record<string, string> = {
  planning: 'map', searching: 'magnifyingglass', building: 'hammer', running: 'play.fill', testing: 'checkmark.seal',
  reviewing: 'eye', writing: 'pencil.line', committing: 'arrow.triangle.branch'
}
export const progressIcon = (type: string | undefined) => progressIcons[type ?? ''] ?? 'sparkle'

/** Builds nodes with IDs unique within one tree, and the handlers their events reach. */
export class TreeBuilder {
  private next = 1
  readonly handlers = new Map<number, (event: string, value?: string) => void>()

  node(type: string, props: Record<string, unknown> = {}, children: PluginNode[] = [],
    handler?: (event: string, value?: string) => void, events?: string[]): PluginNode {
    const id = this.next++
    for (const key of Object.keys(props)) if (props[key] === undefined) delete props[key]
    if (handler) this.handlers.set(id, handler)
    return { id, type, props, children, events }
  }

  /**
   * A node whose ID stays the same across rebuilds, whatever comes before it, so a field keeps
   * its focus and caret while nodes ahead of it change. Keyed IDs are negative, apart from the
   * counted ones; `key` must be unique within the tree.
   */
  keyed(key: string, type: string, props: Record<string, unknown> = {}, children: PluginNode[] = [],
    handler?: (event: string, value?: string) => void, events?: string[]): PluginNode {
    let hash = 0
    for (const char of key) hash = (Math.imul(hash, 31) + char.charCodeAt(0)) | 0
    // The whole unsigned hash: dropping a bit would merge keys that differ only in their last character.
    const id = -1 - (hash >>> 0)
    for (const name of Object.keys(props)) if (props[name] === undefined) delete props[name]
    if (handler) this.handlers.set(id, handler)
    return { id, type, props, children, events }
  }

  /**
   * Where a composite puts its own native views (atoms/slots.ts). A `stable` slot keeps its ID
   * whatever comes before it, so its native view (an editor holding focus) is never remounted.
   */
  slot(name: string, stable = false): PluginNode {
    return stable ? { ...this.keyed(`#slot:${name}`, '#slot'), text: name } : { id: this.next++, type: '#slot', text: name }
  }

  dispatch = (node: PluginNode, event: string, value?: string) => { this.handlers.get(node.id)?.(event, value) }
}

/** KanbanColumnModel: what a column shows around its cards, from its status and count. */
export type ColumnModel = {
  key: string; title: string; accent: string; count: string
  addHelp?: string; notice?: string; tint?: string
  empty?: { icon: string; title: string; hint: string; action?: string }
}

/** `hasEpics`: the Backlog holds epics, which aren't counted as tasks but keep it from being empty. */
export function columnModel(status: Status, taskCount: number, hasEpics = false): ColumnModel {
  const accent = accents[status]
  return {
    key: statusKey(status), title: status.toUpperCase(), accent, count: String(taskCount),
    addHelp: status === 'Backlog' ? 'Add task to Backlog' : undefined,
    notice: status === 'Blocked' ? 'Waiting for user intervention' : undefined,
    tint: status === 'Waiting Response' ? accent : undefined,
    empty: taskCount > 0 || hasEpics ? undefined : {
      icon: status === 'Done' ? 'checkmark.circle' : 'tray', title: 'No tasks yet',
      hint: status === 'Backlog' ? 'Create a task to get started' : 'Drop a task here',
      action: status === 'Backlog' ? 'New Task' : undefined
    }
  }
}

/** The space between a column's cards (KanbanColumnModel.cardSpacing). */
export const cardSpacing = 13

/**
 * KanbanColumnSection: a Panel holding the header (status dot, title, count, the Backlog's Add
 * button), the Blocked notice, then the cards or the empty state. A tinted column lays a second
 * Panel in its tint over the first. An empty Backlog moves its Add button into its empty state.
 */
export function columnTree(model: ColumnModel, minHeight: number, onAdd: () => void): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const add = (props: Record<string, unknown>, label: PluginNode) => b.node('Button', {
    ...props, testID: 'add-backlog-task-button', label: model.addHelp, help: model.addHelp
  }, [label], event => { if (event === 'onPress') onAdd() }, ['onPress'])

  const header = b.node('Stack', { axis: 'h', spacing: 9, paddingX: 3 }, [
    b.node('Panel', { fill: model.accent, fillOpacity: 1, cornerRadius: 4, width: 8, height: 8, padding: 0 }),
    b.node('Text', { text: model.title, size: 11, weight: 'bold', design: 'rounded', color: 'primary', tracking: 0.65, testID: `column-heading-${model.key}` }),
    b.node('Spacer', { minLength: 4 }),
    b.node('Panel', { fill: model.tint, fillOpacity: model.tint == null ? 0.055 : 0.16, cornerRadius: 100, padding: 3, paddingX: 4 }, [
      b.node('Text', { text: model.count, size: 11, weight: 'semibold', design: 'rounded', color: model.tint ?? 'secondary', testID: `column-count-${model.key}` })
    ]),
    ...(model.addHelp && model.empty?.action == null
      ? [add({ style: 'bordered', controlSize: 'small' }, b.node('Icon', { name: 'plus', size: 11, weight: 'semibold' }))] : [])
  ])

  const content: PluginNode[] = [header]
  if (model.notice) {
    content.push(b.node('Label', { text: model.notice, icon: 'hand.raised.fill', size: 10, weight: 'semibold', color: 'red', testID: 'blocked-waiting-indicator', paddingX: 3 }))
  }
  if (model.empty) {
    const empty = model.empty
    const message = () => [
      b.node('Icon', { name: empty.icon, size: 18, weight: 'regular', color: model.accent }),
      b.node('Text', { text: empty.title, size: 12, weight: 'medium', color: 'secondary' }),
      b.node('Text', { text: empty.hint, size: 11, color: 'tertiary' })
    ]
    const frame = { fillOpacity: 0, cornerRadius: 12, stroke: 'primary', strokeOpacity: 0.10, dash: [5, 4], align: 'center', testID: `empty-state-${model.key}`, minHeight: 124, fillWidth: true, padding: 0 }
    if (empty.action && model.addHelp) {
      content.push(b.node('Panel', { ...frame, spacing: 12, label: `${empty.title}, ${empty.hint}` }, [
        b.node('Stack', { axis: 'v', spacing: 9, align: 'center' }, message()),
        add({ style: 'prominent', controlSize: 'small' }, b.node('Label', { text: empty.action, icon: 'plus', size: 11, weight: 'semibold' }))
      ]))
    } else {
      content.push(b.node('Panel', { ...frame, spacing: 9, combine: true }, message()))
    }
  } else {
    content.push(b.slot('cards'))
  }

  const tree = model.tint
    ? b.node('Panel', { fill: 'panel', fillOpacity: 0.78, cornerRadius: 16, minHeight, fillWidth: true, padding: 0 }, [
      b.node('Panel', { spacing: cardSpacing, fill: model.tint, fillOpacity: 0.12, cornerRadius: 16, stroke: model.tint, strokeOpacity: 0.34, minHeight, fillWidth: true, padding: 14 }, content)
    ])
    : b.node('Panel', { spacing: cardSpacing, fill: 'panel', fillOpacity: 0.78, cornerRadius: 16, stroke: 'primary', strokeOpacity: 0.075, minHeight, fillWidth: true, padding: 14 }, content)
  return { tree, builder: b }
}

/** WorkingDuration.short: 42s, 5m, 3h 20m, 2d 4h. */
export function shortDuration(seconds: number): string {
  if (seconds < 60) return `${Math.floor(seconds)}s`
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return `${minutes}m`
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return `${hours}h${minutes % 60 === 0 ? '' : ` ${minutes % 60}m`}`
  const days = Math.floor(hours / 24)
  return `${days}d${hours % 24 === 0 ? '' : ` ${hours % 24}h`}`
}

/** WorkingDuration.secondsToNextChange: the next second under a minute, then minute, then hour. */
export function secondsToNextChange(seconds: number): number {
  const step = seconds < 60 ? 1 : seconds < 86_400 ? 60 : 3_600
  return (Math.floor(seconds / step) + 1) * step - seconds
}

/** TaskItemModel.workingDuration: the running time, then the total with earlier runs. */
export function workingDuration(task: Task, now: number): string {
  const since = task.inProgressStartedAt ? Date.parse(task.inProgressStartedAt) : NaN
  const active = Number.isFinite(since) ? Math.max(0, (now - since) / 1000) : 0
  const text = shortDuration(active)
  return task.totalInProgressSeconds > 0 ? `${text} (${shortDuration(task.totalInProgressSeconds + active)} total)` : text
}

/** How long until the working time a card shows changes (WorkingDuration.nextChange). */
export function nextWorkingChange(task: Task, now: number): number {
  const since = task.inProgressStartedAt ? Date.parse(task.inProgressStartedAt) : NaN
  if (!Number.isFinite(since)) return Infinity
  const active = Math.max(0, (now - since) / 1000)
  let wait = secondsToNextChange(active)
  if (task.totalInProgressSeconds > 0) wait = Math.min(wait, secondsToNextChange(task.totalInProgressSeconds + active))
  return (wait + 0.001) * 1000
}

const createdFormat = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', year: 'numeric' })

/** Outside In Progress: the creation date (abbreviated), then the total time the task has run. */
export function idleTimeText(task: Task): string {
  const created = task.createdAt ? Date.parse(task.createdAt) : NaN
  const date = Number.isFinite(created) ? createdFormat.format(created) : ''
  return task.totalInProgressSeconds > 0 ? `${date} · ${shortDuration(task.totalInProgressSeconds)} total` : date
}

export type CardActions = {
  open: () => void
  /** A context menu item: done, review, epic, labels, rename, stats or delete. */
  menu: (id: string) => void
  start: () => void
  hover: (inside: boolean) => void
  /** The token counter: opens Token Stats, as the menu's Token Stats does. */
  showTokenStats?: () => void
}

/** The card's usage indicators (TaskItemModel.tokens and .cpu, usage/state.svelte.ts). */
export type CardUsage = {
  tokens?: { compact: string; color: string; description: string }
  cpu?: { fraction: number; label: string }
}

/**
 * TaskItemView: the card's rows (its epic's and labels' tags, the title, the live progress report,
 * a one-time schedule's clock badge, the status message, the time row with a Backlog card's Send
 * arrow while the pointer is over it), the task card plugins' row (the pull request mode pill and
 * controls, pullRequests.ts) and its context menu, with the token counter on the time row (a
 * button that opens Token Stats) and the CPU meter along the leading edge. `plugins` builds the plugin row; `pluginsInline` lays it on a startable Backlog
 * card's time row, shown like the Send arrow only while the pointer is over the card.
 */
export function cardTree(task: Task, state: {
  hovering: boolean; now: number; tags: CardTags; plugins?: (b: TreeBuilder) => PluginNode; pluginsInline?: boolean
  usage?: CardUsage
}, actions: CardActions): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const id = task.id
  const canStart = task.offersBacklogStart
  const working = task.status === 'In Progress'
  const draggable = manualDoneSources.has(task.status)

  const menu: Record<string, unknown>[] = []
  if (manualDoneSources.has(task.status)) menu.push({ id: 'done', title: 'Move to Done', icon: 'checkmark.circle', testID: 'move-task-to-done-menu-item' })
  if (manualReviewSources.has(task.status)) menu.push({ id: 'review', title: 'Move to Review', icon: 'eye', testID: 'move-task-to-review-menu-item' })
  menu.push({ id: 'epic', title: 'Add to Epic', icon: 'square.stack.3d.up.fill', testID: 'move-task-to-epic-menu-item' })
  menu.push({ id: 'labels', title: 'Labels', icon: 'tag.fill', testID: 'edit-task-labels-menu-item' })
  menu.push({ id: 'rename', title: 'Rename', icon: 'pencil', testID: 'rename-task-menu-item' })
  menu.push({ id: 'stats', title: 'Token Stats', icon: 'chart.bar', testID: 'token-stats-task-menu-item' })
  menu.push({ id: 'delete', title: 'Delete', icon: 'trash', destructive: true, testID: 'delete-task-menu-item' })

  const rows: PluginNode[] = []
  const tags = tagRow(b, id, state.tags)
  if (tags) rows.push(tags)
  rows.push(b.node('Stack', { axis: 'h', spacing: 6, testID: `task-title-${id}`, passThrough: true }, [
    ...(task.title === 'Generating title…' ? [b.node('Spinner')] : []),
    b.node('Text', { text: task.title, size: 13, weight: 'semibold', color: 'text', tracking: 0.35, lineSpacing: 2, wrap: true })
  ]))

  const progress = task.progress
  if (progress) {
    const symbol = progressIcon(progress.type)
    rows.push(b.node('Stack', {
      axis: 'h', spacing: 6, align: 'top', group: true, testID: `task-progress-report-${id}`,
      label: [progress.label, progress.detail].filter(Boolean).join(', '), value: `Progress icon: ${symbol}`, fillWidth: true, passThrough: true
    }, [
      b.node('Icon', { name: symbol, size: 10, weight: 'semibold', color: 'accent', testID: `task-progress-icon-${id}`, label: symbol }),
      b.node('Stack', { axis: 'v', spacing: 2, align: 'leading' }, [
        b.node('Text', { text: progress.label, size: 10, weight: 'semibold', color: 'text', testID: `task-progress-label-${id}` }),
        ...(progress.detail ? [b.node('Text', { text: progress.detail, size: 10, color: 'secondary', lineLimit: 2, testID: `task-progress-detail-${id}` })] : [])
      ])
    ]))
  }

  if (task.scheduledAt) {
    rows.push(b.node('Label', { text: relativeTime(new Date(task.scheduledAt), new Date(state.now)), icon: 'clock', size: 10, weight: 'medium', color: 'accent', testID: `task-schedule-badge-${id}`, passThrough: true }))
  }

  if (task.statusMessage) {
    rows.push(b.node('Text', {
      text: task.statusMessage, size: 10, color: task.status === 'Blocked' ? 'red' : 'secondary', lineLimit: 3,
      testID: `task-status-message-${id}`, fillWidth: true, passThrough: true
    }))
  }

  const arrow = () => b.node('Icon', { name: 'arrow.right', size: 10, weight: 'semibold', color: 'text' })
  const send = () => state.hovering
    ? b.node('Button', { emphasis: 8, overhang: true, testID: `task-start-button-${id}`, label: 'Send', hint: 'Start this task with its description', help: 'Send for implementation' },
      [arrow()], event => { if (event === 'onPress') actions.start() }, ['onPress'])
    : b.node('Button', { emphasis: 8, overhang: true, disabled: true, opacity: 0, passThrough: true, decorative: true }, [arrow()])
  const inline = state.pluginsInline && state.plugins
  rows.push(b.node('Stack', { axis: 'h', spacing: 6, fillWidth: true, frameAlign: 'leading' }, [
    b.node('Icon', { name: 'clock', size: 10, color: 'tertiary', passThrough: true }),
    working
      ? b.node('Text', { text: workingDuration(task, state.now), size: 10, color: 'tertiary', testID: `task-working-duration-${id}`, passThrough: true })
      : b.node('Text', { text: idleTimeText(task), lineLimit: 1, size: 10, color: 'tertiary', testID: `task-created-time-${id}`, passThrough: true }),
    // TokenCounterButton: the hover capsule pads the 10-point count well past its text and overhangs the row.
    ...(state.usage?.tokens ? [b.node('Button', {
      emphasis: 6, overhang: true, testID: `task-token-usage-counter-${id}`, label: state.usage.tokens.description,
      hint: 'Open Token Stats', help: `${state.usage.tokens.description}. Click for Token Stats`, paddingX: 4
    }, [b.node('Text', { text: state.usage.tokens.compact, size: 10, weight: 'medium', design: 'monospaced', color: state.usage.tokens.color, numeric: true })],
    event => { if (event === 'onPress') actions.showTokenStats?.() }, ['onPress'])] : []),
    ...(canStart ? [
      b.node('Spacer', { minLength: 0 }),
      // The Send arrow shows while the pointer is over the card; a hidden copy keeps its place.
      // The plugins keep 12 points from the arrow, clear of its hover capsule, and show with it.
      inline
        ? b.node('Stack', { axis: 'h', spacing: 10 }, [
          b.node('Stack', { axis: 'h', opacity: state.hovering ? 1 : 0, passThrough: !state.hovering, decorative: !state.hovering }, [inline(b)]),
          send()
        ])
        : send()
    ] : [])
  ]))
  if (state.plugins && !inline) rows.push(state.plugins(b))

  // Keyed: a counted ID would follow the number of nodes built before it, so a changed row (a
  // pull request probe, a link) would remount the whole card under a still pointer and drop its hover.
  const tree = b.keyed(`task-card-${id}`, 'Card', {
    menu, testID: `task-card-${id}`, label: task.title, hint: 'Open task', fillWidth: true, padding: 14,
    meter: state.usage?.cpu?.fraction, meterLabel: state.usage?.cpu?.label, meterTestID: `task-cpu-usage-bar-${id}`,
    dragText: draggable ? id : undefined
  }, [b.keyed(`task-card-rows-${id}`, 'Stack', { axis: 'v', spacing: 10, align: 'leading', fillWidth: true }, rows)], (event, value) => {
    if (event === 'onPress') actions.open()
    else if (event === 'onMenu' && value) actions.menu(value)
    else if (event === 'onHover') actions.hover(value === 'true')
  }, canStart ? ['onPress', 'onMenu', 'onHover'] : ['onPress', 'onMenu'])
  return { tree, builder: b }
}

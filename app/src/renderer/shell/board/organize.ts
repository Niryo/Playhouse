/**
 * The board's epics and labels as atom trees, ported from the native composites so they draw the
 * same way: EpicItemView (a Backlog epic, open or closed), TaskTag (an epic's or a label's tag on a
 * card), EpicTaskListSheet (an epic's started or done tasks), EpicPickerSheet (Add to Epic) and
 * TaskLabelsSheet (Labels). An open epic's waiting cards arrive through its `tasks` slot.
 */
import type { Epic, Label, Task } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import { TreeBuilder } from './model'

/** Started tasks' color and done tasks' (EpicProgress.startedColor, doneColor). */
export const startedColor = '#3B82F6'
export const doneColor = '#22C55E'

export const total = (epic: Epic) => epic.progress.waiting + epic.progress.started + epic.progress.done
/** Every member is done, so the epic can be marked done (EpicProgress.isFinished). */
export const finished = (epic: Epic) => total(epic) > 0 && epic.progress.done === total(epic)
const tasksText = (count: number) => count === 1 ? '1 task' : `${count} tasks`
const contains = (text: string, search: string) => text.toLocaleLowerCase().includes(search.toLocaleLowerCase())

/** An epic as the Backlog shows it (BacklogEpic): its waiting tasks the board search matches. */
export type BacklogEpic = { epic: Epic; waiting: Task[] }

/**
 * KanbanBoardView.backlogEpics: the Backlog's epics, oldest first, each with its waiting tasks,
 * newest first. While searching, an epic shows only when its title or a waiting task matches.
 */
export function backlogEpics(epics: Epic[], tasks: Task[], search: string): BacklogEpic[] {
  return epics.flatMap(epic => {
    const waiting = tasks.filter(task => task.epicID === epic.id && task.status === 'Backlog')
    const titled = !search || contains(epic.title, search)
    const matching = titled ? waiting : waiting.filter(task => contains(task.title, search))
    return search && matching.length === 0 && !titled ? [] : [{ epic, waiting: matching }]
  })
}

export type EpicActions = {
  toggle: () => void
  showList: (list: 'started' | 'done') => void
  addTask: () => void
  markDone: () => void
  /** A context menu item: rename or delete. */
  menu: (id: string) => void
}

/**
 * EpicItemView: a card washed in the epic's color whose header row (chevron, stack icon, title)
 * opens and closes it, with the card's right-click menu (Rename Epic…, Delete Epic…). Closed, two
 * slivers under it read as a deck. Open, it heads its waiting cards with a progress bar and the
 * waiting, in progress and done counts. A finished epic shows the green check that marks it done.
 */
export function epicTree(epic: Epic, actions: EpicActions): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const id = epic.id
  const accent = epic.color
  const open = epic.isExpanded
  const done = finished(epic)
  const press = (action: () => void) => (event: string) => { if (event === 'onPress') action() }

  // Keyed up to the root: opening the epic must not replace the header under the pointer, whose
  // help tag stays hidden after the click that opened it.
  const header = b.keyed('epic-header', 'Button', {
    style: 'plain', testID: `epic-toggle-${id}`, label: `${epic.title}, ${tasksText(total(epic))}`,
    value: open ? 'Expanded' : 'Collapsed', help: open ? "Hide the epic's tasks" : "Show the epic's tasks", fillWidth: true
  }, [b.node('Stack', { axis: 'h', spacing: 9, align: 'top', fillWidth: true, paddingX: 4, paddingY: 2 }, [
    b.node('Icon', { name: open ? 'chevron.down' : 'chevron.right', size: 10, weight: 'bold', color: accent, width: 12, height: 26 }),
    b.node('Stack', { fill: accent, fillOpacity: 0.18, cornerRadius: 7, width: 26, height: 26 }, [
      b.node('Icon', { name: 'square.stack.3d.up.fill', size: 12, weight: 'semibold', color: accent })
    ]),
    b.node('Text', { text: epic.title, size: 13, weight: 'semibold', color: 'text', tracking: 0.35, lineSpacing: 2, wrap: true, testID: `epic-title-${id}`, fillWidth: true, paddingTop: 4 })
  ])], press(actions.toggle), ['onPress'])

  const markDone = b.node('Button', { style: 'plain', testID: `epic-mark-done-${id}`, label: 'Mark epic done', help: 'All tasks are done. Mark this epic done' }, [
    b.node('Stack', { fill: doneColor, capsule: true, shadow: 4, shadowOpacity: 0.25, shadowY: 1, width: 28, height: 28 }, [
      b.node('Icon', { name: 'checkmark', size: 12, weight: 'bold', color: 'white' })
    ])
  ], press(actions.markDone), ['onPress'])

  const count = (value: number, label: string, color: string, testID: string, help: string, action: () => void) => b.node('Button', {
    style: 'plain', disabled: value === 0, testID, label: `${value} ${label}`, help, fixedSize: true
  }, [b.node('Stack', { axis: 'h', spacing: 4, align: 'center' }, [
    b.node('Stack', { fill: color, capsule: true, width: 6, height: 6 }),
    b.node('Text', { text: `${value} ${label}`, size: 10.5, weight: 'medium', design: 'rounded', color: 'secondary', lineLimit: 1, fixedSize: true })
  ])], press(action), ['onPress'])
  const doneCount = () => count(epic.progress.done, 'done', doneColor, `epic-done-${id}`, "List the epic's done tasks", () => actions.showList('done'))

  const progress = b.node('Stack', { axis: 'v', spacing: 6, align: 'leading', group: true, testID: `epic-progress-${id}`, fillWidth: true, paddingX: 4 }, [
    b.node('Meter', { fraction: total(epic) === 0 ? 0 : epic.progress.done / total(epic), color: accent, thickness: 5, trackOpacity: 0.12, minFill: 0, fillWidth: true }),
    done
      ? b.node('Stack', { axis: 'h', spacing: 10, align: 'center' }, [
        b.node('Stack', { axis: 'h', spacing: 5, align: 'center' }, [
          b.node('Icon', { name: 'checkmark', size: 9, weight: 'bold', color: doneColor }),
          b.node('Text', { text: `All ${total(epic)} tasks done`, size: 10.5, weight: 'semibold', design: 'rounded', color: doneColor, lineLimit: 1, testID: `epic-finished-${id}`, fixedSize: true })
        ]),
        doneCount()
      ])
      : b.node('Stack', { axis: 'h', spacing: 12, align: 'center' }, [
        count(epic.progress.waiting, 'waiting', accent, `epic-waiting-${id}`, open ? "Hide the epic's waiting tasks" : "Show the epic's waiting tasks", actions.toggle),
        count(epic.progress.started, 'in progress', startedColor, `epic-started-${id}`, "List the epic's tasks in progress", () => actions.showList('started')),
        doneCount()
      ])
  ])

  const surface = b.keyed('epic-surface', 'Stack', {
    axis: 'v', spacing: 10, align: 'leading', fill: accent, fillOpacity: 0.10, cornerRadius: 12, stroke: accent, strokeOpacity: 0.45, strokeWidth: 1,
    fillWidth: true, padding: 10
  }, [
    b.keyed('epic-header-row', 'Stack', { axis: 'h', spacing: 6, align: 'top', fillWidth: true }, [
      header,
      b.node('Button', { testID: `epic-add-task-${id}`, label: 'Add task to epic', help: 'Add task to epic' }, [
        b.node('Icon', { name: 'plus', size: 12, width: 22, height: 22 })
      ], press(actions.addTask), ['onPress']),
      ...(done ? [markDone] : [])
    ]),
    ...(open ? [progress, b.node('Stack', { axis: 'v', spacing: 8, group: true, testID: `epic-tasks-${id}`, fillWidth: true }, [b.slot('tasks')])] : [])
  ])

  const menu = [
    { id: 'rename', title: 'Rename Epic…', icon: 'pencil', testID: `rename-epic-menu-item-${id}` },
    { id: 'delete', title: 'Delete Epic…', icon: 'trash', destructive: true, testID: `delete-epic-menu-item-${id}` }
  ]
  const card = b.keyed('epic-card', 'Card', { menu, testID: `epic-card-${id}`, label: epic.title, value: accent, fillWidth: true, padding: 0 }, [surface], (event, value) => {
    if (event === 'onPress') actions.toggle()
    else if (event === 'onMenu' && value) actions.menu(value)
  }, ['onPress', 'onMenu'])

  const sliver = (inset: number, opacity: number) => b.node('Stack', { axis: 'v', spacing: 0, fillWidth: true, paddingX: inset }, [
    b.node('Stack', { fill: accent, fillOpacity: opacity * 0.5, cornerRadius: 4, stroke: accent, strokeOpacity: opacity, height: 5, fillWidth: true })
  ])
  const tree = b.keyed('epic', 'Stack', { axis: 'v', spacing: 0, align: 'center', group: true, testID: `epic-${id}`, fillWidth: true },
    open ? [card] : [card, sliver(8, 0.30), sliver(16, 0.18)])
  return { tree, builder: b }
}

/** TaskTag: a capsule tinted in `color` with an icon and a name, on a card's top row. */
function tag(b: TreeBuilder, icon: string, iconSize: number, name: string, color: string, testID: string, label: string): PluginNode {
  return b.node('Stack', {
    axis: 'h', spacing: 5, align: 'center', fill: color, fillOpacity: 0.16, capsule: true, stroke: color, strokeOpacity: 0.35, summary: true,
    minWidth: 36, testID, label, value: color, paddingX: 8, paddingY: 3, passThrough: true
  }, [
    b.node('Icon', { name: icon, size: iconSize, weight: 'semibold', color }),
    b.node('Text', { text: name, size: 10, weight: 'semibold', color, lineLimit: 1 })
  ])
}

/** What a card tags: its epic (outside the epic itself) and its labels, as names and colors. */
export type CardTags = { epic?: { title: string; color: string }; labels: { name: string; color: string }[] }

/** TaskItemView.tagRow: the epic's tag, then each label's, in one row above the title. */
export function tagRow(b: TreeBuilder, id: string, tags: CardTags): PluginNode | undefined {
  if (!tags.epic && tags.labels.length === 0) return undefined
  return b.node('Stack', { axis: 'h', spacing: 5, align: 'center', fillWidth: true, frameAlign: 'leading', passThrough: true }, [
    ...(tags.epic ? [tag(b, 'square.stack.3d.up.fill', 9, tags.epic.title, tags.epic.color, `task-epic-tag-${id}`, `Epic: ${tags.epic.title}`)] : []),
    ...tags.labels.map((label, index) => tag(b, 'tag.fill', 8, label.name, label.color, `task-label-tag-${id}-${index}`, `Label: ${label.name}`))
  ])
}

/** EpicTaskListSheet: an epic's started or done tasks; a row opens its task. */
export function epicListTree(epic: Epic, list: 'started' | 'done', open: (taskID: string) => void, close: () => void): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const rows = epic.tasks.filter(task => list === 'done' ? task.status === 'Done' : task.status !== 'Done' && task.status !== 'Backlog')
  const color = list === 'started' ? startedColor : doneColor
  const title = list === 'started' ? 'In progress' : 'Done'
  const sheet = b.node('Stack', { axis: 'v', spacing: 16, align: 'leading', group: true, testID: `epic-list-${list}`, width: 380 }, [
    b.node('Stack', { axis: 'h', spacing: 12, align: 'center', fillWidth: true }, [
      b.node('Stack', { fill: color, fillOpacity: 0.15, cornerRadius: 10, width: 36, height: 36 }, [
        b.node('Icon', { name: list === 'started' ? 'play.fill' : 'checkmark.circle.fill', size: 15, weight: 'semibold', color })
      ]),
      b.node('Stack', { axis: 'v', spacing: 3, align: 'leading', fillWidth: true }, [
        b.node('Text', { text: title, size: 17, weight: 'semibold', design: 'rounded', testID: 'epic-list-title' }),
        b.node('Stack', { axis: 'h', spacing: 5, align: 'center' }, [
          b.node('Icon', { name: 'square.stack.3d.up.fill', size: 9, color: epic.color }),
          b.node('Text', { text: `${epic.title} · ${tasksText(rows.length)}`, size: 11.5, color: 'secondary', lineLimit: 1 })
        ])
      ]),
      b.node('Button', { emphasis: 5, shortcut: 'cancel', testID: 'epic-list-close', label: 'Close', help: 'Close' }, [
        b.node('Icon', { name: 'xmark', size: 11, weight: 'semibold', color: 'secondary', width: 22, height: 22 })
      ], event => { if (event === 'onPress') close() }, ['onPress'])
    ]),
    b.node('Scroll', { spacing: 6, maxHeight: 340, fillWidth: true }, rows.map(row => b.node('Button', {
      style: 'plain', testID: `epic-list-row-${row.id}`, label: row.title, help: 'Open this task', fillWidth: true
    }, [b.node('Stack', { axis: 'h', spacing: 10, align: 'center', fill: 'panel', cornerRadius: 9, stroke: 'gray', strokeOpacity: 0.18, fillWidth: true, paddingX: 12, paddingY: 10 }, [
      b.node('Stack', { fill: color, capsule: true, width: 7, height: 7 }),
      b.node('Text', { text: row.title, size: 13, weight: 'medium', color: 'text', wrap: true, fillWidth: true })
    ])], event => { if (event === 'onPress') open(row.id) }, ['onPress'])))
  ])
  return { tree: modal(b, `epic-list-${list}-sheet`, title, [sheet], close), builder: b }
}

/** The board's sheets: a Modal (inset 22) over an empty presenter, its content in a column. */
function modal(b: TreeBuilder, testID: string, label: string, content: PluginNode[], dismiss: () => void, header?: { title: string; subtitle: string; icon: string; idPrefix: string }): PluginNode {
  return b.node('Modal', {
    isPresented: true, inset: 22, spacing: 14, label,
    ...(header ? { title: header.title, subtitle: header.subtitle, icon: header.icon, testID: header.idPrefix } : { testID })
  }, [b.node('Stack', { width: 0, height: 0 }), ...content], event => { if (event === 'onDismiss') dismiss() }, ['onDismiss'])
}

export type EpicPickerActions = { choose: (epicID: string) => void; create: (title: string) => void; remove: () => void; cancel: () => void }

/** EpicPickerSheet: Add to Epic, into one of the Backlog's epics, a new one, or out of the task's own. */
export function epicPickerTree(task: Task, epics: Epic[], newTitle: string, setTitle: (title: string) => void, actions: EpicPickerActions): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const normalized = newTitle.trim()
  const create = () => { if (normalized) actions.create(normalized) }
  const content: PluginNode[] = []
  if (epics.length === 0) {
    content.push(b.node('Text', { text: 'There are no epics yet. Name one to create it with this task.', size: 12, color: 'secondary', wrap: true }))
  } else {
    content.push(b.node('Scroll', { spacing: 6, maxHeight: 260, fillWidth: true }, epics.map(epic => {
      const current = epic.id === task.epicID
      return b.node('Button', {
        style: 'plain', disabled: current, testID: `epic-picker-choice-${epic.id}`, label: epic.title, value: current ? 'Current' : undefined,
        help: current ? 'The task is in this epic' : 'Move the task into this epic', fillWidth: true
      }, [b.node('Stack', { axis: 'h', spacing: 10, align: 'center', fill: epic.color, fillOpacity: 0.08, cornerRadius: 9, stroke: epic.color, strokeOpacity: 0.3, fillWidth: true, paddingX: 12, paddingY: 9 }, [
        b.node('Icon', { name: 'square.stack.3d.up.fill', size: 11, weight: 'semibold', color: epic.color }),
        b.node('Text', { text: epic.title, size: 13, weight: 'medium', color: 'text', lineLimit: 1, fillWidth: true }),
        current
          ? b.node('Icon', { name: 'checkmark', size: 10, weight: 'bold', color: epic.color })
          : b.node('Text', { text: tasksText(epic.tasks.length), size: 11, color: 'secondary', lineLimit: 1, fixedSize: true })
      ])], event => { if (event === 'onPress') actions.choose(epic.id) }, ['onPress'])
    })))
  }
  content.push(b.node('Stack', { axis: 'h', spacing: 8, align: 'center', fillWidth: true }, [
    b.node('TextField', { text: newTitle, placeholder: 'New epic title', testID: 'epic-picker-new-title', fillWidth: true }, [], (event, value) => {
      if (event === 'onChange') setTitle(value ?? '')
      else if (event === 'onSubmit') create()
    }, ['onChange', 'onSubmit']),
    b.node('Button', { style: 'prominent', disabled: !normalized, testID: 'epic-picker-create', help: 'Create an epic with this task in it' },
      [b.node('Text', { text: 'Create' })], event => { if (event === 'onPress') create() }, ['onPress'])
  ]))
  if (task.epicID) {
    content.push(b.node('Button', { style: 'automatic', destructive: true, testID: 'epic-picker-remove', help: 'Take the task out of its epic' },
      [b.node('Text', { text: 'Remove from Epic' })], event => { if (event === 'onPress') actions.remove() }, ['onPress']))
  }
  const sheet = b.node('Stack', { axis: 'v', spacing: 14, align: 'leading', width: 380 }, content)
  return { tree: modal(b, 'epic-picker', 'Add to Epic', [sheet], actions.cancel, { title: 'Add to Epic', subtitle: task.title, icon: 'square.stack.3d.up.fill', idPrefix: 'epic-picker' }), builder: b }
}

/** BoardTaskManager.maximumLabelNameLength. */
export const maximumLabelNameLength = 40

export type LabelsActions = { toggle: (label: Label, on: boolean) => void; create: (name: string) => void; close: () => void }

/**
 * TaskLabelsSheet: every board label by name, each a row that puts it on the task or takes it
 * off, with its task count, and a field that creates a new label on the task (Create or Return).
 * Blank, overlong and existing names (in any letter case) can't be created.
 */
export function labelsTree(task: Task, labels: Label[], counts: Map<string, number>, newName: string, setName: (name: string) => void, actions: LabelsActions): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const normalized = newName.trim()
  const canCreate = normalized.length > 0 && [...normalized].length <= maximumLabelNameLength &&
    !labels.some(label => label.name.localeCompare(normalized, undefined, { sensitivity: 'accent' }) === 0)
  const create = () => { if (canCreate) actions.create(normalized) }
  const sorted = [...labels].sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }))
  const current = new Set(task.labelIDs)
  const content: PluginNode[] = []
  if (sorted.length === 0) {
    content.push(b.node('Text', { text: 'There are no labels yet. Name one to create it on this task.', size: 12, color: 'secondary', wrap: true, testID: 'task-labels-empty' }))
  } else {
    content.push(b.node('Scroll', { spacing: 6, maxHeight: 260, fillWidth: true }, sorted.map(label => {
      const on = current.has(label.id)
      const countText = tasksText(counts.get(label.id) ?? 0)
      return b.node('Button', {
        style: 'plain', testID: `task-labels-choice-${label.id}`, label: label.name, value: `${on ? 'On' : 'Off'}, ${countText}`,
        help: on ? 'Take this label off the task' : 'Put this label on the task', fillWidth: true
      }, [b.node('Stack', { axis: 'h', spacing: 10, align: 'center', fill: label.color, fillOpacity: on ? 0.16 : 0.06, cornerRadius: 9, stroke: label.color, strokeOpacity: on ? 0.5 : 0.25, fillWidth: true, paddingX: 12, paddingY: 9 }, [
        b.node('Icon', { name: 'tag.fill', size: 11, weight: 'semibold', color: label.color }),
        b.node('Text', { text: label.name, size: 13, weight: 'medium', color: 'text', lineLimit: 1, fillWidth: true }),
        b.node('Text', { text: countText, size: 11, color: 'secondary', lineLimit: 1, fixedSize: true }),
        b.node('Icon', { name: 'checkmark', size: 10, weight: 'bold', color: on ? label.color : 'clear', width: 12 })
      ])], event => { if (event === 'onPress') actions.toggle(label, on) }, ['onPress'])
    })))
  }
  content.push(b.node('Stack', { axis: 'h', spacing: 8, align: 'center', fillWidth: true }, [
    b.node('TextField', { text: newName, placeholder: 'New label', testID: 'task-labels-new-label', fillWidth: true }, [], (event, value) => {
      if (event === 'onChange') setName(value ?? '')
      else if (event === 'onSubmit') create()
    }, ['onChange', 'onSubmit']),
    b.node('Button', { style: 'prominent', disabled: !canCreate, testID: 'task-labels-create', help: 'Create a label with this task on it' },
      [b.node('Text', { text: 'Create' })], event => { if (event === 'onPress') create() }, ['onPress'])
  ]))
  const sheet = b.node('Stack', { axis: 'v', spacing: 14, align: 'leading', width: 380 }, content)
  return { tree: modal(b, 'task-labels', 'Labels', [sheet], actions.close, { title: 'Labels', subtitle: task.title, icon: 'tag.fill', idPrefix: 'task-labels' }), builder: b }
}

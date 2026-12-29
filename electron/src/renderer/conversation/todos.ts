import type { TaskTodo } from '../../api'
import type { PluginNode } from '../atoms/types'
import { TreeBuilder } from '../shell/board/model'

/** TaskTodoWindow.defaultLimit: the most todos the conversation shows at once. */
export const todoLimit = 12
/** TaskTodosLayout: the list's default width and limits, and where it sits from the transcript's leading edge. */
export const todosWidth = 260
const minimumTodosWidth = 120, maximumTodosWidth = 560
/** The messages beside the list keep at least this much, inside the transcript's padding. */
const minimumMessageWidth = 180
export const todosLeading = 12
const todosGap = 12
/** ChatPageAnchorsLayout: the transcript's centered column and the padding inside it. */
export const transcriptMaxWidth = 820
export const transcriptPadding = 28

/** The width to show beside a transcript this wide; a narrow one narrows what shows, not what is saved. */
export function shownTodosWidth(saved: number, transcriptWidth: number): number {
  const room = transcriptWidth - todosLeading - todosGap - transcriptPadding - minimumMessageWidth
  return Math.round(Math.min(Math.max(saved, minimumTodosWidth), Math.max(minimumTodosWidth, Math.min(maximumTodosWidth, room))))
}
/** How far right of the transcript's edge its rows must start to clear the list. */
export const todosClearance = (width: number) => todosLeading + width + todosGap

export const isDone = (todo: TaskTodo) => todo.status === 'completed' || todo.status === 'cancelled'

/**
 * TaskTodoWindow: done todos (completed or cancelled) first and the rest after them, each in list
 * order; past the limit, done todos drop out from the top, only as many as needed, so no undone
 * todo drops while a done one still shows.
 */
export function todoWindow(todos: TaskTodo[], limit = todoLimit): { shown: TaskTodo[]; moreCount: number } {
  const done = todos.filter(isDone)
  const ordered = [...done, ...todos.filter(todo => !isDone(todo))]
  const kept = ordered.slice(Math.min(Math.max(todos.length - limit, 0), done.length))
  const shown = kept.slice(0, limit)
  return { shown, moreCount: kept.length - shown.length }
}

/** How a row reads aloud before its title (TaskTodosOverlay.statusName). */
export const todoStatusName: Record<TaskTodo['status'], string> = {
  pending: 'To do', in_progress: 'In progress', completed: 'Completed', cancelled: 'Cancelled'
}

/**
 * TaskTodosLayout.transcriptInset: how far to move the transcript's rows right so they start
 * `clearance` from its edge: none where the centered column already leaves that room, up to the
 * whole clearance (less the column's own padding) where the column fills the transcript.
 */
export function transcriptInset(clearance: number, transcriptWidth: number): number {
  if (clearance <= 0) return 0
  const centered = 2 * clearance + transcriptMaxWidth - transcriptWidth
  return Math.max(0, Math.min(clearance - transcriptPadding, centered))
}

const markerSize = 14, markerSpacing = 8

/**
 * TaskTodosOverlay's list as an atom tree: a bare, spaced column with no panel or header, valued
 * "done/total", each row reading "<status>: <title>" and valued by its status, then "N more".
 */
export function todosTree(todos: TaskTodo[], width: number): PluginNode {
  const b = new TreeBuilder()
  const done = todos.filter(isDone).length
  const visible = todoWindow(todos)
  const circle = () => b.node('Icon', { name: 'circle', size: markerSize, color: 'secondary' })
  function marker(status: TaskTodo['status']): PluginNode {
    switch (status) {
      case 'pending': return circle()
      case 'in_progress':
        return b.node('Stack', { axis: 'z', width: markerSize, height: markerSize }, [b.node('Spinner', { size: 'mini' })])
      case 'completed':
        return b.node('Stack', { axis: 'z', fill: 'white', capsule: true, stroke: 'secondary', strokeOpacity: 0.5, width: markerSize, height: markerSize, testID: 'conversation-todo-check' },
          [b.node('Icon', { name: 'checkmark', size: 8, weight: 'bold', color: 'black' })])
      case 'cancelled':
        // The empty circle crossed by a line that runs on into the title's strikethrough.
        return b.node('Overlay', { align: 'leading' }, [
          circle(),
          b.node('Stack', { fill: 'secondary', width: markerSize + markerSpacing, height: 1, decorative: true })
        ])
    }
  }
  const rows = visible.shown.map(todo => b.node('Stack', {
    axis: 'h', spacing: markerSpacing, align: 'center', summary: true,
    testID: `conversation-todo-${todo.id}`, label: `${todoStatusName[todo.status]}: ${todo.title}`, value: todo.status,
    fillWidth: true, frameAlign: 'leading'
  }, [
    marker(todo.status),
    b.node('Text', { text: todo.title, size: 13, color: isDone(todo) ? 'secondary' : 'text', wrap: true, strikethrough: todo.status === 'cancelled' })
  ]))
  if (visible.moreCount > 0) {
    rows.push(b.node('Text', {
      text: `${visible.moreCount} more`, size: 12, color: 'secondary', monospacedDigits: true,
      testID: 'conversation-todos-more', value: `${visible.moreCount}`, paddingLeading: 22
    }))
  }
  return b.node('Stack', {
    axis: 'v', spacing: 16, align: 'leading', group: true,
    testID: 'conversation-todos', label: `Todos, ${done} of ${todos.length} done`, value: `${done}/${todos.length}`, width
  }, rows)
}

export type ControlTree = { tree: PluginNode; builder: TreeBuilder }

/** The button above the list, which folds it away. */
export function todosCollapseTree(collapse: () => void): ControlTree {
  const b = new TreeBuilder()
  const icon = b.node('Stack', { width: 20, height: 20 }, [b.node('Icon', { name: 'chevron.left', size: 11, weight: 'semibold', color: 'secondary' })])
  const tree = b.keyed('conversation-todos-collapse', 'Button', { testID: 'conversation-todos-collapse', label: 'Hide todos', help: 'Hide the todos' }, [icon], collapse, ['onPress'])
  return { tree, builder: b }
}

/** The folded list: its progress in a small control that opens it again. */
export function todosExpandTree(todos: TaskTodo[], expand: () => void): ControlTree {
  const b = new TreeBuilder()
  const done = todos.filter(isDone).length
  const content = b.node('Stack', { axis: 'h', spacing: 5, fill: 'panel', capsule: true, stroke: 'secondary', strokeOpacity: 0.3, height: 20, paddingX: 9 }, [
    b.node('Icon', { name: 'checkmark', size: 9, weight: 'bold', color: 'secondary' }),
    b.node('Text', { text: `${done}/${todos.length}`, size: 12, weight: 'medium', color: 'text', monospacedDigits: true }),
    b.node('Icon', { name: 'chevron.right', size: 9, weight: 'semibold', color: 'secondary' })
  ])
  const tree = b.keyed('conversation-todos-expand', 'Button', {
    testID: 'conversation-todos-expand', label: `Show todos, ${done} of ${todos.length} done`, value: `${done}/${todos.length}`, help: 'Show the todos'
  }, [content], expand, ['onPress'])
  return { tree, builder: b }
}

/** The list's trailing edge, which drags its width. */
export function todosResizeTree(width: number, drag: (translation: number) => void, end: () => void): ControlTree {
  const b = new TreeBuilder()
  const tree = b.keyed('conversation-todos-resize-handle', 'ResizeHandle', {
    testID: 'conversation-todos-resize-handle', label: 'Resize todos', value: `${width} points`, width: 10, fillHeight: true
  }, [], (event, value) => { if (event === 'onDrag') drag(Number(value ?? 0)); else if (event === 'onDragEnd') end() }, ['onDrag', 'onDragEnd'])
  return { tree, builder: b }
}

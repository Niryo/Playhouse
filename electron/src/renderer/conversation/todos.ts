import type { TaskTodo } from '../../api'
import type { PluginNode } from '../atoms/types'
import { TreeBuilder } from '../shell/board/model'

/** TaskTodoWindow.defaultLimit: the most todos the conversation shows at once. */
export const todoLimit = 12
/** TaskTodosOverlay: the list's width and where it sits from the transcript's leading edge. */
export const todosWidth = 260
export const todosLeading = 12
/** How far right of the transcript's edge its rows must start to clear the list. */
export const todosClearance = todosLeading + todosWidth + 12
/** ChatPageAnchorsLayout: the transcript's centered column and the padding inside it. */
export const transcriptMaxWidth = 820
export const transcriptPadding = 28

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
 * TaskTodosOverlay.transcriptInset: how far to move the transcript's rows right so they start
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
export function todosTree(todos: TaskTodo[]): PluginNode {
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
    testID: 'conversation-todos', label: `Todos, ${done} of ${todos.length} done`, value: `${done}/${todos.length}`, width: todosWidth
  }, rows)
}

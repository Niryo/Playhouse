import { savedWidth, saveWidth } from '../shell/savedLayout'
import { todosWidth, shownTodosWidth } from './todos'

/**
 * TaskTodosLayout: the todo list's width and whether it is folded away. The full task view and the
 * chat pane beside a plugin page each keep their own, so folding the list in the narrow pane
 * leaves the full view's.
 */
export class TodosLayout {
  private readonly widthKey: string
  private readonly collapsedKey: string
  private saved = $state(todosWidth)
  private resizeStart: number | undefined
  /** The width while a drag is under way; it is saved only when the drag ends. */
  private dragged = $state<number>()
  collapsed = $state(false)

  constructor(inPane: boolean) {
    this.widthKey = inPane ? 'pluginPageTodosWidth' : 'taskTodosWidth'
    this.collapsedKey = inPane ? 'pluginPageTodosCollapsed' : 'taskTodosCollapsed'
    this.saved = savedWidth(this.widthKey) ?? todosWidth
    this.collapsed = localStorage.getItem(this.collapsedKey) === 'true'
  }

  width(transcriptWidth: number) { return shownTodosWidth(this.dragged ?? this.saved, transcriptWidth) }

  setCollapsed(collapsed: boolean) {
    this.collapsed = collapsed
    localStorage.setItem(this.collapsedKey, String(collapsed))
  }

  drag(translation: number, transcriptWidth: number) {
    this.resizeStart ??= this.width(transcriptWidth)
    this.dragged = shownTodosWidth(this.resizeStart + translation, transcriptWidth)
  }

  endDrag() {
    if (this.dragged !== undefined) {
      this.saved = this.dragged
      saveWidth(this.widthKey, this.dragged)
    }
    this.resizeStart = undefined
    this.dragged = undefined
  }
}

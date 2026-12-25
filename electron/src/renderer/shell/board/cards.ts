import type { Task } from '../../../api'

/** What the board does for its cards, in a column or inside an epic. */
export type CardHandlers = {
  open: (task: Task) => void; menu: (task: Task, id: string) => void; start: (task: Task) => void
  dragStarted: (task: Task) => void; dragEnded: () => void
  /** A card plugin's alert (a pull request operation that failed). */
  alert: (title: string, message: string) => void
}

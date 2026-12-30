import type { PluginRecord, Task } from '../../../api'
import type { PluginUIActions } from '../../plugins/host'

/** What the board does for its cards, in a column or inside an epic. */
export type CardHandlers = {
  open: (task: Task) => void; menu: (task: Task, id: string) => void; start: (task: Task) => void
  dragStarted: (task: Task) => void; dragEnded: () => void
  /** A card plugin's alert (a pull request operation that failed). */
  alert: (title: string, message: string) => void
  /** The task card placement's plugins (TaskItemPluginRow): what they can do, opening one's surface, Add here. */
  plugins?: { actions: PluginUIActions; open: (plugin: PluginRecord, task: Task) => void; add: (placement: string) => void }
}

/**
 * The plugin editor's page over the board (KanbanBoardView's pluginSetupPlacement and pluginChat):
 * Add Plugin mode's "Add here" first shows the centered setup (a name, then how the plugin opens),
 * whose Start creating has the daemon create the editor conversation (`plugin author`); the
 * Plugins menu's Edit… opens an existing one. Only one shows at a time, covering the board and
 * any open task, and Back returns to the board. PluginEditorHost draws whichever is set.
 */
import { alertPlugin } from '../alerts.svelte'

export const pluginEditor = $state({
  /** The placement whose setup is showing (startPluginTask). */
  setup: undefined as string | undefined,
  /** The setup's Start creating is under way (isStartingPluginTask). */
  starting: false,
  /** The editor conversation showing (pluginChat), by task ID. */
  sessionID: undefined as string | undefined,
  /** Counts each open, so opening the same editor again (Edit… on the open one) keeps it. */
  opened: 0
})

/** Shows the setup for a plugin at `placement` (startPluginTask); Add Plugin mode ends. */
export function startPluginSetup(placement: string) {
  void window.playhouse.pluginAction({ op: 'mode', enabled: false })
  pluginEditor.sessionID = undefined
  pluginEditor.setup = placement
}

/** The setup's Start creating (finishPluginSetup): the daemon creates the editor, which then opens. */
export async function finishPluginSetup(placement: string, name: string, presentation: string) {
  if (pluginEditor.starting) return
  pluginEditor.starting = true
  try {
    const result = await window.playhouse.pluginAction({ op: 'author', placement, name, presentation })
    if (!result.ok) return alertPlugin('Couldn\u2019t save changes', result.message)
    const id = (result.value as { task?: { id?: string } })?.task?.id
    if (id) openPluginEditor(id.toUpperCase())
  } finally {
    pluginEditor.starting = false
  }
}

/** Opens the editor conversation `id` (openPluginConversation), replacing the setup. */
export function openPluginEditor(id: string) {
  pluginEditor.setup = undefined
  pluginEditor.sessionID = id.toUpperCase()
  pluginEditor.opened += 1
}

/** Back to the board: the setup or the editor closes. */
export function closePluginEditor() {
  pluginEditor.setup = undefined
  pluginEditor.sessionID = undefined
}

/**
 * Add Plugin mode's "Add here" (KanbanNavigationActions.startPluginTask): the mode ends and the
 * plugin setup opens over the board (authoring/editor.svelte.ts), which names the plugin and
 * chooses how it opens before the daemon creates its editor conversation (`plugin author`, the
 * shared WorkspaceManager path the CLI runs).
 */
import type { Navigation } from '../shell/navigation.svelte'
import { startPluginSetup } from './authoring/editor.svelte'

export async function startPluginAuthoring(placement: string, _nav: Navigation, _fail: (message: string) => void) {
  startPluginSetup(placement)
}

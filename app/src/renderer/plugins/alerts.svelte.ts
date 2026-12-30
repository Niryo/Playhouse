/**
 * The window's plugin alerts (PluginManagement.confirm and alert): a plugin's `ui.confirm` and
 * `ui.alert` from any placement outside a popover (a popover confirms inside itself), and the
 * Plugins menu's Delete confirmation, drawn once by PluginAlertHost over the whole window.
 */
import type { PluginConfirmation } from './host'

/** Alert.svelte's AlertModel. */
type AlertModel = { title: string; message?: string; buttons: { title: string; role?: 'cancel' | 'destructive' | 'default'; testID?: string; help?: string; action?: () => void }[] }

export const pluginAlerts = $state({ alert: undefined as AlertModel | undefined })

export function confirmPlugin(question: PluginConfirmation): Promise<boolean> {
  return new Promise(resolve => {
    pluginAlerts.alert = { title: question.title, message: question.message, buttons: [
      { title: question.confirm, role: question.destructive ? 'destructive' : 'default', testID: 'plugin-confirm-button', help: question.confirm, action: () => resolve(true) },
      { title: 'Cancel', role: 'cancel', testID: 'plugin-confirm-cancel', help: 'Cancel', action: () => resolve(false) }
    ] }
  })
}

export function alertPlugin(title: string, message: string) {
  pluginAlerts.alert = { title, message, buttons: [{ title: 'OK', role: 'cancel', testID: 'plugin-alert-ok', help: 'Dismiss' }] }
}

export function confirmPluginDelete(pluginID: string, title: string, message: string) {
  pluginAlerts.alert = { title, message, buttons: [
    { title: 'Delete', role: 'destructive', testID: 'plugin-delete-confirm', help: 'Delete', action: () => void window.playhouse.pluginAction({ op: 'delete', pluginID }) },
    { title: 'Cancel', role: 'cancel', testID: 'plugin-delete-cancel', help: 'Cancel' }
  ] }
}

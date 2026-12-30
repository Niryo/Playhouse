/**
 * What a mounted plugin's `Playhouse.ui` calls do in the window showing it (the native
 * PluginUIActions and PluginHost). The daemon has already refused what the placement can't offer
 * (PluginHostRules) and answered `Playhouse.bridge` and `fetch` itself, so only the window's own
 * actions reach here; an action the view doesn't provide is `unavailable`, as natively.
 */
import type { HostAnswer, HostCall } from './surface.svelte'

export type ComposerEdit = { kind: 'setDraft' | 'insertText' | 'replaceSelection'; text: string } | { kind: 'focus' }
export type PluginConfirmation = { title: string; message: string; confirm: string; destructive: boolean }
export type SkillsFocus = { skillID: string } | { mcpServerID: string } | { signIn: { name: string; provider: string } } | null

/** What an openSkills call asks the Skills page to open on: a skill's editor, an MCP server's editor, or a server filtered with an agent's sign-in started. */
export function skillsFocus(args: Record<string, any> | undefined): SkillsFocus {
  const signIn = args?.signIn && typeof args.signIn === 'object' ? args.signIn : undefined
  if (typeof args?.skillID === 'string') return { skillID: args.skillID }
  if (typeof args?.mcpServerID === 'string') return { mcpServerID: args.mcpServerID }
  if (typeof signIn?.name === 'string' && ['claude', 'codex', 'opencode'].includes(signIn?.provider)) return { signIn: { name: signIn.name, provider: signIn.provider } }
  return null
}

export type PluginUIActions = {
  close?: () => void
  openTask?: (taskID: string) => void
  composer?: (edit: ComposerEdit) => void
  openDiff?: (entry: Record<string, unknown>) => void
  refreshWorkspace?: () => void
  moveTask?: (taskID: string, status: string, pullRequestsMerged: boolean) => void
  alert?: (title: string, message: string) => void
  confirm?: (question: PluginConfirmation) => Promise<boolean>
  newTask?: (schedule: 'once' | 'recurring' | null) => void
  openLoginItems?: () => void
  setMode?: (mode: string) => void
  openSkills?: (focus: SkillsFocus) => void
  editPlugin?: (pluginID: string) => void
  /** Shows a task's native chat, or the main chat for null, beside the page. */
  showChat?: (taskID: string | null) => void
  hideChat?: () => void
  toggleChat?: () => void
}

const unavailable = (message: string): HostAnswer => ({ ok: false, error: { code: 'unavailable', message } })
const invalid = (message: string): HostAnswer => ({ ok: false, error: { code: 'invalid_argument', message } })
const done: HostAnswer = { ok: true, result: null }
const uuid = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/
const statuses = ['Backlog', 'In Progress', 'Waiting Response', 'Blocked', 'Review', 'Done']

/** Answers one `Playhouse.ui` call with `actions`; `builtIn` trusts a merged-pull-request move. */
export async function answerHostCall(call: HostCall, actions: PluginUIActions, builtIn = false): Promise<HostAnswer> {
  const args = (call.arguments && typeof call.arguments === 'object' ? call.arguments : {}) as Record<string, any>
  if (call.kind !== 'ui') return invalid(`Unknown host call ${call.kind}.${call.name}.`)
  const text = typeof args.text === 'string' ? args.text : ''
  switch (call.name) {
    case 'close': actions.close?.(); return done
    case 'openTask':
      if (typeof args.taskID !== 'string' || !uuid.test(args.taskID)) return invalid('openTask needs a task ID.')
      actions.openTask?.(args.taskID.toUpperCase())
      return done
    case 'openDiff':
      if (!actions.openDiff) return unavailable('There is no task\u2019s workspace here.')
      if (typeof args.repository !== 'string' || typeof args.path !== 'string' || typeof args.group !== 'string')
        return invalid('openDiff needs an entry from task.changes.list.')
      actions.openDiff(args)
      return done
    case 'refreshWorkspace':
      if (!actions.refreshWorkspace) return unavailable('There is no task\u2019s workspace here.')
      actions.refreshWorkspace()
      return done
    case 'moveTask':
      if (!actions.moveTask) return unavailable('There is no board here to move a task on.')
      if (typeof args.taskID !== 'string' || !uuid.test(args.taskID) || !statuses.includes(args.status))
        return invalid('moveTask needs a task ID and a board column (status).')
      // Only a built-in plugin's word that the pull requests merged is trusted (PluginHost).
      actions.moveTask(args.taskID.toUpperCase(), args.status, builtIn && args.pullRequestsMerged === true)
      return done
    case 'alert':
      if (!actions.alert) return unavailable('This window can\u2019t show an alert.')
      actions.alert(typeof args.title === 'string' ? args.title : '', typeof args.message === 'string' ? args.message : '')
      return done
    case 'openURL':
      // PluginHostRules has already refused anything but an http or https URL with a host.
      if (typeof args.url === 'string') void window.playhouse.openLink(args.url)
      return done
    case 'confirm': {
      if (!actions.confirm) return unavailable('This window can\u2019t ask to confirm.')
      const confirmed = await actions.confirm({
        title: typeof args.title === 'string' ? args.title : '', message: typeof args.message === 'string' ? args.message : '',
        confirm: typeof args.confirm === 'string' && args.confirm ? args.confirm : 'OK', destructive: args.destructive === true
      })
      return { ok: true, result: confirmed }
    }
    case 'newTask':
      if (!actions.newTask) return unavailable('There is no board here to open a new task on.')
      actions.newTask(args.schedule === 'once' || args.schedule === 'recurring' ? args.schedule : null)
      return done
    case 'showChat':
      if (!actions.showChat) return unavailable('Chat requires a main sidebar page.')
      // The daemon has already refused a malformed ID and a task that doesn't exist.
      actions.showChat(typeof args.taskID === 'string' ? args.taskID.toUpperCase() : null)
      return done
    case 'hideChat':
      if (!actions.hideChat) return unavailable('Chat requires a main sidebar page.')
      actions.hideChat()
      return done
    case 'toggleChat':
      if (!actions.toggleChat) return unavailable('Chat requires a main sidebar page.')
      actions.toggleChat()
      return done
    case 'openLoginItems':
      if (!actions.openLoginItems) return unavailable('This window can\u2019t open Login Items.')
      actions.openLoginItems()
      return done
    case 'composer.setMode':
      if (!actions.setMode) return unavailable('There is no composer at this placement.')
      actions.setMode(typeof args.mode === 'string' ? args.mode : '')
      return done
    case 'openSkills': {
      if (!actions.openSkills) return unavailable('There is no task\u2019s Skills page here.')
      actions.openSkills(skillsFocus(args))
      return done
    }
    case 'editPlugin':
      if (!actions.editPlugin) return unavailable('This window can\u2019t open a plugin\u2019s editor.')
      actions.editPlugin(typeof args.pluginID === 'string' ? args.pluginID : '')
      return done
    case 'composer.setDraft': case 'composer.insertText': case 'composer.replaceSelection': case 'composer.focus':
      if (!actions.composer) return unavailable('There is no composer at this placement.')
      actions.composer(call.name === 'composer.focus' ? { kind: 'focus' } : { kind: call.name.slice('composer.'.length) as 'setDraft', text })
      return done
    default:
      return invalid(`Unknown host call ${call.kind}.${call.name}.`)
  }
}

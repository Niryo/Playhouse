import { isAbsolute } from 'node:path'
import { ipcMain, shell } from 'electron'
import type { SkillsOperation } from '../skills-types'
import { openOnDesktop } from './gtk-theme'
import { outcome } from './outcome'

/**
 * The Skills, Rules & MCP page's daemon commands: the `skills.*`, `rules.*` and `mcp.*` commands
 * the CLI also runs (PlayhouseBridgeRuntime.swift), so the catalog managers stay their only owner.
 * Every argument the renderer supplies is checked here against the command's own fields before
 * it reaches the daemon.
 */

type Field = 'task' | 'string' | 'text' | 'strings' | 'bool' | 'object' | 'provider'

const commands: Record<string, Record<string, Field>> = {
  'skills.list': { taskID: 'task', includeBundled: 'bool' },
  'skills.get': { taskID: 'task', skillID: 'string' },
  'skills.create': { taskID: 'task', name: 'string', description: 'text', body: 'text', fields: 'object', scope: 'string', root: 'string' },
  'skills.update': { taskID: 'task', skillID: 'string', content: 'text' },
  'skills.delete': { taskID: 'task', skillIDs: 'strings' },
  'skills.fix': { taskID: 'task', skillIDs: 'strings' },
  'skills.move': { taskID: 'task', skillID: 'string', scope: 'string', root: 'string' },
  'skills.enable': { taskID: 'task', skillID: 'string', enabled: 'bool', includeBundled: 'bool' },
  'skills.link': { taskID: 'task', skillID: 'string' },
  'skills.unlink': { taskID: 'task', skillID: 'string' },
  'rules.list': { taskID: 'task' },
  'rules.get': { taskID: 'task', ruleID: 'string' },
  'rules.create': { taskID: 'task', name: 'string', paths: 'strings', body: 'text', scope: 'string', root: 'string' },
  'rules.update': { taskID: 'task', ruleID: 'string', content: 'text' },
  'rules.delete': { taskID: 'task', ruleIDs: 'strings' },
  'rules.enable': { taskID: 'task', ruleID: 'string', enabled: 'bool' },
  'rules.link': { taskID: 'task', ruleID: 'string' },
  'rules.unlink': { taskID: 'task', ruleID: 'string' },
  'rules.fix': { taskID: 'task', ruleIDs: 'strings' },
  'mcp.list': { taskID: 'task' },
  'mcp.get': { taskID: 'task', serverID: 'string' },
  'mcp.create': { taskID: 'task', name: 'string', config: 'object', scope: 'string', root: 'string' },
  'mcp.update': { taskID: 'task', serverID: 'string', config: 'object' },
  'mcp.delete': { taskID: 'task', serverIDs: 'strings' },
  'mcp.enable': { taskID: 'task', serverID: 'string', enabled: 'bool' },
  'mcp.link': { taskID: 'task', serverID: 'string' },
  'mcp.fix': { taskID: 'task', serverIDs: 'strings' },
  'mcp.authenticate': { taskID: 'task', provider: 'provider', name: 'string' },
  'mcp.authenticate.wait': { taskID: 'task', provider: 'provider', name: 'string' },
  // Not a daemon command: opens claude.ai's connector settings, where a claude.ai connector is signed in to.
  'mcp.connectors.open': { taskID: 'task' }
}

/** A development or test build (its identifier is an `.e2e.` one, BridgeContract.isTestBundle) never opens a browser. */
const opensBrowser = () => !(process.env.PLAYHOUSE_ELECTRON_ID ?? '').includes('.e2e.')

function openInBrowser(link: unknown) {
  if (typeof link === 'string' && /^https:\/\/[^\s]+$/.test(link) && link.length <= 8192 && opensBrowser()) {
    void openOnDesktop(() => shell.openExternal(link)).catch(error => console.warn(String(error)))
  }
}

const valid: Record<Field, (value: unknown) => boolean> = {
  task: value => typeof value === 'string' && /^[0-9A-Fa-f-]{36}$/.test(value),
  string: value => typeof value === 'string' && value.length <= 4096,
  text: value => typeof value === 'string' && value.length <= 4 * 1024 * 1024,
  strings: value => Array.isArray(value) && value.length <= 1000 && value.every(item => typeof item === 'string' && item.length <= 4096),
  bool: value => typeof value === 'boolean',
  object: value => typeof value === 'object' && value !== null && !Array.isArray(value) && JSON.stringify(value).length <= 1024 * 1024,
  provider: value => value === 'claude' || value === 'codex' || value === 'opencode'
}

/** The daemon command and arguments an operation names, or an error when any argument is wrong. */
export function skillsRequest(operation: SkillsOperation): [string, Record<string, unknown>] {
  const fields = typeof operation?.command === 'string' && Object.hasOwn(commands, operation.command) ? commands[operation.command] : undefined
  if (!fields) throw Error('Invalid catalog command')
  const args = (operation.args ?? {}) as Record<string, unknown>
  if (typeof args !== 'object' || Array.isArray(args)) throw Error('Invalid catalog arguments')
  for (const [key, value] of Object.entries(args)) {
    const field = Object.hasOwn(fields, key) ? fields[key] : undefined
    if (!field || (value !== undefined && value !== null && !valid[field](value))) throw Error(`Invalid ${key}`)
  }
  if (!valid.task(args.taskID)) throw Error('Invalid task')
  return [operation.command, args]
}

type Daemon = {
  call(command: string, args: Record<string, unknown>, timeout?: number): Promise<unknown>
  stream(command: string, args: Record<string, unknown>, event: (type: string, payload: unknown) => void): Promise<unknown>
}

/**
 * The page's IPC: `skills` runs one checked command, `skills-mcp-status` streams each provider's
 * sign-in answer to the window that asked (`skills-mcp-status-update`, by its token), and
 * `skills-reveal` shows a catalog file in Finder.
 */
export function registerSkillsHandlers(daemon: Daemon, authorize: (event: Electron.IpcMainInvokeEvent) => void) {
  ipcMain.handle('skills', (event, operation: SkillsOperation) => {
    authorize(event)
    return outcome(async () => {
      const [command, args] = skillsRequest(operation)
      if (command === 'mcp.connectors.open') return openInBrowser('https://claude.ai/settings/connectors')
      // Creating a task for Fix with Agent starts its worktree, and a sign-in waits for the browser.
      const timeout = command.endsWith('.fix') ? 120_000 : command === 'mcp.authenticate.wait' ? 15 * 60_000 : command === 'mcp.authenticate' ? 120_000 : 30_000
      const result = await daemon.call(command, args, timeout)
      // A started sign-in's link opens in the browser, as the native page opens it.
      if (command === 'mcp.authenticate') openInBrowser((result as { authorizationUrl?: unknown } | null)?.authorizationUrl)
      return result
    })
  })
  ipcMain.handle('skills-mcp-status', (event, taskID: unknown, token: unknown) => {
    authorize(event)
    if (!valid.task(taskID) || typeof token !== 'string' || token.length > 64) throw Error('Invalid status request')
    const sender = event.sender
    return outcome(() => daemon.stream('mcp.status', { taskID, progress: true }, (type, payload) => {
      if (type === 'mcp_status_provider' && !sender.isDestroyed()) sender.send('skills-mcp-status-update', token, payload)
    }))
  })
  ipcMain.handle('skills-reveal', (event, path: unknown) => {
    authorize(event)
    if (typeof path !== 'string' || !isAbsolute(path) || path.length > 4096) throw Error('Invalid path')
    shell.showItemInFolder(path)
  })
}

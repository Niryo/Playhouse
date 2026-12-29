import type { PluginNode } from '../../atoms/types'
import type { TreeBuilder } from '../board/model'
import type {
  McpCatalog, McpProviderStatusUpdate, McpRepository, McpServerConfig, McpServerRecord, McpServerStatus, McpStatusReport, Provider
} from '../../../skills-types'
import { act, anchorBar, card, groupHeader, searchField, text } from './gallery'
import { basename, logoAsset, providerMark, providerName, providerNames } from './model'
import { button, footer, panel } from './panels'

/**
 * The MCP tab (McpServersSectionView.swift) as atom trees: the search and New Server row, the
 * Repo | Global | Managed anchors with the sign-in check's progress, then one scrolling list of
 * each repository's servers, the user's global ones, the organization's managed ones and the
 * servers Claude Code starts that no file defines; and the editor panel that slides up over the
 * page. The rows, badges and forms follow CatalogRows, which the Rules tab shares.
 * McpSection.svelte owns the state and passes what each control does.
 */

const present = (nodes: (PluginNode | null | undefined | false)[]) => nodes.filter((node): node is PluginNode => !!node)
const providers: Provider[] = ['claude', 'codex', 'opencode']

/** A server's name is unique in its scope, so a repository server is told apart by its repository. */
export function serverKey(server: McpServerRecord): string {
  if (server.scope === 'repo') return basename(server.repositoryPath ?? '') + ':' + server.name
  return server.scope === 'global' ? server.name : 'managed:' + server.name
}

export const allServers = (catalog: McpCatalog | undefined): McpServerRecord[] =>
  catalog ? [...catalog.repositories.flatMap(section => section.servers), ...catalog.global, ...catalog.managed] : []

export const emptyReport = (): McpStatusReport => ({ claude: [], codex: [], opencode: [], errors: {}, probing: {} })

/** A report as the daemon answers it, with any part it left out empty. */
export function report(value: unknown): McpStatusReport {
  const record = (value ?? {}) as Partial<McpStatusReport>
  return {
    claude: record.claude ?? [], codex: record.codex ?? [], opencode: record.opencode ?? [],
    errors: record.errors ?? {}, probing: record.probing ?? {}
  }
}

/**
 * McpStatusReport.apply: takes in one provider's newer answer, keeping the others. A partial
 * answer replaces only the servers it reports; the provider's complete answer replaces its part.
 */
export function applyUpdate(current: McpStatusReport, update: McpProviderStatusUpdate): McpStatusReport {
  const next: McpStatusReport = { ...current, errors: { ...current.errors }, probing: { ...current.probing } }
  let part = [...current[update.provider]]
  if (update.complete) part = update.statuses ?? []
  else for (const status of update.statuses ?? []) {
    const index = part.findIndex(each => each.name === status.name)
    if (index >= 0) part[index] = status
    else part.push(status)
  }
  next[update.provider] = part
  if (update.probing?.length) next.probing[update.provider] = update.probing
  else delete next.probing[update.provider]
  if (update.complete || update.error != null) {
    if (update.error != null) next.errors[update.provider] = update.error
    else delete next.errors[update.provider]
  }
  return next
}

/** The providers still probing a server. */
export const probingProviders = (status: McpStatusReport | undefined, name: string) =>
  providers.filter(provider => status?.probing[provider]?.includes(name))

/** The page's error line from a report: each provider that couldn't be asked, by name. */
export function statusErrors(status: McpStatusReport): string | undefined {
  const failures = Object.keys(status.errors).sort().map(key => `${key.charAt(0).toUpperCase()}${key.slice(1)}: ${status.errors[key]}`)
  return failures.length ? failures.join(' ') : undefined
}

const layoutName: Record<string, string> = {
  projectJSON: '.mcp.json', codexProject: '.codex/config.toml', claudeUser: 'Claude ~/.claude.json',
  codexGlobal: 'Codex config.toml', claudeManaged: 'Managed managed-mcp.json'
}

export function linkMessage(server: McpServerRecord): string {
  const missingCodex = !server.nativeProviders.includes('codex')
  if (server.scope === 'repo') {
    return missingCodex
      ? "Playhouse adds it to the repository's .codex/config.toml, so the codex CLI starts it outside Playhouse too in a trusted project. Commit it to share it with teammates."
      : "Playhouse adds it to the repository's .mcp.json, so the claude CLI starts it outside Playhouse too. Commit it to share it with teammates."
  }
  return missingCodex
    ? "Playhouse adds it to Codex's config.toml, so the codex CLI starts it outside Playhouse too."
    : "Playhouse adds it to Claude Code's user servers, so the claude CLI starts it outside Playhouse too."
}

export type McpListState = {
  catalog?: McpCatalog; search: string; status?: McpStatusReport; checking: boolean; signingIn: Set<string>; error?: string
  overrides: Record<string, boolean>; isFixing: boolean; scrollTo?: string; scrollRequest: number
}

export type McpActions = {
  search: (text: string) => void; newServer: () => void; jump: (section: string) => void; open: (server: McpServerRecord) => void
  signIn: (name: string, provider: Provider) => void; connectorSettings: () => void; fix: (server: McpServerRecord) => void
  toggle: (server: McpServerRecord) => void; menu: (server: McpServerRecord, item: string) => void
}

const query = (state: McpListState) => state.search.trim().toLowerCase()

/** The servers whose name or command line contains the search, like the Skills search. */
function filtered(state: McpListState, servers: McpServerRecord[]): McpServerRecord[] {
  const q = query(state)
  return q ? servers.filter(server => server.name.toLowerCase().includes(q) || server.summary.toLowerCase().includes(q)) : servers
}

const enabled = (state: McpListState, server: McpServerRecord) => state.overrides[server.id] ?? server.enabled

// MARK: CatalogRows

export const pageError = (b: TreeBuilder, value: string, testID: string) =>
  text(b, value, { size: 12, color: 'red', testID, fillWidth: true, paddingX: 20, paddingBottom: 4 })
export const footnote = (b: TreeBuilder, value: string, testID: string) => text(b, value, { size: 10, color: 'tertiary', testID, paddingX: 4 })
export const sectionHeader = (b: TreeBuilder, value: string, testID?: string, paddingTop?: number) =>
  text(b, value, { size: 12, weight: 'semibold', testID, paddingX: 4, paddingTop })
export const note = (b: TreeBuilder, value: string, testID: string) => text(b, value, { size: 12, color: 'secondary', testID, paddingX: 4 })
export const flag = (b: TreeBuilder, value: string, testID: string) =>
  b.node('Icon', { name: 'exclamationmark.triangle.fill', size: 11, color: 'orange', testID, label: value, help: value })
export const catalogBadge = (b: TreeBuilder, value: string, icon: string, color: string, testID?: string) =>
  b.node('Stack', { fill: color, fillOpacity: 0.12, capsule: true, testID, paddingX: 6, paddingY: 2 }, [
    b.node('Label', { text: value, icon, size: 10, weight: 'medium', color, lineLimit: 1 })
  ])
export const detail = (b: TreeBuilder, value: string, testID: string, color = 'secondary', wrap = true) =>
  text(b, value, { size: 11, color, wrap: wrap ? true : undefined, testID })

export function fixButton(b: TreeBuilder, name: string, testID: string, disabled: boolean, press: () => void): PluginNode {
  return act(b, 'Button', { style: 'automatic', disabled, controlSize: 'small', testID, help: `Open a task whose agent fixes ${name}` },
    [b.node('Label', { text: 'Fix', icon: 'wand.and.stars' })], { onPress: press })
}

export function enabledToggle(b: TreeBuilder, isOn: boolean, name: string, noun: string, testID: string, toggle: () => void): PluginNode {
  return act(b, 'Toggle', {
    isOn, size: 'mini', testID, label: `${name} enabled`,
    help: isOn ? `Turn the ${noun} off in Playhouse sessions` : `Turn the ${noun} on in Playhouse sessions`
  }, [], { onToggle: toggle })
}

export type CatalogMenuItem = { id: string; title: string; help: string; destructive?: boolean; testID: string }
export function actionsMenu(b: TreeBuilder, name: string, testID: string, items: CatalogMenuItem[][], choose: (id: string) => void): PluginNode {
  return act(b, 'Menu', {
    icon: 'ellipsis', size: 13, weight: 'semibold', items, testID, label: `Actions for ${name}`, help: `More actions for ${name}`, width: 24, height: 24
  }, [], { onMenu: item => { if (item) choose(item) } })
}

/** A list row on one line: what a click opens (the name and its marks), then the controls, which keep their own clicks. */
export function listRow(b: TreeBuilder, testID: string, hint: string, open: () => void, lead: PluginNode[], controls: PluginNode[]): PluginNode {
  return b.node('Stack', { axis: 'h', spacing: 8, group: true, testID, fillWidth: true, paddingX: 12, paddingY: 6 }, [
    act(b, 'PressArea', { pointer: true, hint }, [b.node('Stack', { axis: 'h', spacing: 8 }, [...lead, b.node('Spacer', { minLength: 8 })])],
      { onPress: open, onLongPress: () => {} }),
    ...controls
  ])
}

/** The provider mark leading a row's name (ProviderMarkIcon). */
function markIcon(b: TreeBuilder, server: McpServerRecord, key: string): PluginNode | undefined {
  const mark = providerMark(server.providers, `mcp-provider-${key}`)
  return mark && b.node('Icon', {
    name: mark.icon, asset: mark.asset, size: 11, color: mark.color, width: 12, height: 12, testID: mark.testID, label: mark.label, help: mark.label
  })
}

// MARK: The list

/**
 * The provider's logo and a short "Sign in", so the badge fits the narrow modal's row; its
 * accessibility label still names the provider. A row with a badge for each agent shows only the logos.
 */
function signInLabel(b: TreeBuilder, provider: Provider, waiting: boolean, compact = false): PluginNode {
  return b.node('Stack', {
    axis: 'h', spacing: 4, fill: 'orange', fillOpacity: 0.12, capsule: true, summary: true,
    label: waiting ? 'Waiting for sign-in…' : `Sign in for ${providerName[provider]}`, fixedSize: true, paddingX: 6, paddingY: 2
  }, present([
    waiting ? b.node('Spinner', { size: 'mini' }) : b.node('Icon', { asset: logoAsset[provider], size: 10, color: 'orange', width: 10, height: 10 }),
    !compact && text(b, waiting ? 'Waiting…' : 'Sign in', { size: 10, weight: 'medium', color: 'orange', lineLimit: 1 })
  ]))
}

/** A server an agent is still probing: its status shows when that agent answers. */
function probingMark(b: TreeBuilder, name: string, probing: Provider[], testID: string): PluginNode {
  const names = providerNames(probing)
  return b.node('Spinner', { size: 'mini', testID, label: `Checking ${name} with ${names}…`, help: `Asking ${names} whether ${name} starts and needs a sign-in` })
}

function signInNeeded(state: McpListState, server: McpServerRecord): Provider[] {
  const status = state.status
  if (!status) return []
  return providers.filter(provider => status[provider].some(each => each.name === server.name && each.needsSignIn))
}

function signInButtons(b: TreeBuilder, state: McpListState, server: McpServerRecord, key: string, on: McpActions): PluginNode | undefined {
  const needed = signInNeeded(state, server)
  if (needed.length === 0) return undefined
  return b.node('Stack', { axis: 'h', spacing: 6 }, needed.map(provider => {
    const waiting = state.signingIn.has(`${server.name}|${provider}`)
    return act(b, 'Button', {
      disabled: waiting, testID: `mcp-signin-${key}-${provider}`, label: waiting ? 'Waiting for sign-in…' : `Sign in for ${providerName[provider]}`,
      help: `Open your browser to sign in to ${server.name} for ${providerName[provider]}`
    }, [signInLabel(b, provider, waiting, needed.length > 1)], { onPress: () => on.signIn(server.name, provider) })
  }))
}

function variableNames(server: McpServerRecord): string {
  const parts: string[] = []
  if (server.envNames.length) parts.push('Environment: ' + server.envNames.join(', '))
  if (server.headerNames.length) parts.push('Headers: ' + server.headerNames.join(', '))
  return parts.join(' · ')
}

/** A server's details: its command line or URL, transport, variables, any problem, and where it is defined. */
function hint(b: TreeBuilder, state: McpListState, server: McpServerRecord, key: string): PluginNode {
  const isOn = enabled(state, server)
  return b.node('Stack', { axis: 'v', spacing: 6, align: 'leading', group: true, testID: `mcp-hint-${key}` }, present([
    text(b, server.name, { size: 13, weight: 'semibold' }),
    text(b, server.summary, { size: 11, design: 'monospaced', color: 'secondary', lineLimit: 3, truncation: 'middle', testID: `mcp-summary-${key}` }),
    b.node('Stack', { axis: 'h', spacing: 4 }, present([
      catalogBadge(b, server.transport === 'stdio' ? 'Local' : server.transport.toUpperCase(), server.transport === 'stdio' ? 'terminal' : 'network', 'purple', `mcp-transport-${key}`),
      server.availableOutsidePlayhouse && catalogBadge(b, 'Both CLIs', 'checkmark.seal', 'blue', `mcp-native-${key}`)
    ])),
    (server.envNames.length > 0 || server.headerNames.length > 0) && detail(b, variableNames(server), `mcp-env-${key}`),
    server.issue != null && detail(b, server.issue, `mcp-issue-${key}`, 'orange'),
    server.limitation != null && detail(b, server.limitation, `mcp-limitation-${key}`),
    !isOn && server.alwaysOnFor.length > 0
      ? detail(b, `${providerNames(server.alwaysOnFor)} still ${server.alwaysOnFor.length === 1 ? 'starts' : 'start'} it from its own configuration, so turning it off applies to the other agents only. Delete it to stop it everywhere.`, `mcp-always-on-${key}`, 'orange')
      : server.sharedWith.length > 0 && detail(b, `Playhouse passes it to ${providerNames(server.sharedWith)}.`, `mcp-shared-${key}`, 'secondary', false),
    text(b, server.locations.map(location => layoutName[location.layout] ?? location.layout).join(' · '), { size: 10, color: 'tertiary', wrap: true, testID: `mcp-location-${key}` })
  ]))
}

function menuItems(server: McpServerRecord, key: string): CatalogMenuItem[][] {
  const items: CatalogMenuItem[][] = [[{
    id: 'edit', title: server.editable ? 'Edit…' : 'View…', help: server.editable ? 'Edit the server' : "Read the server's definition", testID: `mcp-edit-${key}`
  }]]
  if (server.locations[0]?.path) items[0].push({ id: 'reveal', title: 'Reveal in Finder', help: 'Show the file that defines the server in Finder', testID: `mcp-reveal-${key}` })
  if (server.editable) {
    if (server.linkable) {
      items.push([{
        id: 'link', title: 'Make Available Outside Playhouse…', help: "Write the server into the configuration of the CLI that doesn't start it yet", testID: `mcp-link-${key}`
      }])
    }
    items.push([{ id: 'delete', title: 'Delete…', destructive: true, help: 'Remove the server from every file that defines it', testID: `mcp-delete-${key}` }])
  }
  return items
}

/** A server on one line, its details in a hint left of the row while the pointer rests on it. */
function row(b: TreeBuilder, state: McpListState, server: McpServerRecord, on: McpActions): PluginNode {
  const key = serverKey(server)
  const probing = probingProviders(state.status, server.name)
  return act(b, 'Popover', { isPresented: false, arrowEdge: 'leading', width: 280, inset: 12, hover: true }, [
    listRow(b, `mcp-row-${key}`, server.summary, () => on.open(server), present([
      markIcon(b, server, key),
      text(b, server.name, { size: 13, weight: 'medium', lineLimit: 1, testID: `mcp-name-${key}` }),
      server.conflict ? flag(b, 'Conflict', `mcp-conflict-${key}`) : server.issue != null && flag(b, 'Problem', `mcp-problem-${key}`)
    ]), present([
      probing.length > 0 && probingMark(b, server.name, probing, `mcp-probing-${key}`),
      signInButtons(b, state, server, key, on),
      server.issue != null && server.scope !== 'managed' && fixButton(b, server.name, `mcp-fix-${key}`, state.isFixing, () => on.fix(server)),
      server.scope !== 'managed' && enabledToggle(b, enabled(state, server), server.name, 'server', `mcp-toggle-${key}`, () => on.toggle(server)),
      actionsMenu(b, server.name, `mcp-actions-${key}`, menuItems(server, key), item => on.menu(server, item))
    ])),
    hint(b, state, server, key)
  ], { onDismiss: () => {} })
}

function rows(b: TreeBuilder, state: McpListState, servers: McpServerRecord[], on: McpActions): PluginNode[] {
  return servers.length ? [card(b, servers.map(server => row(b, state, server, on)))] : []
}

/** Servers Claude Code reports that no file here defines, such as claude.ai connectors and plugin servers. */
function connectors(b: TreeBuilder, state: McpListState, catalog: McpCatalog, on: McpActions): PluginNode[] {
  const known = new Set(allServers(catalog).map(server => server.name))
  const q = query(state)
  const others = (state.status?.claude ?? []).filter(server => !known.has(server.name) && (!q || server.name.toLowerCase().includes(q)))
  const nodes = [sectionHeader(b, 'Also started by Claude Code', undefined, 4)]
  if (!state.status) nodes.push(note(b, 'Checking which claude.ai connectors and plugin servers Claude Code starts on its own…', 'mcp-connectors-hint'))
  else if (others.length === 0) nodes.push(note(b, 'Claude Code starts no other servers.', 'mcp-connectors-empty'))
  if (others.length) nodes.push(card(b, others.map(server => connectorRow(b, state, server, on))))
  return nodes
}

function connectorRow(b: TreeBuilder, state: McpListState, server: McpServerStatus, on: McpActions): PluginNode {
  const probing = probingProviders(state.status, server.name)
  const isConnector = server.name.startsWith('claude.ai ')
  const waiting = state.signingIn.has(`${server.name}|claude`)
  return b.node('Stack', { axis: 'h', spacing: 8, group: true, testID: `mcp-connector-${server.name}`, paddingX: 12, paddingY: 7 }, [
    text(b, server.name, { size: 13, weight: 'medium', lineLimit: 1 }),
    b.node('Spacer'),
    server.needsSignIn
      ? act(b, 'Button', {
        disabled: waiting, testID: `mcp-connector-signin-${server.name}`, label: waiting ? 'Waiting for sign-in…' : 'Sign in for Claude',
        help: isConnector ? `Connect ${server.name} in claude.ai's connector settings` : `Open your browser to sign in to ${server.name} for Claude`
      }, [signInLabel(b, 'claude', waiting)], { onPress: () => { if (isConnector) on.connectorSettings(); else on.signIn(server.name, 'claude') } })
      : probing.length > 0 ? probingMark(b, server.name, probing, `mcp-connector-probing-${server.name}`)
        : catalogBadge(b, server.status, 'circle.fill', 'secondary')
  ])
}

function group(b: TreeBuilder, value: string, label: string, count: number, intro: string, content: PluginNode[]): PluginNode {
  return b.node('Stack', { axis: 'v', spacing: 8, align: 'leading', group: true, scrollID: value, testID: `mcp-group-${value}`, label, fillWidth: true }, [
    groupHeader(b, 'mcp-', { value, label, count, intro }), ...content
  ])
}

export function anchors(state: McpListState) {
  const catalog = state.catalog
  return [
    { value: 'repo', label: 'Repo', count: (catalog?.repositories ?? []).reduce((sum, section) => sum + filtered(state, section.servers).length, 0) },
    { value: 'global', label: 'Global', count: filtered(state, catalog?.global ?? []).length },
    { value: 'managed', label: 'Managed', count: filtered(state, catalog?.managed ?? []).length }
  ]
}

function content(b: TreeBuilder, state: McpListState, on: McpActions): PluginNode[] {
  const catalog = state.catalog
  if (!catalog) return [b.node('Spinner', { size: 'regular', testID: 'mcp-loading', fillWidth: true, frameAlign: 'center' })]
  const counts = Object.fromEntries(anchors(state).map(anchor => [anchor.value, anchor.count]))
  const repo: PluginNode[] = []
  if (catalog.repositories.length === 0) repo.push(note(b, 'This task has no repositories.', 'mcp-empty-repo'))
  for (const section of catalog.repositories) {
    const shown = filtered(state, section.servers)
    repo.push(sectionHeader(b, section.name, `mcp-repo-section-${section.name}`))
    if (shown.length === 0) repo.push(note(b, section.servers.length === 0 ? `No MCP servers in ${section.name}.` : 'No matching servers.', `mcp-empty-${section.name}`))
    repo.push(...rows(b, state, shown, on))
  }
  const global = filtered(state, catalog.global)
  const managed = filtered(state, catalog.managed)
  return [
    ...catalog.problems.map(problem => b.node('Label', {
      text: `${problem.path}: ${problem.message}`, icon: 'exclamationmark.triangle', size: 12, color: 'orange', fillWidth: true, testID: 'mcp-file-problem'
    })),
    group(b, 'repo', 'Repo', counts.repo, "Servers in the task's repositories: .mcp.json, which Claude reads, and .codex/config.toml, which Codex reads. Playhouse passes each one to the agent that would not start it on its own.", repo),
    group(b, 'global', 'Global', counts.global, "Your servers for every repository, from Claude Code's ~/.claude.json and Codex's config.toml. New global servers are written into both, so both CLIs start them.", [
      ...(global.length === 0 ? [note(b, catalog.global.length === 0 ? 'No global MCP servers.' : 'No matching servers.', 'mcp-empty-global')] : []),
      ...rows(b, state, global, on)
    ]),
    group(b, 'managed', 'Managed', counts.managed, "Your organization's managed servers. Claude Code always starts them, and they can't be edited or turned off here.", [
      ...(managed.length === 0 ? [note(b, catalog.managed.length === 0 ? 'No managed MCP servers on this Mac.' : 'No matching servers.', 'mcp-empty-managed')] : []),
      ...rows(b, state, managed, on),
      ...connectors(b, state, catalog, on)
    ])
  ]
}

/** The MCP tab below the page's header. */
export function mcpList(b: TreeBuilder, state: McpListState, on: McpActions): PluginNode {
  return b.node('Stack', { axis: 'v', spacing: 0, align: 'leading', testID: 'mcp-page', group: true, fillWidth: true, fillHeight: true }, present([
    b.node('Stack', { axis: 'h', spacing: 8, paddingX: 20, fillWidth: true }, [
      searchField(b, state.search, 'Search servers', 'mcp-search', on.search),
      act(b, 'Button', { style: 'bordered', controlSize: 'small', testID: 'new-mcp-server-button', help: 'Add an MCP server that both Claude and Codex can use' },
        [b.node('Label', { text: 'New Server', icon: 'plus' })], { onPress: on.newServer })
    ]),
    b.node('Stack', { axis: 'h', spacing: 8, paddingX: 20, paddingY: 12 }, present([
      anchorBar(b, 'mcp-tab-picker', 'mcp-anchor-', anchors(state), on.jump),
      b.node('Spacer'),
      state.checking && b.node('Stack', { axis: 'h', spacing: 5, combine: true, testID: 'mcp-checking-status', label: 'Checking sign-in…' }, [
        b.node('Spinner', { size: 'mini' }), text(b, 'Checking sign-in…', { size: 11, color: 'secondary' })
      ])
    ])),
    state.error != null && pageError(b, state.error, 'mcp-error'),
    b.node('Divider'),
    b.node('Scroll', { spacing: 18, inset: 20, scrollTo: state.scrollTo, scrollRequest: state.scrollRequest, testID: 'mcp-list' }, [
      ...content(b, state, on),
      footnote(b, 'MCP servers give agents tools. Hover one for its details, or click it to open it. Turning a server on or off reaches both agents on their next turn.', 'mcp-provider-timing')
    ])
  ]))
}

// MARK: The editor

export type McpKind = 'Local command' | 'Remote HTTP'

export type McpEditorState = {
  /** Undefined for a new server. */
  server?: McpServerRecord; roots: McpRepository[]; originalTransport: McpServerConfig['transport']
  name: string; kind: McpKind; command: string; args: string; env: string; url: string; headers: string
  destination: string; error?: string; saving: boolean
}

export function editorState(server: McpServerRecord | undefined, config: McpServerConfig, roots: McpRepository[]): McpEditorState {
  const env = config.env ?? {}, headers = config.headers ?? {}
  return {
    server, roots, originalTransport: config.transport, name: '', kind: config.transport === 'stdio' ? 'Local command' : 'Remote HTTP',
    command: config.command ?? '', args: (config.args ?? []).join('\n'),
    env: Object.keys(env).sort().map(key => `${key}=${env[key]}`).join('\n'), url: config.url ?? '',
    headers: Object.keys(headers).sort().map(key => `${key}: ${headers[key]}`).join('\n'), destination: 'global', saving: false
  }
}

/** Managed servers, inline config.toml servers and SSE servers, which Codex can't run, are read-only. */
export const editorEditable = (state: McpEditorState) => (state.server?.editable ?? true) && state.originalTransport !== 'sse'

const lines = (value: string) => value.split('\n').map(line => line.trim()).filter(Boolean)

function pairs(value: string, separator: '=' | ':', label: string): Record<string, string> {
  const result: Record<string, string> = {}
  for (const line of lines(value)) {
    const index = line.indexOf(separator)
    if (index <= 0) throw Error(`Write each ${label} line as ${separator === '=' ? 'NAME=value' : 'Name: value'}.`)
    result[line.slice(0, index).trim()] = line.slice(index + 1).trim()
  }
  return result
}

/** The definition the form describes, or an error naming the line it can't read. */
export function editorConfig(state: McpEditorState): McpServerConfig {
  return state.kind === 'Local command'
    ? { transport: 'stdio', command: state.command, args: lines(state.args), env: pairs(state.env, '=', 'environment'), headers: {} }
    : { transport: 'http', url: state.url, args: [], env: {}, headers: pairs(state.headers, ':', 'header') }
}

function target(state: McpEditorState): string {
  if (state.server) return state.server.locations.map(location => location.path).join(' and ')
  return state.destination === 'global'
    ? "Saved in Claude Code's ~/.claude.json and Codex's config.toml, so both CLIs start it."
    : "Saved in the repository's .mcp.json; Playhouse passes it to Codex. Commit it to share it with teammates."
}

/** A picker with its title before it, the way a native picker shows its label. */
export function picker(b: TreeBuilder, title: string, options: { value: string; label: string }[], selected: string, testID: string,
  change: (value: string) => void, style?: string, disabled = false): PluginNode {
  return b.node('Stack', { axis: 'h' }, [
    text(b, title, { color: disabled ? 'tertiary' : undefined, decorative: true }),
    act(b, 'Segmented', { options, selected, disabled: disabled ? true : undefined, style, testID, label: title }, [], { onChange: value => { if (value) change(value) } })
  ])
}

/** A titled field of a form: its title over its control, a text area the page supplies in a stable slot. */
const field = (b: TreeBuilder, title: string, slot: string) => b.node('Stack', { axis: 'v', spacing: 4, align: 'leading', fillWidth: true, fillOpacity: 0 }, [
  text(b, title, { size: 11, weight: 'semibold' }), b.slot(slot, true)
])

export function mcpEditor(b: TreeBuilder, state: McpEditorState, on: {
  destination: (value: string) => void; kind: (kind: McpKind) => void; name: (value: string) => void; close: () => void; save: () => void
}): PluginNode {
  const editable = editorEditable(state)
  const server = state.server
  const readOnly = server?.scope === 'managed'
    ? 'Your organization manages this server, so it is read-only.'
    : server?.editable === false
      ? 'It is written inline in config.toml, so Playhouse leaves it to you. Edit it there.'
      : 'Playhouse edits local and HTTP servers; edit this SSE server in its file.'
  return panel(b, 'mcp-editor-panel',
    b.node('Stack', { axis: 'v', spacing: 10, align: 'leading', fillWidth: true }, present([
      b.node('Stack', { axis: 'h', spacing: 10, fillWidth: true }, [
        b.node('Icon', { name: 'puzzlepiece.extension', size: 17, color: 'accent' }),
        text(b, server?.name ?? 'New MCP Server', { size: 17, weight: 'semibold', testID: 'mcp-editor-title' }),
        b.node('Spacer')
      ]),
      b.node('Stack', { axis: 'v', spacing: 8, align: 'leading' }, present([
        !server && picker(b, 'Save to', [{ value: 'global', label: 'Global' }, ...state.roots.map(root => ({ value: root.rootPath, label: root.name }))],
          state.destination, 'mcp-editor-scope', on.destination, 'menu'),
        picker(b, 'Kind', [{ value: 'Local command', label: 'Local command' }, { value: 'Remote HTTP', label: 'Remote HTTP' }], state.kind, 'mcp-editor-kind',
          value => on.kind(value as McpKind), undefined, !editable)
      ])),
      text(b, target(state), { size: 12, color: 'secondary', lineLimit: 2, truncation: 'middle', selectable: true, testID: 'mcp-editor-target' }),
      !server && act(b, 'TextField', { text: state.name, placeholder: 'server-name', style: 'rounded', testID: 'mcp-editor-name', label: 'Name', fillWidth: true },
        [], { onChange: value => on.name(value ?? '') }, 'mcp-editor-name')
    ])),
    b.node('Stack', { axis: 'v', spacing: 8, align: 'leading', fillWidth: true }, state.kind === 'Local command' ? [
      field(b, 'Command', 'mcp-command'),
      field(b, 'Arguments, one per line', 'mcp-args'),
      field(b, 'Environment, one NAME=value per line. ${NAME} passes a variable through.', 'mcp-env')
    ] : [
      field(b, 'URL', 'mcp-url'),
      field(b, 'Headers, one Name: value per line. Authorization: Bearer ${TOKEN} reads a token from the environment.', 'mcp-headers')
    ]),
    footer(b, state.error != null ? { text: state.error, color: 'red', testID: 'mcp-editor-error' }
      : !editable ? { text: readOnly, color: 'secondary', testID: 'mcp-editor-read-only' } : undefined, present([
      button(b, editable ? 'Cancel' : 'Close', { style: 'automatic', testID: 'mcp-editor-cancel', help: editable ? 'Discard changes' : 'Close the server' }, on.close),
      editable && button(b, server ? 'Save' : 'Create', {
        style: 'prominent', disabled: state.saving, shortcut: 'cmd+s', testID: 'mcp-editor-save', help: server ? 'Save the server' : 'Create the server'
      }, on.save)
    ])))
}

<!--
  The MCP tab (McpServersSectionView): the servers the daemon reports for the task, the page's
  search and pending switches, the sign-in check (each provider's answer applied as it streams,
  the task's last answer shown at once while it checks again), sign-ins, Fix with Agent, the
  delete and link confirmations, and the editor panel that slides up over the page.
-->
<script lang="ts" module>
  import type { McpStatusReport } from '../../../skills-types'
  /** Each task's last sign-in answer, so reopening the page shows it at once while it checks again. */
  const lastStatus = new Map<string, McpStatusReport>()
</script>

<script lang="ts">
  import { onMount } from 'svelte'
  import type { SkillsFocus } from '../../plugins/host'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { setSlots } from '../../atoms/slots'
  import Alert, { type AlertModel } from '../Alert.svelte'
  import { TreeBuilder } from '../board/model'
  import type { McpCatalog, McpServerConfig, McpServerRecord, Provider } from '../../../skills-types'
  import { call } from './calls'
  import PanelLayer from './PanelLayer.svelte'
  import McpField from './McpField.svelte'
  import {
    applyUpdate, editorConfig, editorEditable, editorState, emptyReport, linkMessage, mcpEditor, mcpList, report, statusErrors,
    type McpEditorState
  } from './mcp'

  let { taskID, panelOpen = $bindable(false), fixTask, focus = null }: {
    taskID: string; panelOpen?: boolean; fixTask: (taskID: string, prompt: string) => void
    /** Opened on a server's editor, or filtered to a server with an agent's sign-in started (openSkills). */
    focus?: SkillsFocus
  } = $props()

  let catalog: McpCatalog | undefined = $state()
  let search = $state('')
  // svelte-ignore state_referenced_locally
  let status: McpStatusReport | undefined = $state(lastStatus.get(taskID))
  let checking = $state(false)
  let recheckRequested = false
  let signingIn = $state(new Set<string>())
  let error: string | undefined = $state()
  let overrides: Record<string, boolean> = $state({})
  let isFixing = $state(false)
  let scrollTo: string | undefined = $state()
  let scrollRequest = $state(0)
  let editor: McpEditorState | undefined = $state()
  let alert: AlertModel | undefined = $state()
  let disposed = false

  $effect(() => { panelOpen = editor != null })

  async function reload() {
    const result = await call<McpCatalog>('mcp.list', { taskID })
    if (result.ok) catalog = result.value
    else error = result.message
  }

  function showStatus(next: McpStatusReport) {
    status = next
    lastStatus.set(taskID, next)
    error = statusErrors(next)
  }

  /** Asks every agent which servers need a sign-in, showing each answer as it arrives. */
  async function checkStatus() {
    // A check asked for while one is running (a sign-in that just finished) runs right after it.
    if (checking) { recheckRequested = true; return }
    checking = true
    do {
      recheckRequested = false
      const result = await window.playhouse.mcpStatus(taskID, update => {
        if (!disposed) showStatus(applyUpdate(status ?? emptyReport(), update))
      }).catch(failure => ({ ok: false as const, message: failure instanceof Error ? failure.message : String(failure) }))
      if (disposed) return
      if (result.ok) showStatus(report(result.value))
      else error = result.message
    } while (recheckRequested)
    checking = false
  }

  async function perform(command: string, args: Record<string, unknown>, reloading = true) {
    const result = await call(command, { taskID, ...args })
    error = result.ok ? undefined : result.message
    if (reloading) await reload()
    return result
  }

  function jump(section: string) {
    scrollTo = section
    scrollRequest += 1
  }

  async function openEditor(server: McpServerRecord) {
    const result = await call<{ config: McpServerConfig }>('mcp.get', { taskID, serverID: server.id })
    if (!result.ok) { error = result.message; return }
    error = undefined
    editor = editorState(server, result.value.config, [])
  }

  async function setEnabled(server: McpServerRecord, value: boolean) {
    overrides = { ...overrides, [server.id]: value }
    const result = await call('mcp.enable', { taskID, serverID: server.id, enabled: value })
    error = result.ok ? undefined : result.message
    if (result.ok) await reload()
    if (overrides[server.id] === value) { const { [server.id]: _, ...rest } = overrides; overrides = rest }
  }

  /** Has the agent start its OAuth sign-in (main opens the link outside a test build), waits for it, then checks again. */
  async function signIn(name: string, provider: Provider) {
    const key = `${name}|${provider}`
    if (signingIn.has(key)) return
    signingIn = new Set([...signingIn, key])
    let failure: string | undefined
    const started = await call('mcp.authenticate', { taskID, provider, name })
    if (!started.ok) failure = started.message
    else {
      const result = await call<{ signedIn: boolean; error?: string }>('mcp.authenticate.wait', { taskID, provider, name })
      if (!result.ok) failure = result.message
      else if (!result.value.signedIn) failure = result.value.error ?? `The sign-in to ${name} wasn't finished.`
    }
    const next = new Set(signingIn); next.delete(key); signingIn = next
    await checkStatus()
    if (failure) error = failure
  }

  async function fix(server: McpServerRecord) {
    if (isFixing) return
    isFixing = true
    const result = await call<{ task: { id: string }; prompt: string }>('mcp.fix', { taskID, serverIDs: [server.id] })
    isFixing = false
    if (!result.ok) { error = result.message; return }
    error = undefined
    fixTask(result.value.task.id, result.value.prompt)
  }

  function menu(server: McpServerRecord, item: string) {
    const path = server.locations[0]?.path
    if (item === 'edit') void openEditor(server)
    else if (item === 'reveal') { if (path) void window.playhouse.revealSkillPath(path) }
    else if (item === 'link') {
      alert = {
        title: `Make ${server.name} available outside Playhouse?`, message: linkMessage(server),
        buttons: [
          { title: 'Add to Both CLIs', role: 'default', testID: 'confirm-link-mcp', help: "Write the server into the configuration of the CLI that doesn't have it",
            action: () => void perform('mcp.link', { serverID: server.id }) },
          { title: 'Cancel', role: 'cancel', help: 'Keep passing the server only in Playhouse sessions' }
        ]
      }
    } else if (item === 'delete') {
      alert = {
        title: `Delete ${server.name}?`,
        message: `This removes ${server.name} from ${server.locations.map(location => location.path).join(' and ')}, so neither Claude nor Codex starts it.`,
        buttons: [
          { title: 'Delete', role: 'destructive', testID: 'confirm-delete-mcp', help: 'Remove the server from every file that defines it',
            action: () => void perform('mcp.delete', { serverIDs: [server.id] }) },
          { title: 'Cancel', role: 'cancel', help: 'Keep the server' }
        ]
      }
    }
  }

  async function save() {
    const current = editor
    if (!current) return
    let config: McpServerConfig
    try { config = editorConfig(current) } catch (failure) { editor = { ...current, error: (failure as Error).message }; return }
    editor = { ...current, saving: true }
    if (current.server) {
      const result = await call('mcp.update', { taskID, serverID: current.server.id, config })
      if (!result.ok) { if (editor) editor = { ...editor, saving: false, error: result.message }; return }
      editor = undefined
      await reload()
      return
    }
    const scope = current.destination === 'global' ? 'global' : 'repo'
    const result = await call<McpServerRecord>('mcp.create', {
      taskID, name: current.name.trim(), config, scope, root: scope === 'repo' ? current.destination : undefined
    })
    if (!result.ok) { if (editor) editor = { ...editor, saving: false, error: result.message }; return }
    editor = undefined
    jump(result.value.scope === 'global' ? 'global' : 'repo')
    search = ''
    await reload()
  }

  /** Escape closes the editor; false when the page should close. */
  export function escape(): boolean {
    if (editor) { editor = undefined; return true }
    return false
  }

  onMount(() => {
    // Opening the page asks the agents which servers need a sign-in while the list loads.
    void checkStatus()
    void reload().then(() => {
      if (disposed || !focus) return
      if ('mcpServerID' in focus) {
        const server = catalog && [...catalog.global, ...catalog.managed, ...catalog.repositories.flatMap(each => each.servers)].find(each => each.id === focus.mcpServerID)
        if (server) void openEditor(server)
      } else if ('signIn' in focus) {
        search = focus.signIn.name
        void signIn(focus.signIn.name, focus.signIn.provider as Provider)
      }
    })
    return () => { disposed = true }
  })

  const edit = (patch: Partial<McpEditorState>) => { if (editor) editor = { ...editor, ...patch } }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = mcpList(b, { catalog, search, status, checking, signingIn, error, overrides, isFixing, scrollTo, scrollRequest }, {
      search: value => { search = value },
      newServer: () => { editor = editorState(undefined, { transport: 'stdio' }, catalog?.repositories ?? []) },
      jump, open: server => void openEditor(server), signIn: (name, provider) => void signIn(name, provider),
      // A claude.ai connector is signed in to on claude.ai; main opens its settings outside a test build.
      connectorSettings: () => void call('mcp.connectors.open', { taskID }),
      fix: server => void fix(server), toggle: server => void setEnabled(server, !(overrides[server.id] ?? server.enabled)), menu
    })
    const panel = editor ? mcpEditor(b, editor, {
      destination: value => edit({ destination: value }), kind: kind => edit({ kind }), name: value => edit({ name: value }),
      close: () => { editor = undefined }, save: () => void save()
    }) : undefined
    return { tree, panel, builder: b }
  })

  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ 'mcp-command': command, 'mcp-args': args, 'mcp-env': env, 'mcp-url': url, 'mcp-headers': headers })
</script>

{#snippet command()}
  {#if editor}<McpField testID="mcp-editor-command" label="Command" placeholder="npx" text={editor.command} readOnly={!editorEditable(editor)} change={value => edit({ command: value })} />{/if}
{/snippet}
{#snippet args()}
  {#if editor}<McpField testID="mcp-editor-args" label="Arguments" multiline text={editor.args} readOnly={!editorEditable(editor)} change={value => edit({ args: value })} />{/if}
{/snippet}
{#snippet env()}
  {#if editor}<McpField testID="mcp-editor-env" label="Environment" multiline text={editor.env} readOnly={!editorEditable(editor)} change={value => edit({ env: value })} />{/if}
{/snippet}
{#snippet url()}
  {#if editor}<McpField testID="mcp-editor-url" label="URL" placeholder="https://example.com/mcp" text={editor.url} readOnly={!editorEditable(editor)} change={value => edit({ url: value })} />{/if}
{/snippet}
{#snippet headers()}
  {#if editor}<McpField testID="mcp-editor-headers" label="Headers" multiline text={editor.headers} readOnly={!editorEditable(editor)} change={value => edit({ headers: value })} />{/if}
{/snippet}

<AtomNode node={built.tree} />
{#if built.panel}<PanelLayer node={built.panel} />{/if}
{#if alert}<Alert {alert} close={() => { alert = undefined }} />{/if}

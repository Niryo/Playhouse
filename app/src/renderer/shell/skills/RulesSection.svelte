<!--
  The Rules tab (RulesSectionView): the instruction files agents follow on every turn, from the
  daemon's rule catalog for the task; the search, the switches that show their new state at
  once, the row actions, the delete and link confirmations, and the rule editor and New Rule
  panels that slide up over the page.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { setSlots } from '../../atoms/slots'
  import Alert, { type AlertModel } from '../Alert.svelte'
  import { TreeBuilder } from '../board/model'
  import type { RuleCatalog, RuleRecord } from '../../../skills-types'
  import { call } from './calls'
  import { newRulePanel, ruleEditor, rulesTree, type NewRuleState, type RuleEditorState } from './rules'
  import PanelLayer from './PanelLayer.svelte'
  import DocumentEditor from './DocumentEditor.svelte'

  let { taskID, panelOpen = $bindable(false), fixTask }: {
    taskID: string; panelOpen?: boolean; fixTask: (taskID: string, prompt: string) => void
  } = $props()

  let catalog: RuleCatalog | undefined = $state()
  let search = $state('')
  let error: string | undefined = $state()
  let scrollTo: string | undefined = $state()
  let scrollRequest = $state(0)
  let overrides: Record<string, boolean> = $state({})
  let isFixing = $state(false)
  let editing: RuleEditorState | undefined = $state()
  let creating: NewRuleState | undefined = $state()
  let alert: AlertModel | undefined = $state()

  $effect(() => { panelOpen = editing != null || creating != null })

  const enabled = (rule: RuleRecord) => overrides[rule.id] ?? rule.enabled

  async function reload() {
    const result = await call<RuleCatalog>('rules.list', { taskID })
    if (result.ok) catalog = result.value
    else error = result.message
  }

  /** Runs an operation, showing its refusal, then rereads the catalog. */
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

  async function openEditor(rule: RuleRecord) {
    const result = await call<{ content: string }>('rules.get', { taskID, ruleID: rule.id })
    if (!result.ok) { error = result.message; return }
    error = undefined
    editing = { rule, content: result.value.content, tab: 'edit', saving: false }
  }

  async function setEnabled(rule: RuleRecord, value: boolean) {
    overrides = { ...overrides, [rule.id]: value }
    const result = await call('rules.enable', { taskID, ruleID: rule.id, enabled: value })
    error = result.ok ? undefined : result.message
    if (result.ok) await reload()
    if (overrides[rule.id] === value) { const { [rule.id]: _, ...rest } = overrides; overrides = rest }
  }

  async function fix(rule: RuleRecord) {
    if (isFixing) return
    isFixing = true
    const result = await call<{ task: { id: string }; prompt: string }>('rules.fix', { taskID, ruleIDs: [rule.id] })
    isFixing = false
    if (!result.ok) { error = result.message; return }
    error = undefined
    fixTask(result.value.task.id, result.value.prompt)
  }

  function confirmDelete(rule: RuleRecord) {
    alert = {
      title: `Delete ${rule.name}?`, message: `This removes ${rule.filePath} from disk for both Claude and Codex.`,
      buttons: [
        { title: 'Delete', role: 'destructive', testID: 'confirm-delete-rule', help: 'Delete the rule file from disk', action: () => void perform('rules.delete', { ruleIDs: [rule.id] }) },
        { title: 'Cancel', role: 'cancel', help: 'Keep the rule' }
      ]
    }
  }

  function confirmLink(rule: RuleRecord) {
    alert = {
      title: `Make ${rule.name} available outside Playhouse?`,
      message: rule.scope === 'repo'
        ? 'Playhouse writes a symlink inside the repository, so the claude and codex CLIs read the rule outside Playhouse too. Commit it to share it with teammates.'
        : 'Playhouse writes a symlink in your home folder, so the claude and codex CLIs read the rule outside Playhouse too.',
      buttons: [
        { title: 'Create Link', role: 'default', testID: 'confirm-link-rule', help: 'Write a symlink so both CLIs read the rule on their own', action: () => void perform('rules.link', { ruleID: rule.id }) },
        { title: 'Cancel', role: 'cancel', help: 'Keep sharing the rule only in Playhouse sessions' }
      ]
    }
  }

  function menu(rule: RuleRecord, item: string) {
    if (item === 'edit') void openEditor(rule)
    else if (item === 'reveal') void window.playhouse.revealSkillPath(rule.filePath)
    else if (item === 'unlink') void perform('rules.unlink', { ruleID: rule.id })
    else if (item === 'link') confirmLink(rule)
    else if (item === 'delete') confirmDelete(rule)
  }

  async function save() {
    const current = editing
    if (!current) return
    editing = { ...current, saving: true }
    const result = await call('rules.update', { taskID, ruleID: current.rule.id, content: current.content })
    if (!result.ok) { if (editing) editing = { ...editing, saving: false, error: result.message }; return }
    editing = undefined
    await reload()
  }

  async function create() {
    const current = creating
    if (!current) return
    creating = { ...current, saving: true }
    const scope = current.destination === 'global' ? 'global' : 'repo'
    const topic = current.form === 'topic'
    const result = await call<RuleRecord>('rules.create', {
      taskID, name: topic ? current.name.trim() : undefined,
      paths: topic ? current.paths.split(',').map(path => path.trim()).filter(path => path !== '') : [],
      body: current.body, scope, root: scope === 'repo' ? current.destination : undefined
    })
    if (!result.ok) { if (creating) creating = { ...creating, saving: false, error: result.message }; return }
    creating = undefined
    jump(result.value.scope === 'global' ? 'global' : 'repo')
    search = ''
    await reload()
  }

  /** Escape closes an open panel; false when the page should close. */
  export function escape(): boolean {
    if (editing) { editing = undefined; return true }
    if (creating) { creating = undefined; return true }
    return false
  }

  onMount(() => { void reload() })

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = rulesTree(b, { catalog, search, error, scrollTo, scrollRequest, isFixing, enabled }, {
      search: value => { search = value },
      newRule: () => { creating = { form: 'shared', name: '', paths: '', body: '', destination: 'global', tab: 'edit', saving: false } },
      jump, open: rule => void openEditor(rule), fix: rule => void fix(rule), toggle: rule => void setEnabled(rule, !enabled(rule)), menu
    })
    const panel = editing
      ? ruleEditor(b, editing, { tab: tab => { if (editing) editing = { ...editing, tab } }, close: () => { editing = undefined }, save: () => void save() })
      : creating
        ? newRulePanel(b, catalog?.repositories ?? [], creating, {
          form: value => { if (creating) creating = { ...creating, form: value } },
          destination: value => { if (creating) creating = { ...creating, destination: value } },
          name: value => { if (creating) creating = { ...creating, name: value } },
          paths: value => { if (creating) creating = { ...creating, paths: value } },
          tab: tab => { if (creating) creating = { ...creating, tab } }, close: () => { creating = undefined }, create: () => void create()
        })
        : undefined
    return { tree, panel, builder: b }
  })

  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ editor: editorSnippet })
</script>

{#snippet editorSnippet()}
  {#if editing}
    <DocumentEditor testID="rule-editor" text={editing.content} readOnly={!editing.rule.editable} change={text => { if (editing) editing = { ...editing, content: text } }} />
  {:else if creating}
    <DocumentEditor testID="new-rule-body" text={creating.body} change={text => { if (creating) creating = { ...creating, body: text } }} />
  {/if}
{/snippet}

<AtomNode node={built.tree} />
{#if built.panel}<PanelLayer node={built.panel} />{/if}
{#if alert}<Alert {alert} close={() => { alert = undefined }} />{/if}

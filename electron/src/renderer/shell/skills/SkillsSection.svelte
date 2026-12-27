<!--
  The Skills tab (SkillsPageView's gallery): the catalog the daemon reports for the task, the
  page's state (search, collapsed groups, selection, pending switches), the row actions, the
  delete and link confirmations, and the editor and New Skill panels that slide up over the page.
  File skills load first and Claude Code's built-ins follow, as natively.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import type { SkillsFocus } from '../../plugins/host'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { setSlots } from '../../atoms/slots'
  import Alert, { type AlertModel } from '../Alert.svelte'
  import { TreeBuilder } from '../board/model'
  import type { SkillCatalog, SkillRecord } from '../../../skills-types'
  import { allSkills, isFixable, pageModel } from './model'
  import { gallery } from './gallery'
  import { newSkillPanel, skillEditor, type NewSkillState, type SkillEditorState } from './panels'
  import { call } from './calls'
  import PanelLayer from './PanelLayer.svelte'
  import DocumentEditor from './DocumentEditor.svelte'

  let { taskID, panelOpen = $bindable(false), selecting = $bindable(false), use, fixTask, focus = null }: {
    taskID: string; panelOpen?: boolean; selecting?: boolean; use: (token: string) => void; fixTask: (taskID: string, prompt: string) => void
    /** Opened on a skill's editor (openSkills). */
    focus?: SkillsFocus
  } = $props()

  let catalog: SkillCatalog | undefined = $state()
  let isLoading = $state(false)
  let search = $state('')
  let collapsed = $state(new Set(['builtin']))
  let selection: Set<string> | undefined = $state()
  let overrides: Record<string, boolean> = $state({})
  let isFixing = $state(false)
  let error: string | undefined = $state()
  let scrollTo: string | undefined = $state()
  let scrollRequest = $state(0)
  let editing: (SkillEditorState & { id: string }) | undefined = $state()
  let creating: NewSkillState | undefined = $state()
  let alert: AlertModel | undefined = $state()

  $effect(() => { panelOpen = editing != null || creating != null })
  $effect(() => { selecting = selection != null })

  function replacing(current: SkillCatalog, record: SkillRecord): SkillCatalog {
    const swap = (skills: SkillRecord[]) => skills.map(each => each.id === record.id ? record : each)
    return {
      ...current, repositories: current.repositories.map(section => ({ ...section, skills: swap(section.skills) })),
      global: swap(current.global), builtin: swap(current.builtin)
    }
  }
  const skill = (id: string) => allSkills(catalog).find(each => each.id === id)
  const enabled = (record: SkillRecord) => overrides[record.id] ?? record.enabled

  async function reload() {
    const quick = await call<SkillCatalog>('skills.list', { taskID, includeBundled: false })
    if (!quick.ok) { error = quick.message; return }
    if (!catalog) catalog = quick.value
    isLoading = true
    const full = await call<SkillCatalog>('skills.list', { taskID, includeBundled: true })
    isLoading = false
    catalog = full.ok ? full.value : quick.value
    if (selection) {
      const known = new Set(allSkills(catalog).map(each => each.id))
      selection = new Set([...selection].filter(id => known.has(id)))
    }
  }

  /** Runs an operation, showing its refusal, then rereads the catalog. */
  async function perform(command: string, args: Record<string, unknown>, reloading = true) {
    const result = await call(command, { taskID, ...args })
    error = result.ok ? undefined : result.message
    if (reloading) await reload()
    return result
  }

  function jump(group: string) {
    const next = new Set(collapsed); next.delete(group); collapsed = next
    scrollTo = group
    scrollRequest += 1
  }

  async function openEditor(record: SkillRecord) {
    const result = await call<{ content: string | null }>('skills.get', { taskID, skillID: record.id })
    if (!result.ok) { error = result.message; return }
    error = undefined
    if (result.value.content == null) return
    editing = { id: record.id, name: record.name, folderPath: record.folderPath, editable: record.editable, content: result.value.content, tab: 'edit', saving: false }
  }

  async function setEnabled(record: SkillRecord, value: boolean) {
    overrides = { ...overrides, [record.id]: value }
    const result = await call<SkillRecord>('skills.enable', { taskID, skillID: record.id, enabled: value, includeBundled: true })
    error = result.ok ? undefined : result.message
    // includeBundled lets the daemon find a Claude Code built-in it knows only from a provider session.
    // The daemon's answer is the skill's new record, which replaces the listed one (catalog.replacing).
    if (result.ok && catalog) catalog = replacing(catalog, result.value)
    if (overrides[record.id] === value) { const { [record.id]: _, ...rest } = overrides; overrides = rest }
  }

  async function fix(records: SkillRecord[]) {
    if (records.length === 0 || isFixing) return
    isFixing = true
    const result = await call<{ task: { id: string }; prompt: string }>('skills.fix', { taskID, skillIDs: records.map(each => each.id) })
    isFixing = false
    if (!result.ok) { error = result.message; return }
    error = undefined
    fixTask(result.value.task.id, result.value.prompt)
  }

  function confirmDelete(records: SkillRecord[]) {
    alert = {
      title: records.length === 1 ? `Delete ${records[0].name}?` : `Delete ${records.length} skills?`,
      message: records.length === 1
        ? `This removes ${records[0].folderPath ?? records[0].name} from disk for both Claude and Codex.`
        : `This removes ${records.map(each => each.name).join(', ')} from disk for both Claude and Codex.`,
      buttons: [
        {
          title: 'Delete', role: 'destructive', testID: 'confirm-delete-skill', help: 'Delete the skill folders from disk',
          action: () => void (async () => {
            await perform('skills.delete', { skillIDs: records.map(each => each.id) }, false)
            if (selection) {
              const next = new Set(selection); for (const each of records) next.delete(each.id)
              selection = next.size === 0 ? undefined : next
            }
            await reload()
          })()
        },
        { title: 'Cancel', role: 'cancel', help: 'Keep the skills' }
      ]
    }
  }

  function confirmLink(record: SkillRecord) {
    alert = {
      title: `Make ${record.name} available outside Playhouse?`,
      message: record.scope === 'repo'
        ? 'Playhouse writes a symlink inside the repository, so the claude and codex CLIs find the skill outside Playhouse too. Commit it to share it with teammates.'
        : 'Playhouse writes a symlink in your home folder, so the claude and codex CLIs find the skill outside Playhouse too.',
      buttons: [
        { title: 'Create Link', role: 'default', testID: 'confirm-link-skill', help: 'Write a symlink so both CLIs find the skill on their own', action: () => void perform('skills.link', { skillID: record.id }) },
        { title: 'Cancel', role: 'cancel', help: 'Keep sharing the skill only in Playhouse sessions' }
      ]
    }
  }

  function menu(record: SkillRecord, item: string) {
    if (item === 'use') { if (enabled(record) && record.providers.length > 0) use('/' + (record.invocationName ?? record.name)) }
    else if (item === 'toggle') void setEnabled(record, !enabled(record))
    else if (item === 'edit') void openEditor(record)
    else if (item === 'reveal') { if (record.folderPath) void window.playhouse.revealSkillPath(record.folderPath) }
    else if (item === 'move-global') void perform('skills.move', { skillID: record.id, scope: 'global' })
    else if (item === 'unlink') void perform('skills.unlink', { skillID: record.id })
    else if (item === 'link') confirmLink(record)
    else if (item === 'delete') confirmDelete([record])
    else if (item.startsWith('move-private:')) void perform('skills.move', { skillID: record.id, scope: 'private', root: item.slice('move-private:'.length) })
    else if (item.startsWith('move-repo:')) void perform('skills.move', { skillID: record.id, scope: 'repo', root: item.slice('move-repo:'.length) })
  }

  async function save() {
    const current = editing
    if (!current) return
    editing = { ...current, saving: true }
    const result = await call('skills.update', { taskID, skillID: current.id, content: current.content })
    if (!result.ok) { if (editing) editing = { ...editing, saving: false, error: result.message }; return }
    editing = undefined
    await reload()
  }

  async function create() {
    const current = creating
    if (!current) return
    creating = { ...current, saving: true }
    const scope = current.destination === 'global' ? 'global' : current.isPrivate ? 'private' : 'repo'
    const result = await call<SkillRecord>('skills.create', {
      taskID, name: current.name.trim(), description: current.description, body: current.body, fields: {}, scope,
      root: scope === 'global' ? undefined : current.destination
    })
    if (!result.ok) { if (creating) creating = { ...creating, saving: false, error: result.message }; return }
    creating = undefined
    jump(result.value.scope === 'global' ? 'global' : 'repo')
    await reload()
  }

  /** Escape: closes a panel, else ends the selection; false when the page should close. */
  export function escape(): boolean {
    if (editing) { editing = undefined; return true }
    if (creating) { creating = undefined; return true }
    if (selection) { selection = undefined; return true }
    return false
  }

  onMount(() => {
    void reload().then(() => {
      const skill = focus && 'skillID' in focus && catalog ? allSkills(catalog).find(each => each.id === focus.skillID) : undefined
      if (skill) void openEditor(skill)
    })
  })

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const model = pageModel({
      catalog, kind: 'skills', scrollTo, scrollRequest, search, selection, enabledOverrides: overrides, collapsedGroups: collapsed,
      isLoadingBuiltins: isLoading, isFixing, error, panelOpen: editing != null || creating != null
    })
    const tree = gallery(b, model, {
      back: () => {}, selectKind: () => {}, jump, search: text => { search = text },
      newSkill: () => { creating = { name: '', description: '', body: '', destination: 'global', isPrivate: false, tab: 'edit', saving: false } },
      fixSelected: () => void fix(allSkills(catalog).filter(each => selection?.has(each.id) && isFixable(each))),
      deleteSelected: () => { const chosen = allSkills(catalog).filter(each => selection?.has(each.id)); if (chosen.length) confirmDelete(chosen) },
      endSelection: () => { selection = undefined },
      press: id => {
        const record = skill(id)
        if (!record) return
        if (selection) {
          if (!record.editable) return
          const next = new Set(selection)
          if (!next.delete(id)) next.add(id)
          selection = next
        } else if (record.folderPath != null) void openEditor(record)
      },
      longPress: id => {
        const record = skill(id)
        if (!record?.editable) return
        selection = new Set([...(selection ?? []), id])
      },
      fix: id => { const record = skill(id); if (record) void fix([record]) },
      toggleGroup: group => { const next = new Set(collapsed); if (!next.delete(group)) next.add(group); collapsed = next },
      menu: (id, item) => { const record = skill(id); if (record) menu(record, item) }
    })
    const panel = editing
      ? skillEditor(b, editing, {
        tab: tab => { if (editing) editing = { ...editing, tab } }, close: () => { editing = undefined }, save: () => void save()
      })
      : creating
        ? newSkillPanel(b, catalog?.repositories ?? [], creating, {
          destination: value => { if (creating) creating = { ...creating, destination: value } },
          togglePrivate: () => { if (creating) creating = { ...creating, isPrivate: !creating.isPrivate } },
          name: value => { if (creating) creating = { ...creating, name: value } },
          description: value => { if (creating) creating = { ...creating, description: value } },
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
    <DocumentEditor testID="skill-editor" text={editing.content} readOnly={!editing.editable} change={text => { if (editing) editing = { ...editing, content: text } }} />
  {:else if creating}
    <DocumentEditor testID="new-skill-body" text={creating.body} change={text => { if (creating) creating = { ...creating, body: text } }} />
  {/if}
{/snippet}

<AtomNode node={built.tree} />
{#if built.panel}<PanelLayer node={built.panel} />{/if}
{#if alert}<Alert {alert} close={() => { alert = undefined }} />{/if}

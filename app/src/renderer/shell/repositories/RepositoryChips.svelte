<!--
  The task header's repositories (TaskConversationView.repositoryBadges and its picker and settings
  state): the chips built by model.ts, the Add repository picker (Command-Shift-R) with its recent
  and suggested repositories, keyboard and Replace, and a chip's settings popover with its branch
  fields, worktree menu, Remove worktree and Add worktree. Every change goes through the daemon's
  task repository operations (`workspace` IPC), the CLI's; a failure reaches `fail`.
  `pickerRequest` opens the picker from outside (the empty conversation's add-repository prompt).
-->
<script lang="ts">
  import type { Task, Worktree } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setLinkOpener, setParentAxis } from '../../atoms/common'
  import {
    activeWorktree, chipsTree, folderName, keyboardMove, pickerTree, sameWorktree, selector, settingsTree,
    type Field, type PickerModel
  } from './model'

  let { task, isNew, readOnly, deferPicker = false, pickerRequest = 0, fail, changed, restoring }: {
    task: Task; isNew: boolean; readOnly: boolean; deferPicker?: boolean; pickerRequest?: number
    fail: (message: string) => void; changed: () => void
    /** The saved repositories a new task is attaching, which its empty heading names meanwhile. */
    restoring: (paths: string[]) => void
  } = $props()

  let pickerOpen = $state(false)
  let overflowOpen = $state(false)
  let search = $state('')
  let highlighted = $state(0)
  let keyboardTarget = $state<PickerModel['keyboardTarget']>()
  let didOverrideDefault = $state(false)
  let recent = $state<string[]>([])
  let suggested = $state<string[]>([])
  let parentFolder = $state<string | undefined>()
  let choosingParent = $state(false)
  let lastSelected = $state<string[]>([])

  // The open settings: the worktree they show, the field being edited and its values.
  let editing = $state<Worktree | undefined>()
  let editingField = $state<Field | undefined>()
  let values = $state<Record<Field, string>>({ branch: '', from: '', to: '' })
  let newBranch = $state('')
  let addingWorktree = $state(false)
  /** Each field's inline editor (settingsTree's identifiers). */
  const fieldIdentifiers: Record<Field, string> = {
    branch: 'conversation-repository-branch', from: 'conversation-repository-branch-from', to: 'conversation-repository-merge-target'
  }

  const attached = $derived(task.worktrees.map(record => record.repositoryPath))
  const blank = $derived(search.trim() === '')
  const showsRecent = $derived(blank && recent.length > 0)
  const usesSavedDefault = $derived(isNew && task.worktrees.length === 0 && blank && !didOverrideDefault && lastSelected.length > 0)
  const available = $derived(showsRecent ? recent : suggested.filter(path => !attached.includes(path) &&
    (search === '' || folderName(path).toLowerCase().includes(search.toLowerCase()) || path.toLowerCase().includes(search.toLowerCase()))))
  // The worktree shown, read fresh from the task so a save or another window's change shows.
  const current = $derived(editing ? task.worktrees.find(record => sameWorktree(record, editing!)) : undefined)

  async function run(operation: Parameters<typeof window.playhouse.workspace>[0], message: string) {
    const result = await window.playhouse.workspace(operation)
    if (!result.ok) {
      fail(`${message}: ${result.message}`)
      return undefined
    }
    fail('')
    changed()
    return result.value as Task | null
  }

  async function loadRecent() {
    recent = await window.playhouse.recentRepositories(task.id).catch(() => [])
  }
  async function loadSuggested() {
    const folder = parentFolder
    if (!folder) return
    const found = await window.playhouse.suggestedRepositories(folder).catch(() => [])
    // A slower load for a folder since replaced mustn't overwrite the current folder's list.
    if (parentFolder === folder) suggested = found
  }
  async function loadSettings() {
    const settings = await window.playhouse.workspaceSettings()
    lastSelected = settings.lastSelectedRepositories
    if (settings.parentFolder !== parentFolder) {
      parentFolder = settings.parentFolder
      suggested = []
      void loadSuggested()
    }
    return settings
  }

  // A new task attaches the saved repositories at once, with the picker closed (TaskConversationView.onAppear).
  $effect(() => {
    if (deferPicker && !isNew) return
    void (async () => {
      const settings = await loadSettings().catch(() => undefined)
      void loadRecent()
      if (isNew && settings?.lastSelectedRepositories.length && task.worktrees.length === 0) {
        restoring(await window.playhouse.gitFolders(settings.lastSelectedRepositories).catch(() => []))
        const restored = await run({ op: 'repository.restore', taskID: task.id, repositoryPaths: settings.lastSelectedRepositories }, "Couldn't add repository")
        if (!restored?.worktrees.length) restoring([])
        void loadRecent()
      } else if (isNew) {
        restoring([])
      }
    })()
  })
  // The attached repositories changed: the recent list leaves them out.
  $effect(() => {
    void attached.join('\n')
    if (deferPicker && !pickerOpen) return
    void loadRecent()
  })
  // Typing resets the highlight; typing anything overrides the saved selection.
  $effect(() => {
    void search
    highlighted = 0
    keyboardTarget = undefined
    if (!blank) didOverrideDefault = true
  })

  // Each new request opens the picker once; the first value is the one already handled.
  // svelte-ignore state_referenced_locally
  let lastRequest = pickerRequest
  $effect(() => {
    if (pickerRequest !== lastRequest) {
      lastRequest = pickerRequest
      showPicker()
    }
  })

  function showPicker() {
    pickerOpen = true
    keyboardTarget = undefined
    if (!deferPicker) void loadRecent()
    void loadSettings().then(() => { if (!suggested.length) void loadSuggested() })
  }

  async function select(paths: string[]) {
    pickerOpen = false
    keyboardTarget = undefined
    search = ''
    const saved = await run({ op: 'repository.select', taskID: task.id, repositoryPaths: paths }, "Couldn't add repository")
    if (saved === undefined) pickerOpen = true
    void loadRecent()
    void loadSettings()
  }
  async function replace(path: string) {
    didOverrideDefault = true
    pickerOpen = false
    keyboardTarget = undefined
    search = ''
    const saved = await run({ op: 'repository.replace', taskID: task.id, repositoryPaths: [path] }, "Couldn't replace repositories")
    if (saved === undefined) pickerOpen = true
    else editing = undefined
    void loadRecent()
    void loadSettings()
  }
  async function chooseParent() {
    if (choosingParent) return
    pickerOpen = false
    choosingParent = true
    const chosen = await window.playhouse.chooseFolder(parentFolder).catch(() => null)
    choosingParent = false
    if (chosen) {
      const result = await window.playhouse.workspace({ op: 'settings.set-parent', path: chosen })
      if (!result.ok) fail(`Couldn't set the repository suggestion folder: ${result.message}`)
      else {
        suggested = []
        await loadSettings()
      }
    }
    pickerOpen = true
  }

  const picker = $derived<PickerModel>({
    parentFolder, isChoosingParent: choosingParent,
    placeholder: isNew && lastSelected.length ? `${lastSelected.map(folderName).join(', ')} ↵` : 'Search repositories…',
    search, listing: showsRecent ? 'recent' : 'suggestion', showsList: showsRecent || parentFolder !== undefined,
    repositories: available, highlighted, focusesSearch: isNew,
    canSubmit: usesSavedDefault || highlighted < available.length, canReplace: task.worktrees.length > 0, keyboardTarget
  })
  const pickerActions = {
    chooseParent: () => void chooseParent(),
    search: (text: string) => { search = text },
    arrow: (direction: string) => {
      if (!available.length) return
      didOverrideDefault = true
      const move = keyboardMove(direction, highlighted, keyboardTarget, available.length, task.worktrees.length > 0)
      highlighted = move.highlighted
      keyboardTarget = move.target
    },
    submit: () => {
      if (keyboardTarget === 'replace' && task.worktrees.length && available[highlighted]) void replace(available[highlighted])
      else if (usesSavedDefault) void select(lastSelected)
      else if (available[highlighted]) { didOverrideDefault = true; void select([available[highlighted]]) }
    },
    select: (path: string) => { didOverrideDefault = true; void select([path]) },
    replace: (path: string) => void replace(path)
  }

  /** editRepositoryWorktree: shows a worktree's settings, working out a pending one's defaults. */
  function edit(worktree: Worktree) {
    editing = worktree
    editingField = undefined
    newBranch = ''
    resetValues(worktree)
    if (worktree.isPending && (worktree.branchFrom === '' || worktree.mergeTarget === undefined) && !readOnly) {
      void window.playhouse.workspace({ op: 'repository.resolve', taskID: task.id, worktree: selector(worktree) }).then(result => {
        if (!result.ok) { fail(`Couldn't read the repository's default branches: ${result.message}`); return }
        changed()
        const resolved = (result.value as Task).worktrees?.find(record => sameWorktree(record, worktree))
        // A field the user began editing meanwhile keeps what they typed.
        if (!resolved || !editing || !sameWorktree(editing, worktree)) return
        if (editingField !== 'from') values.from = resolved.branchFrom
        if (editingField !== 'to') values.to = resolved.mergeTarget ?? ''
      })
    }
  }
  function resetValues(worktree: Worktree) {
    const fresh = task.worktrees.find(record => sameWorktree(record, worktree)) ?? worktree
    values = { branch: fresh.branch, from: fresh.branchFrom, to: fresh.mergeTarget ?? '' }
  }

  /** saveConversationRepository: the edited fields, the defaults worked out first if still undecided. */
  async function save(field: Field) {
    const worktree = current ?? editing
    if (!worktree) return
    const branch = values.branch.trim()
    // The task can receive resolved defaults between opening the editor and saving.
    // Only the field being edited should override the current worktree's values.
    let branchFrom = (field === 'from' ? values.from : worktree.branchFrom || values.from).trim()
    let mergeTarget = (field === 'to' ? values.to : worktree.mergeTarget ?? values.to).trim()
    const awaitsDefaults = worktree.isPending && (worktree.branchFrom === '' || worktree.mergeTarget === undefined)
    if (!branch || (!branchFrom && !awaitsDefaults)) {
      fail("Branch and merge-from values can't be empty.")
      return
    }
    if (awaitsDefaults) {
      const resolved = await run({ op: 'repository.resolve', taskID: task.id, worktree: selector(worktree) }, "Couldn't save repository settings")
      const record = resolved?.worktrees.find(item => sameWorktree(item, worktree))
      if (!branchFrom) branchFrom = record?.branchFrom ?? ''
      if (!mergeTarget) mergeTarget = record?.mergeTarget ?? ''
    }
    const index = task.worktrees.findIndex(record => sameWorktree(record, worktree))
    const saved = await run({
      op: 'repository.edit', taskID: task.id, worktree: selector(worktree), branch, branchFrom, mergeTarget: mergeTarget || undefined
    }, "Couldn't save repository settings")
    if (!saved || editingField !== field) return
    editingField = undefined
    // Show what was saved, which can differ from what was typed (a remote branch-from).
    const record = saved.worktrees[index]
    if (record) {
      editing = record
      values = { branch: record.branch, from: record.branchFrom, to: record.mergeTarget ?? '' }
    }
  }

  async function addWorktree() {
    const worktree = current ?? editing
    if (!worktree || addingWorktree) return
    addingWorktree = true
    const branch = newBranch.trim()
    const saved = await run({ op: 'repository.add-worktree', taskID: task.id, repositoryPath: worktree.repositoryPath, branch: branch || undefined }, "Couldn't add a worktree")
    addingWorktree = false
    if (saved) {
      newBranch = ''
      editing = undefined
    }
  }

  /** removeConversationRepository: one worktree, or with `all` every worktree of its repository. */
  async function remove(worktree: Worktree, all: boolean) {
    const edited = editing
    const saved = await run({ op: 'repository.remove', taskID: task.id, worktree: selector(worktree), allWorktrees: all }, "Couldn't remove repository")
    if (!saved) return
    // The open settings follow the edited worktree, else move to its repository's active one, else close.
    if (edited) {
      const kept = saved.worktrees.find(record => sameWorktree(record, edited))
      const active = kept ? undefined : activeWorktree(saved, edited.repositoryPath)
      if (kept) editing = kept
      else if (active) edit(active)
      else editing = undefined
    }
    void loadRecent()
  }

  // Escape first cancels an open field edit, wherever focus is in the settings (after a failed
  // Save, say), and only a second Escape closes them (#173); the popover hears it after this.
  $effect(() => {
    if (!editingField) return
    const cancelEdit = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || event.isComposing) return
      event.preventDefault()
      event.stopImmediatePropagation()
      const shown = current ?? editing
      if (shown) resetValues(shown)
      editingField = undefined
    }
    window.addEventListener('keydown', cancelEdit, true)
    return () => window.removeEventListener('keydown', cancelEdit, true)
  })
  // Clicking anywhere but the field being edited and its checkmark dismisses the edit unsaved, as
  // the native inline field does when it loses focus.
  $effect(() => {
    const field = editingField
    if (!field) return
    const identifier = fieldIdentifiers[field]
    const dismiss = (event: PointerEvent) => {
      const target = event.target instanceof Element ? event.target : undefined
      if (target?.closest(`[data-testid="${identifier}"], [data-testid="${identifier}-save"]`)) return
      const shown = current ?? editing
      if (shown) resetValues(shown)
      editingField = undefined
    }
    window.addEventListener('pointerdown', dismiss, true)
    return () => window.removeEventListener('pointerdown', dismiss, true)
  })

  const built = $derived(chipsTree(task, {
    readOnly, overflowOpen, pickerOpen, includeLinked: !deferPicker, editingPath: (current ?? editing)?.repositoryPath, addShortcut: 'cmd+shift+r',
    picker: b => pickerTree(b, picker, pickerActions),
    settings: b => {
      const shown = current ?? editing!
      return settingsTree(b, {
        name: folderName(shown.repositoryPath), worktree: shown,
        worktrees: task.worktrees.filter(record => record.repositoryPath === shown.repositoryPath),
        readOnly, editing: editingField, values, newBranch, addingWorktree
      }, {
        pickWorktree: worktree => edit(worktree),
        beginEdit: field => { resetValues(shown); editingField = field },
        change: (field, value) => { values[field] = value },
        save: field => void save(field),
        cancel: () => { resetValues(shown); editingField = undefined },
        removeWorktree: () => void remove(shown, false),
        newBranch: value => { newBranch = value },
        addWorktree: () => void addWorktree()
      })
    }
  }, {
    edit: path => {
      const worktree = activeWorktree(task, path)
      overflowOpen = false
      if (worktree) edit(worktree)
    },
    remove: path => {
      const worktree = activeWorktree(task, path)
      overflowOpen = false
      if (worktree) void remove(worktree, true)
    },
    add: () => { pickerOpen ? (pickerOpen = false) : showPicker() },
    toggleOverflow: () => { overflowOpen = !overflowOpen },
    dismissOverflow: () => { overflowOpen = false },
    dismissSettings: () => { editing = undefined; editingField = undefined },
    dismissPicker: () => { pickerOpen = false }
  }))

  setParentAxis('h')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setLinkOpener(url => void window.playhouse.openExternal(url))
</script>

<div class="chips" data-testid="conversation-repository-chips"><AtomNode node={built.tree} /></div>

<style>
  .chips { display: flex; align-items: center; flex-shrink: 0; }
</style>

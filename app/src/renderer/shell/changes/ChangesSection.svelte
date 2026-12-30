<!--
  The task sidebar's Changes section (the built-in ChangesPlugin): reads the task's Git changes
  (`task changes list`) whenever `revision` changes, keeping what it shows until the new list
  arrives, so a refresh never flashes the loading notice; marks files viewed or unviewed through
  the daemon and asks the view to refresh; opens a file's diff. Whether the section is collapsed
  is the plugin's saved `collapsed` state, shared by every task and with the native app. On the
  sidebar's rail it shows only the pending count.
-->
<script lang="ts">
  import type { ChangeEntry, ChangeInventory } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { changesTree } from './model'

  let { taskID, revision, rail, openKey, open, refresh }: {
    taskID: string; revision: number; rail: boolean; openKey?: string
    open: (entry: ChangeEntry) => void; refresh: () => void
  } = $props()

  let inventory = $state<ChangeInventory>()
  let loadError = $state<string>()
  let viewedExpanded = $state(false)
  let savedCollapsed = $state(false)
  /** A toggle not yet saved, so the section folds at once. */
  let pendingCollapsed = $state<boolean>()
  const collapsed = $derived(pendingCollapsed ?? savedCollapsed)

  void window.playhouse.changesCollapsed().then(value => { savedCollapsed = value }).catch(() => {})

  let loadedTask = ''
  let sequence = 0
  $effect(() => {
    const id = taskID
    void revision
    if (id !== loadedTask) {
      loadedTask = id
      inventory = undefined
      loadError = undefined
    }
    const current = ++sequence
    let timer: ReturnType<typeof setTimeout> | undefined
    function failed(message: string, retry: boolean) {
      if (current !== sequence) return
      if (retry && message.includes('Bridge closed')) timer = setTimeout(() => read(false), 500)
      else loadError = message
    }
    function read(retry: boolean) {
      void window.playhouse.changes(id).then(result => {
        // A newer revision or another task restarted the load; its result wins.
        if (current !== sequence) return
        if (result.ok) {
          inventory = result.value
          loadError = undefined
        } else {
          failed(result.message, retry)
        }
      }).catch(error => {
        failed(error instanceof Error ? error.message : String(error), retry)
      })
    }
    read(true)
    return () => { sequence++; clearTimeout(timer) }
  })

  function toggleCollapsed() {
    const next = !collapsed
    pendingCollapsed = next
    void window.playhouse.setChangesCollapsed(next).then(result => {
      // A failed save springs back to the saved state; the changes themselves still read fine.
      if (result.ok) savedCollapsed = next
      pendingCollapsed = undefined
    }).catch(() => { pendingCollapsed = undefined })
  }

  function mark(op: 'mark-viewed' | 'mark-unviewed' | 'mark-all-viewed', entry?: ChangeEntry) {
    const operation = op === 'mark-all-viewed' ? { op, taskID } : { op, taskID, repository: entry!.repository, path: entry!.path }
    void window.playhouse.changeOperation(operation).then(result => {
      if (result.ok) refresh()
      else loadError = result.message
    }).catch(error => { loadError = error instanceof Error ? error.message : String(error) })
  }

  const built = $derived(changesTree(
    { inventory, loadError, collapsed, viewedExpanded, rail, openKey },
    { toggleCollapsed, toggleViewed: () => { viewedExpanded = !viewedExpanded }, refresh, open, mark }
  ))
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setParentAxis('v')
</script>

<div class="changes" class:rail class:collapsed><AtomNode node={built.tree} /></div>

<style>
  .changes { display: flex; flex-direction: column; min-height: 0; }
  .changes:not(.rail):not(.collapsed) { flex: 1 1 0; }
  .changes > :global(*) { flex: 1 1 auto; min-height: 0; }
</style>

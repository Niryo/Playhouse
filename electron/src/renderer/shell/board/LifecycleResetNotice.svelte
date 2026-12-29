<!--
  The notice that some task worktrees were kept (KanbanBoardView.lifecycleResetBanner), built from
  the same atoms: once the daemon's one-time task lifecycle rollout has cleared the tasks, it lists
  the dirty managed worktrees it kept, until OK dismisses it. The board reads the notice once its
  first task list arrives, as the native board does on appearing (takeLifecycleResetNotice).
  It lies over the top of the board's lane, where the native banner heads the columns.
-->
<script lang="ts">
  import Alert from '../Alert.svelte'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { TreeBuilder } from './model'

  let { ready }: { ready: boolean } = $props()

  let notice = $state<string | undefined>()
  let read = false
  $effect(() => {
    if (!ready || read) return
    read = true
    void window.playhouse.takeLifecycleResetNotice().then(retained => {
      if (retained.length) notice = 'Existing tasks were cleared. These dirty managed worktrees were kept:\n\n' + retained.join('\n')
    }, () => undefined)
  })

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = b.node('Panel', { fill: 'panel', fillOpacity: 1, cornerRadius: 0, testID: 'task-lifecycle-reset-notice', fillWidth: true, padding: 12, paddingX: 6 }, [
      b.node('Stack', { axis: 'h', spacing: 12, align: 'top', fillWidth: true }, [
        b.node('Icon', { name: 'exclamationmark.triangle.fill', color: 'orange' }),
        b.node('Stack', { spacing: 4, align: 'leading' }, [
          b.node('Text', { text: 'Some task worktrees were kept', size: 12, weight: 'semibold', testID: 'task-lifecycle-reset-title' }),
          b.node('Text', { text: notice ?? '', size: 11, wrap: true, testID: 'task-lifecycle-reset-details', value: notice ?? '' })
        ]),
        b.node('Spacer', { minLength: 8 }),
        b.node('Button', { style: 'automatic', testID: 'dismiss-task-lifecycle-reset-notice', help: 'Dismiss worktree notice' },
          [b.node('Text', { text: 'OK' })], event => { if (event === 'onPress') notice = undefined }, ['onPress'])
      ])
    ])
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

{#if notice}
  <div class="notice"><AtomNode node={built.tree} /></div>
  <Alert alert={{
    title: 'Some task worktrees were kept', message: notice,
    buttons: [{ title: 'OK', role: 'cancel', testID: 'dismiss-task-lifecycle-reset-alert' }]
  }} close={() => { notice = undefined }} />
{/if}

<style>
  .notice { position: absolute; top: 0; left: 0; right: 0; z-index: 3; }
</style>

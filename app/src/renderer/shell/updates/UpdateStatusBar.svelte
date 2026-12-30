<!--
  The Linux window's update row under its title bar (LinuxUpdateStatusBar), for a release build:
  the last error, the install notice and its release notes, and the phase's buttons.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { TreeBuilder } from '../board/model'
  import { statusBarTree } from './model'
  import { updates } from './state.svelte'

  let notesShown = $state(false)
  onMount(() => updates.follow())
  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = statusBarTree(b, updates.state, notesShown, { run: action => updates.run(action), showNotes: shown => { notesShown = shown } })
    return { tree, builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

{#if built.tree}<AtomNode node={built.tree} />{/if}

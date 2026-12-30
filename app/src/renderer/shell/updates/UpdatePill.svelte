<!--
  The update button at the trailing end of the macOS title bar (UpdatePill and
  UpdateTitlebarAccessory): the offer and its download, restart and failure states, or once an
  update installed (or didn't) its notice, whose What's new popover closing dismisses it. Hidden
  on development builds and when there is nothing to say.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { TreeBuilder } from '../board/model'
  import { pillTree } from './model'
  import { updates } from './state.svelte'

  let notesShown = $state(false)
  onMount(() => updates.follow())
  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = pillTree(b, updates.state, notesShown, { run: action => updates.run(action), showNotes: shown => { notesShown = shown } })
    return { tree, builder: b }
  })
  setParentAxis('h')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

{#if built.tree}<span class="pill"><AtomNode node={built.tree} /></span>{/if}

<style>
  /* The bar drags the window; the button takes its own clicks. */
  .pill { display: inline-flex; align-items: center; flex-shrink: 0; -webkit-app-region: no-drag; }
</style>

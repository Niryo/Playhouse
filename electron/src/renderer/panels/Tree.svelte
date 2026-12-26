<!--
  An atom tree whose events reach its own builder's handlers, so a composite inside another
  view (the conversation's panels) dispatches without taking over its parent's atoms.
-->
<script lang="ts">
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis, type Axis } from '../atoms/common'
  import type { PluginNode } from '../atoms/types'
  import type { TreeBuilder } from '../shell/board/model'

  let { tree, builder, axis = 'v' }: { tree: PluginNode; builder?: TreeBuilder; axis?: Axis } = $props()
  // svelte-ignore state_referenced_locally
  setParentAxis(axis)
  setDispatch((node, event, value) => builder?.dispatch(node, event, value))
</script>

<AtomNode node={tree} />

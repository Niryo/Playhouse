<!--
  A catalog demo's Electron side: one atom tree (a composite grafted into the demo's controls and
  readouts) whose events reach the demo's handlers. `slots` fills the tree's native slots.
-->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { setSlots } from '../../atoms/slots'
  import type { PluginNode } from '../../atoms/types'
  import type { TreeBuilder } from '../../shell/board/model'

  let { built, slots = {} }: { built: { tree: PluginNode; builder: TreeBuilder }; slots?: Record<string, Snippet> } = $props()
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  // svelte-ignore state_referenced_locally
  setSlots(slots)
</script>

<AtomNode node={built.tree} />

<!--
  A sheet the board builds as an atom tree (organize.ts: the epic list, Add to Epic, Labels):
  `build` makes the tree, rebuilt as what it reads changes, and its events reach the handlers it set.
-->
<script lang="ts">
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import type { PluginNode } from '../../atoms/types'
  import type { TreeBuilder } from './model'

  let { build }: { build: () => { tree: PluginNode; builder: TreeBuilder } } = $props()

  const built = $derived(build())
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="presenter"><AtomNode node={built.tree} /></div>

<style>
  .presenter { position: absolute; width: 0; height: 0; overflow: hidden; }
</style>

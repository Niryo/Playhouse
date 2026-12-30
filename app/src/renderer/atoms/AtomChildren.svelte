<!-- A node's atom children in order, keyed by their stable node IDs. -->
<script lang="ts">
  import AtomNode from './AtomNode.svelte'
  import type { PluginNode } from './types'

  let { nodes }: { nodes: PluginNode[] | undefined } = $props()
</script>

{#each (nodes ?? []).filter(child => child.type !== '#text') as child (child.id)}<AtomNode node={child} />{/each}

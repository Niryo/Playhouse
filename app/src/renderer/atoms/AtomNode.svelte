<!--
  One node of a plugin tree: an atom's view from the registry, a string child, or a native
  composite's `#slot` (slots.ts), which renders the snippet the composite named.
-->
<script lang="ts">
  import { registry } from './registry'
  import { getSlots } from './slots'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const View = $derived(registry[node.type])
  const slots = getSlots()
</script>

{#if node.type === '#text'}{node.text ?? ''}{:else if node.type === '#slot'}{@render slots[node.text ?? '']?.()}{:else if View}{#key node.props?.axis}<View {node} />{/key}{:else}<span class="error" data-testid="plugin-node-error">Unknown atom &lt;{node.type}&gt;</span>{/if}

<style>
  .error { color: var(--ph-color-red); font-size: 11px; }
</style>

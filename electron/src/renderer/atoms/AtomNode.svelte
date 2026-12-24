<!-- One node of a plugin tree: an atom's view from the registry, or a string child. -->
<script lang="ts">
  import { registry } from './registry'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const View = $derived(registry[node.type])
</script>

{#if node.type === '#text'}{node.text ?? ''}{:else if View}<View {node} />{:else}<span class="error" data-testid="plugin-node-error">Unknown atom &lt;{node.type}&gt;</span>{/if}

<style>
  .error { color: var(--ph-color-red); font-size: 11px; }
</style>

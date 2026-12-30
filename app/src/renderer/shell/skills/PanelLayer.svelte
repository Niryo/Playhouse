<!--
  Where a Skills, Rules & MCP panel slides up: over the whole page, inset 20 points from its sides
  and top, above a light dimming that blocks the list under its margins (SkillsPageView's panels).
-->
<script lang="ts">
  import AtomNode from '../../atoms/AtomNode.svelte'
  import type { PluginNode } from '../../atoms/types'
  import { phFly } from '../../design/motion'

  let { node }: { node: PluginNode } = $props()
</script>

<div class="dim"></div>
<div class="layer" transition:phFly={{ y: 200 }}><AtomNode {node} /></div>

<style>
  .dim { position: absolute; inset: 0; z-index: 2; background: rgb(0 0 0 / 0.18); }
  .layer { position: absolute; inset: 20px 20px 0; z-index: 3; display: flex; flex-direction: column; min-height: 0; }
  .layer :global([data-testid="new-skill-private"]) { flex-direction: row-reverse; }
  .layer :global(.text) { overflow-wrap: anywhere; }
</style>

<!--
  Divider (AtomDivider): a one-point separator line in AppKit's separator color, across the
  parent stack (horizontal in a column, vertical in a row) and as long as its frame allows.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const vertical = axis === 'h'
</script>

<div class="ph-atom divider" class:vertical data-atom="Divider" role="separator" aria-orientation={vertical ? 'vertical' : 'horizontal'}
  {...accessibility(prop)} style={css(frameStyle(prop, { axis }))}><AtomOutline atom="Divider" /></div>

<style>
  .divider { flex-shrink: 0; align-self: stretch; height: 1px; min-width: 0; background: var(--ph-color-separator); }
  .divider.vertical { height: auto; width: 1px; align-self: stretch; }
</style>

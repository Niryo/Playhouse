<!--
  Spacer (AtomSpacer): flexible empty space along the parent stack's axis, at least `minLength`
  (SwiftUI's default 8 points) long; in a layered stack it takes no room.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const length = $derived(typeof prop.minLength === 'number' ? prop.minLength : 8)
  const grow = $derived(axis === 'h' ? `flex:1 1 ${length}px;min-width:${length}px` : axis === 'v' ? `flex:1 1 ${length}px;min-height:${length}px` : '')
</script>

<div class="ph-atom spacer" data-atom="Spacer" aria-hidden="true" {...accessibility(prop)} style={css(grow, frameStyle(prop, { axis }))}>
  <AtomOutline atom="Spacer" /></div>

<style>
  .spacer { align-self: stretch; }
</style>

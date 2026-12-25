<!--
  Spinner (AtomSpinner): an indeterminate activity indicator, AppKit's spinning progress view at
  its control size: mini, small (the default) or regular. Its spokes fade around the circle and
  step round once per --ph-spinner-period, which reduced motion slows.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const size = $derived(prop.size === 'mini' ? 10 : prop.size === 'regular' ? 32 : 16)
  const spokes = 8
</script>

<span class="ph-atom spinner" data-atom="Spinner" role="progressbar" aria-busy="true"
  aria-label={typeof prop.label === 'string' ? undefined : 'Loading'} {...accessibility(prop)}
  style={css(`width:${size}px;height:${size}px`, frameStyle(prop, { axis }))}>
  <svg class="wheel" viewBox="0 0 32 32" width={size} height={size} aria-hidden="true">
    {#each Array.from({ length: spokes }, (_, index) => index) as index (index)}
      <line x1="16" y1="2.5" x2="16" y2="9.5" stroke="currentColor" stroke-width="2.6" stroke-linecap="round"
        transform={`rotate(${-index * 360 / spokes} 16 16)`} opacity={1 - index * 0.75 / spokes} />
    {/each}
  </svg>
  <AtomOutline atom="Spinner" />
</span>

<style>
  .spinner { display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0; color: var(--ph-color-secondary); }
  .wheel { animation: ph-spin var(--ph-spinner-period) steps(8, end) infinite; }
  @keyframes ph-spin { to { transform: rotate(360deg); } }
</style>

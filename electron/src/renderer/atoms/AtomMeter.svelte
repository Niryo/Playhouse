<!--
  Meter (AtomMeter): a capsule usage bar `thickness` points tall (3 by default) across its frame,
  its track the primary color at `trackOpacity` (0.12) and its fill `color` (the accent) covering
  `fraction` (0...1) of it, never narrower than `minFill` points. A progress bar to assistive
  technology when it has a label, hidden otherwise.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { color } from './color'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const fraction = $derived(Math.min(1, Math.max(0, typeof prop.fraction === 'number' ? prop.fraction : 0)))
  const thickness = $derived(typeof prop.thickness === 'number' ? prop.thickness : 3)
  const track = $derived(color('primary', typeof prop.trackOpacity === 'number' ? prop.trackOpacity : 0.12))
  const fill = $derived(color(prop.color) ?? 'var(--ph-color-accent)')
  const minFill = $derived(typeof prop.minFill === 'number' ? prop.minFill : 0)
  const labelled = $derived(typeof prop.label === 'string')
</script>

<div class="ph-atom meter" data-atom="Meter" {...accessibility(prop)}
  role={labelled ? 'progressbar' : undefined} aria-hidden={labelled ? undefined : 'true'}
  aria-valuemin={labelled ? 0 : undefined} aria-valuemax={labelled ? 100 : undefined}
  aria-valuenow={labelled ? Math.round(fraction * 100) : undefined}
  aria-valuetext={labelled && typeof prop.value === 'string' ? prop.value : undefined}
  style={css(axis === 'h' ? 'flex:1 1 0' : 'width:100000px;max-width:100%', `height:${thickness}px`, frameStyle(prop, { axis }))}>
  <div class="track" style={css(`background:${track}`)}>
    <div class="fill" style={css(`background:${fill}`, `width:min(100%, max(${minFill}px, ${fraction * 100}%))`)}></div>
  </div>
  <AtomOutline atom="Meter" />
</div>

<style>
  /* Greedy like SwiftUI's capsule: as wide as its parent lets it be. */
  .meter { display: flex; align-items: center; min-width: 0; }
  .track { position: relative; width: 100%; height: 100%; border-radius: 9999px; overflow: hidden; }
  .fill { position: absolute; left: 0; top: 0; bottom: 0; border-radius: 9999px; transition: width var(--ph-duration-base) var(--ph-ease-standard); }
</style>

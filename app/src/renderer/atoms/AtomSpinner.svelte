<!--
  Spinner (AtomSpinner): an indeterminate activity indicator, AppKit's spinning progress view at
  its control size: mini, small (the default) or regular. As AppKit does, it steps through a strip
  of 24 frames (spinnerFrames.ts) once per --ph-spinner-period, which reduced motion slows. Only
  the strip's transform animates, so a running spinner repaints nothing. A capture with animations
  disabled shows the first frame, the one the native snapshot tool holds AppKit's spinner at.
-->
<script module lang="ts">
  import { frameStrip } from './spinnerFrames'

  // Every spinner shares one strip, named once on the root.
  document.documentElement.style.setProperty('--ph-spinner-frames', frameStrip)
</script>

<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import { frameCount } from './spinnerFrames'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const size = $derived(prop.size === 'mini' ? 10 : prop.size === 'regular' ? 32 : 16)
</script>

<span class="ph-atom spinner" data-atom="Spinner" role="progressbar" aria-busy="true"
  aria-label={typeof prop.label === 'string' ? undefined : 'Loading'} {...accessibility(prop)}
  style={css(`width:${size}px;height:${size}px`, frameStyle(prop, { axis }))}>
  <span class="wheel" style="width:{size}px;height:{size}px" aria-hidden="true">
    <span class="strip" style="width:{size * frameCount}px"></span>
  </span>
  <AtomOutline atom="Spinner" />
</span>

<style>
  .spinner { display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0; }
  .wheel { display: block; flex-shrink: 0; overflow: hidden; }
  .strip {
    display: block; height: 100%; background: light-dark(#000000, #ffffff); mask-image: var(--ph-spinner-frames); mask-size: 100% 100%;
    animation: ph-spin var(--ph-spinner-period) steps(24, end) infinite;
  }
  @keyframes ph-spin { to { transform: translateX(-100%); } }
</style>

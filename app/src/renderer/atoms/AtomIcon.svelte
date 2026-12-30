<!--
  Icon (AtomIcon): an SF Symbol (`name`) through PHIcon, or a named app image (`asset`) as a
  template in its color, or in its own colors with `original`. A size, weight or text style sets
  the icon's font (13 points where it names no size); an icon with none takes the surrounding font.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { assets } from '../design/assets'
  import { color } from './color'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import { fontStyle } from '../design/typography'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const font = $derived(fontStyle({ size: prop.size, weight: prop.weight, textStyle: prop.textStyle }))
  const asset = $derived(typeof prop.asset === 'string' ? assets.get(prop.asset) : undefined)
  const tint = $derived(color(prop.color))
  const assetSize = $derived(`width:${prop.width ?? prop.size ?? 16}px;height:${prop.height ?? prop.size ?? 16}px`)
</script>

<span class="ph-atom icon" data-atom="Icon" {...accessibility(prop)} role={prop.label ? 'img' : undefined}
  aria-hidden={prop.label ? undefined : 'true'} style={css(font, tint && `color:${tint}`, frameStyle(prop, { axis }))}>
  {#if asset && prop.original === true}
    <img src={asset} alt="" style={css(assetSize, 'object-fit:contain')}>
  {:else if asset}
    <span class="template" style={css(assetSize, `-webkit-mask-image:url("${asset}");mask-image:url("${asset}")`)}></span>
  {:else}
    <PHIcon name={typeof prop.name === 'string' ? prop.name : 'questionmark'} />
  {/if}
  <AtomOutline atom="Icon" />
</span>

<style>
  .icon { display: inline-flex; align-items: var(--ph-frame-align, center); justify-content: var(--ph-frame-justify, center); line-height: 1; }
  .template {
    display: inline-block; background-color: currentColor;
    -webkit-mask-size: contain; mask-size: contain; -webkit-mask-repeat: no-repeat; mask-repeat: no-repeat; mask-position: center;
  }
</style>

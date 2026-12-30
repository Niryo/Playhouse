<!--
  Label (AtomLabel): an SF Symbol beside a string, as SwiftUI's Label draws them: the icon and the
  text in the label's font (size and weight; 13 points by default) and color, the title 10 points past
  the icon, and the text cut to `lineLimit` lines.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { color } from './color'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import { fontStyle } from '../design/typography'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const size = $derived(typeof prop.size === 'number' ? prop.size : 13)
  const font = $derived(fontStyle({ size, weight: prop.weight }))
  const tint = $derived(color(prop.color))
  const limit = $derived(typeof prop.lineLimit === 'number' ? prop.lineLimit : undefined)
  const textStyle = $derived(limit === 1 ? 'white-space:nowrap;overflow:hidden;text-overflow:ellipsis'
    : limit ? `display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:${limit};overflow:hidden` : '')
</script>

<span class="ph-atom label" data-atom="Label" {...accessibility(prop)}
  style={css(font, tint && `color:${tint}`, frameStyle(prop, { axis }))}>
  <span class="slot"><PHIcon name={typeof prop.icon === 'string' ? prop.icon : 'questionmark'} /></span>
  <span class="title" style={textStyle}>{prop.text ?? ''}</span>
  <AtomOutline atom="Label" />
</span>

<style>
  .label {
    display: inline-flex; align-items: center; gap: 10px; line-height: var(--ph-line-height);
    justify-content: var(--ph-frame-justify, flex-start); user-select: none; -webkit-user-select: none; cursor: default;
  }
  :global(html[data-platform="darwin"]) .label { gap: 8px; }
  .slot { display: inline-flex; justify-content: center; align-items: center; flex-shrink: 0; }
  .title { min-width: 0; overflow-wrap: anywhere; line-height: var(--ph-line-height); }
</style>

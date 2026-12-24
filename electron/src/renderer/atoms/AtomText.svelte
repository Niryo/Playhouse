<!--
  Text (AtomText): its text prop or string children, verbatim (newlines kept), in the atom font
  (AtomFont: a text style, or size, weight and design) and color. It wraps where its frame is
  narrower unless lineLimit cuts it off with an ellipsis (truncation head or tail); `selectable`
  lets the reader select and copy it, which no other text allows.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { color } from './color'
  import { accessibility, css, frameStyle, parentAxis } from './common'
  import { fontStyle, tracking } from '../design/typography'
  import { nodeText, type PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const string = $derived(nodeText(node))

  const style = $derived.by(() => {
    const font = fontStyle({ size: prop.size, weight: prop.weight, design: prop.design, textStyle: prop.textStyle,
      monospacedDigits: prop.monospacedDigits === true })
    const out = [font]
    if (prop.color != null) out.push(`color:${color(prop.color)}`)
    if (typeof prop.tracking === 'number') {
      const size = prop.size ?? 13
      out.push(`letter-spacing:${(prop.tracking + (prop.design === 'monospaced' ? 0 : tracking(size, prop.weight))).toFixed(3)}px`)
    }
    if (typeof prop.lineSpacing === 'number' && prop.lineSpacing) out.push(`line-height:calc(round(up, 1.193em, 1px) + ${prop.lineSpacing}px)`)
    if (prop.align === 'center' || prop.align === 'trailing') out.push(`text-align:${prop.align === 'center' ? 'center' : 'end'}`)
    if (prop.strikethrough === true) out.push('text-decoration:line-through')
    if (prop.selectable === true) out.push('user-select:text;-webkit-user-select:text;cursor:text')
    const limit = typeof prop.lineLimit === 'number' ? prop.lineLimit : undefined
    if (limit === 1) out.push('white-space:pre;overflow:hidden;text-overflow:ellipsis')
    else if (limit) out.push(`display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:${limit};overflow:hidden`)
    if (limit === 1 && prop.truncation === 'head') out.push('direction:rtl;text-align:left')
    return css(...out)
  })
</script>

<span class="ph-atom text" data-atom="Text" data-selectable-region={prop.selectable === true ? '' : undefined} {...accessibility(prop)} style={css(style, frameStyle(prop, { axis }))}
  >{#if prop.truncation === 'head' && prop.lineLimit === 1}<bdi>{string}</bdi>{:else}{string}{/if}<AtomOutline atom="Text" /></span>

<style>
  .text {
    display: block; white-space: pre-wrap; overflow-wrap: break-word; line-height: var(--ph-line-height);
    user-select: none; -webkit-user-select: none; cursor: default;
  }
</style>

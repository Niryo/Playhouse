<!--
  Text (AtomText): its text prop or string children, verbatim (newlines kept), in the atom font
  (AtomFont: a text style, or size, weight and design) and color. It wraps where its frame is
  narrower unless lineLimit cuts it off with an ellipsis (truncation head, middle or tail: a
  middle cut keeps both ends, as AppKit's, measured to the room its frame gets, and the whole text
  stays its accessible name); `selectable` lets the reader select and copy it, which no other
  text allows.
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
    if (typeof prop.lineSpacing === 'number' && prop.lineSpacing)
      out.push(`--ph-line-spacing:${prop.lineSpacing}px;line-height:calc(var(--ph-line-height) + ${prop.lineSpacing}px)`)
    if (prop.align === 'center' || prop.align === 'trailing') out.push(`text-align:${prop.align === 'center' ? 'center' : 'end'}`)
    if (prop.strikethrough === true) out.push('text-decoration:line-through')
    if (prop.selectable === true) out.push('user-select:text;-webkit-user-select:text;cursor:text')
    const limit = typeof prop.lineLimit === 'number' ? prop.lineLimit : undefined
    if (limit === 1) out.push(`white-space:pre;overflow:hidden;text-overflow:${prop.truncation === 'middle' ? 'clip' : 'ellipsis'}`)
    else if (limit) out.push(`display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:${limit};overflow:hidden`)
    if (limit === 1 && prop.truncation === 'head') out.push('direction:rtl;text-align:left')
    if (limit === 1 && prop.truncation === 'middle') out.push('position:relative')
    return css(...out)
  })

  /** Whether line spacing is trimmed outside the lines; a line-clamped box can't hold the trimming boxes. */
  const spaced = $derived(typeof prop.lineSpacing === 'number' && prop.lineSpacing !== 0 && typeof prop.lineLimit !== 'number')

  // A middle cut: an invisible copy of the whole text sizes the frame as the whole text would (but
  // lets the layout shorten it), and the shown text is the longest head…tail that fits the width
  // the frame then gets.
  const middle = $derived(prop.truncation === 'middle' && prop.lineLimit === 1)
  let element: HTMLSpanElement | undefined = $state()
  let fitted: string | undefined = $state()
  $effect(() => {
    const target = element, full = string
    if (!middle || !target) { fitted = undefined; return }
    // Measured by layout itself, in the text's own font, features and tracking: canvas metrics
    // differ from the laid-out glyphs at small sizes.
    const probe = document.createElement('span')
    probe.setAttribute('aria-hidden', 'true')
    probe.style.cssText = 'position:fixed;left:0;top:0;visibility:hidden;white-space:pre;pointer-events:none'
    document.body.append(probe)
    const fit = () => {
      const style = getComputedStyle(target)
      for (const name of ['font', 'letterSpacing', 'fontKerning', 'fontFeatureSettings', 'fontVariationSettings', 'fontVariantNumeric', 'textRendering'] as const) {
        probe.style[name] = style[name]
      }
      const room = target.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
      fitted = middleTruncated(full, room, text => { probe.textContent = text; return probe.getBoundingClientRect().width })
    }
    fit()
    const observer = new ResizeObserver(fit)
    observer.observe(target)
    void document.fonts?.ready.then(fit)
    return () => { observer.disconnect(); probe.remove() }
  })

  /** The longest `head…tail` of `text` (the head a character longer, as AppKit splits it) within `room`. */
  function middleTruncated(text: string, room: number, measure: (text: string) => number): string {
    if (measure(text) <= room) return text
    const characters = [...text]
    const cut = (kept: number) => characters.slice(0, Math.ceil(kept / 2)).join('') + '…' + characters.slice(characters.length - Math.floor(kept / 2)).join('')
    let low = 0, high = characters.length - 1
    while (low < high) {
      const kept = Math.ceil((low + high + 1) / 2)
      if (measure(cut(kept)) <= room) low = kept
      else high = kept - 1
    }
    return cut(low)
  }
</script>

<span class="ph-atom text" class:spaced data-atom="Text" data-selectable-region={prop.selectable === true ? '' : undefined} bind:this={element}
  aria-label={middle ? string : undefined} data-shown-text={middle ? fitted ?? string : undefined} {...accessibility(prop)} style={css(style, frameStyle(prop, { axis }))}
  >{#if prop.truncation === 'head' && prop.lineLimit === 1}<bdi>{string}</bdi>{:else if middle}<span class="sizer" data-text={string} aria-hidden="true"></span
  ><span class="fitted" data-text={fitted ?? string} aria-hidden="true"></span><span class="whole">{string}</span>{:else}{string}{/if}<AtomOutline atom="Text" /></span>

<style>
  .text {
    display: block; white-space: pre-wrap; overflow-wrap: break-word; line-height: var(--ph-line-height);
    user-select: none; -webkit-user-select: none; cursor: default;
  }
  /* SwiftUI spaces only between lines; CSS puts half of the spacing above and below every line, so
     empty boxes at both ends take the outer halves back. */
  .spaced::before, .spaced::after { content: ''; display: table; }
  .spaced::before { margin-bottom: calc(var(--ph-line-spacing) / -2); }
  .spaced::after { margin-top: calc(var(--ph-line-spacing) / -2); }
  /* A middle cut draws its text from attributes, so the element's text stays the whole text (its
     accessible name and what a copy reads). The frame's intrinsic sizes come from the sizer alone:
     as wide as the whole text at most, and narrow at the least (it may wrap anywhere), so the
     layout can shorten the frame; the shown text fills whatever width that leaves. */
  .sizer { display: block; height: 0; overflow: hidden; visibility: hidden; white-space: pre-wrap; overflow-wrap: anywhere; }
  .sizer::before, .fitted::before { content: attr(data-text); }
  .fitted { display: block; width: 0; min-width: 100%; overflow: hidden; white-space: pre; }
  .whole { position: absolute; left: 0; top: 0; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: pre; }
</style>

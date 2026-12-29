<!--
  Text (AtomText): its text prop or string children, verbatim (newlines kept), in the atom font
  (AtomFont: a text style, or size, weight and design) and color. It wraps where its frame is
  narrower unless lineLimit cuts it off with an ellipsis (truncation head, middle or tail: a
  middle cut keeps both ends, as AppKit's, measured to the room its frame gets, and the whole text
  stays its accessible name); `selectable` lets the reader select and copy it, which no other
  text allows. A width, max width or fill frames the text as SwiftUI's frame does: the text hugs its
  widest line and sits at frameAlign (centered when unset, leading in a fill), and `align` only
  lines its lines up with each other.
-->
<script lang="ts">
  import AtomOutline from './AtomOutline.svelte'
  import { color } from './color'
  import { accessibility, css, frameAlignment, frameStyle, parentAxis } from './common'
  import { fontStyle, huggingWidth, tracking } from '../design/typography'
  import { nodeText, type PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const string = $derived(nodeText(node))

  /** Where along the free width (0 leading, 1 trailing) the frame puts the text, and `align` its lines. */
  const position = (side: string) => side === 'center' ? 0.5 : side === 'flex-end' || side === 'trailing' ? 1 : 0
  const lines = $derived(position(prop.align))
  const framed = $derived(typeof prop.width === 'number' || typeof prop.maxWidth === 'number' || prop.fillWidth === true)
  const placed = $derived(framed
    ? position(frameAlignment(prop.frameAlign, prop.fillWidth === true ? 'leading' : 'center')[0]) : lines)

  // CSS lays wrapped lines out across the whole frame, so text whose frame and `align` disagree
  // moves by the width its widest line leaves free. Moving it, unlike narrowing it, can't rewrap it.
  const shifted = $derived(prop.lineLimit !== 1 && placed !== lines)
  const clamp = $derived(typeof prop.lineLimit === 'number' && prop.lineLimit > 1
    ? `display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:${prop.lineLimit};overflow:hidden` : undefined)

  const style = $derived.by(() => {
    const font = fontStyle({ size: prop.size, weight: prop.weight, design: prop.design, textStyle: prop.textStyle,
      monospacedDigits: prop.monospacedDigits === true })
    const out = [font]
    if (prop.wrap) out.push('text-wrap:var(--ph-text-wrap, wrap)')
    if (prop.color != null) out.push(`color:${color(prop.color)}`)
    if (typeof prop.tracking === 'number') {
      const size = prop.size ?? 13
      out.push(`letter-spacing:${(prop.tracking + (prop.design === 'monospaced' ? 0 : tracking(size, prop.weight))).toFixed(3)}px`)
    }
    if (typeof prop.lineSpacing === 'number' && prop.lineSpacing)
      out.push(`--ph-line-spacing:${prop.lineSpacing}px;line-height:calc(var(--ph-line-height) + ${prop.lineSpacing}px)`)
    // One line has nothing to line up with, so only its frame places it.
    const side = prop.lineLimit === 1 ? placed : lines
    if (side) out.push(`text-align:${side === 0.5 ? 'center' : 'right'}`)
    if (prop.strikethrough === true) out.push('text-decoration:line-through')
    if (prop.selectable === true) out.push('user-select:text;-webkit-user-select:text;cursor:text')
    const limit = typeof prop.lineLimit === 'number' ? prop.lineLimit : undefined
    if (limit === 1) out.push(`white-space:pre;overflow:hidden;text-overflow:${prop.truncation === 'middle' ? 'clip' : 'ellipsis'}`)
    else if (clamp && !shifted) out.push(clamp)
    if (limit === 1 && prop.truncation === 'head') out.push(`direction:rtl;text-align:${placed === 0.5 ? 'center' : placed ? 'right' : 'left'}`)
    if (limit === 1 && prop.truncation === 'middle') out.push('position:relative')
    if (!framed) out.push(huggingWidth(prop.fixedSize !== true))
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

  /** What a clamped text's ellipsis adds to its last line, natively in place of the space the line broke at. */
  function ellipsisWidth(style: CSSStyleDeclaration): number {
    const context = document.createElement('canvas').getContext('2d')
    if (!context) return 0
    context.font = style.font
    return context.measureText('…').width - context.measureText(' ').width
  }

  let content: HTMLSpanElement | undefined = $state()
  let shift = $state(0)
  $effect(() => {
    const target = element, inner = content
    void [string, style]
    if (!shifted || !target || !inner) { shift = 0; return }
    const by = placed - lines
    const place = () => {
      const style = getComputedStyle(target)
      const room = target.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)
      // Client rects carry any scale an ancestor has; the frame's own rect says how much.
      const scale = target.offsetWidth ? target.getBoundingClientRect().width / target.offsetWidth : 1
      const text = document.createRange()
      text.selectNodeContents(inner)
      const bottom = inner.getBoundingClientRect().bottom
      const clamped = clamp != null && inner.scrollHeight > inner.clientHeight
      const boxes = [...text.getClientRects()].filter(box => !clamped || (box.top + box.bottom) / 2 < bottom)
      const left = Math.min(...boxes.map(box => box.left)), last = boxes.at(-1)
      let width = boxes.length ? Math.max(...boxes.map(box => box.right)) - left : 0
      if (clamped && last) width = Math.max(width, last.right - left + ellipsisWidth(style) * scale)
      const pixel = 1 / devicePixelRatio
      shift = Math.max(0, room - Math.ceil(width / (scale || 1) / pixel - 0.01) * pixel) * by
    }
    place()
    const observer = new ResizeObserver(place)
    observer.observe(target)
    void document.fonts?.ready.then(place)
    return () => observer.disconnect()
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
  ><span class="fitted" data-text={fitted ?? string} aria-hidden="true"></span><span class="whole">{string}</span>{:else if shifted}<span class="shifted" bind:this={content} style={css(clamp, `left:${shift}px`)}>{string}</span>{:else}{string}{/if}<AtomOutline atom="Text" /></span>

<style>
  .text {
    display: block; white-space: pre-wrap; overflow-wrap: break-word; line-height: var(--ph-line-height);
    user-select: none; -webkit-user-select: none; cursor: default;
    margin-left: var(--ph-glyph-nudge); margin-right: calc(-1 * var(--ph-glyph-nudge));
  }
  .shifted { position: relative; }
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

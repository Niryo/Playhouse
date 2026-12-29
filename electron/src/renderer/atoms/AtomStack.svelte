<!--
  Stack (AtomStack): a column (axis v, the default), row (h) or layers (z) of atoms, spaced
  `spacing` apart (SwiftUI's default 8) and aligned by `align`. A fill, stroke, corner, capsule,
  material, clip or shadow prop draws a surface behind the children, which the frame and padding
  prop size; the children then sit at the start of the axis and at `align` across it, or centered
  both ways when `align` is center or unset, while a fixed size without a stretch centers the
  hugging stack in it. Without a surface a fixed or stretched frame places the hugging stack inside
  it at frameAlign, as SwiftUI's frame does; a stack holding a flexible child (flexibility) grows to
  the frame along that axis, as SwiftUI proposes the frame's size to it. Without `spacing`, two
  stacked Texts sit on each other's line boxes and other neighbors 8 apart, as SwiftUI's adaptive
  spacing on macOS. `textSize` and `textColor` set the font size and color its texts inherit.
  `layout` "form" is macOS's grouped Form: its sections scroll inside the frame it is given, 20
  points from its edges and 10 apart, 20 more before a titled one. "section" is one of them: its
  `sectionTitle` in bold above a rounded, lightly filled group whose children are rows 10 points in
  from its edges, with a hairline between them and mini switches; a labelled Toggle or Segmented there puts its label at the
  row's leading edge and the control at its trailing one, as the grouped form style does.
  With an onHover handler it raises onHover with true as the pointer enters it and false as it leaves.
-->
<script lang="ts">
  import AtomChildren from './AtomChildren.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import AtomNode from './AtomNode.svelte'
  import ScrollKnob from './containers/ScrollKnob.svelte'
  import { color, paint } from './color'
  import { accessibility, css, flexibility, frameAlignment, frameStyle, getDispatch, greedyWidth, parentAxis, setGroupedSection, setParentAxis, shadowBlur, type Axis } from './common'
  import { fontStyle } from '../design/typography'
  import { atomChildren, type PluginNode } from './types'

  let { node, atom = 'Stack' }: { node: PluginNode; atom?: string } = $props()
  const prop = $derived(node.props ?? {})
  const parent = parentAxis()
  // svelte-ignore state_referenced_locally
  const axis: Axis = node.props?.axis === 'h' ? 'h' : node.props?.axis === 'z' ? 'z' : 'v'
  setParentAxis(axis)

  const materials: Record<string, string> = {
    regular: 'var(--ph-material-regular)', ultraThin: 'var(--ph-material-ultra-thin)', bar: 'var(--ph-material-bar)'
  }
  const surface = $derived(prop.fill != null || prop.fillOpacity != null || prop.stroke != null || prop.strokeOpacity != null ||
    prop.strokeWidth != null || prop.dash != null || prop.cornerRadius != null || prop.capsule != null ||
    prop.material != null || prop.clip != null || prop.shadow != null)
  const framed = $derived(prop.width != null || prop.height != null || prop.fillWidth === true || prop.fillHeight === true ||
    prop.maxWidth != null || prop.maxHeight != null)
  const spacing = $derived(typeof prop.spacing === 'number' ? prop.spacing : 8)
  const adaptive = $derived(typeof prop.spacing !== 'number' && axis === 'v')
  const stretched = $derived(prop.fillWidth === true || prop.fillHeight === true || prop.maxWidth != null || prop.maxHeight != null)
  /** A surface with only a fixed size centers the hugging stack in it, and one with a frameAlign places it there, as SwiftUI's frame does. */
  const wrapped = $derived(framed && (!surface || prop.frameAlign != null || ((prop.width != null || prop.height != null) && !stretched)))
  /** The inner stack grows to the frame along each axis where a child is flexible. */
  const grow = $derived.by(() => {
    if (!wrapped) return ''
    const flex = flexibility({ ...node, props: { ...prop, width: undefined, height: undefined, fillWidth: undefined,
      fillHeight: undefined, maxWidth: undefined, maxHeight: undefined } }, parent)
    return css(flex.width && 'flex:1 1 auto;min-width:0', flex.height && 'align-self:stretch;min-height:0', 'max-width:100%;max-height:100%')
  })

  /** Where the children sit across the axis (align-items) and along it (justify-content). */
  const layout = $derived.by(() => {
    const align = prop.align
    if (axis === 'h') {
      const cross = align === 'top' ? 'flex-start' : align === 'bottom' ? 'flex-end' : align === 'baseline' ? 'baseline' : 'center'
      return `flex-direction:row;align-items:${cross};gap:${spacing}px`
    }
    if (axis === 'z') {
      const [justify, place] = frameAlignment(align, 'center')
      // One column as wide as the stack, so a layer wider than a narrow frame (a 9-point handle over a
      // 1-point line) overflows both sides around its alignment, as SwiftUI's ZStack places it.
      return `display:grid;grid-template-columns:minmax(0,1fr);justify-items:${justify === 'flex-start' ? 'start' : justify === 'flex-end' ? 'end' : 'unsafe center'};` +
        `align-items:${place === 'flex-start' ? 'start' : place === 'flex-end' ? 'end' : 'center'}`
    }
    const cross = align === 'leading' ? 'flex-start' : align === 'trailing' ? 'flex-end' : 'center'
    return `flex-direction:column;align-items:${cross};gap:${spacing}px`
  })

  /** A surface centers its children both ways when align is center or unset. */
  const placement = $derived.by(() => {
    if (!surface || axis === 'z') return ''
    const centered = prop.align == null || prop.align === 'center'
    return centered ? 'justify-content:center' : 'justify-content:flex-start'
  })

  const surfaceStyle = $derived.by(() => {
    if (!surface) return ''
    const radius = prop.capsule === true ? '9999px' : `${prop.cornerRadius ?? 0}px`
    const out = [prop.topCorners === true ? `border-radius:${radius} ${radius} 0 0` : `border-radius:${radius}`]
    const fill = paint(prop.fill, prop.fillOpacity)
    if (fill) out.push(`background:${fill}`)
    const material = materials[prop.material]
    // A fill draws over the material, as in SwiftUI.
    if (material) out.push(`background:${fill ? `linear-gradient(${fill}, ${fill}), ` : ''}${material};backdrop-filter:blur(20px) saturate(1.6)`)
    const shadows: string[] = []
    if (prop.stroke != null || prop.strokeOpacity != null || prop.strokeWidth != null || prop.dash != null) {
      const stroke = paint(prop.stroke ?? 'primary', prop.strokeOpacity) ?? 'var(--ph-color-primary)'
      const width = typeof prop.strokeWidth === 'number' ? prop.strokeWidth : 1
      // The border draws inside the shape, as strokeBorder does, and never takes the pointer.
      if (Array.isArray(prop.dash) && prop.dash.length) out.push(`outline:${width}px dashed ${stroke};outline-offset:-${width}px`)
      else shadows.push(`inset 0 0 0 ${width}px ${stroke}`)
    }
    if (typeof prop.shadow === 'number') {
      shadows.push(`${prop.shadowX ?? 0}px ${prop.shadowY ?? 0}px ${shadowBlur(prop.shadow)}px rgb(0 0 0 / ${prop.shadowOpacity ?? 0.33})`)
    }
    if (shadows.length) out.push(`box-shadow:${shadows.join(', ')}`)
    if (prop.clip === true) out.push('overflow:hidden')
    return out.filter(Boolean).join(';')
  })

  const text = $derived(css(fontStyle({ size: prop.textSize }), prop.textColor != null && `color:${color(prop.textColor)}`))
  const role = $derived(prop.summary === true || prop.combine === true || prop.group === true ? 'group' : undefined)
  const collapsed = $derived(prop.collapsed === true ? 'height:0;overflow:hidden' : '')
  let formViewport: HTMLElement | undefined = $state()
  let formContent: HTMLElement | undefined = $state()
  let formHovering = $state(false)
  /** A plain stack holding a width-greedy leaf (a Meter, a TextField) takes the width its parent offers. */
  const greedy = $derived(greedyWidth(node) ? (parent === 'h' ? 'flex:1 1 0;min-width:0' : parent === 'v' ? 'align-self:stretch' : '') : '')
  /** A row holding a Spacer is flexible across its column, as SwiftUI's is. */
  const spread = $derived(axis === 'h' && parent === 'v' && prop.width == null && prop.maxWidth == null &&
    atomChildren(node).some(child => child.type === 'Spacer') ? 'align-self:stretch' : '')
  /** onHover: raised once as the pointer enters the stack (true) and once as it leaves (false), as SwiftUI's onHover. */
  const dispatch = getDispatch()
  let hovered = false
  function hover(inside: boolean) {
    if (inside === hovered || !node.events?.includes('onHover')) return
    hovered = inside
    dispatch(node, 'onHover', inside ? 'true' : 'false')
  }
  // svelte-ignore state_referenced_locally
  if (prop.layout === 'section') setGroupedSection()
  const formLayout = $derived(prop.layout === 'form' || prop.layout === 'section' ? prop.layout as 'form' | 'section' : undefined)
</script>

{#if formLayout === 'form'}
  <div class="ph-atom form" data-atom={atom} {...accessibility(prop)} {role} style={css(frameStyle(prop, { axis: parent }), text)}
    onpointerenter={() => formHovering = true} onpointerleave={() => formHovering = false}>
    <div class="form-viewport" bind:this={formViewport}>
      <div class="form-sections" bind:this={formContent}><AtomChildren nodes={node.children} /></div>
    </div>
    <!-- macOS's overlay scroller, revealed while the pointer is over the form (hoverRevealScrollers). -->
    {#if formViewport && formContent}<ScrollKnob viewport={formViewport} content={formContent} orientation="v" shown={formHovering} />{/if}
    <AtomOutline {atom} />
  </div>
{:else if formLayout === 'section'}
  <div class="ph-atom section" class:titled={typeof prop.sectionTitle === 'string'} data-atom={atom} {...accessibility(prop)} {role} style={css(frameStyle(prop, { axis: parent }), text)}>
    {#if typeof prop.sectionTitle === 'string'}<div class="section-title">{prop.sectionTitle}</div>{/if}
    <div class="section-rows">
      {#each atomChildren(node) as child (child.id)}<div class="section-row"><AtomNode node={child} /></div>{/each}
    </div>
    <AtomOutline {atom} />
  </div>
{:else if wrapped}
  <!-- The frame is a box around the hugging stack, which it places at frameAlign. -->
  <div class="ph-atom frame" data-atom={atom} {...accessibility(prop)} {role} data-scroll-id={prop.scrollID}
    onpointerenter={() => hover(true)} onpointerleave={() => hover(false)}
    style={css(surfaceStyle, frameStyle(prop, { axis: parent, stretchAlignment: surface ? 'center' : undefined, minIncludesPadding: surface }), text, collapsed)}>
    <div class="stack" class:adaptive style={css(layout, grow)}><AtomChildren nodes={node.children} /></div>
    <AtomOutline {atom} />
  </div>
{:else}
  <div class="ph-atom stack" class:adaptive data-atom={atom} {role} data-scroll-id={prop.scrollID} {...accessibility(prop)}
    onpointerenter={() => hover(true)} onpointerleave={() => hover(false)}
    style={css(layout, placement, surfaceStyle, greedy, spread, frameStyle(prop, { axis: parent, stretchAlignment: 'center', minIncludesPadding: surface }), text, collapsed)}>
    <AtomChildren nodes={node.children} />
    <AtomOutline {atom} />
  </div>
{/if}

<style>
  .stack { display: flex; box-sizing: border-box; min-width: 0; }
  .stack > :global(*) { grid-area: 1 / 1; }
  /* SwiftUI's adaptive spacing puts no gap between two stacked Texts. */
  .stack.adaptive > :global([data-atom='Text'] + [data-atom='Text']) { margin-top: calc(-1 * var(--ph-stack-gap, 8px)); }
  .frame { display: flex; justify-content: var(--ph-frame-justify, center); align-items: var(--ph-frame-align, center); }
  .form { position: relative; display: flex; flex-direction: column; box-sizing: border-box; min-height: 0; }
  .form-viewport { flex: 1 1 auto; min-height: 0; overflow-x: hidden; overflow-y: auto; scrollbar-width: none; }
  .form-viewport::-webkit-scrollbar { display: none; }
  .form-sections { display: flex; flex-direction: column; gap: 10px; padding: 20px; }
  .section { display: flex; flex-direction: column; gap: 10px; }
  .section.titled:not(:first-child) { margin-top: 20px; }
  .section-title { padding-left: 10px; font-size: 13px; font-weight: 600; line-height: 16px; color: var(--ph-color-primary); }
  .section-rows { display: flex; flex-direction: column; border-radius: 12px; background: light-dark(rgb(0 0 0 / 0.031), rgb(255 255 255 / 0.032)); }
  .section-row {
    position: relative; display: flex; flex-direction: column; align-items: stretch; justify-content: center;
    box-sizing: border-box; min-height: 36px; padding: 10px;
  }
  /* The hairline takes a point of its own above its row. */
  .section-row + .section-row { min-height: 37px; padding-top: 11px; }
  /* A row is as tall as its control makes it: a mini switch half a point more than text, a pop-up a point and a half. */
  .section-row:has(> :global([data-atom='Toggle'])) { padding-bottom: 10.5px; }
  .section-row:has(> :global([data-atom='Segmented'])) { min-height: 37.5px; }
  .section-row + .section-row::before {
    content: ''; position: absolute; top: 0; left: 10px; right: 10px; height: 1px;
    background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent);
  }
  .section-row > :global([data-atom='Toggle']) { flex-direction: row-reverse; justify-content: space-between; }
  .section-row > :global([data-atom='Toggle'] .track) { translate: 0 0.5px; }
  .section-row > :global([data-atom='Segmented']) { justify-content: space-between; }
</style>

<!--
  Button (AtomButton): a button whose label is its child atoms. `style` is plain (the default),
  borderless, bordered (AppKit's push button: a gray bezel), prominent (the accent bezel with a
  white label), link (link-colored text) or automatic (a push button where it sits). The common
  size and padding props frame the label inside the bezel, as the native label's atomFrame does,
  so they are the click target; `emphasis` pads the label in a hover capsule
  (actionButtonHoverEmphasis), which spills past a fixed-size button, and past any with
  `overhang`. `controlSize` (mini, small, regular, large) sizes a bezel and its font; `disabled`
  dims it and takes no events; `destructive` draws a push button's title red; `selected` marks it
  chosen to accessibility; `shortcut` presses it from the keyboard ("default" is Return,
  "cancel" Escape, "cmd+shift+b" those keys) and the hover hint names the keys.
-->
<script lang="ts">
  import AtomChildren from './AtomChildren.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis, setParentAxis } from './common'
  import { helpNamingShortcut, splitFrame, useShortcut } from './controls/control'
  import { lineHeight } from '../design/typography'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('h')
  const dispatch = getDispatch()

  const style = $derived(typeof prop.style === 'string' ? prop.style : 'plain')
  const bezel = $derived(style === 'bordered' || style === 'prominent' || style === 'automatic')
  type Size = 'mini' | 'small' | 'regular' | 'large'
  const size: Size = $derived(['mini', 'small', 'large'].includes(prop.controlSize) ? prop.controlSize : 'regular')
  const disabled = $derived(prop.disabled === true)
  const frames = $derived(splitFrame(prop))
  const fixed = $derived(typeof prop.width === 'number' || typeof prop.height === 'number')
  const emphasis = $derived(typeof prop.emphasis === 'number' ? prop.emphasis : undefined)
  const overhangs = $derived(prop.overhang === true && !fixed)

  /** The bezel's least height (a regular 13-point title makes it 24, a 12-point one 23), horizontal inset and corner radius per control size (AppKit's push button). */
  const bezelStyle = $derived.by(() => {
    if (!bezel) return size === 'large' ? 'padding:4px 0' : ''
    const height = { mini: 16, small: 20, regular: 23, large: 28 }[size]
    const inset = size === 'mini' ? 8 : size === 'small' ? 10 : size === 'large' ? 14 : 12
    const radius = size === 'large' ? height / 2 : size === 'mini' ? 4 : 6
    const font = { mini: 9, small: 11, regular: 13, large: 13 }[size]
    const vertical = { mini: 0, small: 2, regular: 4, large: 6 }[size]
    return `min-height:${height}px;padding:${vertical}px ${inset}px;border-radius:${radius}px;font-size:${font}px;--ph-line-height:${lineHeight(font)}`
  })

  const overhang = $derived(overhangs && emphasis != null
    ? `margin:${-emphasis}px ${-(emphasis + (prop.paddingX ?? 0))}px` : '')

  const attributes = $derived({ ...accessibility(prop), title: helpNamingShortcut(prop.help, prop.shortcut) })

  function press() {
    if (disabled || !node.events?.includes('onPress')) return
    dispatch(node, 'onPress')
  }

  /**
   * A click hides the help tag until the pointer leaves, as AppKit does; Chromium shows it again as
   * soon as its text changes ("Show…" to "Hide…"). The empty title on the label is what the pointer
   * then rests on, while the button keeps its own.
   */
  let clicked = $state(false)
  const labelTitle = $derived(clicked ? '' : undefined)
  function click(event: MouseEvent) {
    if (event.detail > 0) clicked = true
    press()
  }

  useShortcut(() => prop.shortcut, () => !disabled, press)
</script>

<button type="button" class="ph-atom button {style} {size}" class:bezel class:destructive={prop.destructive === true}
  data-atom="Button" {...attributes} {disabled} aria-pressed={prop.selected === true ? 'true' : prop.selected === false ? 'false' : undefined}
  style={css(bezelStyle, overhang, frameStyle(frames.outer, { axis }))} onclick={click} onpointerenter={() => clicked = false} onpointerleave={() => clicked = false}>
  {#if emphasis != null}
    <span class="emphasis" title={labelTitle} style={css(`padding:${emphasis}px`, fixed && `margin:${-emphasis}px`)}>
      <span class="label" style={frameStyle(frames.inner, { axis: 'h' })}><AtomChildren nodes={node.children} /></span>
    </span>
  {:else}
    <span class="label" title={labelTitle} style={frameStyle(frames.inner, { axis: 'h' })}><AtomChildren nodes={node.children} /></span>
  {/if}
  <AtomOutline atom="Button" />
</button>

<style>
  .button {
    display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0;
    margin: 0; padding: 0; border: none; background: none; color: inherit; font: inherit; line-height: var(--ph-line-height);
    text-align: inherit; cursor: pointer; user-select: none; -webkit-user-select: none;
    transition: background-color var(--ph-duration-fast) var(--ph-ease-standard), opacity var(--ph-duration-fast) var(--ph-ease-standard);
  }
  .button:disabled { cursor: default; }
  /* The button's text and icons show its hand (or a disabled button's arrow), not their own arrow. */
  .button :global([data-atom]) { cursor: inherit; }
  .label {
    display: flex; align-items: var(--ph-frame-align, center); justify-content: var(--ph-frame-justify, center);
    box-sizing: border-box; min-width: 0; max-width: 100%;
  }
  /* A stretched button stretches its label with it. */
  .button > .label, .button > .emphasis { flex: 1 1 auto; }
  .emphasis {
    display: flex; align-items: center; justify-content: center; border-radius: 9999px; box-sizing: border-box;
    transition: background-color var(--ph-duration-fast) var(--ph-ease-out), transform var(--ph-duration-fast) var(--ph-ease-out);
  }
  .button:not(:disabled):hover > .emphasis {
    background: color-mix(in srgb, var(--ph-control-accent) 14%, transparent); transform: scale(1.06);
  }

  /* Plain and borderless: the label alone, dimmed while pressed. */
  .plain:not(:disabled):active > *, .borderless:not(:disabled):active > * { opacity: 0.6; }
  .borderless { color: var(--ph-color-secondary); }
  .link { color: var(--ph-control-link); }
  .link:not(:disabled):active { opacity: 0.6; }
  .plain:disabled, .borderless:disabled, .link:disabled { opacity: 0.45; }

  /* AppKit's push buttons (bordered, automatic) and the accent bezel (prominent). */
  /* AppKit rounds the symbol-bearing label up to a whole point before padding the bezel. */
  .bezel.regular > .label > :global([data-atom='Label']) { min-height: 18px; gap: 8.5px; }
  .bezel { background: var(--ph-control-fill); color: var(--ph-control-label); }
  .bezel:not(:disabled):hover { background: var(--ph-control-fill-hover); }
  .bezel:not(:disabled):active { background: var(--ph-control-fill-pressed); }
  .bezel:disabled { opacity: 0.5; }
  .bezel.prominent, .bezel.prominent:not(:disabled):hover { background: var(--ph-control-accent); color: var(--ph-color-on-accent); }
  .bezel.prominent:not(:disabled):active { background: var(--ph-control-accent-pressed); }
  .destructive { color: var(--ph-control-red); }
  .bezel.prominent.destructive { background: var(--ph-control-red); color: var(--ph-color-on-accent); }

  .button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
  .plain:focus-visible, .borderless:focus-visible, .link:focus-visible { border-radius: 4px; }
</style>

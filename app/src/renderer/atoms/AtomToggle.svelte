<!--
  Toggle (AtomToggle): AppKit's switch (Bits UI Switch). It is controlled: `isOn` is what it shows
  and a click (or Space) raises onToggle, whose owner flips the state. `size` is mini, small or
  regular (the default, but mini in a grouped form's section); the on track takes the control accent under a white lozenge knob.
  `style` "checkbox" draws a check box and "menuItem" a menu row with a checkmark; `showsLabel`
  shows the accessibility `label` beside it; `disabled` dims it and takes no clicks.
-->
<script lang="ts">
  import { Switch } from 'bits-ui'
  import AtomOutline from './AtomOutline.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { accessibility, css, frameStyle, getDispatch, inGroupedSection, parentAxis } from './common'
    import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  const isOn = $derived(prop.isOn === true)
  const disabled = $derived(prop.disabled === true)
  const grouped = inGroupedSection()
  const size: 'mini' | 'small' | 'regular' = $derived(prop.size === 'mini' || prop.size === 'small' ? prop.size : grouped && prop.size !== 'regular' ? 'mini' : 'regular')
  const variant = $derived(prop.style === 'checkbox' ? 'checkbox' : prop.style === 'menuItem' ? 'menuItem' : 'switch')
  const label = $derived(typeof prop.label === 'string' ? prop.label : '')
  const showsLabel = $derived((prop.showsLabel === true || variant !== 'switch') && label !== '')

  /** Track and knob sizes measured from the native switches: track width × height, knob width × height, inset. */
  const metrics = { mini: [36, 16, 21, 14, 1], small: [44, 20, 26, 16, 2], regular: [54, 24, 34, 22, 1] } as const
  const sizeVars = $derived.by(() => {
    const [width, height, knobWidth, knobHeight, inset] = size === 'regular' && !isOn ? [54, 24, 32, 20, 2] : metrics[size]
    return `--track-w:${width}px;--track-h:${height}px;--knob-w:${knobWidth}px;--knob-h:${knobHeight}px;--knob-inset:${inset}px`
  })

  function toggle(next: boolean) {
    if (disabled || next === isOn || !node.events?.includes('onToggle')) return
    dispatch(node, 'onToggle')
  }
</script>

{#if variant === 'switch'}
  <Switch.Root class="ph-atom ph-toggle {size}" data-atom="Toggle" {...accessibility(prop)} aria-label={label || undefined} {disabled}
    style={css(sizeVars, frameStyle(prop, { axis }))} bind:checked={() => isOn, toggle}>
    <span class="track" class:on={isOn}><Switch.Thumb class="knob" /></span>
    {#if showsLabel}<span class="text">{label}</span>{/if}
    <AtomOutline atom="Toggle" />
  </Switch.Root>
{:else}
  <button type="button" role={variant === 'menuItem' ? 'menuitemcheckbox' : 'checkbox'} class="ph-atom ph-toggle {variant} {size}"
    data-atom="Toggle" {...accessibility(prop)} aria-checked={isOn ? 'true' : 'false'} {disabled}
    style={css(frameStyle(prop, { axis }))} onclick={() => toggle(!isOn)}>
    {#if variant === 'checkbox'}
      <span class="box" class:on={isOn}>{#if isOn}<PHIcon name="checkmark" size={9} />{/if}</span>
    {:else}
      <span class="check">{#if isOn}<PHIcon name="checkmark" size={12} />{/if}</span>
    {/if}
    {#if showsLabel}<span class="text">{label}</span>{/if}
    <AtomOutline atom="Toggle" />
  </button>
{/if}

<style>
  :global(.ph-atom.ph-toggle) {
    display: inline-flex; align-items: center; gap: 6px; flex-shrink: 0; margin: 0; padding: 0; border: none; background: none;
    color: var(--ph-color-primary); font: inherit; font-size: 13px; --ph-line-height: 16px; cursor: pointer; user-select: none; -webkit-user-select: none;
  }
  :global(.ph-atom.ph-toggle:disabled) { cursor: default; }
  .track {
    position: relative; display: block; flex-shrink: 0; box-sizing: border-box; width: var(--track-w); height: var(--track-h);
    border-radius: 9999px; background: var(--ph-control-track);
    transition: background-color var(--ph-duration-base) var(--ph-ease-standard);
  }
  .track.on { background: var(--ph-control-accent); }
  :global(.ph-atom.ph-toggle:disabled) .track { background: light-dark(rgb(0 0 0 / 0.05), rgb(255 255 255 / 0.05)); }
  :global(.ph-atom.ph-toggle:disabled) .track.on { background: color-mix(in srgb, var(--ph-control-accent) 50%, transparent); }
  .track :global(.knob) {
    position: absolute; top: calc((var(--track-h) - var(--knob-h)) / 2); left: var(--knob-inset);
    width: var(--knob-w); height: var(--knob-h); border-radius: 9999px;
    background: light-dark(#ffffff, rgb(255 255 255 / 0.85));
    box-shadow: 0 0 0 0.5px light-dark(rgb(0 0 0 / 0.12), transparent), 0 1px 2px rgb(0 0 0 / 0.12);
    transition: left var(--ph-duration-base) var(--ph-ease-out);
  }
  .track.on :global(.knob) { left: calc(var(--track-w) - var(--knob-w) - var(--knob-inset)); box-shadow: none; }
  .text { line-height: var(--ph-line-height); white-space: nowrap; }

  .box {
    display: inline-flex; align-items: center; justify-content: center; width: 14px; height: 14px; box-sizing: border-box;
    border-radius: 4px; background: var(--ph-control-fill); color: #ffffff;
    box-shadow: inset 0 0 0 0.5px light-dark(rgb(0 0 0 / 0.2), rgb(255 255 255 / 0.15));
  }
  .box.on { background: var(--ph-control-accent); box-shadow: none; }
  .small .box { width: 12px; height: 12px; border-radius: 3px; }
  .mini .box { width: 10px; height: 10px; border-radius: 3px; }
  .menuItem { width: 100%; padding: 2px 8px; border-radius: 5px; }
  .menuItem:not(:disabled):hover { background: var(--ph-control-accent); color: #ffffff; }
  .check { display: inline-flex; width: 12px; justify-content: center; }
  :global(.ph-atom.ph-toggle.checkbox:disabled), :global(.ph-atom.ph-toggle.menuItem:disabled) { opacity: 0.45; }
  :global(.ph-atom.ph-toggle:focus-visible) { outline: none; }
  :global(html[data-keyboard]) :global(.ph-atom.ph-toggle:focus-visible) .track, :global(html[data-keyboard]) :global(.ph-atom.ph-toggle:focus-visible) .box {
    outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color);
  }
</style>

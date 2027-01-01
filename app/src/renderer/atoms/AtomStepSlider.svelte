<!--
  StepSlider (AtomStepSlider): a discrete slider over `options`, as wide as its container (a
  Bits UI Slider, so a click, a drag and the arrow, Home and End keys move it). It draws the
  native effort track: a 6-point capsule of the label color at 20%, the accent up to the knob's
  center, a 4-point tick at every option and a 20-point white knob. It is controlled: moving it
  raises onChange with the option's value. With a single option it is inert. The common `label`
  names it and the selected option's label is its value.
-->
<script lang="ts">
  import { Slider } from 'bits-ui'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis } from './common'
    import type { PluginNode } from './types'

  type Option = { value: string; label: string }

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  const options = $derived((Array.isArray(prop.options) ? prop.options : []) as Option[])
  const index = $derived(Math.max(0, options.findIndex(option => option.value === prop.selected)))
  const steps = $derived(Math.max(options.length - 1, 1))
  const inert = $derived(options.length < 2)
  const selectedLabel = $derived(options[index]?.label ?? (typeof prop.selected === 'string' ? prop.selected : ''))
  // As wide as its container, as SwiftUI's greedy slider: a column stack that hugs its content (one
  // framed to a width) still offers the slider its whole width, which max-width clamps it to.
  const stretch = $derived(prop.width == null ? (axis === 'h' ? 'flex:1 1 0;min-width:0' : 'align-self:stretch;width:100000px;max-width:100%') : '')

  const rootAttributes = $derived.by(() => {
    const all = accessibility(prop)
    delete all['aria-label']
    return all
  })

  function move(next: number) {
    const option = options[Math.round(next)]
    if (inert || !option || option.value === prop.selected || !node.events?.includes('onChange')) return
    dispatch(node, 'onChange', option.value)
  }
</script>

<div class="ph-atom step-slider" data-atom="StepSlider" {...rootAttributes} style={css(`--f:${index / steps}`, stretch, frameStyle(prop, { axis }))}>
  <Slider.Root type="single" class="ph-step-slider" min={0} max={steps} step={1} disabled={inert} thumbPositioning="contain"
    bind:value={() => index, move}>
    <span class="track"></span>
    <span class="fill"></span>
    {#each options as option, tick (option.value)}<span class="tick" style="--t:{tick / steps}"></span>{/each}
    <Slider.Thumb index={0} class="ph-step-knob" aria-label={prop.label} aria-valuetext={selectedLabel} />
  </Slider.Root>
  <AtomOutline atom="StepSlider" />
</div>

<style>
  .step-slider { display: flex; align-items: center; height: 20px; min-width: 20px; }
  .step-slider :global(.ph-step-slider) {
    position: relative; display: block; flex: 1 1 auto; height: 20px; touch-action: none; cursor: default;
  }
  .track, .fill {
    position: absolute; left: 0; top: 7px; height: 6px; border-radius: 9999px;
  }
  .track { right: 0; background: var(--ph-slider-track); }
  .fill { width: calc((100% - 20px) * var(--f) + 10px); background: var(--ph-control-accent); }
  .tick {
    position: absolute; top: 8px; left: calc((100% - 20px) * var(--t) + 8px); width: 4px; height: 4px; border-radius: 50%;
    background: light-dark(rgb(0 0 0 / 0.3), rgb(255 255 255 / 0.3)); pointer-events: none;
  }
  .step-slider :global(.ph-step-knob) {
    position: absolute; top: 0; width: 20px; height: 20px; border-radius: 50%; background: #ffffff; box-sizing: border-box;
    box-shadow: 0 0 0 0.5px rgb(0 0 0 / 0.12), 0 1px 2px rgb(0 0 0 / 0.15); outline: none;
  }
  :global(html[data-keyboard]) .step-slider :global(.ph-step-knob:focus-visible) { box-shadow: 0 0 0 var(--ph-focus-ring-width) var(--ph-focus-ring-color); }
</style>

<!--
  PillPicker (AtomPillPicker): a small capsule showing the selected option's label and a chevron;
  clicked, it opens into a row of every option (a Bits UI RadioGroup, so the arrow keys move
  between them), the chosen one on a darker capsule with hairline dividers between the others.
  Choosing one raises onChange with its value and closes the row; Escape closes it unchanged.
  The choice shows at once and gives way to `selected` once the owner stores it (or after five
  seconds). The common `help` may hold "{help}", replaced by the shown option's help.
-->
<script lang="ts">
  import { RadioGroup } from 'bits-ui'
  import { tick } from 'svelte'
  import AtomOutline from './AtomOutline.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis, visibleName } from './common'
    import { phFade } from '../design/motion'
  import type { PluginNode } from './types'

  type Option = { value: string; label: string; help?: string; testID?: string }

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  let expanded = $state(false)
  let chosen = $state<string | undefined>()
  let row = $state<HTMLElement | null>(null)
  const options = $derived((Array.isArray(prop.options) ? prop.options : []) as Option[])
  const shown = $derived(chosen ?? (typeof prop.selected === 'string' ? prop.selected : ''))
  const shownOption = $derived(options.find(option => option.value === shown))

  // The owner storing the choice (or five seconds passing) hands the display back to `selected`.
  $effect(() => { if (prop.selected === chosen) chosen = undefined })
  $effect(() => {
    if (chosen == null) return
    const timer = setTimeout(() => { chosen = undefined }, 5000)
    return () => clearTimeout(timer)
  })

  const rootAttributes = $derived.by(() => {
    const all = accessibility(prop)
    delete all['data-testid']
    delete all['aria-label']
    delete all.title
    return all
  })
  const help = $derived(typeof prop.help === 'string' ? prop.help.replaceAll('{help}', shownOption?.help ?? '') : shownOption?.help)

  async function expand() {
    expanded = true
    await tick()
    row?.querySelector<HTMLElement>('[data-state="checked"]')?.focus()
  }

  function choose(value: string) {
    if (value !== shown) {
      chosen = value
      if (node.events?.includes('onChange')) dispatch(node, 'onChange', value)
    }
    expanded = false
  }

  function keydown(event: KeyboardEvent) {
    if (event.key === 'Escape' && expanded) { event.preventDefault(); event.stopPropagation(); expanded = false }
  }
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="ph-atom pill-picker" data-atom="PillPicker" {...rootAttributes} style={css(frameStyle(prop, { axis }))}
  onkeydown={keydown}>
  {#if expanded}
    <RadioGroup.Root bind:ref={row} class="ph-pill-row" orientation="horizontal" aria-label={prop.label ?? 'Options'}
      bind:value={() => shown, () => {}}>
      {#each options as option, index (option.value)}
        {@const selected = option.value === shown}
        {#if index > 0}
          <span class="divider" class:hidden={selected || options[index - 1].value === shown}></span>
        {/if}
        <span class="slot" in:phFade>
          <RadioGroup.Item class="ph-pill-option {selected ? 'selected' : ''}" value={option.value} title={option.help ?? option.label}
            aria-label={option.label} data-testid={option.testID} onclick={() => choose(option.value)}>
            <span class="capsule">{option.label}</span>
          </RadioGroup.Item>
        </span>
      {/each}
    </RadioGroup.Root>
  {:else}
    <button type="button" class="pill" title={help} aria-label={visibleName(prop.label, shownOption?.label ?? shown)}
      aria-expanded="false" data-testid={prop.testID} data-value={shown} onclick={expand}>
      <span class="capsule selected"><span class="text">{shownOption?.label ?? shown}</span><span class="chevron"><PHIcon name="chevron.right" size={7} /></span></span>
    </button>
  {/if}
  <AtomOutline atom="PillPicker" />
</div>

<style>
  .pill-picker {
    position: relative; display: inline-flex; align-items: center; flex-shrink: 0; padding: 0 1px; isolation: isolate;
    font-size: 9px; font-weight: 600; line-height: 11px; color: var(--ph-color-primary); user-select: none; -webkit-user-select: none;
  }
  /* The track: a 19-point capsule of the label color at 7%, under the 17-point chosen capsule at 14%. */
  .pill-picker::before {
    content: ''; position: absolute; z-index: -1; left: 0; right: 0; top: 50%; height: 19px; transform: translateY(-50%);
    border-radius: 9999px; background: light-dark(rgb(0 0 0 / 0.0595), rgb(255 255 255 / 0.0595));
  }
  .pill, .pill-picker :global(.ph-pill-option) {
    display: inline-flex; align-items: center; min-height: 30px; margin: 0; padding: 0; border: none; background: none;
    color: inherit; font: inherit; cursor: pointer;
  }
  .pill-picker :global(.ph-pill-row) { display: inline-flex; align-items: center; }
  .slot { display: inline-flex; }
  .capsule {
    display: inline-flex; align-items: center; gap: 3px; height: 17px; padding: 0 7px; border-radius: 9999px; white-space: nowrap;
  }
  .capsule.selected, .pill-picker :global(.ph-pill-option.selected .capsule) { background: light-dark(rgb(0 0 0 / 0.119), rgb(255 255 255 / 0.119)); }
  .pill-picker :global(.ph-pill-option:not(.selected)) { color: var(--ph-color-secondary); }
  .chevron { display: inline-flex; color: var(--ph-color-secondary); }
  .divider { width: 1px; height: 9px; background: light-dark(rgb(0 0 0 / 0.153), rgb(255 255 255 / 0.153)); flex-shrink: 0; }
  .divider.hidden { opacity: 0; }
  .pill:focus-visible, .pill-picker :global(.ph-pill-option:focus-visible) { outline: none; }
  :global(html[data-keyboard]) .pill:focus-visible .capsule, :global(html[data-keyboard]) .pill-picker :global(.ph-pill-option:focus-visible .capsule) {
    outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color);
  }
</style>

<!--
  Segmented (AtomSegmented): AppKit's segmented control (a Bits UI RadioGroup, so the arrow keys
  move the choice). It is controlled: `selected` is what it shows and choosing a segment raises
  onChange with its value. The segments share one width, the widest label's (at least 65 points),
  and the chosen one takes the control accent with a white label; a divider separates two
  unchosen neighbours. It is as wide as its segments: a `width` frames it, centered, as the native
  control keeps its own size. `style` "menu" shows the choice as a pop-up button (a menu of the
  options, the chosen one checked; the system's own menu over the button where the window provides
  it, atomState.popUpMenu) and "radio" as a column of radio buttons. `disabled` dims it;
  `showsLabel` shows the accessibility `label` before it.
-->
<script lang="ts">
  import { DropdownMenu, RadioGroup } from 'bits-ui'
  import AtomOutline from './AtomOutline.svelte'
  import MenuContent from './controls/MenuContent.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis, visibleName } from './common'
  import { atomState } from './state.svelte'
    import type { PluginNode } from './types'

  type Option = { value: string; label: string }

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  const options = $derived((Array.isArray(prop.options) ? prop.options : []) as Option[])
  const selected = $derived(typeof prop.selected === 'string' ? prop.selected : '')
  const disabled = $derived(prop.disabled === true)
  const style = $derived(prop.style === 'menu' || prop.style === 'radio' ? prop.style : 'segmented')
  const label = $derived(typeof prop.label === 'string' ? prop.label : undefined)
  const selectedLabel = $derived(options.find(option => option.value === selected)?.label ?? selected)
  let open = $state(false)

  // The identifier and hover hint name the control; its accessible name goes on the group.
  const rootAttributes = $derived.by(() => {
    const all = accessibility(prop)
    delete all['aria-label']
    return all
  })

  function choose(value: string) {
    open = false
    if (disabled || value === selected || !node.events?.includes('onChange')) return
    dispatch(node, 'onChange', value)
  }

  /** An AppKit pop-up button's menu starts this far before the button, so its titles line up with the button's. */
  const menuLead = 13
  async function popUp(button: HTMLElement) {
    if (disabled || open || !atomState.popUpMenu) return
    open = true
    const { left, top } = button.getBoundingClientRect()
    try {
      const value = await atomState.popUpMenu(options.map(option => ({ ...option, checked: option.value === selected })), left - menuLead, top)
      if (value !== null) choose(value)
    } finally { open = false }
  }
</script>

{#snippet popUpFace()}
  <span class="titles">
    {#each options as option (option.value)}<span class="title" class:shown={option.value === selected} aria-hidden={option.value === selected ? undefined : 'true'}>{option.label}</span>{/each}
  </span>
  <span class="arrows" aria-hidden="true">
    {#if atomState.popUpMenu}
      <svg width="7.1" height="10.7" viewBox="0 0 7.1 10.7" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">
        <path d="M0.8 3.6 3.55 0.9 6.3 3.6M0.8 7.1 3.55 9.8 6.3 7.1" />
      </svg>
    {:else}<PHIcon name="chevron.up" size={8} /><PHIcon name="chevron.down" size={8} />{/if}
  </span>
{/snippet}

<div class="ph-atom segmented-root" data-atom="Segmented" {...rootAttributes} style={css(frameStyle(prop, { axis }))}>
  {#if prop.showsLabel === true && label}<span class="caption">{label}</span>{/if}
  {#if style === 'menu' && atomState.popUpMenu}
    <button type="button" class="ph-segmented-popup" aria-label={visibleName(label, selectedLabel)} aria-haspopup="menu" aria-expanded={open} {disabled}
      onclick={event => void popUp(event.currentTarget)}
      onkeydown={event => { if (event.key === 'ArrowDown' || event.key === 'ArrowUp') { event.preventDefault(); void popUp(event.currentTarget) } }}>
      {@render popUpFace()}
    </button>
  {:else if style === 'menu'}
    <DropdownMenu.Root bind:open>
      <DropdownMenu.Trigger class="ph-segmented-popup" aria-label={visibleName(label, selectedLabel)} {disabled}>
        {@render popUpFace()}
      </DropdownMenu.Trigger>
      <MenuContent groups={[options.map(option => ({ id: option.value, title: option.label, checked: option.value === selected }))]}
        select={choose} />
    </DropdownMenu.Root>
  {:else}
    <RadioGroup.Root class="ph-segmented {style}" aria-label={label} {disabled} orientation={style === 'radio' ? 'vertical' : 'horizontal'}
      loop={false} bind:value={() => selected, choose} data-selected-label={selectedLabel}>
      {#each options as option, index (option.value)}
        {@const chosen = option.value === selected}
        {@const divided = style === 'segmented' && index > 0 && !chosen && options[index - 1].value !== selected}
        <RadioGroup.Item class="ph-segment {chosen ? 'chosen' : ''} {divided ? 'divided' : ''}" value={option.value}
          title={option.label} data-testid={typeof prop.testID === 'string' ? `${prop.testID}-${option.value}` : undefined}>
          {#if style === 'radio'}<span class="dot" class:chosen></span>{/if}
          <span class="segment-label">{option.label}</span>
        </RadioGroup.Item>
      {/each}
    </RadioGroup.Root>
  {/if}
  <AtomOutline atom="Segmented" />
</div>

<style>
  .segmented-root {
    display: flex; align-items: center; justify-content: var(--ph-frame-justify, flex-start); gap: 8px; flex-shrink: 0;
    font-size: 13px; line-height: 16px; color: var(--ph-control-label); user-select: none; -webkit-user-select: none;
  }
  .caption { white-space: nowrap; color: var(--ph-color-primary); }

  .segmented-root :global(.ph-segmented.segmented) {
    display: grid; grid-auto-flow: column; grid-auto-columns: 1fr; border-radius: 6px; background: var(--ph-control-fill);
  }
  .segmented-root :global(.ph-segment) {
    position: relative; display: inline-flex; align-items: center; justify-content: center; box-sizing: border-box;
    margin: 0; padding: 0 10px; border: none; background: none; color: inherit; font: inherit; white-space: nowrap; cursor: pointer;
  }
  .segmented-root :global(.segmented .ph-segment) { min-width: 65px; height: 24px; border-radius: 6px; }
  .segmented-root :global(.segmented .ph-segment.chosen) { background: var(--ph-control-accent); color: #ffffff; }
  .segmented-root :global(.segmented .ph-segment.divided)::before {
    content: ''; position: absolute; left: -0.5px; top: 5px; bottom: 5px; width: 1px;
    background: light-dark(rgb(0 0 0 / 0.1), rgb(255 255 255 / 0.1));
  }
  .segmented-root :global(.segmented .ph-segment:not(.chosen):not(:disabled):active) { background: var(--ph-control-fill); }
  .segmented-root :global(.segmented[data-disabled] .ph-segment) { cursor: default; }
  .segmented-root :global(.segmented[data-disabled] .segment-label) { opacity: 0.35; }
  .segmented-root :global(.segmented[data-disabled] .ph-segment.chosen) { background: color-mix(in srgb, var(--ph-control-accent) 45%, transparent); }
  .segmented-root :global(.segmented[data-disabled] .ph-segment.chosen .segment-label) { opacity: 0.7; }

  .segmented-root :global(.ph-segmented.radio) { display: flex; flex-direction: column; align-items: flex-start; gap: 6.5px; }
  .segmented-root :global(.radio .ph-segment) { gap: 5px; padding: 0; min-height: 16px; color: var(--ph-color-primary); }
  .segmented-root :global(.radio[data-disabled]) { opacity: 0.45; }
  .dot {
    position: relative; width: 16px; height: 16px; border-radius: 50%; flex-shrink: 0;
    background: light-dark(rgb(0 0 0 / 0.1), rgb(255 255 255 / 0.1));
  }
  .dot.chosen { background: var(--ph-control-accent); }
  .dot.chosen::after { content: ''; position: absolute; inset: 5px; border-radius: 50%; background: #ffffff; }

  .segmented-root :global(.ph-segmented-popup) {
    display: inline-flex; align-items: center; gap: 16px; box-sizing: border-box; min-width: 68px; height: 24px; margin: 0;
    padding: 0 10px 0 12px; border: none; border-radius: 6px; background: var(--ph-control-fill); color: var(--ph-control-label);
    font: inherit; cursor: pointer;
  }
  .segmented-root :global(.ph-segmented-popup:not(:disabled):hover) { background: var(--ph-control-fill-hover); }
  .segmented-root :global(.ph-segmented-popup:disabled) { opacity: 0.45; cursor: default; }
  .titles { display: grid; flex: 1 1 auto; text-align: start; }
  .title { grid-area: 1 / 1; visibility: hidden; white-space: nowrap; }
  .title.shown { visibility: visible; }
  .arrows { display: inline-flex; flex-direction: column; gap: 1px; line-height: 1; }
  /* In a grouped form's row the pop-up has no bezel: the chosen title, then the arrows in a round chip. */
  :global(.section-row > .segmented-root) { margin-block: -4px -2.5px; }
  :global(.section-row > .segmented-root .ph-segmented-popup) { position: relative; top: 0.5px; gap: 12px; min-width: 0; padding: 0 3px 0 12px; }
  :global(.section-row > .segmented-root .ph-segmented-popup:not(:hover, [aria-expanded='true'])) { background: none; }
  :global(.section-row > .segmented-root) .title:not(.shown) { display: none; }
  :global(.section-row > .segmented-root) .arrows {
    align-items: center; justify-content: center; width: 20px; height: 20px; border-radius: 50%; background: var(--ph-control-fill);
  }
  :global(.section-row > .segmented-root .ph-segmented-popup:is(:hover, [aria-expanded='true'])) .arrows { background: none; }
</style>

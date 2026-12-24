<!--
  ChoiceBar (AtomChoiceBar): a row of mutually exclusive choices (a Bits UI RadioGroup, so the
  arrow keys move the choice) on a rounded wash of the label color, each a button named by its
  option's `testID`. The chosen one is semibold on an accent tint and marked selected. It is
  controlled: choosing another raises onChange with its value. A composite: a decorated row
  Stack of Buttons marked `selected`, each label a decorated Stack around a Text, draws the same.
-->
<script lang="ts">
  import { RadioGroup } from 'bits-ui'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, getDispatch, parentAxis } from './common'
    import type { PluginNode } from './types'

  type Option = { value: string; label: string; testID?: string }

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  const options = $derived((Array.isArray(prop.options) ? prop.options : []) as Option[])
  const selected = $derived(typeof prop.selected === 'string' ? prop.selected : '')

  function choose(value: string) {
    if (value === selected || !node.events?.includes('onChange')) return
    dispatch(node, 'onChange', value)
  }
</script>

<RadioGroup.Root class="ph-atom ph-choice-bar" data-atom="ChoiceBar" {...accessibility(prop)} orientation="horizontal"
  style={css(frameStyle(prop, { axis }))} bind:value={() => selected, choose}>
  {#each options as option (option.value)}
    <RadioGroup.Item class="ph-choice {option.value === selected ? 'chosen' : ''}" value={option.value} title={option.label}
      aria-label={option.label} data-testid={option.testID}>{option.label}</RadioGroup.Item>
  {/each}
  <AtomOutline atom="ChoiceBar" />
</RadioGroup.Root>

<style>
  :global(.ph-atom.ph-choice-bar) {
    display: inline-flex; align-items: center; gap: 2px; flex-shrink: 0; padding: 2px; border-radius: 7px;
    background: light-dark(rgb(0 0 0 / 0.051), rgb(255 255 255 / 0.051)); user-select: none; -webkit-user-select: none;
  }
  :global(.ph-choice) {
    margin: 0; padding: 4px 10px; border: none; border-radius: 5px; background: transparent; color: var(--ph-color-primary);
    font: 400 11px var(--ph-font-system); line-height: 14px; white-space: nowrap; cursor: pointer;
  }
  :global(.ph-choice.chosen) { font-weight: 600; background: color-mix(in srgb, var(--ph-control-accent) 20%, transparent); }
  :global(.ph-choice:focus-visible) { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>

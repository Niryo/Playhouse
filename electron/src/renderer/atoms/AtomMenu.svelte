<!--
  Menu (AtomMenu): AppKit's borderless pull-down (Bits UI DropdownMenu). Its label is an SF Symbol
  (`icon`, at `size` and `weight` in `color`, secondary by default), a `badgeIcon` and `text`
  (`textSize`, `textWeight`), 5 points apart; with `indicator` a small chevron follows the text,
  and the title and chevron take the window's tint, or the label color in a window without one, as
  AppKit draws them. Like AppKit, a borderless
  pull-down draws at its label's own size, 3 points of padding each side, whatever its frame.
  The title is in AppKit's 13-point menu font whatever `textSize` says, as the native pull-down draws it.
  `style` "bordered" or "automatic" is a pop-up button (the gray bezel, its title leading and
  the up-down arrows trailing). `items` are groups of items with a divider between groups; each
  item may have an icon, a checkmark, be disabled, destructive or informational. Choosing one
  raises onMenu with its id. `disabled` dims the label and opens nothing.
-->
<script lang="ts">
  import { DropdownMenu } from 'bits-ui'
  import AtomOutline from './AtomOutline.svelte'
  import MenuContent, { type MenuItem } from './controls/MenuContent.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { color } from './color'
  import { accessibility, css, frameStyle, getDispatch, parentAxis, visibleName } from './common'
  import { splitFrame } from './controls/control'
  import { fontStyle } from '../design/typography'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  const dispatch = getDispatch()

  let open = $state(false)
  const disabled = $derived(prop.disabled === true)
  const popUp = $derived(prop.style === 'bordered' || prop.style === 'automatic')
  const groups = $derived((Array.isArray(prop.items) ? prop.items : []).map((group: unknown) => Array.isArray(group) ? group as MenuItem[] : []))
  const text = $derived(typeof prop.text === 'string' && prop.text !== '' ? prop.text : undefined)
  const iconFont = $derived(fontStyle({ size: prop.size ?? 13, weight: prop.weight }))
  const textFont = $derived(fontStyle({ size: prop.textSize ?? 13, weight: prop.textWeight }))
  // AppKit draws a borderless pull-down's title in the menu font (13 points) whatever size the label names.
  const titleFont = $derived(fontStyle({ size: 13, weight: prop.textWeight }))
  const symbolColor = $derived(popUp ? undefined : color(prop.color ?? 'secondary'))
  // A borderless pull-down sizes itself (AppKit ignores its frame); a pop-up's frame sets its width.
  const frame = $derived(popUp ? prop : splitFrame(prop).outer)

  function select(id: string) {
    open = false
    if (node.events?.includes('onMenu')) dispatch(node, 'onMenu', id)
  }
</script>

<DropdownMenu.Root bind:open>
  <DropdownMenu.Trigger class="ph-atom ph-menu {popUp ? 'popup' : 'borderless'}" data-atom="Menu" {...accessibility(prop)} aria-label={text ? visibleName(prop.label, text) : prop.label} {disabled}
    style={css(frameStyle(frame, { axis }))}>
    {#if prop.icon}<span class="symbol" style={css(iconFont, symbolColor && `color:${symbolColor}`)}><PHIcon name={prop.icon} /></span>{/if}
    {#if prop.badgeIcon}<span class="symbol" style={css(textFont, symbolColor && `color:${symbolColor}`)}><PHIcon name={prop.badgeIcon} /></span>{/if}
    {#if text}<span class="title" style={titleFont}>{text}</span>{/if}
    {#if prop.indicator === true || popUp}
      {#if popUp}
        <span class="arrows" aria-hidden="true"><PHIcon name="chevron.up" size={8} /><PHIcon name="chevron.down" size={8} /></span>
      {:else}
        <span class="chevron" aria-hidden="true"><PHIcon name="chevron.down" size={7} style="font-weight:700" /></span>
      {/if}
    {/if}
    <AtomOutline atom="Menu" />
  </DropdownMenu.Trigger>
  <MenuContent {groups} {select} />
</DropdownMenu.Root>

<style>
  :global(.ph-atom.ph-menu) {
    display: inline-flex; align-items: center; gap: 5px; flex-shrink: 0; box-sizing: border-box; margin: 0;
    padding: 0 3px; border: none; background: none; color: var(--ph-window-tint, var(--ph-color-primary)); font: inherit; font-size: 13px; --ph-line-height: 16px;
    line-height: var(--ph-line-height); white-space: nowrap; cursor: pointer; user-select: none; -webkit-user-select: none;
  }
  :global(.ph-atom.ph-menu:disabled) { opacity: 0.45; cursor: default; }
  :global(.ph-atom.ph-menu.borderless:focus-visible) { border-radius: 5px; }
  :global(.ph-atom.ph-menu.popup) {
    min-width: 68px; min-height: 24px; padding: 4px 10px 4px 12px; border-radius: 6px; gap: 16px;
    background: var(--ph-control-fill); color: var(--ph-control-label);
  }
  :global(.ph-atom.ph-menu.popup:not(:disabled):hover) { background: var(--ph-control-fill-hover); }
  :global(.ph-atom.ph-menu.popup[data-state='open']) { background: var(--ph-control-fill-pressed); }
  :global(.ph-atom.ph-menu.popup) .title { flex: 1 1 auto; text-align: start; }
  .symbol { display: inline-flex; align-items: center; line-height: 1; }
  .title { line-height: var(--ph-line-height); }
  .chevron { display: inline-flex; margin-left: -2px; }
  .arrows { display: inline-flex; flex-direction: column; gap: 1px; line-height: 1; }
</style>

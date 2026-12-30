<!--
  Card (AtomCard): the task item's surface. Its content (padded 14 unless `padding` is set) sits
  in front of one big button that draws the card chrome (a 12-point continuous rounded rectangle
  on the window background with a 7% primary border and a faint shadow), so a click anywhere the
  content lets through (atoms with passThrough) presses the card (onPress). The common testID,
  label, value and hint describe that button; the card is an accessibility group. A right-click
  opens `menu` and raises onMenu with the chosen item's id; `meter` (0...1) fills a 4-point
  green-to-red strip along the leading edge from the bottom; onHover is told as the pointer
  enters and leaves the whole card (and when the card mounts under it); `dragText` makes the card draggable, carrying that text.
-->
<script lang="ts">
  import { ContextMenu } from 'bits-ui'
  import AtomChildren from './AtomChildren.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { css, frameStyle, getDispatch, parentAxis, setParentAxis } from './common'
  import PHIcon from '../design/PHIcon.svelte'
  import type { PluginNode } from './types'

  type MenuItem = { id: string; title: string; icon?: string; destructive?: boolean; testID?: string }

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('v')
  const dispatch = getDispatch()

  const padding = $derived(typeof prop.padding === 'number' ? prop.padding : 14)
  const menu = $derived((Array.isArray(prop.menu) ? prop.menu : []) as MenuItem[])
  const meter = $derived(typeof prop.meter === 'number' ? Math.min(1, Math.max(0, prop.meter)) : undefined)
  const dragText = $derived(typeof prop.dragText === 'string' && prop.dragText ? prop.dragText : undefined)
  /** The card's frame without its padding, which pads the content inside the chrome. */
  const frame = $derived(frameStyle({ ...prop, padding: undefined, paddingX: undefined, paddingY: undefined,
    paddingTop: undefined, paddingBottom: undefined, paddingLeading: undefined, paddingTrailing: undefined }, { axis }))

  function raise(event: string, value?: string) {
    if (node.events?.includes(event)) dispatch(node, event, value)
  }

  // A card mounted (or remounted by a refresh) under a still pointer gets no pointerenter, so it
  // reads the pointer's place itself; pointerover, which crossing any of its parts raises, keeps
  // the hover told after the content under the pointer changes.
  let surface = $state<HTMLElement | null>(null)
  $effect(() => {
    if (surface?.matches(':hover')) raise('onHover', 'true')
  })

  function dragStart(event: DragEvent) {
    if (!dragText || !event.dataTransfer) return
    event.dataTransfer.setData('text/plain', dragText)
    event.dataTransfer.effectAllowed = 'copy'
  }
</script>

<ContextMenu.Root>
  <ContextMenu.Trigger disabled={menu.length === 0}>
    {#snippet child({ props: triggerProps })}
      <div {...triggerProps} class="ph-atom card" data-atom="Card" role="group" style={frame}
        draggable={dragText ? 'true' : undefined} ondragstart={dragStart}
        bind:this={surface}
        onpointerenter={() => raise('onHover', 'true')} onpointerover={() => raise('onHover', 'true')}
        onpointerleave={() => raise('onHover', 'false')}>
        <button type="button" class="chrome" data-testid={prop.testID || undefined} aria-label={prop.label}
          {...{ 'aria-description': prop.hint }} title={prop.help} data-accessibility-value={prop.value}
          onclick={() => raise('onPress')}></button>
        <div class="content" style={`padding:${padding}px`}><AtomChildren nodes={node.children} /></div>
        {#if meter != null}
          <span class="meter" role="meter" aria-valuemin={0} aria-valuemax={1} aria-valuenow={meter}
            aria-label={prop.meterLabel} data-testid={prop.meterTestID}>
            <span class="meter-fill" style={`clip-path:inset(${(1 - meter) * 100}% 0 0 0)`}></span>
          </span>
        {/if}
        <AtomOutline atom="Card" />
      </div>
    {/snippet}
  </ContextMenu.Trigger>
  {#if menu.length}
    <ContextMenu.Portal>
      <ContextMenu.Content class="ph-card-menu">
        {#each menu as item (item.id)}
          <ContextMenu.Item class="ph-card-menu-item" data-destructive={item.destructive === true ? '' : undefined}
            data-testid={item.testID} title={item.title.replaceAll('…', '')} onSelect={() => raise('onMenu', item.id)}>
            <span class="menu-icon"><PHIcon name={item.icon ?? 'circle'} /></span>
            <span>{item.title}</span>
          </ContextMenu.Item>
        {/each}
      </ContextMenu.Content>
    </ContextMenu.Portal>
  {/if}
</ContextMenu.Root>

<style>
  .card { position: relative; display: flex; flex-direction: column; align-items: flex-start; isolation: isolate; }
  /* The CSS blur for SwiftUI's shadow radius of 5 (shadowBlur in common.ts). */
  .chrome {
    all: unset; position: absolute; inset: 0; z-index: 0; box-sizing: border-box; cursor: pointer;
    border-radius: 12px; background: var(--ph-color-window);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 7%, transparent), 0 2px 9.5px rgb(0 0 0 / 0.035);
  }
  /* A plain button dims while it is held down. */
  .chrome:active { filter: brightness(0.97); }
  .chrome:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .content {
    position: relative; z-index: 1; box-sizing: border-box; display: flex; flex-direction: column; align-items: flex-start;
    gap: 8px; align-self: stretch; pointer-events: none;
  }
  /* As in SwiftUI, a stack's own area and a spacer let a click through to the card's button while the atoms
     inside it take it, unless they (or a stack around them) have passThrough. */
  .content :global([data-atom]) { pointer-events: auto; }
  .content :global(:is([data-atom="Stack"], [data-atom="Spacer"])) { pointer-events: none; }
  .content :global([data-pass-through]),
  .content :global([data-pass-through] *) { pointer-events: none !important; }
  /* SwiftUI mixes a gradient's colors in Oklab. */
  .meter {
    position: absolute; left: 0; top: 1px; bottom: 1px; width: 4px; z-index: 2; border-radius: 2px; overflow: hidden;
    pointer-events: none; background: linear-gradient(in oklab to top, rgb(59 191 57 / 0.15), rgb(191 57 57 / 0.15));
  }
  .meter-fill {
    position: absolute; inset: 0; background: linear-gradient(in oklab to top, rgb(59 191 57), rgb(191 57 57));
    transition: clip-path var(--ph-duration-meter) var(--ph-ease-standard);
  }
  :global(.ph-card-menu) {
    min-width: 116px; padding: 5px; border-radius: 12px; background: var(--ph-menu-fill); z-index: 1000;
    box-shadow: inset 0 0 0 1px light-dark(#0003, #fff4), 0 8px 24px rgb(0 0 0 / 0.2); backdrop-filter: blur(20px);
    font: 13px var(--ph-font-system); color: var(--ph-color-primary); outline: none;
  }
  :global(html[data-platform="darwin"][data-theme="dark"] .ph-card-menu) { background: rgb(31 31 31 / 0.98); }
  :global(html[data-platform="darwin"]) .menu-icon { font-size: 11px; }
  :global(.ph-card-menu-item) {
    display: flex; align-items: center; gap: 6px; height: 24px; padding: 0 10px; border-radius: 4px;
    cursor: default; outline: none; user-select: none;
  }
  .menu-icon { display: inline-flex; width: 18px; justify-content: center; color: var(--ph-color-accent); }
  :global(.ph-card-menu-item[data-highlighted]) .menu-icon { color: inherit; }
  :global(.ph-card-menu-item[data-highlighted]) { background: var(--ph-color-accent); color: var(--ph-color-on-accent); }
  :global(html[data-platform="darwin"] .ph-card-menu-item) { gap: calc(6px + var(--ph-glyph-nudge)); -webkit-text-stroke-width: 0.065px; }
  :global(html[data-platform="darwin"]) .menu-icon { filter: drop-shadow(0.2px 0 currentColor); }
</style>

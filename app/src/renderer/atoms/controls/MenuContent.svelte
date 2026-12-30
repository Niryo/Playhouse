<!--
  The open panel of a Menu atom or a Segmented "menu" picker (Bits UI DropdownMenu.Content in a
  portal), drawn as an AppKit menu: a translucent rounded panel of 22-point rows, item groups
  separated by dividers, a leading checkmark column when any item is checked, item icons,
  dimmed disabled items, red destructive items, plain informational rows, and the row under the
  pointer or keyboard highlighted in the accent with white text. Choosing an item calls `select`.
  An item with a `submenu` opens it beside its row. `iconWidth` centers every icon in one column,
  as a menu bar menu does, so the titles after them share an inset; the checkmark column then shows
  only while an item is checked, as AppKit's.
-->
<script lang="ts" module>
  export type MenuItem = {
    id: string; title: string; destructive?: boolean; help?: string; testID?: string; checked?: boolean
    icon?: string; disabled?: boolean; informational?: boolean; submenu?: MenuItem[][]
  }
</script>

<script lang="ts">
  import { DropdownMenu } from 'bits-ui'
  import PHIcon from '../../design/PHIcon.svelte'

  let { groups, select, align = 'start', minWidth = 0, iconWidth }:
    { groups: MenuItem[][]; select: (id: string) => void; align?: 'start' | 'center' | 'end'; minWidth?: number; iconWidth?: number } = $props()
</script>

{#snippet glyph(name: string)}
  {#if iconWidth}<span class="ph-ctl-menu-icon" style="width:{iconWidth}px"><PHIcon {name} size={13} /></span>
  {:else}<PHIcon {name} size={13} />{/if}
{/snippet}

{#snippet rows(all: MenuItem[][])}
  {@const shown = all.filter(group => group.length > 0)}
  {@const checks = shown.some(group => group.some(item => iconWidth ? item.checked === true : item.checked != null))}
  {#each shown as group, index (index)}
    {#if index > 0}<DropdownMenu.Separator class="ph-ctl-menu-separator" />{/if}
    {#each group as item (item.id)}
      {#if item.informational}
        <div class="ph-ctl-menu-row informational" role="none" title={item.help}>
          {#if checks}<span class="ph-ctl-menu-check"></span>{/if}<span class="ph-ctl-menu-title">{item.title}</span>
        </div>
      {:else if item.submenu}
        <DropdownMenu.Sub>
          <DropdownMenu.SubTrigger class="ph-ctl-menu-row" textValue={item.title} disabled={item.disabled === true}
            title={item.help ?? item.title} data-testid={item.testID}>
            {#if checks}<span class="ph-ctl-menu-check"></span>{/if}
            {#if item.icon}{@render glyph(item.icon)}{/if}
            <span class="ph-ctl-menu-title">{item.title}</span>
            <PHIcon name="chevron.right" size={10} />
          </DropdownMenu.SubTrigger>
          <DropdownMenu.SubContent class="ph-ctl-menu" sideOffset={2} alignOffset={-5} collisionPadding={6} loop>
            {@render rows(item.submenu)}
          </DropdownMenu.SubContent>
        </DropdownMenu.Sub>
      {:else if item.checked != null}
        <DropdownMenu.CheckboxItem class="ph-ctl-menu-row {item.destructive ? 'destructive' : ''}" textValue={item.title}
          disabled={item.disabled === true} checked={item.checked === true} onCheckedChange={() => select(item.id)}
          title={item.help ?? item.title} data-testid={item.testID}>
          {#if checks && (item.checked || !item.icon)}<span class="ph-ctl-menu-check">{#if item.checked}<PHIcon name="checkmark" size={11} />{/if}</span>{/if}
          {#if item.icon}{@render glyph(item.icon)}{/if}
          <span class="ph-ctl-menu-title">{item.title}</span>
        </DropdownMenu.CheckboxItem>
      {:else}
        <DropdownMenu.Item class="ph-ctl-menu-row {item.destructive ? 'destructive' : ''}" textValue={item.title}
          disabled={item.disabled === true} onSelect={() => select(item.id)} title={item.help ?? item.title} data-testid={item.testID}>
          {#if checks && !item.icon}<span class="ph-ctl-menu-check"></span>{/if}
          {#if item.icon}{@render glyph(item.icon)}{/if}
          <span class="ph-ctl-menu-title">{item.title}</span>
        </DropdownMenu.Item>
      {/if}
    {/each}
  {/each}
{/snippet}

<DropdownMenu.Portal>
  <DropdownMenu.Content class="ph-ctl-menu" {align} sideOffset={4} collisionPadding={6} loop
    style="min-width:{minWidth}px">
    {@render rows(groups)}
  </DropdownMenu.Content>
</DropdownMenu.Portal>

<style>
  :global(.ph-ctl-menu) {
    z-index: 2147483100; box-sizing: border-box; padding: 5px; border-radius: 10px; outline: none;
    background: var(--ph-menu-fill); backdrop-filter: blur(24px) saturate(1.8); -webkit-backdrop-filter: blur(24px) saturate(1.8);
    box-shadow: inset 0 0 0 1px light-dark(#0003, #fff4), 0 10px 28px rgb(0 0 0 / 0.22);
    color: var(--ph-color-primary); font: 13px var(--ph-font-system); line-height: 16px;
    user-select: none; -webkit-user-select: none; cursor: default;
    transform-origin: var(--bits-dropdown-menu-content-transform-origin);
    animation: ph-ctl-menu-in var(--ph-duration-fast) var(--ph-ease-out);
  }
  @keyframes ph-ctl-menu-in { from { opacity: 0; } to { opacity: 1; } }
  :global(.ph-ctl-menu-row) {
    display: flex; align-items: center; gap: 6px; height: 24px; padding: 0 10px 0 8px; border-radius: 5px; outline: none;
    white-space: nowrap;
  }
  :global(.ph-ctl-menu-row[data-highlighted]), :global(.ph-ctl-menu-row[data-state='open']) { background: var(--ph-control-accent); color: #ffffff; }
  :global(.ph-ctl-menu-row[data-disabled]) { color: var(--ph-color-tertiary); }
  :global(.ph-ctl-menu-row.destructive:not([data-highlighted]):not([data-disabled])) { color: var(--ph-control-red); }
  :global(.ph-ctl-menu-row.informational) { color: var(--ph-color-secondary); }
  :global(.ph-ctl-menu-row:not([data-highlighted]):not([data-disabled]) [data-icon]) { color: var(--ph-color-accent); }
  :global(.ph-ctl-menu-check) { display: inline-flex; justify-content: center; width: 16px; flex-shrink: 0; }
  :global(.ph-ctl-menu-icon) { display: inline-flex; justify-content: center; flex-shrink: 0; }
  :global(.ph-ctl-menu-title) { flex: 1 1 auto; }
  :global(.ph-ctl-menu-separator) { height: 1px; margin: 5px 10px; background: var(--ph-color-separator); }
  :global(html[data-platform="darwin"] .ph-ctl-menu:has(.ph-ctl-menu-check) .ph-ctl-menu-row) { padding-inline: 8px 12px; }
  :global(html[data-platform="darwin"] .ph-ctl-menu-row > [data-icon]) { transform: scale(0.8); }
</style>

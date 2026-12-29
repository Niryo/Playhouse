<!--
  The window's 32-point title bar. On macOS it is the standard bar: the traffic lights, then the
  window title in bold 13-point type, with the app's commands in the menu bar. On Linux there is
  no window-manager frame, so this bar is the whole window chrome (LinuxWindowTitleBar): the
  title, then the app's own commands, Debug (development builds), Plugins and Settings, then the
  Minimize and Close buttons; it moves the window when dragged and maximizes on a double-click.
  A 31-point row over a one-point divider, as GTK's. On macOS the bar ends with the update button.
-->
<script lang="ts">
  import { DropdownMenu } from 'bits-ui'
  import { onMount } from 'svelte'
  import type { PluginMenuRow } from '../../api'
  import MenuContent, { type MenuItem } from '../atoms/controls/MenuContent.svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { AppShortcut, hint, useAppShortcut } from './shortcuts'
  import UpdatePill from './updates/UpdatePill.svelte'

  let { title, linux, debug, openSettings }: { title: string; linux: boolean; debug: boolean; openSettings: () => void } = $props()

  let highlight = $state(false)
  onMount(() => {
    if (!linux) return
    void window.playhouse.highlight().then(enabled => { highlight = enabled })
    return window.playhouse.onHighlight(enabled => { highlight = enabled })
  })
  // Settings is Control-comma on Linux, where the title bar carries it; the macOS menu bar's
  // Settings… item has Command-comma.
  useAppShortcut(AppShortcut.settings, () => linux, () => openSettings())

  // The Plugins menu is the menu bar's own (main/plugins-ipc.ts), read each time it opens.
  let plugins = $state<PluginMenuRow[]>()
  async function togglePlugins(open: boolean) {
    plugins = open ? await window.playhouse.pluginsMenu() : undefined
  }
  /** The menu bar's rows as menu groups: its separators divide them, and a section's title is a plain row. */
  function menuGroups(rows: PluginMenuRow[]): MenuItem[][] {
    const groups: MenuItem[][] = [[]]
    for (const row of rows) {
      if (row.separator) { groups.push([]); continue }
      groups[groups.length - 1].push({
        id: row.id ?? row.label, title: row.label, help: row.help, testID: row.testID, icon: row.icon, disabled: !row.enabled,
        informational: !row.id, submenu: row.submenu && menuGroups(row.submenu), checked: row.checked
      })
    }
    return groups
  }

  function maximize(event: MouseEvent) {
    if (linux && !(event.target as HTMLElement).closest('button')) void window.playhouse.windowControl('maximize')
  }
</script>

<!-- svelte-ignore a11y_no_static_element_interactions (double-clicking the bar maximizes, as a desktop window's) -->
<div class="title-bar" class:linux data-testid="window-title-bar" ondblclick={maximize}>
  <span class="title" data-testid="window-title">{title}</span>
  {#if linux}
    <span class="spacer"></span>
    {#if debug}
      <DropdownMenu.Root>
        <DropdownMenu.Trigger class="command" data-testid="debug-menu">Debug</DropdownMenu.Trigger>
        <MenuContent groups={[[{ id: 'highlight', title: 'Highlight Native Atoms', checked: highlight, testID: 'debug-highlight-native-atoms' }]]}
          select={() => void window.playhouse.setHighlight(!highlight)} />
      </DropdownMenu.Root>
    {/if}
    <DropdownMenu.Root bind:open={() => plugins !== undefined, open => void togglePlugins(open)}>
      <DropdownMenu.Trigger class="command" data-testid="plugins-menu">Plugins</DropdownMenu.Trigger>
      <MenuContent groups={menuGroups(plugins ?? [])} iconWidth={18} select={id => void window.playhouse.choosePluginsMenuItem(id)} />
    </DropdownMenu.Root>
    <button type="button" class="command settings" data-testid="open-workspace-settings" aria-label="Settings"
      title={hint('Open Settings', AppShortcut.settings)} onclick={openSettings}>
      <PHIcon name="gearshape" size={12} />Settings
    </button>
    <span class="window-buttons">
      <button type="button" class="window-button" aria-label="Minimize" title="Minimize" onclick={() => window.playhouse.windowControl('minimize')}>
        <span class="minimize"></span>
      </button>
      <button type="button" class="window-button" aria-label="Close" title="Close" onclick={() => window.playhouse.windowControl('close')}>
        <PHIcon name="xmark" size={10} />
      </button>
    </span>
  {:else}
    <!-- The update button at the bar's trailing end (UpdateTitlebarAccessory); Linux shows its status bar instead. -->
    <span class="spacer"></span>
    <UpdatePill />
  {/if}
</div>

<style>
  .title-bar {
    position: relative; z-index: 3; display: flex; align-items: center; gap: 8px; box-sizing: border-box;
    height: 32px; padding: 0 12px 1px 84px; flex-shrink: 0;
    /* The window fill under GTK's "bar" material tint, and its divider. */
    background: linear-gradient(light-dark(rgb(0 0 0 / 0.075), rgb(255 255 255 / 0.065)), light-dark(rgb(0 0 0 / 0.075), rgb(255 255 255 / 0.065))),
      var(--ph-color-window);
    box-shadow: inset 0 -1px 0 var(--ph-color-separator);
    color: var(--ph-color-primary); user-select: none; -webkit-user-select: none; -webkit-app-region: drag;
  }
  .title-bar:not(.linux) {
    background: light-dark(white, #23292b);
    box-shadow: none;
    color: light-dark(#4c4c4c, #9fa5a7);
  }
  :global(html[data-inactive]) .title-bar:not(.linux) { color: light-dark(#bfbfbf, #646a6c); }
  .title-bar.linux { padding-left: 12px; }
  .title { font: 700 13px var(--ph-font-system); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-width: 0; }
  .spacer { flex: 1 1 auto; }
  .title-bar :global(.command) {
    display: inline-flex; align-items: center; gap: 5px; height: 24px; padding: 0 8px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-primary); font: 13px var(--ph-font-system); cursor: default; -webkit-app-region: no-drag;
  }
  .title-bar :global(.command:hover), .title-bar :global(.command[data-state='open']) { background: var(--ph-hover-fill); }
  .title-bar :global(.command:focus-visible) { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .settings { font-size: 12px; }
  .window-buttons { display: inline-flex; gap: 10px; margin-left: 6px; -webkit-app-region: no-drag; }
  .window-button {
    display: inline-flex; align-items: center; justify-content: center; width: 22px; height: 22px; padding: 0; border: none;
    border-radius: 50%; background: var(--ph-control-fill); color: var(--ph-color-primary); cursor: default;
  }
  .window-button:hover { background: var(--ph-control-fill-hover); }
  .window-button:active { background: var(--ph-control-fill-pressed); }
  .window-button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  .minimize { width: 8px; height: 1.5px; margin-top: 4px; border-radius: 1px; background: currentColor; }
</style>

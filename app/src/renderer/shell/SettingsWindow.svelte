<!--
  macOS's Settings window (Settings…, Command-comma; Electron main's openSettings): Settings over the
  window's own material, in the saved theme. Its pop-up buttons open the system's menus.
-->
<script lang="ts">
  import { onDestroy, onMount } from 'svelte'
  import { atomState } from '../atoms/state.svelte'
  import { applyTheme } from '../design/theme'
  import SettingsPage from './SettingsPage.svelte'

  atomState.popUpMenu = (items, x, y) => window.playhouse.popUpMenu(items, x, y)
  onDestroy(() => { atomState.popUpMenu = undefined })

  // Reading the settings also gives the system's own drawing (the window's material, menus) the theme.
  const refresh = () => void window.playhouse.settings().then(settings => applyTheme(settings.appearance), () => {})
  onMount(() => {
    refresh()
    return window.playhouse.onChange(refresh)
  })
</script>

<SettingsPage windowed {refresh} />

<style>
  /* Every window loads the same stylesheet; only this one's page lets its material through. */
  :global(body:has(> [data-testid='workspace-settings-page'])) { background: transparent; }
</style>

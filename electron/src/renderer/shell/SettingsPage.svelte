<!--
  The Settings page's frame, as the Linux app presents Settings (atomPage over the board, sliding
  in from the trailing edge): a header with Back, which Escape presses, and the Settings title.
  The window opens it from Settings… in the macOS menu bar (Command-comma) or the Linux title
  bar's Settings button (Control-comma). The workspace settings themselves belong to the
  settings port.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { phFly } from '../design/motion'
  import { hint, useAppShortcut } from './shortcuts'

  let { close }: { close: () => void } = $props()
  let back: HTMLButtonElement | undefined = $state()
  useAppShortcut('cancel', () => true, () => close())
  onMount(() => back?.focus())
</script>

<section class="page" data-testid="workspace-settings-page" aria-label="Settings" transition:phFly={{ x: 120 }}>
  <header>
    <button type="button" class="back" bind:this={back} data-testid="close-workspace-settings" aria-label="Back"
      title={hint('Back to the board', 'cancel')} onclick={close}>
      <PHIcon name="chevron.left" size={13} />
    </button>
    <h1>Settings</h1>
  </header>
</section>

<style>
  .page {
    position: absolute; inset: 0; z-index: 6; display: flex; flex-direction: column; background: var(--ph-color-window);
    box-shadow: 0 0 16px rgb(0 0 0 / 0.25);
  }
  header { display: flex; align-items: center; gap: 8px; padding: 8px 16px; box-shadow: 0 1px 0 var(--ph-color-separator); }
  h1 { margin: 0; font: 700 13px var(--ph-font-system); color: var(--ph-color-primary); }
  .back {
    display: inline-flex; align-items: center; justify-content: center; width: 28px; height: 28px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-primary); cursor: default;
  }
  .back:hover { background: var(--ph-hover-fill); }
  .back:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>

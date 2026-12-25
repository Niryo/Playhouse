<!--
  An alert or confirmation over the window, as SwiftUI's .alert and .confirmationDialog draw on
  macOS: a small sheet with the app icon, a bold title, the message and its buttons (the cancel
  button last, a destructive one red). It takes the keyboard: Return presses the default button
  and Escape the cancel one. `buttons` is never empty; choosing one closes the alert first.
-->
<script lang="ts" module>
  export type AlertButton = { title: string; role?: 'cancel' | 'destructive' | 'default'; testID?: string; help?: string; action?: () => void }
  export type AlertModel = { title: string; message?: string; buttons: AlertButton[] }
</script>

<script lang="ts">
  import { AlertDialog } from 'bits-ui'
  import { assets } from '../design/assets'

  let { alert, close }: { alert: AlertModel; close: () => void } = $props()
  const icon = assets.get('PlayhouseLogo')
  const cancel = $derived(alert.buttons.find(button => button.role === 'cancel'))
  const ordered = $derived([...alert.buttons.filter(button => button.role !== 'cancel'), ...(cancel ? [cancel] : [])])
  const primary = $derived(ordered.find(button => button.role !== 'cancel') ?? ordered[0])

  function choose(button: AlertButton) {
    close()
    button.action?.()
  }
</script>

<AlertDialog.Root open onOpenChange={open => { if (!open) choose(cancel ?? primary) }}>
  <AlertDialog.Portal>
    <AlertDialog.Overlay class="ph-alert-backdrop" />
    <AlertDialog.Content class="ph-alert" aria-label={alert.title} interactOutsideBehavior="ignore"
      onkeydown={event => { if (event.key === 'Enter' && !event.isComposing) { event.preventDefault(); choose(primary) } }}>
      <img class="ph-alert-icon" src={icon} alt="" width="64" height="64" draggable="false">
      <AlertDialog.Title class="ph-alert-title">{alert.title}</AlertDialog.Title>
      {#if alert.message}<AlertDialog.Description class="ph-alert-message">{alert.message}</AlertDialog.Description>{/if}
      <div class="ph-alert-buttons">
        {#each ordered as button (button.title)}
          <button type="button" class="ph-alert-button" class:primary={button === primary} class:destructive={button.role === 'destructive'}
            data-testid={button.testID} title={button.help ?? button.title} onclick={() => choose(button)}>{button.title}</button>
        {/each}
      </div>
    </AlertDialog.Content>
  </AlertDialog.Portal>
</AlertDialog.Root>

<style>
  :global(.ph-alert-backdrop) { position: fixed; inset: 0; z-index: 950; background: var(--ph-modal-backdrop); }
  :global(.ph-alert) {
    position: fixed; left: 50%; top: 50%; z-index: 951; translate: -50% -50%; box-sizing: border-box; width: 260px;
    display: flex; flex-direction: column; align-items: center; gap: 10px; padding: 20px 16px 16px; border-radius: 14px;
    background: var(--ph-menu-fill); backdrop-filter: blur(30px) saturate(1.8); -webkit-backdrop-filter: blur(30px) saturate(1.8);
    box-shadow: 0 0 0 0.5px light-dark(rgb(0 0 0 / 0.22), rgb(255 255 255 / 0.16)), 0 16px 48px rgb(0 0 0 / 0.3);
    color: var(--ph-color-primary); text-align: center; outline: none; user-select: none; -webkit-user-select: none;
    animation: ph-alert-in var(--ph-duration-base) var(--ph-ease-out);
  }
  @keyframes -global-ph-alert-in { from { opacity: 0; transform: scale(1.04); } }
  :global(.ph-alert-icon) { width: 64px; height: 64px; object-fit: contain; }
  :global(.ph-alert-title) { margin: 0; font: 700 13px var(--ph-font-system); line-height: 16px; overflow-wrap: anywhere; }
  :global(.ph-alert-message) {
    margin: 0; font: 11px var(--ph-font-system); line-height: 14px; white-space: pre-wrap; overflow-wrap: anywhere;
    max-height: 40vh; overflow: auto; user-select: text; -webkit-user-select: text;
  }
  :global(.ph-alert-buttons) { align-self: stretch; display: flex; flex-direction: column; gap: 8px; margin-top: 6px; }
  :global(.ph-alert-button) {
    height: 28px; border: none; border-radius: 7px; background: var(--ph-control-fill); color: var(--ph-control-label);
    font: 13px var(--ph-font-system); cursor: default;
  }
  :global(.ph-alert-button:hover) { background: var(--ph-control-fill-hover); }
  :global(.ph-alert-button.primary) { background: var(--ph-control-accent); color: var(--ph-color-on-accent); }
  :global(.ph-alert-button.destructive) { background: var(--ph-control-fill); color: var(--ph-control-red); }
  :global(.ph-alert-button.primary.destructive) { background: var(--ph-control-red); color: var(--ph-color-on-accent); }
  :global(.ph-alert-button:focus-visible) { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>

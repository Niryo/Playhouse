<script lang="ts" module>
  export type AlertButton = { title: string; role?: 'cancel' | 'destructive' | 'default'; testID?: string; help?: string; action?: () => void }
  export type AlertModel = { title: string; message?: string; buttons: AlertButton[] }
</script>

<script lang="ts">
  import { AlertDialog } from 'bits-ui'
  import { untrack } from 'svelte'

  let { alert, close, surfaceID }: { surfaceID?: string; alert: AlertModel; close: () => void } = $props()
  // Keep the presenting popover as the modal boundary even after focus moves.
  const owner = untrack(() => surfaceID
    ? document.querySelector(`[data-testid="${CSS.escape(surfaceID)}"]`)?.closest<HTMLElement>('.ph-popover')
    : undefined)
  let safe = $state<HTMLButtonElement>()
  const cancel = $derived(alert.buttons.find(button => button.role === 'cancel'))
  const ordered = $derived([...alert.buttons.filter(button => button.role !== 'cancel'), ...(cancel ? [cancel] : [])])
  const primary = $derived(ordered.find(button => button.role === 'default') ?? cancel ?? ordered[0])

  function registerSafe(node: HTMLButtonElement, selected: boolean) {
    if (selected) safe = node
  }

  function choose(button: AlertButton) {
    close()
    button.action?.()
  }
</script>

<AlertDialog.Root open onOpenChange={open => { if (!open) choose(cancel ?? primary) }}>
  <AlertDialog.Portal to={owner ?? document.body}>
    <AlertDialog.Overlay class="ph-alert-backdrop" />
    <AlertDialog.Content onOpenAutoFocus={event => { event.preventDefault(); safe?.focus() }} class="ph-alert" aria-label={alert.title} interactOutsideBehavior="ignore"
      onkeydown={event => { if (event.key === 'Enter' && !event.isComposing) { event.preventDefault(); if (primary !== cancel || ordered.length === 1) choose(primary) } }}>

      <AlertDialog.Title class="ph-alert-title">{alert.title}</AlertDialog.Title>
      {#if alert.message}<AlertDialog.Description class="ph-alert-message">{alert.message}</AlertDialog.Description>{/if}
      <div class="ph-alert-buttons">
        {#each ordered as button (button.title)}
          <button type="button" class="ph-alert-button" use:registerSafe={button === (cancel ?? primary)} class:primary={button === primary && button !== cancel} class:destructive={button.role === 'destructive'}
            data-testid={button.testID} title={button.help ?? button.title} onclick={() => choose(button)}>{button.title}</button>
        {/each}
      </div>
    </AlertDialog.Content>
  </AlertDialog.Portal>
</AlertDialog.Root>

<style>
  :global(.ph-alert-backdrop) { position: fixed; inset: 0; z-index: 2147483200; background: var(--ph-sheet-backdrop); }
  :global(.ph-alert) {
    position: fixed; left: 50%; top: 50%; z-index: 2147483201; translate: -50% -50%; box-sizing: border-box; width: 260px;
    display: flex; flex-direction: column; gap: 10px; padding: 20px 16px 16px; border-radius: 26px;
    background: light-dark(#f5f5f6, #1b1c1d); backdrop-filter: blur(30px) saturate(1.8); -webkit-backdrop-filter: blur(30px) saturate(1.8);
    box-shadow: inset 0 0 0 1px light-dark(#0003, #fff4), 0 0 0 1px #000a, 0 16px 48px rgb(0 0 0 / 0.3);
    color: var(--ph-color-primary); text-align: start; outline: none; user-select: none; -webkit-user-select: none;
    animation: ph-alert-in var(--ph-duration-base) var(--ph-ease-out);
  }
  @keyframes -global-ph-alert-in { from { opacity: 0; transform: scale(1.04); } }
  :global(.ph-popover .ph-alert), :global(.ph-popover .ph-alert-backdrop) { position: absolute; }
  :global(.ph-popover .ph-alert-backdrop) { border-radius: inherit; }
  :global(.ph-alert-title), :global(.ph-alert-message) { padding-inline: 6px; }
  :global(.ph-alert-title) { margin: 0; font: 700 13px var(--ph-font-system); line-height: 16px; overflow-wrap: anywhere; }
  :global(.ph-alert-message) {
    margin: 0; font: 13px var(--ph-font-system); line-height: 16px; white-space: pre-wrap; overflow-wrap: anywhere;
    max-height: 40vh; overflow: auto; user-select: text; -webkit-user-select: text;
  }
  :global(.ph-alert-buttons) { align-self: stretch; display: flex; flex-direction: column; gap: 6px; margin-top: 6px; }
  :global(.ph-alert-button) {
    height: 28px; border: none; border-radius: 20px; background: var(--ph-control-fill); color: var(--ph-color-primary);
    font: 13px var(--ph-font-system); cursor: default;
  }
  :global(.ph-popover .ph-alert-buttons) { flex-direction: row-reverse; gap: 8px; }
  :global(.ph-popover .ph-alert-button) { flex: 1; }
  :global(.ph-alert-button:hover) { background: var(--ph-control-fill-hover); }
  :global(.ph-alert-button.primary) { background: var(--ph-control-accent); color: var(--ph-color-on-accent); }
  :global(.ph-alert-button.destructive) { background: color-mix(in srgb, var(--ph-control-red) 24%, transparent); color: var(--ph-control-red); }
  :global(.ph-alert-button.primary.destructive) { background: var(--ph-control-red); color: var(--ph-color-on-accent); }
  :global(.ph-alert-button:focus) { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>

<!--
  The Skills, Rules & MCP page's frame (TaskConversationComposerView's modal card): a 403-point
  card over a backdrop that blocks the conversation, at most 760 points tall and inset from the
  view's edges, with a Close button that Escape presses (its cancel shortcut). Focus moves into
  the card and the conversation behind it is inert. The page's tabs and gallery belong to the
  skills port.
-->
<script lang="ts">
  import { onMount } from 'svelte'
  import PHIcon from '../design/PHIcon.svelte'
  import { phFade } from '../design/motion'
  import { hint, useAppShortcut } from './shortcuts'

  let { close }: { close: () => void } = $props()
  let card: HTMLElement | undefined = $state()
  useAppShortcut('cancel', () => true, () => close())
  onMount(() => {
    // The conversation behind the card takes no input while it shows.
    const siblings = [...(card?.parentElement?.parentElement?.children ?? [])].filter(element => !element.contains(card!))
    for (const element of siblings) element.setAttribute('inert', '')
    card?.focus()
    return () => { for (const element of siblings) element.removeAttribute('inert') }
  })
</script>

<div class="backdrop" in:phFade>
  <div class="card" bind:this={card} role="dialog" aria-modal="true" aria-label="Skills, Rules & MCP" tabindex="-1" data-testid="skills-page">
    <div class="heading">
      <h2>Skills, Rules &amp; MCP</h2>
      <button type="button" class="close" data-testid="skills-back-button" aria-label="Close" title={hint('Close', 'cancel')} onclick={close}>
        <PHIcon name="xmark" size={11} />
      </button>
    </div>
  </div>
</div>

<style>
  .backdrop {
    position: absolute; inset: 0; z-index: 5; display: flex; align-items: center; justify-content: center;
    background: rgb(0 0 0 / 0.28);
  }
  .card {
    box-sizing: border-box; width: min(403px, calc(100% - 48px)); height: min(760px, calc(100% - 64px)); padding: 16px;
    border-radius: 14px; background: var(--ph-color-window); box-shadow: 0 14px 28px rgb(0 0 0 / 0.3); outline: none;
  }
  .heading { display: flex; align-items: center; gap: 8px; }
  h2 { flex: 1 1 auto; margin: 0; font: 600 15px var(--ph-font-system); color: var(--ph-color-primary); }
  .close {
    display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; border: none; border-radius: 6px;
    background: var(--ph-control-fill); color: var(--ph-color-primary); cursor: default;
  }
  .close:hover { background: var(--ph-control-fill-hover); }
  .close:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>

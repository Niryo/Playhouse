<!--
  The header the app draws over the native chat beside a plugin page (PluginPageChatHeader): the
  title, "← Main chat" and Expand for a task's chat, and the button that hides the pane.
-->
<script lang="ts">
  import PHIcon from '../design/PHIcon.svelte'

  let { taskTitle, showMainChat, expand, close }: {
    /** The task's live title; undefined for the main chat. */
    taskTitle: string | undefined
    showMainChat: () => void; expand: () => void; close: () => void
  } = $props()
</script>

<header class="page-chat-header">
  {#if taskTitle !== undefined}
    <button type="button" class="text" data-testid="plugin-page-chat-main" aria-label="Main chat" title="Return to the main chat" onclick={showMainChat}>← Main chat</button>
  {/if}
  <h2 data-testid="plugin-page-chat-title" title={taskTitle ?? 'Main chat'}>{taskTitle ?? 'Main chat'}</h2>
  {#if taskTitle !== undefined}
    <button type="button" class="text" data-testid="plugin-page-chat-expand" aria-label="Expand" title="Open the full task" onclick={expand}>Expand</button>
  {/if}
  <button type="button" class="close" data-testid="plugin-page-chat-close" aria-label="Close chat" title="Hide the chat" onclick={close}>
    <PHIcon name="xmark" size={11} />
  </button>
</header>

<style>
  .page-chat-header {
    display: flex; align-items: center; gap: 10px; flex-shrink: 0; padding: 9px 14px;
    box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  h2 {
    flex: 1 1 auto; min-width: 0; margin: 0; font: 600 13px var(--ph-font-system); color: var(--ph-color-primary);
    white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
  }
  button { flex-shrink: 0; border: none; border-radius: 6px; color: var(--ph-control-label); cursor: default; }
  .text { padding: 4px 10px; background: var(--ph-control-fill); font: 12px var(--ph-font-system); }
  .text:hover { background: var(--ph-control-fill-hover); }
  .close { display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; background: none; }
  .close:hover { background: var(--ph-hover-fill); }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>

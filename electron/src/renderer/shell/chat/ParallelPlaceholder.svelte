<!--
  ParallelChatPlaceholderRow: where a parallel page's answer returns into the chat once its bubble
  closes, a dashed capsule naming its question between two rules.
-->
<script lang="ts">
  import PHIcon from '../../design/PHIcon.svelte'
  import type { ChatBubble } from '../../../api'

  let { bubble }: { bubble: ChatBubble } = $props()
</script>

<div class="placeholder" data-testid="parallel-chat-placeholder" data-accessibility-value={bubble.id} role="group" aria-label={bubble.prompt}>
  <span class="rule"></span>
  <span class="capsule"><PHIcon name="square.on.square" size={10} /><span data-testid="parallel-chat-placeholder-prompt">{bubble.prompt}</span></span>
  <span class="rule"></span>
</div>

<style>
  .placeholder { display: flex; align-items: center; gap: 10px; padding: 4px 0; }
  .rule { flex: 1 1 0; height: 1px; background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent); }
  .capsule {
    display: inline-flex; align-items: center; gap: 5px; max-width: 70%; padding: 3px 9px; border-radius: 10px;
    border: 1px dashed color-mix(in srgb, var(--ph-color-secondary) 35%, transparent);
    font-size: 11px; font-weight: 500; color: var(--ph-color-secondary);
  }
  .capsule span { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
</style>

<!--
  A "Recalling <page title>" line for a standalone chat page the agent loaded into its context with
  `chat page read` (ChatPageRecallRow). The title comes from the page archive, not the agent: the
  labels the chat already read, else the page itself.
-->
<script lang="ts">
  import PHIcon from '../design/PHIcon.svelte'
  import type { ConversationActivity } from '../../api'
  import { getChatPages } from '../shell/chat/pages.svelte'
  import { recalledChatPageID } from './timeline'

  let { activity }: { activity: ConversationActivity } = $props()
  const pages = getChatPages()
  const pageID = $derived(recalledChatPageID(activity))
  let read = $state<{ id: string; title?: string } | undefined>()
  const title = $derived(pageID ? pages?.labels.find(page => page.id === pageID)?.title ?? (read?.id === pageID ? read.title : undefined) : undefined)
  const label = $derived(`Recalling ${title ?? 'an earlier page'}`)

  $effect(() => {
    const id = pageID
    if (!id || pages?.labels.some(page => page.id === id) || read?.id === id) return
    let current = true
    void window.playhouse.chatPage(id).then(page => { if (current) read = { id, title: page?.title } })
    return () => { current = false }
  })
</script>

<div class="recall" data-testid={`conversation-chat-page-recall-${activity.id}`} role="group" aria-label={label}>
  <PHIcon name="clock.arrow.circlepath" size={12} color="var(--ph-color-secondary)" />
  <span>{label}</span>
</div>

<style>
  .recall { display: flex; align-items: center; gap: 8px; padding: 2px 0; min-width: 0; color: var(--ph-color-secondary); font-size: 14px; }
  span { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
</style>

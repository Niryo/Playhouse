<!--
  The native chat's room beside a plugin page (PluginPageSplit): dragging the edge between them
  changes both widths. The width is saved when the drag ends, for the main chat and every task's.
-->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import AtomNode from '../atoms/AtomNode.svelte'
  import DispatchScope from '../atoms/DispatchScope.svelte'
  import { TreeBuilder } from './board/model'
  import { pageChatLayout, savedWidth, saveWidth } from './savedLayout'

  let { available, children }: { available: number; children: Snippet } = $props()
  let saved = $state(savedWidth(pageChatLayout.widthKey))
  let dragged = $state<number>()
  let resizeStart: number | undefined
  const width = $derived(pageChatLayout.shownWidth(dragged ?? saved, available))
  const handle = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = b.keyed('plugin-page-chat-resize-handle', 'ResizeHandle', {
      testID: 'plugin-page-chat-resize-handle', label: 'Resize chat', value: `${width} points`, width: 9, fillHeight: true
    }, [], (event, value) => {
      if (event === 'onDrag') {
        resizeStart ??= width
        dragged = pageChatLayout.shownWidth(resizeStart - Number(value ?? 0), available)
      } else if (event === 'onDragEnd') {
        if (dragged !== undefined) { saved = dragged; saveWidth(pageChatLayout.widthKey, dragged) }
        resizeStart = undefined
        dragged = undefined
      }
    }, ['onDrag', 'onDragEnd'])
    return { tree, builder: b }
  })
</script>

<div class="page-chat" data-testid="plugin-page-chat" style:width="{width}px">
  {@render children()}
  <!-- Over the chat's leading edge only: the page's scroller runs along the other side. -->
  <div class="handle">
    <DispatchScope dispatch={(node, event, value) => handle.builder.dispatch(node, event, value)}><AtomNode node={handle.tree} /></DispatchScope>
  </div>
</div>

<style>
  .page-chat { position: relative; display: flex; flex-direction: column; flex: 0 0 auto; align-self: stretch; min-height: 0; min-width: 0; }
  .handle { position: absolute; top: 0; bottom: 0; left: 0; width: 9px; display: flex; z-index: 3; }
  .handle > :global(*) { flex: 1 1 auto; }
</style>

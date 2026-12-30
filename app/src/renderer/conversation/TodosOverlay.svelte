<!--
  The task agent's todos (TaskTodosOverlay): a bare list floating at the transcript's leading edge,
  centered on its height and outside its scroll view, so the plan stays in sight while the reader
  scrolls. The button above it folds it into a small "done/total" control, and its trailing edge
  drags its width. Only those take the pointer (and a list too tall for the transcript, which
  scrolls itself), so the empty space above and below the list still scrolls the transcript. A task
  with no todos shows nothing.
-->
<script lang="ts">
  import type { TaskTodo } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch } from '../atoms/common'
  import { todosCollapseTree, todosExpandTree, todosLeading, todosResizeTree, todosTree } from './todos'
  import type { TodosLayout } from './todosLayout.svelte'

  let { todos, layout, transcriptWidth }: { todos: TaskTodo[]; layout: TodosLayout; transcriptWidth: number } = $props()
  const width = $derived(layout.width(transcriptWidth))
  const tree = $derived(todos.length ? todosTree(todos, width) : undefined)
  const collapse = todosCollapseTree(() => layout.setCollapsed(true))
  const expand = $derived(todosExpandTree(todos, () => layout.setCollapsed(false)))
  const handle = $derived(todosResizeTree(width, translation => layout.drag(translation, transcriptWidth), () => layout.endDrag()))
  setDispatch((node, event, value) => {
    for (const part of [collapse, expand, handle]) if (part.tree.id === node.id && part.tree.type === node.type) part.builder.dispatch(node, event, value)
  })
  let viewportHeight = $state(0)
  let listHeight = $state(0)
</script>

{#if tree && layout.collapsed}
  <div class="folded" style:left="{todosLeading}px"><AtomNode node={expand.tree} /></div>
{:else if tree}
  <div class="todos" style:left="{todosLeading}px">
    <div class="control"><AtomNode node={collapse.tree} /></div>
    <div class="row">
      <div class="viewport" class:tall={listHeight > viewportHeight + 1} bind:clientHeight={viewportHeight}>
        <div bind:clientHeight={listHeight}><AtomNode node={tree} /></div>
      </div>
      <div class="handle"><AtomNode node={handle.tree} /></div>
    </div>
    <!-- Balances the button, which keeps the list centered. -->
    <div class="control"></div>
  </div>
{/if}

<style>
  .todos { position: absolute; top: 0; bottom: 0; z-index: 1; display: flex; flex-direction: column; gap: 6px; justify-content: center; align-items: flex-start; pointer-events: none; }
  /* In the room the transcript leaves below its last message, so it covers no text there. */
  .folded { position: absolute; bottom: 2px; z-index: 1; display: flex; }
  .control { height: 20px; flex-shrink: 0; display: flex; }
  .control > :global(*) { pointer-events: auto; }
  .row { display: flex; min-height: 0; }
  .viewport { min-height: 0; overflow: hidden; }
  .viewport.tall { overflow-y: auto; pointer-events: auto; scrollbar-width: none; }
  .handle { width: 10px; display: flex; pointer-events: auto; }
  .handle > :global(*) { flex: 1 1 auto; }
</style>

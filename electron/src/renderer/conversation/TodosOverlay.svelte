<!--
  The task agent's todos (TaskTodosOverlay): a bare list floating at the transcript's leading edge,
  centered on its height and outside its scroll view, so the plan stays in sight while the reader
  scrolls. Nothing in its column takes the pointer, so the empty space above and below the list
  still scrolls the transcript. A task with no todos shows nothing.
-->
<script lang="ts">
  import type { TaskTodo } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { todosLeading, todosTree } from './todos'

  let { todos }: { todos: TaskTodo[] } = $props()
  const tree = $derived(todos.length ? todosTree(todos) : undefined)
</script>

{#if tree}
  <div class="todos" style:left="{todosLeading}px"><AtomNode node={tree} /></div>
{/if}

<style>
  .todos { position: absolute; top: 0; bottom: 0; z-index: 1; display: flex; align-items: center; pointer-events: none; }
</style>

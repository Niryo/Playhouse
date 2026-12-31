<script lang="ts">
  import { fly } from 'svelte/transition'
  import type { TaskTodo } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { todosLeading, todosTree } from './todos'

  let { todos, width }: { todos: TaskTodo[]; width: number } = $props()
  let viewportHeight = $state(0)
  let listHeight = $state(0)
</script>

<div class="todos">
  {#if width}
    <div class="viewport" class:tall={listHeight > viewportHeight + 1} bind:clientHeight={viewportHeight}
      style:margin-left="{todosLeading}px" transition:fly={{ x: '-110%', duration: 180 }}>
      <div bind:clientHeight={listHeight}><AtomNode node={todosTree(todos, width)} /></div>
    </div>
  {/if}
</div>

<style>
  /* Clip the slide at the history edge. Wheel events outside a tall list reach the transcript. */
  .todos { position: absolute; inset: 0; overflow: clip; z-index: 1; display: flex; align-items: center; pointer-events: none; }
  .viewport { max-height: 100%; overflow: hidden; }
  .viewport.tall { overflow-y: auto; pointer-events: auto; scrollbar-width: none; }
</style>

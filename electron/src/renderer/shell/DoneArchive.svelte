<!--
  The Done archive (DoneArchiveView): a 340-point side panel sliding in from the board's trailing
  edge over the columns, titled Done tasks, listing completed tasks; opening one opens its
  conversation and closes the archive. Escape or its close button closes it. Search, paging and
  pull request links belong to the board port.
-->
<script lang="ts">
  import type { Task } from '../../api'
  import PHIcon from '../design/PHIcon.svelte'
  import { phFly } from '../design/motion'
  import type { Navigation } from './navigation.svelte'
  import { useAppShortcut } from './shortcuts'

  let { nav, tasks }: { nav: Navigation; tasks: Task[] } = $props()
  useAppShortcut('cancel', () => !nav.boardCovered, () => { nav.archiveShown = false })
</script>

<aside class="panel" data-testid="done-archive-panel" aria-label="Done tasks" transition:phFly={{ x: 340 }}>
  <div class="heading">
    <h2 data-testid="done-archive-title">Done tasks</h2>
    <button type="button" class="close" data-testid="close-done-archive-button" aria-label="Close done tasks" title="Close done tasks"
      onclick={() => { nav.archiveShown = false }}>
      <PHIcon name="xmark" size={11} />
    </button>
  </div>
  {#if tasks.length === 0}
    <p class="empty" data-testid="done-archive-empty-state">No completed tasks</p>
  {:else}
    <div class="list" data-testid="done-archive-list">
      {#each tasks as task (task.id)}
        <button type="button" class="row" data-testid={'done-archive-task-' + task.id} title={'Open task: ' + task.title}
          onclick={() => nav.openTask(task.id)}>
          <PHIcon name="checkmark.circle.fill" size={14} color="var(--ph-color-green)" />{task.title}
        </button>
      {/each}
    </div>
  {/if}
</aside>

<style>
  .panel {
    position: absolute; top: 0; right: 0; bottom: 0; z-index: 4; box-sizing: border-box; width: 340px; display: flex; flex-direction: column;
    background: var(--ph-color-window);
    box-shadow: -1px 0 0 light-dark(rgb(0 0 0 / 0.1), rgb(255 255 255 / 0.1)), -8px 0 32px rgb(0 0 0 / 0.16);
  }
  .heading { display: flex; align-items: center; gap: 8px; padding: 14px 16px; box-shadow: 0 1px 0 var(--ph-color-separator); }
  h2 { flex: 1 1 auto; margin: 0; font: 600 14px var(--ph-font-system); color: var(--ph-color-primary); }
  .close {
    display: inline-flex; align-items: center; justify-content: center; width: 24px; height: 24px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-secondary); cursor: default;
  }
  .close:hover { background: var(--ph-hover-fill); }
  .empty { margin: auto; font-size: 12px; color: var(--ph-color-secondary); }
  .list { display: flex; flex-direction: column; gap: 2px; padding: 10px 8px; overflow: auto; }
  .row {
    display: flex; align-items: center; gap: 10px; padding: 8px; border: none; border-radius: 8px; background: none;
    color: var(--ph-color-primary); font: 600 12px var(--ph-font-system); text-align: left; overflow-wrap: anywhere; cursor: default;
  }
  .row:hover { background: var(--ph-hover-fill); }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>

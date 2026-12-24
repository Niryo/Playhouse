<!--
  The board's chrome (KanbanBoardView): the header with the theater logo, the title and the
  Done archive and New Task buttons over a hairline; the fixed 216-point Kanban sidebar with the
  Chat and Scheduled Tasks entries; and the columns, which start 22 points below the header,
  center across a board wider than they are and start 30 points past the sidebar's rule in a
  narrower one, scrolling on both axes while the sidebar stays put. The standalone chat overlays
  the board beside the sidebar and the Done archive slides in from the trailing edge. Kept
  mounted behind a conversation; `covered` turns its shortcuts off.
-->
<script lang="ts">
  import type { Task } from '../../api'
  import { assets } from '../design/assets'
  import PHIcon from '../design/PHIcon.svelte'
  import ChatPanel from './ChatPanel.svelte'
  import DoneArchive from './DoneArchive.svelte'
  import type { Navigation } from './navigation.svelte'
  import { AppShortcut, hint, useAppShortcut } from './shortcuts'

  let { nav, tasks, connection, creating, newTask }:
    { nav: Navigation; tasks: Task[] | undefined; connection: string; creating: boolean; newTask: () => void } = $props()

  const shown = () => !nav.boardCovered
  useAppShortcut(AppShortcut.newTask, () => shown() && !creating, () => newTask())
  useAppShortcut(AppShortcut.chat, shown, () => { nav.chatShown = !nav.chatShown })
  useAppShortcut(AppShortcut.doneArchive, shown, () => { nav.archiveShown = !nav.archiveShown })

  /** Blocked stacks above Backlog and Waiting Response above In Progress, each only while it has tasks. */
  const columns = [['Blocked', 'Backlog'], ['Waiting Response', 'In Progress'], ['Review']]
  const tasksIn = (status: string) => tasks?.filter(task => task.status === status) ?? []
  const testID = (status: string) => 'column-' + status.toLowerCase().replaceAll(' ', '-')
  const dots: Record<string, string> = {
    Blocked: 'var(--ph-color-red)', Backlog: 'var(--ph-color-gray)', 'Waiting Response': 'var(--ph-color-purple)',
    'In Progress': 'var(--ph-color-orange)', Review: 'var(--ph-color-blue)'
  }
  const logo = assets.get('PlayhouseLogo')
</script>

<div class="board">
  <header class="header">
   <div class="header-row" role="group" aria-label="Kanban header" data-testid="kanban-header">
    <div class="branding">
      <img class="logo" src={logo} alt="Playhouse logo" width="50" height="50" draggable="false">
      <div class="names">
        <strong data-testid="board-title">Playhouse</strong>
        <small>Let the show begin.</small>
      </div>
    </div>
    <span class="connection" role="status">{connection}</span>
    <div class="actions">
    <button type="button" class="archive-button" data-testid="done-archive-button" aria-label="Done tasks"
      aria-pressed={nav.archiveShown} title={hint('Browse completed tasks', AppShortcut.doneArchive)}
      onclick={() => { nav.archiveShown = !nav.archiveShown }}>
      <PHIcon name="archivebox" size={14} />
    </button>
    <button type="button" class="new-task" data-testid="new-task-button" disabled={creating}
      title={hint('Create a new task', AppShortcut.newTask)} onclick={newTask}>
      <PHIcon name="plus" size={13} />New Task
    </button>
    </div>
   </div>
  </header>
  <div class="body">
    <nav class="sidebar" aria-label="Kanban sidebar" data-testid="kanban-sidebar">
      <div class="entries">
        <button type="button" class="entry" class:selected={nav.chatShown} data-testid="chat-sidebar-button" aria-label="Chat"
          aria-pressed={nav.chatShown} data-accessibility-value={nav.chatShown ? 'Shown' : 'Hidden'}
          title={hint(nav.chatShown ? 'Hide the standalone chat' : 'Open the standalone chat', AppShortcut.chat)}
          onclick={() => { nav.chatShown = !nav.chatShown }}>
          <PHIcon name="bubble.left.and.bubble.right" size={12} />Chat
        </button>
        <button type="button" class="entry" data-testid="plugin-entry-scheduled-tasks" aria-label="Scheduled Tasks" title="Scheduled Tasks">
          <PHIcon name="clock" size={12} />Scheduled Tasks
        </button>
      </div>
    </nav>
    <div class="columns-scroll" data-testid="board-columns-scroll-view">
      <div class="columns">
        <span class="leading"></span>
        {#each columns as stack (stack[0])}
          {@const visible = stack.filter((status, index) => index === stack.length - 1 || tasksIn(status).length > 0)}
          <div class="stack">
            {#each visible as status (status)}
              {@const list = tasksIn(status)}
              <section class="column" class:stacked={visible.length > 1} data-testid={testID(status)} aria-label={status}>
                <h2><i style:background={dots[status]}></i>{status}<span>{list.length}</span></h2>
                {#each list as task (task.id)}
                  <button type="button" class="card" data-testid={'task-card-' + task.id} aria-label={task.title}
                    {...{ 'aria-description': 'Open task' }} onclick={() => nav.openTask(task.id)}>
                    <span data-testid={'task-title-' + task.id}>{task.title}</span>
                  </button>
                {/each}
              </section>
            {/each}
          </div>
        {/each}
        <span class="trailing"></span>
      </div>
    </div>
    {#if nav.chatShown}<ChatPanel {nav} />{/if}
  </div>
  {#if nav.archiveShown && !nav.boardCovered}<DoneArchive {nav} tasks={tasksIn('Done')} />{/if}
</div>

<style>
  .board { position: absolute; inset: 0; display: flex; flex-direction: column; background: var(--ph-color-window); }
  .header-row { display: flex; align-items: center; gap: 24px; }
  .actions { display: flex; align-items: center; gap: 14px; }
  .header {
    flex-shrink: 0; padding: 24px 30px 21px;
    box-shadow: 0 1px 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); position: relative; z-index: 1;
  }
  .branding { display: flex; align-items: center; gap: 14px; flex: 1 1 auto; min-width: 0; }
  .logo { width: 50px; height: 50px; object-fit: contain; flex-shrink: 0; }
  .names { display: flex; flex-direction: column; gap: 3px; }
  .names strong { font: 600 21px var(--ph-font-rounded); color: var(--ph-color-primary); line-height: 25px; }
  .names small { font-size: 12.5px; color: var(--ph-color-secondary); }
  /* The connection state sits above the buttons, out of the row, so an empty one takes no room. */
  .connection { position: absolute; top: 6px; right: 30px; font-size: 12px; color: var(--ph-color-secondary); }
  .archive-button, .new-task {
    display: inline-flex; align-items: center; justify-content: center; border: none; cursor: default; font: 600 13px var(--ph-font-system);
  }
  .archive-button { width: 30px; height: 30px; border-radius: 6px; background: var(--ph-control-fill); color: var(--ph-control-label); }
  .archive-button:hover { background: var(--ph-control-fill-hover); }
  .archive-button[aria-pressed='true'] { color: var(--ph-color-theme-accent); }
  .new-task {
    gap: 6px; min-height: 30px; padding: 3px 19px; border-radius: 6px; background: var(--ph-color-theme-accent); color: #ffffff;
  }
  .new-task:hover:not(:disabled) { filter: brightness(1.08); }
  .new-task:disabled { opacity: 0.6; }
  .body { position: relative; display: flex; flex: 1 1 auto; min-height: 0; }
  .sidebar {
    box-sizing: border-box; width: 216px; flex-shrink: 0; padding: 12px; display: flex; flex-direction: column; gap: 12px;
    background: color-mix(in srgb, var(--ph-color-panel) 62%, transparent);
    box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07)); margin-right: 1px;
  }
  .entries { display: flex; flex-direction: column; gap: 6px; }
  .entry {
    display: flex; align-items: center; gap: 8px; padding: 9px 12px; border: none; border-radius: 8px; background: transparent;
    color: var(--ph-color-primary); font: 500 13px var(--ph-font-system); text-align: left; cursor: default;
  }
  .entry:hover { background: var(--ph-hover-fill); }
  .entry.selected { background: color-mix(in srgb, var(--ph-color-accent) 14%, transparent); }
  .columns-scroll { flex: 1 1 auto; min-width: 0; overflow: auto; }
  .columns { display: flex; align-items: flex-start; box-sizing: border-box; min-width: 100%; min-height: 100%; width: max-content; padding: 22px 0 28px; }
  /* SwiftUI's spacers: equal shares of the spare width, at least 30 and 94 points (the Done drawer's gutter). */
  .leading { flex: 1 1 0; min-width: 30px; }
  .trailing { flex: 1 1 0; min-width: 94px; }
  .stack { display: flex; flex-direction: column; gap: 12px; margin-right: 16px; }
  .stack:last-of-type { margin-right: 0; }
  .column {
    box-sizing: border-box; width: 264px; min-height: 480px; padding: 12px; border-radius: 14px;
    background: light-dark(#f1f1f3, #242426); border: 1px solid light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  .column.stacked { min-height: 220px; }
  h2 {
    display: flex; align-items: center; gap: 6px; margin: 0 3px 12px; font-size: 11px; font-weight: 700;
    text-transform: uppercase; letter-spacing: 0.07em; color: var(--ph-color-primary);
  }
  h2 span { margin-left: auto; padding: 2px 6px; border-radius: 30px; background: var(--ph-color-quaternary); color: var(--ph-color-secondary); }
  i { width: 7px; height: 7px; border-radius: 50%; }
  .card {
    display: block; box-sizing: border-box; width: 100%; margin-top: 9px; padding: 14px; border: none; border-radius: 10px;
    background: light-dark(#ffffff, #1e1e1e); color: var(--ph-color-primary); font: 600 13px var(--ph-font-system); line-height: 18px;
    text-align: left; overflow-wrap: anywhere; cursor: default;
  }
  .card:hover { filter: brightness(1.06); }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>

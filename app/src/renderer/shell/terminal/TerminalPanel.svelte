<!--
  TaskTerminalPanel: the terminal that slides in from the right edge of a task's conversation.
  Its header names it (and, for one shell, the folder it runs in) beside Hide; under it the one
  shell, or for a task with several repository worktrees a split of one shell per worktree, the
  first on top, each headed by its repository's name. A shell that exited reports it over its
  pane's bottom with Restart, which starts a new shell there; a launch that failed shows the
  error with Try Again.
-->
<script lang="ts">
  import PHIcon from '../../design/PHIcon.svelte'
  import { attachPane, terminalLayout, type TerminalSessionView } from './session.svelte'

  let { session, close }: { session: TerminalSessionView; close: () => void } = $props()

  const single = $derived(session.panes.length === 1 ? session.panes[0] : undefined)
  /** Each pane's share of the split's height, changed by dragging the dividers between them. */
  let weights = $state<Record<string, number>>({})
  let split = $state<HTMLDivElement>()

  function host(node: HTMLDivElement, args: { id: string; focus: boolean }) {
    const view = session.views.get(args.id)
    return { destroy: view ? attachPane(node, view, args.focus) : () => {} }
  }

  /** Dragging the divider above pane `index` moves height between it and the pane above. */
  function dragDivider(event: PointerEvent, index: number) {
    if (!split || event.button !== 0) return
    event.preventDefault()
    const above = session.panes[index - 1], below = session.panes[index]
    const elements = [...split.querySelectorAll<HTMLElement>(':scope > .pane')]
    const start = event.clientY
    const top = elements[index - 1].getBoundingClientRect().height, bottom = elements[index].getBoundingClientRect().height
    const total = top + bottom
    const weightTotal = (weights[above.id] ?? 1) + (weights[below.id] ?? 1)
    const target = event.currentTarget as HTMLElement
    target.setPointerCapture(event.pointerId)
    const move = (moved: PointerEvent) => {
      const height = Math.min(Math.max(top + moved.clientY - start, terminalLayout.minimumPaneHeight), total - terminalLayout.minimumPaneHeight)
      weights = { ...weights, [above.id]: weightTotal * height / total, [below.id]: weightTotal * (total - height) / total }
    }
    const end = () => {
      target.removeEventListener('pointermove', move)
      target.removeEventListener('pointerup', end)
      target.removeEventListener('pointercancel', end)
    }
    target.addEventListener('pointermove', move)
    target.addEventListener('pointerup', end)
    target.addEventListener('pointercancel', end)
  }
</script>

<section class="panel" data-testid="task-terminal-panel" aria-label="Terminal">
  <div class="header">
    <PHIcon name="terminal" size={11} color="var(--ph-color-secondary)" />
    <span class="title" data-testid="task-terminal-title">Terminal</span>
    {#if single}{@render directory(single.directory)}{/if}
    <span class="grow"></span>
    <button type="button" class="close" data-testid="close-terminal-button" aria-label="Hide terminal" title="Hide the terminal" onclick={close}>
      <PHIcon name="xmark" size={11} />
    </button>
  </div>
  <div class="rule"></div>
  {#if session.error}
    <div class="error" data-testid="task-terminal-error" role="group">
      <PHIcon name="exclamationmark.triangle.fill" size={18} color="var(--ph-color-orange)" />
      <span class="error-title">Couldn't open a terminal</span>
      <span class="error-message" data-testid="task-terminal-error-message">{session.error}</span>
      <button type="button" class="push" data-testid="retry-terminal-button" title="Try opening the terminal again"
        onclick={() => void session.restart()}>Try Again</button>
    </div>
  {:else if single}
    {@render pane(single, false, true)}
  {:else if session.panes.length}
    <div class="split" data-testid="task-terminal-split" bind:this={split}>
      {#each session.panes as item, index (item.id)}
        {#if index > 0}
          <!-- svelte-ignore a11y_no_static_element_interactions -->
          <div class="divider" onpointerdown={event => dragDivider(event, index)}></div>
        {/if}
        <div class="pane-slot" style:flex-grow={weights[item.id] ?? 1}>{@render pane(item, true, index === 0)}</div>
      {/each}
    </div>
  {/if}
</section>

{#snippet directory(path: string)}
  <span class="directory" data-testid="task-terminal-directory" title={path}><bdi>{path}</bdi></span>
{/snippet}

{#snippet pane(item: (typeof session.panes)[number], showsHeader: boolean, focus: boolean)}
  <div class="pane" data-testid="task-terminal-pane" role="group" aria-label={item.name}>
    {#if showsHeader}
      <div class="pane-header">
        <PHIcon name="folder" size={10} color="var(--ph-color-secondary)" />
        <span class="pane-name" data-testid="task-terminal-pane-name">{item.name}</span>
        {@render directory(item.directory)}
      </div>
    {/if}
    <div class="screen">
      {#key item.id}<div class="host" use:host={{ id: item.id, focus }}></div>{/key}
      {#if item.exitStatus}
        <div class="exited">
          <span class="exit-status" data-testid="task-terminal-exit-status">{item.exitStatus}</span>
          <span class="grow"></span>
          <button type="button" class="push" data-testid="restart-terminal-button" title="Start a new shell in this worktree"
            onclick={() => void session.restart(item.id)}>Restart</button>
        </div>
      {/if}
    </div>
  </div>
{/snippet}

<style>
  .panel {
    flex: 1 1 auto; min-width: 0; display: flex; flex-direction: column;
    /* material ultraThin: the window's color, translucent over a blur. */
    background: color-mix(in srgb, var(--ph-color-window) 78%, transparent); backdrop-filter: blur(20px) saturate(1.6);
  }
  .header { display: flex; align-items: center; gap: 8px; padding: 16px 14px 10px; }
  .title { font: 600 13px var(--ph-font-system); color: var(--ph-color-primary); }
  .directory {
    min-width: 0; font-size: 11px; color: var(--ph-color-secondary); white-space: nowrap; overflow: hidden;
    text-overflow: ellipsis; direction: rtl; text-align: left;
  }
  .grow { flex: 1 1 auto; }
  .close {
    display: inline-flex; align-items: center; justify-content: center; width: 24px; height: 24px; border: none; border-radius: 6px;
    background: none; color: var(--ph-color-primary); cursor: default; flex-shrink: 0;
  }
  .close:hover { background: var(--ph-hover-fill); }
  .rule { height: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 7%, transparent); }
  .error { flex: 1 1 auto; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 8px; padding: 16px; text-align: center; }
  .error-title { font-size: 12px; font-weight: 500; color: var(--ph-color-primary); }
  .error-message { font-size: 11px; color: var(--ph-color-secondary); }
  .push {
    font: 11px var(--ph-font-system); padding: 2px 10px; border-radius: 5px; cursor: default; color: var(--ph-color-primary);
    border: none; background: var(--ph-control-fill, light-dark(#fff, #5a5a5a)); box-shadow: 0 0 0 0.5px light-dark(rgb(0 0 0 / 0.2), rgb(255 255 255 / 0.12)), 0 1px 1px rgb(0 0 0 / 0.1);
  }
  .split { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; }
  /* Each pane clips its shell, so a grid not yet fitted to a smaller pane can't cover the next pane's header. */
  .pane-slot { flex: 1 1 0; min-height: 90px; display: flex; flex-direction: column; overflow: hidden; }
  .divider { height: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 12%, transparent); cursor: row-resize; position: relative; }
  .divider::after { content: ''; position: absolute; inset: -4px 0; }
  .pane { flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; overflow: hidden; }
  .pane-header {
    display: flex; align-items: center; gap: 6px; padding: 5px 12px; flex-shrink: 0;
    background: color-mix(in srgb, var(--ph-color-primary) 4%, transparent);
  }
  .pane-name { font-size: 11px; font-weight: 600; color: var(--ph-color-primary); white-space: nowrap; }
  .screen { position: relative; flex: 1 1 auto; min-height: 0; display: flex; overflow: hidden; }
  /* The inset around the grid shares the terminal's background. */
  .host { flex: 1 1 auto; min-width: 0; min-height: 0; box-sizing: border-box; overflow: hidden; padding: 4px 0 0 6px; background: light-dark(rgb(255 255 255 / 0.93), #000); }
  .host :global(.terminal-view) { width: 100%; height: 100%; }
  .host :global(.xterm) { height: 100%; }
  .host :global(.xterm-viewport) { background: transparent !important; }
  .exited {
    position: absolute; left: 0; right: 0; bottom: 0; display: flex; align-items: center; gap: 10px; padding: 8px 12px;
    background: color-mix(in srgb, var(--ph-color-window) 85%, transparent); backdrop-filter: blur(20px);
  }
  .exit-status { font-size: 11px; font-weight: 500; color: var(--ph-color-primary); }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); outline-offset: 0; }
</style>

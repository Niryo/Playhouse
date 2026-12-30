<!--
  A board card (TaskCardView): the task's atom-built card (model.ts cardTree) wired to the board,
  with its epic's tag (outside the epic) and its labels' tags, and its pull request row (the mode
  pill and the pull request controls, pullRequests.ts), which probes the task's pull requests when
  the card appears, when its task or pull requests change and when the app comes to the front.
  An In Progress card's working time ticks only when its text changes. Review, Waiting Response
  and Blocked cards can be dragged; the board learns when their drag starts and ends.
-->
<script lang="ts">
  import { untrack } from 'svelte'
  import type { Task } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setLinkOpener, setParentAxis } from '../../atoms/common'
  import { cardTree, nextWorkingChange, type CardActions } from './model'
  import type { CardTags } from './organize'
  import { hasPluginRow, modePill, pluginRow, probeKey, pullRequestControls, resolveMode } from './pullRequests'
  import { chooseMode, createPullRequests, modes, probe, probeOf, probeState, watchModes } from './pullRequestState.svelte'
  import { openTokenStats } from '../../conversation/tokenStats'
  import { cpuIndicator, tokenIndicator, usage, watchUsage } from '../usage/state.svelte'
  import { setSlots } from '../../atoms/slots'
  import type { CardHandlers } from './cards'
  import PluginSlot from '../../plugins/PluginSlot.svelte'
  import PluginInlineSlot from '../../plugins/PluginInlineSlot.svelte'
  import { entryPlugins, inlinePlugins, pluginActive, pluginRegistry } from '../../plugins/registry.svelte'

  let { task, tags, open, menu, start, dragStarted, dragEnded, alert, plugins: pluginHandlers }: {
    task: Task; tags: CardTags; open: () => void; menu: (id: string) => void; start: () => void
    dragStarted: () => void; dragEnded: () => void; alert: (title: string, message: string) => void
    plugins?: CardHandlers['plugins']
  } = $props()

  watchModes()
  const shared = $derived(probeState(task.id))
  const mode = $derived(modes.pending[task.id] ?? resolveMode(modes.saved, task))
  // A probe answers for the task the card shows by then.
  const current = () => task
  // Only what decides a probe reruns it (PullRequestsPlugin.probeKey), not each refresh of the task.
  const key = $derived(probeKey(task))
  $effect(() => {
    void key
    if (modes.linksEnabled) untrack(() => void probe(task, current, alert))
  })
  $effect(() => {
    // Coming back to the app, not moving between its windows (`.phOnAppActivation` natively).
    return window.playhouse.onAppFocus(() => { if (modes.linksEnabled) void probe(task, current, alert) })
  })

  let hovering = $state(false)
  let now = $state(Date.now())
  // The working time changes once a second for its first minute, then once a minute.
  $effect(() => {
    if (task.status !== 'In Progress') return
    const wait = nextWorkingChange(task, now)
    if (!Number.isFinite(wait)) return
    const timer = setTimeout(() => { now = Date.now() }, wait)
    return () => clearTimeout(timer)
  })

  // The token counter and CPU bar (TaskItemModel.tokens and .cpu) against the settings' ceilings.
  $effect(() => watchUsage())
  const cardUsage = $derived({
    tokens: tokenIndicator(task, usage.tokenUsageColorMax), cpu: cpuIndicator(task, usage.cpu, usage.cpuUsageColorMax)
  })
  const showTokenStats = () => openTokenStats({ id: task.id })
  const actions: CardActions = {
    open: () => open(), menu: id => id === 'stats' ? showTokenStats() : menu(id), start: () => start(),
    hover: inside => { hovering = inside }, showTokenStats
  }
  // PluginSlot mounts each built-in plugin only while it is enabled; the installed task card
  // plugins (and Add Plugin mode's placeholder) show on every card (TaskItemPluginRow).
  const modeShown = $derived(modes.modeEnabled && pluginActive('pull-request-mode'))
  const linksShown = $derived(modes.linksEnabled && pluginActive('pull-requests'))
  const builtIns = $derived(hasPluginRow(task) && (modeShown || linksShown))
  const installed = $derived(!!pluginHandlers && (pluginRegistry.addMode || entryPlugins('taskItem').length + inlinePlugins('taskItem').length > 0))
  const plugins = $derived(builtIns || installed ? (b: Parameters<NonNullable<Parameters<typeof cardTree>[1]['plugins']>>[0]) => {
    const inline = task.offersBacklogStart && !installed
    return pluginRow(b, task, inline,
      modeShown && builtIns ? modePill(b, task, mode, chosen => void chooseMode(task, chosen, alert)) : b.node('Stack', {}, []),
      !linksShown || !builtIns ? b.node('Stack', {}, []) : pullRequestControls(b, task, { states: shared.states, creating: shared.creating, listOpen: shared.listOpen }, {
        create: () => void createPullRequests(task, alert),
        // The merged check moves the task to Done, trusting the merges it shows.
        complete: () => menu('done-merged'),
        toggleList: () => { const state = probeOf(task.id); state.listOpen = !state.listOpen },
        dismissList: () => { probeOf(task.id).listOpen = false }
      }), installed)
  } : undefined)
  const built = $derived(cardTree(task, {
    hovering: hovering && task.offersBacklogStart, now, tags, plugins, pluginsInline: task.offersBacklogStart && plugins !== undefined && !installed,
    usage: cardUsage
  }, actions))
  setParentAxis('v')
  setLinkOpener(url => void window.playhouse.openExternal(url))
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ plugins: cardPlugins })
</script>

{#snippet cardPlugins()}
  {#if pluginHandlers}
    <!-- A card is rebuilt in its new column when its task moves; its plugins keep running and hear the move. -->
    <PluginSlot placement="taskItem" taskID={task.id} actions={pluginHandlers.actions} axis="h"
      open={plugin => pluginHandlers.open(plugin, task)} add={pluginHandlers.add} />
    <div class="installed"><PluginInlineSlot placement="taskItem" taskID={task.id} actions={pluginHandlers.actions} keepAliveScope={task.id} /></div>
  {/if}
{/snippet}

<div class="card-host" role="presentation" ondragstart={dragStarted} ondragend={dragEnded}>
  <AtomNode node={built.tree} />
</div>

<style>
  .card-host { --ph-text-wrap: balance; }
  .card-host { display: flex; flex-direction: column; align-self: stretch; }
  /* Share available width equally until a short tag reaches its intrinsic width. */
  .card-host :global([data-testid^="task-label-tag-"]), .card-host :global([data-testid^="task-epic-tag-"]) {
    flex: 1 1 0; max-width: max-content;
  }
  .installed:empty { display: none; }
  .card-host :global(.stack):has(> .installed) { flex-wrap: wrap; justify-content: flex-end; }
  .installed { flex: 1 1 32px; min-width: 0; overflow-wrap: anywhere; }
  .installed :global(.stack), .installed :global(.frame) { max-width: 100%; box-sizing: border-box; }
  .installed :global(.text) { min-width: 0; overflow-wrap: anywhere; }
  .card-host :global(.ph-pill-row .capsule) { padding-inline: 6px; }
  .card-host :global(.stack:has(> [data-testid^="task-created-time-"]):has(.ph-pill-row) > [data-testid^="task-created-time-"]) { display: none; }
  .card-host :global(.stack:has(> .pill-picker)), .card-host :global(.stack:has(> [data-testid^="task-card-plugins-"])) { flex-shrink: 0; }
  .card-host :global(.stack:has(> .pill-picker) + .stack) { flex-shrink: 0; }
  :global(html[data-platform="darwin"]) .card-host :global([data-testid^="task-title-"] [data-atom="Text"]) {
    -webkit-text-stroke-width: 0;
    translate: 0.5px 0;
  }
  :global(html[data-platform="darwin"]) .card-host :global([data-testid^="task-created-time-"]) { translate: 1px 0; }
</style>

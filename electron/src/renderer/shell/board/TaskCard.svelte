<!--
  A board card (TaskCardView): the task's atom-built card (model.ts cardTree) wired to the board,
  with its epic's tag (outside the epic) and its labels' tags, and its pull request row (the mode
  pill and the pull request controls, pullRequests.ts), which probes the task's pull requests when
  the card appears, when its task or pull requests change and when the window comes to the front.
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

  let { task, tags, open, menu, start, dragStarted, dragEnded, alert }: {
    task: Task; tags: CardTags; open: () => void; menu: (id: string) => void; start: () => void
    dragStarted: () => void; dragEnded: () => void; alert: (title: string, message: string) => void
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
    const focused = () => { if (modes.linksEnabled) void probe(task, current, alert) }
    window.addEventListener('focus', focused)
    return () => window.removeEventListener('focus', focused)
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
  // PluginSlot mounts each built-in plugin only while it is enabled.
  const plugins = $derived(hasPluginRow(task) && (modes.modeEnabled || modes.linksEnabled) ? (b: Parameters<NonNullable<Parameters<typeof cardTree>[1]['plugins']>>[0]) => {
    const inline = task.offersBacklogStart
    return pluginRow(b, task, inline,
      modes.modeEnabled ? modePill(b, task, mode, chosen => void chooseMode(task, chosen, alert)) : b.node('Stack', {}, []),
      !modes.linksEnabled ? b.node('Stack', {}, []) : pullRequestControls(b, task, { states: shared.states, creating: shared.creating, listOpen: shared.listOpen }, {
        create: () => void createPullRequests(task, alert),
        // The merged check moves the task to Done as the card's menu does, with its confirmations.
        complete: () => menu('done'),
        toggleList: () => { const state = probeOf(task.id); state.listOpen = !state.listOpen },
        dismissList: () => { probeOf(task.id).listOpen = false }
      }))
  } : undefined)
  const built = $derived(cardTree(task, {
    hovering: hovering && task.offersBacklogStart, now, tags, plugins, pluginsInline: task.offersBacklogStart && plugins !== undefined,
    usage: cardUsage
  }, actions))
  setParentAxis('v')
  setLinkOpener(url => void window.playhouse.openExternal(url))
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="card-host" role="presentation" ondragstart={dragStarted} ondragend={dragEnded}>
  <AtomNode node={built.tree} />
</div>

<style>
  .card-host { display: flex; flex-direction: column; align-self: stretch; }
</style>

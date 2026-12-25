<!--
  A board card (TaskCardView): the task's atom-built card (model.ts cardTree) wired to the board,
  with its epic's tag (outside the epic) and its labels' tags.
  An In Progress card's working time ticks only when its text changes. Review, Waiting Response
  and Blocked cards can be dragged; the board learns when their drag starts and ends.
-->
<script lang="ts">
  import type { Task } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { cardTree, nextWorkingChange, type CardActions } from './model'
  import type { CardTags } from './organize'

  let { task, tags, open, menu, start, dragStarted, dragEnded }: {
    task: Task; tags: CardTags; open: () => void; menu: (id: string) => void; start: () => void
    dragStarted: () => void; dragEnded: () => void
  } = $props()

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

  const actions: CardActions = {
    open: () => open(), menu: id => menu(id), start: () => start(),
    hover: inside => { hovering = inside }
  }
  const built = $derived(cardTree(task, { hovering: hovering && task.offersBacklogStart, now, tags }, actions))
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="card-host" role="presentation" ondragstart={dragStarted} ondragend={dragEnded}>
  <AtomNode node={built.tree} />
</div>

<style>
  .card-host { display: flex; flex-direction: column; align-self: stretch; }
</style>

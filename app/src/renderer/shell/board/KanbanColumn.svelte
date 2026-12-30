<!--
  A board column (KanbanColumnView): its atom-built frame (model.ts columnTree) with the cards in
  its `cards` slot, newest first, under the Backlog's epics. While a card this column can receive is dragged (a Waiting
  Response or Blocked card over Review), a dashed drop target in the column's accent covers it,
  bolder while the card is over it; dropping moves the card here.
-->
<script lang="ts">
  import type { Task } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { setSlots } from '../../atoms/slots'
  import { accents, cardSpacing, columnModel, columnTree, statusKey, type Status } from './model'
  import TaskCard from './TaskCard.svelte'
  import EpicItem from './EpicItem.svelte'
  import type { CardHandlers } from './cards'
  import type { BacklogEpic, CardTags, EpicActions } from './organize'

  let { status, tasks, epics = [], epicActions, tagsFor, minHeight, accepts, add, drop, cards }: {
    status: Status; tasks: Task[]
    /** The Backlog's epics, shown above its other cards. */
    epics?: BacklogEpic[]
    epicActions: (item: BacklogEpic) => EpicActions
    tagsFor: (task: Task, insideEpic: boolean) => CardTags
    minHeight: number
    /** A card this column can receive is being dragged. */
    accepts: boolean
    add: () => void; drop: (taskID: string) => void; cards: CardHandlers
  } = $props()

  const count = $derived(tasks.length + epics.reduce((sum, item) => sum + item.waiting.length, 0))
  const built = $derived(columnTree(columnModel(status, count, epics.length > 0), minHeight, add))
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ cards: cardList })

  let targeted = $state(false)
  const accent = $derived(accents[status])

  function over(event: DragEvent) {
    if (!accepts) return
    event.preventDefault()
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'copy'
    targeted = true
  }
  function dropped(event: DragEvent) {
    targeted = false
    if (!accepts) return
    event.preventDefault()
    const id = event.dataTransfer?.getData('text/plain') ?? ''
    if (/^[0-9A-Fa-f-]{36}$/.test(id)) drop(id)
  }
</script>

{#snippet cardList()}
  {#each epics as item (item.epic.id)}
    <EpicItem {item} actions={epicActions(item)} {tagsFor} {cards} />
  {/each}
  {#if tasks.length}
  <div class="cards" style:gap="{cardSpacing}px">
    {#each tasks as task (task.id)}
      <TaskCard {task} tags={tagsFor(task, false)} open={() => cards.open(task)} menu={id => cards.menu(task, id)} start={() => cards.start(task)}
        dragStarted={() => cards.dragStarted(task)} dragEnded={cards.dragEnded} alert={cards.alert} plugins={cards.plugins} />
    {/each}
  </div>
  {/if}
{/snippet}

<section class="column" data-testid="column-{statusKey(status)}" aria-label={status} style:min-height="{minHeight}px"
  ondragenter={over} ondragover={over} ondragleave={() => { targeted = false }} ondrop={dropped}>
  <AtomNode node={built.tree} />
  {#if accepts}
    <div class="drop-target" class:targeted data-testid="task-{statusKey(status)}-drop-target" aria-hidden="true"
      style:--accent={accent}></div>
  {/if}
</section>

<style>
  .column { position: relative; display: flex; flex-direction: column; box-sizing: border-box; width: 264px; }
  .cards { display: flex; flex-direction: column; align-items: stretch; align-self: stretch; }
  .drop-target {
    position: absolute; inset: 0; border-radius: 16px; pointer-events: none;
    background: color-mix(in srgb, var(--accent) 6%, transparent);
    outline: 1.5px dashed color-mix(in srgb, var(--accent) 45%, transparent); outline-offset: -1.5px;
  }
  .drop-target.targeted {
    background: color-mix(in srgb, var(--accent) 16%, transparent);
    outline: 2px solid color-mix(in srgb, var(--accent) 90%, transparent); outline-offset: -2px;
  }
</style>

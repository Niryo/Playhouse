<!--
  A Backlog epic (KanbanColumnView.epicView): the atom-built EpicItemView (organize.ts epicTree)
  with its waiting tasks' ordinary cards, newest first, in its `tasks` slot while it is open.
-->
<script lang="ts">
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../../atoms/common'
  import { setSlots } from '../../atoms/slots'
  import type { Task } from '../../../api'
  import { epicTree, type BacklogEpic, type CardTags, type EpicActions } from './organize'
  import TaskCard from './TaskCard.svelte'
  import type { CardHandlers } from './cards'

  let { item, actions, tagsFor, cards }: {
    item: BacklogEpic; actions: EpicActions; tagsFor: (task: Task, insideEpic: boolean) => CardTags; cards: CardHandlers
  } = $props()

  const built = $derived(epicTree(item.epic, actions))
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ tasks: waiting })
</script>

{#snippet waiting()}
  {#each item.waiting as task (task.id)}
    <TaskCard {task} tags={tagsFor(task, true)} open={() => cards.open(task)} menu={id => cards.menu(task, id)} start={() => cards.start(task)}
      dragStarted={() => cards.dragStarted(task)} dragEnded={cards.dragEnded} alert={cards.alert} plugins={cards.plugins} />
  {/each}
{/snippet}

<AtomNode node={built.tree} />

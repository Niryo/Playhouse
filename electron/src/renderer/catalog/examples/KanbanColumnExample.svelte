<!--
  The Kanban Column example (KanbanColumnComparison): KanbanColumn.js beside the board's columns
  (board/model.ts columnTree) built from the same sample models, each 264 points wide (the board's
  column width) with no cards, and the last action. Identifiers take the "native-" prefix.
-->
<script lang="ts">
  import { columnTree, TreeBuilder, type ColumnModel } from '../../shell/board/model'
  import ExamplePage from '../ExamplePage.svelte'
  import { graft, prefixed, samples } from '../samples'
  import Demo from './Demo.svelte'

  let last = $state('none')

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const columns = (samples.kanbanColumns as (ColumnModel & { idPrefix?: string })[]).map(model => {
      const column = columnTree(model, 170, () => { last = 'add' })
      column.tree.props = { ...column.tree.props, testID: `column-${model.key}` }
      return b.node('Stack', { axis: 'v', width: 264 }, [prefixed(graft(b, column, `column-${model.key}`), 'native-')])
    })
    const tree = b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, [
      ...columns,
      b.node('Text', { text: `Last: ${last}`, size: 11, color: 'secondary', testID: 'native-last-action' })
    ])
    return { tree, builder: b }
  })
</script>

{#snippet noCards()}{/snippet}

<ExamplePage title="Kanban Column" page="KanbanColumn" id="kanban-column" width={264}>
  {#snippet native()}<Demo {built} slots={{ cards: noCards }} />{/snippet}
</ExamplePage>

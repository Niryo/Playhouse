<!--
  The Task Item example (TaskItemComparison): TaskItem.js beside the board's task card
  (board/model.ts cardTree) built from the same sample task, with the same demo controls as the
  JavaScript page (Block, the open count and the last action). The Electron card's task ID takes
  the "native-" prefix, so the two cards never share an identifier.
-->
<script lang="ts">
  import type { Task } from '../../../api'
  import { cardTree, TreeBuilder } from '../../shell/board/model'
  import ExamplePage from '../ExamplePage.svelte'
  import { graft, samples } from '../samples'
  import Demo from './Demo.svelte'

  const progressTypes: Record<string, string> = {
    map: 'planning', magnifyingglass: 'searching', hammer: 'building', 'play.fill': 'running', 'checkmark.seal': 'testing',
    eye: 'reviewing', 'pencil.line': 'writing', 'arrow.triangle.branch': 'committing'
  }
  const sample = samples.task
  let blocked = $state(false)
  let opened = $state(0)
  let last = $state('none')
  let hovering = $state(false)

  /** The sample task as the board's task record: created Nov 8, 2026, run 2h 5m, not working. */
  const task = $derived({
    id: `native-${sample.id}`, title: sample.title, status: blocked ? 'Blocked' : 'Review',
    statusMessage: blocked ? samples.blockedStatusMessage : sample.statusMessage,
    progress: sample.progress ? { type: progressTypes[sample.progress.symbol], label: sample.progress.label, detail: sample.progress.detail } : undefined,
    createdAt: new Date(2026, 10, 8, 12).toISOString(), totalInProgressSeconds: sample.workedSeconds, offersBacklogStart: sample.canStart,
    pullRequests: [], labelIDs: [], dependencyIDs: [], repositories: [], existingConversation: false, worktrees: [], pastWorktrees: [],
    linkedPullRequests: [], workspaceRoots: []
  } as unknown as Task)

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const card = cardTree(task, { hovering, now: Date.now(), tags: { labels: [] }, usage: { tokens: sample.tokens, cpu: sample.cpu } }, {
      open: () => { opened += 1 }, menu: id => { last = `menu ${id}` }, start: () => { last = 'start' },
      hover: inside => { hovering = inside && sample.canStart }, showTokenStats: () => { last = 'token stats' }
    })
    const tree = b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, [
      graft(b, card, 'card'),
      b.node('Stack', { axis: 'h', spacing: 8 }, [
        b.node('Button', { style: 'borderless', testID: 'native-toggle-blocked' }, [
          b.node('Text', { text: blocked ? 'Unblock' : 'Block', size: 11, weight: 'medium', color: 'accent' })
        ], event => { if (event === 'onPress') blocked = !blocked }, ['onPress']),
        b.node('Text', { text: `Opened ${opened} times`, size: 11, color: 'secondary', testID: 'native-opened-count' }),
        b.node('Text', { text: `Last: ${last}`, size: 11, color: 'secondary', testID: 'native-last-action' })
      ])
    ])
    return { tree, builder: b }
  })
</script>

<ExamplePage title="Task Item" page="TaskItem" id="task-item" width={300}>
  {#snippet native()}<Demo {built} />{/snippet}
</ExamplePage>

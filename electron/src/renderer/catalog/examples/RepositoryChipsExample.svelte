<!--
  The Repository Chips example (RepositoryChipsComparison): RepositoryChips.js beside the task
  header's chips (repositories/model.ts chipsTree) and the Add repository picker (pickerTree)
  built from the same sample models, with the same demo state as the JavaScript page: the chips,
  the picker shown under them in a panel the GitHub button shows and hides, the +N list, the
  search, the keyboard's highlight and the last action. Identifiers take the "native-" prefix.
-->
<script lang="ts">
  import type { Task, Worktree } from '../../../api'
  import { TreeBuilder } from '../../shell/board/model'
  import { chipsTree, folderName, keyboardMove, pickerTree, type PickerModel } from '../../shell/repositories/model'
  import ExamplePage from '../ExamplePage.svelte'
  import { graft, prefixed, samples } from '../samples'
  import Demo from './Demo.svelte'

  type SampleChip = { name: string; path: string; worktreeCount?: number; pullRequests?: { number: number; url: string; state: string }[] }
  const chipsSample = samples.repositoryChips as { chips: SampleChip[]; readOnly: boolean; maxVisible: number; overflowOpen: boolean }
  const pickerSample = samples.repositoryPicker as Omit<PickerModel, 'repositories'> & { repositories: { name: string; path: string }[] }

  let chips = $state(chipsSample.chips)
  let open = $state(true)
  let search = $state(pickerSample.search)
  let highlighted = $state(pickerSample.highlighted)
  let keyboardTarget = $state<PickerModel['keyboardTarget']>(pickerSample.keyboardTarget)
  let overflowOpen = $state(chipsSample.overflowOpen)
  let last = $state('none')

  /** The sample's chips as the task's worktrees: one per worktree, the chip's pull request on its first. */
  const task = $derived({
    worktrees: chips.flatMap(chip => Array.from({ length: chip.worktreeCount ?? 1 }, (_, index): Worktree => {
      const link = index === 0 ? chip.pullRequests?.[0] : undefined
      return {
        repositoryPath: chip.path, worktreePath: `/tmp/worktrees/${chip.name}-${index}`, branch: `task-${index}`, branchFrom: 'main',
        isPending: false, pullRequestNumber: link?.number, pullRequestURL: link?.url,
        isPullRequestMerged: link?.state === 'merged', isPullRequestClosed: link?.state === 'closed', awaitsPullRequest: false
      } as Worktree
    })),
    pastWorktrees: [], linkedPullRequests: []
  } as unknown as Task)

  const picker = $derived<PickerModel>({
    ...pickerSample, search, highlighted, keyboardTarget,
    repositories: pickerSample.repositories.map(repository => repository.path),
    // As in the task header, rows offer Replace only while repositories are attached.
    canReplace: pickerSample.canReplace && chips.length > 0
  })

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const row = chipsTree(task, { readOnly: chipsSample.readOnly, overflowOpen, pickerOpen: false, maxVisible: chipsSample.maxVisible }, {
      edit: path => { overflowOpen = false; last = `edit ${folderName(path)}` },
      remove: path => { chips = chips.filter(chip => chip.path !== path); last = `remove ${folderName(path)}` },
      add: () => { last = open ? 'close picker' : 'open picker'; open = !open },
      toggleOverflow: () => { last = overflowOpen ? 'close more' : 'open more'; overflowOpen = !overflowOpen },
      // Closing the list from a listed chip also dismisses its popover, which changes nothing then.
      dismissOverflow: () => { if (!overflowOpen) return; overflowOpen = false; last = 'close more' },
      dismissSettings: () => {}, dismissPicker: () => {}
    })
    const children = [
      b.node('Text', { text: `Last: ${last}`, size: 11, color: 'secondary', testID: 'native-last-action' }),
      prefixed(graft(b, row, 'chips'), 'native-')
    ]
    if (open) {
      const panel = b.keyed('picker-panel', 'Panel', {
        fill: 'window', fillOpacity: 1, cornerRadius: 10, stroke: 'primary', strokeOpacity: 0.12, padding: 0, testID: 'repository-picker-panel'
      }, [pickerTree(b, picker, {
        chooseParent: () => { last = 'choose folder' },
        search: text => { search = text; highlighted = 0; keyboardTarget = undefined; last = `search ${text}` },
        arrow: direction => {
          const move = keyboardMove(direction, highlighted, keyboardTarget, picker.repositories.length, picker.canReplace)
          highlighted = move.highlighted
          keyboardTarget = move.target
          last = direction
        },
        submit: () => {
          const path = picker.repositories[highlighted]
          const verb = keyboardTarget === 'replace' && picker.canReplace ? 'replace' : 'submit'
          open = false
          last = `${verb} ${path ? folderName(path) : 'saved'}`
        },
        select: path => { open = false; last = `select ${folderName(path)}` },
        replace: path => { open = false; last = `replace ${folderName(path)}` }
      })])
      children.push(prefixed(panel, 'native-'))
    }
    return { tree: b.node('Stack', { axis: 'v', spacing: 12, align: 'leading' }, children), builder: b }
  })
</script>

<ExamplePage title="Repository Chips" page="RepositoryChips" id="repository-chips" width={420}>
  {#snippet native()}<Demo {built} />{/snippet}
</ExamplePage>

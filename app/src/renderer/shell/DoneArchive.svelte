<!--
  The Done archive (DoneArchiveView): a 340-point side panel sliding in from the board's trailing
  edge over the columns. Its content is DoneArchivePanel's atom tree: the title and close button,
  the search field, then the rows (newest first, 40 at a time, the next page loading as the end
  of the list comes into view) or the empty message. A search shows title matches first, then
  adds conversation matches a moment later, as natively. Opening a row opens its conversation and
  closes the archive; Escape or the close button closes it, forgetting its pages and search.
  A row offers Create PR(s) while a repository awaits one, and links its pull requests in their
  recorded states (DoneArchiveModel.pullRequests).
-->
<script lang="ts">
  import type { Task } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setLinkOpener, setParentAxis } from '../atoms/common'
  import { phFly } from '../design/motion'
  import { accents, TreeBuilder } from './board/model'
  import type { Navigation } from './navigation.svelte'
  import { createPullRequests, probeState, type Alerter } from './board/pullRequestState.svelte'
  import { linkedRecords, linkOnlyLinks } from './repositories/model'
  import { useAppShortcut } from './shortcuts'

  let { nav, fail, alert }: { nav: Navigation; fail: (message: string) => void; alert: Alerter } = $props()
  useAppShortcut('cancel', () => !nav.boardCovered, () => { nav.archiveShown = false })

  const pageSize = 40
  let search = $state('')
  /** Clear gives the keyboard back to the search field, which natively keeps it. */
  let searchFocus = $state(0)
  const query = $derived(search.trim())
  let tasks: Task[] = $state([])
  let hasMore = $state(true)
  let loadingPage = $state(false)
  let searchResults: Task[] | undefined = $state()
  let searching = $state(false)

  async function loadNextPage() {
    if (!hasMore || loadingPage) return
    loadingPage = true
    try {
      const page = await window.playhouse.doneTasks(tasks.length, pageSize)
      const known = new Set(tasks.map(task => task.id))
      tasks = [...tasks, ...page.filter(task => !known.has(task.id))]
      hasMore = page.length === pageSize
    } catch {
      hasMore = false
    } finally { loadingPage = false }
  }
  void loadNextPage()

  // Each new query searches titles, then a moment later (longer for a short query) the
  // conversations too, keeping only the latest query's results.
  let generation = 0
  $effect(() => {
    const current = query
    const run = ++generation
    searchResults = undefined
    searching = current !== ''
    if (!current) return
    const isCurrent = () => run === generation
    void (async () => {
      const titles = await window.playhouse.searchArchive(current, 'titles')
      if (!isCurrent()) return
      if (!titles.ok) { searching = false; searchResults = []; fail(titles.message); return }
      searchResults = titles.value
      await new Promise(resolve => setTimeout(resolve, current.length < 3 ? 350 : 150))
      if (!isCurrent()) return
      const content = await window.playhouse.searchArchive(current, 'content')
      if (!isCurrent()) return
      searching = false
      if (!content.ok) { fail(content.message); return }
      const ids = new Set(titles.value.map(task => task.id))
      searchResults = [...titles.value, ...content.value.filter(task => !ids.has(task.id))]
    })()
  })

  /**
   * DoneArchiveModel.pullRequests: Create PR(s) while a repository awaits one, then every linked pull
   * request. Only a task with repositories has pull request actions (DoneArchiveModel.Row).
   */
  function pullRequests(task: Task) {
    if (!task.worktrees.length) return undefined
    const awaiting = task.worktrees.filter(record => record.awaitsPullRequest)
    const started = task.worktrees.filter(record => !record.isPending)
    const linked = task.worktrees.some(record => record.pullRequestNumber !== undefined && record.pullRequestURL !== undefined)
    const several = (awaiting.length ? awaiting : started).length > 1
    const title = several ? 'PRs' : 'PR'
    const create = !linked ? {
      title, label: several ? 'PRs. Create pull requests for each repository linked to this completed task' : 'PR. Create a pull request for each repository linked to this completed task',
      help: 'Create a pull request for each repository linked to this completed task'
    } : awaiting.length ? {
      title, label: several ? 'PRs. Create pull requests for repositories without a linked pull request' : 'PR. Create a pull request for the repository without a linked pull request',
      help: 'Create pull requests for repositories without a linked pull request'
    } : undefined
    const links = [...linkedRecords(task.worktrees, task.pastWorktrees).map(item => item.link), ...linkOnlyLinks(task.linkedPullRequests)]
    return create || links.length ? { create, links } : undefined
  }

  /** The row's create button: task pr create, then the row reads its task again for the new links. */
  async function create(task: Task) {
    await createPullRequests(task, alert)
    const updated = await window.playhouse.task(task.id).catch(() => null)
    if (!updated) return
    const replace = (rows: Task[]) => rows.map(row => row.id === updated.id ? updated : row)
    tasks = replace(tasks)
    if (searchResults) searchResults = replace(searchResults)
  }

  const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'long' })
  const date = (task: Task) => {
    const created = task.createdAt ? Date.parse(task.createdAt) : NaN
    return Number.isFinite(created) ? dateFormat.format(created) : ''
  }

  /** DoneArchivePanel, as the native archive composes it from atoms. */
  const built = $derived.by(() => {
    const browsing = query === ''
    const isSearching = !browsing && (searching || searchResults === undefined)
    const rows = browsing ? tasks : searchResults ?? []
    const empty = rows.length === 0 && (browsing ? !hasMore && !loadingPage : !isSearching)
    const b = new TreeBuilder()
    const press = (action: () => void) => (event: string) => { if (event === 'onPress') action() }

    const content = [
      // The header fills the width explicitly, as the search row does.
      b.node('Stack', { axis: 'h', padding: 16, fillWidth: true }, [
        b.node('Text', { text: 'Done tasks', size: 14, weight: 'semibold', testID: 'done-archive-title' }),
        b.node('Spacer'),
        b.node('Button', { testID: 'close-done-archive-button', label: 'Close done tasks', help: 'Close done tasks' },
          [b.node('Icon', { name: 'xmark' })], press(() => { nav.archiveShown = false }), ['onPress'])
      ]),
      b.node('Divider'),
      // Keyed up to the field: the clear button comes with the first letter, and a shifted ID would
      // remount the field and drop its focus.
      b.keyed('archive-search-row', 'Stack', { axis: 'v', fillWidth: true, padding: 12 }, [
        b.keyed('archive-search-box', 'Stack', { axis: 'h', spacing: 8, fill: 'primary', fillOpacity: 0.045, cornerRadius: 9, fillWidth: true, padding: 10 }, [
          b.node('Icon', { name: 'magnifyingglass', color: 'secondary' }),
          b.keyed('archive-search', 'TextField', { text: search, placeholder: 'Search tasks and conversations', style: 'plain', focusRequest: searchFocus, testID: 'done-archive-search' }, [],
            (event, value) => { if (event === 'onChange') search = value ?? '' }, ['onChange']),
          ...(search ? [b.node('Button', { testID: 'clear-archive-search-button', label: 'Clear archive search', help: 'Clear archive search' },
            [b.node('Icon', { name: 'xmark.circle.fill', color: 'secondary' })], press(() => { search = ''; searchFocus += 1 }), ['onPress'])] : [])
        ])
      ])
    ]
    if (isSearching) {
      content.push(b.node('Stack', { axis: 'h', spacing: 8, fillWidth: true, padding: 8 }, [
        b.node('Spinner'),
        b.node('Text', { text: 'Searching conversations…', size: 12, color: 'secondary', testID: 'done-archive-searching' })
      ]))
    }
    if (empty) {
      content.push(b.node('Stack', { axis: 'v', align: 'center', fillOpacity: 0, fillWidth: true, fillHeight: true }, [
        b.node('Spacer'),
        b.node('Text', { text: browsing ? 'No completed tasks' : 'No matching tasks', size: 12, color: 'secondary', testID: 'done-archive-empty-state' }),
        b.node('Spacer')
      ]))
    } else {
      content.push(b.node('Scroll', { spacing: 5, testID: 'done-archive-list', value: `${browsing ? tasks.length : rows.length} tasks loaded`, fillHeight: true }, [
        b.node('Stack', { spacing: 5, align: 'leading', fillWidth: true }, rows.map(task => b.node('Stack', { axis: 'h', spacing: 0, paddingX: 10, fillWidth: true }, [
          b.node('Button', { testID: `done-archive-task-${task.id}`, help: `Open task: ${task.title}`, fillWidth: true }, [
            b.node('Stack', { axis: 'h', spacing: 10, fillWidth: true, padding: 10 }, [
              b.node('Icon', { name: 'checkmark.circle.fill', color: accents.Done }),
              b.node('Stack', { axis: 'v', spacing: 3, align: 'leading' }, [
                b.node('Text', { text: task.title, size: 12, weight: 'medium', lineLimit: 1 }),
                b.node('Text', { text: date(task), size: 10, color: 'secondary' })
              ]),
              b.node('Spacer', { minLength: 0 })
            ])
          ], press(() => nav.openTask(task.id)), ['onPress']),
          ...((pr => pr ? [
            b.node('Stack', { axis: 'h', spacing: 5, fixedSize: true }, [
              ...(pr.create ? [(busy => b.node('Button', { style: 'borderless', emphasis: 4, disabled: busy, testID: `done-archive-create-pr-${task.id}`,
                label: pr.create.label, help: pr.create.help, width: 30, height: 30 },
                [busy ? b.node('Spinner', { size: 'mini' }) : b.node('Text', { text: pr.create.title, size: 10, weight: 'semibold' })],
                press(() => void create(task)), ['onPress']))(probeState(task.id).creating)] : []),
              ...pr.links.map(link =>
                b.node('Link', { url: link.url, emphasis: 5, testID: `done-archive-pr-link-${task.id}-${link.number}`, value: link.state, help: `${link.repository} · ${link.state}`, minWidth: 30, minHeight: 30 },
                  [b.node('Text', { text: `#${link.number}`, size: 10, weight: 'semibold', design: 'monospaced' })]))
            ]),
            b.node('Stack', { width: 10 })
          ] : [])(pullRequests(task)))
        ]))),
        ...(browsing && loadingPage ? [b.node('Stack', { axis: 'h', fillWidth: true, padding: 12 }, [b.node('Spacer'), b.node('Spinner'), b.node('Spacer')])] : [])
      ], event => { if (event === 'onEndReached' && browsing) void loadNextPage() }, ['onEndReached']))
    }
    return { tree: b.node('Stack', { axis: 'v', spacing: 0, fillWidth: true, fillHeight: true }, content), builder: b }
  })
  setParentAxis('v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setLinkOpener(url => void window.playhouse.openExternal(url))
</script>

<aside class="panel" data-testid="done-archive-panel" aria-label="Done tasks" transition:phFly={{ x: 340 }}>
  <AtomNode node={built.tree} />
</aside>

<style>
  .panel {
    position: absolute; top: 0; right: 0; bottom: 0; z-index: 4; box-sizing: border-box; width: 340px; display: flex; flex-direction: column;
    background: var(--ph-color-window);
    box-shadow: -1px 0 0 light-dark(rgb(0 0 0 / 0.1), rgb(255 255 255 / 0.1)), -8px 0 32px rgb(0 0 0 / 0.16);
  }
</style>

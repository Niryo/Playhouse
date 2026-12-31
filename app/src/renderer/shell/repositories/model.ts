/**
 * The task header's repositories as atom trees, ported from the native composites so they draw the
 * same way: RepositoryChipsModel and RepositoryChipsView (a chip per repository with its pull
 * request links, its remove badge, the +N overflow and the Add repository button),
 * RepositoryPickerModel and RepositoryPickerView (the Add repository picker), the chip's settings
 * popover (TaskConversationWorkspacePresentation.repositorySettingsPopover) and
 * TaskHeaderPullRequestLinks (pull requests no chip holds).
 */
import type { LinkedPullRequest, Task, Worktree } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import { TreeBuilder } from '../board/model'

/** The folder's last path component, as URL.lastPathComponent names a repository. */
/**
 * A path as URL.standardizedFileURL compares it: no trailing slash, and macOS's /private
 * prefix of /tmp, /var and /etc dropped, so a root and a worktree name the same folder alike.
 */
export const standardPath = (path: string) => {
  const trimmed = path.length > 1 ? path.replace(/\/+$/, '') : path
  return /^\/private\/(tmp|var|etc)(\/|$)/.test(trimmed) ? trimmed.slice('/private'.length) : trimmed
}

export const folderName = (path: string) => path.split('/').filter(Boolean).pop() ?? path

/** A pull request the task linked (PullRequestLinkModel). */
export type PullRequestLink = { number: number; url: string; repository: string; state: string; name?: string }

const stateOf = (worktree: Worktree) => worktree.isPullRequestMerged ? 'merged' : worktree.isPullRequestClosed ? 'closed' : 'open'
const hasPullRequest = (worktree: Worktree) => worktree.pullRequestNumber !== undefined && worktree.pullRequestURL !== undefined
/** RepositoryWorktreeRecord.isSameWorktree: a started worktree by its path, a pending one by repository and branch. */
export const sameWorktree = (a: Worktree, b: Worktree) => a.repositoryPath === b.repositoryPath &&
  (a.isPending || b.isPending ? a.branch === b.branch && a.isPending === b.isPending : a.worktreePath === b.worktreePath)

/**
 * PullRequestLinkModel.linkedRecords: every pull request the task linked, each once (the newest
 * record of a URL wins), past ones ahead of current ones, each with the record that holds it.
 */
export function linkedRecords(current: Worktree[], past: Worktree[]): { record: Worktree; link: PullRequestLink }[] {
  const records = [...past.filter(hasPullRequest), ...current.filter(hasPullRequest)]
  const branches = new Map<string, Set<string>>()
  for (const record of [...records, ...current]) {
    const set = branches.get(record.repositoryPath) ?? new Set()
    set.add(record.branch)
    branches.set(record.repositoryPath, set)
  }
  const seen = new Set<string>()
  const linked: { record: Worktree; link: PullRequestLink }[] = []
  for (const record of [...records].reverse()) {
    const url = record.pullRequestURL!
    if (seen.has(url)) continue
    seen.add(url)
    const name = folderName(record.repositoryPath)
    linked.push({ record, link: {
      number: record.pullRequestNumber!, url,
      repository: (branches.get(record.repositoryPath)?.size ?? 0) > 1 ? `${name} (${record.branch})` : name,
      state: stateOf(record), name
    } })
  }
  return linked.reverse()
}

/** Pull requests linked by URL alone, named by their GitHub repository; no chip holds them. */
export function linkOnlyLinks(records: LinkedPullRequest[]): PullRequestLink[] {
  return records.map(record => ({
    number: record.number, url: record.url, repository: record.repository,
    state: record.merged ? 'merged' : record.closed ? 'closed' : 'open',
    name: record.repository.split('/').pop() || record.repository
  }))
}

/** The record a pull request's record belongs with: the worktree that holds or held it, else the repository's first. */
function chipIndex(records: Worktree[], record: Worktree): number {
  const held = records.findIndex(candidate => !candidate.isPending && sameWorktree(candidate, record))
  return held >= 0 ? held : records.findIndex(candidate => candidate.repositoryPath === record.repositoryPath)
}

/** One repository of the task, however many worktrees it has there (RepositoryChipsModel.Chip). */
export type Chip = { name: string; path: string; worktreeCount: number; pullRequests: PullRequestLink[] }

/** A chip per repository, in the order the task first lists each, with the pull requests of all its worktrees. */
export function chips(task: Task): Chip[] {
  const list: Chip[] = []
  for (const record of task.worktrees) {
    const chip = list.find(candidate => candidate.path === record.repositoryPath)
    if (chip) chip.worktreeCount += 1
    else list.push({ name: folderName(record.repositoryPath), path: record.repositoryPath, worktreeCount: 1, pullRequests: [] })
  }
  for (const { record, link } of linkedRecords(task.worktrees, task.pastWorktrees)) {
    const index = chipIndex(task.worktrees, record)
    if (index < 0) continue
    list.find(chip => chip.path === task.worktrees[index].repositoryPath)?.pullRequests.push(link)
  }
  return list
}

/** The pull requests no chip holds (their repository left the task), then those linked by URL alone. */
export function unplacedPullRequests(task: Task): PullRequestLink[] {
  return [
    ...linkedRecords(task.worktrees, task.pastWorktrees).filter(({ record }) => chipIndex(task.worktrees, record) < 0).map(({ link }) => link),
    ...linkOnlyLinks(task.linkedPullRequests)
  ]
}

/** The worktree a repository's chip opens: its newest whose pull request is neither merged nor closed, else its newest. */
export function activeWorktree(task: Task, repositoryPath: string): Worktree | undefined {
  const all = task.worktrees.filter(record => record.repositoryPath === repositoryPath)
  return [...all].reverse().find(record => !record.isPullRequestMerged && !record.isPullRequestClosed) ?? all.at(-1)
}

/** What names a worktree to the bridge: a pending one by its branch among its repository's. */
export function selector(worktree: Worktree) {
  return worktree.isPending
    ? { repositoryPath: worktree.repositoryPath, worktreeBranch: worktree.branch }
    : { repositoryPath: worktree.repositoryPath, worktreePath: worktree.worktreePath }
}

/** How many chips the header shows before switching to a menu. */
export const maxVisibleChips = 3

/** The chip's remove badge's help. */
const removeHelp = (chip: Chip) => chip.worktreeCount > 1
  ? `Remove ${chip.name} and its ${chip.worktreeCount} worktrees from this task` : `Remove ${chip.name} from this task`

/** The state's color: green while open, purple once merged, grey when closed. */
const stateColor = (state: string) => state === 'merged' ? 'purple' : state === 'closed' ? 'gray' : 'green'
const chipPadding = { paddingY: 7, paddingLeading: 1, paddingTrailing: 7 }

/** PullRequestLink: the number in the card's style, colored by the recorded state, opening it on GitHub. */
function pullRequestLink(b: TreeBuilder, link: PullRequestLink, padding: Record<string, number> = {}): PluginNode {
  return b.node('Link', {
    url: link.url, testID: `task-header-pr-link-${link.number}`, label: `Pull request #${link.number}`, value: link.state,
    help: `Open pull request #${link.number} of ${link.repository} on GitHub · ${link.state}`
  }, [b.node('Text', { text: `#${link.number}`, size: 13, weight: 'semibold', design: 'monospaced', color: stateColor(link.state), lineLimit: 1, ...padding })])
}

/** RepositoryChipCapsule: a chip's capsule, its content in a row. */
const capsule = (b: TreeBuilder, testID: string, content: PluginNode[]) =>
  b.node('Panel', { fill: 'primary', fillOpacity: 0.08, capsule: true, stroke: 'primary', strokeOpacity: 0.14, testID, padding: 0 }, [
    b.node('Stack', { axis: 'h', spacing: 0 }, content)
  ])

/** RepositoryChipName: the branch icon and the repository's name. */
const chipName = (b: TreeBuilder, name: string, common: Record<string, unknown> = {}, textID?: string) =>
  b.node('Stack', { axis: 'h', spacing: 6, ...common }, [
    b.node('Icon', { name: 'arrow.triangle.branch', size: 11, weight: 'semibold', color: 'themeAccent' }),
    b.node('Text', { text: name, size: 13, weight: 'semibold', color: 'primary', lineLimit: 1, testID: textID })
  ])

export type ChipsActions = {
  edit: (path: string) => void; remove: (path: string) => void; add: () => void
  toggleOverflow: () => void; dismissOverflow: () => void; dismissSettings: () => void; dismissPicker: () => void
}

/**
 * RepositoryChipsView: the chips (inline or grouped in a menu), and the Add
 * repository button with its picker; `settings` is the open chip's settings, presented from that
 * chip (or from +N for a chip it lists), `picker` the picker presented from the + button.
 */
export function chipsTree(task: Task, state: {
  readOnly: boolean; overflowOpen: boolean; editingPath?: string; pickerOpen: boolean
  settings?: (b: TreeBuilder) => PluginNode; picker?: (b: TreeBuilder) => PluginNode; addShortcut?: string
  /** How many chips show before the +N button (maxVisibleChips unless set, as the catalog's sample sets 2). */
  includeLinked?: boolean
  maxVisible?: number
}, actions: ChipsActions): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const attached = chips(task)
  const linked = state.includeLinked ? linkedChips(unplacedPullRequests(task)) : []
  type Entry = Chip | typeof linked[number]
  const all: Entry[] = [...linked, ...attached]
  const limit = state.maxVisible ?? maxVisibleChips
  // The catalog demonstrates an explicit inline count and +N overflow.
  const compact = state.maxVisible === undefined && all.length > limit
  const visible = compact ? [] : all.slice(0, limit)
  const hidden = compact ? all : all.slice(limit)
  const settingsFor = (paths: string[], anchor: PluginNode) => state.editingPath !== undefined && paths.includes(state.editingPath) && state.settings
    // Keyed popovers stay mounted (and keep focus) while their content changes size.
    ? b.keyed(`conversation-repository-settings-popover-${paths.join('|')}`, 'Popover', { isPresented: true, arrowEdge: 'bottom', inset: 0, collisionPadding: 14 }, [anchor, state.settings(b)],
      event => { if (event === 'onDismiss') actions.dismissSettings() }, ['onDismiss'])
    : anchor

  const chip = (chip: Chip) => b.node('Overlay', { align: 'topTrailing', offsetX: 6, offsetY: -6, group: false }, [
    capsule(b, `conversation-repository-chip-${chip.name}`, [
      b.node('Button', {
        disabled: state.readOnly, testID: `conversation-repository-badge-${chip.name}`, help: `Edit repository settings for ${chip.name}`, padding: 7, paddingX: 5.5
      }, [chipName(b, chip.name)], event => { if (event === 'onPress') actions.edit(chip.path) }, ['onPress']),
      ...chip.pullRequests.map(link => pullRequestLink(b, link, chipPadding))
    ]),
    ...(state.readOnly ? [] : [b.node('Button', { testID: `remove-conversation-repository-${chip.name}`, label: `Remove ${chip.name}`, help: removeHelp(chip) }, [
      b.node('Panel', { fill: 'panel', fillOpacity: 1, capsule: true, stroke: 'primary', strokeOpacity: 0.16, width: 20, height: 20, padding: 0 }, [
        b.node('Icon', { name: 'xmark', size: 9, weight: 'bold', color: 'secondary' })
      ])
    ], event => { if (event === 'onPress') actions.remove(chip.path) }, ['onPress'])])
  ])

  const render = (item: Entry) => {
    if ('path' in item) return chip(item)
    const help = [...new Set(item.pullRequests.map(link => link.repository))].join(', ')
    return capsule(b, `task-header-pr-chip-${item.name}`, [
      chipName(b, item.name, { help, padding: 7, paddingX: 5.5 }, `task-header-pr-repository-${item.name}`),
      ...item.pullRequests.map(link => pullRequestLink(b, link, chipPadding))
    ])
  }
  const row = visible.map(item => 'path' in item ? settingsFor([item.path], render(item)) : render(item))
  if (hidden.length) {
    const names = hidden.map(item => item.name).join(', ')
    const pending: Entry[] = [], merged: Entry[] = []
    for (const item of hidden) {
      const complete = item.pullRequests.length > 0 && item.pullRequests.every(link => link.state === 'merged')
      if (complete) merged.push(item)
      else pending.push(item)
    }
    const section = (title: string, items: Entry[]) => items.length ? [
      b.node('Text', { text: `${title} (${items.length})`, size: 12, weight: 'semibold', color: 'secondary' }),
      ...items.map(render)
    ] : []
    const label = compact ? `${hidden.length} repositories` : `${hidden.length} more ${hidden.length === 1 ? 'repository' : 'repositories'}`
    const overflow = b.keyed('conversation-repository-overflow-popover', 'Popover', { isPresented: state.overflowOpen, arrowEdge: 'bottom', inset: 12, testID: 'conversation-repository-overflow-popover' }, [
      b.node('Button', { testID: 'conversation-repository-overflow-button', label, value: names, help: compact ? `Show repositories: ${names}` : `Show the other repositories: ${names}` }, [
        b.node('Panel', { fill: 'primary', fillOpacity: 0.08, capsule: true, stroke: 'primary', strokeOpacity: 0.14, height: 28, padding: 0 }, [
          b.node('Text', { text: compact ? `${hidden.length} repos ▾` : `+${hidden.length}`, size: 13, weight: 'semibold', color: 'primary', paddingX: 10 })
        ])
      ], event => { if (event === 'onPress') actions.toggleOverflow() }, ['onPress']),
      // The top and trailing inset leave room for each chip's remove badge.
      b.node('Scroll', { maxHeight: 380, axis: 'both', inset: 7, spacing: 12, testID: 'conversation-repository-overflow-list' }, compact ? [...section('Pending', pending), ...section('Merged', merged)] : hidden.map(render))
    ], event => { if (event === 'onDismiss') actions.dismissOverflow() }, ['onDismiss'])
    row.push(settingsFor(hidden.flatMap(item => 'path' in item ? [item.path] : []), overflow))
  }
  const add = b.node('Button', {
    disabled: state.readOnly, shortcut: state.addShortcut, testID: 'add-conversation-repository-button', label: 'Add repository', help: 'Add a repository'
  }, [
    b.node('Overlay', { align: 'bottomTrailing', offsetX: 2, offsetY: 1 }, [
      b.node('Panel', { fillOpacity: 0.07, capsule: true, width: 28, height: 28, padding: 0 }, [
        b.node('Icon', { asset: 'GitHubMark', color: 'primary', width: 16, height: 16 })
      ]),
      b.node('Panel', { fill: 'panel', fillOpacity: 1, capsule: true, stroke: 'primary', strokeOpacity: 0.20, width: 12, height: 12, padding: 0 }, [
        b.node('Icon', { name: 'plus', size: 7, weight: 'bold', color: 'primary' })
      ])
    ])
  ], event => { if (event === 'onPress') actions.add() }, ['onPress'])
  row.push(state.pickerOpen && state.picker
    ? b.keyed('conversation-repository-picker-popover', 'Popover', { isPresented: true, arrowEdge: 'bottom', inset: 0 }, [add, state.picker(b)],
      event => { if (event === 'onDismiss') actions.dismissPicker() }, ['onDismiss'])
    : add)
  return { tree: b.node('Stack', { axis: 'h', spacing: 10 }, row), builder: b }
}

/** TaskHeaderPullRequestLinks: one chip per repository name holding its pull requests, the name opening nothing. */
function linkedChips(links: PullRequestLink[]) {
  const groups = new Map<string, PullRequestLink[]>()
  for (const link of links) {
    const name = link.name ?? link.repository
    if (!groups.has(name)) groups.set(name, [])
    groups.get(name)!.push(link)
  }
  return Array.from(groups, ([name, pullRequests]) => ({ name, pullRequests }))
}

/** What the picker shows (RepositoryPickerModel), already derived from the folder, the lists and the search. */
export type PickerModel = {
  parentFolder?: string; isChoosingParent: boolean; placeholder: string; search: string
  listing: 'recent' | 'suggestion'; showsList: boolean; repositories: string[]; highlighted: number
  focusesSearch: boolean; canSubmit: boolean; canReplace: boolean; keyboardTarget?: 'row' | 'replace' | 'add'
}

/** RepositoryPickerModel.keyboardMove: Up and Down move the row, Left and Right step through its buttons. */
export function keyboardMove(direction: string, highlighted: number, target: PickerModel['keyboardTarget'], count: number, canReplace: boolean) {
  if (count <= 0) return { highlighted, target }
  switch (direction) {
    case 'down': return { highlighted: Math.min(highlighted + 1, count - 1), target: 'row' as const }
    case 'up': return { highlighted: Math.max(highlighted - 1, 0), target: 'row' as const }
    case 'left': case 'right': {
      const targets = canReplace ? ['row', 'replace', 'add'] as const : ['row', 'add'] as const
      const current = Math.max(0, (targets as readonly string[]).indexOf(target ?? 'row'))
      const next = direction === 'right' ? Math.min(current + 1, targets.length - 1) : Math.max(current - 1, 0)
      return { highlighted, target: targets[next] }
    }
    default: return { highlighted, target }
  }
}

export type PickerActions = {
  chooseParent: () => void; search: (text: string) => void; arrow: (direction: string) => void
  submit: () => void; select: (path: string) => void; replace: (path: string) => void
}

/** RepositoryPickerView: where suggestions come from, the search, then the recent or matching repositories. */
export function pickerTree(b: TreeBuilder, model: PickerModel, actions: PickerActions): PluginNode {
  const chooseParent = (title: string, help: string) => b.node('Button', {
    style: 'automatic', disabled: model.isChoosingParent, testID: 'choose-repository-suggestion-parent-button', help
  }, [b.node('Text', { text: title, size: 10, color: 'secondary' })], event => { if (event === 'onPress') actions.chooseParent() }, ['onPress'])

  const content: PluginNode[] = model.parentFolder ? [
    b.node('Stack', { axis: 'h', spacing: 5 }, [
      b.node('Text', {
        // Its natural width, as the native row's: a middle-cut Text shrinks below it on its own when the
        // folder is too long, while a maxWidth would make it share the row's room with the Spacer.
        text: `Suggestions from ${model.parentFolder}`, size: 10, color: 'secondary', lineLimit: 1, truncation: 'middle',
        testID: 'conversation-repository-suggestion-parent', help: model.parentFolder
      }),
      b.node('Spacer', { minLength: 0 }),
      chooseParent('Change…', 'Choose a different repository suggestion folder')
    ])
  ] : [
    b.node('Text', { text: 'Choose a parent folder to find Git repositories.', size: 10, color: 'secondary' }),
    chooseParent('Choose suggestion folder…', 'Choose a folder to find repository suggestions')
  ]
  const rows = model.repositories.length > 0
  // Keyed: the suggestion folder's row above it changes shape as suggestions load, while typing.
  content.push(b.keyed('conversation-repository-search', 'TextField', {
    text: model.search, placeholder: model.placeholder, autoFocus: model.focusesSearch, horizontalArrows: rows,
    testID: 'conversation-repository-search'
  }, [], (event, value) => {
    if (event === 'onChange') actions.search(value ?? '')
    else if (event === 'onSubmit') actions.submit()
    else if (event === 'onArrow' && value) actions.arrow(value)
  }, ['onChange', ...(model.canSubmit ? ['onSubmit'] : []), ...(rows ? ['onArrow'] : [])]))
  if (model.listing === 'recent') {
    content.push(b.node('Text', { text: 'Recent', size: 10, weight: 'semibold', color: 'secondary', testID: 'conversation-repository-recent-header' }))
  }
  if (model.showsList) {
    if (!rows) {
      content.push(b.node('Text', { text: 'No matching repositories.', size: 10, color: 'secondary', testID: 'conversation-repository-empty' }))
    } else {
      content.push(b.node('Scroll', { spacing: 2, lazy: true, testID: 'conversation-repository-list', width: 280, height: Math.min(model.repositories.length * 42, 180) },
        model.repositories.map((path, index) => pickerRow(b, model, path, index === model.highlighted, actions))))
    }
  }
  // Keyed: its id would otherwise follow the number of rows built before it, remounting the picker (and its focus) while typing.
  return b.keyed('conversation-repository-picker', 'Stack', { axis: 'v', spacing: 8, align: 'leading', group: true, testID: 'conversation-repository-picker', width: 280, padding: 12 }, content)
}

const ROW_TEXT_WIDTH = 280 - 2 * 7 - 64

function pickerRow(b: TreeBuilder, model: PickerModel, path: string, highlighted: boolean, actions: PickerActions): PluginNode {
  const name = folderName(path)
  const id = `conversation-repository-${model.listing}-${name}`
  // The keyboard's row shows its buttons without the pointer, and its highlighted button.
  const target = highlighted ? model.keyboardTarget : undefined
  const press = (run: () => void) => (event: string) => { if (event === 'onPress') run() }
  // The inset keeps the buttons clear of the list's overlay scroller.
  return b.node('Overlay', { fillWidth: true, align: 'trailing', offsetX: -16, revealOnHover: target === undefined }, [
    b.node('Button', { fillWidth: true, testID: id, help: `Add ${name} alongside the selected repositories` }, [
      b.node('Panel', { fill: 'accent', fillOpacity: highlighted ? 0.16 : 0, cornerRadius: 5, fillWidth: true, padding: 7 }, [
        // The spacer keeps the text clear of the buttons the hover reveals.
        b.node('Stack', { axis: 'h', spacing: 0 }, [
          b.node('Stack', { axis: 'v', spacing: 2, align: 'leading' }, [
            // Capped to the row's 280 points less its padding and the buttons' 64, so a long path truncates.
            b.node('Text', { text: name, size: 11, weight: 'medium', lineLimit: 1, maxWidth: ROW_TEXT_WIDTH, frameAlign: 'leading' }),
            b.node('Text', { text: path, size: 9, color: 'secondary', lineLimit: 1, maxWidth: ROW_TEXT_WIDTH, frameAlign: 'leading' })
          ]),
          b.node('Spacer', { minLength: 64 })
        ])
      ])
    ], press(() => actions.select(path)), ['onPress']),
    b.node('Stack', { axis: 'h', spacing: 2 }, [
      ...(model.canReplace ? [b.node('Button', {
        emphasis: 4, selected: target === 'replace', testID: `${id}-replace`, label: `Replace with ${name}`,
        help: `Replace the selected repositories with ${name}`
      }, [b.node('Icon', { name: 'repeat', size: 11, weight: 'semibold', color: target === 'replace' ? 'accent' : 'secondary' })],
      press(() => actions.replace(path)), ['onPress'])] : []),
      b.node('Button', {
        emphasis: 4, selected: target === 'add', testID: `${id}-add`, label: `Add ${name}`, help: `Add ${name} alongside the selected repositories`
      }, [b.node('Icon', { name: 'plus', size: 11, weight: 'semibold', color: target === 'add' ? 'accent' : 'secondary' })],
      press(() => actions.select(path)), ['onPress'])
    ])
  ])
}

/** The settings popover's fields: branch, branch-from and merge target (TaskConversationView's edited values). */
export type Field = 'branch' | 'from' | 'to'
export type SettingsState = {
  name: string; worktree: Worktree; worktrees: Worktree[]; readOnly: boolean
  editing?: Field; values: Record<Field, string>; newBranch: string; addingWorktree: boolean
}
export type SettingsActions = {
  pickWorktree: (worktree: Worktree) => void; beginEdit: (field: Field) => void; change: (field: Field, value: string) => void
  save: (field: Field) => void; cancel: () => void; removeWorktree: () => void
  newBranch: (value: string) => void; addWorktree: () => void
}

const worktreeMenuTitle = (worktree: Worktree) => worktree.pullRequestNumber === undefined
  ? worktree.branch : `${worktree.branch} · #${worktree.pullRequestNumber} ${stateOf(worktree)}`

/** repositorySettingsPopover: the worktree's branch settings (locked once started), its pull request, and another worktree. */
export function settingsTree(b: TreeBuilder, state: SettingsState, actions: SettingsActions): PluginNode {
  const { worktree, worktrees, name } = state
  const header: PluginNode[] = [
    b.node('Text', { text: name, size: 15, weight: 'semibold', testID: 'conversation-repository-settings-title', passThrough: true }),
    b.node('Spacer', { minLength: 0 })
  ]
  if (worktrees.length > 1) {
    header.push(b.node('Menu', {
      color: 'secondary', text: worktree.branch, textSize: 12, textWeight: 'medium', indicator: true,
      items: [worktrees.map((item, index) => ({
        id: String(index), title: worktreeMenuTitle(item), testID: `conversation-repository-worktree-${item.branch}`, checked: sameWorktree(item, worktree)
      }))],
      testID: 'conversation-repository-worktree-menu', label: 'Worktree', value: worktree.branch,
      help: `Show the settings of another worktree of ${name}`
    }, [], (event, value) => {
      const picked = event === 'onMenu' && value !== undefined ? worktrees[Number(value)] : undefined
      if (picked) actions.pickWorktree(picked)
    }, ['onMenu']))
  }
  const rowTitle = (title: string) => b.node('Text', { text: title, size: 13, color: 'secondary', width: 96, frameAlign: 'leading', passThrough: true })
  const row = (title: string, field: Field, placeholder: string, identifier: string): PluginNode => {
    const editable = worktree.isPending
    const value = state.values[field]
    if (editable && state.editing === field) {
      return b.node('Stack', { axis: 'h', spacing: 12, minHeight: 34 }, [
        rowTitle(title),
        b.node('Overlay', { align: 'trailing' }, [
          b.node('Stack', { fill: 'primary', fillOpacity: 0.06, cornerRadius: 7, stroke: 'accent', strokeOpacity: 0.8, strokeWidth: 1.5, paddingY: 6, paddingLeading: 9, paddingTrailing: 34 }, [
            b.keyed(identifier, 'TextField', { text: value, placeholder, width: 360 - 2 * 18 - 96 - 12 - 9 - 34, height: 26, autoFocus: true, style: 'plain', size: 13, focusRequest: 1, testID: identifier }, [], (event, text) => {
              if (event === 'onChange') actions.change(field, text ?? '')
              else if (event === 'onSubmit') actions.save(field)
              else if (event === 'onEscape') actions.cancel()
            }, ['onChange', 'onSubmit', 'onEscape'])
          ]),
          b.node('Stack', { paddingTrailing: 5 }, [
            b.node('Button', { testID: `${identifier}-save`, label: `Save ${title}`, help: `Save ${title}` }, [
              b.node('Stack', { fill: 'accent', capsule: true, width: 22, height: 22 }, [b.node('Icon', { name: 'checkmark', size: 11, weight: 'bold', color: 'white' })])
            ], event => { if (event === 'onPress') actions.save(field) }, ['onPress'])
          ])
        ])
      ])
    }
    const shown = value || placeholder
    return b.node('Stack', { axis: 'h', spacing: 12, minHeight: 34 }, [
      rowTitle(title),
      b.node('Stack', { axis: 'h', spacing: 3, fillWidth: true, frameAlign: 'leading', paddingY: 6 }, [
        b.node('Text', { text: shown, size: 13, weight: 'medium', lineLimit: 1, truncation: 'middle', testID: `${identifier}-value`, label: shown, passThrough: true }),
        ...(editable ? [b.node('Button', { testID: `${identifier}-edit`, label: `Edit ${title}`, help: `Edit ${title}` }, [
          b.node('Stack', { width: 22, height: 24 }, [b.node('Icon', { asset: 'EditPencil', color: 'secondary', width: 14, height: 14 })])
        ], event => { if (event === 'onPress') actions.beginEdit(field) }, ['onPress'])] : [])
      ])
    ])
  }
  const details: PluginNode[] = [
    row('Branch name', 'branch', 'auto', 'conversation-repository-branch'),
    row('Branch from', 'from', 'default', 'conversation-repository-branch-from'),
    row('Merge to', 'to', 'default', 'conversation-repository-merge-target')
  ]
  if (worktree.pullRequestNumber !== undefined) {
    const prState = stateOf(worktree)
    const text = `#${worktree.pullRequestNumber} · ${prState}`
    details.push(b.node('Stack', { axis: 'h', spacing: 12, minHeight: 34 }, [
      rowTitle('Pull request'),
      worktree.pullRequestURL
        ? b.node('Link', { url: worktree.pullRequestURL, testID: 'conversation-repository-pull-request', label: text, value: prState, help: `Open pull request #${worktree.pullRequestNumber} on GitHub` }, [
          b.node('Text', { text, size: 13, weight: 'medium', color: 'accent', lineLimit: 1 })
        ])
        : b.node('Text', { text, size: 13, weight: 'medium', lineLimit: 1, testID: 'conversation-repository-pull-request', label: text, value: prState }),
      b.node('Spacer', { minLength: 0 })
    ]))
  }
  const content: PluginNode[] = [
    b.node('Stack', { axis: 'h', spacing: 8 }, header),
    b.node('Stack', { spacing: 8, align: 'leading' }, details)
  ]
  if (!worktree.isPending) {
    content.push(b.node('Text', { text: 'Settings are locked after the task starts.', size: 11, color: 'secondary', testID: 'conversation-repository-settings-locked', passThrough: true }))
  }
  // The chip's remove badge removes every worktree; this removes just the one shown.
  if (worktrees.length > 1 && !state.readOnly) {
    content.push(b.node('Button', {
      style: 'automatic', testID: 'conversation-repository-remove-worktree-button', label: 'Remove worktree',
      help: `Remove the ${worktree.branch} worktree of ${name} from this task`
    }, [b.node('Text', { text: 'Remove worktree', size: 13 })], event => { if (event === 'onPress') actions.removeWorktree() }, ['onPress']))
  }
  if (!state.readOnly) {
    content.push(b.node('Divider'))
    // Another worktree of this repository, on its own branch, for a separate pull request.
    content.push(b.node('Stack', { spacing: 6, align: 'leading' }, [
      b.node('Text', { text: 'Another worktree', size: 11, weight: 'semibold', color: 'secondary', passThrough: true }),
      b.node('Stack', { axis: 'h', spacing: 8 }, [
        b.keyed('conversation-repository-new-worktree-branch', 'TextField', { text: state.newBranch, placeholder: 'Branch (auto)', size: 13, testID: 'conversation-repository-new-worktree-branch' }, [], (event, text) => {
          if (event === 'onChange') actions.newBranch(text ?? '')
          else if (event === 'onSubmit') actions.addWorktree()
        }, ['onChange', 'onSubmit']),
        b.node('Button', {
          style: 'automatic', disabled: state.addingWorktree, testID: 'conversation-repository-add-worktree-button', label: 'Add worktree',
          help: `Add another worktree of ${name} on its own branch`
        }, [state.addingWorktree ? b.node('Spinner', { size: 'small' }) : b.node('Text', { text: 'Add worktree', size: 13 })],
        event => { if (event === 'onPress') actions.addWorktree() }, ['onPress'])
      ])
    ]))
  }
  return b.keyed('conversation-repository-settings', 'Stack', { spacing: 14, align: 'leading', width: 360, frameAlign: 'leading', paddingX: 18, paddingY: 18 }, content)
}

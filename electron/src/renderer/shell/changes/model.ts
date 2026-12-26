/**
 * The task sidebar's Changes section as an atom tree, ported from the built-in ChangesPlugin so it
 * draws the same way: its header (collapse chevron, title, pending count while collapsed, Refresh),
 * the loading, error, empty, merge in progress and too many changes notices, and the folded
 * Viewed section above the Changes section, each grouped by repository when the task has several,
 * with a row per file (its status icon, path, badge and Mark viewed or Mark unviewed). On the
 * sidebar's rail it shows only the pending count. WorkspaceChangeStyle's helpers live here too,
 * for the diff's header.
 */
import type { ChangeEntry, ChangeInventory } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import { TreeBuilder } from '../board/model'

/** Above this many changed files the section shows a notice instead of the list, which would stall layout. */
export const maxRenderedChangeCount = 1000

/** WorkspaceChangeStyle.repositoryLabel: the repository's last two path components. */
export const repositoryLabel = (path: string) => path.split('/').filter(Boolean).slice(-2).join('/')

export function badge(entry: ChangeEntry): string {
  if (entry.statusCode === '??') return 'U'
  if (entry.statusCode.includes('R')) return 'R'
  if (entry.statusCode.includes('A')) return 'A'
  if (entry.statusCode.includes('D')) return 'D'
  if (entry.status === 'conflict') return '!'
  return 'M'
}

export function symbol(status: string): string {
  switch (status) {
    case 'added': case 'untracked': return 'plus.square.fill'
    case 'deleted': return 'minus.square.fill'
    case 'renamed': case 'copied': return 'arrow.turn.up.right'
    case 'conflict': return 'exclamationmark.triangle.fill'
    default: return 'doc.text'
  }
}

export function colorName(status: string): string {
  switch (status) {
    case 'added': case 'untracked': return 'green'
    case 'deleted': case 'conflict': return 'red'
    case 'renamed': case 'copied': return 'orange'
    default: return 'secondary'
  }
}

/** WorkspaceChangeGroup.displayName. */
export const groupName = (entry: ChangeEntry) => entry.group === 'viewed' ? 'reviewed' : 'pending'
/** A file can be listed in both sections at once, so the group is part of its identity. */
export const entryKey = (entry: { group: string; repository: string; path: string }) => `${entry.group}:${entry.repository}:${entry.path}`
/** TaskConversationView.diffBaselineLabel. */
export const baselineLabel = (entry: ChangeEntry) => entry.group === 'unviewed' && entry.hasViewedSnapshot ? 'Since last viewed' : 'Since branch base'

/** WorkspaceChangeStyle.repositoryGroups: by repository, in Finder's order of their paths. */
function repositoryGroups(entries: ChangeEntry[]): { repository: string; entries: ChangeEntry[] }[] {
  const repositories = [...new Set(entries.map(entry => entry.repository))]
    .sort((a, b) => a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' }))
  return repositories.map(repository => ({ repository, entries: entries.filter(entry => entry.repository === repository) }))
}

export type ChangesState = {
  inventory?: ChangeInventory; loadError?: string; collapsed: boolean; viewedExpanded: boolean
  /** The sidebar's narrow rail. */
  rail: boolean
  /** The file the diff shows. */
  openKey?: string
}

export type ChangesActions = {
  toggleCollapsed(): void; toggleViewed(): void; refresh(): void
  open(entry: ChangeEntry): void
  mark(op: 'mark-viewed' | 'mark-unviewed' | 'mark-all-viewed', entry?: ChangeEntry): void
}

export function changesTree(state: ChangesState, actions: ChangesActions): { tree: PluginNode; builder: TreeBuilder } {
  const b = new TreeBuilder()
  const press = (handler: () => void) => (event: string) => { if (event === 'onPress') handler() }
  const { inventory, loadError } = state
  const pending = inventory?.unviewed.length ?? 0

  const notice = (content: PluginNode) => b.node('Stack', { spacing: 0, fillWidth: true, fillHeight: true, padding: 15 }, [
    b.node('Spacer', { minLength: 0 }), content, b.node('Spacer', { minLength: 0 })
  ])

  function mergeNotice(inventory: ChangeInventory): PluginNode {
    const message = `Changes in ${inventory.mergingRepositories.map(repositoryLabel).join(', ')} are hidden until the merge is committed or aborted.`
    return b.node('Stack', { spacing: 8, summary: true, testID: 'workspace-changes-merge-in-progress', label: `Merge in progress. ${message}`, fillWidth: true }, [
      b.node('Icon', { name: 'arrow.triangle.merge', size: 20, color: 'secondary' }),
      b.node('Text', { text: 'Merge in progress', size: 12, weight: 'medium' }),
      b.node('Text', { text: message, size: 10, color: 'secondary', wrap: true, align: 'center' })
    ])
  }

  function header(): PluginNode {
    const label = state.collapsed ? 'Expand changes' : 'Collapse changes'
    return b.node('Stack', { axis: 'h', spacing: 6, group: true, testID: 'workspace-changes-section-header', fillWidth: true, paddingX: 12, paddingY: 8 }, [
      b.node('Button', { testID: 'toggle-workspace-changes-section-button', label, value: state.collapsed ? 'Collapsed' : 'Expanded', help: label, width: 14, height: 24 }, [
        b.node('Icon', { name: state.collapsed ? 'chevron.right' : 'chevron.down', size: 9, weight: 'semibold', color: 'secondary' })
      ], press(actions.toggleCollapsed), ['onPress']),
      b.node('PressArea', { fillWidth: true }, [
        b.node('Stack', { axis: 'h', spacing: 6, fillWidth: true }, [
          b.node('Text', { text: 'Changes', size: 13, weight: 'semibold', testID: 'workspace-changes-title' }),
          ...(state.collapsed && pending > 0 ? [b.node('Text', {
            text: String(pending), size: 10, weight: 'medium', design: 'rounded', color: 'secondary',
            testID: 'collapsed-workspace-changes-section-count', label: `Changes to review: ${pending}`
          })] : []),
          b.node('Spacer', { minLength: 0 })
        ])
      ], event => { if (event === 'onPress') actions.toggleCollapsed() }, ['onPress']),
      b.node('Button', {
        disabled: inventory === undefined && loadError === undefined,
        testID: 'refresh-workspace-changes-button', label: 'Refresh workspace changes', help: 'Refresh workspace changes', width: 24, height: 24
      }, [b.node('Icon', { name: 'arrow.clockwise', size: 11, weight: 'medium' })], press(actions.refresh), ['onPress'])
    ])
  }

  function sectionHeader(viewed: boolean, entries: ChangeEntry[]): PluginNode {
    return b.node('Stack', { axis: 'h', spacing: 7, fillWidth: true, paddingX: 14 }, [
      b.node('Icon', { name: viewed ? 'checkmark.circle.fill' : 'circle.dashed', size: 10, weight: 'semibold', color: viewed ? 'green' : 'secondary' }),
      b.node('Text', { text: viewed ? 'Viewed' : 'Changes', size: 11, weight: 'semibold', lineLimit: 1, testID: viewed ? 'viewed-changes-title' : 'unviewed-changes-title' }),
      b.node('Text', { text: String(entries.length), size: 10, weight: 'medium', design: 'rounded', color: 'secondary' }),
      b.node('Spacer', { minLength: 0 }),
      ...(viewed
        ? [b.node('Icon', { name: state.viewedExpanded ? 'chevron.down' : 'chevron.right', size: 9, weight: 'semibold', color: 'secondary' })]
        : entries.length ? [b.node('Button', { testID: 'mark-all-viewed-button', label: 'Mark all as viewed', help: 'Mark all as viewed', width: 20, height: 18 }, [
          b.node('Icon', { name: 'checklist.checked', size: 11, weight: 'medium', color: 'secondary' })
        ], press(() => actions.mark('mark-all-viewed')), ['onPress'])] : [])
    ])
  }

  function row(entry: ChangeEntry): PluginNode {
    const color = colorName(entry.status)
    const selected = state.openKey === entryKey(entry)
    const viewed = entry.group === 'viewed'
    return b.node('Stack', { axis: 'h', spacing: 2, fillWidth: true, paddingX: 7 }, [
      b.node('Button', {
        testID: `workspace-change-${entry.group}-${entry.path}`,
        label: `${entry.path}, ${entry.status}, ${groupName(entry)}`,
        // The button is one accessibility element, so the name's color is reported here.
        value: entry.isUncommitted ? 'Uncommitted, green' : 'Committed, primary',
        help: `View ${groupName(entry)} diff for ${entry.path}`,
        fillWidth: true
      }, [
        b.node('Stack', { axis: 'h', spacing: 7, fill: 'accent', fillOpacity: selected ? 0.15 : 0, cornerRadius: 5, fillWidth: true, paddingX: 8, paddingY: 5 }, [
          b.node('Icon', { name: symbol(entry.status), size: 10, weight: 'medium', color, width: 12 }),
          b.node('Text', { text: entry.path, size: 10, design: 'monospaced', color: entry.isUncommitted ? 'green' : 'primary', lineLimit: 1, truncation: 'middle' }),
          b.node('Spacer', { minLength: 0 }),
          b.node('Text', { text: badge(entry), size: 9, weight: 'medium', design: 'monospaced', color })
        ])
      ], press(() => actions.open(entry)), ['onPress']),
      viewed
        ? b.node('Button', { testID: `mark-unviewed-${entry.path}`, label: `Mark ${entry.path} as unviewed`, help: 'Mark as unviewed', width: 20, height: 22 }, [
          b.node('Icon', { name: 'arrow.uturn.backward.circle', size: 11, weight: 'medium', color: 'secondary' })
        ], press(() => actions.mark('mark-unviewed', entry)), ['onPress'])
        : b.node('Button', { testID: `mark-viewed-${entry.path}`, label: `Mark ${entry.path} as viewed`, help: 'Mark as viewed', width: 20, height: 22 }, [
          b.node('Icon', { name: 'checkmark.circle', size: 11, weight: 'medium', color: 'secondary' })
        ], press(() => actions.mark('mark-viewed', entry)), ['onPress'])
    ])
  }

  /** A section's header and rows, laid out by the list itself rather than a Stack of their own. */
  function section(viewed: boolean, entries: ChangeEntry[], inventory: ChangeInventory): PluginNode[] {
    const nodes: PluginNode[] = [viewed
      // The Viewed section starts folded; its whole header unfolds it.
      ? b.node('PressArea', { testID: 'viewed-changes-section', fillWidth: true }, [sectionHeader(true, entries)],
        event => { if (event === 'onPress') actions.toggleViewed() }, ['onPress'])
      : b.node('Stack', { group: true, testID: 'unviewed-changes-section', fillWidth: true }, [sectionHeader(false, entries)])]
    if (viewed && !state.viewedExpanded) return nodes
    if (!entries.length) return [...nodes, b.node('Text', { text: 'No files', size: 10, color: 'tertiary', paddingX: 31, paddingY: 3 })]
    const showsRepositories = new Set([...inventory.unviewed, ...inventory.viewed].map(entry => entry.repository)).size > 1
    for (const group of repositoryGroups(entries)) {
      if (showsRepositories) {
        const label = repositoryLabel(group.repository)
        nodes.push(b.node('Text', { text: label, size: 10, weight: 'medium', color: 'secondary', lineLimit: 1, truncation: 'middle', testID: `workspace-repository-${label}`, paddingX: 17, paddingY: 2 }))
      }
      nodes.push(...group.entries.map(row))
    }
    return nodes
  }

  function content(): PluginNode {
    if (loadError !== undefined) {
      return b.node('Stack', { spacing: 8, align: 'leading', group: true, testID: 'workspace-changes-error', fillWidth: true, padding: 12 }, [
        b.node('Label', { text: "Couldn't read Git changes", icon: 'exclamationmark.triangle.fill', size: 11, weight: 'medium', color: 'red' }),
        b.node('Text', { text: loadError, size: 10, color: 'secondary', wrap: true }),
        b.node('Button', { style: 'automatic', testID: 'retry-workspace-changes-button', label: 'Retry', help: 'Retry' }, [
          b.node('Text', { text: 'Retry', size: 11, weight: 'medium' })
        ], press(actions.refresh), ['onPress'])
      ])
    }
    if (!inventory) {
      return notice(b.node('Stack', { spacing: 6, summary: true, testID: 'workspace-changes-loading', label: 'Checking folders…' }, [
        b.node('Spinner', { size: 'small' }), b.node('Text', { text: 'Checking folders…', size: 11 })
      ]))
    }
    const empty = !inventory.unviewed.length && !inventory.viewed.length
    if (empty && inventory.mergingRepositories.length) return notice(mergeNotice(inventory))
    if (empty) {
      return notice(b.node('Stack', { spacing: 8, group: true, testID: 'workspace-changes-empty', fillWidth: true }, [
        b.node('Icon', { name: 'checkmark.circle', size: 20, color: 'secondary' }),
        b.node('Text', { text: 'No changes', size: 12, weight: 'medium' }),
        b.node('Text', { text: "Changes in Git repositories under this task's folders will appear here.", size: 10, color: 'secondary', wrap: true, align: 'center' })
      ]))
    }
    const count = inventory.unviewed.length + inventory.viewed.length
    if (count > maxRenderedChangeCount) {
      const message = `${count} changed files is more than the ${maxRenderedChangeCount} this list shows. Check for files that should be ignored, such as build output.`
      return notice(b.node('Stack', { spacing: 8, summary: true, testID: 'workspace-changes-too-many', label: `Too many changes to list. ${message}`, fillWidth: true }, [
        b.node('Icon', { name: 'exclamationmark.triangle', size: 20, color: 'secondary' }),
        b.node('Text', { text: 'Too many changes to list', size: 12, weight: 'medium' }),
        b.node('Text', { text: message, size: 10, color: 'secondary', wrap: true, align: 'center' })
      ]))
    }
    return b.node('Scroll', { spacing: 4, lazy: true, testID: 'workspace-changes-list', fillWidth: true, fillHeight: true }, [
      b.node('Spacer', { minLength: 8 }),
      ...(inventory.mergingRepositories.length ? [b.node('Stack', { fillWidth: true, paddingX: 14 }, [mergeNotice(inventory)]), b.node('Spacer', { minLength: 7 })] : []),
      ...section(true, inventory.viewed, inventory),
      b.node('Spacer', { minLength: 7 }),
      ...section(false, inventory.unviewed, inventory),
      b.node('Spacer', { minLength: 8 })
    ])
  }

  const tree = state.rail
    ? b.node('Stack', { spacing: 0 }, pending > 0 ? [b.node('Text', {
      text: String(pending), size: 10, weight: 'medium', design: 'rounded', color: 'secondary',
      testID: 'collapsed-task-sidebar-count', label: `Changes to review: ${pending}`
    })] : [])
    : b.node('Stack', { spacing: 0, fillWidth: true, fillHeight: !state.collapsed }, [header(), ...(state.collapsed ? [] : [content()])])
  return { tree, builder: b }
}

import type { PluginNode } from '../../atoms/types'
import type { TreeBuilder } from '../board/model'
import { leadingMenu, type Badge, type Empty, type Group, type PageModel, type Row } from './model'

/**
 * The Skills page's header (with its Skills | Rules | MCP tabs) and skill gallery as atom trees,
 * composed as the native SkillsPageHeader and SkillGalleryView compose them and as the catalog's
 * SkillsPage.js does, from the same display model (model.ts). The page (SkillsPage.svelte) owns
 * the state and passes what each control does.
 */

export type GalleryActions = {
  back: () => void; selectKind: (kind: string) => void; jump: (group: string) => void; search: (text: string) => void
  newSkill: () => void; fixSelected: () => void; deleteSelected: () => void; endSelection: () => void
  press: (id: string) => void; longPress: (id: string) => void; fix: (id: string) => void; toggleGroup: (group: string) => void
  menu: (id: string, item: string) => void
}

/** A node whose events each run their own action. */
export function act(b: TreeBuilder, type: string, props: Record<string, unknown>, children: PluginNode[],
  events: Record<string, (value?: string) => void>, key?: string): PluginNode {
  const handler = (event: string, value?: string) => events[event]?.(value)
  return key ? b.keyed(key, type, props, children, handler, Object.keys(events)) : b.node(type, props, children, handler, Object.keys(events))
}

export const text = (b: TreeBuilder, value: string, props: Record<string, unknown> = {}) => b.node('Text', { text: value, ...props })
const present = (nodes: (PluginNode | null | undefined | false)[]) => nodes.filter((node): node is PluginNode => !!node)

/** The page's icon, the kind tabs in the title's place, and the close button. */
export function header(b: TreeBuilder, model: { prefix?: string; title: string; kind: string; kinds: { value: string; label: string }[]; selecting: boolean; panelOpen: boolean },
  on: { back: () => void; selectKind: (kind: string) => void }): PluginNode {
  const prefix = model.prefix ?? ''
  return b.node('Stack', { axis: 'h', spacing: 10, paddingX: 20, paddingY: 12 }, [
    b.node('Stack', {
      fill: 'accent', fillOpacity: 0.14, cornerRadius: 7, summary: true, width: 26, height: 26,
      testID: prefix + 'skills-title', label: model.title, help: model.title
    }, [b.node('Icon', { name: 'sparkles', size: 13, weight: 'semibold', color: 'accent' })]),
    act(b, 'Segmented', {
      options: model.kinds, selected: model.kind, disabled: model.selecting || model.panelOpen, testID: prefix + 'skills-kind-picker', label: 'Show',
      help: 'Show skills, the rule files agents follow on every turn, or the MCP servers that give them tools'
    }, [], { onChange: value => { if (value) on.selectKind(value) } }),
    b.node('Spacer'),
    // Escape closes the page while no panel or selection takes it (the native button's "cancel"
    // shortcut). The page's single Escape handler owns the key, so the hint names it here.
    act(b, 'Button', { testID: prefix + 'skills-back-button', label: 'Close', help: model.panelOpen || model.selecting ? 'Close' : 'Close (Esc)' }, [
      b.node('Stack', { fill: 'primary', fillOpacity: 0.07, capsule: true, width: 22, height: 22 }, [
        b.node('Icon', { name: 'xmark', size: 9, weight: 'bold', color: 'secondary' })
      ])
    ], { onPress: on.back })
  ])
}

/** The anchors that scroll the list to a group; they are not tabs. */
export function anchorBar(b: TreeBuilder, testID: string, anchorPrefix: string, groups: { value: string; label: string; count: number }[], jump: (value: string) => void): PluginNode {
  return b.node('Stack', { axis: 'h', spacing: 6, group: true, testID, label: 'Jump to' }, groups.map(group =>
    act(b, 'Button', { testID: anchorPrefix + group.value, label: group.label, help: 'Scroll to ' + group.label }, [
      b.node('Stack', { axis: 'h', spacing: 5, fill: 'primary', fillOpacity: 0.06, capsule: true, paddingX: 10, paddingY: 4 }, [
        text(b, group.label, { size: 11, weight: 'medium' }),
        text(b, String(group.count), { size: 11, color: 'secondary', monospacedDigits: true })
      ])
    ], { onPress: () => jump(group.value) })))
}

/** The search field: a magnifying glass and a plain field on a light rounded fill. */
export function searchField(b: TreeBuilder, value: string, placeholder: string, testID: string, change: (text: string) => void): PluginNode {
  return b.node('Stack', { axis: 'h', spacing: 6, fill: 'primary', fillOpacity: 0.05, cornerRadius: 7, fillWidth: true, paddingX: 8, paddingY: 5 }, [
    b.node('Icon', { name: 'magnifyingglass', size: 11, color: 'secondary' }),
    act(b, 'TextField', { text: value, placeholder, style: 'plain', testID, fillWidth: true }, [], { onChange: next => change(next ?? '') }, `search:${testID}`)
  ])
}

function toolbar(b: TreeBuilder, model: PageModel, on: GalleryActions): PluginNode[] {
  const prefix = model.prefix
  const children = model.selection != null ? [b.node('Spacer'), selectionActions(b, model, on)] : [
    searchField(b, model.search, 'Search skills', prefix + 'skills-search', on.search),
    act(b, 'Button', { style: 'bordered', controlSize: 'small', testID: prefix + 'new-skill-button', help: 'Create a skill that both Claude and Codex can use' },
      [b.node('Label', { text: 'New Skill', icon: 'plus' })], { onPress: on.newSkill })
  ]
  return [
    b.node('Stack', { axis: 'h', spacing: 8, paddingX: 20, fillWidth: true }, children),
    b.node('Stack', { axis: 'h', spacing: 8, paddingX: 20, paddingY: 12 }, [anchorBar(b, prefix + 'skills-tab-picker', prefix + 'skills-anchor-', model.groups, on.jump), b.node('Spacer')])
  ]
}

function selectionActions(b: TreeBuilder, model: PageModel, on: GalleryActions): PluginNode {
  const prefix = model.prefix
  return b.node('Stack', { axis: 'h', spacing: 6 }, [
    text(b, model.selectionCount, { size: 12, color: 'secondary', monospacedDigits: true, testID: prefix + 'skills-selection-count' }),
    act(b, 'Button', {
      style: 'bordered', disabled: !model.canFixSelection || model.isFixing, controlSize: 'small', testID: prefix + 'skills-fix-selected',
      help: 'Open a task whose agent fixes the selected conflicting or invalid skills'
    }, [b.node('Label', { text: 'Fix', icon: 'wand.and.stars' })], { onPress: on.fixSelected }),
    act(b, 'Button', {
      style: 'bordered', disabled: (model.selection ?? []).length === 0, controlSize: 'small', destructive: true, testID: prefix + 'skills-delete-selected',
      help: 'Delete the selected skills from disk'
    }, [b.node('Label', { text: 'Delete', icon: 'trash' })], { onPress: on.deleteSelected }),
    act(b, 'Button', { style: 'bordered', controlSize: 'small', testID: prefix + 'skills-selection-done', help: 'Stop selecting skills' },
      [text(b, 'Done')], { onPress: on.endSelection })
  ])
}

export const emptyState = (b: TreeBuilder, testID: string, empty: Empty) => text(b, empty.text, { size: 12, color: 'secondary', paddingX: 4, testID })

export function badge(b: TreeBuilder, value: Badge, testID?: string): PluginNode {
  return b.node('Stack', { fill: value.color, fillOpacity: 0.12, capsule: true, paddingX: 6, paddingY: 2, fixedSize: true, testID }, [
    b.node('Label', { text: value.text, icon: value.icon, size: 10, weight: 'medium', color: value.color })
  ])
}

function controls(b: TreeBuilder, model: PageModel, row: Row, on: GalleryActions): PluginNode[] {
  const prefix = model.prefix, name = row.name
  return present([
    row.fixable && act(b, 'Button', {
      style: 'bordered', disabled: model.isFixing, controlSize: 'small', testID: prefix + 'skill-fix-' + name, help: 'Open a task whose agent fixes ' + name
    }, [b.node('Label', { text: 'Fix', icon: 'wand.and.stars' })], { onPress: () => on.fix(row.id) }),
    act(b, 'Menu', {
      icon: 'ellipsis', size: 12, weight: 'semibold',
      items: [leadingMenu(row), ...row.menu].map(group => group.map(item => ({ ...item, testID: prefix + item.testID }))),
      testID: prefix + 'skill-actions-' + name, label: 'Actions for ' + name, help: 'More actions for ' + name, width: 22, height: 22
    }, [], { onMenu: item => { if (item) on.menu(row.id, item) } })
  ])
}

/** A skill's details, shown beside its row while the pointer rests on it. */
function hint(b: TreeBuilder, model: PageModel, row: Row): PluginNode {
  const prefix = model.prefix, name = row.name
  const badges = [...(row.flag ? [badge(b, row.flag)] : []), ...row.badges.map(each => badge(b, each, prefix + each.testID))]
  return b.node('Stack', { axis: 'v', spacing: 6, align: 'leading', group: true, testID: prefix + 'skill-hint-' + name }, present([
    text(b, name, { size: 13, weight: 'semibold' }),
    row.description != null && text(b, row.description, { size: 12, color: 'secondary', wrap: true, testID: prefix + 'skill-description-' + name }),
    badges.length > 0 && b.node('Stack', { axis: 'h', spacing: 4 }, badges),
    // Its own line, so the command never wraps beside the chips.
    row.command && badge(b, row.command, prefix + row.command.testID),
    row.issue != null && text(b, row.issue, { size: 11, color: 'orange', wrap: true, testID: prefix + 'skill-issue-' + name }),
    text(b, row.location, { size: 10, color: 'tertiary', wrap: true, testID: prefix + 'skill-location-' + name })
  ]))
}

function rowNode(b: TreeBuilder, model: PageModel, row: Row, on: GalleryActions): PluginNode {
  const prefix = model.prefix, name = row.name
  const selecting = model.selection != null
  const selected = selecting && model.selection!.includes(row.id)
  const content = present([
    selecting && row.editable && b.node('Icon', {
      name: selected ? 'checkmark.circle.fill' : 'circle', size: 14, color: selected ? 'accent' : 'secondary',
      testID: prefix + 'skill-select-' + name, label: selected ? 'Selected' : 'Not selected'
    }),
    // Who can use the skill leads its name; its warning follows it.
    row.provider && b.node('Icon', {
      name: row.provider.icon, asset: row.provider.asset, size: 11, color: row.provider.color, width: 12, height: 12,
      testID: prefix + row.provider.testID, label: row.provider.label, help: row.provider.label
    }),
    text(b, name, { size: 13, weight: 'medium', lineLimit: 1, testID: prefix + 'skill-name-' + name }),
    row.flag && b.node('Icon', { name: row.flag.icon, size: 11, color: row.flag.color, testID: prefix + row.flag.testID, label: row.flag.text, help: row.flag.text }),
    b.node('Spacer', { minLength: 8 })
  ])
  // A press and hold starts selecting; a click opens the skill, or selects while selecting.
  const children = [
    act(b, 'PressArea', {
      pointer: selecting ? row.editable : row.opensOnClick, testID: prefix + 'skill-text-' + name, label: row.enabled ? name : name + ', off', hint: row.description
    }, [b.node('Stack', { axis: 'h', spacing: 8 }, content)], { onPress: () => on.press(row.id), onLongPress: () => on.longPress(row.id) }),
    ...(selecting ? [] : controls(b, model, row, on))
  ]
  return act(b, 'Popover', { isPresented: false, arrowEdge: 'leading', width: 200, inset: 12, hover: true }, [
    // As in the native gallery, the highlight changes behind the mounted press area.
    b.node('Overlay', { behind: true, group: false, opacity: row.enabled ? 1 : 0.45 }, present([
      b.node('Stack', { axis: 'h', spacing: 8, group: true, testID: prefix + 'skill-row-' + name, fillWidth: true, paddingX: 12, paddingY: 6 }, children),
      selected && b.node('Stack', { fillWidth: true, fillHeight: true, passThrough: true, decorative: true }, [
        b.node('Stack', { fill: 'accent', fillOpacity: 0.12, fillWidth: true, fillHeight: true })
      ])
    ])),
    hint(b, model, row)
  ], { onDismiss: () => {} })
}

/** Rows on one rounded card, divided. */
export function card(b: TreeBuilder, rows: PluginNode[]): PluginNode {
  const children: PluginNode[] = []
  rows.forEach((row, index) => { if (index > 0) children.push(b.node('Divider')); children.push(row) })
  return b.node('Stack', { axis: 'v', spacing: 0, align: 'leading', fill: 'panel', cornerRadius: 10, stroke: 'primary', strokeOpacity: 0.08, fillWidth: true }, children)
}

/** A group's name and count in one button with a chevron that collapses it, and its intro on hover. */
export function groupHeader(b: TreeBuilder, prefix: string, group: { value: string; label: string; count: number; intro: string; loading?: boolean; collapsed?: boolean },
  toggle?: (value: string) => void): PluginNode {
  const title = b.node('Stack', { axis: 'h', spacing: 6 }, [
    text(b, group.label.toUpperCase(), { size: 11, weight: 'semibold', color: 'secondary', tracking: 0.6 }),
    text(b, String(group.count), { size: 11, color: 'tertiary', monospacedDigits: true })
  ])
  return b.node('Stack', { axis: 'h', spacing: 6, paddingX: 4 }, present([
    toggle ? act(b, 'Button', {
      testID: prefix + 'collapse-' + group.value, label: group.label, value: group.collapsed ? 'Collapsed' : 'Expanded',
      help: (group.collapsed ? 'Show ' : 'Hide ') + group.label
    }, [b.node('Stack', { axis: 'h', spacing: 6 }, [
      b.node('Icon', { name: group.collapsed ? 'chevron.right' : 'chevron.down', size: 9, weight: 'bold', color: 'tertiary', width: 10 }), title
    ])], { onPress: () => toggle(group.value) }) : title,
    group.loading && b.node('Spinner', { size: 'mini', testID: prefix + group.value + '-loading' }),
    b.node('Spacer'),
    act(b, 'Popover', { isPresented: false, arrowEdge: 'bottom', width: 240, inset: 12, hover: true }, [
      b.node('Icon', { name: 'info.circle', size: 11, color: 'tertiary', testID: prefix + 'intro-' + group.value, label: 'About ' + group.label, hint: group.intro }),
      text(b, group.intro, { size: 12, color: 'secondary', wrap: true, testID: prefix + 'intro-' + group.value + '-hint' })
    ], { onDismiss: () => {} })
  ]))
}

function groupNode(b: TreeBuilder, model: PageModel, group: Group, on: GalleryActions): PluginNode {
  const prefix = model.prefix
  const children = [groupHeader(b, prefix + 'skills-', group, on.toggleGroup)]
  if (!group.collapsed && group.empty) children.push(emptyState(b, prefix + 'skills-empty-' + group.empty.key, group.empty))
  if (!group.collapsed) for (const section of group.sections) {
    if (section.title != null) children.push(text(b, section.title, { size: 12, weight: 'semibold', paddingX: 4, testID: prefix + 'skills-repo-section-' + section.title }))
    if (section.empty) children.push(emptyState(b, prefix + 'skills-empty-' + section.empty.key, section.empty))
    if (section.rows.length > 0) children.push(card(b, section.rows.map(row => rowNode(b, model, row, on))))
  }
  return b.node('Stack', { axis: 'v', spacing: 8, align: 'leading', group: true, scrollID: group.value, testID: prefix + 'skills-group-' + group.value, label: group.label, fillWidth: true }, children)
}

/** The gallery below the header: the toolbar and anchors, any error, then the scrolling groups and their footnote. */
export function gallery(b: TreeBuilder, model: PageModel, on: GalleryActions): PluginNode {
  const prefix = model.prefix
  const content = !model.loaded
    ? [b.node('Stack', { axis: 'h' }, [b.node('Spacer'), b.node('Spinner', { size: 'regular', testID: prefix + 'skills-loading' }), b.node('Spacer')])]
    : [...model.groups.map(group => groupNode(b, model, group, on)),
      text(b, model.selection != null ? model.selectingHint : model.hint, { size: 10, color: 'tertiary', paddingX: 4, testID: prefix + 'skills-provider-timing' })]
  return b.keyed(prefix + 'skills-gallery', 'Stack', { axis: 'v', spacing: 0, align: 'leading', fillWidth: true, fillHeight: true }, present([
    ...toolbar(b, model, on),
    model.error != null && text(b, model.error, { size: 12, color: 'red', testID: prefix + 'skills-error', fillWidth: true, paddingX: 20, paddingY: 4 }),
    b.node('Divider'),
    // Keyed, so the list keeps its scroll position and its last scroll request while sections
    // expand and collapse ahead of it in the build order.
    b.keyed(prefix + 'skills-list', 'Scroll', { spacing: 18, inset: 20, scrollTo: model.scrollTo, scrollRequest: model.scrollRequest, testID: prefix + 'skills-list' }, content)
  ]))
}

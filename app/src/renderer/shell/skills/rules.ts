import type { PluginNode } from '../../atoms/types'
import type { TreeBuilder } from '../board/model'
import type { RuleCatalog, RuleRecord, RuleRepository } from '../../../skills-types'
import { act, anchorBar, badge, card, groupHeader, searchField, text } from './gallery'
import { basename, providerMark, providerNames } from './model'
import { button, documentBody, documentHeader, documentTabs, footer, panel, type DocumentTab } from './panels'

/**
 * The Rules tab's atom trees (RulesSectionView in RulesPageView.swift and its CatalogRows):
 * the search and New Rule, the Repo | Global | Managed anchors, one sectioned list of rule rows
 * whose details show in a hover hint, and the rule editor and New Rule panels. The section
 * (RulesSection.svelte) owns the state and passes what each control does.
 */

const present = (nodes: (PluginNode | null | undefined | false)[]) => nodes.filter((node): node is PluginNode => !!node)

/**
 * A builder whose nodes keep their IDs across rebuilds as long as the nodes built through it
 * stay the same: a rule turned off or linked changes only its own row's nodes, so the other rows
 * (and an open hint or menu) are not remounted when the catalog reloads.
 */
function scoped(b: TreeBuilder, scope: string): TreeBuilder {
  let index = 0
  const child = Object.create(b) as TreeBuilder
  child.node = (type, props, children, handler, events) => b.keyed(`${scope}#${index++}`, type, props, children, handler, events)
  return child
}

/** A rule's name is a path, so a repository rule is told apart by its repository, and one named by a full path uses its ID. */
export function ruleKey(rule: RuleRecord): string {
  if (rule.scope === 'repo' && rule.repositoryPath) return basename(rule.repositoryPath) + ':' + rule.name
  return rule.name.startsWith('/') ? rule.id : rule.name
}

export const ruleLayoutName: Record<string, string> = {
  agents: 'AGENTS.md', agentsOverride: 'AGENTS.override.md', claude: 'CLAUDE.md', claudeLocal: 'CLAUDE.local.md', claudeRule: '.claude/rules',
  sharedGlobal: '~/.agents/AGENTS.md', codexGlobal: 'Codex AGENTS.md', codexGlobalOverride: 'Codex AGENTS.override.md',
  claudeGlobal: 'Claude CLAUDE.md', claudeGlobalRule: 'Claude rules', claudeManaged: 'Managed CLAUDE.md'
}

/** ByteCountFormatter's file style: decimal units, whole bytes and kilobytes. */
export function fileSize(bytes: number): string {
  if (bytes === 0) return 'Zero KB'
  if (bytes === 1) return '1 byte'
  if (bytes < 1000) return `${bytes} bytes`
  if (bytes < 1_000_000) return `${Math.round(bytes / 1000)} KB`
  const unit = bytes < 1e9 ? ['MB', 1e6] as const : ['GB', 1e9] as const
  return `${Number((bytes / unit[1]).toFixed(1))} ${unit[0]}`
}

/** The rules whose path or summary contains the search, ignoring case. */
export function filtered(rules: RuleRecord[], search: string): RuleRecord[] {
  const query = search.trim().toLowerCase()
  return query ? rules.filter(rule => rule.name.toLowerCase().includes(query) || rule.summary.toLowerCase().includes(query)) : rules
}

export type RulesActions = {
  search: (text: string) => void; newRule: () => void; jump: (section: string) => void; open: (rule: RuleRecord) => void
  fix: (rule: RuleRecord) => void; toggle: (rule: RuleRecord) => void; menu: (rule: RuleRecord, item: string) => void
}

export type RulesState = { catalog?: RuleCatalog; search: string; error?: string; scrollTo?: string; scrollRequest: number; isFixing: boolean; enabled: (rule: RuleRecord) => boolean }

const note = (b: TreeBuilder, value: string, testID: string) => text(b, value, { size: 12, color: 'secondary', paddingX: 4, testID })
const detail = (b: TreeBuilder, value: string, testID: string, color = 'secondary', wrap = true) => text(b, value, { size: 11, color, wrap: wrap || undefined, testID })
const chip = (b: TreeBuilder, value: string, icon: string, color: string, testID: string) => badge(b, { text: value, icon, color, testID }, testID)

/** A rule's details: its summary, what it applies to, any problem, and where it lives. */
function hint(b: TreeBuilder, rule: RuleRecord, key: string, enabled: boolean): PluginNode {
  const symlinked = rule.locations.some(location => location.isSymlink)
  const always = !enabled && rule.alwaysOnFor.length > 0
  return b.node('Stack', { axis: 'v', spacing: 6, align: 'leading', group: true, testID: `rule-hint-${key}` }, present([
    text(b, rule.name, { size: 13, weight: 'semibold' }),
    rule.summary !== '' && text(b, rule.summary, { size: 12, color: 'secondary', wrap: true, testID: `rule-summary-${key}` }),
    b.node('Stack', { axis: 'h', spacing: 4 }, present([
      rule.paths.length > 0 && chip(b, rule.paths.join(', '), 'scope', 'purple', `rule-paths-${key}`),
      // Linked when Playhouse's symlinks make it work outside Playhouse; a file both CLIs already read needs no link.
      rule.availableOutsidePlayhouse && symlinked && chip(b, 'Linked', 'link', 'blue', `rule-linked-${key}`),
      rule.availableOutsidePlayhouse && !symlinked && chip(b, 'Both CLIs', 'checkmark.seal', 'blue', `rule-native-${key}`)
    ])),
    rule.issue != null && detail(b, rule.issue, `rule-issue-${key}`, 'orange'),
    always
      ? detail(b, `${providerNames(rule.alwaysOnFor)} still ${rule.alwaysOnFor.length === 1 ? 'reads' : 'read'} this file itself, so turning it off applies to the other agents only.`,
        `rule-always-on-${key}`, 'orange')
      : rule.sharedWith.length > 0 && detail(b, `Playhouse shares it with ${providerNames(rule.sharedWith)}.`, `rule-shared-${key}`, 'secondary', false),
    text(b, rule.locations.map(location => ruleLayoutName[location.layout] ?? location.layout).join(' · ') + ' · ' + fileSize(rule.byteCount),
      { size: 10, color: 'tertiary', wrap: true, testID: `rule-location-${key}` })
  ]))
}

function menuItems(rule: RuleRecord, key: string) {
  const items = [[
    { id: 'edit', title: rule.editable ? 'Edit…' : 'View…', help: rule.editable ? 'Edit the rule file' : 'Read the rule file', testID: `rule-edit-${key}` },
    { id: 'reveal', title: 'Reveal in Finder', help: 'Show the rule file in Finder', testID: `rule-reveal-${key}` }
  ]] as { id: string; title: string; help: string; destructive?: boolean; testID: string }[][]
  if (rule.editable) {
    if (rule.locations.some(location => location.isSymlink)) {
      items.push([{ id: 'unlink', title: 'Remove Outside Link', help: 'Remove the symlink; Playhouse sessions still share the rule', testID: `rule-unlink-${key}` }])
    } else if (rule.linkable) {
      items.push([{ id: 'link', title: 'Make Available Outside Playhouse…', help: 'Write a symlink so the claude and codex CLIs read the rule on their own', testID: `rule-link-${key}` }])
    }
    items.push([{ id: 'delete', title: 'Delete…', destructive: true, help: 'Delete the rule file from disk', testID: `rule-delete-${key}` }])
  }
  return items
}

/** A rule on one line: who follows it, its name, a mark when it has a problem, then its Fix, switch and actions. */
function row(parent: TreeBuilder, state: RulesState, rule: RuleRecord, on: RulesActions): PluginNode {
  const b = scoped(parent, `rule:${rule.id}`)
  const key = ruleKey(rule)
  const enabled = state.enabled(rule)
  const mark = providerMark(rule.providers, `rule-provider-${key}`)
  const lead = present([
    mark && b.node('Icon', { name: mark.icon, asset: mark.asset, size: 11, color: mark.color, width: 12, height: 12, testID: mark.testID, label: mark.label, help: mark.label }),
    text(b, rule.name, { size: 13, weight: 'medium', lineLimit: 1, truncation: 'middle', testID: `rule-name-${key}` }),
    rule.issue != null && b.node('Icon', { name: 'exclamationmark.triangle.fill', size: 11, color: 'orange', testID: `rule-problem-${key}`, label: 'Problem', help: 'Problem' }),
    b.node('Spacer', { minLength: 8 })
  ])
  const controls = present([
    rule.issue != null && rule.editable && act(b, 'Button', {
      style: 'automatic', disabled: state.isFixing, controlSize: 'small', testID: `rule-fix-${key}`, help: `Open a task whose agent fixes ${rule.name}`
    }, [b.node('Label', { text: 'Fix', icon: 'wand.and.stars' })], { onPress: () => on.fix(rule) }),
    rule.scope !== 'managed' && act(b, 'Toggle', {
      isOn: enabled, size: 'mini', testID: `rule-toggle-${key}`, label: `${rule.name} enabled`,
      help: enabled ? 'Turn the rule off in Playhouse sessions' : 'Turn the rule on in Playhouse sessions'
    }, [], { onToggle: () => on.toggle(rule) }),
    act(b, 'Menu', {
      icon: 'ellipsis', size: 13, weight: 'semibold', items: menuItems(rule, key), testID: `rule-actions-${key}`,
      label: `Actions for ${rule.name}`, help: `More actions for ${rule.name}`, width: 24, height: 24
    }, [], { onMenu: item => { if (item) on.menu(rule, item) } })
  ])
  return act(b, 'Popover', { isPresented: false, arrowEdge: 'trailing', width: 320, inset: 12, hover: true }, [
    b.node('Stack', { axis: 'h', spacing: 8, group: true, testID: `rule-row-${key}`, fillWidth: true, paddingX: 12, paddingY: 6 }, [
      act(b, 'PressArea', { pointer: true, hint: rule.summary }, [b.node('Stack', { axis: 'h', spacing: 8 }, lead)], { onPress: () => on.open(rule) }),
      ...controls
    ]),
    hint(b, rule, key, enabled)
  ], { onDismiss: () => {} })
}

const rows = (b: TreeBuilder, scope: string, state: RulesState, rules: RuleRecord[], on: RulesActions) =>
  rules.length > 0 ? [card(scoped(b, `rules-card:${scope}`), rules.map(rule => row(b, state, rule, on)))] : []

function group(parent: TreeBuilder, anchor: { value: string; label: string; count: number }, intro: string, content: PluginNode[]): PluginNode {
  const b = scoped(parent, `rules-group:${anchor.value}`)
  return b.node('Stack', {
    axis: 'v', spacing: 8, align: 'leading', group: true, scrollID: anchor.value, testID: `rules-group-${anchor.value}`, label: anchor.label, fillWidth: true
  }, [groupHeader(b, 'rules-', { ...anchor, intro }), ...content])
}

export function rulesTree(root: TreeBuilder, state: RulesState, on: RulesActions): PluginNode {
  const { catalog, search } = state
  const b = scoped(root, 'rules-page')
  const anchors = [
    { value: 'repo', label: 'Repo', count: (catalog?.repositories ?? []).reduce((sum, section) => sum + filtered(section.rules, search).length, 0) },
    { value: 'global', label: 'Global', count: filtered(catalog?.global ?? [], search).length },
    { value: 'managed', label: 'Managed', count: filtered(catalog?.managed ?? [], search).length }
  ]
  let content: PluginNode[]
  if (catalog) {
    const repo: PluginNode[] = catalog.repositories.length === 0 ? [note(scoped(root, 'rules-empty-repo'), 'This task has no repositories.', 'rules-empty-repo')] : []
    for (const section of catalog.repositories) {
      const shown = filtered(section.rules, search)
      const heading = scoped(root, `rules-repo-section:${section.rootPath}`)
      repo.push(text(heading, section.name, { size: 12, weight: 'semibold', paddingX: 4, testID: `rules-repo-section-${section.name}` }))
      if (shown.length === 0) repo.push(note(heading, section.rules.length === 0 ? `No rules in ${section.name}.` : 'No matching rules.', `rules-empty-${section.name}`))
      repo.push(...rows(root, `repo:${section.rootPath}`, state, shown, on))
    }
    const global = filtered(catalog.global, search)
    const managed = filtered(catalog.managed, search)
    content = [
      group(root, anchors[0], "Rules in the task's repositories: AGENTS.md, CLAUDE.md, CLAUDE.local.md and .claude/rules. Playhouse shares each one with the agent that would not read it on its own.", repo),
      group(root, anchors[1], 'Your rules for every repository. New global rules go in ~/.agents/AGENTS.md, which Playhouse shares with both agents, like ~/.agents/skills.', [
        ...(global.length === 0 ? [note(scoped(root, 'rules-empty-global'), catalog.global.length === 0 ? 'No global rules.' : 'No matching rules.', 'rules-empty-global')] : []),
        ...rows(root, 'global', state, global, on)
      ]),
      group(root, anchors[2], "Your organization's managed CLAUDE.md. Claude Code always follows it, and it can't be edited or turned off here.", [
        ...(managed.length === 0 ? [note(scoped(root, 'rules-empty-managed'), catalog.managed.length === 0 ? 'No managed rules on this Mac.' : 'No matching rules.', 'rules-empty-managed')] : []),
        ...rows(root, 'managed', state, managed, on)
      ])
    ]
  } else {
    content = [root.node('Spinner', { size: 'regular', testID: 'rules-loading', fillWidth: true, frameAlign: 'center' })]
  }
  return b.node('Stack', { axis: 'v', spacing: 0, align: 'leading', fillWidth: true, fillHeight: true, testID: 'rules-page' }, present([
    b.node('Stack', { axis: 'h', spacing: 8, paddingX: 20, fillWidth: true }, [
      searchField(b, search, 'Search rules', 'rules-search', on.search),
      act(b, 'Button', { style: 'bordered', controlSize: 'small', testID: 'new-rule-button', help: 'Create a rule that both Claude and Codex follow' },
        [b.node('Label', { text: 'New Rule', icon: 'plus' })], { onPress: on.newRule })
    ]),
    b.node('Stack', { axis: 'h', spacing: 8, paddingX: 20, paddingY: 12 }, [anchorBar(b, 'rules-tab-picker', 'rules-anchor-', anchors, on.jump), b.node('Spacer')]),
    state.error != null && text(scoped(root, 'rules-error'), state.error, { size: 12, color: 'red', testID: 'rules-error', fillWidth: true, paddingX: 20, paddingBottom: 4 }),
    b.node('Divider'),
    b.node('Scroll', { spacing: 18, inset: 20, scrollTo: state.scrollTo, scrollRequest: state.scrollRequest, testID: 'rules-list' }, [
      ...content,
      text(b, 'Rules are the instruction files an agent follows on every turn. Hover one for its details, or click it to open it. Turning a rule on or off reaches Claude on its next turn, and a Codex conversation the next time its thread starts.',
        { size: 10, color: 'tertiary', paddingX: 4, testID: 'rules-provider-timing' })
    ])
  ]))
}

export type RuleEditorState = { rule: RuleRecord; content: string; tab: DocumentTab; error?: string; saving: boolean }

export function ruleEditor(b: TreeBuilder, state: RuleEditorState, on: { tab: (tab: DocumentTab) => void; close: () => void; save: () => void }): PluginNode {
  const { rule } = state
  return panel(b, 'rule-editor-panel',
    documentHeader(b, 'list.bullet.rectangle', rule.name, 'rule-editor-name', rule.filePath, 'rule-editor-location', documentTabs(b, 'rule-editor-tab-picker', state.tab, on.tab)),
    documentBody(b, state.tab, state.content, 'rule-editor-preview'),
    footer(b, state.error != null ? { text: state.error, color: 'red', testID: 'rule-editor-error' }
      : !rule.editable ? { text: 'Your organization manages this file, so it is read-only.', color: 'secondary' } : undefined, present([
      button(b, rule.editable ? 'Cancel' : 'Close', { style: 'automatic', testID: 'rule-editor-cancel', help: rule.editable ? 'Discard changes' : 'Close the rule' }, on.close),
      rule.editable && button(b, 'Save', { style: 'prominent', disabled: state.saving, shortcut: 'cmd+s', testID: 'rule-editor-save', help: 'Save the rule' }, on.save)
    ])))
}

export type NewRuleState = { form: 'shared' | 'topic'; name: string; paths: string; body: string; destination: string; tab: DocumentTab; error?: string; saving: boolean }

/** Where New Rule saves, as its "Saved as" line says. */
export function newRuleTarget(state: NewRuleState): string {
  const global = state.destination === 'global'
  if (state.form === 'shared') return global ? '~/.agents/AGENTS.md, which Playhouse shares with both Claude and Codex.' : "the repository's AGENTS.md, which both Claude and Codex read."
  return global ? "Claude's rules folder; Playhouse shares it with Codex." : "the repository's .claude/rules; Playhouse shares it with Codex."
}

export function newRulePanel(b: TreeBuilder, roots: RuleRepository[], state: NewRuleState, on: {
  form: (value: 'shared' | 'topic') => void; destination: (value: string) => void; name: (value: string) => void; paths: (value: string) => void
  tab: (tab: DocumentTab) => void; close: () => void; create: () => void
}): PluginNode {
  return panel(b, 'new-rule-panel',
    b.node('Stack', { axis: 'v', spacing: 12, align: 'leading', fillWidth: true }, present([
      text(b, 'New Rule', { textStyle: 'headline' }),
      b.node('Stack', { axis: 'v', spacing: 8, align: 'leading' }, [
        act(b, 'Segmented', {
          showsLabel: true, selected: state.form, testID: 'new-rule-form', label: 'Kind',
          options: [{ value: 'shared', label: 'Shared instructions' }, { value: 'topic', label: 'Topic rule' }]
        }, [], { onChange: value => { if (value === 'shared' || value === 'topic') on.form(value) } }),
        act(b, 'Segmented', {
          style: 'menu', showsLabel: true, selected: state.destination, testID: 'new-rule-scope', label: 'Save to',
          options: [{ value: 'global', label: 'Global' }, ...roots.map(root => ({ value: root.rootPath, label: root.name }))]
        }, [], { onChange: value => { if (value) on.destination(value) } })
      ]),
      text(b, 'Saved as ' + newRuleTarget(state), { color: 'secondary', textStyle: 'callout', wrap: true, testID: 'new-rule-target' }),
      state.form === 'topic' && act(b, 'TextField', { text: state.name, placeholder: 'rule-name', testID: 'new-rule-name', label: 'Name', fillWidth: true }, [],
        { onChange: value => on.name(value ?? '') }, 'new-rule-name'),
      state.form === 'topic' && act(b, 'TextField', {
        text: state.paths, placeholder: 'Only for matching files, such as src/**/*.ts (optional, comma separated)', testID: 'new-rule-paths', label: 'Paths', fillWidth: true
      }, [], { onChange: value => on.paths(value ?? '') }, 'new-rule-paths')
    ])),
    b.node('Stack', { axis: 'v', spacing: 6, align: 'leading', fillWidth: true, fillHeight: true }, [
      b.node('Stack', { axis: 'h', fillWidth: true }, [
        text(b, 'Instructions', { weight: 'semibold', textStyle: 'subheadline' }), b.node('Spacer'), documentTabs(b, 'new-rule-tab-picker', state.tab, on.tab)
      ]),
      documentBody(b, state.tab, state.body, 'new-rule-preview')
    ]),
    footer(b, state.error != null ? { text: state.error, color: 'red', testID: 'new-rule-error' } : undefined, [
      button(b, 'Cancel', { style: 'automatic', testID: 'new-rule-cancel', help: 'Close without creating a rule' }, on.close),
      button(b, 'Create', { style: 'prominent', disabled: state.saving, shortcut: 'cmd+s', testID: 'new-rule-create', help: 'Create the rule' }, on.create)
    ]))
}

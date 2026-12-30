import type { Provider, SkillCatalog, SkillRecord, SkillRepository } from '../../../skills-types'

/**
 * The Skills page's display model (SkillsPageModel in SkillGalleryView.swift): the groups, rows,
 * badges and menus the gallery draws, from the catalog and the page's state. The JavaScript
 * catalog page (SkillsPage.js) draws the same model.
 */

export type Badge = { text: string; icon: string; color: string; testID: string }
export type ProviderMark = { label: string; icon?: string; asset?: string; color: string; testID: string }
export type MenuItem = { id: string; title: string; help: string; destructive?: boolean; disabled?: boolean; testID: string }
export type Row = {
  id: string; name: string; provider?: ProviderMark; badges: Badge[]; flag?: Badge; command?: Badge; description?: string
  issue?: string; location: string; editable: boolean; opensOnClick: boolean; fixable: boolean; enabled: boolean; usable: boolean
  menu: MenuItem[][]
}
export type Empty = { key: string; text: string }
export type Section = { title?: string; empty?: Empty; rows: Row[] }
export type Group = { value: string; label: string; count: number; intro: string; loading: boolean; collapsed: boolean; empty?: Empty; sections: Section[] }
export type Option = { value: string; label: string }
export type PageModel = {
  prefix: string; title: string; kinds: Option[]; kind: string; groups: Group[]; scrollTo?: string; scrollRequest: number; search: string
  selection?: string[]; selectionCount: string; canFixSelection: boolean; isFixing: boolean; error?: string; hint: string
  selectingHint: string; loaded: boolean; panelOpen: boolean
}

export const kinds: Option[] = [{ value: 'skills', label: 'Skills' }, { value: 'rules', label: 'Rules' }, { value: 'mcp', label: 'MCP' }]

const providerOrder: Provider[] = ['claude', 'codex', 'opencode']
export const providerName: Record<Provider, string> = { claude: 'Claude', codex: 'Codex', opencode: 'OpenCode' }

/** ConversationProvider.names: "Claude", "Claude and Codex", "Claude, Codex and OpenCode". */
export function providerNames(providers: Provider[]): string {
  const names = providers.map(provider => providerName[provider])
  if (names.length <= 1) return names[0] ?? ''
  return names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1]
}

export const logoAsset: Record<Provider, string> = { claude: 'ClaudeLogo', codex: 'CodexLogo', opencode: 'OpenCodeLogo' }
export const logoColor = (provider: Provider) => provider === 'claude' ? '#D97757' : 'primary'

/** Who can use a skill, rule or MCP server: one provider's logo, a green check for all, an outlined check for some. */
export function providerMark(providers: Provider[], base: string): ProviderMark | undefined {
  const ordered = providerOrder.filter(provider => providers.includes(provider))
  const first = ordered[0]
  if (!first) return undefined
  if (ordered.length === 1) return { label: `${providerName[first]} only`, asset: logoAsset[first], color: logoColor(first), testID: `${base}-${first}` }
  const label = providerNames(ordered)
  return ordered.length === providerOrder.length
    ? { label, icon: 'checkmark.circle.fill', color: 'green', testID: `${base}-both` }
    : { label, icon: 'checkmark.circle', color: 'green', testID: `${base}-` + ordered.join('-') }
}

export const selectionCount = (count: number) => count === 1 ? '1 selected' : `${count} selected`
export const isFixable = (skill: SkillRecord) => skill.editable && (skill.conflict || skill.issue != null)

/** The menu's first group, from the row's current state: Use, then Enable or Disable. */
export function leadingMenu(row: Row): MenuItem[] {
  return [
    { id: 'use', title: 'Use', help: `Insert /${row.name} into the message`, disabled: !row.enabled || !row.usable, testID: `skill-use-${row.name}` },
    {
      id: 'toggle', title: row.enabled ? 'Disable' : 'Enable',
      help: row.enabled ? 'Turn the skill off in Playhouse sessions' : 'Turn the skill on in Playhouse sessions', testID: `skill-toggle-${row.name}`
    }
  ]
}

export const skillLayoutName: Record<string, string> = {
  agents: '.agents/skills', claude: '.claude/skills', codexLegacy: 'Codex skills', codexSystem: 'Codex built-in',
  claudeSynced: 'claude.ai synced', claudeBundled: 'Claude Code built-in', playhousePrivate: 'Private, stored by Playhouse'
}

export const basename = (path: string) => path.replace(/\/+$/, '').split('/').pop() ?? path

export function allSkills(catalog: SkillCatalog | undefined): SkillRecord[] {
  return catalog ? [...catalog.repositories.flatMap(section => section.skills), ...catalog.global, ...catalog.builtin] : []
}

function row(skill: SkillRecord, repositories: SkillRepository[], enabled: boolean): Row {
  const name = skill.name
  const badges: Badge[] = []
  const isPrivate = skill.scope === 'private'
  let command: Badge | undefined
  if (isPrivate) {
    badges.push({ text: 'Private', icon: 'lock.fill', color: 'purple', testID: `skill-private-${name}` })
    if (skill.invocationName) command = { text: '/' + skill.invocationName, icon: 'number', color: 'purple', testID: `skill-namespaced-${name}` }
  }
  if (skill.availableOutsidePlayhouse) badges.push({ text: 'Linked', icon: 'link', color: 'blue', testID: `skill-linked-${name}` })
  const flag: Badge | undefined = skill.conflict ? { text: 'Conflict', icon: 'exclamationmark.triangle.fill', color: 'orange', testID: `skill-conflict-${name}` }
    : skill.shadowedBy != null ? { text: 'Shadowed', icon: 'eye.slash', color: 'orange', testID: `skill-shadowed-${name}` }
      : skill.issue != null ? { text: 'Invalid', icon: 'exclamationmark.triangle.fill', color: 'red', testID: `skill-invalid-${name}` } : undefined
  const location = (isPrivate
    ? `Private to ${skill.repositoryPath ? basename(skill.repositoryPath) : 'its repository'} · stored by Playhouse, not in the repository`
    : skill.locations.map(location => skillLayoutName[location.layout] ?? location.layout).join(' · ')) + (skill.providerNote ? ' · ' + skill.providerNote : '')
  return {
    id: skill.id, name, provider: providerMark(skill.providers, `skill-provider-${name}`), badges, flag, command,
    description: skill.description ? skill.description : undefined, issue: skill.issue ?? undefined, location,
    editable: skill.editable, opensOnClick: skill.folderPath != null, fixable: isFixable(skill), enabled, usable: skill.providers.length > 0,
    menu: menu(skill, repositories)
  }
}

function menu(skill: SkillRecord, repositories: SkillRepository[]): MenuItem[][] {
  const name = skill.name
  const open: MenuItem[] = []
  if (skill.editable) open.push({ id: 'edit', title: 'Edit…', help: "Edit the skill's SKILL.md", testID: `skill-edit-${name}` })
  if (skill.folderPath != null) open.push({ id: 'reveal', title: 'Reveal in Finder', help: 'Show the skill folder in Finder', testID: `skill-reveal-${name}` })
  if (!skill.editable) return [open]
  const moves: MenuItem[] = []
  const own = repositories.find(section => section.rootPath === skill.rootPath)
  if (own && skill.scope === 'private') {
    moves.push({
      id: `move-repo:${own.rootPath}`, title: 'Convert to Repository Skill',
      help: `Move the skill into ${own.name}'s .agents/skills, so it can be committed and shared`, testID: `skill-convert-repo-${name}`
    })
  }
  if (skill.scope !== 'global') moves.push({ id: 'move-global', title: 'Move to Global', help: 'Make the skill available in every repository', testID: `skill-move-global-${name}` })
  for (const section of repositories) {
    if (skill.scope === 'global' || skill.rootPath !== section.rootPath) {
      moves.push({ id: `move-repo:${section.rootPath}`, title: `Move to ${section.name}`, help: `Keep the skill only in ${section.name}`, testID: `skill-move-repo-${name}-${section.name}` })
    }
  }
  for (const section of repositories) {
    if (skill.scope === 'private' && skill.rootPath === section.rootPath) continue
    const mine = skill.scope === 'repo' && skill.rootPath === section.rootPath
    moves.push({
      id: `move-private:${section.rootPath}`, title: mine ? 'Make Private' : `Make Private to ${section.name}`,
      help: `Move the skill out of the repository into Playhouse's private store; only ${section.name}'s sessions see it`,
      testID: mine ? `skill-make-private-${name}` : `skill-make-private-${name}-${section.name}`
    })
  }
  if (skill.scope === 'private') {
    return [open, moves, [{ id: 'delete', title: 'Delete…', help: "Delete the private skill from Playhouse's store", destructive: true, testID: `skill-delete-${name}` }]]
  }
  const link: MenuItem[] = []
  if (skill.locations.some(location => location.isSymlink)) {
    link.push({ id: 'unlink', title: 'Remove Outside Link', help: 'Remove the symlink Playhouse wrote; Playhouse sessions still share the skill', testID: `skill-unlink-${name}` })
  } else if (!skill.availableOutsidePlayhouse && !skill.conflict) {
    link.push({ id: 'link', title: 'Make Available Outside Playhouse…', help: 'Write a symlink so the claude and codex CLIs find the skill on their own', testID: `skill-link-${name}` })
  }
  return [open, moves, link, [{ id: 'delete', title: 'Delete…', help: 'Delete the skill from disk', destructive: true, testID: `skill-delete-${name}` }]]
}

export type PageState = {
  catalog?: SkillCatalog; kind: string; scrollTo?: string; scrollRequest: number; search: string; selection?: Set<string>
  enabledOverrides: Record<string, boolean>; collapsedGroups: Set<string>; isLoadingBuiltins: boolean; isFixing: boolean; error?: string; panelOpen: boolean
}

export function pageModel(state: PageState): PageModel {
  const { catalog } = state
  const selected = allSkills(catalog).filter(skill => state.selection?.has(skill.id))
  const repositories = catalog?.repositories ?? []
  const query = state.search.trim().toLowerCase()
  const isCollapsed = (group: string) => query === '' && state.collapsedGroups.has(group)
  const rows = (skills: SkillRecord[]) => skills
    .filter(skill => query === '' || skill.name.toLowerCase().includes(query) || skill.description.toLowerCase().includes(query))
    .map(skill => row(skill, repositories, state.enabledOverrides[skill.id] ?? skill.enabled))
  const global = rows(catalog?.global ?? [])
  const builtin = rows(catalog?.builtin ?? [])
  const sections: Section[] = repositories.map(section => {
    const shown = rows(section.skills)
    return {
      title: section.name, rows: shown,
      empty: shown.length === 0 ? { key: section.name, text: section.skills.length === 0 ? `No skills in ${section.name}.` : 'No matching skills.' } : undefined
    }
  })
  return {
    prefix: '', title: 'Skills, Rules & MCP', kinds, kind: state.kind, scrollTo: state.scrollTo, scrollRequest: state.scrollRequest, search: state.search,
    selection: state.selection ? [...state.selection].sort() : undefined, selectionCount: selectionCount(selected.length),
    canFixSelection: selected.some(isFixable), isFixing: state.isFixing, error: state.error,
    hint: 'Hover a skill for its details, click it to open it, or press and hold one to select several. Use a skill or turn it on or off from its menu; the change reaches Claude on its next turn, and a Codex conversation the next time its thread starts.',
    selectingHint: "Click skills to select them. Built-in skills can't be selected.",
    loaded: catalog != null, panelOpen: state.panelOpen,
    groups: [
      {
        value: 'repo', label: 'Repo', count: sections.reduce((sum, section) => sum + section.rows.length, 0),
        intro: "Skills in the task's repositories. They live in .agents/skills or .claude/skills, and Playhouse shares each one with both Claude and Codex. A Private skill belongs to its repository but is stored by Playhouse, never in the repository, and reaches only this repository's Claude and Codex sessions.",
        loading: false, collapsed: isCollapsed('repo'),
        empty: repositories.length === 0 ? { key: 'repo', text: 'This task has no repositories.' } : undefined, sections
      },
      {
        value: 'global', label: 'Global', count: global.length,
        intro: "Your skills for every repository, from ~/.agents/skills and Claude's and Codex's own skill folders.",
        loading: false, collapsed: isCollapsed('global'), empty: global.length === 0 ? { key: 'global', text: 'No global skills.' } : undefined,
        sections: [{ rows: global }]
      },
      {
        value: 'builtin', label: 'Built-in', count: builtin.length,
        intro: 'Skills and commands that come with each provider. Each one works only with the provider it ships with.',
        loading: state.isLoadingBuiltins, collapsed: isCollapsed('builtin'),
        empty: builtin.length === 0 && !state.isLoadingBuiltins ? { key: 'builtin', text: 'No built-in skills found.' } : undefined,
        sections: [{ rows: builtin }]
      }
    ]
  }
}

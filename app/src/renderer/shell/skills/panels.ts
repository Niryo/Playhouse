import type { PluginNode } from '../../atoms/types'
import type { TreeBuilder } from '../board/model'
import type { SkillRepository } from '../../../skills-types'
import { act, text } from './gallery'

/**
 * The panels that slide up over the Skills, Rules & MCP lists (SkillPanel in SkillsPageView.swift):
 * a header on the panel fill, the content, and a footer of buttons, each divided. A document's
 * text is edited in a native text area the page supplies through the stable `editor` slot, so it
 * keeps its focus and caret while the panel rebuilds.
 */

export type DocumentTab = 'edit' | 'preview'
const present = (nodes: (PluginNode | null | undefined | false)[]) => nodes.filter((node): node is PluginNode => !!node)

export function panel(b: TreeBuilder, identifier: string, header: PluginNode, content: PluginNode, footer: PluginNode): PluginNode {
  // Leave room for long filesystem paths beside the Edit and Preview controls.
  const document = identifier === 'rule-editor-panel' || identifier === 'skill-editor-panel'
  return b.node('Stack', {
    axis: 'v', spacing: 0, align: 'leading', fill: 'window', cornerRadius: 14, clip: true, shadow: 18, shadowOpacity: 0.25, shadowY: -2,
    topCorners: true, fillWidth: true, fillHeight: true, testID: identifier, group: true
  }, [
    b.node('Stack', { fill: 'panel', fillWidth: true, frameAlign: 'leading', paddingX: document ? 12 : 20, paddingY: document ? 10 : 14 }, [header]),
    b.node('Divider'),
    b.node('Stack', { paddingX: 20, paddingY: document ? 10 : 14, frameAlign: 'topLeading', fillWidth: true, fillHeight: true }, [content]),
    b.node('Divider'),
    b.node('Stack', { paddingX: 20, paddingY: 12, fillWidth: true }, [footer])
  ])
}

/** Edit | Preview: the text to edit, and how it reads. */
export function documentTabs(b: TreeBuilder, identifier: string, tab: DocumentTab, choose: (tab: DocumentTab) => void): PluginNode {
  return act(b, 'Segmented', {
    options: [{ value: 'edit', label: 'Edit' }, { value: 'preview', label: 'Preview' }], selected: tab,
    testID: identifier, label: 'View', help: 'Edit the Markdown, or preview how it reads'
  }, [], { onChange: value => { if (value === 'edit' || value === 'preview') choose(value) } })
}

/** A skill's or rule's Markdown as it reads: frontmatter as a small table, then the instructions. */
export function markdownPreview(b: TreeBuilder, markdown: string, identifier: string): PluginNode {
  return b.node('Stack', { fill: 'panel', cornerRadius: 6, fillWidth: true, fillHeight: true }, [
    b.node('Scroll', { inset: 16 }, [b.node('Markdown', { text: markdown, selectable: true, frontmatter: 'table', testID: identifier, fillWidth: true })])
  ])
}

/** The document's text area or its preview. */
export const documentBody = (b: TreeBuilder, tab: DocumentTab, markdown: string, previewID: string) =>
  tab === 'edit' ? b.node('Stack', { fillWidth: true, fillHeight: true, fill: 'panel', stroke: 'secondary', strokeOpacity: 0.35, cornerRadius: 6 }, [b.slot('editor', true)]) : markdownPreview(b, markdown, previewID)

/** A footer's buttons, an error or note leading them. */
export function footer(b: TreeBuilder, message: { text: string; color: string; testID?: string } | undefined, buttons: PluginNode[]): PluginNode {
  return b.node('Stack', { axis: 'h', fillWidth: true }, present([
    message && text(b, message.text, { color: message.color, textStyle: 'callout', testID: message.testID, wrap: true }),
    b.node('Spacer'),
    ...buttons
  ]))
}

export function button(b: TreeBuilder, title: string, props: Record<string, unknown>, press: () => void): PluginNode {
  return act(b, 'Button', props, [text(b, title)], { onPress: press })
}

/** A panel's title: its icon, name and where the file lives, the view tabs at the end. */
export function documentHeader(b: TreeBuilder, icon: string, name: string, nameID: string, location: string | undefined, locationID: string, tabs: PluginNode): PluginNode {
  return b.node('Stack', { axis: 'h', spacing: 10, align: 'center', fillWidth: true }, [
    b.node('Icon', { name: icon, width: 20, color: 'accent', textStyle: 'title2' }),
    b.node('Stack', { axis: 'v', spacing: 2, fillWidth: true, align: 'leading' }, present([
      text(b, name, { weight: 'semibold', textStyle: 'title2', testID: nameID }),
      location != null && text(b, location, { color: 'secondary', wrap: true, fillWidth: true, selectable: true, textStyle: 'caption', testID: locationID })
    ])),
    tabs
  ])
}

export type SkillEditorState = { name: string; folderPath?: string; editable: boolean; content: string; tab: DocumentTab; error?: string; saving: boolean }

export function skillEditor(b: TreeBuilder, state: SkillEditorState, on: { tab: (tab: DocumentTab) => void; close: () => void; save: () => void }): PluginNode {
  const readOnly = !state.editable
  return panel(b, 'skill-editor-panel',
    documentHeader(b, 'sparkles', state.name, 'skill-editor-name', state.folderPath != null ? state.folderPath + '/SKILL.md' : undefined, 'skill-editor-location',
      documentTabs(b, 'skill-editor-tab-picker', state.tab, on.tab)),
    documentBody(b, state.tab, state.content, 'skill-editor-preview'),
    footer(b, state.error != null ? { text: state.error, color: 'red', testID: 'skill-editor-error' }
      : readOnly ? { text: `${state.name} comes with its provider and is read-only.`, color: 'secondary' } : undefined, present([
      button(b, readOnly ? 'Close' : 'Cancel', { style: 'automatic', testID: 'skill-editor-cancel', help: readOnly ? 'Close the skill' : 'Discard changes' }, on.close),
      !readOnly && button(b, 'Save', { style: 'prominent', disabled: state.saving, shortcut: 'cmd+s', testID: 'skill-editor-save', help: 'Save SKILL.md' }, on.save)
    ])))
}

export type NewSkillState = { name: string; description: string; body: string; destination: string; isPrivate: boolean; tab: DocumentTab; error?: string; saving: boolean }

export function newSkillPanel(b: TreeBuilder, roots: SkillRepository[], state: NewSkillState, on: {
  destination: (value: string) => void; togglePrivate: () => void; name: (value: string) => void; description: (value: string) => void
  tab: (tab: DocumentTab) => void; close: () => void; create: () => void
}): PluginNode {
  const repository = state.destination !== 'global'
  return panel(b, 'new-skill-panel',
    b.node('Stack', { axis: 'v', spacing: 12, align: 'leading', fillWidth: true }, [
      text(b, 'New Skill', { textStyle: 'headline' }),
      b.node('Stack', { axis: 'v', spacing: 8, align: 'leading' }, present([
        act(b, 'Segmented', {
          style: 'menu', showsLabel: true, selected: state.destination, testID: 'new-skill-scope', label: 'Save to',
          options: [{ value: 'global', label: 'Global (~/.agents/skills)' }, ...roots.map(root => ({ value: root.rootPath, label: root.name }))]
        }, [], { onChange: value => { if (value) on.destination(value) } }),
        repository && act(b, 'Toggle', {
          isOn: state.isPrivate, size: 'small', showsLabel: true, testID: 'new-skill-private', label: 'Private',
          help: "Keep the skill out of the repository: Playhouse stores it and shares it only with this repository's sessions"
        }, [], { onToggle: on.togglePrivate })
      ])),
      text(b, repository && state.isPrivate
        ? 'Private: Playhouse stores the skill itself and writes nothing into the repository or its worktrees. Claude and Codex sessions on this repository use it like any other skill. The name uses lowercase letters, digits, and hyphens.'
        : 'Saved in the open Agent Skills layout (.agents/skills). Playhouse shares it with both Claude and Codex. The name uses lowercase letters, digits, and hyphens.',
      { color: 'secondary', wrap: true, textStyle: 'callout', testID: 'new-skill-destination-note' }),
      act(b, 'TextField', { text: state.name, placeholder: 'skill-name', testID: 'new-skill-name', label: 'Name', fillWidth: true }, [],
        { onChange: value => on.name(value ?? '') }, 'new-skill-name'),
      act(b, 'TextField', {
        text: state.description, placeholder: 'When should the agent use this skill?', multiline: true, lineLimit: 3,
        testID: 'new-skill-description', label: 'Description', fillWidth: true
      }, [], { onChange: value => on.description(value ?? '') }, 'new-skill-description')
    ]),
    b.node('Stack', { axis: 'v', spacing: 6, align: 'leading', fillWidth: true, fillHeight: true }, [
      b.node('Stack', { axis: 'h', fillWidth: true }, [
        text(b, 'Instructions', { weight: 'semibold', textStyle: 'subheadline' }), b.node('Spacer'), documentTabs(b, 'new-skill-tab-picker', state.tab, on.tab)
      ]),
      documentBody(b, state.tab, state.body, 'new-skill-preview')
    ]),
    footer(b, state.error != null ? { text: state.error, color: 'red', testID: 'new-skill-error' } : undefined, [
      button(b, 'Cancel', { style: 'automatic', testID: 'new-skill-cancel', help: 'Close without creating a skill' }, on.close),
      button(b, 'Create', { style: 'prominent', disabled: state.saving, shortcut: 'cmd+s', testID: 'new-skill-create', help: 'Create the skill' }, on.create)
    ]))
}

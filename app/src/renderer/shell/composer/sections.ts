/**
 * What the composer's column shows around its box, as atom trees from the native views they port
 * (TaskConversationTranscriptView.composer and its helpers): the pending images, the notices and
 * error, the queued follow-ups, the prompt suggestion, the active goal's row, the agent's question
 * form, and the `@` and `/` menus that float over the transcript. Each takes the shared builder,
 * so one dispatcher routes every event of the column.
 */
import type { Goal, MentionItem, QueuedMessage, SlashItem, SlashMenu, UserInputRequest } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import type { TreeBuilder } from '../board/model'
import { goalDuration } from '../../conversation/goalAchievements'

const press = (action: () => void) => (event: string) => { if (event === 'onPress') action() }

/** The attached images, each opening at full size with a remove button on its corner (pendingImageStrip). */
export function pendingImages(b: TreeBuilder, images: string[], on: { open(url: string): void; remove(index: number): void }): PluginNode {
  return b.node('Scroll', { axis: 'h', testID: 'pending-chat-images', label: 'Attached images' }, [
    b.node('Stack', { axis: 'h', spacing: 8 }, images.map((url, index) => b.node('Stack', { axis: 'z', align: 'topTrailing' }, [
      b.node('Button', { testID: `pending-chat-image-${index}`, label: 'Open attached image', help: 'Open image at full size' }, [
        b.node('Image', { url, width: 64, height: 52, cornerRadius: 8, label: 'Attached image' })
      ], press(() => on.open(url)), ['onPress']),
      b.node('Button', { testID: `remove-pending-chat-image-${index}`, label: 'Remove image', help: 'Remove image' }, [
        b.node('Icon', { name: 'xmark.circle.fill', size: 15, color: 'black' })
      ], press(() => on.remove(index)), ['onPress'])
    ])))
  ])
}

/** composerNotices: a denied approval (codex-action-notice), the provider notice, then the error (codex-chat-error). */
export function notices(b: TreeBuilder, actionNotice: string, providerNotice: string, error: string): PluginNode[] {
  const nodes: PluginNode[] = []
  if (actionNotice) {
    nodes.push(b.node('Label', { text: actionNotice, icon: 'hand.raised.fill', size: 11, weight: 'medium', color: 'orange', testID: 'codex-action-notice' }))
  }
  if (providerNotice) {
    nodes.push(b.node('Label', { text: providerNotice, icon: 'arrow.triangle.swap', size: 11, weight: 'medium', color: 'secondary', testID: 'provider-capabilities-notice' }))
  }
  if (error) {
    nodes.push(b.node('Label', { text: error, icon: 'exclamationmark.triangle.fill', size: 11, weight: 'medium', color: 'red', testID: 'codex-chat-error', label: error }))
  }
  return nodes
}

export type QueueActions = {
  steer(message: QueuedMessage): void; edit(message: QueuedMessage): void; copy(message: QueuedMessage): void
  remove(message: QueuedMessage): void; retry(message: QueuedMessage): void
  editText(text: string): void; save(): void; cancel(): void
}

const rowIcon = (b: TreeBuilder, name: string, testID: string, label: string, action: () => void, options: { disabled?: boolean; goal?: boolean } = {}) =>
  b.node('Button', { style: 'borderless', emphasis: options.goal ? undefined : 4, width: 26, height: 26, testID, label, help: label, disabled: options.disabled }, [
    b.node('Icon', { name, size: 13, weight: 'medium', color: options.goal ? 'primary' : 'accent' })
  ], press(action), ['onPress'])

/** The queued follow-ups panel (queuedFollowUps): each row's text with Steer, Edit, Copy and Remove, or its edit field. */
export function queuedPanel(b: TreeBuilder, messages: QueuedMessage[], editing: { id: string; text: string } | undefined, on: QueueActions): PluginNode {
  return b.node('Stack', { spacing: 0, fill: 'primary', fillOpacity: 0.08, cornerRadius: 18, stroke: 'primary', strokeOpacity: 0.08, fillWidth: true, testID: 'queued-follow-ups', group: true, label: 'Queued for after this turn' },
    messages.map(message => {
      const id = message.id
      const content: PluginNode[] = [b.node('Icon', { name: 'text.line.first.and.arrowtriangle.forward', size: 13, weight: 'medium', color: 'secondary' })]
      if (editing?.id === id) {
        content.push(
          b.keyed(`queued-edit-${id}`, 'TextField', { text: editing.text, placeholder: 'Follow-up', autoFocus: true, size: 14, style: 'plain', fillWidth: true, testID: `queued-message-edit-field-${id}`, label: 'Edit follow-up' }, [],
            (event, value) => {
              if (event === 'onChange') on.editText(value ?? '')
              else if (event === 'onSubmit') on.save()
              else if (event === 'onEscape') on.cancel()
            }, ['onChange', 'onSubmit', 'onEscape']),
          rowIcon(b, 'xmark', `cancel-queued-message-edit-${id}`, 'Cancel editing', on.cancel),
          rowIcon(b, 'checkmark', `save-queued-message-edit-${id}`, 'Save follow-up', on.save, { disabled: !editing.text.trim() && message.imageDataURLs.length === 0 })
        )
      } else {
        content.push(b.node('Text', { text: message.text, size: 14, lineLimit: 1, fillWidth: true, testID: `queued-message-text-${id}` }))
        if (message.imageDataURLs.length) {
          const count = message.imageDataURLs.length === 1 ? '1 attached image' : `${message.imageDataURLs.length} attached images`
          content.push(b.node('Label', { text: String(message.imageDataURLs.length), icon: 'photo', size: 12, color: 'secondary', help: count, label: count, testID: `queued-message-images-${id}` }))
        }
        if (message.state === 'needsAction') {
          content.push(
            b.node('Text', { text: 'Needs action', size: 12, color: 'secondary', testID: `queued-message-needs-action-${id}`, label: 'Follow-up needs your action' }),
            rowIcon(b, 'arrow.clockwise', `retry-queued-message-${id}`, 'Retry follow-up', () => on.retry(message))
          )
        } else {
          content.push(b.node('Button', { style: 'bordered', controlSize: 'small', testID: `steer-queued-message-${id}`, label: 'Steer', help: 'Send this follow-up to the active turn now' }, [
            b.node('Label', { text: 'Steer', color: 'accent', icon: 'arrow.up', size: 11, weight: 'medium' })
          ], press(() => on.steer(message)), ['onPress']))
        }
        content.push(
          rowIcon(b, 'pencil', `edit-queued-message-${id}`, 'Edit follow-up', () => on.edit(message)),
          rowIcon(b, 'doc.on.doc', `copy-queued-message-${id}`, 'Copy follow-up', () => on.copy(message)),
          rowIcon(b, 'trash', `remove-queued-message-${id}`, 'Remove follow-up', () => on.remove(message))
        )
      }
      return b.node('Stack', { axis: 'h', spacing: 10, paddingX: 14, paddingY: 8, fillWidth: true, testID: `queued-message-${id}`, group: true }, content)
    }))
}

/**
 * The prompt suggestion chip (promptSuggestionChip): clicking the suggestion sends it as the next
 * message, as its arrow says; the pencil after it puts it in the composer to change first.
 */
export function suggestionChip(b: TreeBuilder, text: string, send: () => void, edit: () => void): PluginNode {
  return b.node('Panel', { fill: 'accent', fillOpacity: 0.1, cornerRadius: 13, stroke: 'accent', strokeOpacity: 0.25, padding: 0 }, [
    b.node('Stack', { axis: 'h', spacing: 0 }, [
      b.node('Button', { style: 'plain', fillWidth: true, testID: 'prompt-suggestion-chip', label: `Send suggested prompt: ${text}`, help: 'Send this as your next message' }, [
        b.node('Stack', { axis: 'h', spacing: 7, paddingY: 7, paddingLeading: 12, paddingTrailing: 10 }, [
          b.node('Icon', { name: 'sparkles', size: 12, weight: 'medium', color: 'accent' }),
          b.node('Text', { text, size: 13, weight: 'medium', color: 'primary', lineLimit: 2, testID: 'prompt-suggestion-text' }),
          b.node('Icon', { name: 'arrow.up', size: 11, weight: 'bold', color: 'accent', testID: 'prompt-suggestion-send-icon' })
        ])
      ], press(send), ['onPress']),
      b.node('Button', { style: 'plain', testID: 'prompt-suggestion-edit-button', label: 'Edit suggested prompt', help: 'Put this in the message box to edit before sending' }, [
        b.node('Stack', { axis: 'h', paddingY: 7, paddingLeading: 2, paddingTrailing: 12 }, [
          b.node('Icon', { name: 'pencil', size: 11, weight: 'medium', color: 'secondary' })
        ])
      ], press(edit), ['onPress'])
    ])
  ])
}

/**
 * The active goal's row in the box header (activeGoalRow): its title, the elapsed time the
 * provider reported plus the seconds since while it runs, Clear, Pause or Resume and the expand
 * button, with the objective in full below it once expanded (active-goal-details).
 */
export function goalRow(b: TreeBuilder, goal: Goal, progress: string, elapsed: number | undefined, expanded: boolean,
  on: { pause(): void; resume(): void; clear(): void; expand(): void }): PluginNode {
  const paused = goal.status === 'paused'
  const items: PluginNode[] = [
    b.node('Icon', { name: 'scope', size: 17, weight: 'medium', color: 'secondary' }),
    b.node('Text', { text: `${paused ? 'Paused goal' : 'Pursuing goal'} ${goal.objective}`, size: 15, lineLimit: 1, testID: 'active-goal-title' }),
    b.node('Spacer', { minLength: 4 })
  ]
  if (elapsed !== undefined) items.push(b.node('Text', { text: goalDuration(elapsed), color: 'secondary', testID: 'goal-elapsed-time' }))
  items.push(
    rowIcon(b, 'trash', 'goal-clear-button', 'Clear goal', on.clear, { goal: true }),
    rowIcon(b, paused ? 'play.fill' : 'pause', 'goal-pause-resume-button', paused ? 'Resume goal' : 'Pause goal', paused ? on.resume : on.pause, { goal: true }),
    b.node('Button', {
      style: 'borderless', width: 30, height: 30, testID: 'goal-expand-button',
      label: expanded ? 'Collapse goal' : 'Expand goal', value: expanded ? 'Expanded' : 'Collapsed', help: expanded ? 'Collapse goal' : 'Expand goal'
    }, [
      b.node('Icon', { name: expanded ? 'arrow.down.right.and.arrow.up.left' : 'arrow.up.left.and.arrow.down.right', size: 13, weight: 'medium', color: 'secondary' })
    ], press(on.expand), ['onPress'])
  )
  const row = b.node('Stack', {
    axis: 'h', spacing: 10, fill: 'primary', fillOpacity: 0.1, cornerRadius: 18, stroke: 'primary', strokeOpacity: 0.08, paddingX: 14, paddingY: 10,
    fillWidth: true, testID: 'active-goal-progress-row', group: true, value: progress
  }, items)
  if (!expanded) return row
  return b.node('Stack', { spacing: 8, fillWidth: true }, [
    row,
    b.node('Text', { text: goal.objective, size: 13, color: 'secondary', fillWidth: true, paddingX: 14, testID: 'active-goal-details', label: goal.objective })
  ])
}

export type AnswerState = Record<string, { choice?: string; other: string; text: string }>

/** The agent's questions (ConversationUserInputForm): each header, question and its options or field, then Submit answers. */
export function questionForm(b: TreeBuilder, request: UserInputRequest, answers: AnswerState, complete: boolean,
  on: { choose(question: string, choice: string): void; other(question: string, text: string): void; text(question: string, text: string): void; submit(): void }): PluginNode {
  const questions = request.questions.map(question => {
    const answer = answers[question.id] ?? { other: '', text: '' }
    const parts: PluginNode[] = []
    if (question.header.trim()) parts.push(b.keyed(`header-${request.id}-${question.id}`, 'Text', { text: question.header.toUpperCase(), size: 11, weight: 'semibold', color: 'accent', testID: `ai-question-header-${question.id}` }))
    parts.push(b.keyed(`text-${request.id}-${question.id}`, 'Markdown', { text: question.question, size: 16, selectable: true, testID: `ai-question-text-${question.id}` }))
    if (question.options.length === 0) {
      parts.push(b.keyed(`answer-${request.id}-${question.id}`, 'TextField', {
        text: answer.text, placeholder: question.isSecret ? 'Answer' : 'Your answer', secure: question.isSecret, size: 15, controlSize: 'large',
        fillWidth: true, testID: `ai-question-answer-${question.id}`
      }, [], (event, value) => { if (event === 'onChange') on.text(question.id, value ?? '') }, ['onChange']))
    } else {
      const option = (label: string, value: string, help: string, testID: string) => b.keyed(`option-${request.id}-${question.id}-${value}`, 'Button', {
        style: 'plain', testID, label, value: answer.choice === value ? 'selected' : 'not selected', help
      }, [
        b.keyed(`option-row-${request.id}-${question.id}-${value}`, 'Stack', { axis: 'h', spacing: 9 }, [
          b.keyed(`option-icon-${request.id}-${question.id}-${value}`, 'Icon', { name: answer.choice === value ? 'largecircle.fill.circle' : 'circle', size: 15, color: answer.choice === value ? 'accent' : 'secondary' }),
          b.keyed(`option-label-${request.id}-${question.id}-${value}`, 'Text', { text: label, color: 'primary' })
        ])
      ], press(() => on.choose(question.id, value)), ['onPress'])
      for (const choice of question.options) {
        parts.push(option(choice.label, choice.label, `Select answer: ${choice.label}`, `ai-question-option-${question.id}-${choice.label}`))
        if (choice.description) {
          parts.push(b.keyed(`description-${request.id}-${question.id}-${choice.label}`, 'Text', { text: choice.description, size: 13, color: 'secondary', paddingLeading: 24, testID: `ai-question-option-description-${question.id}-${choice.label}` }))
        }
      }
      if (question.allowsOther) {
        parts.push(option('Other', '__other__', 'Select a free-text answer', `ai-question-option-${question.id}-Other`))
        parts.push(b.keyed(`other-${request.id}-${question.id}`, 'TextField', {
          text: answer.other, placeholder: 'Other answer', size: 15, controlSize: 'large', fillWidth: true, testID: `ai-question-other-${question.id}`
        }, [], (event, value) => { if (event === 'onChange') on.other(question.id, value ?? '') }, ['onChange']))
      }
    }
    return b.keyed(`question-${request.id}-${question.id}`, 'Stack', { spacing: 6.5, align: 'leading', fillWidth: true }, parts)
  })
  // Keyed throughout: the box built before it changes, and counter IDs would remount the form under the pointer.
  return b.keyed(`question-form-${request.id}`, 'Stack', { maxWidth: 620, fillWidth: true, testID: 'conversation-user-input-request', group: true }, [
    b.keyed(`question-card-${request.id}`, 'Stack', { spacing: 16, align: 'leading', fill: 'panel', fillOpacity: 1, cornerRadius: 14, padding: 16, maxWidth: 720, fillWidth: true }, [
      b.keyed(`question-title-${request.id}`, 'Text', { text: 'A few questions', color: 'primary', size: 17, weight: 'semibold', testID: 'ai-question-form-title' }),
      ...questions,
      b.keyed(`question-submit-${request.id}`, 'Button', { style: 'prominent', controlSize: 'large', disabled: !complete, testID: 'submit-ai-answers-button', help: 'Submit answers' }, [
        b.keyed(`question-submit-label-${request.id}`, 'Text', { text: 'Submit answers' })
      ], press(on.submit), ['onPress'])
    ])
  ])
}

const mentionIcons: Record<MentionItem['kind'], string> = { skill: 'sparkles', mcp: 'server.rack', agent: 'person.crop.circle', repository: 'folder', task: 'checklist' }
const kindTitles: Record<MentionItem['kind'], string> = { skill: 'Skill', mcp: 'MCP server', agent: 'Agent', repository: 'Repository', task: 'Task' }
const sectionTitles: Record<MentionItem['kind'], string> = { skill: 'Skills', mcp: 'MCP servers', agent: 'Agents', repository: 'Repositories', task: 'Tasks' }

/** ComposerSuggestionMenu.Panel: the floating panel both menus share, 460 points wide or as wide as its container. */
function menuPanel(b: TreeBuilder, testID: string, label: string, title: string, rows: PluginNode[], fillWidth = false): PluginNode {
  return b.node('Stack', {
    spacing: 0, align: 'leading', ...(fillWidth ? { fillWidth } : { width: 460 }), padding: 8, fill: 'panel', fillOpacity: 1, cornerRadius: 18, stroke: 'primary', strokeOpacity: 0.1,
    shadow: 16, shadowOpacity: 0.22, shadowY: 6, testID, label, value: title, group: true
  }, [b.node('Scroll', { maxHeight: 360 }, [b.node('Stack', { spacing: 0, align: 'leading', fillWidth: true }, rows)])])
}

const menuHeader = (b: TreeBuilder, text: string, testID: string) =>
  b.node('Stack', { axis: 'h', height: 30, paddingX: 12, fillWidth: true }, [b.node('Text', { text, size: 12, weight: 'medium', color: 'secondary', lineLimit: 1, testID })])

function menuRow(b: TreeBuilder, props: Record<string, unknown>, icon: string, title: string, detail: string | undefined, highlighted: boolean, disabled: boolean, action: () => void): PluginNode {
  // `selected` names the highlighted row to accessibility (the native row's isSelected).
  return b.node('Button', { style: 'plain', fillWidth: true, selected: highlighted, ...props }, [
    b.node('Stack', { axis: 'h', spacing: 10, minHeight: 32, paddingX: 12, cornerRadius: 9, fill: 'primary', fillOpacity: highlighted ? 0.09 : 0, fillWidth: true, opacity: disabled ? 0.6 : 1 }, [
      b.node('Icon', { name: icon, size: 13, color: 'secondary', width: 18 }),
      b.node('Text', { text: title, size: 13, layoutPriority: 1, lineLimit: 1 }),
      ...(detail ? [b.node('Text', { text: detail, size: 13, color: disabled ? 'tertiary' : 'secondary', lineLimit: 1 })] : []),
      b.node('Spacer')
    ])
  ], press(action), ['onPress'])
}

/** The `@` menu (ComposerMentionMenu): recent or matching mentions, grouped by kind while browsing everything. */
export function mentionMenu(b: TreeBuilder, query: string, items: MentionItem[], loaded: boolean, hasRecent: boolean, selection: number, choose: (item: MentionItem) => void, fillWidth = false): PluginNode {
  const title = query ? `Mention matching “${query}”` : hasRecent ? 'Recent mentions' : 'Mention a skill, MCP server, agent, repository or task'
  const rows: PluginNode[] = []
  const browsing = !query && !hasRecent
  if (!browsing) rows.push(menuHeader(b, title, 'mention-menu-title'))
  if (!items.length) {
    rows.push(b.node('Text', { text: loaded ? `Nothing to mention matches “${query}”` : 'Loading…', size: 13, color: 'tertiary', paddingX: 12, paddingY: 8, testID: 'mention-menu-empty' }))
  }
  items.forEach((item, index) => {
    if (browsing && (index === 0 || items[index - 1].kind !== item.kind)) rows.push(menuHeader(b, sectionTitles[item.kind], `mention-section-${item.kind}`))
    rows.push(menuRow(b, {
      testID: `mention-item-${item.handle}`, label: `@${item.handle}`, value: `${kindTitles[item.kind]}: ${item.title}${item.detail ? ` — ${item.detail}` : ''}`,
      help: item.detail ? `@${item.handle} · ${item.detail}` : `@${item.handle}`
    }, mentionIcons[item.kind], item.title, item.detail, index === selection, false, () => choose(item)))
  })
  return menuPanel(b, 'mention-menu', 'Mentions', title, rows, fillWidth)
}

/**
 * A listed item with buttons (ComposerSlashMenu.itemRow): the row's surface holds the item's own
 * button and, after it, each of its buttons (`slash-<button>-<item>`), a small bordered button with
 * its text or a borderless icon, which press the item's button instead of choosing it.
 */
function itemRowWithButtons(b: TreeBuilder, item: SlashItem, icon: string, highlighted: boolean, choose: () => void, press: (button: string) => void): PluginNode {
  const buttons = (item.buttons ?? []).map(button => {
    const common = { testID: `slash-${button.id}-${item.id}`, label: button.label, help: button.help ?? button.label, disabled: button.disabled === true, destructive: button.destructive === true }
    return button.style === 'bordered'
      ? b.node('Button', { ...common, style: 'bordered', controlSize: 'small' }, [
        b.node('Label', { text: button.text ?? button.label, icon: button.icon ?? 'circle', size: 11, weight: 'medium' })
      ], event => { if (event === 'onPress') press(button.id) }, ['onPress'])
      : b.node('Button', { ...common, style: 'borderless', emphasis: 4, width: 26, height: 26 }, [
        b.node('Icon', { name: button.icon ?? 'ellipsis', size: 12, weight: 'medium', color: button.destructive ? 'red' : 'secondary' })
      ], event => { if (event === 'onPress') press(button.id) }, ['onPress'])
  })
  return b.node('Stack', { axis: 'h', spacing: 4, minHeight: 32, paddingTrailing: 6, cornerRadius: 9, fill: 'primary', fillOpacity: highlighted ? 0.09 : 0, fillWidth: true }, [
    b.node('Button', { style: 'plain', fillWidth: true, selected: highlighted, testID: `slash-item-${item.id}`, label: item.title, value: item.detail, help: item.help ?? item.title, disabled: item.disabled }, [
      b.node('Stack', { axis: 'h', spacing: 10, minHeight: 32, paddingLeading: 12, fillWidth: true, opacity: item.disabled ? 0.6 : 1 }, [
        b.node('Icon', { name: icon, size: 13, color: 'secondary', width: 18 }),
        b.node('Text', { text: item.title, size: 13, layoutPriority: 1, lineLimit: 1 }),
        ...(item.detail ? [b.node('Text', { text: item.detail, size: 13, color: 'secondary', lineLimit: 1 })] : []),
        b.node('Spacer')
      ])
    ], event => { if (event === 'onPress') choose() }, ['onPress']),
    ...buttons
  ])
}

/** The `/` menu (ComposerSlashMenu): matching commands, or a listed command's items. */
export function slashMenu(b: TreeBuilder, query: string, menu: SlashMenu | undefined, selection: number, choose: (index: number) => void,
  press: (index: number, button: string) => void = () => {}): PluginNode {
  const rows: PluginNode[] = []
  let title: string
  if (menu?.list && menu.command) {
    const command = menu.command
    title = menu.list.title || `/${command.name}`
    rows.push(menuHeader(b, title, 'slash-menu-title'))
    if (menu.list.pending) rows.push(b.node('Text', { text: menu.list.pending, size: 12, color: 'tertiary', paddingX: 12, testID: 'slash-menu-checking' }))
    if (!menu.list.items.length) {
      const empty = menu.filter ? `${menu.list.noMatch ?? 'No item matches'} “${menu.filter}”` : menu.list.empty ?? 'No items'
      rows.push(b.node('Text', { text: empty, size: 13, color: 'tertiary', paddingX: 12, paddingY: 8, testID: 'slash-menu-empty' }))
    }
    menu.list.items.forEach((item, index) => rows.push(item.buttons?.length
      ? itemRowWithButtons(b, item, item.icon ?? command.icon ?? 'command', index === selection, () => choose(index), button => press(index, button))
      : menuRow(b, {
        testID: `slash-item-${item.id}`, label: item.title, value: item.detail, help: item.help ?? item.title, disabled: item.disabled
      }, item.icon ?? command.icon ?? 'command', item.title, item.detail, index === selection, item.disabled === true, () => choose(index))))
  } else {
    title = query ? `Commands matching “/${query}”` : 'Commands'
    rows.push(menuHeader(b, title, 'slash-menu-title'))
    if (!menu?.commands.length) {
      rows.push(b.node('Text', { text: menu ? `No command matches “/${query}”` : 'Loading…', size: 13, color: 'tertiary', paddingX: 12, paddingY: 8, testID: 'slash-menu-empty' }))
    }
    menu?.commands.forEach((entry, index) => rows.push(menuRow(b, {
      testID: `slash-command-${entry.name}`, label: `/${entry.name}`, value: entry.disabledReason ?? entry.detail, help: entry.disabledReason ?? entry.detail, disabled: !entry.enabled
    }, entry.icon ?? 'command', `/${entry.name}`, entry.disabledReason ?? entry.detail, index === selection, !entry.enabled, () => choose(index))))
  }
  return menuPanel(b, 'slash-menu', 'Commands', title, rows)
}

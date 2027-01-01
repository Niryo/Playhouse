<!--
  The task conversation's composer (TaskConversationTranscriptView.composer with ComposerView):
  the agent's question form, the attached images, the provider notice and error, the queued
  follow-ups and the prompt suggestion, then the box with the CodeMirror editor and its toolbar,
  with the `@` and `/` menus floating over the transcript above it. ComposerState owns what it
  shows and runs every action as the bridge command the native window runs. Back calls `flush`,
  which saves what was typed since the last autosave.
-->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import { onDestroy, onMount, tick, untrack } from 'svelte'
  import ImageViewer from '../../conversation/ImageViewer.svelte'
  import type { Annotation, Task } from '../../../api'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import DispatchScope from '../../atoms/DispatchScope.svelte'
  import { goalElapsedSeconds } from '../../conversation/goalAchievements'
  import { setDispatch } from '../../atoms/common'
  import { setSlots } from '../../atoms/slots'
  import type { TranscriptStore } from '../../conversation/store.svelte'
  import { TreeBuilder } from '../board/model'
  import ComposerSchedule from '../ComposerSchedule.svelte'
  import PHIcon from '../../design/PHIcon.svelte'
  import { getComments } from '../../conversation/commentState.svelte'
  import { commentPrompt } from '../../conversation/comments'
  import Alert from '../Alert.svelte'
  import ChatEditor from './ChatEditor.svelte'
  import { composerTree, type ComposerItem, type ComposerModel } from './model'
  import { publishQueue } from '../../conversation/asyncQuestions.svelte'
  import { goalRow, mentionMenu, notices, pendingImages, questionForm, queuedPanel, slashMenu, suggestionChip } from './sections'
  import { ComposerState, effortTitles, providerNames } from './state.svelte'
  import { takeFixPrompt } from '../skills/fixPrompts'
  import { confirmPlugin } from '../../plugins/alerts.svelte'
  import { needsSuggestionsFolder, requestSuggestionsFolder } from '../suggestionsFolder.svelte'
  import { skillsFocus, type SkillsFocus } from '../../plugins/host'

  let { task, isNew, transcript, active = true, scheduleHint, scheduled, removed, fail, showRepositoryPicker, openSkills, assistantLabel, pluginActions, commentPages, folderPrompt = false, pluginEditor = false, savesOnClose = false }: {
    task: Task; isNew: boolean; transcript: TranscriptStore | undefined; active?: boolean; scheduleHint?: 'recurring'
    /** The provider and model the empty conversation names ("Codex · Luna"). */
    assistantLabel?: (label: string) => void
    scheduled: (leaves: boolean) => void; removed: (prompt: string | undefined) => void; fail: (message: string) => void
    showRepositoryPicker: () => void; openSkills: (focus: SkillsFocus) => void
    /** The composer placement's plugin entry buttons (ComposerView's pluginActions), beside the attach button. */
    pluginActions?: Snippet
    /** The earlier standalone chat pages a send's comments quote (standaloneChatPageIDs), which travel with it. */
    commentPages?: (comments: Annotation[]) => string[]
    /** A board task's send asks for the Suggestions from folder while it has none to run in (isRepositoryRootConfigured). */
    folderPrompt?: boolean
    /** A plugin editor's composer isn't offered OpenCode, which doesn't get Playhouse's plugin skill (isProviderOffered). */
    pluginEditor?: boolean
    /** Closing the view saves the draft: the pane beside a plugin page closes with no Back to save it. */
    savesOnClose?: boolean
  } = $props()
  /** isProviderOffered: ConversationManager.canRun, every provider but OpenCode for a plugin editor. */
  const offered = (id: string) => !pluginEditor || id !== 'opencode'

  // svelte-ignore state_referenced_locally
  const c = new ComposerState(task.id, transcript, transcript?.task ?? task, isNew)
  // The unsent review comments shown in the box (the task view owns them; the chat has none).
  const comments = getComments()
  // A send takes the unsent comments into its message (annotationPrompt): they leave the chip at
  // once and come back only when the send never reached the conversation.
  c.sendContext = {
    hasComments: () => (comments?.unsent.length ?? 0) > 0,
    take(text) {
      const taken = comments?.take() ?? []
      return {
        message: commentPrompt(text, taken), contextPages: taken.length ? commentPages?.(taken) : undefined,
        settle: outcome => { if (taken.length) comments?.delivered(taken, outcome !== 'failed') }
      }
    }
  }
  c.hostCalls = call => {
    if (call.name === 'openSkills') openSkills(skillsFocus(call.arguments as Record<string, unknown> | undefined))
    else if (call.name === 'openURL') {
      const url = (call.arguments as { url?: string } | undefined)?.url
      if (url) void window.playhouse.openExternal(url)
    } else if (call.name === 'editPlugin') {
      // The plugin's editor conversation, as its Edit item in the Plugins menu opens it.
      const pluginID = (call.arguments as { pluginID?: string } | undefined)?.pluginID
      // The draft without the typed command is saved first, so coming back doesn't bring the command back.
      // CodeMirror applies the command replacement in its next effect. Queue the
      // resulting draft behind any autosave still writing the typed command.
      if (pluginID) void tick().then(async () => {
        await c.persist('plugin_editor')
        try { await c.flush() } catch { return }
        await window.playhouse.pluginAction({ op: 'edit', pluginID })
      })
    }
    return true
  }
  c.confirm = confirmPlugin
  c.needsFolder = () => folderPrompt ? needsSuggestionsFolder(task.workspaceRoots) : Promise.resolve(false)
  c.requestFolder = requestSuggestionsFolder
  /** When a press on a disabled row of the `/` or `@` menu last started. */
  let menuPressedAt = -Infinity
  let schedule: ComposerSchedule | undefined = $state()
  let armed = $state<{ label: string; summary: string; disabled: boolean } | undefined>()
  /** confirmSchedule: a schedule that would run in the Suggestions from folder asks for it first, keeping the draft. */
  async function sendSchedule() {
    if (!armed || armed.disabled) return
    if (await c.needsFolder?.()) { c.requestFolder?.(); return }
    await schedule?.send()
  }
  let fullImage = $state<string | undefined>()
  let goalExpanded = $state(false)
  // The goal's reported time counts from when this window last saw its status (goalStatusUpdatedAt),
  // and ticks each second while the goal is active.
  let goalSeen = $state({ key: '', at: Date.now() })
  let goalNow = $state(Date.now())
  $effect(() => {
    const goal = c.goal
    const key = goal ? `${goal.objective}\u0000${goal.status}\u0000${goal.timeUsedSeconds ?? ''}` : ''
    if (key !== untrack(() => goalSeen.key)) goalSeen = { key, at: Date.now() }
    if (!goal) goalExpanded = false
    if (goal?.status !== 'active' || goal.timeUsedSeconds === undefined) return
    const timer = setInterval(() => { goalNow = Date.now() }, 1000)
    return () => clearInterval(timer)
  })
  // goalElapsedTime: the reported seconds less the generation's baseline, so a goal set after
  // another starts from zero.
  const goalElapsed = $derived(c.goal?.timeUsedSeconds === undefined ? undefined
    : goalElapsedSeconds(task.id.toUpperCase(), c.goal) + (c.goal.status === 'active' ? Math.max(0, goalNow - goalSeen.at) / 1000 : 0))

  // A board task's conversation is never read-only (the native view's isReadOnly stays false):
  // a Done task takes a follow-up, which reopens it in fresh worktrees.
  const readOnly = false
  const done = $derived(task.status === 'Done')
  // svelte-ignore state_referenced_locally
  if (isNew) c.focusRequest = 1

  /** The draft and selection a composer placement's plugin reads. */
  export function pluginContext() { return c.pluginContext() }
  /** A plugin's composer edit (Playhouse.ui.composer). */
  export function pluginEdit(edit: { kind: string; text?: string }) { if (!readOnly) c.pluginEdit(edit) }
  /** A plugin's setMode call: plan, or goal where the provider has it. */
  export function pluginSetMode(mode: string) {
    if (mode === 'goal') { if (c.supportsGoals) { c.enteringGoal = true; if (c.mode === 'plan') c.setMode('default') } } else c.setMode('plan')
  }

  /** Saves the draft typed since the last autosave (Back's saveAndBack). */
  export function flush(): Promise<void> { return c.flush() }
  /** Back: saves the draft and names an untitled task from it. */
  export function saveAndName(): Promise<void> { return c.saveAndName() }
  export function focus() { c.focusRequest++ }
  /** A cancelled schedule gives its message back to an empty composer. */
  export function restore(prompt: string | undefined) {
    if (!c.draft.trim() && prompt) c.typed(prompt, readOnly)
  }
  /** The Skills page's Use: the skill's command leads the draft, once (useSkill). */
  export function useSkill(token: string) {
    if (readOnly) return
    const draft = c.draft.trim()
    if (draft !== token && !draft.startsWith(token + ' ')) c.typed(draft ? `${token} ${draft}` : `${token} `, readOnly)
    c.focusRequest++
  }

  // The rest of the composer reads once the conversation has been read (it never delays the history).
  let opened = false
  let disposed = false
  // The prompt suggestion is polled until then (after a turn ends, or a recovery starts).
  let suggestUntil = 0
  $effect(() => {
    if (opened || (transcript && !transcript.loaded)) return
    opened = true
    untrack(() => {
      // A task Fix with Agent just created sends its prompt once its empty conversation shows.
      void c.open().then(() => {
        if (disposed) return
        const prompt = takeFixPrompt(task.id)
        if (prompt && !readOnly && !c.hasMessages) { c.draft = prompt; void c.send() }
      })
      void c.recoverSuggestion(transcript?.task?.status ?? task.status).then(started => {
        if (started) suggestUntil = Date.now() + 60_000
      })
    })
  })
  // A draft or a provider saved elsewhere: from the opening read's reconciled task, or the board's refreshed record.
  // svelte-ignore state_referenced_locally
  let seenTask = transcript?.task
  $effect(() => {
    const reconciled = transcript?.task
    if (!reconciled || reconciled === seenTask) return
    seenTask = reconciled
    untrack(() => {
      if (!c.draft && reconciled.hasUnsentDraft && !opened) c.restoreDraft(reconciled)
      else c.adopt(reconciled)
      c.followProvider(reconciled.provider)
    })
  })
  // svelte-ignore state_referenced_locally
  // A retained transcript can predate a draft saved on the board while the panel was closed.
  let seenBoard = transcript?.task && (task.draftRevision ?? 0) > (transcript.task.draftRevision ?? 0) ? undefined : task
  $effect(() => {
    const record = task
    if (record === seenBoard) return
    seenBoard = record
    untrack(() => {
      c.adopt(record)
      c.followProvider(record?.provider)
    })
  })

  // Another caller's change (a CLI send, queue or steer, a suggestion dismissed) raises the
  // conversation's revision: the queue and the suggestion are read again (conversationRevisions).
  $effect(() => {
    void transcript?.conversationRevision
    untrack(() => { if (opened) { void c.refreshQueue(); void c.loadSuggestion() } })
  })
  // The queue follows the turn: read when a turn starts or ends, and when a message joins the
  // conversation (a steer or a queued follow-up entering it); streamed text alone reads nothing.
  const messageCount = $derived(transcript?.messages.length ?? 0)
  $effect(() => {
    const active = c.providerTurnActive
    void messageCount
    untrack(() => { if (opened && (active || c.queue.length)) void c.refreshQueue() })
  })
  // The prompt suggestion arrives after its turn ends (a prediction, or a generated one): read it
  // when the turn ends, when the conversation changes, and for a minute after the turn.
  let wasActive = false
  $effect(() => {
    const active = c.activeTurn
    untrack(() => {
      if (wasActive && !active) {
        void c.refreshQueue(); void c.loadSuggestion(); if (c.goal || (c.provider === 'claude' && c.supportsGoals)) void c.loadGoal()
        suggestUntil = Date.now() + 60_000
      }
      wasActive = active
    })
  })
  $effect(() => {
    void transcript?.revision
    untrack(() => { if (opened && !c.activeTurn && !c.suggestion) void c.loadSuggestion() })
  })
  // A Goal another caller set or a Goal turn that ran on the thread is read again
  // (refreshGoalConversation), and so is the Goal when any turn starts, as a Claude goal works only
  // inside a turn whoever sent it.
  $effect(() => {
    void transcript?.goalRevision
    untrack(() => { if (opened && c.supportsGoals) void c.loadGoal() })
  })
  $effect(() => {
    const active = c.providerTurnActive
    untrack(() => { if (opened && active && c.supportsGoals) void c.loadGoal(true) })
  })
  // A turn that starts waiting on background work for the reader's reply offers its suggestion.
  $effect(() => {
    const waiting = c.waitingReplyTurnID
    untrack(() => { if (opened && waiting) void c.loadSuggestion() })
  })
  // The transcript's asynchronous question cards read Pending from this queue, and a queued
  // answer they send refreshes it.
  $effect(() => { publishQueue(task.id, c.queue) })
  onMount(() => {
    const queued = (event: Event) => {
      const detail = (event as CustomEvent<{ taskID?: string }>).detail
      if (detail?.taskID?.toUpperCase() === task.id.toUpperCase()) void c.refreshQueue()
    }
    window.addEventListener('playhouse:queue-changed', queued)
    return () => window.removeEventListener('playhouse:queue-changed', queued)
  })
  onMount(() => {
    const poll = setInterval(() => {
      if (c.providerTurnActive || c.queue.length) void c.refreshQueue()
      if (!c.suggestion && ((!c.activeTurn && Date.now() < suggestUntil) || c.waitingReplyTurnID)) void c.loadSuggestion()
    }, 2000)
    return () => clearInterval(poll)
  })
  onDestroy(() => {
    disposed = true
    if (savesOnClose) void c.flush().catch(error => console.error('The draft could not be saved.', error))
    c.dispose()
  })
  $effect(() => {
    const label = c.assistantLabel
    untrack(() => assistantLabel?.(label))
  })
  // A new question starts with no answers.
  // A history refresh replaces the request object; only a different question clears the answers.
  const questionID = $derived(c.userInputRequest?.id)
  $effect(() => {
    void questionID
    untrack(() => { c.answers = {} })
  })

  const hasSchedule = $derived(task.schedule?.kind !== 'recurring' || !task.existingConversation)

  /** TaskConversationComposerView.composerModel. */
  const model: ComposerModel = $derived.by(() => {
    const turnShown = !c.pausing && (c.responding || (c.providerTurnActive && !c.userInputRequest))
    const name = c.providerName
    let primary: ComposerModel['primary']
    if (armed) {
      primary = { kind: 'schedule', disabled: armed.disabled, help: `Schedule: ${armed.summary}`, label: armed.label, value: armed.summary, testID: 'send-message-button' }
    } else if (turnShown && (c.hasContent || c.hasComments)) {
      primary = { kind: 'send', disabled: readOnly || c.preparing, help: c.activeTurn ? 'Steer the current turn' : 'Send message', label: 'Send message', value: '', testID: 'send-message-button' }
    } else if (turnShown) {
      primary = { kind: 'stop', disabled: false, help: `Pause ${name} response`, label: 'Stop response', value: '', testID: 'pause-response-button' }
    } else {
      const disabled = readOnly || (!c.hasContent && !c.hasComments && !c.enteringGoal) || c.responding || c.historyLoading || !!c.userInputRequest || c.preparing
      primary = { kind: 'send', disabled, help: 'Send message', label: 'Send message', value: '', testID: 'send-message-button' }
    }
    const canSwitch = c.canSwitchProvider(readOnly) && !done
    // Before the daemon answers every provider is listed, as is the task's own if it was uninstalled.
    const installed = c.installs.length ? c.installs.filter(install => (install.isInstalled && offered(install.provider)) || install.provider === c.provider).map(install => install.provider)
      : Object.keys(providerNames).filter(offered)
    const providerItems: ComposerItem[] = installed.map(id => ({
      id, title: providerNames[id], checked: id === c.provider, help: `Run this task's next turns with ${providerNames[id]}`, testID: `conversation-provider-${id}`
    }))
    // The missing providers, each an install entry ("Add Claude" once one is installed).
    const awaitingInstall = c.awaitingInstall
    const installItems: ComposerItem[] = c.missingProviders.filter(offered).map(id => ({
      id: `install:${id}`, title: awaitingInstall ? providerNames[id] : `Add ${providerNames[id]}`, checked: false, icon: 'arrow.down.circle',
      help: `Install ${c.installs.find(install => install.provider === id)?.productName ?? providerNames[id]} with its official installer`,
      testID: `conversation-provider-install-${id}`
    }))
    const installingTitle = c.installing ? `Installing ${providerNames[c.installing]}…` : undefined
    const pickerModel = c.pickerOpen && c.pickerModel !== c.modelID ? c.pickerModel : c.selectedModel?.id ?? c.modelID
    const pickerEffort = c.pickerOpen ? c.pickerEffort : c.effort
    const plan = c.mode === 'plan'
    const hasRepositories = task.workspaceRoots.length > 0
    const startReason = hasRepositories ? undefined : 'Add a repository to this task to start implementing.'
    return {
      shortcuts: active,
      comments: (comments?.unsent.length ?? 0) > 0,
      header: !!c.goal && c.goal.status !== 'complete' && !readOnly && c.supportsGoals,
      placeholder: c.enteringGoal ? 'Set a goal to keep pursuing' : c.activeTurn || c.goal ? 'Ask for follow-up changes' : 'Message…',
      enabled: !readOnly && !c.preparing,
      attach: { disabled: readOnly || c.preparing, help: 'Attach images' },
      plugins: !!pluginActions && !readOnly,
      plan: { on: plan, help: plan ? 'Turn off Plan mode' : 'Plan before making changes' },
      optimizedContext: {
        on: c.optimizedContext,
        help: c.optimizedContext ? 'Turn off optimized context: follow-ups resume the whole conversation'
          : 'Optimized context: each follow-up starts a fresh session with your messages and the last answer, and the agent reads more on demand'
      },
      goal: c.supportsGoals ? { on: c.enteringGoal, help: c.enteringGoal ? 'Stop entering a goal' : 'Set a goal to keep pursuing' } : undefined,
      startImplementing: plan && !c.activeTurn && !readOnly && c.hasMessages && !c.userInputRequest ? {
        disabled: !hasRepositories || c.historyLoading || c.preparing,
        help: startReason ?? 'Switch to Code mode and start implementing this plan, with any text you typed as instructions',
        value: startReason ?? 'Available', unavailableReason: startReason, reasonColor: 'orange', reasonDisabled: readOnly
      } : undefined,
      provider: awaitingInstall ? {
        title: installingTitle ?? 'Install AI provider', value: 'none', label: installingTitle ?? 'Install AI provider',
        help: 'Install an AI provider to run this task', enabled: !c.installing, items: [], installItems, color: 'accent'
      } : {
        title: installingTitle ?? providerNames[c.provider] ?? c.provider, value: c.provider, label: `Provider: ${providerNames[c.provider] ?? c.provider}`,
        help: canSwitch ? 'Choose which assistant runs this task' : 'Wait for the current turn, questions, and queued follow-ups to finish before switching',
        enabled: canSwitch && !c.installing, items: providerItems, installItems
      },
      model: awaitingInstall ? undefined : {
        name: c.modelName, effort: effortTitles[c.effort], label: `Model: ${c.modelName}, effort: ${effortTitles[c.effort]}`, open: c.pickerOpen,
        refreshing: c.refreshing, models: c.models.map(option => ({ id: option.id, title: option.name, checked: option.id === pickerModel, help: `Select ${option.name}`, testID: `model-option-${option.id}` })),
        effortChoices: c.offeredEfforts.map(value => ({ value, label: effortTitles[value] })), selectedEffort: pickerEffort
      },
      schedule: hasSchedule ? { on: !!armed, help: '', open: false } : undefined,
      queueDisabled: c.activeTurn && !readOnly && c.draft.trim() ? c.preparing : undefined,
      primary
    }
  })

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const box = composerTree(model, {
      attach: () => void c.attach(),
      togglePlan: () => c.togglePlan(),
      toggleOptimizedContext: () => void c.toggleOptimizedContext(),
      toggleGoal: () => c.toggleGoal(),
      startImplementing: () => void c.send({ startsImplementation: true }),
      showRepositoryPicker,
      provider: id => void (id.startsWith('install:') ? c.installProvider(id.slice('install:'.length)) : c.switchProvider(id)),
      toggleModelPicker: () => void c.togglePicker(),
      dismissModelPicker: () => void c.closePicker(),
      refreshModels: () => void c.loadModels(),
      selectModel: id => c.selectModel(id),
      selectEffort: value => c.selectEffort(value),
      toggleSchedule: () => {},
      dismissSchedule: () => {},
      queue: () => void c.queueDraft(),
      primary: kind => {
        if (kind === 'stop') void c.stop(undefined, c.interaction('pause-response-button', 'stop', 'mouse'))
        else c.pressSend(readOnly, armed ? () => void sendSchedule() : undefined)
      }
    }, b).tree

    const above = []
    if (done) {
      const target = task.worktrees.map(worktree => worktree.mergeTarget).find(Boolean)
      const hint = `Archived · a follow-up reopens this task in a fresh worktree from ${target ?? 'the merge target'}`
      above.push(b.node('Label', { text: hint, icon: 'archivebox', size: 11, weight: 'medium', color: 'secondary', testID: 'archived-conversation-follow-up-hint', label: hint, fillWidth: true, frameAlign: 'center', paddingTop: 8 }))
    }
    const request = c.userInputRequest
    if (c.images.length) above.push(pendingImages(b, c.images, { open: url => { fullImage = url }, remove: index => c.removeImage(index) }))
    above.push(...notices(b, transcript?.actionNotice ?? '', c.providerNotice, c.error))
    const waiting = c.waitingFollowUps
    if (waiting.length) {
      above.push(queuedPanel(b, waiting, c.editing, {
        steer: message => void c.steerQueued(message),
        edit: message => c.startEditing(message),
        copy: message => void window.playhouse.copyText(message.text),
        remove: message => void c.removeQueued(message.id),
        retry: message => void c.retryQueued(message.id),
        editText: text => { if (c.editing) c.editing = { ...c.editing, text } },
        save: () => void c.saveEditing(),
        cancel: () => c.cancelEditing()
      }))
    }
    const suggestion = c.visibleSuggestion
    if (suggestion && !readOnly && !request) above.push(suggestionChip(b, suggestion.text, () => void c.sendSuggestion(), () => c.editSuggestion()))
    const header = c.goal && c.goal.status !== 'complete' && !readOnly && c.supportsGoals
      ? goalRow(b, c.goal, c.activeTurn ? 'Working' : 'Waiting', goalElapsed, goalExpanded, {
        pause: () => void c.goalAction('pause'), resume: () => void c.goalAction('resume'), clear: () => void c.goalAction('clear'),
        expand: () => { goalExpanded = !goalExpanded }
      })
      : undefined

    let menu
    const slash = c.slashMatch
    const mention = c.mentionMatch
    if (slash && !c.emptySlashCatalog) menu = slashMenu(b, slash.query, c.slashMenu, c.slashSelection, index => void c.chooseSlash(index), (index, button) => void c.chooseSlash(index, button))
    else if (mention) {
      menu = mentionMenu(b, mention.query, c.mentionItems, !!c.mentions, (c.mentions?.recentIDs.length ?? 0) > 0, c.mentionSelection,
        item => c.insertMention(item))
    }
    return {
      builder: b, box, header, menu,
      above: above.length ? b.node('Stack', { spacing: 8, align: 'leading', fillWidth: true }, above) : undefined
    }
  })

  // The agent's question form is drawn as the transcript's last row (ConversationUserInputForm
  // renders inline below the newest turn), built here from the answers this composer holds.
  const question = $derived.by(() => {
    const request = c.userInputRequest
    if (!request) return undefined
    const b = new TreeBuilder()
    const tree = questionForm(b, request, c.answers, c.answersComplete(request), {
      choose: (question, choice) => c.answer(question, { choice }),
      other: (question, text) => c.answer(question, { other: text, choice: '__other__' }),
      text: (question, text) => c.answer(question, { text }),
      submit: () => void c.submitAnswers(request)
    })
    return { key: request.id, builder: b, tree }
  })
  const questionKey = $derived(question?.key)
  $effect(() => {
    const key = questionKey
    const store = transcript
    if (!store) return
    store.trailing = key ? { key, render: questionRow } : undefined
    return () => { if (store.trailing?.key === key) store.trailing = undefined }
  })

  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ editor, comments: commentsSlot, header: headerSlot, schedule: scheduleSlot, plugins: pluginsSlot })

  const editorHelp = $derived(readOnly ? 'Archived conversation, read-only.'
    : c.historyLoading ? 'Composer unavailable while conversation history loads.'
      : armed ? 'Press Return to schedule this message.'
        : c.activeTurn ? 'Press Return to steer the current turn. Use Queue message to send after the turn.' : '')
</script>

{#snippet questionRow()}
  {#if question}
    <DispatchScope dispatch={(node, event, value) => question?.builder.dispatch(node, event, value)}>
      <AtomNode node={question.tree} />
    </DispatchScope>
  {/if}
{/snippet}

{#snippet editor()}
  <ChatEditor handles={c.mentions?.items.map(item => item.handle)} text={c.draft} placeholder={model.placeholder} enabled={model.enabled} focusRequest={c.focusRequest} edit={c.edit}
    help={editorHelp} change={text => c.typed(text, readOnly)}
    submit={() => c.submit(readOnly, armed ? () => void sendSchedule() : undefined, c.interaction('message-composer', 'send', 'return', readOnly))}
    steer={() => void c.steer()} caret={offset => c.caretMoved(offset)} selected={(location, length) => { c.selection = { location, length } }}
    focusChanged={focused => {
      // A press on the menu's disabled row (no mousedown reaches it to keep the focus here) doesn't close the menu.
      if (!focused && performance.now() - menuPressedAt < 500) { c.focusRequest++; return }
      c.focused = focused; if (focused) c.caretMoved(c.caret)
    }}
    key={key => c.key(key)} images={files => void c.paste(files)} />
{/snippet}

{#snippet commentsSlot()}
  {#if comments?.unsent.length}
    <!-- The unsent review comments' chip (pending-comment-count) with its Discard comments badge. -->
    <div class="comment-chips">
      <span class="comment-chip" data-testid="pending-comment-count">
        <PHIcon name="text.bubble" size={13} />{comments.unsent.length} comment{comments.unsent.length === 1 ? '' : 's'}
        <button type="button" class="discard-comments" data-testid="discard-pending-comments-button" aria-label="Discard comments"
          title="Discard comments" onclick={() => comments.discardAll()}><PHIcon name="xmark.circle.fill" size={14} /></button>
      </span>
    </div>
  {/if}
{/snippet}

{#snippet headerSlot()}
  {#if built.header}<AtomNode node={built.header} />{/if}
{/snippet}

{#snippet pluginsSlot()}
  {@render pluginActions?.()}
{/snippet}

{#snippet scheduleSlot()}
  <ComposerSchedule bind:this={schedule} {task} draft={c.draft} {scheduleHint} {scheduled} {removed} {fail}
    armedChanged={value => { armed = value }} />
{/snippet}

<div class="column" data-testid="chat-composer" role="group" aria-label="Composer">
  {#if built.above}<AtomNode node={built.above} />{/if}
  <div class="box">
    <!-- svelte-ignore a11y_no_static_element_interactions (the menu's rows are its controls; this only notes a press on a disabled one) -->
    {#if built.menu}<div class="menu" onpointerdown={event => { if ((event.target as Element | null)?.closest('button:disabled')) menuPressedAt = performance.now() }}><AtomNode node={built.menu} /></div>{/if}
    <AtomNode node={built.box} />
  </div>
</div>
{#if fullImage}
  <ImageViewer src={fullImage} close={() => { fullImage = undefined }} />
{/if}
{#if c.suggestionAwaitingReplace}
  <!-- The alert closes before running a button's action, so Replace keeps the suggestion it was shown for. -->
  <Alert close={() => { c.suggestionAwaitingReplace = undefined }} alert={{
    title: 'Replace your draft?', message: 'The message box already has text. Editing the suggestion replaces it.',
    buttons: [
      { title: 'Replace', role: 'destructive', testID: 'replace-draft-with-suggestion-button', help: 'Replace your draft with the suggested prompt', action: (awaiting => () => c.putSuggestionInComposer(awaiting))(c.suggestionAwaitingReplace) },
      { title: 'Keep Draft', role: 'cancel', testID: 'keep-draft-for-suggestion-button', help: 'Leave your draft as it is' }
    ]
  }} />
{/if}
{#if c.stopConfirmation}
  <!-- The alert closes before running a button's action, so Stop All confirms the ID the state kept. -->
  <Alert close={() => c.dismissStopConfirmation()} alert={{
    title: 'Stop background work?', message: 'This conversation has running background work. Stopping will end that work.',
    buttons: [
      { title: 'Stop All', role: 'destructive', testID: 'stop-background-work-button', help: 'Stop the turn and end its background work', action: () => void c.confirmStop() },
      { title: 'Keep Running', role: 'cancel', testID: 'keep-background-work-button', help: 'Leave the turn and its background work running' }
    ]
  }} />
{/if}

<style>
  .column { box-sizing: border-box; display: flex; flex-direction: column; gap: 8px; width: 100%; max-width: 820px; padding: 14px 28px 22px; margin: 0 auto; }
  .box { position: relative; }
  /* ComposerToolbarLayout: the actions and the controls share one row only while both fit at their
     natural widths; otherwise the controls move to a row of their own. */
  .box :global([data-testid="composer-toolbar"]) { flex-wrap: wrap; row-gap: 10px !important; }
  .box :global([data-testid="composer-toolbar"] > *) { flex-shrink: 0; max-width: 100%; }
  .box :global([data-testid="composer-toolbar"] > :last-child) { margin-left: auto; }
  .box :global([data-testid="composer-toolbar"] [data-atom="Text"]) { overflow-wrap: normal; word-break: normal; min-width: min-content; }
  /* The suggestion hugs its text, so its send arrow ends it, and wraps when the column is narrower. */
  .column :global([data-testid="prompt-suggestion-chip"]) { flex-shrink: 1; min-width: 0; }
  .menu { position: absolute; bottom: 100%; left: 14px; padding-bottom: 8px; z-index: 5; }
  .comment-chips { display: flex; gap: 8px; }
  .comment-chip {
    position: relative; display: inline-flex; align-items: center; gap: 6px; padding: 8px 12px; border-radius: 13px;
    background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent); box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 8%, transparent);
    font-size: 13px; font-weight: 500; color: color-mix(in srgb, var(--ph-color-primary) 82%, transparent);
  }
  .discard-comments {
    all: unset; position: absolute; top: -6px; right: -6px; display: inline-flex; color: rgb(0 0 0 / 0.7); cursor: default;
    border-radius: 50%; background: white;
  }
  .discard-comments:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
  :global(html[data-platform="darwin"]) .box :global([data-testid="pause-response-button"] [data-icon="stop.fill"]) { translate: 0.5px 0; }
  /* The native picker shows focus even when opened with the pointer. */
  :global(html[data-platform="darwin"] [data-testid$="model-picker-popover"] button:focus) {
    outline: var(--ph-focus-ring-width) solid color-mix(in srgb, var(--ph-color-accent) 65%, transparent);
    border-radius: 2px; outline-offset: 0;
  }
</style>

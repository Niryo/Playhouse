<!--
  The standalone chat (ChatSidebarLayout): 460 points wide below the header by default, with the
  board's columns starting past it; dragging its right border resizes it between 320 points and what
  the screen leaves the board, and the width is remembered. While it shows, the window's minimum
  width grows by its width, as the native window's does. It is part of the board, so a task conversation covers it and Back shows
  it again as it was. Its transcript is the paged, virtualized one a task shows, with the chat's
  narrower spacers, a separator titling each page (Recall on earlier ones), and the page labels
  beside it (PageAnchors), whose room widens the chat while they are out; Latest returns from an
  earlier page. Below it: the New page plus on the divider, the New page and Recalling chips,
  and the composer with Send in parallel. Beside it: the parallel pages' bubbles. Text selected in
  the transcript takes comments and side chats as a task's does (CommentLayer); a send carries the
  unsent comments and, whole, each earlier page they quote. The composer's toolbar puts the attach
  button and the actions first, then the model button, Send in parallel and Send, which move to a
  row of their own when the chat is too narrow for one.
-->
<script lang="ts">
  import { assets } from '../../design/assets'
  import SkillsPage from '../SkillsPage.svelte'
  import { queueFixPrompt } from '../skills/fixPrompts'
  let skillsShown = $state(false)
  import { onDestroy, onMount, tick, untrack } from 'svelte'
  import AtomNode from '../../atoms/AtomNode.svelte'
  import DispatchScope from '../../atoms/DispatchScope.svelte'
  import { TreeBuilder } from '../board/model'
  import { mentionMenu, notices, pendingImages, questionForm, suggestionChip } from '../composer/sections'
  import { ComposerState, effortTitles, providerNames } from '../composer/state.svelte'
  import ChatEditor from '../composer/ChatEditor.svelte'
  import { setSlots } from '../../atoms/slots'
  import { composerTree } from '../composer/model'
  import CommentLayer from '../../conversation/CommentLayer.svelte'
  import { CommentState, setComments } from '../../conversation/commentState.svelte'
  import { commentPrompt } from '../../conversation/comments'
  import ImageViewer from '../../conversation/ImageViewer.svelte'
  import PHIcon from '../../design/PHIcon.svelte'
  import Transcript from '../../conversation/Transcript.svelte'
  import { transcriptFor } from '../../conversation/store.svelte'
  import type { Navigation } from '../navigation.svelte'
  import Alert from '../Alert.svelte'
  import PageAnchors from './PageAnchors.svelte'
  import ParallelBubbles from './ParallelBubbles.svelte'
  import ParallelPlaceholder from './ParallelPlaceholder.svelte'
  import { ChatBubbles } from './bubbles.svelte'
  import { anchorsPushWidth, ChatPages, setChatPages } from './pages.svelte'
  import PluginSlot from '../../plugins/PluginSlot.svelte'
  import type { PluginRecord } from '../../../api'
  import type { PluginUIActions, SkillsFocus } from '../../plugins/host'
  import { alertPlugin, confirmPlugin } from '../../plugins/alerts.svelte'
  import PluginPresentation from '../../plugins/PluginPresentation.svelte'
  import { startPluginAuthoring } from '../../plugins/authoring'

  let { nav, chatID, embedded = false }: { nav: Navigation; chatID: string; embedded?: boolean } = $props()
  const widthKey = 'chatSidebarWidth', defaultWidth = 460, minimumWidth = 320
  /** The board's 980-point minimum and the 217-point sidebar keep their room (ChatSidebarLayout.clampedWidth). */
  function clamped(value: number) {
    const maximum = Math.max(defaultWidth, window.screen.availWidth - 980 - 217)
    return Math.round(Math.min(Math.max(value, minimumWidth), maximum))
  }
  let width = $state(clamped(Number(localStorage.getItem(widthKey)) || defaultWidth))
  let resizing: { startX: number; startWidth: number } | undefined
  function resizeStart(event: PointerEvent) {
    if (event.button !== 0) return
    event.preventDefault()
    ;(event.currentTarget as HTMLElement).setPointerCapture(event.pointerId)
    resizing = { startX: event.clientX, startWidth: width }
  }
  function resizeMove(event: PointerEvent) {
    if (resizing) width = clamped(resizing.startWidth + event.clientX - resizing.startX)
  }
  function resizeEnd() {
    if (!resizing) return
    resizing = undefined
    localStorage.setItem(widthKey, String(width))
  }
  // svelte-ignore state_referenced_locally
  const transcript = transcriptFor(chatID)
  transcript.historyOnly = true
  const bubbles = new ChatBubbles()
  const pages = new ChatPages(transcript, bubbles)
  setChatPages(pages)

  // The chat's composer runs the task composer's send, stop and question answers (the native chat
  // uses the same TaskConversationComposerView): sends carry the Recalling chips and New page.
  // svelte-ignore state_referenced_locally
  const c = new ComposerState(chatID, transcript, transcript.task, false)
  c.switchesMidTurn = true
  c.chatPages = () => {
    const extras = { contextPages: pages.recalled.map(page => page.id), newPage: pages.startsNewPage }
    pages.startsNewPage = false
    for (const page of pages.recalled) pages.forget(page.id)
    return extras
  }
  // Comments and side chats on the chat's text, as on a task's (the chat's are never read-only).
  // svelte-ignore state_referenced_locally
  const comments = new CommentState(chatID, transcript, () => false)
  setComments(comments)
  let history: HTMLElement | undefined = $state()
  /**
   * A send takes the unsent comments into its message (annotationPrompt), and each earlier page a
   * comment quotes travels with it (standaloneChatPageIDs). A send that never got there gives the
   * comments, the Recalling chips and the New page back; one whose prompt got there but failed
   * keeps the New page, as its turn was never filed on it.
   */
  c.sendContext = {
    hasComments: () => comments.unsent.length > 0,
    take(text) {
      const taken = comments.take()
      const recalled = pages.recalled, newPage = pages.startsNewPage, active = pages.activePageID
      const quoted = [...new Set(taken.map(item => pages.pageOf(transcript.messages.find(message => message.id === item.messageID))))]
        .filter((id): id is string => !!id && id !== active)
      return {
        message: commentPrompt(text, taken), contextPages: quoted,
        settle(outcome) {
          if (taken.length) comments.delivered(taken, outcome !== 'failed')
          if (outcome === 'failed') pages.recalled = [...pages.recalled, ...recalled.filter(page => !pages.recalled.some(item => item.id === page.id))]
          if (outcome !== 'sent' && newPage) pages.startsNewPage = true
        }
      }
    }
  }
  let composerOpened = false
  $effect(() => {
    if (composerOpened || !transcript.loaded) return
    composerOpened = true
    untrack(() => {
      c.followProvider(transcript.task?.provider)
      void c.open()
      void c.readSavedTask()
      void comments.load()
    })
  })
  // A draft saved elsewhere (the CLI) arrives with the opening read, as it does in a task's composer.
  let seenTask = transcript.task
  $effect(() => {
    const reconciled = transcript.task
    if (!reconciled || reconciled === seenTask) return
    seenTask = reconciled
    untrack(() => {
      if (!c.draft && reconciled.hasUnsentDraft && !composerOpened) c.restoreDraft(reconciled)
      else c.adopt(reconciled)
      c.followProvider(reconciled.provider)
    })
  })
  // The chat isn't on the board, so what another client saves is read when the store changes.
  onMount(() => window.playhouse.onChange(() => { if (composerOpened) void c.readSavedTask() }))
  // Closing the chat saves what was typed since the last autosave; the kept transcript holds it meanwhile.
  onDestroy(() => { void c.flush().catch(() => {}); c.dispose(); comments.dispose() })
  // The prompt suggestion arrives a moment after its turn ends (a Claude prediction): read when the
  // turn ends or the history changes, and for a minute after the turn, as a task's composer does.
  let suggestUntil = 0, wasActive = false
  $effect(() => {
    const active = c.activeTurn
    untrack(() => {
      if (wasActive && !active) { void c.loadSuggestion(); suggestUntil = Date.now() + 60_000 }
      wasActive = active
    })
  })
  $effect(() => {
    void transcript.revision
    untrack(() => { if (composerOpened && !c.activeTurn && !c.suggestion) void c.loadSuggestion() })
  })
  onMount(() => {
    const poll = setInterval(() => {
      if (!c.suggestion && !c.activeTurn && Date.now() < suggestUntil) void c.loadSuggestion()
    }, 2000)
    return () => clearInterval(poll)
  })
  /** The composer's notices (the agent's action notice, the provider notice and a send's error) above the box. */
  let fullImage = $state<string | undefined>()
  const above = $derived.by(() => {
    const b = new TreeBuilder()
    const nodes = [
      ...(c.images.length ? [pendingImages(b, c.images, { open: url => { fullImage = url }, remove: index => c.removeImage(index) })] : []),
      ...notices(b, transcript.actionNotice ?? '', c.providerNotice, c.error)
    ]
    const suggestion = c.visibleSuggestion
    if (suggestion && !c.userInputRequest) nodes.push(suggestionChip(b, suggestion.text, () => void c.sendSuggestion(), () => c.editSuggestion()))
    return nodes.length ? { b, tree: b.node('Stack', { spacing: 8, align: 'leading', fillWidth: true }, nodes) } : undefined
  })
  /** The `@` menu, over the transcript above the box and no wider than it, as the chat can be narrow. */
  const menu = $derived.by(() => {
    const mention = c.mentionMatch
    if (!mention) return undefined
    const b = new TreeBuilder()
    return { b, tree: mentionMenu(b, mention.query, c.mentionItems, !!c.mentions, (c.mentions?.recentIDs.length ?? 0) > 0, c.mentionSelection,
      item => c.insertMention(item), true) }
  })
  setSlots({ editor, plugins, parallel })
  const box = $derived.by(() => {
    const model = c.pickerOpen ? c.pickerModel : c.modelID
    const providers = c.installs.length ? c.installs.filter(item => item.isInstalled || item.provider === c.provider).map(item => item.provider) : Object.keys(providerNames)
    const stop = primary.kind === 'stop'
    return composerTree({
      placeholder: 'Message...', enabled: true, parallel: true, plugins: true,
      attach: { disabled: c.preparing, help: 'Attach images' },
      plan: { on: c.mode === 'plan', help: 'Plan before making changes' },
      goal: c.supportsGoals ? { on: c.enteringGoal, help: 'Set a goal to keep pursuing' } : undefined,
      provider: {
        title: c.providerName, value: c.provider, label: `Provider: ${c.providerName}`,
        help: c.activeTurn ? 'Choose which assistant runs parallel pages and the next turn' : 'Choose which assistant runs this chat', enabled: c.canSwitchProvider(false),
        items: providers.map(id => ({ id, title: providerNames[id], checked: id === c.provider, help: providerNames[id], testID: `conversation-provider-${id}` }))
      },
      primary: { ...primary, label: stop ? 'Stop response' : 'Send message', value: '', testID: stop ? 'pause-response-button' : 'send-message-button' },
      model: {
      name: c.modelName, effort: effortTitles[c.effort], label: `Model: ${c.modelName}, effort: ${effortTitles[c.effort]}`, open: c.pickerOpen,
      models: c.models.map(option => ({ id: option.id, title: option.name, checked: option.id === model, help: `Select ${option.name}`, testID: `model-option-${option.id}` })),
      effortChoices: c.offeredEfforts.map(value => ({ value, label: effortTitles[value] })), selectedEffort: c.pickerOpen ? c.pickerEffort : c.effort
      }
    }, {
      attach: () => void c.attach(), togglePlan: () => c.togglePlan(), toggleGoal: () => c.toggleGoal(),
      provider: id => void c.switchProvider(id), primary: pressPrimary,
      toggleOptimizedContext: () => void c.toggleOptimizedContext(), startImplementing: () => void c.send({ startsImplementation: true }),
      showRepositoryPicker() {}, toggleSchedule() {}, dismissSchedule() {}, queue() {},
      toggleModelPicker: () => void c.togglePicker(), dismissModelPicker: () => void c.closePicker(),
      selectModel: id => c.selectModel(id), selectEffort: value => c.selectEffort(value)
    })
  })
  // A new question starts with no answers.
  const questionID = $derived(c.userInputRequest?.id)
  $effect(() => {
    void questionID
    untrack(() => { c.answers = {} })
  })
  /** The agent's question form, drawn as the transcript's last row as in a task's conversation. */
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
    transcript.trailing = key ? { key, render: questionRow } : undefined
    return () => { if (transcript.trailing?.key === key) transcript.trailing = undefined }
  })
  /**
   * TaskConversationComposerView's primary button: Stop while a turn runs or a question waits (Send
   * takes its place once the draft has text, except while a question waits), else Send.
   */
  const primary = $derived.by(() => {
    const hasQuestion = !!c.userInputRequest || !!transcript.userInputRequest
    if (!c.pausing && (hasQuestion || c.responding || c.providerTurnActive)) {
      if ((c.hasContent || c.hasComments) && !hasQuestion) return { kind: 'send' as const, disabled: c.preparing, help: c.activeTurn ? 'Steer the current turn' : 'Send message' }
      return { kind: 'stop' as const, disabled: false, help: 'Pause response' }
    }
    return { kind: 'send' as const, disabled: (!c.hasContent && !c.hasComments) || c.responding || c.historyLoading || c.preparing, help: 'Send message' }
  })
  function pressPrimary() {
    if (primary.kind === 'stop') void c.stop(undefined, c.interaction('pause-response-button', 'stop', 'mouse'))
    else if (!primary.disabled) c.pressSend(false)
  }
  let anchorsShown = $state(false)
  let presented = $state<PluginRecord>()
  let focus = $state<SkillsFocus>(null)
  const pluginProps = () => ({ composer: c.pluginContext() })
  const actions: PluginUIActions = {
    alert: alertPlugin, confirm: confirmPlugin, openTask: id => void nav.openTask(id),
    openSkills: target => { focus = target; skillsShown = true },
    composer: edit => c.pluginEdit(edit)
  }
  const responding = $derived(transcript.watching || transcript.turnActive)
  const browsingEarlier = $derived(transcript.laterCount > 0)
  const offersNewPage = $derived(!pages.startsNewPage && transcript.messages.length > 0 && !responding)

  $effect(() => { if (!embedded) nav.chatWidth = width + (anchorsShown ? anchorsPushWidth : 0) })
  // The window's minimum counts the chat's own width, not the labels' push (boardMinimumWidth), so
  // opening the labels pushes the columns without growing the window, and folding them puts the
  // columns back where they were.
  $effect(() => { if (!embedded) void window.playhouse.setMinimumWidth(980 + 217 + width) })

  // The pages and bubbles follow the history once it shows (a turn filed on a page, a page renamed
  // or a parallel page closed into it): each idle history read (one the daemon's revisions asked
  // for) and a turn's end (refreshChatPageStatus). The page map is a read over the whole chat, so a
  // running turn's history polls don't re-read it.
  const pageKey = $derived(!transcript.loaded ? undefined : responding ? `running-${transcript.latestTurnID}` : transcript.revision)
  let refreshTimer: ReturnType<typeof setTimeout> | undefined
  function refreshPages() {
    clearTimeout(refreshTimer)
    refreshTimer = setTimeout(() => { void pages.refresh(); void bubbles.refresh() }, 100)
  }
  $effect(() => {
    if (pageKey === undefined) return
    refreshPages()
  })

  onMount(() => {
    // A store change reads the bubbles and the newest pages, and the chat's turn map only when a
    // page changed (filed, renamed or closed by the CLI). It never reads the history: the chat's own
    // history changes arrive as runtime revisions, so a task added while the chat is covered reads
    // none of it.
    const stopChanges = window.playhouse.onChange(() => {
      void bubbles.refresh()
      if (transcript.loaded && !responding) void pages.refreshIfPagesChanged()
    })
    const stopRuntime = window.playhouse.onConversationRuntime(() => void bubbles.refresh())
    return () => {
      clearTimeout(refreshTimer)
      stopChanges()
      stopRuntime()
      pages.dispose()
      bubbles.dispose()
      transcript.close()
      if (embedded) return
      nav.chatWidth = defaultWidth
      void window.playhouse.setMinimumWidth(980)
    }
  })

  async function focusComposer() {
    await tick()
    c.focusRequest++
  }
  const historyMenu = $derived.by(() => {
    const b = new TreeBuilder()
    const tree = b.node('Menu', {
      text: 'History', style: 'automatic', label: 'History', testID: 'page-chat-history', indicator: true,
      items: [[...pages.labels].reverse().map(item => ({ id: item.id, title: item.title, checked: !pages.startsNewPage && pages.currentPageID === item.id }))]
    }, [], (_, id) => { if (id) { pages.startsNewPage = false; void pages.jump(id) } }, ['onMenu'])
    return { b, tree }
  })
  function startNewPage() {
    pages.startsNewPage = true
    void transcript.showLatest()
    void focusComposer()
  }
  // Recall returns to the bottom of the chat and focuses the composer (ChatPageRecallButton).
  let recalledCount = 0
  $effect(() => {
    const count = pages.recalled.length
    if (count > recalledCount) void focusComposer()
    recalledCount = count
  })

  function sendInParallel() {
    const text = c.draft
    if (!text.trim()) return
    c.typed('', false)
    c.focusRequest++
    const recalled = pages.recalled
    pages.recalled = []
    void bubbles.send(text, recalled.map(page => page.id), restored => {
      if (!c.draft.trim()) c.typed(restored, false)
      for (const page of recalled) pages.recall(page)
    })
  }
</script>

<section class="chat" class:embedded data-testid="chat-sidebar" aria-label="Standalone chat" style:width={embedded ? '100%' : `${nav.chatWidth}px`}>
  <div class="history" bind:this={history}>
    {#if history}<CommentLayer {comments} container={history} />{/if}
    <Transcript store={transcript} standalone empty={emptyChat} inset={anchorsShown ? anchorsPushWidth : 0} />
    <!-- The history is the chat's width plus the labels' push: the labels measure the chat's own width,
      which their push doesn't change, so opening them can't fold them again before the layout catches up. -->
    {#if !embedded}<PageAnchors {pages} {width} jumpToBottom={() => void transcript.showLatest()}
      shownChange={shown => { anchorsShown = shown }} />{/if}
    {#if browsingEarlier}
      <button type="button" class="latest" data-testid="chat-jump-to-latest" aria-label="Jump to latest messages"
        title="Return to the newest messages" style:bottom="{offersNewPage ? 22 : 10}px" onclick={() => void transcript.showLatest()}>
        <PHIcon name="arrow.down" size={10} />Latest
      </button>
    {/if}
  </div>
  {#if offersNewPage}
    <!-- The New page plus on the divider between the transcript and the composer. -->
    <div class="new-page-rule" data-testid="new-chat-page-rule">
      <span class="rule"></span>
      <button type="button" class="new-page" data-testid="new-chat-page-button" aria-label="New page"
        title="New page: your next message starts a new topic without the current page's context" onclick={startNewPage}>
        <PHIcon name="plus" size={10} />
      </button>
      <span class="rule"></span>
    </div>
  {:else}
    <div class="divider"></div>
  {/if}
  <div class="composer-area">
    {#if embedded}
      <div class="page-tools">
        <button type="button" data-testid="page-new-chat" onclick={startNewPage}>New chat</button>
        <DispatchScope dispatch={(node, event, value) => historyMenu.b.dispatch(node, event, value)}>
          <AtomNode node={historyMenu.tree} />
        </DispatchScope>
        <div class="drop" role="region" aria-label="Drop here to add to the draft" data-testid="page-chat-drop"
          ondragover={event => event.preventDefault()} ondrop={event => {
            event.preventDefault()
            const text = event.dataTransfer?.getData('text/plain')
            if (text) { c.typed(c.draft ? c.draft + ' ' + text : text, false); void focusComposer() }
          }}>Drop here to add to the draft</div>
      </div>
    {/if}
    {#if pages.startsNewPage}
      <div class="new-page-separator" data-testid="new-chat-page-separator">
        <span class="rule"></span>
        <span class="new-page-title" data-testid="new-chat-page-title">New page</span>
        <button type="button" class="chip-remove" data-testid="new-chat-page-remove" aria-label="Remove new page"
          title="Remove the new page: the next message continues the current page" onclick={() => { pages.startsNewPage = false }}>
          <PHIcon name="xmark.circle.fill" size={11} />
        </button>
        <span class="rule"></span>
      </div>
    {/if}
    {#if pages.recalled.length}
      <div class="recalled">
        {#each pages.recalled as page (page.id)}
          <span class="recalled-chip" data-testid={`composer-recalled-page-${page.id}`} role="group" aria-label={`Recalling ${page.title}`}>
            <PHIcon name="clock.arrow.circlepath" size={11} />
            <span data-testid="composer-recalled-page-title">Recalling {page.title}</span>
            <button type="button" class="chip-remove" data-testid={`composer-recalled-page-remove-${page.id}`} aria-label={`Stop recalling ${page.title}`}
              title="Send the next message without recalling this conversation" onclick={() => pages.forget(page.id)}>
              <PHIcon name="xmark.circle.fill" size={11} />
            </button>
          </span>
        {/each}
      </div>
    {/if}
    {#if above}
      <DispatchScope dispatch={(node, event, value) => above?.b.dispatch(node, event, value)}><AtomNode node={above.tree} /></DispatchScope>
    {/if}
    <div class="composer" data-testid="chat-composer">
      {#if comments.unsent.length}
        <!-- The unsent review comments' chip (pending-comment-count) with its Discard comments badge. -->
        <div class="comment-chips">
          <span class="comment-chip" data-testid="pending-comment-count">
            <PHIcon name="text.bubble" size={13} />{comments.unsent.length} comment{comments.unsent.length === 1 ? '' : 's'}
            <button type="button" class="discard-comments" data-testid="discard-pending-comments-button" aria-label="Discard comments"
              title="Discard comments" onclick={() => comments.discardAll()}><PHIcon name="xmark.circle.fill" size={14} /></button>
          </span>
        </div>
      {/if}
      <div class="box">
        {#if menu}
          <!-- svelte-ignore a11y_no_static_element_interactions (the menu's rows are its controls; this only keeps the focus in the editor while one is pressed) -->
          <div class="menu" onmousedown={event => event.preventDefault()} onpointerdown={event => c.menuPressed(event.target)}>
            <DispatchScope dispatch={(node, event, value) => menu?.b.dispatch(node, event, value)}><AtomNode node={menu.tree} /></DispatchScope>
          </div>
        {/if}
        <DispatchScope dispatch={(node, event, value) => box.builder.dispatch(node, event, value)}>
          <AtomNode node={box.tree} />
        </DispatchScope>
      </div>
    </div>
  </div>
  <!-- The 1-point border with a 9-point grab strip that starts at it and reaches over the board,
       so the transcript's scroller along the border's inner side keeps its own pointer. -->
  {#if !embedded && !skillsShown}<div class="resize" data-testid="chat-sidebar-resize-handle" role="separator" aria-orientation="vertical" aria-label="Resize chat"
    aria-valuenow={width} aria-valuetext={`${width} points`} data-accessibility-value={`${width} points`}
    onpointerdown={resizeStart} onpointermove={resizeMove} onpointerup={resizeEnd} onpointercancel={resizeEnd} onlostpointercapture={resizeEnd}></div>{/if}
</section>
{#if presented}
  <div class="chat-plugin">
    <PluginPresentation bind:plugin={presented} taskID={chatID} props={pluginProps} {actions}><div></div></PluginPresentation>
  </div>
{/if}
{#if skillsShown}
  <div class="chat-skills">
    <SkillsPage taskID={chatID} {focus} close={() => { skillsShown = false }}
      use={token => {
        skillsShown = false
        if (c.draft.trim() !== token && !c.draft.trim().startsWith(token + ' ')) c.typed(token + ' ' + c.draft.trim(), false)
        void focusComposer()
      }}
      fixTask={(id, prompt) => { skillsShown = false; queueFixPrompt(id, prompt); void nav.openTask(id) }} />
  </div>
{/if}
<ParallelBubbles {bubbles} left={217 + nav.chatWidth + 12} closed={() => { void transcript.showLatest(); void pages.refresh() }} />
{#if bubbles.failure}
  <Alert alert={{ title: 'Parallel page', message: bubbles.failure, buttons: [{ title: 'OK', role: 'default' }] }} close={() => { bubbles.failure = undefined }} />
{/if}

{#snippet questionRow()}
  {#if question}
    <DispatchScope dispatch={(node, event, value) => question?.builder.dispatch(node, event, value)}>
      <AtomNode node={question.tree} />
    </DispatchScope>
  {/if}
{/snippet}

{#if fullImage}
  <ImageViewer src={fullImage} close={() => { fullImage = undefined }} />
{/if}
{#if c.suggestionAwaitingReplace}
  <Alert close={() => { c.suggestionAwaitingReplace = undefined }} alert={{
    title: 'Replace your draft?', message: 'The message box already has text. Editing the suggestion replaces it.',
    buttons: [
      { title: 'Replace', role: 'destructive', testID: 'replace-draft-with-suggestion-button', help: 'Replace your draft with the suggested prompt', action: (awaiting => () => c.putSuggestionInComposer(awaiting))(c.suggestionAwaitingReplace) },
      { title: 'Keep Draft', role: 'cancel', testID: 'keep-draft-for-suggestion-button', help: 'Leave your draft as it is' }
    ]
  }} />
{/if}
{#if c.stopConfirmation}
  <Alert close={() => c.dismissStopConfirmation()} alert={{
    title: 'Stop background work?', message: 'This conversation has running background work. Stopping will end that work.',
    buttons: [
      { title: 'Stop All', role: 'destructive', testID: 'stop-background-work-button', help: 'Stop the turn and end its background work', action: () => void c.confirmStop() },
      { title: 'Keep Running', role: 'cancel', testID: 'keep-background-work-button', help: 'Leave the turn and its background work running' }
    ]
  }} />
{/if}

 {#snippet editor()}
  <ChatEditor handles={c.mentions?.items.map(item => item.handle)} text={c.draft} placeholder="Message..." focusRequest={c.focusRequest} edit={c.edit}
    change={text => c.typed(text, false)} selected={(location, length) => { c.selection = { location, length } }}
    submit={() => { if (primary.kind === 'send' && !primary.disabled) c.submit(false, undefined, c.interaction('message-composer', 'send', 'return')) }}
    caret={offset => c.caretMoved(offset)} focusChanged={focused => c.focusMoved(focused)} key={key => c.key(key)}
    steer={() => void c.steer()} images={files => void c.paste(files)} />
{/snippet}
{#snippet plugins()}
        <!-- The composer placement's plugins (and Add Plugin mode's placeholder), as the native chat's composer shows them. -->
        {#if !embedded}
          <button class="parallel" type="button" data-testid="open-skills-button" aria-label="Skills"
            onclick={() => { focus = null; skillsShown = true }}><PHIcon name="sparkles" size={13} /></button>
        {/if}
        <PluginSlot placement="composerActions" taskID={chatID} axis="h" add={placement => void startPluginAuthoring(placement, nav, () => {})}
          props={pluginProps} {actions} open={plugin => { presented = plugin }} openPluginID={presented?.id} />
{/snippet}
{#snippet parallel()}
        <!-- Send in parallel sits just after Send (ParallelChatSendButton). -->
        <button type="button" class="parallel" data-testid="composer-send-in-parallel-button" aria-label="Send in parallel"
          title="Send in parallel: ask on a new page in a bubble beside the chat, while you keep chatting here"
          disabled={!c.draft.trim()} onclick={sendInParallel}><span aria-hidden="true" data-asset="ParallelSendIcon" style:mask={`url("${assets.get('ParallelSendIcon')}") center / contain no-repeat`}
            style="display:block;width:15px;height:15px;background:var(--ph-color-theme-accent)"></span></button>
{/snippet}
{#snippet emptyChat()}
  <div class="empty-stack">
  <!-- A parallel page asked before the chat's first message returns at its end. -->
  {#if pages.placeholders.end.length}
    <div class="empty-placeholders">
      {#each pages.placeholders.end as bubble (bubble.id)}<ParallelPlaceholder {bubble} />{/each}
    </div>
  {/if}
  <div class="empty" data-testid="empty-conversation">
    <PHIcon name="bubble.left.and.bubble.right" size={29} color="var(--ph-color-accent)" />
    <span class="model-prompt" data-testid="model-prompt" aria-label={`Send a message to ${c.assistantLabel}.`}>Send a message to {c.assistantLabel}.</span>
  </div>
  </div>
{/snippet}

<style>
  .chat-plugin { position: absolute; inset: 0; display: flex; z-index: 5; }
  .chat-skills { position: absolute; inset: 0 0 0 217px; z-index: 6; }
  .chat.embedded { left: 0; max-width: 100%; }
  .page-tools { display: flex; gap: 12px; align-items: center; }
  .page-tools button { all: unset; font-size: 13px; color: var(--ph-color-accent); }
  .drop { text-align: center; font-size: 12px; color: var(--ph-color-secondary); margin-left: auto; padding: 8px; }
  .chat {
    position: absolute; top: 0; bottom: 0; left: 217px; z-index: 2; box-sizing: border-box; display: flex; flex-direction: column;
    background: var(--ph-color-window); box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  .history { position: relative; flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; }
  .empty { flex: 0 0 356px; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 14px;
    color: var(--ph-color-secondary); font-size: 14px; }
  .empty-placeholders { padding: 0 24px 16px; }
  .latest {
    all: unset; position: absolute; left: 50%; transform: translateX(-50%); z-index: 3; display: inline-flex; align-items: center; gap: 4px;
    padding: 4px 10px; border-radius: 12px; font-size: 11px; font-weight: 600; color: var(--ph-color-primary); cursor: default;
    background: var(--ph-color-panel); box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 12%, transparent), 0 2px 5px rgb(0 0 0 / 0.2);
  }
  .divider { height: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 7%, transparent); }
  .new-page-rule { display: flex; align-items: center; gap: 8px; height: 22px; margin: -11px 0; position: relative; z-index: 2; flex-shrink: 0; }
  .rule { flex: 1 1 0; height: 1px; background: color-mix(in srgb, var(--ph-color-primary) 7%, transparent); }
  .new-page {
    all: unset; display: inline-flex; align-items: center; justify-content: center; width: 22px; height: 22px; border-radius: 11px; cursor: default;
    font-weight: 700; color: var(--ph-color-secondary); background: color-mix(in srgb, var(--ph-color-primary) 6%, transparent);
  }
  .new-page:hover { background: color-mix(in srgb, var(--ph-color-primary) 12%, transparent); }
  .composer-area { display: flex; flex-direction: column; gap: 8px; padding: 16px 28px 24px; flex-shrink: 0; }
  /* The suggestion hugs its text, so its send arrow ends it, and wraps when the chat is narrower. */
  .composer-area :global([data-testid="prompt-suggestion-chip"]) { flex-shrink: 1; min-width: 0; }
  .box { position: relative; }
  .menu { position: absolute; bottom: 100%; left: 0; right: 0; max-width: 460px; padding-bottom: 8px; z-index: 5; }
  .new-page-separator { display: flex; align-items: center; gap: 8px; }
  .new-page-separator .rule { background: color-mix(in srgb, var(--ph-color-primary) 13%, transparent); }
  .new-page-title { font-size: 11px; font-weight: 600; color: var(--ph-color-secondary); }
  .recalled { display: flex; flex-wrap: wrap; gap: 6px; }
  .recalled-chip {
    display: inline-flex; align-items: center; gap: 5px; padding: 4px 8px; border-radius: 10px; font-size: 11px; font-weight: 500;
    color: var(--ph-color-secondary); background: color-mix(in srgb, var(--ph-color-primary) 7%, transparent);
  }
  .chip-remove { all: unset; display: inline-flex; color: var(--ph-color-tertiary); cursor: default; }
  .chip-remove:hover { color: var(--ph-color-secondary); }
  .empty-stack { min-height: 100%; display: flex; flex-direction: column; }
  .chat:not(.embedded) { border-top: 1px solid color-mix(in srgb, var(--ph-color-primary) 13%, transparent); }
  .model-prompt { font-size: 14px; font-weight: 500; color: var(--ph-color-secondary); }
  .comment-chips { display: flex; gap: 8px; padding-bottom: 8px; }
  .comment-chip {
    position: relative; display: inline-flex; align-items: center; gap: 6px; padding: 8px 12px; border-radius: 13px;
    background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent); box-shadow: inset 0 0 0 1px color-mix(in srgb, var(--ph-color-primary) 8%, transparent);
    font-size: 13px; font-weight: 500; color: color-mix(in srgb, var(--ph-color-primary) 82%, transparent);
  }
  .discard-comments {
    all: unset; position: absolute; top: -6px; right: -6px; display: inline-flex; color: rgb(0 0 0 / 0.7); cursor: default;
    border-radius: 50%; background: white;
  }
  .parallel {
    all: unset; display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; border-radius: 13px; cursor: default;
    color: var(--ph-color-accent); background: color-mix(in srgb, var(--ph-color-accent) 14%, transparent);
  }
  .parallel:disabled { opacity: 0.45; }
  .resize { position: absolute; top: 0; bottom: 0; right: -8px; width: 9px; z-index: 3; cursor: col-resize; touch-action: none; }
</style>

<!--
  The standalone chat (ChatSidebarLayout): 460 points wide below the header by default, with the
  board's columns starting past it; dragging its right border resizes it between 320 points and what
  the screen leaves the board, and the width is remembered. While it shows, the window's minimum
  width grows by its width, as the native window's does. It is part of the board, so a task conversation covers it and Back shows
  it again as it was. Its transcript is the paged, virtualized one a task shows, with the chat's
  narrower spacers, a separator titling each page (Recall on earlier ones), and the page labels
  beside it (PageAnchors), whose room widens the chat while they are out; Latest returns from an
  earlier page. Below it: the New page plus on the divider, the New page and Recalling chips,
  and the composer with Send in parallel. Beside it: the parallel pages' bubbles.
-->
<script lang="ts">
  import SkillsPage from '../SkillsPage.svelte'
  import { queueFixPrompt } from '../skills/fixPrompts'
  let skillsShown = $state(false)
  import { onMount, tick } from 'svelte'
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

  let anchorsShown = $state(false)
  let draft = $state('')
  let presented = $state<PluginRecord>()
  let focus = $state<SkillsFocus>(null)
  let selection = $state({ location: 0, length: 0, text: '' })
  function readSelection() {
    if (!composer) return
    const { selectionStart: start, selectionEnd: end, value } = composer
    selection = { location: start, length: end - start, text: value.slice(start, end) }
  }
  const pluginProps = () => ({ composer: { draft, selection } })
  const actions: PluginUIActions = {
    alert: alertPlugin, confirm: confirmPlugin, openTask: id => void nav.openTask(id),
    openSkills: target => { focus = target; skillsShown = true },
    composer(edit) {
      if (!composer) return
      composer.focus()
      if (edit.kind === 'focus') return
      if (edit.kind === 'setDraft') composer.value = edit.text
      else {
        const end = selection.location + selection.length
        if (edit.kind === 'insertText') composer.setRangeText(edit.text, end, end, 'end')
        else composer.setRangeText(edit.text, selection.location, end, 'select')
      }
      draft = composer.value
      readSelection()
    }
  }
  let composer: HTMLTextAreaElement | undefined = $state()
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
  const pageKey = $derived(!transcript.loaded ? undefined : responding ? 'responding' : transcript.revision)
  let refreshTimer: ReturnType<typeof setTimeout> | undefined
  function refreshPages() {
    clearTimeout(refreshTimer)
    refreshTimer = setTimeout(() => { void pages.refresh(); void bubbles.refresh() }, 100)
  }
  $effect(() => {
    if (pageKey === undefined || pageKey === 'responding') return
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
    composer?.focus()
  }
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
    const text = draft
    if (!text.trim()) return
    draft = ''
    composer?.focus()
    void bubbles.send(text, restored => { if (!draft.trim()) draft = restored })
  }
</script>

<section class="chat" class:embedded data-testid="chat-sidebar" aria-label="Standalone chat" style:width="{nav.chatWidth}px">
  {#if embedded}
    <div class="page-tools">
      <button type="button" data-testid="page-new-chat" onclick={startNewPage}>New chat</button>
      <select aria-label="History" data-testid="page-chat-history" value={pages.startsNewPage ? '' : pages.currentPageID ?? ''}
        onchange={event => { pages.startsNewPage = false; void pages.jump(event.currentTarget.value) }}>
        <option value="" disabled>History</option>
        {#each [...pages.labels].reverse() as item}
          <option value={item.id}>{item.title}</option>
        {/each}
      </select>
    </div>
  {/if}
  <div class="history">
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
    <div class="composer" data-testid="chat-composer">
      <textarea onselect={readSelection} onkeyup={readSelection} onclick={readSelection} oninput={readSelection} onblur={readSelection} ondrop={event => {
        if (!embedded) return
        const text = event.dataTransfer?.getData('text/plain')
        if (!text) return
        event.preventDefault()
        draft = draft ? draft + ' ' + text : text
        void focusComposer()
      }} bind:this={composer} bind:value={draft} data-testid="message-composer" aria-label="Message" placeholder="Message..." rows="2"></textarea>
      <div class="controls">
        <!-- The composer placement's plugins (and Add Plugin mode's placeholder), as the native chat's composer shows them. -->
        {#if !embedded}
          <button class="parallel" type="button" data-testid="open-skills-button" aria-label="Skills"
            onclick={() => { focus = null; skillsShown = true }}><PHIcon name="sparkles" size={13} />Skills</button>
        {/if}
        <PluginSlot placement="composerActions" taskID={chatID} axis="h" add={placement => void startPluginAuthoring(placement, nav, () => {})}
          props={pluginProps} {actions} open={plugin => { presented = plugin }} openPluginID={presented?.id} />
        <span class="grow"></span>
        <button type="button" class="parallel" data-testid="composer-send-in-parallel-button" aria-label="Send in parallel"
          title="Send in parallel: ask on a new page in a bubble beside the chat, while you keep chatting here"
          disabled={!draft.trim()} onclick={sendInParallel}><PHIcon name="square.on.square" size={13} /></button>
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
        if (draft.trim() !== token && !draft.trim().startsWith(token + ' ')) draft = token + ' ' + draft.trim()
        void focusComposer()
      }}
      fixTask={(id, prompt) => { skillsShown = false; queueFixPrompt(id, prompt); void nav.openTask(id) }} />
  </div>
{/if}
<ParallelBubbles {bubbles} left={217 + nav.chatWidth + 12} closed={() => { void transcript.showLatest(); void pages.refresh() }} />
{#if bubbles.failure}
  <Alert alert={{ title: 'Parallel page', message: bubbles.failure, buttons: [{ title: 'OK', role: 'default' }] }} close={() => { bubbles.failure = undefined }} />
{/if}

{#snippet emptyChat()}
  <div class="empty" data-testid="empty-conversation">
    <PHIcon name="bubble.left.and.bubble.right" size={28} color="var(--ph-color-theme-accent)" />
    <span>Chat</span>
  </div>
  <!-- A parallel page asked before the chat's first message returns at its end. -->
  {#if pages.placeholders.end.length}
    <div class="empty-placeholders">
      {#each pages.placeholders.end as bubble (bubble.id)}<ParallelPlaceholder {bubble} />{/each}
    </div>
  {/if}
{/snippet}

<style>
  .chat-plugin { position: absolute; inset: 0; display: flex; z-index: 5; }
  .chat-skills { position: absolute; inset: 0 0 0 217px; z-index: 6; }
  .chat.embedded { left: 0; max-width: 100%; }
  .page-tools { display: flex; gap: 8px; justify-content: flex-end; padding: 8px; }
  .page-tools select { max-width: 60%; }
  .chat {
    position: absolute; top: 0; bottom: 0; left: 217px; z-index: 2; box-sizing: border-box; display: flex; flex-direction: column;
    background: var(--ph-color-window); box-shadow: 1px 0 0 light-dark(rgb(0 0 0 / 0.07), rgb(255 255 255 / 0.07));
  }
  .history { position: relative; flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; }
  .empty { flex: 1 1 auto; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 10px;
    color: var(--ph-color-secondary); font-size: 13px; }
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
  .composer-area { display: flex; flex-direction: column; gap: 8px; padding: 16px 28px 18px; flex-shrink: 0; }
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
  .composer {
    box-sizing: border-box; padding: 12px 14px; border-radius: 16px; background: var(--ph-color-panel);
    box-shadow: inset 0 0 0 1px light-dark(rgb(0 0 0 / 0.1), rgb(255 255 255 / 0.1));
  }
  textarea {
    box-sizing: border-box; width: 100%; min-height: 44px; max-height: 200px; resize: none; border: none; outline: none; padding: 0;
    background: transparent; color: var(--ph-color-primary); font: 14px var(--ph-font-system); line-height: 20px; field-sizing: content;
  }
  textarea::placeholder { color: var(--ph-color-tertiary); }
  .controls { display: flex; align-items: center; gap: 4px; padding-top: 8px; }
  .grow { flex: 1 1 auto; }
  .parallel {
    all: unset; display: inline-flex; align-items: center; justify-content: center; width: 26px; height: 26px; border-radius: 13px; cursor: default;
    color: var(--ph-color-accent); background: color-mix(in srgb, var(--ph-color-accent) 14%, transparent);
  }
  .parallel:disabled { opacity: 0.45; }
  .resize { position: absolute; top: 0; bottom: 0; right: -8px; width: 9px; z-index: 3; cursor: col-resize; touch-action: none; }
  button:focus-visible { outline: var(--ph-focus-ring-width) solid var(--ph-focus-ring-color); }
</style>

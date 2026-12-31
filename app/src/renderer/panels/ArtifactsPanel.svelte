<!--
  The conversation beside its artifacts (conversationAndArtifacts): the body on the left and, once
  the agent declares a deliverable (conversation artifact begin), the artifact sidebar at the right
  edge below the full-width header, with its tabs in declaration order and the Hide chevron in its
  first row. The sidebar opens by itself for the first artifact unless the reader hid it, slides
  in and out from the trailing edge (0.24 s, none with Reduce Motion), and keeps 326 points for
  the conversation, which its split handle can't take; narrower than that, it lies over the
  conversation at up to 420 points. The selected tab shows its published preview, or Generating…
  while the turn that declared it runs, else Preview unavailable. A new tab keeps the selection.
  Closing a tab only takes it off the strip until the sidebar is shown again after hiding.
  The list follows the store, so publishing refreshes its tab, and reopening reads it again.
-->
<script lang="ts">
  import { onMount, type Snippet } from 'svelte'
  import { cubicInOut } from 'svelte/easing'
  import type { Artifact } from '../../api'
  import Tree from './Tree.svelte'
  import { duration } from '../design/motion'
  import ArtifactPreview from './ArtifactPreview.svelte'
  import { artifactHandleTree, artifactHeaderTree, artifactStatusTree, defaultPaneWidth, paneGeometry, showArtifactsTree, type ArtifactActions } from './artifacts'

  let { taskID, children }: { taskID: string; children: Snippet<[number]> } = $props()

  let artifacts = $state.raw<Artifact[]>([])
  let presented = $state(false)
  let dismissed = $state(false)
  let closed = $state<string[]>([])
  const tabs = $derived(artifacts.filter(item => !closed.includes(item.id)))
  let selectedID = $state<string | undefined>()
  let paneWidth = $state(defaultPaneWidth)
  let dragStart: number | undefined
  // While the split handle drags, the HTML preview's frame (its own process) doesn't take the pointer.
  let resizing = $state(false)
  let available = $state(0)
  let generation = $state<string | undefined>()

  const geometry = $derived(paneGeometry(available, paneWidth))
  const showing = $derived(presented && artifacts.length > 0)
  const selected = $derived(tabs.find(item => item.id === selectedID) ?? tabs[0])

  const actions: ArtifactActions = {
    close: () => {
      if (tabs.length <= 1) return actions.hide()
      const index = tabs.indexOf(selected)
      // Read the neighbor before closing: tabs and selected follow the closed list.
      const next = tabs[index + 1] ?? tabs[index - 1]
      closed.push(selected.id)
      selectedID = next.id
    },
    copy: location => { void window.playhouse.copyText(location) },
    select: id => { selectedID = id },
    hide: () => { presented = false; dismissed = true },
    show: () => { closed = []; presented = true },
    drag: translation => {
      const start = dragStart ?? geometry.width
      dragStart = start
      resizing = true
      paneWidth = Math.min(Math.max(start - translation, geometry.minWidth), geometry.maxWidth)
    },
    dragEnd: () => { dragStart = undefined; resizing = false }
  }
  const header = $derived(artifactHeaderTree(tabs, selected, actions))
  const handle = artifactHandleTree(actions)
  const show = showArtifactsTree(actions)

  let reading = 0
  /** refreshArtifacts: the list as the store holds it; the first artifact opens the sidebar unless it was hidden. */
  async function refresh() {
    const read = ++reading
    let items: Artifact[]
    try { items = await window.playhouse.artifacts(taskID) } catch { return }
    if (read !== reading) return
    if (JSON.stringify(items) === JSON.stringify(artifacts)) return
    if (!artifacts.length && items.length && !dismissed) presented = true
    artifacts = items
  }

  onMount(() => {
    void refresh()
    const stopChanges = window.playhouse.onChange(() => void refresh())
    const stopRuntime = window.playhouse.onConversationRuntime(runtime => {
      const key = Object.keys(runtime.activeTurnGenerations).find(id => id.toUpperCase() === taskID.toUpperCase())
      generation = key ? runtime.activeTurnGenerations[key] : undefined
      void refresh()
    })
    return () => { stopChanges(); stopRuntime() }
  })

  /** move(edge: .trailing): the sidebar slides in from, and out to, the window's right edge. */
  function slide(_node: Element) {
    return { duration: duration('slow') > 0 ? 240 : 0, easing: cubicInOut, css: (t: number) => `transform: translateX(${(1 - t) * 100}%)` }
  }
  const generating = $derived(!!selected?.turnGeneration && !!generation && selected.turnGeneration.toLowerCase() === generation.toLowerCase())
</script>

<svelte:window onpointerup={() => { resizing = false }} onpointercancel={() => { resizing = false }} />

<div class="split" class:resizing bind:clientWidth={available}>
  <div class="body" aria-hidden={showing && geometry.compact ? 'true' : undefined}>
    {#if artifacts.length && !presented}<Tree tree={show.tree} builder={show.builder} />{/if}
    {@render children(available)}
  </div>
  {#if showing}
    <div class="sidebar" class:compact={geometry.compact} transition:slide>
      {#if !geometry.compact}
        <!-- The frame stops taking the pointer as the press begins, before the first move reaches it. -->
        <div class="handle" role="presentation" onpointerdown={() => { resizing = true }}><Tree tree={handle.tree} builder={handle.builder} axis="h" /></div>
      {/if}
      <section class="pane" data-testid="artifact-pane" aria-label="Artifacts" style:width="{geometry.width}px">
        <Tree tree={header.tree} builder={header.builder} />
        <div class="rule"></div>
        {#if selected?.published}
          {#key `${selected.id}:${selected.revision}`}<ArtifactPreview {taskID} artifact={selected} />{/key}
        {:else}
          <Tree tree={artifactStatusTree(generating)} />
        {/if}
      </section>
    </div>
  {/if}
</div>

<style>
  .split { position: relative; flex: 1 1 auto; min-height: 0; display: flex; overflow: hidden; }
  .split.resizing :global(iframe) { pointer-events: none; }
  .handle { display: contents; }
  .body { flex: 1 1 auto; min-width: 0; display: flex; flex-direction: column; }
  .sidebar { display: flex; flex-shrink: 0; }
  .sidebar.compact { position: absolute; top: 0; right: 0; bottom: 0; z-index: 3; }
  .pane { box-sizing: border-box; display: flex; flex-direction: column; overflow: hidden; background: var(--ph-color-window); }
  .rule { height: 1px; flex-shrink: 0; background: color-mix(in srgb, var(--ph-color-primary) 10%, transparent); }
</style>

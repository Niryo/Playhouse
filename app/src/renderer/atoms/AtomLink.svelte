<!--
  Link (AtomLink): its children as a link to `url`, drawn as a borderless button: the label in the
  accent color unless it colors itself, a pointing-hand cursor, and with `emphasis` that many
  points of padding around it and an accent capsule that fades in, growing slightly, on hover.
  Links in the Electron catalog are inert: activating one opens nothing. The app's own trees (a pull
  request's link) set a link opener, which opens the link in the browser.
-->
<script lang="ts">
  import AtomChildren from './AtomChildren.svelte'
  import AtomOutline from './AtomOutline.svelte'
  import { accessibility, css, frameStyle, linkOpener, parentAxis, setParentAxis } from './common'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()
  const prop = $derived(node.props ?? {})
  const axis = parentAxis()
  setParentAxis('h')
  const emphasis = $derived(typeof prop.emphasis === 'number' ? prop.emphasis : undefined)
  const url = $derived(typeof prop.url === 'string' ? prop.url : '')

  const open = linkOpener()
  function inert(event: Event) { event.preventDefault() }
  function activate(event: MouseEvent) {
    event.preventDefault()
    // A link inside a card mustn't also press the card.
    if (open) event.stopPropagation()
    if (open && url) open(url)
  }
</script>

<a class="ph-atom link" data-atom="Link" href={url || undefined} draggable="false" {...accessibility(prop)}
  style={css(frameStyle(prop, { axis }))} onclick={activate} onauxclick={inert}>
  <span class="content" class:emphasis={emphasis != null} style={emphasis != null ? `padding:${emphasis}px` : undefined}>
    <AtomChildren nodes={node.children} />
  </span>
  <AtomOutline atom="Link" />
</a>

<style>
  .link {
    display: inline-flex; align-items: var(--ph-frame-align, center); justify-content: var(--ph-frame-justify, center);
    color: var(--ph-color-accent); text-decoration: none; cursor: pointer; border-radius: 9999px;
    user-select: none; -webkit-user-select: none; -webkit-user-drag: none;
  }
  .link :global(*) { cursor: pointer; }
  .content { display: inline-flex; align-items: center; border-radius: 9999px; }
  .content.emphasis {
    transition: background-color var(--ph-duration-fast) var(--ph-ease-out), transform var(--ph-duration-fast) var(--ph-ease-out);
  }
  .link:hover .content.emphasis { background: color-mix(in srgb, var(--ph-color-accent) 14%, transparent); transform: scale(1.06); }
  @media (prefers-reduced-motion: reduce) { .content.emphasis { transition: none; } }
</style>

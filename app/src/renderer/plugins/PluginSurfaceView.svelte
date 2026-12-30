<!--
  One installed plugin's surface (PluginSurfaceView): the app's standard modal header (the
  plugin's icon and name, `plugin-surface-title`, and its close button, `plugin-surface-close`)
  and the atoms its script renders in the daemon's plugin runtime, kept live as its placement's
  context changes. The surface pads both by its presentation's inset and spaces the script's
  root atoms 12 apart, so a plugin needs no title or outer padding of its own. An inline or
  section plugin has no header: it is a section of its sidebar. Its errors show as
  `plugin-error`; a plugin's failure stays inside its own surface.
-->
<script lang="ts">
  import { onDestroy, untrack, type Snippet } from 'svelte'
  import type { PluginRecord } from '../../api'
  import AtomChildren from '../atoms/AtomChildren.svelte'
  import AtomNode from '../atoms/AtomNode.svelte'
  import DispatchScope from '../atoms/DispatchScope.svelte'
  import ModalHeader from '../atoms/containers/ModalHeader.svelte'
  import { greedyWidth, setDispatch } from '../atoms/common'
  import { setSlots } from '../atoms/slots'
  import type { PluginNode } from '../atoms/types'
  import { answerHostCall, type PluginUIActions } from './host'
  import { isInPlace, surfaceInset } from './registry.svelte'
  import { acquireSurface, releaseSurface } from './surface.svelte'

  let { plugin, taskID, props, actions, keepAliveKey, companion, hasContent = $bindable(true), draft = false }: {
    plugin: PluginRecord; taskID?: string; props?: Record<string, unknown>; actions: PluginUIActions
    keepAliveKey?: string; companion?: Snippet; hasContent?: boolean
    /** The plugin editor's preview: the plugin's unpublished draft runs instead of the installed plugin. */
    draft?: boolean
  } = $props()

  // svelte-ignore state_referenced_locally
  const surface = acquireSurface(keepAliveKey, `${plugin.folder}#${plugin.version}#${plugin.sourceSignature ?? ""}`, {
    pluginID: plugin.id, ...(taskID ? { taskID } : {}), ...(draft ? { draft: true } : {}), ...(props ? { props: $state.snapshot(props) as Record<string, unknown> } : {})
  })
  $effect(() => {
    const current = actions, builtIn = plugin.builtIn
    surface.host = call => answerHostCall(call, current, builtIn)
  })
  // The window's part of the props: a change replaces them and raises what it amounts to.
  let sent = untrack(() => JSON.stringify(props ?? {}))
  $effect(() => {
    const next = JSON.stringify(props ?? {})
    if (next === sent) return
    sent = next
    surface.update(JSON.parse(next))
  })
  onDestroy(() => releaseSurface(keepAliveKey, surface))
  // The app coming to the front, as `.phOnAppActivation` raises app.focus.
  $effect(() => window.playhouse.onAppFocus(() => surface.emit('app.focus')))

  const roots = $derived(surface.tree?.children ?? [])
  $effect(() => { hasContent = roots.length > 0 || issues.length > 0 })
  const inset = $derived(surfaceInset(plugin))
  const inPlace = $derived(isInPlace(plugin))
  /** A page with its own scroll areas needs the finite height below the header. */
  const ownsPageScroll = $derived(plugin.presentation === 'page' && roots.length === 1 && roots[0].props?.fillHeight === true)

  // A framed root with a flexible field needs the page column's offered
  // width. Otherwise the field's intrinsic measurement widens the entire list.
  const contentRoots = $derived(ownsPageScroll && greedyWidth(roots[0]) && !roots[0].props?.fillWidth
    ? [{ ...roots[0], props: { ...roots[0].props, fillWidth: true } }] : roots)
  const tree = $derived.by((): PluginNode => {
    let next = 1
    const node = (type: string, props: Record<string, unknown>, children: PluginNode[] = []): PluginNode => ({ id: -(next++), type, props, children })
    // The frame infers flexibility from the atom tree. A snippet's descendants
    // are outside that tree, so describe the header and scrolling body here.
    const slot = (name: string): PluginNode => ({
      id: -(next++), type: '#slot', text: name,
      props: { fillWidth: name === 'header' || (name === 'plugin' && ownsPageScroll),
        fillHeight: name === 'companion' || (name === 'plugin' && ownsPageScroll) }
    })
    const content = (common: Record<string, unknown>) => node('Stack', { spacing: 12, align: 'leading', ...common }, [slot('plugin')])
    const autoHeight = plugin.presentation === 'popover' && !plugin.height
    const body = () => autoHeight
      ? content({ fillWidth: true, paddingX: inset, paddingTop: inset / 2, paddingBottom: inset })
      : ownsPageScroll
      ? content({ fillWidth: true, fillHeight: true, paddingX: inset, paddingTop: inset / 2, paddingBottom: inset })
      : node('Scroll', { fillWidth: true, fillHeight: true }, [content({ fillWidth: true, paddingX: inset, paddingTop: inset / 2, paddingBottom: inset })])
    const children: PluginNode[] = inPlace ? [content({ fillWidth: true, paddingX: inset })] : [
      node('Stack', { paddingTop: inset, paddingBottom: 4, paddingLeading: inset, paddingTrailing: inset, fillWidth: true }, [slot('header')]),
      plugin.presentation === 'page'
        ? node('Stack', { axis: 'h', spacing: 0, fillWidth: true, fillHeight: true, clip: true }, [body(), ...(companion ? [node('Divider', {}), slot('companion')] : [])])
        : body()
    ]
    return node('Stack', { spacing: 0, align: 'leading', group: true, testID: `plugin-surface-${plugin.id}`, fillWidth: true, ...(inPlace || autoHeight ? {} : { fillHeight: true }) }, children)
  })

  const issues = $derived(surface.ended ? [surface.ended] : surface.errors)
  const errorNodes = $derived(issues.map((error, index): PluginNode => ({
    id: -1000 - index, type: 'Text', props: { text: error, size: 11, design: 'monospaced', color: 'red', selectable: true, testID: 'plugin-error' }
  })))
  setDispatch(() => {})
  setSlots({ header, plugin: pluginContent, companion: companionContent })
</script>

{#snippet header()}
  <ModalHeader title={plugin.name} icon={plugin.icon} titleSize={plugin.presentation === 'popover' ? 15 : 19} idPrefix="plugin-surface" onClose={() => actions.close?.()} />
{/snippet}
{#snippet pluginContent()}
  <DispatchScope dispatch={(node, event, value) => surface.dispatch(node, event, value)}>
    <AtomChildren nodes={contentRoots} />
  </DispatchScope>
  <AtomChildren nodes={errorNodes} />
{/snippet}
{#snippet companionContent()}{@render companion?.()}{/snippet}

<AtomNode node={tree} />

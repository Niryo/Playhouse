<!--
  A modal, sidebar or page plugin opened from a placement (PluginPresentationModifier), composed
  from the Modal, SidePanel and Page presentation atoms over the view that owns the placement
  (`children`): a sheet, a panel sliding in from the trailing edge, or a page over the whole view.
  The presented container carries `plugin-surface-<id>`. The plugin's header closes it; an open
  plugin follows its reloaded record (so a saved `state` reaches it), and one disabled or deleted
  while open closes.
-->
<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { PluginRecord } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch } from '../atoms/common'
  import { setSlots } from '../atoms/slots'
  import { TreeBuilder } from '../shell/board/model'
  import type { PluginUIActions } from './host'
  import PluginSurfaceView from './PluginSurfaceView.svelte'
  import PluginSurfaceBox from './PluginSurfaceBox.svelte'
  import { isActive, pluginRegistry, surfaceSize } from './registry.svelte'

  let { plugin = $bindable(), taskID, props, actions = {}, children, companion }: {
    plugin: PluginRecord | undefined; taskID?: string; props?: (plugin: PluginRecord) => Record<string, unknown> | undefined
    actions?: PluginUIActions; children: Snippet; companion?: Snippet
  } = $props()

  $effect(() => {
    if (!plugin) return
    const current = pluginRegistry.plugins.find(candidate => candidate.id === plugin!.id && isActive(candidate))
    if (!current) plugin = undefined
    else if (JSON.stringify(current) !== JSON.stringify(plugin)) plugin = current
  })

  const close = () => { plugin = undefined }
  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const kind = plugin?.presentation
    const size = plugin ? surfaceSize(plugin) : { width: 0, height: 0 }
    // The surface inside carries plugin-surface-<id>; the presentation's own sheet has none.
    let tree = b.slot('content', true)
    tree = b.keyed('modal', 'Modal', { isPresented: kind === 'modal', width: kind === 'modal' ? size.width : undefined, height: kind === 'modal' ? size.height : undefined,
      inset: 0, fillWidth: true, fillHeight: true }, [tree, ...(kind === 'modal' ? [b.slot('surface')] : [])],
      event => { if (event === 'onDismiss') close() }, ['onDismiss'])
    tree = b.keyed('side', 'SidePanel', { isPresented: kind === 'sidebar', width: kind === 'sidebar' ? size.width || 360 : 360, fillWidth: true, fillHeight: true }, [tree, ...(kind === 'sidebar' ? [b.slot('surface')] : [])])
    tree = b.keyed('page', 'Page', { isPresented: kind === 'page', fillWidth: true, fillHeight: true },
      [tree, ...(kind === 'page' ? [b.slot('surface')] : [])])
    return { tree, builder: b }
  })
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ content, surface })
</script>

<!-- The view under the presentations fills the placement; the atoms lay their first child out at its own size. -->
{#snippet content()}<div class="content">{@render children()}</div>{/snippet}
{#snippet surface()}
  {#if plugin}
    {#key JSON.stringify([plugin.id, plugin.version, plugin.sourceSignature])}
      <PluginSurfaceBox width={plugin.presentation === 'modal' ? surfaceSize(plugin).width : undefined}
        height={plugin.presentation === 'modal' ? surfaceSize(plugin).height : undefined}>
        <PluginSurfaceView {plugin} {taskID} props={props?.(plugin)} actions={{ ...actions, close }} {companion} />
      </PluginSurfaceBox>
    {/key}
  {/if}
{/snippet}

<AtomNode node={built.tree} />

<style>
  .content { align-self: stretch; flex: 1 1 auto; min-width: 0; min-height: 0; display: flex; flex-direction: column; }
</style>

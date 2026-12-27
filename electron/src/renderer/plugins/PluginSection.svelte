<!-- One section plugin: the host's Disclosure header and the plugin's surface (PluginSection). -->
<script lang="ts">
  import type { PluginRecord } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch } from '../atoms/common'
  import { setSlots } from '../atoms/slots'
  import { TreeBuilder } from '../shell/board/model'
  import type { PluginUIActions } from './host'
  import PluginSurfaceView from './PluginSurfaceView.svelte'

  let { plugin, props, actions }: { plugin: PluginRecord; props?: Record<string, unknown>; actions: PluginUIActions } = $props()
  /** The toggle's value until the saved state catches up. */
  let pending: boolean | undefined = $state()
  let hasContent = $state(false)
  const saved = $derived(plugin.state.collapsed === true)
  $effect(() => { if (pending === saved) pending = undefined })
  const collapsed = $derived(pending ?? saved)
  const hidden = $derived(collapsed || !hasContent)

  async function toggle(to: boolean) {
    pending = to
    const result = await window.playhouse.pluginAction({ op: 'state', pluginID: plugin.id, key: 'collapsed', value: to })
    if (!result.ok) pending = undefined
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    // The header is always in the tree, hidden until the plugin renders something: a tree whose
    // shape changed would remount the surface's slot, restarting the plugin with nothing drawn.
    const children = [b.node('Stack', { collapsed: !hasContent, fillWidth: true }, [
      b.node('Disclosure', { title: plugin.name, collapsed, toggleTestID: `plugin-section-${plugin.id}-toggle`, fillWidth: true }, [],
        event => { if (event === 'onToggle') void toggle(!collapsed) }, ['onToggle'])
    ])]
    // Every prop here is set whether or not it is collapsed, so collapsing never rebuilds the plugin's view.
    children.push(b.node('Stack', { clip: true, opacity: hidden ? 0 : 1, fillWidth: true }, [
      b.node('Stack', { collapsed: hidden, paddingTop: hidden ? 0 : 6, fillWidth: true }, [b.slot('surface', true)])
    ]))
    return { tree: b.node('Stack', { spacing: 0, align: 'leading', group: true, testID: `plugin-section-${plugin.id}`, paddingTop: hasContent ? 12 : 0, fillWidth: true }, children), builder: b }
  })
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  setSlots({ surface })
</script>

{#snippet surface()}
  <div class="surface" inert={hidden} aria-hidden={hidden} style:visibility={hidden ? 'hidden' : undefined}><PluginSurfaceView {plugin} {props} {actions} bind:hasContent /></div>
{/snippet}

<div class="section" aria-hidden={!hasContent}><AtomNode node={built.tree} /></div>

<style>
  .surface { display: contents; }
</style>

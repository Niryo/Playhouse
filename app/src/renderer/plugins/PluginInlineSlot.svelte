<!--
  One placement's inline plugins (PluginInlineSlot), rendered in place as sections of their
  sidebar or the task card's bottom row: an installed plugin's atoms without a header. A built-in
  inline plugin is the owner's own native view, so this draws only installed ones. With
  `keepAliveScope` (a task card), a plugin keeps running while its view is rebuilt elsewhere.
-->
<script lang="ts">
  import type { PluginRecord } from '../../api'
  import type { PluginUIActions } from './host'
  import PluginSurfaceView from './PluginSurfaceView.svelte'
  import { inlinePlugins } from './registry.svelte'

  let { placement, taskID, props, actions = {}, keepAliveScope }: {
    placement: string; taskID?: string; props?: (plugin: PluginRecord) => Record<string, unknown> | undefined
    actions?: PluginUIActions; keepAliveScope?: string
  } = $props()
  const plugins = $derived(inlinePlugins(placement).filter(plugin => !plugin.builtIn))
</script>

{#each plugins as plugin (`${plugin.id}#${plugin.version}#${plugin.sourceSignature ?? ""}`)}
  <PluginSurfaceView {plugin} {taskID} props={props?.(plugin)} {actions} keepAliveKey={keepAliveScope ? `${plugin.id}:${keepAliveScope}` : undefined} />
{/each}

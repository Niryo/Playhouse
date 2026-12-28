<!--
  The bottom of the board's sidebar (PluginSectionSlot): each installed section plugin under a
  collapsible header drawn from the Disclosure atom with the plugin's name
  (`plugin-section-<id>-toggle`), top to bottom, then Add Plugin mode's placeholder. The built-in
  Agents info section is the board's own view, drawn before these. A section stays mounted while
  collapsed, so its plugin keeps running; whether it is collapsed is its plugin state `collapsed`
  (open by default). A section whose plugin renders nothing hides, header included.
-->
<script lang="ts">
  import type { PluginRecord } from '../../api'
  import type { PluginUIActions } from './host'
  import PluginSection from './PluginSection.svelte'
  import PluginSlot from './PluginSlot.svelte'
  import { entryPlugins, pluginRegistry, sectionPlugins } from './registry.svelte'

  let { props, actions = {}, add = () => {} }: {
    props?: (plugin: PluginRecord) => Record<string, unknown> | undefined; actions?: PluginUIActions; add?: (placement: string) => void
  } = $props()
  const plugins = $derived(sectionPlugins('mainSidebarBottom').filter(plugin => !plugin.builtIn))
  // Mounted only when it draws something, so an empty slot adds no sidebar gap under Agents info.
  const placeholder = $derived(pluginRegistry.addMode || entryPlugins('mainSidebarBottom').length > 0)
</script>

<!-- The sections stack with only their own 12-point top padding between them, not the sidebar's gap. -->
{#if plugins.length}
  <div class="sections">
    {#each plugins as plugin (`${plugin.id}#${plugin.version}#${plugin.sourceSignature ?? ""}`)}
      <PluginSection {plugin} props={props?.(plugin)} {actions} />
    {/each}
  </div>
{/if}
{#if placeholder}<div class="placeholder"><PluginSlot placement="mainSidebarBottom" {actions} {add} /></div>{/if}

<style>
  .sections { display: flex; flex-direction: column; }
  .placeholder { padding-top: 12px; }
</style>

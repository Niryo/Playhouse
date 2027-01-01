<!--
  One plugin placement (PluginSlot), composed only of atoms: the entry buttons of the plugins
  installed there (`plugin-entry-<id>`) and, in Add Plugin mode, the highlighted "Add here"
  placeholder (`plugin-add-here-<placement>`). A popover plugin opens anchored to its button, with
  its `ui.confirm` asked inside the popover so it stays open; the others ask the owner (`open`) to
  present them, and their entry shows selected while presented.
-->
<script lang="ts">
  import type { PluginRecord } from '../../api'
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch, setParentAxis } from '../atoms/common'
  import { setSlots } from '../atoms/slots'
  import type { PluginNode } from '../atoms/types'
  import Alert, { type AlertModel } from '../shell/Alert.svelte'
  import { TreeBuilder } from '../shell/board/model'
  import type { PluginConfirmation, PluginUIActions } from './host'
  import PluginSurfaceView from './PluginSurfaceView.svelte'
  import PluginSurfaceBox from './PluginSurfaceBox.svelte'
  import { entryPlugins, iconOnly, placementTitle, pluginRegistry, surfaceSize } from './registry.svelte'

  let { placement, taskID, props, actions = {}, open = () => {}, add = () => {}, openPluginID, axis }: {
    placement: string; taskID?: string; props?: (plugin: PluginRecord) => Record<string, unknown> | undefined
    actions?: PluginUIActions; open?: (plugin: PluginRecord) => void; add?: (placement: string) => void; openPluginID?: string
    /** The parent stack's axis, where the slot sits in an atom tree. */
    axis?: 'v' | 'h'
  } = $props()

  const plugins = $derived(entryPlugins(placement))
  const icons = $derived(iconOnly(placement))
  let popover: string | undefined = $state()
  let confirmation: { question: PluginConfirmation; answer: (confirmed: boolean) => void } | undefined = $state()

  function closePopover() {
    confirmation?.answer(false)
    confirmation = undefined
    popover = undefined
  }

  /** Opening a task or a new task leaves the button's view, so the popover closes first. */
  function popoverActions(): PluginUIActions {
    return {
      ...actions,
      close: closePopover,
      confirm: actions.confirm && (question => new Promise<boolean>(resolve => {
        confirmation?.answer(false)
        confirmation = { question, answer: resolve }
      })),
      openTask: actions.openTask && (id => { closePopover(); actions.openTask!(id) }),
      newTask: actions.newTask && (schedule => { closePopover(); actions.newTask!(schedule) })
    }
  }

  const alert = $derived.by((): AlertModel | undefined => {
    if (!confirmation) return undefined
    const { question, answer } = confirmation
    return {
      title: question.title, message: question.message,
      buttons: [
        { title: question.confirm, role: question.destructive ? 'destructive' : 'default', testID: 'plugin-confirm-button', help: question.confirm, action: () => answer(true) },
        { title: 'Cancel', role: 'cancel', testID: 'plugin-confirm-cancel', help: 'Cancel', action: () => answer(false) }
      ]
    }
  })

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    // Keyed by plugin: another plugin's entry coming or going must not remount an open popover,
    // which would stop its plugin in the middle of what the user asked of it.
    const entry = (plugin: PluginRecord): PluginNode => {
      const selected = popover === plugin.id || plugin.id === openPluginID
      const button = b.keyed(`entry:${plugin.id}`, 'Button', { testID: `plugin-entry-${plugin.id}`, label: plugin.name, help: plugin.name, fillWidth: icons ? undefined : true }, [
        icons
          ? b.node('Icon', { name: plugin.icon, size: 12, weight: 'medium', color: selected ? 'accent' : 'secondary', width: 26, height: 24 })
          : b.node('Stack', { align: 'leading', fill: 'accent', fillOpacity: selected ? 0.14 : 0, cornerRadius: 8, fillWidth: true, paddingX: 12, paddingY: 9 }, [
            b.node('Label', { text: plugin.name, icon: plugin.icon, size: 12, weight: 'medium' })
          ])
      ], event => {
        if (event !== 'onPress') return
        if (plugin.presentation === 'popover') { if (popover === plugin.id) closePopover(); else popover = plugin.id }
        else open(plugin)
      }, ['onPress'])
      if (plugin.presentation !== 'popover') return button
      const size = surfaceSize(plugin)
      return b.keyed(`popover:${plugin.id}`, 'Popover', {
        isPresented: popover === plugin.id, arrowEdge: placement === 'composerActions' ? 'top' : 'trailing', width: size.width, inset: 0, spacing: 0,
        fillWidth: icons ? undefined : true
      }, [button, ...(popover === plugin.id ? [b.slot('surface', true)] : [])],
      event => { if (event === 'onDismiss' && !confirmation) closePopover() }, ['onDismiss'])
    }
    const children = plugins.map(entry)
    if (pluginRegistry.addMode) {
      const common = { testID: `plugin-add-here-${placement}`, label: 'Add here', help: `Add a plugin to the ${placementTitle[placement] ?? placement}`, fillWidth: icons ? undefined : true }
      children.push(b.node('Button', common, [
        icons
          ? b.node('Stack', { fill: 'accent', fillOpacity: 0.14, cornerRadius: 5, stroke: 'accent', dash: [3, 2], width: 26, height: 24 }, [
            b.node('Icon', { name: 'plus.square.dashed', size: 12, weight: 'semibold', color: 'accent' })
          ])
          : b.node('Stack', { align: 'leading', fill: 'accent', fillOpacity: 0.12, cornerRadius: 8, stroke: 'accent', dash: [4, 3], fillWidth: true, paddingX: 12, paddingY: 9 }, [
            b.node('Label', { text: 'Add here', icon: 'plus.square.dashed', size: 12, weight: 'semibold', color: 'accent' })
          ])
      ], event => { if (event === 'onPress') add(placement) }, ['onPress']))
    }
    const tree = children.length
      ? b.node('Stack', { axis: icons ? 'h' : 'v', spacing: icons ? 4 : 6, fillWidth: icons ? undefined : true }, children)
      : undefined
    return { tree, builder: b }
  })
  // svelte-ignore state_referenced_locally
  setParentAxis(axis ?? 'v')
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
  // Only one popover is open at a time, so one slot draws the open plugin's surface.
  const popoverPlugin = $derived(plugins.find(plugin => plugin.id === popover))
  setSlots({ surface: surfaceSlot })
</script>

{#snippet surfaceSlot()}
  {#if popoverPlugin}
    {@const size = surfaceSize(popoverPlugin)}
    {#key JSON.stringify([popoverPlugin.id, popoverPlugin.version, popoverPlugin.sourceSignature])}
      <PluginSurfaceBox width={size.width} height={size.height}>
        <PluginSurfaceView plugin={popoverPlugin} {taskID} props={props?.(popoverPlugin)} actions={popoverActions()} />
      </PluginSurfaceBox>
    {/key}
  {/if}
{/snippet}

{#if built.tree}<AtomNode node={built.tree} />{/if}
{#if alert}<Alert surfaceID={`plugin-surface-${popover}`} {alert} close={() => { confirmation = undefined }} />{/if}

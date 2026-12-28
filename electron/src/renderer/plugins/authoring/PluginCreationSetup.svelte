<!--
  The plugin setup (PluginCreationSetup), centered in the page it fills and composed of atoms: a
  name first (`plugin-creation-name`, Continue `plugin-creation-continue`), then how the plugin
  opens (`plugin-creation-presentation`, radio buttons) and Start creating
  (`plugin-creation-start`). Back (`plugin-creation-back`) leaves the setup; the second step's
  own Back returns to the name. A plugin at the board sidebar's bottom is always a collapsible
  section, so its Continue starts it at once.
-->
<script lang="ts">
  import AtomNode from '../../atoms/AtomNode.svelte'
  import { setDispatch } from '../../atoms/common'
  import { TreeBuilder } from '../../shell/board/model'

  let { placement, starting, cancel, start }: {
    placement: string; starting: boolean; cancel: () => void; start: (name: string, presentation: string) => void
  } = $props()

  let name = $state('')
  let hasName = $state(false)
  let presentation = $state('popover')
  let focusRequest = $state(0)
  const trimmed = $derived(name.trim())
  const presentations = [
    { value: 'popover', label: 'Popover' }, { value: 'modal', label: 'Modal' },
    { value: 'sidebar', label: 'Side panel' }, { value: 'page', label: 'Page' }
  ]

  function next() {
    if (!trimmed || starting) return
    if (placement === 'mainSidebarBottom') start(trimmed, 'section')
    else hasName = true
  }

  const built = $derived.by(() => {
    const b = new TreeBuilder()
    const button = (text: string, props: Record<string, unknown>, press: () => void) =>
      b.node('Button', { style: 'automatic', label: text, ...props }, [b.node('Text', { text })], event => { if (event === 'onPress') press() }, ['onPress'])
    const children = [
      button('Back', { testID: 'plugin-creation-back', help: 'Cancel plugin creation' }, cancel),
      b.node('Text', { text: hasName ? 'How should it open?' : 'Name your plugin', weight: 'bold', textStyle: 'title' }),
      b.node('Text', { text: hasName ? `Choose how ${trimmed} appears when opened.` : 'Give your plugin a name to get started.', color: 'secondary' })
    ]
    if (hasName) {
      children.push(
        b.node('Segmented', { style: 'radio', showsLabel: true, selected: presentation, options: presentations, testID: 'plugin-creation-presentation', label: 'How should it open?' }, [],
          (event, value) => { if (event === 'onChange' && value) presentation = value }, ['onChange']),
        b.node('Stack', { axis: 'h', spacing: 8 }, [
          button('Back', { help: 'Change plugin name' }, () => { hasName = false; focusRequest += 1 }),
          button('Start creating', { testID: 'plugin-creation-start', help: 'Start creating this plugin', disabled: starting }, () => start(trimmed, presentation))
        ])
      )
    } else {
      children.push(
        b.keyed('plugin-creation-name', 'TextField', { text: name, placeholder: 'Plugin name', testID: 'plugin-creation-name', label: 'Plugin name', autoFocus: true, focusRequest }, [],
          (event, value) => {
            if (event === 'onChange') name = value ?? ''
            else if (event === 'onSubmit') next()
          }, ['onChange', 'onSubmit']),
        button('Continue', {
          testID: 'plugin-creation-continue', disabled: !trimmed || starting,
          help: placement === 'mainSidebarBottom' ? 'Start creating this plugin' : 'Choose how the plugin opens'
        }, next)
      )
    }
    return { tree: b.node('Stack', { axis: 'v', spacing: 20, align: 'leading', fillWidth: true }, children), builder: b }
  })
  setDispatch((node, event, value) => built.builder.dispatch(node, event, value))
</script>

<div class="setup" data-testid="plugin-creation-setup">
  <div class="column"><AtomNode node={built.tree} /></div>
</div>

<style>
  .setup { position: absolute; inset: 0; display: flex; align-items: center; justify-content: center; background: var(--ph-color-window); }
  .column { width: 100%; max-width: 420px; display: flex; }
</style>

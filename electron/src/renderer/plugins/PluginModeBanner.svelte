<!-- Add Plugin mode's bar across the top of the window, with its Close button (PluginModeBanner). -->
<script lang="ts">
  import AtomNode from '../atoms/AtomNode.svelte'
  import { setDispatch } from '../atoms/common'
  import { TreeBuilder } from '../shell/board/model'

  const b = new TreeBuilder()
  const tree = b.node('Stack', { axis: 'h', spacing: 10, fill: 'accent', fillOpacity: 0.16, fillWidth: true, paddingX: 16, paddingY: 7, group: true, testID: 'plugin-mode-banner' }, [
    b.node('Icon', { name: 'puzzlepiece.extension', size: 12, weight: 'semibold', color: 'accent' }),
    b.node('Text', { text: 'Add Plugin mode: press an \u201cAdd here\u201d spot to choose where your plugin\u2019s button goes.', size: 12, weight: 'medium', testID: 'plugin-mode-banner-text' }),
    b.node('Spacer', { minLength: 0 }),
    b.node('Button', { style: 'bordered', controlSize: 'small', testID: 'plugin-mode-close', label: 'Close Add Plugin mode', help: 'Leave Add Plugin mode' },
      [b.node('Text', { text: 'Close', size: 11, weight: 'medium' })],
      event => { if (event === 'onPress') void window.playhouse.pluginAction({ op: 'mode', enabled: false }) }, ['onPress'])
  ])
  setDispatch(b.dispatch)
</script>

<AtomNode node={tree} />

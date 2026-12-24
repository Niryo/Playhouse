<!--
  The app's standard modal header (AtomModalHeader), composed of atoms as the native one is: a
  row Stack (spacing 10, top aligned) of an optional accent Icon, a column Stack of the title
  (19-point semibold rounded, `<idPrefix>-title`) over an optional secondary subtitle, filling the
  row 8 points short of the close Button (`<idPrefix>-close`), shown only with an `onClose`.
  The atoms raise their events here instead of to a plugin: the close Button's press is onClose.
-->
<script lang="ts">
  import AtomNode from '../AtomNode.svelte'
  import { setDispatch } from '../common'
  import type { PluginNode } from '../types'

  let { title, subtitle, icon, titleSize = 19, idPrefix, onClose }:
    { title: string; subtitle?: string; icon?: string; titleSize?: number; idPrefix: string; onClose?: () => void } = $props()

  const closeID = -9
  setDispatch((node, event) => { if (node.id === closeID && event === 'onPress') onClose?.() })

  const header = $derived.by((): PluginNode => {
    const children: PluginNode[] = []
    if (icon) children.push({ id: -2, type: 'Icon', props: { name: icon, size: titleSize - 1, weight: 'semibold', color: 'accent',
      minWidth: titleSize + 5, minHeight: titleSize + 5 } })
    const texts: PluginNode[] = [{ id: -4, type: 'Text', props: { text: title, size: titleSize, weight: 'semibold', design: 'rounded',
      lineLimit: 2, testID: `${idPrefix}-title` } }]
    if (subtitle) texts.push({ id: -5, type: 'Text', props: { text: subtitle, size: 12, color: 'secondary', lineLimit: 2 } })
    children.push({ id: -3, type: 'Stack', props: { spacing: 3, align: 'leading', fillWidth: true, frameAlign: 'leading', paddingTrailing: 8 },
      children: texts })
    if (onClose) children.push({ id: closeID, type: 'Button', events: ['onPress'],
      props: { emphasis: 5, testID: `${idPrefix}-close`, label: `Close ${title}`, help: 'Close' },
      children: [{ id: -10, type: 'Icon', props: { name: 'xmark', size: 11, weight: 'semibold', color: 'secondary', width: 20, height: titleSize + 5 } }] })
    return { id: -1, type: 'Stack', props: { axis: 'h', spacing: 10, align: 'top', fillWidth: true }, children }
  })
</script>

<AtomNode node={header} />

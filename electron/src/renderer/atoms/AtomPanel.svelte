<!--
  Panel (AtomPanel): a composite atom, shorthand for the column Stack with a surface that
  PanelProps.stack describes, drawn by the Stack atom's own view: fill primary at 0.05, corner
  radius 8, align leading (or center), one accessibility group, a border only with a stroke,
  and padded 12 unless its padding is set.
-->
<script lang="ts">
  import AtomStack from './AtomStack.svelte'
  import type { PluginNode } from './types'

  let { node }: { node: PluginNode } = $props()

  /** The Stack this Panel stands for (PanelProps.stack), with the common props kept. */
  const stack = $derived.by((): PluginNode => {
    const prop = node.props ?? {}
    const stroked = prop.stroke != null
    const props: Record<string, any> = {
      ...prop,
      axis: 'v',
      align: prop.align === 'center' ? 'center' : 'leading',
      group: true,
      fill: prop.fill ?? 'primary',
      fillOpacity: prop.fillOpacity ?? 0.05,
      cornerRadius: prop.cornerRadius ?? 8,
      padding: prop.padding ?? 12,
      strokeOpacity: stroked ? prop.strokeOpacity : undefined,
      strokeWidth: stroked ? prop.strokeWidth : undefined,
      dash: stroked ? prop.dash : undefined
    }
    for (const key of Object.keys(props)) if (props[key] === undefined) delete props[key]
    return { ...node, props }
  })
</script>

<AtomStack node={stack} atom="Panel" />

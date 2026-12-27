/**
 * The catalog pages' frames as atom trees, as PluginCatalogView and AtomCatalogPage compose them:
 * a page column (its title, then its content, inset 24 and as wide as the detail), an atom page's
 * surface and Props list, and a composite's comparison columns (the JavaScript page beside the
 * Electron composite built from the same sample), each one accessibility container.
 */
import type { PluginNode } from '../atoms/types'
import type { TreeBuilder } from '../shell/board/model'

/** catalogPageColumn: the title, then the content, inset 24. */
export function pageColumn(b: TreeBuilder, title: string, content: PluginNode[]): PluginNode {
  return b.node('Stack', { spacing: 18, align: 'leading', fillWidth: true, paddingX: 24, paddingY: 24 }, [
    b.node('Text', { text: title, size: 17, weight: 'semibold', testID: 'plugin-catalog-title' }),
    ...content
  ])
}

/** AtomCatalogPage: the page on a faint surface, then the atom's props and events. */
export function atomPage(b: TreeBuilder, atom: string, schema: { props: string[]; events: string[] } | undefined, common: string[]): PluginNode {
  const props = schema?.props ?? []
  const events = schema?.events ?? []
  return pageColumn(b, atom, [
    b.node('Stack', { align: 'leading', group: true, fill: 'primary', fillOpacity: 0.04, cornerRadius: 10, testID: 'plugin-catalog-surface', fillWidth: true, paddingX: 16, paddingY: 16 },
      [b.slot('surface')]),
    b.node('Stack', { spacing: 4, align: 'leading' }, [
      b.node('Text', { text: 'Props', size: 13, weight: 'bold' }),
      b.node('Text', { text: props.length ? props.join(', ') : 'none of its own', size: 11, design: 'monospaced', testID: 'plugin-catalog-props' }),
      ...(events.length ? [b.node('Text', { text: `Events: ${events.join(', ')}`, size: 11, design: 'monospaced' })] : []),
      b.node('Text', { text: `Every atom also takes: ${common.join(', ')}`, size: 11, color: 'secondary' })
    ])
  ])
}

/** comparisonColumn: one side of a comparison, one accessibility container named `testID`. */
export function comparisonColumn(b: TreeBuilder, title: string, width: number, testID: string, content: PluginNode[]): PluginNode {
  return b.node('Stack', { spacing: 10, align: 'leading', group: true, testID, width, frameAlign: 'leading' }, [
    b.node('Text', { text: title, size: 13, weight: 'bold' }),
    ...content
  ])
}

/** comparisonRow: two comparison columns side by side. */
export function comparisonRow(b: TreeBuilder, columns: PluginNode[]): PluginNode {
  return b.node('Stack', { axis: 'h', spacing: 28, align: 'top' }, columns)
}

export const javaScriptTitle = 'JavaScript (React → atoms)'
export const nativeTitle = 'Electron (atoms)'

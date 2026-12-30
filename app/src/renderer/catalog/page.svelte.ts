/**
 * Catalog page helpers shared by the atom snapshot canvas (Snapshot.svelte), which renders a
 * page headlessly through plugin.render; the Plugin Catalog window runs its pages live
 * (CatalogSurface.svelte).
 */
import type { PluginNode } from '../atoms/types'

/** The node whose testID is `id`, depth first. */
export function findNode(node: PluginNode, id: string): PluginNode | undefined {
  if (node.props?.testID === id) return node
  for (const child of node.children ?? []) {
    const found = findNode(child, id)
    if (found) return found
  }
  return undefined
}

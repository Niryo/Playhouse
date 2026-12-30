import type { PluginNode } from '../atoms/types'
import type { TreeBuilder } from '../shell/board/model'

/**
 * The catalog's sample data: the top-level fields of every bundled catalog/sample-*.json in one
 * object, as PluginRenderCommand.catalogPage hands every catalog page its props. The composite
 * example pages build the Electron composites from the same samples the JavaScript pages receive.
 */
const files = import.meta.glob('../../../../Playhouse/Resources/PluginRuntime/catalog/sample-*.json', {
  eager: true, import: 'default'
}) as Record<string, Record<string, unknown>>

export const samples: Record<string, any> = Object.assign({}, ...Object.keys(files).sort().map(path => files[path]))

/**
 * `node` with every identifier prefixed, as a native composite given the "native-" prefix names its
 * views, so the two sides of a comparison never share an identifier. `rename` overrides one.
 */
export function prefixed<T extends { props?: Record<string, any>; children?: T[] }>(node: T, prefix: string,
  rename: (id: string) => string | undefined = () => undefined): T {
  const props = node.props ? { ...node.props } : undefined
  if (props) {
    for (const key of Object.keys(props)) {
      if ((key === 'testID' || key.endsWith('TestID')) && typeof props[key] === 'string' && props[key]) {
        props[key] = rename(props[key]) ?? prefix + props[key]
      }
    }
  }
  return { ...node, ...(props ? { props } : {}), ...(node.children ? { children: node.children.map(child => prefixed(child, prefix, rename)) } : {}) }
}

/**
 * `inner`'s tree rebuilt in `outer`, so a composite built with its own TreeBuilder sits inside a
 * catalog demo's tree and its events reach its handlers through the demo's one dispatch. Each node
 * keeps a stable ID under `scope`, so a rebuild never remounts it.
 */
export function graft(outer: TreeBuilder, inner: { tree: PluginNode; builder: TreeBuilder }, scope: string): PluginNode {
  const walk = (node: PluginNode): PluginNode => {
    if (node.type === '#text') return node
    if (node.type === '#slot') return { ...outer.keyed(`${scope}:${node.id}`, '#slot'), text: node.text }
    return outer.keyed(`${scope}:${node.id}`, node.type, { ...(node.props ?? {}) }, (node.children ?? []).map(walk),
      inner.builder.handlers.get(node.id), node.events)
  }
  return walk(inner.tree)
}

/** The first node `match` accepts, depth first. */
export function findWhere(node: PluginNode, match: (node: PluginNode) => boolean): PluginNode | undefined {
  if (match(node)) return node
  for (const child of node.children ?? []) {
    const found = findWhere(child, match)
    if (found) return found
  }
  return undefined
}

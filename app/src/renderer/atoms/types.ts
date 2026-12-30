/**
 * The plugin node tree `plugin render` returns (PluginNodeTree.snapshot in Swift): each node is an
 * atom with its props (the atom's own and the common ones, merged as the plugin wrote them), its
 * children and the events its handlers take, or a `#text` string child.
 */
export type PluginNode = {
  id: number
  type: string
  props?: Record<string, any>
  children?: PluginNode[]
  text?: string
  events?: string[]
  updates?: number
}

/** A rendered catalog page: what plugin.render answers, narrowed to what the window shows. */
export type RenderResult = {
  atoms: string[]
  containerAtoms: string[]
  tree: PluginNode
  errors: string[]
  commits: { step: string; number: number; ops: string[]; touchedNodes: number[] }[]
  log: string[]
}

/** Sends an atom's event (`onPress`, `onChange` with its value…) to the plugin that drew it. */
export type Dispatch = (node: PluginNode, event: string, value?: string) => void


/** A Text or Markdown atom's string: its text prop, else its string children joined. */
export function nodeText(node: PluginNode): string {
  if (typeof node.props?.text === 'string') return node.props.text
  return (node.children ?? []).filter(child => child.type === '#text').map(child => child.text ?? '').join('')
}

/** The atom children of a node, without its string children. */
export function atomChildren(node: PluginNode): PluginNode[] {
  return (node.children ?? []).filter(child => child.type !== '#text')
}

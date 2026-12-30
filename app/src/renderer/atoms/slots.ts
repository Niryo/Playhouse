/**
 * Native content inside an atom tree. A native composite (a board column, the board's scroll
 * view) builds its frame from atoms and puts its own native views, such as the task cards, where
 * a `#slot` node stands: the node's `text` names the snippet the composite supplies through
 * `setSlots`, and AtomNode renders it there, inside the atom that holds the node.
 */
import { getContext, setContext, type Snippet } from 'svelte'

const SLOTS = Symbol('ph-slots')

export function setSlots(slots: Record<string, Snippet>) { setContext(SLOTS, slots) }
export function getSlots(): Record<string, Snippet> { return getContext<Record<string, Snippet>>(SLOTS) ?? {} }

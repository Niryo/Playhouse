/**
 * The atom views by type, as AtomRegistry maps AtomType to SwiftUI views natively: every
 * Atom<Type>.svelte in this folder. A node whose type has no view renders plugin-node-error.
 */
import type { Component } from 'svelte'
import type { PluginNode } from './types'

const modules = import.meta.glob('./Atom[A-Z]*.svelte', { eager: true, import: 'default' }) as Record<string, Component<{ node: PluginNode }>>

export const registry: Record<string, Component<{ node: PluginNode }>> = Object.fromEntries(
  Object.entries(modules)
    .map(([path, component]) => [path.slice('./Atom'.length, -'.svelte'.length), component] as const)
    .filter(([name]) => !['Node', 'Children', 'Outline'].includes(name))
)

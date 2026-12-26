import { join } from 'node:path'
import type { Playhouse } from './playhouse'

/**
 * launchApp(defaultParent: fixture.parent.path): the committed primary and secondary fixtures'
 * folder as the repository suggestion parent, which a conversation send requires.
 */
export function useDefaultParent(playhouse: Playhouse): string {
  playhouse.repository('primary')
  playhouse.repository('secondary')
  const parent = join(playhouse.root, 'fixtures')
  playhouse.cli('settings', 'set-parent', parent)
  return parent
}

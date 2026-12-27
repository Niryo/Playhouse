/**
 * What a catalog page's last commit changed, as the native PluginCommitReadout words it:
 * "Commit 1: initial render, 42 ops", then "Commit 3: text → node 36" or "Commit 2: update, text →
 * nodes 5, 9". A large update (more than 8 ops) is summed up so it can't resize the page.
 */
import type { CommitSummary } from '../plugins/surface.svelte'

export function commitSummary(commit: CommitSummary): string {
  if (commit.number === 1) return `Commit 1: initial render, ${commit.ops.length} ops`
  const nodeLabel = commit.touchedNodes.length === 1 ? 'node' : 'nodes'
  if (commit.ops.length > 8) return `Commit ${commit.number}: ${commit.ops.length} ops, ${commit.touchedNodes.length} ${nodeLabel}`
  return `Commit ${commit.number}: ${commit.ops.join(', ')} → ${nodeLabel} ${commit.touchedNodes.join(', ')}`
}

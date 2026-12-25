import { spawnSync } from 'node:child_process'

/** Runs git in a fixture repository or worktree and returns its output (runGitOutput). */
export function git(directory: string, ...args: string[]): string {
  const result = spawnSync('git', ['-C', directory, ...args], { encoding: 'utf8' })
  if (result.status !== 0) throw Error(`git ${args.join(' ')} in ${directory}: ${result.stderr}`)
  return result.stdout
}

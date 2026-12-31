const { realpath, stat, access, constants } = require('node:fs/promises')
const { basename, isAbsolute, normalize } = require('node:path')
const { userInfo } = require('node:os')
const { fail } = require('./errors.cjs')

async function terminal(task) {
  const panes = []
  for (const tree of task.repositoryWorktrees) {
    if (tree.isPending || !tree.worktreePath) continue
    const directory = normalize(tree.worktreePath)
    const current = await realpath(directory).catch(() => null)
    if (!current || current !== directory || current === tree.repositoryPath || !(await stat(current)).isDirectory()) continue
    panes.push({ repositoryPath:tree.repositoryPath, name:basename(tree.repositoryPath), directory })
  }
  if (!panes.length) {
    if (!task.repositoryWorktrees.length) fail('terminal_unavailable','Add a repository to open a terminal.')
    if (task.repositoryWorktrees.some(tree=>tree.isPending)) {
      fail('terminal_unavailable',"The terminal is available once the task's worktree is created.")
    }
    fail('terminal_unavailable',"The task's worktree no longer exists.")
  }
  const shell = userInfo().shell || '/bin/sh'
  if (!isAbsolute(shell)) fail('terminal_unavailable','Invalid login shell.')
  await access(shell,constants.X_OK)
  return { taskID:task.id, directory:panes[0].directory, panes, shell, arguments:['-l'],
    environment:{ TERM:'xterm-256color', PLAYHOUSE_TASK_ID:task.id } }
}
module.exports = { terminal }

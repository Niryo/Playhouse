const { directory, git } = require('./repositories.cjs')
const { locked } = require('./allocation.cjs')
const { invalid, fail, uuid } = require('./errors.cjs')
const { requireTask, record } = require('./tasks.cjs')
const { blob } = require('./store.cjs')

async function roots(runtime, command, args) {
  const id = uuid(args.taskID)
  const { store } = runtime
  const task = record(requireTask(store,id))
  if (command === 'task.roots.get') return { taskID:id, roots:task.workspaceRoots }
  if (!Array.isArray(args.roots) || !args.roots.length) invalid('Choose at least one workspace folder.')
  const paths = [...new Set(await Promise.all(args.roots.map(directory)))]
  const trees = task.repositoryWorktrees.filter(tree => paths.includes(tree.worktreePath))
  const folders = paths.filter(path => !trees.some(tree => tree.worktreePath === path))
  await Promise.all(folders.map(path => git(path,['rev-parse','--show-toplevel'],true)))
  return locked(runtime,'conversation-turn',[id], () => locked(runtime,'task-operation',[id], async () => {
    const row = requireTask(store,id)
    const current = record(row)
    if (JSON.stringify(current.workspaceRoots) !== JSON.stringify(task.workspaceRoots) ||
        JSON.stringify(current.repositoryWorktrees) !== JSON.stringify(task.repositoryWorktrees)) {
      fail('invalid_transition','The task workspace changed during validation.')
    }
    const removed = current.repositoryWorktrees.filter(tree=>!tree.isPending && !paths.includes(tree.worktreePath))
    if (removed.length) await require('./worktrees.cjs').cleanup(runtime,removed)
    const patch = { workspaceRootPathsData:blob(paths),contextFolderPathsData:blob(folders),repositoryWorktreesData:blob(trees) }
    store.write(tx => tx.update('board_tasks',id,patch))
    return record({ ...row,...patch })
  }))
}

module.exports = { roots }

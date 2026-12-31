const { basename, join, resolve, sep } = require('node:path')
const { mkdir, realpath } = require('node:fs/promises')
const { randomBytes } = require('node:crypto')
const { git, pending } = require('./repositories.cjs')
const { allocate, check, automatic, reservations, hash } = require('./allocation.cjs')
const { record, requireTask } = require('./tasks.cjs')
const { blob } = require('./store.cjs')
const { fail, invalid } = require('./errors.cjs')

function root(runtime) {
  const request = runtime.profile.request
  return request.worktreeDirectory ?? join(request.dataDirectory, 'task-worktrees')
}

async function materialize(runtime, task, spec, occupied) {
  const tree = await pending(spec, [], true,runtime,true)
  const repo = tree.repositoryPath
  const branches = new Set((await git(repo, ['for-each-ref', '--format=%(refname:short)', 'refs/heads'])).split('\n'))
  if (automatic(tree.branch)) {
    const slug = task.title.toLowerCase().replace(/[^a-z0-9]+/g, '-').slice(0, 80).replace(/^-|-$/g, '') || 'task'
    tree.branch = slug
    while (branches.has(tree.branch) || occupied.has(repo + '\0' + tree.branch) || automatic(tree.branch)) {
      tree.branch = slug + '-' + randomBytes(2).toString('hex')
    }
  }
  check(occupied, tree)
  occupied.set(repo + '\0' + tree.branch, task.title)
  const entries = (await git(repo, ['worktree', 'list', '--porcelain', '-z'])).split('\0\0')
  const existing = entries.find(entry => entry.split('\0').includes('branch refs/heads/' + tree.branch))
  if (existing) {
    const path = await realpath(existing.split('\0')[0].slice(9))
    if (path === repo) invalid('The task branch is checked out in the source repository.')
    return { ...tree, worktreePath: path, isPending: false }
  }
  const folder = join(root(runtime), basename(repo) + '-' + hash(repo))
  await mkdir(folder, { recursive: true, mode: 0o700 })
  const path = join(folder, Buffer.from(tree.branch).toString('hex'))
  const args = branches.has(tree.branch) ? [path, tree.branch] : ['--no-track','-b', tree.branch, path, tree.branchFrom]
  await git(repo, ['worktree', 'add', ...args])
  return { ...tree, worktreePath: path, createdByPlayhouse: true, isPending: false }
}

function persist(store, task, trees) {
  const roots = [...new Set([...trees.map(tree => tree.worktreePath), ...task.contextFolders])]
  store.write(tx => tx.update('board_tasks', task.id, { repositoryWorktreesData: blob(trees), pastRepositoryWorktreesData: blob(task.pastRepositoryWorktrees), linkedPullRequestsData: blob(task.linkedPullRequests), workspaceRootPathsData: blob(roots), contextFolderPathsData: blob(task.contextFolders) }))
  return record(requireTask(store, task.id))
}

async function prepare(runtime, task) {
  if (!task.repositoryWorktrees.some(tree => tree.isPending)) return task
  return allocate(runtime, task.repositoryWorktrees, async () => {
    const current = record(requireTask(runtime.store, task.id))
    const trees = [...current.repositoryWorktrees]
    const occupied = reservations(runtime.store, task.id)
    for (const [index, spec] of trees.entries()) {
      if (!spec.isPending) continue
      trees[index] = await materialize(runtime, current, spec, occupied)
      persist(runtime.store, current, trees)
    }
    return record(requireTask(runtime.store, task.id))
  })
}

async function cleanup(runtime, trees, force = false) {
  return require('./removal.cjs').cleanup(runtime,root(runtime),trees,force)
}
function sweep(runtime) { return require('./removal.cjs').sweep(runtime,root(runtime)) }
module.exports = { materialize, prepare, persist, cleanup, sweep }

module.exports.reopen = async function reopen(runtime, task) {
  if (!task.repositoryWorktrees.length) return task
  return allocate(runtime, task.repositoryWorktrees, async () => {
    const occupied = reservations(runtime.store, task.id)
    const renewed = []
    try {
      for (const {repositoryPath, mergeTarget,isPullRequestMerged} of task.repositoryWorktrees) {
        let branchFrom=mergeTarget
        if(isPullRequestMerged&&mergeTarget&&await git(repositoryPath,['remote','get-url','origin'],true)) {
          await require('./pull-requests.cjs').checkRemote(runtime,repositoryPath)
          await git(repositoryPath,['fetch','--no-tags','origin','refs/heads/'+mergeTarget+':refs/remotes/origin/'+mergeTarget])
          branchFrom='origin/'+mergeTarget
        } else
        if (mergeTarget && !await git(repositoryPath, ['show-ref','--verify','--hash','refs/heads/'+mergeTarget], true)) {
          fail('operation_failed', "The merge target '" + mergeTarget + "' doesn't exist.")
        }
        renewed.push(await materialize(runtime, task, {
          repositoryPath, mergeTarget, branchFrom, branch: 'auto'
        }, occupied))
      }
      return persist(runtime.store, {
        ...task, pastRepositoryWorktrees: [...task.pastRepositoryWorktrees, ...task.repositoryWorktrees.filter(tree=>tree.pullRequestNumber)], linkedPullRequests: []
      }, renewed)
    } catch (error) {
      await cleanup(runtime, renewed)
      throw error
    }
  })
}

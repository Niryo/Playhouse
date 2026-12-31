const { join } = require('node:path')
const { existsSync } = require('node:fs')
const { readFile, stat } = require('node:fs/promises')
const { record, requireTask } = require('./tasks.cjs')
const { pending, git } = require('./repositories.cjs')
const { locked, allocate, reservations, check } = require('./allocation.cjs')
const { cleanup, materialize, persist } = require('./worktrees.cjs')
const { invalid, fail } = require('./errors.cjs')

async function hasHead(repo) {
  const metadata = join(repo, '.git')
  if (!(await stat(metadata)).isDirectory()) return true
  const head = (await readFile(join(metadata, 'HEAD'), 'utf8')).trim()
  if (!head.startsWith('ref: ')) return /^[0-9a-f]{40,64}$/.test(head)
  const ref = head.slice(5)
  if (existsSync(join(metadata, ref))) return true
  const packed = await readFile(join(metadata, 'packed-refs'), 'utf8').catch(() => '')
  return packed.split('\n').some(line => line.endsWith(' ' + ref))
}

function matches(trees, args) {
  const found = trees.filter(tree => (args.worktreePath ? tree.worktreePath === args.worktreePath :
    tree.repositoryPath === args.repositoryPath) && (!args.worktreeBranch || tree.branch === args.worktreeBranch))
  if (!found.length) invalid('This repository is no longer attached to the task.')
  if (found.length > 1 && !args.allWorktrees) invalid('The repository has ' + found.length + ' worktrees on this task. Use --worktree or --worktree-branch: ' + found.map(t => t.worktreePath).join(', '))
  return found
}

async function change(runtime, action, args, environment) {
  const { settings, store } = runtime
  const task = record(requireTask(store, args.taskID))
  const trees = task.repositoryWorktrees
  if (action === 'recent') {
    return { repositories: settings.get().recentRepositories.filter(path =>
      !trees.some(tree => tree.repositoryPath === path) && existsSync(join(path, '.git'))) }
  }
  if(action==='renew'&&task.status==='Done'&&!runtime.turns.has(task.id)) {
    matches(trees,args)
    runtime.turns.set(task.id,{preparing:true})
    try {
      await require('./worktrees.cjs').reopen(runtime,task)
      return require('./lifecycle.cjs').transition(store,task.id,'In Progress')
    } finally { runtime.turns.delete(task.id) }
  }
  if (task.status === 'Done' || runtime.turns.get(task.id)?.closing) fail('invalid_transition', 'This task is closed.')
  let next = [...trees]
  let removed = []
  if (action === 'renew') {
    const [tree] = matches(trees,args)
    if (!tree.pullRequestNumber) fail('invalid_transition','This worktree has no merged pull request.')
    if (!tree.isPullRequestMerged) {
      const checks = await require('./pull-requests.cjs').status(runtime,task,environment,true)
      if (!checks.find(item => item.worktreePath === tree.worktreePath)?.merged) fail('invalid_transition',"#" + tree.pullRequestNumber + " isn't merged yet.")
    }
    const target = tree.mergeTarget
    const remote = await git(tree.repositoryPath,['remote','get-url','origin'],true)
    if (remote) {
      await require('./pull-requests.cjs').checkRemote(runtime,tree.repositoryPath)
      await git(tree.repositoryPath,['fetch','--no-tags','origin','refs/heads/'+target+':refs/remotes/origin/'+target])
    }
    removed = [tree]
    task.pastRepositoryWorktrees.push(tree)
    next[trees.indexOf(tree)] = await pending({ repositoryPath:tree.repositoryPath, mergeTarget:target,
      branchFrom: remote ? 'origin/'+target : target },trees,true)
  } else if (['resolve', 'edit', 'remove'].includes(action)) {
    if(action==='resolve' && !trees.some(tree=>tree.repositoryPath===args.repositoryPath))
      fail('not_found','This repository is no longer attached to the task.')
    const selected = matches(trees, args)
    const tree = selected[0]
    if (action === 'remove') {
      removed = selected
      next = trees.filter(item => !removed.includes(item))
    } else {
      if (!tree.isPending) {
        if (action === 'resolve') return task
        fail('invalid_transition', 'Repository settings are locked after the worktree starts.')
      }
      const spec = action === 'resolve' ? tree : { ...tree, branch: args.branch, branchFrom: args.branchFrom, mergeTarget: args.mergeTarget }
      next[trees.indexOf(tree)] = await pending(spec, trees.filter(item => item !== tree), true,runtime)
    }
  } else if (['add', 'add-worktree', 'add-batch', 'replace', 'select'].includes(action)) {
    const paths = args.repositoryPaths ?? [args.repositoryPath]
    if (action === 'replace') {
      removed = trees.filter(tree => !paths.includes(tree.repositoryPath))
      next = trees.filter(tree => !removed.includes(tree))
    }
    for (const path of paths) {
      if (!['add','add-worktree'].includes(action) && next.some(tree => tree.repositoryPath === path)) continue
      if (!existsSync(join(path, '.git')) && action === 'add') fail('operation_failed', 'Not a Git repository: ' + path)
      if (args.branch && next.some(item => item.repositoryPath === path && item.branch === args.branch)) {
        invalid("This task already has a worktree on branch '" + args.branch + "'.")
      }
      const tree = await pending({ ...args, repositoryPath: path }, next,false,runtime)
      if (!await hasHead(tree.repositoryPath)) invalid('The repository has no commits: ' + path)
      if (args.existingBranch && !await git(path, ['rev-parse', '--verify', '--quiet', '--end-of-options', 'refs/heads/' + tree.branch], true)) {
        const remote = 'origin/' + tree.branch
        if (!await git(path,['rev-parse','--verify','--quiet','refs/remotes/'+remote],true)) invalid('Branch does not exist.')
        tree.branchFrom = remote
      }
      next.push(tree)
    }
  } else invalid('Unknown repository action.')
  const commit=()=>allocate(runtime, next.concat(removed), async () => {
    const occupied = reservations(store, task.id)
    const added = []
    try {
      const untitled = ['Untitled task', 'Generating title…'].includes(task.title) && !task.pendingSubmittedPrompt
      const prepareAll = action === 'add' || action === 'replace' || (action === 'add-batch' && !untitled)
      for (const [index, tree] of next.entries()) {
        check(occupied, tree)
        const prepareNew = !trees.includes(tree) && ['add-worktree','renew'].includes(action)
        if (prepareNew || (tree.isPending && prepareAll)) {
          next[index] = await materialize(runtime, task, tree, occupied)
          if (action === 'renew') next[index].isPullRequestMerged = false
          const fresh = next[index]
          added.push(fresh)
          if(args.existingBranch&&fresh.createdByPlayhouse&&tree.branchFrom==='origin/'+tree.branch)
            await git(fresh.worktreePath,['branch','--set-upstream-to='+tree.branchFrom])
          for (const link of task.linkedPullRequests) {
            if (link.headRefName !== fresh.branch || link.isCrossRepository ||
                await require('./pull-requests.cjs').repository(fresh.repositoryPath) !== link.repository.toLowerCase()) continue
            Object.assign(fresh,{ pullRequestNumber:link.number,pullRequestURL:link.url,
              isPullRequestMerged:link.isPullRequestMerged,isPullRequestClosed:link.isPullRequestClosed })
            task.linkedPullRequests = task.linkedPullRequests.filter(item => item !== link)
            break
          }
        }
      }
      const current = record(requireTask(store, task.id))
      if(current.status==='Done' || runtime.deleting?.has(task.id)) fail('invalid_transition','Task is closed.')
      const expected=trees.map((tree,i)=>{
        const fresh=current.repositoryWorktrees[i]
        if(action!=='edit'||tree===next[i]||tree.branchFrom||!fresh?.isPending||!fresh.mergeTarget) return tree
        // Resolution can fill undecided defaults while the edit validates.
        return {...tree,branchFrom:fresh.branchFrom,mergeTarget:fresh.mergeTarget}
      })
      if (!require('node:util').isDeepStrictEqual(expected,current.repositoryWorktrees))
        fail('invalid_transition', action === 'edit' ? 'Repository settings changed.' : 'Repository selection changed.')
      for (const tree of removed) {
        if (tree.createdByPlayhouse && existsSync(tree.worktreePath) && await git(tree.worktreePath,['status','--porcelain'])) {
          fail('operation_failed','There are uncommitted changes in ' + tree.worktreePath)
        }
      }
      if (removed.some(tree => !tree.isPending && tree.createdByPlayhouse)) {
        await locked(runtime, 'conversation-turn', [task.id], () => cleanup(runtime, removed), () =>
          require('./deferred.cjs').defer(runtime, task.id, removed))
      }
      task.contextFolders = task.contextFolders.filter(folder => !next.some(tree => tree.repositoryPath === folder))
      const result = persist(store, task, next)
      added.length = 0
      settings.select(next.map(tree => tree.repositoryPath))
      if (['add','add-batch','select','replace','add-worktree'].includes(action)) {
        for (const tree of next.slice(trees.length - removed.length)) {
          runtime.log('workspace.repository.add.succeeded', {taskID:task.id, repositoryPath:tree.repositoryPath})
        }
      }
      return result
    } catch (error) {
      await cleanup(runtime, added)
      throw error
    }
  })
  return action==='edit'?locked(runtime,'task-operation',[task.id],commit):commit()
}

function picker(runtime, command, args, environment) {
  const id = requireTask(runtime.store, args.taskID).id
  const action = command.split('.').at(-1)
  const update = () => locked(runtime, 'task-operation', [id], () => change(runtime, action, args, environment))
  // Validate against Git without holding the task lock. Changes are checked again
  // under the repository allocation lock before committing the edit.
  return action === 'edit' ? locked(runtime,'conversation-turn',[id],()=>change(runtime,action,args,environment)) : update()
}

module.exports = { picker }

const fs = require('node:fs/promises')
const { join, dirname, resolve, basename } = require('node:path')
const { randomUUID } = require('node:crypto')
const { setTimeout: delay } = require('node:timers/promises')
const { git } = require('./repositories.cjs')
const { fail } = require('./errors.cjs')
const { hash } = require('./allocation.cjs')

function verify(ok) {
  if (!ok) fail('invalid_transition','Worktree ownership could not be verified.')
}
async function directory(path) {
  verify((await fs.lstat(path)).isDirectory() && await fs.realpath(path)===path)
}
async function pointer(path) {
  const stat=await fs.lstat(path)
  verify(stat.isFile() && stat.size<8192)
  return (await fs.readFile(path,'utf8')).trim()
}
async function inspect(root,tree) {
  const {worktreePath:path,repositoryPath:repo,branch}=tree
  await directory(repo)
  await directory(path)
  verify(path===join(root,basename(repo)+'-'+hash(repo),Buffer.from(tree.allocatedBranch??branch).toString('hex')))
  const common=await git(repo,['rev-parse','--path-format=absolute','--git-common-dir'])
  await directory(common)
  const file=join(path,'.git')
  const link=await pointer(file)
  const admin=link.slice(8)
  verify(link.startsWith('gitdir: ') && resolve(admin)===admin && dirname(admin)===join(common,'worktrees'))
  try { await directory(admin) } catch(error) {
    if (error.code==='ENOENT') return 'orphan'
    throw error
  }
  verify(await pointer(join(admin,'gitdir'))===file &&
    await git(path,['rev-parse','--show-toplevel'])===path &&
    await git(path,['branch','--show-current'])===branch)
  return 'registered'
}
async function discard(runtime,pendingDeletionPath,reason,seconds=0) {
  const start=Date.now()
  const fields={pendingDeletionPath,reason}
  try {
    if(seconds) await delay(seconds*1000)
    await directory(dirname(pendingDeletionPath))
    await directory(pendingDeletionPath)
    await fs.rm(pendingDeletionPath,{recursive:true,force:true})
    runtime.log('worktree.removal.delete_succeeded',{...fields,durationMilliseconds:Date.now()-start})
  } catch(error) {
    runtime.log('worktree.removal.delete_failed',{...fields,errorDescription:error.message,durationMilliseconds:Date.now()-start})
  }
}
async function sweep(runtime,root) {
  const folder=join(root,'.pending-deletion')
  try {
    runtime.log('worktree.removal.sweep_started',{})
    await directory(folder)
    for(const name of await fs.readdir(folder)) {
      if (/(?:^|-)[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(name))
        await discard(runtime,join(folder,name),'recovery')
    }
  } catch(error) {
    if(error.code!=='ENOENT') runtime.log('worktree.removal.sweep_failed',{errorDescription:error.message})
  }
}
async function cleanup(runtime,root,trees,force) {
  const managed=[]
  for(const tree of trees) {
    if(tree.isPending || !tree.createdByPlayhouse) continue
    const {worktreePath}=tree
    try { await fs.lstat(worktreePath) } catch(error) {
      if(error.code==='ENOENT') continue
      throw error
    }
    const kind=await inspect(root,tree)
    if(kind==='orphan') runtime.log('worktree.check_changes.orphaned',{worktreePath})
    else if(!force && await git(worktreePath,['status','--porcelain']))
      fail('invalid_transition','Removing this worktree discards the uncommitted changes.','uncommitted_changes')
    managed.push({tree,kind})
  }
  for(const {tree,kind} of managed) {
    const {worktreePath,repositoryPath}=tree
    const folder=join(root,'.pending-deletion')
    await fs.mkdir(folder,{recursive:true,mode:0o700})
    await directory(folder)
    const pendingDeletionPath=join(folder,randomUUID())
    const fields={worktreePath,pendingDeletionPath}
    verify(await inspect(root,tree)===kind)
    const watched=await require('node:util').promisify(require('node:child_process').execFile)(
      'watchman',['watch-del',worktreePath],{timeout:1000}).then(()=>true,()=>false)
    runtime.log('worktree.removal.watchman',{...fields,watched})
    await fs.rename(worktreePath,pendingDeletionPath)
    runtime.log('worktree.removal.renamed',fields)
    if(kind==='registered') {
      try { await git(repositoryPath,['worktree','remove',worktreePath]) }
      catch(error) { await fs.rename(pendingDeletionPath,worktreePath); throw error }
      runtime.log('worktree.removal.unregistered',{...fields,method:'admin-entry'})
    } else runtime.log('worktree.removal.orphaned',fields)
    void discard(runtime,pendingDeletionPath,'removal',runtime.profile.test && Number(runtime.monitors.context.getStore()?.environment?.PLAYHOUSE_E2E_WORKTREE_DELETE_DELAY_SECONDS))
  }
}
module.exports={cleanup,sweep}

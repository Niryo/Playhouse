const {join}=require('node:path')
const {git,suggest,directory}=require('./repositories.cjs')
const {allocate,reservations,locked,automatic}=require('./allocation.cjs')
const {materialize,persist}=require('./worktrees.cjs')
const {record,requireTask}=require('./tasks.cjs')

async function checkout(runtime,id,row,environment,confirmed,gh,attach) {
  const prs=require('./pull-requests.cjs')
  return locked(runtime,'task-operation',[id],async()=>{
    function read() {
      const task=record(requireTask(runtime.store,id))
      const link=task.linkedPullRequests.find(link=>link.url===row.url)
      if(!confirmed()||runtime.turns.has(id)||task.status!=='Review'||link?.headRefName!==row.branch)
        throw Error('The linked pull request changed.')
      return {task,link}
    }
    const {link}=read()
    if(link.isCrossRepository) throw Error('Playhouse cannot check out a pull request from a fork.')
    const repo=link.repository
    if(!/^[\w-]+\/[\w.-]+$/.test(repo)||/^\.+$/.test(repo.split('/')[1])||automatic(row.branch))
      throw Error('Invalid pull request repository or branch.')
    const parent=await directory(runtime.settings.parent())
    let path
    for(const candidate of await suggest(parent)) {
      if(await prs.repository(candidate)===repo.toLowerCase()) { path=candidate; break }
    }
    if(!path) {
      path=join(parent,repo.split('/')[1])
      await gh(runtime,environment,parent,['repo','clone',repo,path],true)
    }
    const spec={repositoryPath:path,branch:row.branch,branchFrom:'origin/'+row.branch,mergeTarget:row.targetBranch}
    return allocate(runtime,[spec],async()=>{
      if(await prs.repository(path)!==repo.toLowerCase()) throw Error('The repository origin does not match the pull request.')
      await prs.checkRemote(runtime,path)
      await git(path,['check-ref-format','--branch',row.branch])
      await git(path,['fetch','origin','refs/heads/'+row.branch+':refs/remotes/'+spec.branchFrom])
      const oid=await git(path,['rev-parse','--verify','refs/remotes/'+spec.branchFrom])
      const local=await git(path,['rev-parse','--verify','refs/heads/'+row.branch],true)
      if(oid!==row.headRefOid||local&&local!==oid) throw Error('The local branch and pull request head do not match.')
      const {task}=read()
      const tree=await materialize(runtime,task,spec,reservations(runtime.store,id))
      if(!tree.createdByPlayhouse) throw Error('The branch is already checked out.')
      await git(tree.worktreePath,['branch','--set-upstream-to='+spec.branchFrom])
      const current=read().task
      attach(current,tree,{number:row.number,url:row.url,headRefName:row.branch,state:'OPEN'})
      persist(runtime.store,current,[...current.repositoryWorktrees,tree])
      Object.assign(row,{linkOnly:false,localHeadOid:oid,repositoryPath:path,worktreePath:tree.worktreePath})
    })
  })
}
module.exports={checkout}

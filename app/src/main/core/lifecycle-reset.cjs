const {join}=require('node:path')
const {existsSync}=require('node:fs')
const {writeFile,rename}=require('node:fs/promises')
const {locked}=require('./allocation.cjs')
const {decode}=require('./store.cjs')

async function prepare(runtime) {
  const folder=runtime.profile.request.dataDirectory
  const marker=join(folder,'task-lifecycle-v2-reset')
  if(existsSync(marker)) return
  return locked(runtime,'lifecycle',['v2'],async()=>{
    if(existsSync(marker)) return
    const {store}=runtime
    // Missing marker files by themselves never justify clearing a current board.
    const pending=store.db.prepare("SELECT value FROM store_meta WHERE key='pendingLifecycleReset'").get()
    if(!pending?.value) {
      await writeFile(marker,'2\n',{flag:'wx',mode:0o600})
      return
    }
    const archived=store.db.prepare("SELECT 1 FROM sqlite_master WHERE name='pre_lifecycle_tasks'").get()
    if(!archived) {
      if(runtime.turns.size) throw Error('Wait for the active turns before resetting the task lifecycle.')
      const rows=store.db.prepare('SELECT id,repositoryWorktreesData FROM board_tasks').all()
      if(rows.length) {
        // Keep a recoverable copy of legacy records, even if the rollout marker was lost.
        store.write(tx=>{
          store.db.exec('CREATE TABLE pre_lifecycle_tasks AS SELECT * FROM board_tasks')
          for(const {id} of rows) tx.remove('board_tasks',id)
        })
      }
    }
    if(store.db.prepare("SELECT 1 FROM sqlite_master WHERE name='pre_lifecycle_tasks'").get()) {
      const retained=[]
      for(const row of store.db.prepare('SELECT repositoryWorktreesData FROM pre_lifecycle_tasks').all()) {
        for(const tree of decode(row.repositoryWorktreesData)) {
          if(!tree.createdByPlayhouse||tree.isPending||!existsSync(tree.worktreePath)) continue
          try {
            const status=await require('./repositories.cjs').git(tree.worktreePath,['status','--porcelain','--ignored'])
            if(status) retained.push(tree.worktreePath)
            else await require('./worktrees.cjs').cleanup(runtime,[tree])
          } catch { retained.push(tree.worktreePath) }
        }
      }
      const notice=join(folder,'task-lifecycle-v2-notice.json')
      await writeFile(notice+'.tmp',JSON.stringify(retained),{mode:0o600})
      await rename(notice+'.tmp',notice)
    }
    store.db.prepare("DELETE FROM store_meta WHERE key='pendingLifecycleReset'").run()
    await writeFile(marker,'2\n',{flag:'wx',mode:0o600})
  })
}
module.exports={prepare}

const { locked,allocate,reservations,check } = require('./allocation.cjs')
const { requireTask } = require('./tasks.cjs')
const { decode } = require('./store.cjs')
const { deleteRow } = require('./dependencies.cjs')
const { fail } = require('./errors.cjs')

function occupied(runtime,row) {
  return runtime.turns.has(row.id) || runtime.transcript.hasHistory(row.id) ||
    row.statusRawValue!=='Backlog' || row.title!=='Untitled task' || row.savedPrompt ||
    decode(row.draftImageDataURLsData).length || row.pendingSubmittedPrompt ||
    row.codexThreadID || row.claudeSessionID || row.openCodeSessionID || row.scheduleKindRawValue ||
    row.pendingAnnotationsData || decode(row.repositoryWorktreesData).some(tree=>!tree.isPending) ||
    decode(row.pastRepositoryWorktreesData).length
}
function remove(runtime,id,ifEmpty) {
  if (ifEmpty && occupied(runtime,requireTask(runtime.store,id))) return {deleted:false}
  const jobs=runtime.deleting??=new Map()
  if (!jobs.has(id)) jobs.set(id,erase(runtime,id,ifEmpty).finally(()=>jobs.delete(id)))
  return jobs.get(id)
}

async function erase(runtime,id,ifEmpty) {
  const {store}=runtime
  const fields={taskID:id,storePath:store.path,processID:process.pid}
  let lock='conversation-turn'
  let phase='lock-wait'
  const active=runtime.turns.get(id)
  fields.clientPID=process.pid
  fields.codexPID=active?.provider==='codex' ? active.agentPID ?? '' : ''
  if (active?.finished) {
    const declinedQuestion=!!active.question
    runtime.log('task.delete.stopping_turn',{...fields,declinedQuestion})
    active.interrupted=true
    if(declinedQuestion) active.reply?.reject(Error('Task deleting.'))
    else Promise.resolve().then(()=>active.interrupt?.()).catch(()=>{})
    const stopped=await Promise.race([active.finished.promise.then(()=>true),
      require('node:timers/promises').setTimeout(1500,false)])
    if(!stopped) {
      runtime.log('task.delete.turn_force_killed',fields)
      active.cancel?.()
    }
    if(!stopped && !await Promise.race([active.finished.promise.then(()=>true),
      require('node:timers/promises').setTimeout(6500,false)])) {
      runtime.log('task.delete.stop_failed',fields)
      fail('operation_failed',"The active turn did not stop. The task wasn't deleted.")
    }
    runtime.log('task.delete.turn_stopped',{...fields,declinedQuestion,method:stopped?'interrupt':'force'})
  }
  try {
    return await locked(runtime,lock,[id],async ()=>{
      lock='task-operation'
      return locked(runtime,lock,[id],async ()=>{
        const row=requireTask(store,id)
        Object.assign(fields,{taskTitle:row.title,taskStatus:row.statusRawValue,threadID:row.codexThreadID??row.claudeSessionID??row.openCodeSessionID})
        phase='worktree-removal'
        const trees=row.statusRawValue==='Done'?[]:decode(row.repositoryWorktreesData).filter(tree=>!tree.isPending && tree.createdByPlayhouse)
        if (trees.length && !ifEmpty) await allocate(runtime,trees,async()=>{
          const current=requireTask(store,id)
          if(current.statusRawValue==='Done') return
          if(JSON.stringify(decode(current.repositoryWorktreesData))!==JSON.stringify(decode(row.repositoryWorktreesData)))
            fail('invalid_transition','The task repositories changed during deletion.')
          const owners=reservations(store,id)
          for (const tree of trees) check(owners,tree)
          await require('./worktrees.cjs').cleanup(runtime,trees,true)
        })
        phase='task-removal'
        const changed=Error('The task is no longer empty.')
        try {
          await require('./artifacts.cjs').remove(runtime,id,tx=>{
            if(ifEmpty && occupied(runtime,requireTask(store,id))) throw changed
            deleteRow(store,tx,id)
          })
        } catch(error) {
          if(error===changed) return {deleted:false}
          throw error
        }
        if (row.openCodeSessionID) await require('./open-log.cjs').logs(runtime,row,null,[],true)
        runtime.archive.remove(id)
        runtime.transcript.remove(id)
        runtime.settings.cleanDeleted(store)
        runtime.log('task.delete.succeeded',fields)
        return {deleted:true}
      },null,8000)
    },null,8000)
  } catch(error) {
    if (phase==='lock-wait' && lock==='conversation-turn') {
      runtime.log('task.delete.stop_failed',fields)
      fail('operation_failed',"The active turn did not stop. The task wasn't deleted.")
    }
    runtime.log('task.delete.failed',{...fields,phase,lock,error0Domain:error.name,error0Code:error.code,
      error0UserInfoKeys:Object.keys(error).join(','),error0UserInfoKeyCount:Object.keys(error).length,error0UserInfo:'{}'})
    throw error
  }
}
module.exports={remove}

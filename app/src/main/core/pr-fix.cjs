const {requireTask}=require('./tasks.cjs')
const {transition}=require('./lifecycle.cjs')
const reset={pullRequestAutopilotLastFixSignature:null,pullRequestAutopilotFixAttempts:0}

function stall(runtime,result,reason) {
  result.action='stalled'
  result.reason=reason
  result.taskStatus='Waiting Response'
  transition(runtime.store,result.taskID,result.taskStatus,reason)
  return result
}

async function fix(runtime,args,environment,result,confirmed) {
  const id=result.taskID
  const red=result.states.filter(state=>!state.past && state.health==='red')
  const row=requireTask(runtime.store,id)
  if(!confirmed()||row.statusRawValue!=='Review'||runtime.turns.has(id)) return {...result,action:'inactive'}
  const signature=JSON.stringify(red.map(r=>[r.url,r.headRefOid,r.localHeadOid,r.hasConflicts,r.failingChecks,r.unresolvedReviewThreads]))
  const count=args.resetAttempts?0:row.pullRequestAutopilotFixAttempts??0
  if(count>=5) return stall(runtime,result,'Playhouse stopped after 5 fix turns. Review the pull request before continuing.')
  if(count && row.pullRequestAutopilotLastFixSignature===signature)
    return stall(runtime,result,'Playhouse stopped because nothing changed after the previous fix turn.')
  const lines=['Playhouse autopilot: Fix the following pull requests in their task worktrees.']
  for(const state of red) {
    if(state.linkOnly) return stall(runtime,result,'The pull request needs a local worktree.')
    lines.push('#'+state.number+' '+state.url+' in '+state.worktreePath)
    if(state.failingChecks.length) lines.push('failing checks: '+state.failingChecks.join(', '))
    if(state.hasConflicts) lines.push('This pull request has merge conflicts with its base branch.')
    if(state.unresolvedReviewThreads)
      lines.push('Review threads: '+state.unresolvedReviewThreads+' unresolved review thread'+(state.unresolvedReviewThreads===1?'':'s')+'. Each keeps the pull request red until it is resolved on GitHub.')
  }
  lines.push(runtime.settings.prompt('green').text)
  if(red.some(r=>r.hasConflicts))
    lines.push("Merge conflicts: merge the pull request's base branch into the task branch.",runtime.settings.prompt('merge-conflicts').text)
  lines.push('Playhouse pushes the task branch when you report `completed`. If you cannot proceed (for example, a GitHub outage or missing Jira ticket), report `waiting-response` and explain what you need.')
  runtime.store.write(tx=>tx.update('board_tasks',id,{pullRequestAutopilotFixAttempts:count+1,pullRequestAutopilotLastFixSignature:signature}))
  const fixtures=Object.fromEntries(Object.entries(args).filter(([k])=>k.startsWith('__')))
  await require('./turns.cjs').send(runtime,{...fixtures,taskID:id,message:lines.join('\n\n'),automaticFix:true},environment,()=>{})
  return {...result,action:'fixed',taskStatus:requireTask(runtime.store,id).statusRawValue}
}
module.exports={fix,stall,reset}

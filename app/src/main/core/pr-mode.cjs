const { record, requireTask } = require('./tasks.cjs')
const { invalid } = require('./errors.cjs')
const { locked } = require('./allocation.cjs')
const prs = require('./pull-requests.cjs')
const pluginID = 'pull-request-mode'
const labels = { manual:'Manual', pr:'PR', green:'Green', merge:'Merge' }
function validate(mode) {
  if (!Object.hasOwn(labels,mode)) invalid('Unknown pull request mode.')
}
function stored(runtime,id) {
  const modes=runtime.plugins.state().state[pluginID]??{}
  const source=runtime.store.get('board_tasks',id)?.scheduleSourceTaskID
  const value=modes[id]??(source&&runtime.store.get('board_tasks',source)?modes[source]:null)??'manual'
  return ['pr','merge','autopilot'].includes(value)?value:'manual'
}
async function mode(runtime, args) {
  const taskID = requireTask(runtime.store,args.taskID).id
  if (args.mode !== undefined) {
    validate(args.mode)
    const value = args.mode === 'green' ? 'autopilot' : args.mode === 'manual' && !requireTask(runtime.store,taskID).scheduleSourceTaskID ? null : args.mode
    await runtime.plugins.dispatch('plugin.state.set',{ pluginID,key:taskID,value })
    runtime.log('plugin.pull_request_mode.saved',{ taskID,status:requireTask(runtime.store,taskID).statusRawValue,mode:args.mode })
  }
  const current = stored(runtime,taskID)
  const mode = current === 'autopilot' ? 'green' : current
  return { taskID,mode,label:labels[mode] }
}
function schedule(runtime,taskID,trigger) {
  if (!runtime.store.get('board_tasks',taskID) || runtime.plugins.state().disabled.includes(pluginID)) return
  const request = runtime.monitors.context.getStore() ?? {}
  const environment = request.environment ?? {}
  const polls=runtime.prPolls??=new Map()
  const seconds=(key,fallback)=>1000*(runtime.profile.test&&Number(environment['PLAYHOUSE_E2E_PR_'+key+'_SECONDS'])>0?Number(environment['PLAYHOUSE_E2E_PR_'+key+'_SECONDS']):fallback)
  const later=(event,delay)=>{
    const key=event+taskID
    if(polls.has(key)) return
    polls.set(key,setTimeout(()=>{
      polls.delete(key)
      schedule(runtime,taskID,event)
    },delay).unref())
  }
  if(trigger==='focus') {
    const focus=runtime.prFocus??=new Map()
    const remaining=(focus.get(taskID)??0)-Date.now()
    if(remaining>0) return later('focus',remaining)
    focus.set(taskID,Date.now()+seconds('CHECK_COOLDOWN',20))
  }
  const args = { taskID, ...Object.fromEntries(Object.entries(request.arguments ?? {}).filter(([key]) => key.startsWith('__'))) }
  return require('node:timers/promises').setImmediate().then(() =>
    locked(runtime,'task-operation',[taskID],async () => {
      const task = await runtime.dispatch({command:'task.get',arguments:{taskID,__pluginEventDepth:1},environment})
      if (task.status !== 'Review' || runtime.turns.has(taskID)) return
      const mode = stored(runtime,taskID)
      const fields = { taskID,mode,trigger }
      const log = (name,extra) => runtime.log('plugin.pull_request_mode.'+name,{ ...fields,...extra })
      if (trigger === 'review') log('review')
      if (trigger === 'mode') log('chosen')
      if (!['merge','pr','autopilot'].includes(mode)) return
      if (trigger !== 'focus' && trigger !== 'poll' && task.repositoryWorktrees.some(tree => !tree.pullRequestNumber)) {
        try { await prs.create(runtime,{ ...args,ifNeeded:true },environment) }
        catch(error) {
          runtime.log('task.review.auto_pr.failed',{...fields,error:error.message})
          if (!task.linkedPullRequests.length && !task.repositoryWorktrees.some(tree => tree.pullRequestNumber)) return
        }
      }
      if (mode === 'pr' || stored(runtime,taskID) !== mode) return
      return {mode,log}
    })).then(async prepared=>{
      if(!prepared) return
      const {mode,log}=prepared
      log('follow')
      const busy=runtime.following?.has(taskID)||!await locked(runtime,'conversation-turn',[taskID],()=>true,()=>false)
      const result=busy?{action:'inactive'}:await prs.autopilot(runtime,{ ...args,merge:mode === 'merge', resetAttempts:trigger==='mode',confirmWith:pluginID },environment)
      if(result.action==='inactive'&&!busy) log('no_pull_request')
      log('followed',{action:result.action})
      if(busy||['pending','fixed'].includes(result.action)) later('poll',seconds('AUTOPILOT_POLL',60))
      else {
        clearTimeout(polls.get('poll'+taskID))
        polls.delete('poll'+taskID)
      }
    }).catch(() => runtime.log('plugin.pull_request_mode.failed',{ taskID,trigger }))
}
module.exports = { mode, schedule, validate, stored }
module.exports.migrate=function(runtime) {
  if(runtime.modesMigrated&&!runtime.profile.test) return
  const flags=runtime.settings.read(['legacyPullRequestModesImported','existingTaskPullRequestModesPinned'])
  if(!flags.legacyPullRequestModesImported||!flags.existingTaskPullRequestModesPinned) {
    const state=runtime.plugins.state()
    const modes=state.state[pluginID]??={}
    let imported=0,pinned=0
    const rows=runtime.store.db.prepare(`SELECT id,pullRequestAutoMerge,pullRequestAutopilot,autoCreatePullRequestOnReview FROM board_tasks t
      WHERE scheduleSourceTaskID IS NULL OR NOT EXISTS(SELECT 1 FROM board_tasks WHERE id=t.scheduleSourceTaskID)`)
    for(const row of rows.iterate()) {
      if(modes[row.id]!=null) continue
      if(!flags.legacyPullRequestModesImported&&(row.pullRequestAutopilot||!row.autoCreatePullRequestOnReview)) {
        modes[row.id]=row.pullRequestAutopilot?(row.pullRequestAutoMerge?'merge':'autopilot'):'manual'
        imported++
      } else if(!flags.existingTaskPullRequestModesPinned) {
        modes[row.id]='pr'
        pinned++
      }
    }
    if(imported||pinned) {
      state.revision++
      runtime.plugins.save(state)
    }
    if(!flags.legacyPullRequestModesImported) runtime.log('plugin.pull_request_mode.imported',{count:imported})
    if(!flags.existingTaskPullRequestModesPinned) runtime.log('plugin.pull_request_mode.pinned',{count:pinned})
    runtime.settings.save({legacyPullRequestModesImported:true,existingTaskPullRequestModesPinned:true})
  }
  runtime.modesMigrated=true
}

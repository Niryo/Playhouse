const policy=require('./context-policy.cjs')
const {randomUUID}=require('node:crypto')
const fs=require('node:fs/promises')
const {join}=require('node:path')
const {homedir}=require('node:os')
const {seconds,iso}=require('./store.cjs')
const {record}=require('./tasks.cjs')

function begin(turn) {
  const pending=turn.items.findLast(i=>i.isContextCompaction&&i.status==='inProgress')
  if (pending) {
    // Claude replays the commentary before the compaction event. Its local
    // message ID may differ from the one saved before the process exited.
    if (!pending.afterMessageID) pending.afterMessageID=turn.items.findLast(item=>item.role)?.id
    return pending
  }
  const item={id:randomUUID(),kind:'contextCompaction',isContextCompaction:true,title:'Compacting context',
    startedAt:iso(seconds()),status:'inProgress',afterMessageID:turn.items.findLast(i=>i.role)?.id}
  turn.items.push(item)
  turn.activityChanged?.(item)
  return item
}
function finish(turn,metadata={},status='completed') {
  const item=begin(turn)
  const trigger=turn.maintenance?.trigger??(metadata.trigger==='manual'?'manual':'threshold')
  const succeeded=status==='completed'
  const title=succeeded?(trigger==='manual'?'Context compacted':'Context compacted automatically'):
    status==='interrupted'?'Context compaction stopped':'Automatic context compaction failed'
  const preTokens=metadata.pre_tokens??turn.maintenance?.tokens
  const postTokens=metadata.post_tokens
  const compaction={id:item.id,provider:turn.provider,model:turn.maintenance?.model??turn.model,trigger,preTokens,postTokens,
    succeeded,createdAt:iso(seconds()),sessionID:turn.threadID}
  const description={'threshold':'Provider auto-compaction','manual':'Requested with /compact','model-switch':'Model switch',
    'cold-resume':'Cold resume','warm-idle':'Warm idle'}[trigger]
  const detail=description+(preTokens?' · '+preTokens.toLocaleString('en-US')+(postTokens?' → '+postTokens.toLocaleString('en-US'):'')+' tokens':'')
  Object.assign(item,{title,status,detail,compaction,completedAt:iso(seconds())})
  turn.activityChanged?.(item)
}
function close(turn) {
  if(turn.items.some(i=>i.isContextCompaction&&i.status==='inProgress')) finish(turn,{},'interrupted')
}
function recordEvent(state,item,turnID) {
  if (!item.compaction || item.status==='interrupted') return
  const events=state.contextCompactions??=[]
  const recorded=events.find(e=>e.id===item.id)
  if (recorded) recorded.turnID ??= turnID
  else events.push({...item.compaction,turnID})
}
function save(runtime,id,turn) {
  const state=runtime.transcript.state(id)
  for(const item of turn.items) recordEvent(state,item,turn.id)
  if(turn.contextTokens) state.lastContext={model:turn.model,tokens:turn.contextTokens,provider:turn.provider,session:turn.threadID}
  if(turn.coldCache&&policy.cacheMiss(turn.usage?.cacheReadTokens,turn.usage?.cacheCreationTokens))
    (state.promptCacheMisses??=[]).push({turnID:turn.id,model:turn.model,createdAt:iso(seconds()),cacheReadTokens:turn.usage.cacheReadTokens,cacheWriteTokens:turn.usage.cacheCreationTokens})
  runtime.transcript.save(id,state)
}
async function context(runtime,args,session) {
  if(!session||!/^[\w-]+$/.test(session)||runtime.profile.test&&!args.__claudeConfigDirectory) return
  const root=join(args.__claudeConfigDirectory??join(homedir(),'.claude'),'projects')
  if(runtime.profile.test) {
    const path=await fs.realpath(root).catch(()=>null)
    if(!path?.startsWith(await fs.realpath(runtime.profile.request.dataDirectory)+'/')) return
  }
  for(const folder of await fs.readdir(root,{withFileTypes:true}).catch(()=>[])) {
    if(!folder.isDirectory()) continue
    const file=await fs.open(join(root,folder.name,session+'.jsonl'),fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW).catch(()=>null)
    if(!file) continue
    try {
      return await policy.latest(file)
    } finally {await file.close()}
  }
}

async function compact(runtime,id,config,turn,maintenance) {
  const owner=runtime.turns.get(id)
  const job={items:[],provider:'claude',model:maintenance.model,maintenance,effort:turn.effort,mode:'default',
    session(value){this.threadID=value},assistant(){},delta(){},activity(){},
    activityChanged(item){turn.activityChanged?.(item)}}
  const promise=require('./claude.cjs').claude(job,{...config,run:undefined,suggest:false,args:{message:'/compact'}})
  if(owner) {
    owner.interrupt=async()=>{
      job.interrupted=true
      await job.interrupt()
      owner.interrupted=true
    }
  }
  try { await promise } catch { /* A failed maintenance step still allows the prompt. */ }
  finally {if(owner) delete owner.interrupt}
  if(!job.items.some(i=>i.compaction)) finish(job,{},job.interrupted?'interrupted':'failed')
  if(job.usage) require('./tokens.cjs').save(runtime,id,job)
  if(turn===owner) {
    turn.items.push(...job.items)
    if(job.interrupted||owner.stopping) require('./errors.cjs').fail('turn_stopped','The turn was stopped.')
  } else {
    runtime.transcript.append(id,job)
    save(runtime,id,job)
  }
}
async function prepare(runtime,id,args,turn,config) {
  const settings=runtime.settings.get().autoCompaction
  if(!config.session) return
  if(turn.provider==='codex') {
    const prior=runtime.transcript.state(id).lastContext
    if(prior?.session===config.session&&policy.trigger(prior,settings,turn.model,turn.provider,Date.now()))
      turn.maintenance={...prior,trigger:'model-switch'}
    return
  }
  if(turn.provider!=='claude') return
  const prior=await context(runtime,args,config.session)
  if(!prior||prior.compacted||prior.tokens<settings.minimumTokens) return
  const cold=Date.now()-prior.at>=3600000
  turn.coldCache=cold
  if(!settings.enabled) return
  const trigger=policy.trigger(prior,settings,turn.model,turn.provider,Date.now())
  if(trigger) await compact(runtime,id,config,turn,{...prior,trigger})
}
async function idle(runtime,now,args,environment) {
  const settings=runtime.settings.get().autoCompaction
  if(!settings.enabled||runtime.profile.test&&!args.__claudeExecutable) return
  const rows=runtime.store.db.prepare(`SELECT id,claudeSessionID FROM board_tasks WHERE conversationProviderRawValue='claude'
    AND claudeSessionID IS NOT NULL AND statusRawValue IN ('In Progress','Waiting Response','Review')`).all()
  for(const {id,claudeSessionID} of rows) {
    if(runtime.turns.has(id)||runtime.transcript.state(id).pendingUserInputRequest) continue
    const prior=await context(runtime,args,claudeSessionID)
    if(!policy.idleDue(prior,settings,now,runtime.transcript.state(id).idleAttempt)) continue
    await require('./allocation.cjs').locked(runtime,'conversation-turn',[id],async()=>{
      const row=runtime.store.get('board_tasks',id)
      if(!row||runtime.turns.has(id)||row.claudeSessionID!==claudeSessionID||!['In Progress','Waiting Response','Review'].includes(row.statusRawValue)) return
      const config=require('./turns.cjs').configuration(runtime.profile,record(row),args,environment)
      if(config.session!==claudeSessionID) return
      const state=runtime.transcript.state(id)
      if(state.pendingUserInputRequest||!policy.idleDue(prior,runtime.settings.get().autoCompaction,now,state.idleAttempt)) return
      runtime.transcript.save(id,{...state,idleAttempt:prior.at})
      await compact(runtime,id,config,{effort:row.conversationEffortRawValue},{...prior,trigger:'warm-idle'})
    },()=>{})
  }
}
module.exports={prepare,idle,save,begin,finish,close}

module.exports.recordEvent=recordEvent

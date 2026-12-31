const {seconds}=require('./store.cjs')
const {transition}=require('./lifecycle.cjs')

const resets=require('./reset-time.cjs')
function codex(turn,error) {
  if(error?.codexErrorInfo==='usageLimitExceeded'||resets.isLimit(error?.message))
    resets.apply(turn,error.message)
}
function claude(turn,packet) {
  if(packet.type==='rate_limit_event') {
    const info=packet.rate_limit_info
    if(info?.status==='rejected') turn.rejection=info
    return
  }
  if(!packet.is_error||!turn.rejection&&!resets.isLimit(packet.result)) return
  turn.providerFailure=packet.result||'Usage limit reached.'
  const windows=Object.values(turn.rejection?.unifiedWindows??{}).filter(w=>w.status==='rejected')
  const reset=Math.max(turn.rejection?.resetsAt??0,...windows.map(w=>w.resetsAt??0))
  resets.apply(turn,packet.result,reset*1000)
}
function status(time) {
  const date=new Date(time),now=new Date()
  const today=now.toDateString()
  now.setDate(now.getDate()+1)
  const day=date.toDateString()===today?'':date.toDateString()===now.toDateString()?'tomorrow ':
    'on '+date.toLocaleDateString('en-GB',{weekday:'short',day:'numeric',month:'short'}).replace(',','')+' '
  return 'Usage limit reached. Continues automatically '+day+'at '+date.toTimeString().slice(0,5)+'.'
}
function tick(runtime,now,args,environment) {
  const continued=[],skipped=[]
  const rows=runtime.store.db.prepare('SELECT id,statusRawValue FROM board_tasks WHERE limitContinueAt<=?').all(seconds(now))
  for(const {id,statusRawValue} of rows) {
    runtime.store.write(tx=>tx.update('board_tasks',id,{limitContinueAt:null}))
    if(statusRawValue!=='Blocked'||runtime.turns.has(id)) {
      skipped.push(id)
      continue
    }
    continued.push(id)
    const message='Playhouse: the usage limit has reset. Continue the task from where you stopped.'
    const input={...args,taskID:id,message,automaticContinue:true}
    require('./turns.cjs').send(runtime,input,environment,()=>{}).catch(error=>{
      const row=runtime.store.get('board_tasks',id)
      if(row?.statusRawValue==='Blocked'&&!row.limitContinueAt&&row.statusMessage?.includes('Continues automatically'))
        transition(runtime.store,id,'Blocked',"Usage limit reached. The automatic continue couldn't start: "+error.message)
    })
  }
  return {continued,skipped}
}
module.exports={codex,claude,status,tick}

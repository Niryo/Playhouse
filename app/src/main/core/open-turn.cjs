const {randomUUID}=require('node:crypto')
const {connect,session}=require('./opencode.cjs')
const tokens=require('./tokens.cjs')
const {fail}=require('./errors.cjs')

function addUsage(turn,id,raw) {
  if (!raw||turn.calls?.has(id)) return
  const usage={inputTokens:raw.input,outputTokens:raw.output,cacheReadTokens:raw.cache?.read??0,cacheWriteInputTokens:raw.cache?.write??0}
  tokens.call(turn,id,null,usage)
  const entry=turn.calls?.get(id)
  if (!entry) return
  entry.target=turn.items.at(-1)
  turn.usage??=tokens.buckets({})
  for (const [k,value] of Object.entries(entry.usage)) turn.usage[k]+=value
}
function tool(turn,id,name,input,status,output) {
  const type=name==='shell'?'commandExecution':['edit','write'].includes(name)?'fileChange':name
  turn.activity?.({type,id,input,status,aggregatedOutput:output})
  const item=turn.items.find(i=>i.id===id)
  if (!item) return
  if (type==='commandExecution') item.title='Running '+input.command
  if (type==='fileChange') item.title='Editing 1 file'
  if (name==='subagent') {
    item.agentPath=input.agent
    item.title=input.agent[0].toUpperCase()+input.agent.slice(1)
  }
  turn.activityChanged?.(item)
}
async function run(turn,config) {
  return connect(config,async(api,server,persist)=>{
    const {args,run,roots,sideChat}=config
    const permissions=roots.slice(1).map(dir=>({action:'external_directory',resource:dir+'/*',effect:'allow'}))
    if (sideChat) permissions.push({action:'edit',resource:'*',effect:'deny'},{action:'shell',resource:'*',effect:'ask'})
    let path,prior,text=args.message
    if (config.session) {
      path='session/'+encodeURIComponent(config.session)
      try {prior=await api(path)} catch(error) {
        if (!error.message.includes('404')||run?.saved) throw error
        path=null
        text=config.handoff?.()??text
      }
    }
    if (config.fork) path='session/'+(await api('session/'+encodeURIComponent(config.fork)+'/fork',{})).id
    if (!path) path=await session(api,{cwd:config.cwd,permissions})
    const id=path.split('/')[1]
    turn.id=run?.ids.turn??randomUUID()
    run?.started(server.process.pid)
    const saved=run?.saved?.manifest
    if (!saved) {
      if (prior||config.fork) await api(path,{permissions},'PATCH')
      await api('experimental/'+path+'/instructions/entries/playhouse',{value:config.instructions},'PUT')
      await api(path+'/agent',{agent:turn.mode==='plan'?'plan':'build'},'PUT')
      if (turn.model?.includes('/')) {
        const [providerID,...parts]=turn.model.split('/')
        const model={providerID,id:parts.join('/'),variant:turn.effort==='xhigh'?'high':turn.effort}
        if (prior?.model && prior.model.id!==model.id && config.autoCompact?.enabled) {
          const recent=await api(path+'/message?order=desc&limit=10')
          const latest=recent.find(m=>m.tokens)?.tokens
          if (latest && latest.input+latest.output+latest.cache.read>=config.autoCompact.minimumTokens) {
            await api(path+'/compact',{})
            turn.activity({id:randomUUID(),type:'contextCompaction'})
            turn.items.at(-1).title='Context compacted automatically'
          }
        }
        await api(path+'/model',{model},'PUT')
      }
    }
    const lines=await api('event')
    lines.on('error',()=>lines.close())
    const events=lines[Symbol.asyncIterator]()
    turn.confirmStop=async token=>{
      const jobs=await api('experimental/job?sessionID='+encodeURIComponent(id)+'&status=running').catch(()=>[])
      if (!jobs.length) return
      const key=JSON.stringify(jobs.map(j=>j.id).sort())
      if (!token||token!==turn.confirmation?.id||turn.confirmation.key!==key) {
        turn.confirmation={key,id:randomUUID()}
        return {interrupted:false,confirmationID:turn.confirmation.id}
      }
      for (const job of jobs) await api('experimental/job/'+encodeURIComponent(job.id)+'/cancel',{})
    }
    turn.interrupt=async()=>{await api(path+'/interrupt',{});turn.interrupted=true}
    const delivery=Promise.withResolvers()
    let delivered=!!saved,steering
    turn.steer=async input=>{
      if (!delivered) {
        config.log?.('opencode.turn.steer_waiting',{taskID:run.taskID})
        if (!await delivery.promise||turn.interrupted) fail('turn_stopped','The turn was stopped.')
      }
      flush('commentary')
      steering=api(path+'/prompt',{text:input.message,delivery:'steer',files:input.images?.map(uri=>({uri}))})
      await steering
    }
    turn.session(id)
    let last
    const calls=new Map()
    // The event stream is opened before reading history. A text part can
    // arrive through both during recovery. Match by message and text ordinal.
    const replayed=new Map()
    const flush=phase=>{
      if (!last) return
      turn.assistant(last.text,phase,last.assistantMessageID)
      last=null
    }
    const capture=children=>require('./open-log.cjs').capture(config,api,id,turn,children).catch(()=>config.log?.('opencode.log.failed',{taskID:run?.taskID}))
    function failure(error,at=Date.now()) {
      turn.providerFailure=error?.message??'OpenCode could not finish the request.'
      const header=error?.responseHeaders?.['Retry-After']??error?.responseHeaders?.['retry-after']
      const retry=error?.retryAfterMs??(Number.isFinite(Number(header))?Number(header)*1000:Date.parse(header)-at)
      if (error?.type==='provider.rate_limit') require('./reset-time.cjs').apply(turn,turn.providerFailure,retry>0?at+retry:undefined)
      fail('operation_failed',turn.providerFailure)
    }
    try {
      if (saved) {
        const running=await api('session/active')
        const history=(await api(path+'/message?order=desc&limit=200')).reverse()
        for (const message of history.slice(history.findLastIndex(m=>m.id===saved.promptID||m.type==='user')+1)) {
          if (message.type!=='assistant'||message.error) continue
          const texts=[]
          replayed.set(message.id,texts)
          for (const part of message.content) {
            if (part.type==='text') {
              flush('commentary')
              last={text:part.text,assistantMessageID:message.id}
              texts.push(last)
            } else if (part.type==='tool') {
              flush('commentary')
              tool(turn,part.id,part.name,part.state.input,part.state.status,part.state.content?.[0]?.text)
            }
          }
          addUsage(turn,message.id,message.tokens)
        }
        if (!running[id]) {
          if (history.at(-1)?.outcome==='failed') {
            const failed=history.findLast(m=>m.error)
            failure(failed?.error,failed?.time?.completed)
          }
          flush('final_answer')
          await capture(true)
          return 'completed'
        }
      } else {
        const accepted=await api(path+'/prompt',{text,files:args.images?.map(uri=>({uri}))})
        if (run) {
          server.turns[id]={taskID:run.taskID,input:run.input,ids:run.ids,promptID:accepted.id}
          persist()
        }
      }
      for await (const line of events) {
        if (!line.startsWith('data:')) continue
        const {type,data}=JSON.parse(line.slice(5))
        if (type==='session.created' && data.parentID===id) {
          const agent=turn.items.findLast(i=>i.agentPath&&!i.childThreadID)
          if (agent) agent.childThreadID=data.sessionID
        }
        if ((data.sessionID??data.form?.sessionID)!==id) continue
        if (type==='session.inbox.delivered'&&!delivered) {delivered=true;delivery.resolve(true)}
        const snapshot = replayed.get(data.assistantMessageID)?.[data.ordinal]
        if (snapshot && type.startsWith('session.text.')) {
          // The last snapshot part can still be streaming. Its ended event
          // supplies the authoritative complete text before we flush it.
          if (type === 'session.text.ended') snapshot.text = data.text
          continue
        }
        if (type==='session.text.delta') turn.delta(data.delta)
        if (type==='session.text.ended') {flush('commentary');last=data}
        if (type==='session.tool.called') {
          flush('commentary')
          calls.set(data.id,data)
          tool(turn,data.id,data.name,data.input,'inProgress')
        }
        if (type==='session.tool.success'||type==='session.tool.failed') {
          const call=calls.get(data.id)
          if (call) tool(turn,data.id,call.name,call.input,type.endsWith('success')?'completed':'failed',data.content?.[0]?.text)
        }
        if (type==='session.step.ended') {
          addUsage(turn,data.assistantMessageID,data.tokens)
          await capture(false)
        }
        if (type==='permission.asked') {
          const allowed=sideChat?data.action==='shell'&&data.resources.every(r=>r===config.cli+' task list'):turn.mode!=='plan'||data.action==='read'
          await api(path+'/permission/'+encodeURIComponent(data.id)+'/reply',{decision:allowed?'once':'reject'})
        }
        if (type==='form.created') {
          const {form}=data
          const fields=form.fields
          const answers=await turn.ask({questions:fields.map(f=>({header:f.title,question:f.description,options:f.options,isOther:f.custom}))})
          const answer=Object.fromEntries(fields.map((f,i)=>[f.key,answers['question-'+(i+1)][0]]))
          await api(path+'/form/'+encodeURIComponent(form.id)+'/reply',{answer})
        }
        if (type==='session.execution.failed') {
          failure(data.error)
        }
        if (type==='session.execution.interrupted') {flush('commentary');return 'interrupted'}
        if (type==='session.execution.succeeded') {
          await steering
          await capture(true)
          flush('final_answer')
          return 'completed'
        }
      }
      throw Error('OpenCode disconnected.')
    } finally {
      delivery.resolve(false)
      lines.close()
      if (run&&server.turns[id]?.taskID===run.taskID) {
        delete server.turns[id]
        persist()
      }
    }
  })
}
module.exports={run}

const { randomUUID } = require('node:crypto')
const { requireTask } = require('./tasks.cjs')
const { uuid, invalid, fail } = require('./errors.cjs')

function manage(runtime, command, args,environment,event,launchTime) {
  const taskID = uuid(args.taskID)
  const row = runtime.store.get('standalone_chats', taskID) ?? requireTask(runtime.store, taskID)
  const turn = runtime.turns.get(taskID)
  const state = runtime.transcript.state(taskID)
  const queue = state.queuedMessages ??= []
  if (command === 'conversation.queue.list') return queue
  if (command === 'conversation.steer') {
    if (!args.message?.trim()) invalid('A message is required.')
    if (turn?.preparing && turn.finished) {
      return turn.finished.promise.then(() => {
        if (turn.interrupted || runtime.turns.get(taskID)?.generation !== turn.generation)
          fail('turn_stopped','The turn was stopped.')
        return manage(runtime,command,args,environment,event)
      })
    }
    if (turn?.finished && !turn.steer && ['codex','claude'].includes(turn.provider)) {
      const receivedAt=turn.timestamp()
      return (async()=>{
        while(!turn.steer && !turn.stopping && runtime.turns.get(taskID)===turn)
          await require('node:timers/promises').setTimeout(15)
        if(turn.stopping || runtime.turns.get(taskID)!==turn) fail('turn_stopped','The turn was stopped.')
        return manage(runtime,command,args,environment,event,receivedAt)
      })()
    }
    if(!turn) {
      if(args.queueIfMissed===false) return {accepted:false,queued:false}
      const item=args.messageID?queue.find(entry=>entry.id===args.messageID):manage(runtime,'conversation.queue',args)
      if(!item) fail('invalid_transition','Queued message not found.')
      void deliver(runtime,taskID,item,args,environment)
      return Promise.resolve({accepted:true,queued:true})
    }
    if (!turn?.steer) fail('invalid_transition', 'There is no active turn to steer.')
    return require('./mentions.cjs').expand(runtime,args).then(async expanded=>{
      let accepted=false
      function accept() {
        if(accepted) return
        accepted=true
        expanded.remember?.()
        const position=launchTime ? turn.items.findIndex(item=>item.createdAt>launchTime) : -1
        turn.items.splice(position<0?turn.items.length:position,0,{ id: randomUUID(), createdAt:launchTime??turn.timestamp(), text: expanded.text, role: 'user', asyncQuestionItemID:args.asyncQuestionItemID, isSteer: true, provider: turn.provider, imageDataURLs: args.images })
        require('./async-answers.cjs').mark(runtime,taskID,args.asyncQuestionItemID)
        turn.event('steered_message',{message:expanded.text,imageDataURLs:args.images??[]})
        runtime.streams.changed(taskID, true)
      }
      try {await turn.steer({...args,message:expanded.text},accept)}
      catch(e) {
        if (e.rpcCode!==-32010 && !/expected active turn id .* but found|no (matching )?active turn/i.test(e.message)) throw e
        if (args.queueIfMissed===false) return {accepted:false,queued:false}
        if (!args.messageID) manage(runtime,'conversation.queue',args)
        return {accepted:true,queued:true}
      }
      accept()
      return { accepted: true, queued: false }
    })
  }
  let result
  if (command === 'conversation.queue' || command === 'conversation.queue.missed_steer') {
    if (!args.message?.trim() && !args.images?.length) invalid('A message or image is required.')
    result = { asyncQuestionItemID:args.asyncQuestionItemID,asyncAnswerMode:args.asyncAnswerMode,state:'queued', id: randomUUID().toUpperCase(), taskID, text: args.message?.trim()??'', imageDataURLs: args.images ?? [],
      threadID: turn?.threadID ?? row.codexThreadID ?? row.claudeSessionID ?? row.openCodeSessionID, createdAt: new Date().toISOString() }
    queue.push(result)
  } else {
    const index = queue.findIndex(item => item.id === args.messageID)
    if (index < 0 || queue[index].state==='dispatching') fail('invalid_transition', 'Queued message not found.')
    result = queue[index]
    if (command.endsWith('.steer')) {
      return manage(runtime,'conversation.steer',{...args,message:result.text,images:result.imageDataURLs,asyncQuestionItemID:result.asyncQuestionItemID},environment,event).then(answer=>{
        if (answer.accepted&&!answer.queued) remove(runtime,taskID,result.id)
        return {...result,...answer,images:result.imageDataURLs}
      })
    }
    if (command.endsWith('.edit')) {
      if (!args.message?.trim()) invalid('A message is required.')
      result.text=args.message.trim()
    } else if (command.endsWith('.retry')) {
      if (turn || result.state!=='needsAction') fail('invalid_transition','This message cannot be retried.')
      return deliver(runtime,taskID,result,args,environment).then(retried=>({retried}))
    }
    else if (command.endsWith('.remove')) { queue.splice(index, 1); result={removed:true} }
    else invalid('Unsupported queue action.')
  }
  runtime.transcript.save(taskID, state)
  runtime.streams.changed(taskID,true)
  if(command==='conversation.queue.missed_steer'&&!turn) void deliver(runtime,taskID,result,args,environment)
  return result
}

function delivered(runtime,id,itemID) {
  const item=runtime.transcript.state(id).queuedMessages?.find(entry=>entry.id===itemID)
  if(item) {
    require('./async-answers.cjs').mark(runtime,id,item.asyncQuestionItemID)
    remove(runtime,id,itemID)
  }
}
function delivery(runtime,id,item,args) {
  const {asyncQuestionItemID}=item
  const mode=item.asyncAnswerMode??(asyncQuestionItemID?
    require('./async-answers.cjs').lookup(runtime,id,asyncQuestionItemID).mode:args.mode)
  // The chat's provider and model can change while it answers, so a queued message runs the chosen one.
  const model=runtime.store.get('standalone_chats',id)?undefined:args.model
  return {...args,model,taskID:id,mode,answers:{},queueID:item.id,message:item.text,images:item.imageDataURLs,
    asyncQuestionItemID,composerSubmission:undefined,recoveredQuestion:undefined}
}
// A provider can finish a turn outside send() (for example a native Goal).
// Start the first waiting item through the same locked send and drain path.
function startNext(runtime,id,args,environment) {
  if (runtime.turns.has(id)) return
  const item=runtime.transcript.state(id).queuedMessages?.find(entry=>entry.state==='queued')
  if (item) void deliver(runtime,id,item,args,environment)
}
async function deliver(runtime,id,item,args,environment) {
  const state=runtime.transcript.state(id)
  const stored=state.queuedMessages.find(entry=>entry.id===item.id)
  stored.state='dispatching'
  runtime.transcript.save(id,state)
  runtime.streams.changed(id)
  try {
    await require('./turns.cjs').send(runtime,delivery(runtime,id,item,args),environment,()=>{})
    return true
  } catch(error) {
    pause(runtime,id,item.id)
    return false
  }
}
function remove(runtime,id,itemID) {
  const state=runtime.transcript.state(id)
  state.queuedMessages=state.queuedMessages.filter(entry=>entry.id!==itemID)
  runtime.transcript.save(id,state)
  runtime.streams.changed(id)
}
function pause(runtime,id,itemID) {
  const state=runtime.transcript.state(id)
  if (!state.queuedMessages?.length) return
  for (const item of state.queuedMessages) if(!itemID||itemID===item.id) item.state='needsAction'
  runtime.transcript.save(id,state)
  runtime.streams.changed(id)
}
async function drain(runtime,args,environment,dispatch,event) {
  const id=uuid(args.taskID)
  while (true) {
    const state=runtime.transcript.state(id)
    const item=state.queuedMessages?.find(entry=>entry.state==='queued')
    if (!item) return
    item.state='dispatching'
    runtime.transcript.save(id,state)
    event('queued_message_started',{itemID:item.id,message:item.text,imageDataURLs:item.imageDataURLs})
    try {
      await dispatch(runtime,delivery(runtime,id,item,args),environment,event)
    } catch(error) {
      pause(runtime,id)
      throw error
    }
    delivered(runtime,id,item.id)
  }
}
module.exports={manage,drain,pause,delivered,startNext}

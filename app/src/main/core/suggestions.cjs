const {uuid,fail}=require('./errors.cjs')
const {record,requireTask}=require('./tasks.cjs')
const {join}=require('node:path')
const {mkdir}=require('node:fs/promises')
const {seconds}=require('./store.cjs')
const {randomUUID}=require('node:crypto')
const {setTimeout:delay}=require('node:timers/promises')
function reset(runtime,id) {
  const state=runtime.transcript.state(id)
  delete state.promptSuggestion
  delete state.dismissedSuggestion
  state.suggestionGeneration=randomUUID()
  runtime.transcript.save(id,state)
  return state.suggestionGeneration
}
async function generate(runtime,task,args,environment,answer) {
  const provider=task.conversationProvider
  const config=require('./turns.cjs').configuration(runtime.profile,{...task,repositoryWorktrees:[],contextFolders:[]},args,environment)
  const cwd=join(runtime.profile.request.dataDirectory,'playhouse-prompt-suggestion')
  await mkdir(cwd,{recursive:true,mode:0o700})
  let text
  const turn={items:[],model:provider==='claude'?'haiku':'gpt-6-luna',effort:'low',mode:'default',
    delta(){},activity(){},assistant(value){text=value},session(id){this.threadID=id}}
  const timer=setTimeout(()=>turn.cancel?.(),30000)
  try {
    await require('./'+provider+'.cjs')[provider](turn,{...config,cwd,roots:[cwd],title:true,minimal:true,
      instructions:runtime.settings.prompt('prompt-suggestion').text,session:undefined,
      args:{message:"The assistant's last message:\n\n"+answer}})
    return text
  } finally { clearTimeout(timer) }
}
function schedule(runtime,task,args,environment,turn,generation) {
  const id=task.id
  const answer=turn.latestAnswer??turn.items.findLast(i=>i.role==='assistant'&&!i.internal)?.text
  if(!answer||!generation) return false
  const jobs=runtime.suggesting??=new Map()
  if(jobs.get(id)===generation) return false
  jobs.set(id,generation)
  function valid() {
    if(runtime.closingSuggestions||!runtime.settings.get().promptSuggestions) return false
    const state=runtime.transcript.state(id)
    return state.suggestionGeneration===generation&&!state.dismissedSuggestion
  }
  async function resolve() {
    let source=turn.inline?'inline':'native'
    let text=turn.inline||await turn.prediction
    if(!valid()) return
    if(!text) {
      source='generated'
      text=await generate(runtime,task,args,environment,answer)
    }
    if(!valid()||!text?.trim()||text.trim()==='NONE') return
    const state=runtime.transcript.state(id)
    state.promptSuggestion={turnID:turn.id,text:text.trim(),source}
    runtime.transcript.save(id,state)
    runtime.streams.changed(id,true)
  }
  resolve().catch(()=>runtime.log('prompt_suggestion.fallback_failed',{taskID:id,provider:task.conversationProvider})).finally(()=>{
    if(jobs.get(id)===generation) jobs.delete(id)
  })
  return true
}
async function dispatch(runtime,command,args,environment,event) {
  const id=uuid(args.taskID)
  const chat=runtime.store.get('standalone_chats',id)
  const row=chat??requireTask(runtime.store,id)
  const state=runtime.transcript.state(id)
  const enabled=runtime.settings.get().promptSuggestions
  const suggestion=enabled&&state.promptSuggestion
  if(command==='conversation.suggestion') return suggestion||null
  if(command.endsWith('.dismiss')) {
    delete state.promptSuggestion
    state.dismissedSuggestion=true
    runtime.transcript.save(id,state)
    runtime.streams.changed(id,true)
    return {dismissed:true}
  }
  if(command.endsWith('.recover')) {
    if(!enabled||state.dismissedSuggestion||suggestion||runtime.turns.has(id)||row.conversationProvider==='opencode') return {started:false}
    const items=runtime.transcript.history(id,{deferImages:true}).messages
    return {started:schedule(runtime,record(row),args,environment,{items,id:items.at(-1)?.turnID},state.suggestionGeneration)}
  }
  if(!suggestion) fail('no_suggestion','There is no suggested prompt.')
  if(command.endsWith('.edit')) {
    if(row.savedPrompt?.trim()&&!args.replaceDraft) fail('draft_exists','Replace the existing draft?')
    const table=chat?'standalone_chats':'board_tasks'
    runtime.store.write(tx=>tx.update(table,id,{savedPrompt:suggestion.text,hasUnsentDraft:1,draftEditedAt:seconds()}))
    return record(runtime.store.get(table,id))
  }
  if (runtime.turns.get(id)?.waitingBackground) {
    require('./queue.cjs').manage(runtime,'conversation.queue',{taskID:id,message:suggestion.text})
    return {queued:true}
  }
  return require('./turns.cjs').send(runtime,{...args,message:suggestion.text,fromSuggestion:true},environment,event)
}
async function nativeClaude(packets,sessionID) {
  const end=Date.now()+1300
  while(Date.now()<end) {
    const next=await Promise.race([packets.next(),delay(end-Date.now())])
    if(!next||next.done) break
    const message=JSON.parse(next.value)
    if(message.type==='prompt_suggestion'&&message.session_id===sessionID) return message.suggestion
  }
}
module.exports={reset,schedule,dispatch,nativeClaude}

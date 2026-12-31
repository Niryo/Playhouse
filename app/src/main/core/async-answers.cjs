const { uuid,invalid,fail }=require('./errors.cjs')
const { decode,blob }=require('./store.cjs')
const { requireTask }=require('./tasks.cjs')

function owner(runtime,id) {
  const chat=runtime.store.get('standalone_chats',id)
  const row=chat??requireTask(runtime.store,id)
  return {table:chat?'standalone_chats':'board_tasks',ids:decode(row.answeredAsyncQuestionIDsData)}
}

function mark(runtime,id,itemID) {
  if(!itemID) return
  runtime.store.write(tx=>{
    const {table,ids}=owner(runtime,id)
    if(!ids.includes(itemID)) tx.update(table,id,{answeredAsyncQuestionIDsData:blob([...ids,itemID])})
  })
  runtime.streams.changed(id,true)
}

function lookup(runtime,id,itemID) {
  const turn=runtime.turns.get(id)
  const live=turn?.items?.find(item=>item.id===itemID)
  if(live) return {question:live,mode:turn.mode}
  const db=runtime.transcript.db
  const row=db.prepare('SELECT payload,seq,turn_id FROM conversation_messages WHERE task_id=? AND id=?').get(id,itemID)
  if(!row) fail('invalid_transition','Question not found.')
  const mode=runtime.transcript.state(id).planTurnIDs?.includes(row.turn_id)?'plan':'default'
  const skipped=db.prepare(`SELECT 1 FROM conversation_messages WHERE task_id=? AND seq>?
    AND json_extract(payload,'$.role')='user' AND json_extract(payload,'$.internal') IS NOT 1
    AND json_extract(payload,'$.asyncQuestionItemID') IS NULL LIMIT 1`).get(id,row.seq)
  return {question:JSON.parse(row.payload),mode,skipped}
}
function handle(runtime,command,args,environment) {
  const taskID=uuid(args.taskID)
  const {ids}=owner(runtime,taskID)
  if(command==='conversation.answered_async') return {itemIDs:ids}
  const {itemID,answers}=args
  const {question,mode,skipped}=lookup(runtime,taskID,itemID)
  const questions=question.asyncQuestions
  if(!questions?.length || ids.includes(itemID) ||
    runtime.transcript.state(taskID).queuedMessages?.some(item=>item.asyncQuestionItemID===itemID))
    fail('invalid_transition','This question is unavailable or already answered.')
  if(skipped) fail('invalid_transition','This question was skipped.')
  if(args.mode && !['plan','default'].includes(args.mode)) invalid('Unknown conversation mode.')
  if(!Array.isArray(answers)||answers.length!==questions.length||answers.some(answer=>!answer.trim()))
    invalid('Answers cannot be blank. Provide one answer per question.')
  const text=questions.map((q,i)=>q.title+': '+answers[i].trim()).join('\n')
  return Promise.resolve(require('./queue.cjs').manage(runtime,'conversation.steer',{
    ...args,taskID,message:text,asyncQuestionItemID:itemID,asyncAnswerMode:args.mode??mode
  },environment,()=>{})).then(({queued})=>({text,queued}))
}
module.exports={mark,handle,lookup}

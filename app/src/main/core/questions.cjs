const { randomUUID } = require('node:crypto')
const { invalid, fail, uuid } = require('./errors.cjs')
const { transition } = require('./lifecycle.cjs')

function pending(runtime, id, request) {
  const state = runtime.transcript.state(id)
  state.pendingUserInputRequest = request
  runtime.transcript.save(id, state)
  runtime.streams.changed(id, true)
}

function validate(request, answers) {
  const values = {}
  for (const q of request.questions) {
    const value = answers?.[q.id]
    if (!Array.isArray(value) || !value.length || value.some(s => typeof s !== 'string' || !s.trim())) invalid('Every question requires an answer.')
    if (q.options?.length && !q.allowsOther && value.some(s => !q.options.some(o => o.label === s))) invalid('Choose a listed answer.')
    values[q.id] = value
  }
  return values
}

function ask(runtime, id, turn, event, params, answers) {
  if (!params.questions?.length) fail('operation_failed', 'The provider sent an empty question response.')
  if (turn.items[0]?.internal) fail('operation_failed', 'Cannot ask questions in a private turn.')
  const request = { id: (turn.provider === 'claude' && params.requestID) || randomUUID().toUpperCase(), threadID: turn.threadID, mode: turn.mode,
    // The chat can change its provider before the answer comes; the provider that asked gets it.
    ...(turn.chat && { provider: turn.provider }),
    isBlocking: turn.mode === 'plan' || params.isBlocking !== false, questions: params.questions.map((q,i) => ({
      id: q.id || 'question-' + (i + 1), header: q.header, question: q.question, options: q.options || [],
      allowsOther: !!q.isOther || turn.provider === 'claude', isSecret: !!q.isSecret
    })) }
  const reply = Promise.withResolvers()
  turn.question = request
  turn.reply = reply
  const taskStatus = request.isBlocking ? 'Waiting Response' : 'In Progress'
  transition(runtime.store, id, taskStatus)
  pending(runtime, id, request)
  event('user_input', { userInputRequest: request, taskStatus })
  turn.answer = supplied => {
    const validated = validate(request, supplied)
    turn.question = undefined
    pending(runtime, id)
    transition(runtime.store, id, 'In Progress')
    event('task_status', { taskStatus: 'In Progress' })
    reply.resolve(validated)
  }
  if (answers && Object.keys(answers).length) turn.answer(answers)
  return reply.promise
}

async function answer(runtime, args, environment, event) {
  const id = uuid(args.taskID)
  const turn = runtime.turns.get(id)
  const request = runtime.transcript.state(id).pendingUserInputRequest
  if (!request || args.requestID !== request.id) invalid('The question is no longer pending.')
  const answers = validate(request, args.answers)
  if (turn?.question?.id === request.id) {
    turn.answer(answers)
    return { accepted: true }
  }
  if (turn) fail('invalid_transition', 'This conversation is busy.')
  const lines = request.questions.map(q => 'Question: ' + q.question + '\nAnswer: ' + answers[q.id].join(', '))
  const message = "Continue this conversation by applying the user's answer to the pending question from the prior Playhouse session.\n" + lines.join('\n')
  const chat = runtime.store.get('standalone_chats', id)
  const model = chat && request.provider && request.provider !== chat.conversationProviderRawValue ? undefined : args.model
  pending(runtime, id)
  try {
    const result = await require('./turns.cjs').send(runtime, { ...args, model, answers: undefined, message, recoveredQuestion: request,
      mode: args.mode ?? request.mode }, environment, event, message)
    return { ...result, accepted: true }
  } catch (error) {
    if (!runtime.transcript.state(id).pendingUserInputRequest) pending(runtime, id, request)
    transition(runtime.store, id, 'Waiting Response')
    fail('operation_failed', 'The private answer could not be applied. Please answer the question again.')
  }
}
function repair(runtime,args) {
  const {transcript,store}=runtime
  const id=uuid(args.taskID), sourceTaskID=uuid(args.sourceTaskID)
  const target=require('./tasks.cjs').requireTask(store,id)
  const source=require('./tasks.cjs').requireTask(store,sourceTaskID)
  const reject=()=>fail('invalid_transition','The pending request cannot be transferred to that conversation.')
  if(id===sourceTaskID || runtime.turns.has(id) || runtime.turns.has(sourceTaskID)) reject()
  let request
  require('./store.cjs').transaction(transcript.db,()=>{
    const from=transcript.state(sourceTaskID), to=transcript.state(id)
    const same=require('node:util').isDeepStrictEqual
    const repairs=to.userInputRepairs??=[]
    request=from.pendingUserInputRequest??to.pendingUserInputRequest
    const recorded=repairs.some(entry=>entry.sourceTaskID===sourceTaskID && same(entry.request,request))
    const owns=row=>request?.threadID && [row.codexThreadID,row.claudeSessionID,row.openCodeSessionID].includes(request.threadID)
    if(!owns(target)||owns(source)||(!from.pendingUserInputRequest&&!recorded)||
       ((recorded||to.pendingUserInputRequest)&&!same(request,to.pendingUserInputRequest))) reject()
    if(!recorded) repairs.push({sourceTaskID,request})
    to.pendingUserInputRequest=request
    delete from.pendingUserInputRequest
    transcript.save(id,to)
    transcript.save(sourceTaskID,from)
  })
  runtime.streams.changed(id,true)
  runtime.streams.changed(sourceTaskID,true)
  return request
}
module.exports = { ask, answer, pending, repair }

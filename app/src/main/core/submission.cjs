const { requireTask, record } = require('./tasks.cjs')
const { transition } = require('./lifecycle.cjs')
const { ready } = require('./dependencies.cjs')
const { invalid, fail } = require('./errors.cjs')
const { seconds } = require('./store.cjs')

function submit(runtime, args, environment, patch = {}, dependency = false) {
  const { store } = runtime
  const task = record(requireTask(store,args.taskID))
  const { id, conversationProvider: provider } = task
  if (task.status === 'Done') fail('invalid_transition','Reopen this task before submitting a prompt.')
  if (runtime.turns.has(id) || task.pendingSubmittedPrompt || (!patch.pendingSubmittedPrompt && !task.offersBacklogStart)) {
    fail('invalid_transition','This task has already started.')
  }
  const message = patch.pendingSubmittedPrompt ?? task.savedPrompt
  if (!message?.trim()) {
    const reason = 'This task has no description.'
    if (dependency) return transition(store,id,'Blocked',reason,{ dependenciesMetAt:seconds() })
    invalid(reason)
  }
  if (dependency) patch.dependenciesMetAt = seconds()
  const newerDraft = patch.pendingSubmittedPrompt && task.hasUnsentDraft && task.savedPrompt?.trim() !== message.trim()
  const claimed = transition(store,id,'In Progress',null,{
    pendingSubmittedPrompt:message, ...(newerDraft ? {} : { hasUnsentDraft:0, draftEditedAt:null }), ...patch
  })
  if (runtime.profile.test && args.__submitWithoutTurn) return claimed
  const input = { taskID:id, message, images:args.images ?? (newerDraft ? [] : task.draftImageDataURLs),
    ...Object.fromEntries(Object.entries(args).filter(([key]) => key.startsWith('__'))) }
  runtime.submitting ??= new Set()
  runtime.submitting.add(id)
  require('./turns.cjs').send(runtime,input,environment,()=>{}).catch(error => {
    const current = store.get('board_tasks',id)
    if (!current || !['In Progress','Blocked'].includes(current.statusRawValue) || runtime.turns.has(id)) return
    const name = { codex:'Codex',claude:'Claude Code',opencode:'OpenCode' }[provider]
    const reason = error.message.endsWith("wasn't found.") || error.code === 'ENOENT' || error.message.startsWith('Provider unavailable') ?
      name + " wasn't found." : 'The provider could not begin the turn.'
    transition(store,id,'Blocked',"It couldn't start. " + reason,{
      pendingSubmittedPrompt:null, savedPrompt:current.hasUnsentDraft ? current.savedPrompt : message,
      hasUnsentDraft:1, draftEditedAt:current.draftEditedAt ?? seconds()
    })
  }).finally(()=>runtime.submitting.delete(id))
  return claimed
}

function startReady(runtime,args,environment) {
  const startedTaskIDs = []
  for (const taskID of ready(runtime.store)) {
    if (runtime.turns.has(taskID)) continue
    const claimed = submit(runtime,{ ...args,taskID },environment,{},true)
    if (claimed.status === 'In Progress') startedTaskIDs.push(taskID)
  }
  return { startedTaskIDs }
}
module.exports = { submit,startReady }

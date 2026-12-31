const { configuration } = require('./turns.cjs')
const { selectedModel } = require('./selection.cjs')
const { record } = require('./tasks.cjs')

async function title(runtime, task, prompt, args, environment, explicit = false, submitted = false) {
  if ((!explicit && !['Untitled task','Generating title…'].includes(task.title)) || !prompt?.trim()) return task
  if (!explicit) prompt = prompt.replace(/^\s*\/goal\s+/, '')
  const provider = task.conversationProvider
  const run = { codex: require('./codex.cjs').codex, claude: require('./claude.cjs').claude }[provider]
  if (!run) return task
  const config = configuration(runtime.profile, { ...task, repositoryWorktrees: [], contextFolders: [] }, args, environment)
  let text
  const turn = { model: selectedModel(runtime.settings, provider), mode: 'default', effort: 'low',
    items: [], session(id) {
      this.threadID = id
      runtime.log('task.title_generation.started',{taskID:task.id,threadID:id,provider})
    }, assistant(value) { text = value }, activity() {}, delta() {} }
  const preparing = runtime.turns.get(task.id)
  if (submitted && preparing?.preparing) preparing.titleTurn=turn
  try {
    await run(turn, { ...config, log:runtime.log.bind(runtime), title:true,instructions: "Follow the instruction in the user's message.", session: undefined,
      args: { message: runtime.settings.prompt('task-title').text + '\n\n' + prompt.slice(0, 4000) } })
    const value = text?.trim().split('\n')[0]
    runtime.log('task.title_generation.succeeded',{taskID:task.id,threadID:turn.threadID,provider})
    if(explicit) return value?{title:value,provider}:null
    if(!value) throw Error('The provider returned no title.')
    if (value && runtime.store.get('board_tasks', task.id)?.title === task.title) {
      runtime.store.write(tx => tx.update('board_tasks', task.id, { title: value.slice(0, 200) }))
      runtime.log('task.title_apply.succeeded',{ taskID:task.id,titleSource:provider })
    } else if (value) {
      runtime.log('task.title_apply.skipped',{ taskID:task.id,titleSource:provider,reason:'title_changed',currentTitleState:'custom' })
    }
  } catch(error) {
    runtime.log('task.title_generation.failed',{taskID:task.id,threadID:turn.threadID,phase:'title-turn',
      errorDescription:runtime.profile.test?error.message.replaceAll(prompt,'[redacted]').slice(0,300):'Title generation failed.'})
    if(explicit) return null
    const row=runtime.store.get('board_tasks',task.id)
    if(!explicit && row?.title===task.title && (submitted || task.title==='Untitled task')) {
      runtime.store.write(tx=>tx.update('board_tasks',task.id,{title:prompt.trim().split('\n')[0].slice(0,200)}))
      runtime.log('task.title_apply.succeeded',{taskID:task.id,titleSource:'prompt-fallback'})
    }
  }
  return record(runtime.store.get('board_tasks', task.id))
}
function draftTitle(runtime,args,environment) {
  const row = require('./tasks.cjs').requireTask(runtime.store,args.taskID)
  const task = record(row)
  if (row.pendingSubmittedPrompt || !['Untitled task','Generating title…'].includes(task.title)) return task
  const reserved = row.hasUnsentDraft && row.savedPrompt?.trim() ? 'Generating title…' : 'Untitled task'
  if (reserved !== task.title) runtime.store.write(tx=>tx.update('board_tasks',row.id,{ title:reserved }))
  task.title = reserved
  runtime.naming ??= new Set()
  if (reserved === 'Generating title…' && !runtime.naming.has(row.id)) {
    runtime.naming.add(row.id)
    title(runtime,task,row.savedPrompt,args,environment).catch(()=>{}).finally(()=>{
      runtime.naming.delete(row.id)
      const current = runtime.store.get('board_tasks',row.id)
      if (current?.title === reserved && !current.pendingSubmittedPrompt) {
        runtime.store.write(tx=>tx.update('board_tasks',row.id,{ title:'Untitled task' }))
      }
    }).catch(()=>{})
  }
  return task
}

module.exports = { title,draftTitle }

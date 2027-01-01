const { randomUUID } = require('node:crypto')
const { join } = require('node:path')
const { readFileSync, existsSync } = require('node:fs')
const { blob, seconds, decode } = require('./store.cjs')
const { record, requireTask } = require('./tasks.cjs')
const { selectedModel, recordSwitch } = require('./selection.cjs')
const { transition } = require('./lifecycle.cjs')
const { locked } = require('./allocation.cjs')
const { invalid, fail, uuid } = require('./errors.cjs')
const { context, reminder } = require('./context.cjs')
const { codex } = require('./codex.cjs')
const template = readFileSync(join(__dirname, 'task-instructions.txt'), 'utf8')
const chatTemplate = readFileSync(join(__dirname, 'chat-instructions.txt'), 'utf8')
const optimized = readFileSync(join(__dirname, 'optimized.txt'), 'utf8')
const sessions = { codex: 'codexThreadID', claude: 'claudeSessionID', opencode: 'openCodeSessionID' }

function configuration(profile, task, args, environment, saved, fallback) {
  const provider = task.conversationProvider
  const executable = profile.test ? args['__' + provider + 'Executable'] : require('./executables.cjs').resolveProvider(provider)
  if (!saved && (!executable || executable === 'none' || (profile.test && !existsSync(executable)))) fail('operation_failed', require('./providers.cjs').products[provider].productName + " wasn't found.")
  const cli = join(profile.bin, existsSync(join(profile.bin, 'playhouse-cli')) ? 'playhouse-cli' : 'index.cjs')
  const env = { ...process.env, ...environment, PLAYHOUSE_BRIDGE_SOCKET_PATH: profile.socket,
    PLAYHOUSE_DATA_DIRECTORY: profile.request.dataDirectory, PLAYHOUSE_ELECTRON_ID: profile.bundleIdentifier,
    PLAYHOUSE_BRIDGE_SERVICE_NAME: profile.service, PLAYHOUSE_CLI_EXECUTABLE: cli }
  delete env.ELECTRON_RUN_AS_NODE
  if (args.__codexHome) env.CODEX_HOME = args.__codexHome
  if (args.__claudeConfigDirectory) env.CLAUDE_CONFIG_DIR = args.__claudeConfigDirectory
  const trees = task.repositoryWorktrees

  const roots = [...trees.map(tree => tree.worktreePath), ...task.contextFolders]
  const cwd = roots[0] ?? fallback ?? profile.request.dataDirectory
  const fields = { cli: "'" + cli.replaceAll("'", "'\\''") + "'", id: task.id, root: cwd,
    folders: task.contextFolders.join(', ') || 'none', repositories: trees.map(tree => tree.repositoryPath).join(', ') || 'none',
    worktrees: trees.map(tree => tree.repositoryPath + ' -> ' + tree.worktreePath).join(', ') || 'none',
    optimized: task.conversationContextMode === 'optimized' ? optimized : '' }
  const guidance = provider==='claude' ? template.replace(/^Playhouse keeps this task In Progress.*$/m,
    "Never detach a process with & or nohup. Run commands in the foreground or with the Bash tool's run_in_background option. You can run Agent/Task calls in the foreground or in the background. When waiting for background results you can end your response instead of waiting. Report the task outcome only after you have handled every background result.") : template
  let instructions = (task.chat ? chatTemplate : guidance).replace('{{optimized}}', fields.optimized).replace(/{{(\w+)}}/g, (_, key) => fields[key])
  const merged=trees.filter(tree=>tree.isPullRequestMerged)
  if(merged.length&&!task.chat) instructions+='\nMerged pull requests: '+merged.map(tree=>'#'+tree.pullRequestNumber+' for '+tree.repositoryPath+' (branch '+tree.branch+')').join(', ')+
    '. Each branch is retired, do not commit or push to it. For follow-up work run '+cli+' task repository renew '+task.id+' --repo <path> and use the returned worktree.'
  return { profile, executable, cwd, roots, instructions, env, session: task.conversationContextMode === 'optimized' ? undefined : task[sessions[provider]], args }
}

async function send(runtime, args, environment, event, recovery) {
  const id = uuid(args.taskID)
  runtime.log('conversation.send.accepted',{taskID:id})
  const previous = runtime.turns.get(id)
  const waiting=previous?.stopping ? {stopped:false} : null
  if (waiting) (previous.waiting??=[]).push(waiting)
  if (previous?.clearing) {
    runtime.store.write(tx => tx.update('board_tasks', id, { pendingSubmittedPrompt: args.message }))
    await previous.finished
  }
  if (runtime.classifying && runtime.store.get('standalone_chats', id)) await runtime.classifying
  const continued=Promise.withResolvers()
  continued.waited=!!previous
  const running=locked(runtime, 'conversation-turn', [uuid(args.taskID)], async () => {
    if(waiting?.stopped) fail('turn_stopped','The turn was stopped.')
    if (runtime.deleting?.has(id)) fail('task_deleting','The task is being deleted.')
    runtime.log('conversation.send.started',{taskID:id,clientPID:process.pid})
    return dispatchAndDrain(runtime,args,environment,event,undefined,recovery,continued)
  })
  return Promise.race([running,continued.promise])
}

async function dispatchAndDrain(runtime,args,environment,event,saved,recovery,continued) {
  const id=uuid(args.taskID)
  const queue=require('./queue.cjs')
  const result=await dispatch(runtime,args,environment,event,saved,recovery,continued).catch(error=>{
    queue.pause(runtime,id,args.queueID)
    throw error
  })
  if(args.queueID) queue.delivered(runtime,id,args.queueID)
  await queue.drain(runtime,args,environment,dispatch,event)
  return result
}

async function resume(runtime, args, saved) {
  const id=uuid(args.taskID)
  const pending=runtime.resuming??=new Set()
  if(pending.has(id)) return
  pending.add(id)
  return locked(runtime, 'conversation-turn', [id], async () => {
    if (!existsSync(saved.file)) return
    const recovery = saved.manifest.input.recovery
    try {
      await dispatchAndDrain(runtime, args, {}, () => {}, saved, recovery && args.message)
    } catch (error) {
      if (recovery) {
        require('./questions.cjs').pending(runtime, args.taskID, recovery)
        transition(runtime.store, args.taskID, 'Waiting Response')
      }
      throw error
    }
  }).finally(()=>{
    pending.delete(id)
    runtime.streams.emit(id,null)
  })
}

async function dispatch(runtime, args, environment, sender, saved, recovery,continued) {
  const launchGeneration=randomUUID().toUpperCase()
  try {
    return await runDispatch(runtime,args,environment,sender,saved,recovery,continued,launchGeneration)
  } finally {
    const id=uuid(args.taskID)
    const preparing=runtime.turns.get(id)
    if (preparing?.preparing && preparing.generation===launchGeneration) {
      runtime.turns.delete(id)
      preparing.finished.resolve()
      runtime.streams.changed(id)
      const current=runtime.store.get('board_tasks',id)
      if(current) transition(runtime.store,id,'Waiting Response',null,{
        ...(current.title==='Generating title…' && {title:'Untitled task'}),
        ...(!current.hasUnsentDraft && {savedPrompt:args.message,hasUnsentDraft:1,draftEditedAt:seconds()})})
    }
  }
}

async function runDispatch(runtime,args,environment,sender,saved,recovery,continued,launchGeneration) {
  const { store, turns, settings, transcript } = runtime
  const chat = store.get('standalone_chats', uuid(args.taskID))
  let task = record(chat ?? requireTask(store, args.taskID))
  if (!chat && (args.newPage || args.contextPages?.length)) invalid('Pages are available only in standalone chat.')
  if (chat && runtime.retryPage && !chat.parallelOfChatID && !chat.authoredPluginID) fail('operation_failed','The previous chat page decision is still pending.')
  if (chat) task.chat = true
  // The chat's provider can change while a turn runs, so a reattached turn keeps its own.
  // So does the turn that answers a question its provider asked before the change.
  const pinned = saved?.manifest.provider ?? args.recoveredQuestion?.provider
  if (pinned) task.conversationProvider = pinned
  const { id, conversationProvider: provider } = task
  if (turns.has(id)) fail('invalid_transition', 'This task cannot start another turn.')
  if (args.mode!=null && !['default','plan'].includes(args.mode)) invalid('Valid modes: default, plan.')
  if (args.model!=null && !/^[a-zA-Z0-9_./:-]+$/.test(args.model)) invalid('Model ID must contain only letters, digits, underscores, dots, slashes, colons and hyphens.')
  if (!args.message?.trim() && !args.images?.length) invalid('A message or image is required.')
  const reopening=!chat&&task.status==='Done'
  if (reopening) {
    turns.set(id, { preparing: true })
    try {
      task = await require('./worktrees.cjs').reopen(runtime, task)
      const prior = task.hasUnsentDraft && task.savedPrompt !== args.message ? task.savedPrompt : null
      task = transition(store, id, 'Waiting Response', null, {
        savedPrompt: [args.message, prior].filter(Boolean).join('\n\n'), draftImageDataURLsData: blob(args.images ?? []),
        hasUnsentDraft: 1, draftEditedAt: seconds()
      })
    } finally { turns.delete(id) }
  }
  if (!chat && task.contextFolders.length && (task.repositoryWorktrees.length || reopening)) {
    const available = new Set((await Promise.all(task.contextFolders.map(async path =>
      (await require('node:fs/promises').stat(path).catch(()=>null))?.isDirectory() ? path : null))).filter(Boolean))
    task.workspaceRoots = task.workspaceRoots.filter(path=>!task.contextFolders.includes(path) || available.has(path))
    task.contextFolders = [...available]
  }
  let fallback = task.repositoryWorktrees.length || task.contextFolders.length ? undefined : chat ? process.cwd() : runtime.settings.parent()
  if(fallback && !chat && provider==='claude' && task.claudeSessionID)
    fallback=await sessionFolder(runtime,id,task.claudeSessionID,fallback)
  const needsTree=task.repositoryWorktrees.some(tree=>tree.isPending)
  const titleAfterSession=!saved && !chat && !needsTree && task.title==='Untitled task' && provider==='codex' && args.message?.trim()
  if (!saved && !chat && (!titleAfterSession && task.title === 'Untitled task' || needsTree)) {
    const preparing = { preparing:true }
    const reserve = args.composerSubmission && args.message?.trim() && task.title==='Untitled task' && provider!=='opencode'
    turns.set(id, preparing)
    try {
      if (reserve) {
        const draft=args.composerSubmission
        const row=requireTask(store,id)
        const current=draft.draftRevision!=null ? row.draftEditedAt===draft.draftRevision :
          !row.hasUnsentDraft || row.savedPrompt?.trim()===(draft.text??args.message).trim()
        Object.assign(preparing,{provider,generation:launchGeneration,finished:Promise.withResolvers(),
          interrupt:async()=>{ preparing.interrupted=true; preparing.titleTurn?.cancel?.() }})
        task=transition(store,id,'In Progress',null,{title:'Generating title…',pendingSubmittedPrompt:args.message,
          ...(current && {savedPrompt:args.message,hasUnsentDraft:0,draftEditedAt:null})})
        runtime.streams.changed(id,true)
      }
      task = await require('./title.cjs').title(runtime, task, args.message, args, environment,false,!!reserve)
      if (!preparing.interrupted) task = await require('./worktrees.cjs').prepare(runtime, task)
      if (preparing.interrupted) fail('turn_stopped','The turn was stopped.')
    } finally {
      if (!reserve) turns.delete(id)
    }
  }
  const config = configuration(runtime.profile, task, args, environment, saved, fallback)
  if(titleAfterSession) config.nameTask=async()=>{
    const current=record(requireTask(store,id))
    if(current.title==='Generating title…')
      await require('./title.cjs').title(runtime,current,args.message,args,environment,false,true)
  }
  config.log = runtime.log.bind(runtime)
  config.resumeAfterWait = continued?.waited
  config.rateEvent = info => {
    require('./usage.cjs').rateEvent(runtime, info)
    config.didReportRate = true
  }
  if (task.authoredPluginID) require("./editor-context.cjs").configure(runtime, task, config)
  if (!chat && !saved && task.repositoryWorktrees.every(tree=>tree.worktreePath)) {
    await require('./skills.cjs').configure(runtime,task,args,config)
    await require('./rules.cjs').configure(runtime,task,config)
    await require('./mcp.cjs').configure(runtime,task,config)
  }
  const goal = transcript.state(id).goal
  const objective = !chat && provider==='claude' && !recovery && args.message?.match(/^\/goal\s+([\s\S]+)$/)?.[1].trim()
  const nativeGoal = objective && objective!=='clear'
  if (nativeGoal && [...objective].length>4000) invalid('A goal must contain 1 to 4,000 characters.')
  if (nativeGoal && goal?.status==='paused' && goal.objective===objective) config.session=task.claudeSessionID
  if(args.automaticContinue) config.session=task[sessions[provider]]
  config.activeGoal=goal?.status==='active'
  if (goal?.status === 'active' && task[sessions[provider]] === goal.threadId) config.session = goal.threadId
  const run = { codex, claude: require('./claude.cjs').claude, opencode: require('./open-turn.cjs').run }[provider]
  if (!run) fail('operation_failed', 'Provider unavailable: ' + provider)
  function event(type, payload) {
    sender(type, payload)
    runtime.streams.emit(id, type, payload)
  }
  const row = chat ?? requireTask(store, id)
  let lastTimestamp=Date.now()-1
  const timestamp=()=>new Date(lastTimestamp=Math.max(Date.now(),lastTimestamp+1)).toISOString()
  const turn = {
    event, timestamp,
    limitSnapshot:()=>require('./usage.cjs').report(runtime).providers.find(p=>p.provider===provider)?.snapshot,
    finished: Promise.withResolvers(), id: saved?.manifest.turnID, chat: !!chat, generation: launchGeneration,
    ask(params) { return require('./questions.cjs').ask(runtime, id, turn, event, params, args.answers) },
    diff(value) {
      if (this.items[0]?.internal) return
      this.latestDiff = { unifiedDiff: value, turnID: this.historyID }
      event('diff', { diff: value })
    },
    // Keep one small preview for the window while another process still
    // holds the turn lock after a crash. The provider journal owns replay.
    preview(text, complete=false) {
      if (!transcript.db.isOpen || !text || !this.threadID || this.items[0]?.internal || !this.items[0]?.text) return
      if(!complete && this.previewText) return
      this.previewText=text.slice(0,8192)
      const state=transcript.state(id)
      state.pendingPreview=[
        {role:'user',id:this.items[0].id,provider,text:this.items[0].text.slice(0,8192),turnID:this.historyID},
        {role:'assistant',id:'preview-'+this.generation,provider,text:this.previewText,turnID:this.historyID}
      ]
      transcript.save(id,state)
    },
    delta(text) { this.preview(text); event('text_delta', { text }) },
    provider, model: args.model || selectedModel(settings, provider, row), mode: args.mode ?? 'default', effort: task.conversationEffort,
    items: [{ role: 'user', automaticSender:args.automaticFix||args.automaticContinue?'Automatic message from Playhouse':undefined, asyncQuestionItemID:args.asyncQuestionItemID, createdAt:timestamp(), text: args.message, imageDataURLs: args.images, id: saved?.manifest.input.messageID ?? randomUUID(), provider }],
    session(value) {
      this.threadID = value
      if (nativeGoal) {
        this.goal=true
        const state=transcript.state(id)
        state.goal={objective,threadId:value,status:'active'}
        transcript.save(id,state)
      }
      if(provider==='claude' && !chat && !config.roots.length) {
        const state=transcript.state(id)
        state.claudeFolder={sessionID:value,cwd:config.cwd}
        transcript.save(id,state)
      }
      runtime.streams.interrupted.delete(value)
      event('started', { threadID:value, taskStatus:'In Progress', provider, model:this.model })
      runtime.streams.changed(id)
      store.write(tx => tx.update(chat ? 'standalone_chats' : 'board_tasks', id, { [sessions[provider]]: value }))
    },
    get historyID() {
      return this.localTurn?.prompt === this.items[0] && this.localTurn?.source === this.id
        ? this.localTurn.id : this.id
    },
    identifyPrompt() {
      const prompt = this.items[0]
      // A resumed server may recycle IDs. Keep the protocol ID for steering
      // and interrupts, and reserve the transcript ID before the first page.
      if (this.localTurn?.prompt !== prompt || this.localTurn.source !== this.id) {
        const reused = transcript.db.prepare('SELECT 1 FROM conversation_turns WHERE task_id=? AND id=?').get(id,this.id)
        this.localTurn = {prompt, source:this.id, id:reused ? randomUUID() : this.id}
      }
      const key = this.historyID + '-user'
      if (prompt.id === key || transcript.db.prepare('SELECT 1 FROM conversation_messages WHERE task_id=? AND id=?').get(id,key)) return
      const previous = prompt.id
      prompt.id = key
      // A tool can arrive before turn/start returns its ID. Move the tool
      // with the prompt so live and stored groups use the same anchor.
      for (const item of this.items) {
        if (item.role || item.afterMessageID !== previous) continue
        item.afterMessageID = key
        event('activity', {activity:{...item,turnID:this.historyID}})
      }
    },
    assistant(text, phase, itemID,questions) {
      if (!chat && typeof text === 'string') {
        const command = config.instructions.split('\n').find(line => line.includes(' task outcome ') && line.includes(id))
        if (command) {
          for (const value of ['waiting-response','completed','blocked']) {
            const echo = '`'+command.trim().replace('<completed|waiting-response|blocked>',value)+'`'
            if (text.endsWith(echo)) text = text.slice(0,-echo.length).trimEnd()
          }
        }
      }
      if (!chat && phase !== 'commentary') {
        const outcome = /(?:🛠️?\s*|\n|^)playhouse-cli task outcome ([a-f\d-]{36}) (completed|waiting-response)\s*$/i.exec(text)
        if (outcome) {
          text = text.slice(0,outcome.index).trimEnd()
          if (!this.status && outcome[1].toUpperCase() === id) {
            try { require('./lifecycle.cjs').outcome(runtime,{ taskID:id,outcome:outcome[2] }) }
            catch (error) { if (error.code !== 'invalid_transition') throw error }
          }
        }
      }
      const item = { role: 'assistant',createdAt:timestamp(), text, phase, modelID: this.model, id: itemID || randomUUID(), provider }
      if (this.items.some(previous => previous.id === item.id) ||
        transcript.db.prepare('SELECT 1 FROM conversation_messages WHERE task_id=? AND id=?').get(id, item.id)) item.id = randomUUID()
      if(questions?.length) {
        item.itemID=item.id
        item.asyncQuestions=questions.map(({title,options})=>({title,...(options&&{options})}))
      }
      this.items.push(item)
      this.preview(text,true)
      this.checkpoint?.()
      runtime.streams.changed(id)
      event(questions?.length || phase !== 'final_answer' ? 'assistant_progress' : 'assistant_final', { ...item, itemID:item.id })
    },
    activity(item) {
      const child = item.type==='subAgentActivity'
      if (child) item.id=item.agentThreadId
      const privateTool = /^(mcp|dynamicToolCall)/i.test(item.type)
      const input = privateTool ? undefined : item.input?.command ?? item.command ?? JSON.stringify(item.input)
      const command = item.input?.command ?? item.command
      const title = privateTool ? item.tool??item.type : command ? 'Running '+command : item.input?.file_path ?? item.type
      const previous = this.items.find(entry => !entry.role && entry.id === item.id)
      const activity = previous ?? { afterMessageID:this.items.findLast(entry=>entry.role)?.id, id:item.id || randomUUID() }
      Object.assign(activity, { input, status:item.status ?? 'completed', text:item.aggregatedOutput ?? input ?? '',
        durationMs:item.durationMs ?? (previous?.started ? Math.max(1,Date.now()-previous.started) : undefined),
        kind:item.type, title, summary:privateTool ? title : item.input?.description ?? (item.cwd ? 'in '+item.cwd : title),
        output:item.aggregatedOutput,detail:item.aggregatedOutput ?? '' })
      if (item.type==='commandExecution' || item.type==='Bash') activity.tool='Bash'
      activity.startedAt ??= new Date().toISOString()
      if (child) {
        activity.childThreadID = item.agentThreadId
        activity.status = ['started','interacted'].includes(item.kind) ? 'inProgress' : item.kind
        activity.agentPath = item.agentPath ?? activity.agentPath
        activity.model = item.model ?? activity.model
        activity.reasoningEffort = item.reasoningEffort ?? activity.reasoningEffort
        const label=(activity.agentPath?.split('/').at(-1) || 'Subagent').replaceAll('_',' ')
        activity.title=label[0].toUpperCase()+label.slice(1)
        activity.detail=[activity.agentPath,activity.model,activity.reasoningEffort].filter(Boolean).join(' · ')
      }
      if (provider==='claude' && ['Agent','Task'].includes(item.type)) {
        activity.childThreadID=item.id
        const type=item.input?.subagent_type || 'general-purpose'
        const label=type.replace(/[-_]/g,' ')
        activity.title=label[0].toUpperCase()+label.slice(1)
        activity.detail=[type,item.input?.description].filter(Boolean).join('\n')
      }
      if (item.type==='collabAgentToolCall') {
        activity.title = 'Task delegated to subagent'
        activity.detail = [item.prompt,...Object.values(item.agentsStates??{}).map(a=>a.message)].filter(Boolean).join('\n')
      }
      if (item.type==='contextCompaction') Object.assign(activity,{
        isContextCompaction:true, startedAt:activity.startedAt??new Date().toISOString(),
        title:'Compacting context',detail:'',text:''
      })
      if(this.provider==='claude') activity.tool=item.type
      if (privateTool) {
        delete activity.input
        delete activity.output
        activity.text = ''
        activity.toolKind = item.type==='dynamicToolCall'?'dynamic':'mcp'
        activity.server=item.server
        activity.tool=item.tool??item.type
        const count=(item.result?.content??item.contentItems)?.length
        activity.title=(activity.toolKind==='mcp'?'MCP':'Tool')+' · '+activity.tool
        const result=item.status==='failed' || item.success===false ? 'Tool call failed' :
          count ? 'Returned '+count+' result item'+(count===1?'':'s') : ''
        activity.detail=[item.server,result].filter(Boolean).join('\n')
      }
      if (!previous) {
        Object.defineProperty(activity,'started',{ value:Date.now() })
        this.items.push(activity)
      }
      this.activityChanged(activity)
    },
    activityChanged(activity) {
      if(activity.isContextCompaction) {
        if (activity.status!=='inProgress') activity.completedAt=timestamp()
        const state=transcript.state(id)
        if(activity.status==='inProgress') state.pendingCompaction=activity
        else {
          delete state.pendingCompaction
          require('./compaction.cjs').recordEvent(state,activity,this.historyID)
        }
        transcript.save(id,state)
      }
      runtime.streams.changed(id)
      event('activity',{ activity:{ ...activity, turnID:this.historyID } })
    }
  }
  function append() {
    require('./compaction.cjs').close(turn)
    require('./tokens.cjs').mark(turn)
    const reply = turn.items.findLast(item => item.role === 'assistant' && item.phase !== 'subagent_report')
    if (reply && turn.usage) reply.turnTokenUsage = turn.usage
    turn.id = turn.historyID
    transcript.append(id, turn)
    require("./compaction.cjs").save(runtime,id,turn)
    require('./tokens.cjs').save(runtime,id,turn)
  }
  const catalog = require('./models.cjs').catalogKey(provider)
  const efforts = settings.read([catalog])[catalog]?.find(item => item.id === turn.model)?.supportedEfforts
  // The effort may have been chosen for another provider than the one answering its question.
  if ((provider==='opencode' || args.recoveredQuestion?.provider) && efforts?.length && !efforts.includes(turn.effort)) turn.effort=efforts.at(-1)
  if (!saved && efforts?.length && !efforts.includes(turn.effort)) invalid("Effort '" + turn.effort + "' is not supported by model '" + turn.model + "'.")
  if(row.scheduleKindRawValue==='recurring') fail('invalid_transition','Run the schedule instead of the template.')
  const submission = { pendingSubmittedPrompt: chat ? null : args.message ?? null,...(!chat&&{limitContinueAt:null}),...(row.scheduleKindRawValue==='once'?require('./schedules.cjs').reset:{}) }
  const submitted = args.composerSubmission
  // A reattached turn saved its model when it was sent; a later choice stays.
  if (!saved && args.model || decode(row.conversationModelIDsData,{})[provider] === '') submission.conversationModelIDsData = blob({ ...decode(row.conversationModelIDsData, {}), [provider]: turn.model })
  const matches = submitted?.draftRevision != null ? row.draftEditedAt === submitted.draftRevision :
    (row.savedPrompt ?? '').trim() === (submitted?.text ?? args.message)?.trim() &&
    JSON.stringify(task.draftImageDataURLs ?? []) === JSON.stringify(args.images ?? [])
  if (!saved && (submitted || chat) && matches) {
    Object.assign(submission, { savedPrompt: chat ? null : args.message, hasUnsentDraft: 0, draftEditedAt: null, draftImageDataURLsData: null })
  }
  if (!args.automaticContinue && !args.fromSuggestion && !saved && !chat && !submitted && (matches || !row.hasUnsentDraft) && !args.recoveredQuestion) {
    Object.assign(submission,{savedPrompt:args.message,hasUnsentDraft:0,draftEditedAt:null,draftImageDataURLsData:null})
  }
  if(!chat && !saved && !args.automaticFix && row.pullRequestAutopilotFixAttempts)
    Object.assign(submission,require('./pr-fix.cjs').reset)
  if(titleAfterSession && requireTask(store,id).title==='Untitled task') submission.title='Generating title…'
  if(saved&&row.statusRawValue==='In Progress') {
    for(const key of ['progressLabel','progressDetail','progressTypeRawValue']) submission[key]=row[key]
  }
  const preparing=turns.get(id)
  if (preparing?.interrupted) fail('turn_stopped','The turn was stopped.')
  transition(store, id, 'In Progress', null, submission)
  const suggestions=require('./suggestions.cjs')
  const generation=suggestions.reset(runtime,id)
  config.suggest=settings.get().promptSuggestions&&!recovery&&provider!=='opencode'&&!chat?.authoredPluginID&&!chat?.parallelOfChatID
  turns.set(id, turn)
  preparing?.finished?.resolve()
  runtime.streams.emit(id, 'watching', { taskID: id })
  if (!saved) event('turn_starting', { taskID:id, taskStatus:'In Progress', provider })
  runtime.streams.changed(id, true)
  try {
    if (!saved && config.roots.length) await Promise.all(config.roots.map(async path=>{
      const info = await require('node:fs/promises').stat(path).catch(()=>null)
      if (!info?.isDirectory()) fail('operation_failed','The workspace folder is unavailable.')
    }))
    const prior = !config.session && transcript.hasHistory(id) ? transcript.history(id, { deferImages: true }) : null
    const history = prior?.messages ?? []
    const outline = history.length && task.conversationContextMode === 'optimized' ?
      require('./positions.cjs').positions(transcript, id, {}, true, prior) : null
    if (outline) turn.items[0].freshSession = true
    if (provider==='opencode') {
      config.handoff=()=>context(task,transcript.history(id,{deferImages:true}).messages,args.message)
      config.autoCompact=settings.get().autoCompaction
    }
    const expanded=await require('./mentions.cjs').expand(runtime,args)
    turn.items[0].text=expanded.text
    expanded.remember?.()
    config.args = { ...args, message: recovery ?? context(task, history, expanded.text, outline) }
    if (nativeGoal) {
      if (!config.session) config.instructions+='\n'+context(task,history,'',outline)
      config.args.message=args.message
    }
    const standalone = chat && !task.authoredPluginID
    if(standalone&&saved) {
      const pages=require('./chat.cjs').pages(runtime)
      turn.originalPage=pages.active(id)
      turn.newPage=!!pages.db.prepare('SELECT 1 FROM chat_user_new_page WHERE chat_id=? AND page_id=?').get(id,turn.originalPage?.id??null)
    }
    if(standalone) {
      const filing=require('./chat-recovery.cjs')
      if(saved) {
        filing.restore(runtime,id,turn)
        const originalID=saved.manifest.input.originalChatTurn
        if(originalID) {
          const items=transcript.db.prepare('SELECT payload FROM conversation_messages WHERE task_id=? AND turn_id=? ORDER BY seq')
            .all(id,originalID).map(row=>JSON.parse(row.payload))
          if(!items.length) fail('operation_failed','Original chat turn unavailable.')
          turn.original={id:originalID,provider,items,reattached:true}
          turn.items[0].internal=true
        }
      }
      else {
        require('./chat.cjs').prepare(runtime,task,{...args,message:expanded.text},config,turn)
        filing.begin(runtime,id,turn)
      }
    }
    turn.backgroundJobs=saved?.manifest.backgroundJobs
    if (saved?.manifest.privatePrompt) {
      turn.items[0].text=saved.manifest.privatePrompt
      turn.items[0].internal=true
    }
    turn.suggest = () => suggestions.schedule(runtime,task,args,environment,turn,generation)
    turn.queued = () => transcript.state(id).queuedMessages?.some(entry=>entry.state==='queued'&&entry.id!==args.queueID)
    turn.takeQueued = () => {
      append()
      const state=transcript.state(id)
      const entry=state.queuedMessages.find(item=>item.state==='queued')
      state.queuedMessages=state.queuedMessages.filter(item=>item!==entry)
      delete state.promptSuggestion
      transcript.save(id,state)
      turn.items=[{role:'user',text:entry.text,id:entry.id,imageDataURLs:entry.imageDataURLs,provider}]
      event('queued_message_started',{itemID:entry.id,message:entry.text,imageDataURLs:entry.imageDataURLs})
      return {message:entry.text,images:entry.imageDataURLs}
    }
    turn.nextPrivate = text => {
      append()
      turn.original ??= {...turn}
      turn.mode = 'default'
      turn.items = [{role:'user',internal:true,automaticSender:"Automatic message from Playhouse",text,id:randomUUID(),provider}]
    }
    function recover(status) {
      if (standalone && !turn.page && !saved && status === 'completed') {
        append()
        turn.original = { ...turn }
        turn.mode = 'default'
        turn.items = [{ role:'user', internal:true, automaticSender:'Automatic message from Playhouse', id:randomUUID(), provider,
          text:'Playhouse internal outcome nudge: Your previous reply missed chat page close-turn '+id+'. Classify the previous turn using that command, then reply briefly. This is the only reminder for that reply.' }]
        return true
      }
      if (saved && status === 'completed') turn.status ??= 'Waiting Response'
      if (turn.question) turn.status ??= 'In Progress'
      if(turn.items.some(item=>item.asyncQuestions || item.asyncQuestionItemID)) turn.status ??= 'Waiting Response'
      if (chat || turn.status || status !== 'completed' || turn.queued()) return false
      append()
      turn.original??={...turn}
      turn.mode = 'default'
      turn.items = [{ role: 'user', internal: true, automaticSender: "Automatic message from Playhouse", text: reminder, id: randomUUID(), provider }]
      return true
    }
    if (provider === 'codex' && !recovery) config.recover = recover
    if(provider==='codex'&&!chat&&!recovery&&continued) config.continueTurn=next=>{
      append()
      const page=transcript.history(id,{deferImages:true})
      continued.resolve({...page,task:record(requireTask(store,id)),threadID:turn.threadID,turnID:turn.id,status:'completed'})
      Object.assign(turn,{id:next,items:[],generation:randomUUID(),status:undefined,reason:undefined,usage:undefined,latestDiff:undefined})
      transition(store,id,'In Progress')
      runtime.streams.changed(id,true)
    }
    if (saved) config.session = saved.manifest.session
    const { message, images, mode } = args
    // The chat's model can change before a reattach, so its turn records the one it runs.
    const model = chat ? turn.model : args.model
    config.run = { taskID: id, provider, profile: runtime.profile, input: { message, images, mode, model, messageID:turn.items[0].id, queueID:args.queueID, asyncQuestionItemID:args.asyncQuestionItemID, recovery: args.recoveredQuestion },
      started: pid => {
        turn.agentPID=pid
        turn.directories=config.roots
        runtime.log(provider + '.turn.started', { taskID: id, [provider + 'PID']: pid })
      },
      turn, session: config.session, saved, ids: saved?.manifest.ids ?? {
        init: 'playhouse-1', session: randomUUID(), turn: randomUUID()
      } }
    config.reconcile = transcript.state(id).reconcileAfterRecovery === true && !recovery
    if (saved?.manifest.replies) turn.items.push(...saved.manifest.replies)
    const pendingCompaction=saved && transcript.state(id).pendingCompaction
    if (pendingCompaction) {
      // Older run files omitted the prompt ID. Fall back to transcript order for a missing anchor.
      if (!turn.items.some(item=>item.id===pendingCompaction.afterMessageID)) delete pendingCompaction.afterMessageID
      turn.items.push(pendingCompaction)
    }
    if(!saved&&!chat&&!recovery) await require('./compaction.cjs').prepare(runtime,id,args,turn,config)
    if (saved?.dead) throw Error('Provider disconnected during restart.')
    let status
    try {
      status=await run(turn,config)
    } catch(error) {
      const missingThreadID=config.session
      if(!missingThreadID || saved || recovery || turn.threadID || turn.interrupted || turn.stopping ||
          !(provider==='codex' && error.missingThread || provider==='claude' && /^No conversation found with session ID/.test(error.message))) throw error
      const messages=standalone && turn.originalPage ?
        require('./chat.cjs').pages(runtime).read(turn.originalPage.id).messages.map(item=>({...item,provider})) :
        transcript.history(id,{deferImages:true}).messages
      config.session=undefined
      config.run.session=undefined
      if (nativeGoal) config.instructions+='\n'+context(task,messages,'')
      else config.args={...config.args,message:context(task,messages,expanded.text)}
      turn.id=undefined
      status=await run(turn,config)
      runtime.log('conversation.thread.replaced_missing',{taskID:id,provider,missingThreadID,threadID:turn.threadID})
    }
    if (status === 'interrupted' && (turn.stopping || turn.interrupted)) {
      turn.interrupted = true
      fail('turn_stopped','The turn was stopped.')
    }
    if (status === 'interrupted') fail('operation_failed','The provider turn was interrupted.')
    if (recovery || config.reconcile) {
      const state = transcript.state(id)
      state.reconcileAfterRecovery = !!recovery
      transcript.save(id, state)
      config.reconcile = false
    }
    if (nativeGoal && status==='completed') {
      const check=await require('./goals.cjs').goalCheck(config,turn.threadID,objective)
      const state=transcript.state(id)
      if (state.goal?.threadId===turn.threadID) {
        Object.assign(state.goal,check)
        transcript.save(id,state)
      }
      turn.status ??= 'Waiting Response'
    }
    if (recovery) turn.status ??= 'Waiting Response'
    if (provider !== 'codex' && recover(status)) {
      try {
        const message=turn.items[0].text
        const nudge=standalone && provider==='claude'?{...config.run,
          ids:{init:'playhouse-1',session:turn.threadID,turn:randomUUID()},session:turn.threadID,
          input:{message,originalChatTurn:turn.original.id}}:undefined
        await run(turn, { ...config, run:nudge, session: turn.threadID, args: {message} })
      } catch (error) {
        if (turn.interrupted) throw error
        turn.privateFailure=true
      }
    }
    if (config.didReportRate) require('./usage.cjs').refresh(runtime, provider, args, environment).catch(() => {})
    if (!turn.privateFailure) append()
    turn.saved = true
    if (standalone) require('./chat.cjs').settle(runtime,task,turn,config)
    if (chat) turn.status ??= 'Waiting Response'
    runtime.log(provider + '.turn.ended', { taskID: id, threadID: turn.threadID, turnStatus: status })
    if (!chat && turn.status === 'Review') {
      const prs = require('./pull-requests.cjs')
      try { await prs.sync(runtime,record(requireTask(store,id)),environment,args) }
      catch (error) {
        turn.status = 'Blocked'
        turn.reason = prs.syncError + ' ' + error.message
      }
    }
    const current = await store.serializeWrite(id, () =>
      transition(store, id, turn.status ?? 'Blocked', turn.status ? turn.reason :
        turn.privateFailure ? "Playhouse couldn't run the private turn to request a stopping outcome." : 'Playhouse sent one reminder, but the one recovery prompt went unanswered.'))
    if(config.suggest&&status==='completed') suggestions.schedule(runtime,task,args,environment,turn.original??turn,generation)
    const historyPage = transcript.history(id,{limit:args.historyLimit,deferImages:!!args.deferImages,
      deferToolCalls:args.deferToolCalls,presentation:args.__guiRuntime,visibleTurn:turn.original?.id})
    if (historyPage.messages.at(-1)?.internal) historyPage.messages.pop()
    runtime.log('conversation.history.read',{taskID:id,source:args.historyLimit?'stored-page':'stored',
      messageLimit:args.historyLimit,returnedMessageCount:historyPage.messages.length,
      earlierMessageCount:historyPage.earlierMessageCount??0,deferredImageMessageCount:historyPage.messages.filter(m=>m.imagesDeferred).length,
      hydratedImageMessageCount:historyPage.messages.filter(m=>m.imageDataURLs?.length).length})
    event('completed', { history: historyPage })
    return { ...historyPage, task: current, threadID: turn.threadID, turnID: turn.id, status }
  } catch (error) {
    if (turn.interrupted || error.code === 'turn_stopped') {
      if (turn.beforeSubmission) {
        const current=chat?store.get('standalone_chats',id):requireTask(store,id)
        const restore=submitted && !current.hasUnsentDraft ? {
          savedPrompt:submitted.text,draftImageDataURLsData:blob(args.images??[]),hasUnsentDraft:1,draftEditedAt:seconds()
        } : {}
        transition(store,id,row.statusRawValue,null,restore)
        fail('turn_stopped','The turn was stopped.')
      }
      if (!turn.saved && turn.threadID) {
        if (!turn.goalControl) runtime.streams.interrupted.add(turn.threadID)
        turn.id ??= randomUUID()
        append()
      }
      transition(store,id,'Waiting Response')
      fail('turn_stopped','The turn was stopped.')
    }
    if (turn.providerFailure) {
      let reason=turn.providerFailure.startsWith('Claude Code exited with status') ?
        'Claude Code stopped unexpectedly. '+turn.providerFailure : turn.providerFailure
      const update={}
      if (turn.continueAt && !chat) {
        update.limitContinueAt=seconds(turn.continueAt)
        reason=require('./limits.cjs').status(turn.continueAt)
      }
      if (!turn.saved) append()
      transition(store,id,'Blocked',reason,update)
      if(turn.continueAt&&!chat) require('./schedules.cjs').agent(runtime,'usage.limit')
      throw error
    }
    if (saved && !recovery && !turn.saved && !turn.question) {
      runtime.log('conversation.resume.failed',{taskID:id,code:error.code??error.name,location:error.stack?.match(/[\w-]+\.cjs:\d+:\d+/)?.[0]})
      turn.id ??= randomUUID()
      append()
      turn.saved = true
      if(chat && !task.authoredPluginID) require('./chat-recovery.cjs').lost(runtime,id,turn)
      transition(store, id, 'Waiting Response',
        'The agent stopped while Playhouse was restarting. Your conversation is saved; send a follow-up to continue.')
      return
    }
    if (recovery && turn.threadID && !turn.saved) {
      append()
      turn.saved = true
    }
    if (turn.question) {
      if (!saved && !turn.saved && turn.items.length) append()
      transition(store, id, turn.question.isBlocking ? 'Waiting Response' : 'In Progress')
      throw error
    }
    if (!turn.saved && turn.id && (turn.items.some(item=>item.role==='assistant') ||
        (provider==='claude' && turn.threadID && turn.submitted && !turn.items[0]?.internal))) {
      append()
      turn.saved = true
    }
    const restore = !args.queueID && !recovery && !turn.threadID && !(chat ? store.get('standalone_chats', id) : requireTask(store, id))?.hasUnsentDraft
    transition(store, id, 'Blocked', ['The provider sent an empty question response.','The provider turn was interrupted.'].includes(error.message) ? error.message : 'The provider turn failed.', restore ? {
      savedPrompt: args.message, draftImageDataURLsData: blob(args.images ?? []), hasUnsentDraft: 1, draftEditedAt: seconds()
    } : {})
    throw error
  } finally {
    if(turn.previewText && transcript.db.isOpen && !runtime.exiting) {
      const state=transcript.state(id)
      if(state.pendingPreview) { delete state.pendingPreview; transcript.save(id,state) }
    }
    turns.delete(id)
    if (chat && transcript.db.isOpen && !runtime.exiting) {
      const chosen=store.get('standalone_chats',id)?.conversationProviderRawValue
      if(chosen && chosen!==provider) recordSwitch(transcript,id,chosen,transcript.history(id,{limit:1,deferImages:true}))
    }
    turn.finished.resolve()
    if(turn.review) await turn.review
    runtime.streams.emit(id, null)
    runtime.streams.changed(id)
  }
}
async function interrupt(runtime,id,turn) {
  if (turn.stopping) return turn.stopping
  if (!turn.finished) return { interrupted:false }
  const { transition } = require('./lifecycle.cjs')
  transition(runtime.store,id,'Waiting Response')
  turn.stopping = (async () => {
    try {
      while (!turn.interrupt && runtime.turns.get(id) === turn) await require('node:timers/promises').setTimeout(15)
      if (!turn.interrupt) return { interrupted:!!turn.interrupted }
      await turn.interrupt()
      turn.interrupted = true
      await turn.finished.promise
      runtime.log('conversation.interrupt.finished',{ taskID:id,interrupted:true })
      return { interrupted:true }
    } catch (error) {
      turn.stopping = undefined
      if (runtime.turns.get(id) === turn) transition(runtime.store,id,'In Progress')
      throw error
    }
  })()
  return turn.stopping
}
async function sessionFolder(runtime,id,sessionID,fallback,folder) {
  const saved=runtime.transcript.state(id).claudeFolder
  const path=folder??(saved?.sessionID===sessionID?saved.cwd:null)
  if(path && require('node:path').isAbsolute(path) &&
    await require('node:fs/promises').stat(path).then(stat=>stat.isDirectory(),()=>false)) return path
  return fallback
}

module.exports = { sessionFolder, send, resume, configuration, interrupt }

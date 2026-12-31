const { dependenciesFor, deleteRow } = require('./dependencies.cjs')
const { Transcript } = require('./transcript.cjs')
const { positions } = require('./positions.cjs')
const { select } = require('./selection.cjs')
const { organize } = require('./groups.cjs')
const { EventEmitter } = require('node:events')
const { Store, seconds, blob, decode } = require('./store.cjs')
const { fail, invalid, uuid } = require('./errors.cjs')
const { taskList, record, createTask, requireTask, todo, statuses } = require('./tasks.cjs')
const { scheduleChanges, reset } = require('./schedules.cjs')
const { Settings } = require('./settings.cjs')
const { pending, directory, suggest } = require('./repositories.cjs')

const progressTypes = ['planning', 'searching', 'building', 'running', 'testing', 'reviewing', 'writing', 'committing']

function progress(command, args, row) {
  if (command.endsWith('.clear')) return { progressTypeRawValue: null, progressLabel: null, progressDetail: null }
  const type = command.endsWith('.publish') ? args.type : null
  if (type !== null && !progressTypes.includes(type)) invalid("Unknown progress type '" + type + "'. Valid types: " + progressTypes.join(', ') + '.')
  const label = type ? type[0].toUpperCase() + type.slice(1) : args.label?.trim()
  const detail = args.detail?.trim()
  if (!label || [...label].length > 60) invalid('Progress labels must contain 1 to 60 characters.')
  if (detail && [...detail].length > 200) invalid('Progress details must be 200 characters or fewer.')
  if (row.statusRawValue === 'Done') return {}
  if (row.statusRawValue !== 'In Progress') fail('invalid_transition', 'Progress reports can only be published while a task is In Progress.')
  return { progressTypeRawValue: type, progressLabel: label, progressDetail: detail || null }
}

function draft(command, args, row) {
  const isDraft = command === 'task.draft.save'
  const { prompt, submitted, status } = args
  if (typeof prompt !== 'string') invalid('Missing required argument: prompt.')
  if (status && !statuses.includes(status)) invalid("Unknown task status '" + status + "'.")
  if (status && !['Backlog', 'In Progress'].includes(status)) invalid('Saving a task prompt can only place it in Backlog or Progress.')
  if (submitted && (status !== 'In Progress' || !prompt.trim())) invalid('A submitted prompt must contain text and enter In Progress.')
  if (submitted && row.scheduleKindRawValue === 'recurring') fail('invalid_transition', 'This task is a recurring schedule. Run it from Scheduled Tasks, or remove its schedule first.')
  const images = args.images ?? (isDraft ? [] : decode(row.draftImageDataURLsData))
  if (!Array.isArray(images) || images.length > 8 || images.some(data => !/^data:image\/(png|jpeg);base64,[A-Za-z0-9+/]+=*$/.test(data) || Buffer.byteLength(data.split(',')[1], 'base64') > 10000000)) {
    invalid('Attach up to 8 valid PNG or JPEG images, each smaller than 10 MB.')
  }
  for (const key of ['draftRevision', 'writeRevision']) {
    if (key in args && !Number.isFinite(+args[key])) invalid('Use a numeric draft revision from task get.')
  }
  if (isDraft && args.draftRevision != null && (!row.hasUnsentDraft || +args.draftRevision !== (row.draftEditedAt ?? row.createdAt))) return {}
  const patch = {}
  if (!submitted || !row.hasUnsentDraft || row.savedPrompt?.trim() === prompt.trim()) {
    patch.savedPrompt = prompt.trim() ? prompt : null
    patch.draftImageDataURLsData = blob(images)
    patch.hasUnsentDraft = !submitted && (patch.savedPrompt || images.length) ? 1 : 0
    patch.draftEditedAt = patch.hasUnsentDraft ? Number(args.writeRevision ?? seconds()) : null
  }
  if (!isDraft) {
    patch.pendingSubmittedPrompt = submitted ? prompt : null
    if (status && row.statusRawValue !== 'Done') patch.statusRawValue = status
    if (submitted && row.scheduleKindRawValue === 'once') Object.assign(patch, reset)
  }
  return patch
}

class Runtime {
  constructor(profile) {
    this.profile = profile
    this.identity = require('./application.cjs').identity(profile)
    this.commands = new Set()
    this.turns = new Map()
    this.streams = new (require('./streams.cjs').Streams)(this.turns)
    this.streams.on('runtime', snapshot => this.events.emit('runtime', snapshot))
    this.events = new EventEmitter()
    this.events.setMaxListeners(0)
    this.settings = new Settings(profile, appearance => this.events.emit('change', { settings: true, appearance }))
    this.store = new Store(profile.request.dataDirectory, change => this.events.emit('change', change))
    require('./chat-recovery.cjs').migrate(this.store)
    this.plugins = new (require('./plugins.cjs').Plugins)(this)
    this.monitors = new (require('./monitors.cjs').Monitors)(this)
    this.events.on('change', change => this.monitors.changes(change))
    this.store.statusChanged = (taskID, status) => {
      if (status === 'Review') {
        const follow = () => require('./pr-mode.cjs').schedule(this,taskID,'review')
        const turn = this.turns.get(taskID)
        // The status notification runs inside the store write, before the
        // asynchronous lock close. PR creation requires the turn slot free.
        if (turn?.generation && turn.finished?.promise) turn.review = turn.finished.promise.then(follow)
        else follow()
      }
      const sound = { Review:'Glass', 'Waiting Response':'Ping' }[status]
      if (!sound) return
      if (this.settings.read(['statusSoundsEnabled']).statusSoundsEnabled === false) {
        this.log('task.status_sound.muted', { taskID, sound })
        return
      }
      this.log('task.status_sound.played', { taskID, sound, environmentMuted:process.env.PLAYHOUSE_MUTE_SOUNDS==='1' })
      if (!profile.test && !process.env.PLAYHOUSE_MUTE_SOUNDS && process.platform === 'darwin') {
        require('node:child_process').execFile('/usr/bin/afplay', ['/System/Library/Sounds/' + sound + '.aiff'], () => {})
      }
    }
    this.store.log = this.log.bind(this)
    this.transcript = new Transcript(profile.request.dataDirectory)
    this.transcript.log=this.log.bind(this)
    this.archive = new (require('./archive.cjs').Archive)(this.transcript)
    void require('./worktrees.cjs').sweep(this)
    require('./deferred.cjs').recover(this)
    void require('./abandoned.cjs').sweep(this)
    require('./provider-io.cjs').recover(this)
    require('./codex-server.cjs').recover(this)
    require('./open-server.cjs').recover(this)
    require('./agents.cjs').recover(this)
    if(!profile.test) {
      const schedules=require('./schedules.cjs')
      schedules.agent(this,'startup')
      this.tickTimer=setInterval(()=>this.dispatch({command:'schedule.tick',arguments:{},environment:{}},()=>{})
        .catch(error=>this.log('scheduler.tick.failed',{error:error.message})),60000)
    }
  }

  close() {
    clearInterval(this.tickTimer)
    this.closingSuggestions=true
    for(const entry of this.toolSessions?.values()??[]) entry.close(true)
    this.pages?.db.close()
    this.monitors.close()
    for (const watcher of this.goalWatchers?.values() ?? []) watcher.close()
    require('./codex-server.cjs').closeIdle(this.profile)
    for (const stop of this.commands) stop(); clearInterval(this.idleTimer); this.download?.abort(); for (const turn of this.turns.values()) turn.detach ? turn.detach() : turn.cancel?.(); this.transcript.close(); this.store.close() }

  log(event, fields) {
    const path = require('node:path').join(this.profile.request.dataDirectory, 'Diagnostics.jsonl')
    const data = Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, String(v)]))
    require('node:fs').appendFileSync(path, JSON.stringify({ event, timestamp: new Date().toISOString(), ...data }) + '\n', { mode: 0o600 })
  }

  subscribe(name, event, signal) {
    return new Promise(resolve => {
      this.events.on(name, event)
      signal.addEventListener('abort', () => {
        this.events.off(name, event)
        resolve({})
      }, { once: true })
    })
  }

  async dispatch(request, event, signal) {
    await require('./lifecycle-reset.cjs').prepare(this)
    const { command, arguments: args = {} } = request
    const metadata = { command, requestID:request.id }
    const cli = !args.__guiRuntime && request.id && request.client === 'cli'
    const diagnostic = { command,argumentNames:request.argumentNames,requestID:request.id,taskID:args.taskID }
    if (cli) this.log('cli.command.started',diagnostic)
    if (args.__guiRuntime === true) metadata['argument.__guiRuntime'] = true
    if(args.__pluginEventDepth) metadata['argument.__pluginEventDepth']=args.__pluginEventDepth
    if (request.actionID) metadata.actionID=uuid(request.actionID,'actionID')
    if (args.taskID) metadata['argument.taskID'] = args.taskID
    if (typeof args.prompt === 'string') metadata['argument.prompt.utf8Bytes'] = Buffer.byteLength(args.prompt)
    if (Array.isArray(args.repositories)) args.repositories.forEach((spec, i) => {
      metadata['argument.repositories.' + i + '.repositoryPath'] = spec?.repositoryPath
    })
    if (Array.isArray(args.images)) args.images.slice(0, 8).forEach((value, i) => {
      const match = typeof value === 'string' && /^data:(image\/(?:png|jpeg));base64,/.exec(value)
      if (!match) return
      metadata['argument.images.' + i + '.mime'] = match[1]
      metadata['argument.images.' + i + '.encodedCharacterCount'] = value.length - match[0].length
    })
    this.log('bridge.request.started', metadata)
    const attempt = command === 'task.new' && {attemptID:require('node:crypto').randomUUID()}
    const started = performance.now()
    if (attempt) this.log('ui.new_task.started',attempt)
    try {
      if (args.images != null) {
        if (!Array.isArray(args.images) || args.images.length > 8) invalid('Attach up to 8 images.')
        for (const value of args.images) {
          if (typeof value !== 'string' || value.length > 13333360 ||
              !/^data:image\/(?:png;base64,iVBORw0KGgo|jpeg;base64,\/9j\/)[A-Za-z0-9+/]+=*$/.test(value) ||
              Buffer.byteLength(value.split(',')[1], 'base64') > 10000000) invalid('Invalid PNG or JPEG image.')
        }
      }
      require('./pr-mode.cjs').migrate(this)
      const result = await this.monitors.context.run(request, () => this.execute(request, event, signal))
      if (command === 'task.delete' || command === 'task.move' && args.status === 'Done' || command === 'task.pr.status') {
        require('./submission.cjs').startReady(this,args,request.environment)
      }
      if(['schedule.set','schedule.clear','schedule.resume','schedule.pause','schedule.run-now','task.move','task.delete','monitor.create','monitor.delete','monitor.enable','monitor.disable'].includes(command))
        require('./schedules.cjs').agent(this,command)
      metadata.resultKind = Array.isArray(result) ? 'array' : typeof result
      if (result?.status && typeof result.status === 'string') metadata['result.status'] = result.status
      if (attempt) this.log('ui.new_task.succeeded',{...attempt,taskID:result.id,durationMilliseconds:performance.now()-started})
      if (command === 'settings.set-appearance') this.log('settings.write.succeeded',{setting:'appearance',value:result.appearance})
      this.log('bridge.request.succeeded', {...metadata,durationMilliseconds:performance.now()-started})
      if (cli) this.log('cli.command.succeeded',diagnostic)
      return result
    } catch (error) {
      if (cli) this.log('cli.command.failed',diagnostic)
      if (command === 'conversation.send') this.log('conversation.send.failed',{...diagnostic,storePath:this.store.path,
        phase:(this.store.get('board_tasks',args.taskID)?.conversationProviderRawValue??'provider')+'-turn'})
      if (attempt) this.log('ui.new_task.failed',{...attempt,errorDomain:error.name,errorCode:error.code??'operation_failed',durationMilliseconds:performance.now()-started})
      this.log('bridge.request.failed', { ...metadata,durationMilliseconds:performance.now()-started, code:error.code, errorDescription: error.message.startsWith("Couldn't open the task-store-write lock") ? error.message : error.name })
      throw error
    }
  }

  reconcile(row,bridgeRequestID) {
    if (!row.pendingSubmittedPrompt || row.statusRawValue !== 'In Progress' ||
        this.turns.has(row.id) || this.resuming?.has(row.id) || this.submitting?.has(row.id) ||
        this.transcript.state(row.id).pendingUserInputRequest) return record(row)
    const status = 'Waiting Response'
    const fields = {bridgeRequestID,taskID:row.id,reason:'restore_submitted_draft',previousStatus:row.statusRawValue,status}
    this.log('task.lifecycle_reconcile.started',fields)
    const text = row.pendingSubmittedPrompt
    const other = row.hasUnsentDraft && row.savedPrompt !== text ? row.savedPrompt : null
    const task = require('./lifecycle.cjs').transition(this.store,row.id,status,this.transcript.hasHistory(row.id)
      ? 'The agent stopped while Playhouse was restarting. Your conversation is saved; send a follow-up to continue.'
      : 'Playhouse restarted before this turn could start.',{
      savedPrompt:[text,other].filter(Boolean).join('\n\n'),hasUnsentDraft:1,draftEditedAt:seconds()
    })
    this.log('task.lifecycle_reconcile.succeeded',fields)
    return task
  }

  async execute({ command, arguments: args, environment, actionID, id:bridgeRequestID }, event, signal) {
    if (command==='diagnostics.record') {
      if (!['composer.draft','ui.interaction.started'].includes(args.event)) invalid('Invalid diagnostic event.')
      for (const [key,value] of Object.entries(args.fields??{})) {
        if (!/^[a-zA-Z][a-zA-Z0-9_.-]{0,63}$/.test(key) || ['actionID','timestamp','event'].includes(key) ||
            typeof value!=='string' || value.length>256) invalid('Invalid diagnostic field.')
      }
      this.log(args.event,{...args.fields,...(actionID && {actionID:uuid(actionID)})})
      return {}
    }
    if(command==='plugin.surface.confirm'&&args.questionID) return require('./slash.cjs').answer(args)
    if(command.startsWith('conversation.suggestion')) return require('./suggestions.cjs').dispatch(this,command,args,environment,event)
    if(command==='slash.list'||command==='slash.run') return require('./slash.cjs').dispatch(this,command,args,environment,event,signal)
    const local = require('./application.cjs').lifecycle(this, command, args)
    if (local) return local
    if (command.startsWith('monitor.') && command !== 'monitor.models') return this.monitors.dispatch(command, args)
    if (command === 'schedule.agent') return require('./schedules.cjs').agent(this)
    if (command === 'schedule.run-now') return require('./schedules.cjs').runNow(this,args,environment)
    if (command === 'schedule.tick') {
      const now = args.now ? Date.parse(args.now) : Date.now()
      if (!Number.isFinite(now)) invalid('Invalid tick time.')
      this.monitors.tick(seconds(now))
      const minute=Math.floor(now/60000)
      if(this.timerMinute!==minute) {
        this.timerMinute=minute
        await this.plugins.broadcast('plugin.timer',{},{args,environment})
      }
      await require('./compaction.cjs').idle(this,now,args,environment)
      const runs=require('./schedules.cjs').tick(this,now,args,environment)
      Object.assign(runs,require('./limits.cjs').tick(this,now,args,environment))
      require('./submission.cjs').startReady(this,args,environment)
      if(runs.fired.length||runs.dropped.length||runs.continued.length||runs.skipped.length) require('./schedules.cjs').agent(this,command)
      return runs
    }
    if (command === 'plugin.event') {
      const events=['task.statusChanged','task.done','task.pullRequestMerged','app.focus','plugin.stateChanged','app.launched','agent.finished','plugin.timer']
      if(!events.includes(args.name)) invalid('Expected one of '+events.join(', '))
      if(!args.payload||Array.isArray(args.payload)||typeof args.payload!=='object') invalid('An event payload must be an object.')
      const enabled=!this.plugins.state().disabled.includes('pull-request-mode')
      if(args.name==='plugin.timer') await this.plugins.broadcast(args.name,args.payload,{args,environment})
      else this.monitors.publish(args.name, args.payload)
      if (enabled&&args.name === 'app.focus') {
        const modes = this.plugins.state().state['pull-request-mode'] ?? {}
        for (const [id,value] of Object.entries(modes)) if (['merge','autopilot'].includes(value)) require('./pr-mode.cjs').schedule(this,id,'focus')
      }
      return {name:args.name,delivered:Number(enabled&&['app.focus','task.statusChanged'].includes(args.name))}
    }
    if (command === 'shell.run') return require('./plugin-host.cjs').shell(this, args)
    if (command.startsWith('agent.')) return require('./agents.cjs').dispatch(this,command,args,environment)
    if (command==='mcp.call'&&args.provider==='opencode') fail('unavailable','OpenCode does not support direct MCP calls.')
    if(command==="mcp.call") return require("./mcp-call.cjs").call(this,args,environment)
    if (command==='plugin.delete') for (const job of this.jobs.values()) if (job.data.pluginID===args.pluginID) {
      job.deleted=true
      job.cancel()
    }
    if (command.startsWith('plugin.')) {
      return this.plugins.dispatch(command, args, event, signal,{args,environment})
    }
    if (command.startsWith("update.")) return require("./updates.cjs").dispatch(this, command, args, event)
    const store = this.store
    if (['task.comments.list', 'task.comments.save', 'task.comments.edit'].includes(command)) {
      return require('./comments.cjs').comments(store, command, args)
    }
    if (['conversation.side_chat', 'conversation.side_chat.close', 'conversation.side_chats.list'].includes(command)) {
      return require('./side-chats.cjs').dispatch(this, command, args, environment, event)
    }
    if (command === 'skills.bridge') {
      const chat = store.get('standalone_chats', uuid(args.taskID))
      if (chat?.authoredPluginID) return require('./editor-context.cjs').bridge(this, record(chat))
    }
    if (command==='mcp.status'||command.startsWith('mcp.authenticate')) return require('./mcp-status.cjs').dispatch(this,command,args,environment,event)
    if (command.startsWith('mcp.')) return require('./allocation.cjs').locked(this,'gallery',['mcp'],()=>require('./mcp.cjs').dispatch(this,command,args,environment))
    if (command.startsWith('rules.')) return require('./allocation.cjs').locked(this,'gallery',['rules'],()=>require('./rules.cjs').dispatch(this,command,args))
    if (command.startsWith('skills.')) return require('./allocation.cjs').locked(this,'gallery',['skills'],()=>require('./skills.cjs').dispatch(this,command,args,environment))
    if (['task.dependency.list', 'task.dependency.choices', 'task.dependency.add', 'task.dependency.remove'].includes(command)) {
      const result = dependenciesFor(store, command, args)
      if (command.endsWith('.add') || command.endsWith('.remove')) Object.assign(result, require('./submission.cjs').startReady(this,args,environment))
      return result
    }
    if (command.startsWith('conversation.artifact.')) return require('./artifacts.cjs').dispatch(this,command,args)
    if (command.startsWith('conversation.queue') || command === 'conversation.steer') return require('./queue.cjs').manage(this, command, args,environment,event)
    if (command.startsWith('task.repository.') && args.taskID && store.get('standalone_chats', args.taskID)) invalid('Chat cannot have repositories.')
    if (command.startsWith('task.repository.')) return require('./picker.cjs').picker(this, command, args, environment)
    if (command.startsWith('epic.') || command.startsWith('label.')) return organize(store, command, args)
    if (command.startsWith('settings.')) return this.settings.dispatch(command, args)
    if (command.startsWith('task.changes.')) return require('./changes.cjs').changes(this,command,args)
    switch (command) {
      case 'task.reconcile': return this.reconcile(requireTask(store,args.taskID),bridgeRequestID)
      case 'task.terminal': return require('./terminal.cjs').terminal(record(requireTask(store,args.taskID)))
      case 'task.draft.title': return require('./title.cjs').draftTitle(this,args,environment)
      case 'task.title.generate': return require('./title.cjs').title(this,record(requireTask(store,args.taskID)),args.prompt,args,environment,true)
      case 'task.start': return require('./submission.cjs').submit(this,args,environment)
      case 'task.dependency.start-ready': return require('./submission.cjs').startReady(this,args,environment)
      case 'chat.bubble.send': case 'chat.bubble.list': case 'chat.bubble.close':
        return require('./bubbles.cjs').dispatch(this,command,args,environment,event)
      case 'chat.open': return require('./chat.cjs').open(this)
      case 'chat.status': case 'chat.page.new': case 'chat.page.close-turn': case 'chat.page.read':
      case 'chat.page.search': case 'chat.page.list': case 'chat.page.turns':
        return require('./chat.cjs').dispatch(this,command,args)
      case 'archive.search': return this.archive.search(store, args)
      case 'task.pr.mode.get': case 'task.pr.mode.set': return require('./pr-mode.cjs').mode(this,args)
      case 'task.pr.autopilot': return require('./pull-requests.cjs').autopilot(this,args,environment)
      case 'task.pr.resolve': return require('./allocation.cjs').locked(this,'task-operation',[uuid(args.taskID)], () =>
        require('./pull-requests.cjs').resolveConflicts(this,args))
      case 'task.pr.create': return require('./allocation.cjs').locked(this,'task-operation',[uuid(args.taskID)], () =>
        require('./pull-requests.cjs').create(this,args,environment))
      case 'task.pr.conflicts': return require('./pull-requests.cjs').conflicts(this,record(requireTask(store,args.taskID)),environment)
      case 'task.pr.sync': return require('./allocation.cjs').locked(this,'task-operation',[uuid(args.taskID)], () =>
        require('./pull-requests.cjs').refresh(this,args,environment))
      case 'task.pr.status': return require('./pull-requests.cjs').probe(this,args,environment)
      case 'task.pr.unlink': return require('./pull-requests.cjs').unlink(this,args)
      case 'task.pr.link': return require('./pull-requests.cjs').link(this, args, environment)
      case 'task.move': return require('./allocation.cjs').locked(this, 'task-operation', [uuid(args.taskID)], () =>
        require('./lifecycle.cjs').move(this, args, environment))
      case 'task.outcome':
        if (store.get('standalone_chats', uuid(args.taskID))) invalid('A chat has no task outcome.')
        return require('./lifecycle.cjs').outcome(this, args)
      case 'task.cpu-usage': case 'conversation.cpuUsage': case 'conversation.cpuUsage.subscribe':
        return require('./cpu.cjs').dispatch(this,command,args,event,signal)
      case 'conversation.runtime': return this.streams.snapshot()
      case 'conversation.runtime.subscribe':
        event('runtime_state', this.streams.snapshot())
        return this.subscribe('runtime', payload => event('runtime_state', payload), signal)
      case 'conversation.events.subscribe': return this.streams.watch(store, args, event, signal,this.resuming)
      case 'conversation.present-image': {
        const id = uuid(args.taskID)
        const row = store.get('standalone_chats', id) ?? requireTask(store, id)
        if (args.images?.length !== 1) invalid('Supply one image.')
        const active = this.turns.get(id)
        const turn = active?.items && !active.saved ? active : {
          id: crypto.randomUUID(), provider: row.conversationProviderRawValue ?? 'codex', items: []
        }
        const message = { id: crypto.randomUUID(), role: 'assistant', phase:'agent_image', text: args.caption ?? '',
          provider: turn.provider, imageDataURLs: args.images, createdAt: seconds() }
        turn.items.push(message)
        if (turn !== active) this.transcript.append(id, turn)
        this.streams.changed(id)
        return { ...message, turnID: turn.id }
      }
      case 'conversation.send': return require('./turns.cjs').send(this, args, environment, event)
      case 'conversation.tool-calls': return require('./tool-pages.cjs').page(this.transcript.db,uuid(args.taskID),args)
      case 'conversation.history': case 'conversation.read': case 'conversation.outline': case 'conversation.images': {
        const id = uuid(args.taskID)
        // A slow opening read must not block saves while the reader edits a warm draft.
        if (command === 'conversation.history' && this.profile.test && args.__historyDelay)
          await require('node:timers/promises').setTimeout(Math.min(30000,Number(args.__historyDelay)*1000))
        return require('./allocation.cjs').locked(this, 'task-operation', [id], async () => {
          const row = store.get('standalone_chats', id) ?? requireTask(store, id)
          if (command === 'conversation.images') {
            const result=this.transcript.images(id,args.messages)
            this.log('conversation.images.read',{taskID:id,requestedMessageCount:args.messages.length,returnedMessageCount:result.length})
            return result
          }
          if (command !== 'conversation.history') return positions(this.transcript, id, args, command === 'conversation.outline')
          if([args.before,args.after,args.page??args.pageID].filter(Boolean).length>1)
            invalid('Choose one history anchor.')
          if(args.page||args.pageID) {
            if(!store.get('standalone_chats',id)) invalid('Pages are available only in standalone chat.')
            if(!/^[a-f0-9-]{36}$/i.test(args.page??args.pageID)) fail('not_found','No such chat page.')
            const {page:target,messages}=require('./chat.cjs').pages(this).read(args.page??args.pageID)
            if(target.chatID!==id) fail('not_found','Page does not belong to this conversation.')
            args.pageTurnID=messages[0]?.turnID
          }
          const turn = this.turns.get(id)
          const live = turn?.generation && turn.threadID && !turn.saved ? turn.items.filter(item=>item.role).map(item=>({
            ...item,turnID:turn.historyID ?? turn.id,imageDataURLs:item.imageDataURLs??[]
          })) : []
          const before = live.findIndex(message=>message.id===args.before)
          const after = live.findIndex(message=>message.id===args.after)
          const page = this.transcript.history(id,{...args,...(before>=0&&{before:null}),...(after>=0&&{after:null})})
          if(!turn && this.resuming?.has(id) && !args.before && !args.after) {
            const preview=this.transcript.state(id).pendingPreview??[]
            for(const message of preview) if(!page.messages.some(entry=>entry.id===message.id))
              page.messages.push({...message,imageDataURLs:[]})
          }
          if(turn?.generation && !turn.threadID && row.pendingSubmittedPrompt) page.unrecordedSubmittedPrompt=row.pendingSubmittedPrompt
          if (live.length && (!args.before || before>=0)) {
            page.activities = turn.items.filter(item=>!item.role).map(item=>({ ...item,turnID:turn.historyID ?? turn.id }))
            page.timelineActivities.push(...page.activities)
            if (args.checkSubmission!=null) {
              const anchor=live.findIndex(message=>message.id===args.submittedAfter)
              page.submissionIsRecorded=(anchor<0&&page.submissionIsRecorded)||live.some((m,i)=>i>anchor&&m.role==='user'&&m.text===args.checkSubmission)
            }
            if (after>=0) page.messages=[]
            page.messages.push(...live.slice(after+1,before<0?undefined:before))
            if (args.limit && page.messages.length>Number(args.limit)) {
              if (args.after) page.messages.length=Number(args.limit)
              else page.earlierMessageCount+=page.messages.splice(0,page.messages.length-Number(args.limit)).length
            }
          }
          if (args.presentation) {
            const {presentation}=require('./comments.cjs')
            for (const message of page.messages) message.display ??= presentation(message)
          }
          this.log('conversation.history.read',{taskID:id,source:args.limit?'stored-page':'stored',messageLimit:args.limit,returnedMessageCount:page.messages.length,
            earlierMessageCount:page.earlierMessageCount??0,beforeMessageProvided:!!args.before,afterMessageProvided:!!args.after,
            deferredImageMessageCount:page.messages.filter(m=>m.imagesDeferred).length,
            hydratedImageMessageCount:page.messages.filter(m=>m.imageDataURLs?.length).length})
          const current = store.get('standalone_chats',id) ? record(row) : this.reconcile(requireTask(store,id),bridgeRequestID)
          if (args.includeTask) page.task=current
          page.answeredAsyncQuestionIDs = decode(row.answeredAsyncQuestionIDsData)
          return page
        })
      }
      case 'conversation.goal': return require('./goals.cjs').goal(this, args, environment, event)
      case 'conversation.repair_user_input': return require('./questions.cjs').repair(this,args)
      case 'conversation.answer_async': case 'conversation.answered_async':
        return require('./async-answers.cjs').handle(this,command,args,environment)
      case 'conversation.answer_user_input': return require('./questions.cjs').answer(this, args, environment, event)
      case 'conversation.stop': {
        const active = this.turns.get(uuid(args.taskID))
        const waiting=active?.waiting?.findLast(item=>!item.stopped)
        if(waiting) {
          waiting.stopped=true
          return {interrupted:true}
        }
        if (this.transcript.state(args.taskID).pendingUserInputRequest) {
          require('./questions.cjs').pending(this, args.taskID)
          if (active?.question) {
            active.interrupted = true
            active.question = undefined
            // A provider can disconnect just after asking. Finish the old
            // turn before the composer can send the draft on this session.
            if (active.provider === 'codex' && active.interrupt) {
              await active.interrupt({ dismissQuestion:true }).catch(() => {})
            }
            active.reply?.reject(Error('Question dismissed.'))
            active.cancel?.()
            await active.finished?.promise
          }
          return { interrupted: true }
        }
        if (!active) {
          this.log('conversation.interrupt.skipped',{taskID:args.taskID,reason:'no_active_turn'})
          return { interrupted:false }
        }
        const confirmation=await active.confirmStop?.(args.confirmationID)
        if (confirmation) return confirmation
        return require('./turns.cjs').interrupt(this,uuid(args.taskID),active)
      }
      case 'conversation.provider.capabilities': return require('./providers.cjs').capabilities(this,args,environment)
      case 'providers.list': return require('./providers.cjs').list(this,args)
      case 'providers.install': return require('./allocation.cjs').locked(this,'install',[args.provider],()=>require('./providers.cjs').install(this,args))
      case 'usage.login': case 'usage.switch-account':
        return require('./usage.cjs').login(this, args, environment, command === 'usage.switch-account')
      case 'usage.get': return require('./usage.cjs').usage(this, args, environment)
      case 'usage.subscribe': return require('./usage.cjs').watch(this, args, environment, event, signal)
      case 'monitor.models': case 'conversation.models': case 'conversation.models.cached':
        return require('./models.cjs').models(this, command, args, environment)
      case 'conversation.provider.get': case 'conversation.provider.set':
      case 'conversation.model.get': case 'conversation.model.set':
      case 'conversation.effort.get': case 'conversation.effort.set':
      case 'conversation.context-mode.get': case 'conversation.context-mode.set':
        if (command === 'conversation.provider.set' && this.turns.get(args.taskID)?.stopping) {
          await this.turns.get(args.taskID).finished.promise
        }
        if (command === 'conversation.provider.set') {
          const taskID = args.taskID
          this.log('conversation.provider.switch.started',{taskID})
          const page = this.transcript.history(taskID,{limit:80,deferToolCalls:true})
          this.log('conversation.history.read',{taskID,source:'stored-page',messageLimit:'80'})
          const result = select(this,command,args,page)
          this.log('conversation.provider.switch.succeeded',{taskID})
          return {...result,providerBoundaries:page.providerBoundaries}
        }
        return select(this, command, args)
      case 'workspace.suggest': return { repositories: await suggest(args.parent) }
      case 'workspace.repositories.list': {
        const root = this.settings.parent()
        return { root, repositories: await suggest(root) }
      }
      case 'status': return { fixtureBootstrap: this.profile.fixtureBootstrap || undefined, service: 'Playhouse', bridgeVersion: 1, processID: process.pid }
      case 'events.subscribe': {
        const watches = []
        if (args.storeChanges) {
          // This connection already reports its own writes. data_version changes
          // only for commits from another connection, including store imports.
          const version = store.db.prepare('PRAGMA data_version')
          let last = version.get().data_version
          const poll = setInterval(() => {
            if (signal.aborted || !store.db.isOpen) return
            const next = version.get().data_version
            if (last !== next) {
              last = next
              event('store_changed', { external: true })
            }
          }, 500)
          watches.push(this.subscribe('change', payload => event('store_changed', payload), signal)
            .finally(() => clearInterval(poll)))
        }
        if (args.domainEvents !== false) watches.push(this.subscribe('domain', value => event('domain_event', value), signal))
        if (args.monitorChanges) watches.push(this.subscribe('monitors', () => event('monitors_changed', {}), signal))
        await Promise.all(watches)
        return {}
      }
      case 'board.list': case 'task.list':
        return args.__guiRuntime && args.boardFeed
          ? require('./board-feed.cjs').boardFeed(store, args.cursor)
          : taskList(store, args)
      case 'task.import-conversation': return require('./import.cjs').importSession(this, args.path)
      case 'task.create': case 'task.new': {
        if (command === 'task.create' && !args.prompt?.trim()) invalid('Missing required argument: prompt.')
        const settings = this.settings.get()
        if (command === 'task.new') args = { title: 'Untitled task', provider: args.provider }
        if (args.pullRequestMode) require('./pr-mode.cjs').validate(args.pullRequestMode)
        const folders = [...new Set(await Promise.all((args.roots ?? []).map(directory)))]
        const worktrees = []
        for (const spec of args.repositories ?? []) {
          worktrees.push(await pending(spec, worktrees,false,this))
          this.log('git.operation.succeeded', { operation: 'worktree.prepare', repositoryPath: spec.repositoryPath })
        }
        const { allocate, check, reservations } = require('./allocation.cjs')
        const task = await allocate(this, worktrees, () => {
          if (worktrees.length) {
            const occupied = reservations(store)
            for (const tree of worktrees) check(occupied, tree)
          }
          return store.withWriteLock(null,()=>createTask(store, args, worktrees, folders, settings))
        })
        this.log('persistence.write.succeeded', { operation: 'create(title:repositories:contextFolders:)', entity: 'BoardTask', taskID: task.id })
        if (args.pullRequestMode) await require('./pr-mode.cjs').mode(this,{ taskID:task.id,mode:args.pullRequestMode })
        this.log('task.create.succeeded', { title:task.title, taskID: task.id, provider: task.conversationProvider, status: task.status,
          repositoryCount: worktrees.length, contextFolderCount: folders.length, hasSavedPrompt: !!task.savedPrompt })
        return task
      }
      case 'mentions.list': return require('./mentions.cjs').list(this,args)
      case 'conversation.subagent_history': {
        const task=requireTask(store,args.taskID)
        if (task.claudeSessionID && task.conversationProviderRawValue==='claude') return require('./claude-history.cjs').history(this,task,args)
        if (task.openCodeSessionID) return require('./open-log.cjs').history(this,task,args.activity)
        const child=args.activity?.childThreadID
        const active=this.turns.get(task.id)
        const live=active?.provider==='codex' && active.items?.some(item=>!item.role && item.childThreadID===child)
        if (task.codexThreadID && child && (live || this.transcript.db.prepare(`SELECT 1 FROM conversation_activities
          WHERE task_id=? AND json_extract(payload,'$.childThreadID')=? LIMIT 1`).get(task.id,child))) {
          const config=require('./turns.cjs').configuration(this.profile,record(task),args,environment)
          config.log=this.log.bind(this)
          config.mcpSession=async rpc=>{
            const {thread}=await rpc('thread/read',{threadId:child,includeTurns:false})
            if (thread?.id!==child) fail('not_found','No subagent history.')
            const order=new Map()
            let page
            do {
              page=await rpc('thread/turns/list',{threadId:child,sortDirection:'asc',limit:100,cursor:page?.nextCursor})
              for (const turn of page.data) order.set(turn.id,order.size)
            } while(page.nextCursor)
            const messages=[]
            let cursor
            do {
              const result=await rpc('thread/items/list',{threadId:child,limit:100,sortDirection:'asc',cursor})
              for (const {item,turnId} of result.data) {
                if (!['userMessage','agentMessage'].includes(item.type)) continue
                messages.push({id:item.id,turnID:turnId,role:item.type==='userMessage'?'user':'assistant',
                  text:item.text??item.content?.map(block=>block.text).join('\n'),provider:'codex',imageDataURLs:[]})
              }
              cursor=result.nextCursor
            } while(cursor)
            messages.sort((a,b)=>(order.get(a.turnID)??order.size)-(order.get(b.turnID)??order.size))
            return {messages,activities:[],timelineActivities:[],providerBoundaries:[]}
          }
          return require('./codex.cjs').codex({},config)
        }
        fail('not_found','No subagent history.')
      }
      case 'task.token-waste': case 'task.raw-input': case 'task.raw-input-text': case 'task.raw-input-export':
        return require('./request-log.cjs').dispatch(this,command,args)
      case 'task.token-usage': return require('./tokens.cjs').read(this,args)
      case 'task.get': case 'task.show': {
        const id = uuid(args.taskID)
        const chat = store.get('standalone_chats', id)
        return record(chat?.authoredPluginID ? chat : requireTask(store, id))
      }
      case 'schedule.list': {
        const sql = 'SELECT * FROM board_tasks WHERE scheduleKindRawValue IS NOT NULL ORDER BY scheduledAt NULLS LAST'
        return { tasks: store.db.prepare(sql).all().map(row => record(row, false)) }
      }
      case 'schedule.set': case 'schedule.clear': case 'schedule.pause': case 'schedule.resume': {
        const row = requireTask(store, args.taskID)
        const patch = scheduleChanges(command, args, row, record(row, false).existingConversation)
        const naming=patch.scheduleKindRawValue==='once'&&row.title==='Untitled task'&&patch.scheduledPrompt
        if(naming) patch.title='Generating title…'
        store.write(tx => tx.update('board_tasks', row.id, patch))
        if(naming) require('./title.cjs').title(this,record({...row,...patch}),naming,args,environment).catch(()=>{})
        return record({ ...row, ...patch })
      }
      case 'task.roots.get': case 'task.roots.set': return require('./roots.cjs').roots(this,command,args)
      case 'task.rename': return require('./allocation.cjs').locked(this,'task-operation',[uuid(args.taskID)], () => {
        const title = args.title?.trim()
        if (!title) invalid('A task title is required.')
        const row = requireTask(store,args.taskID)
        store.write(tx => tx.update('board_tasks',row.id,{ title }))
        return record({ ...row,title })
      })
      case 'task.prompt.save': case 'task.draft.save':
      case 'task.progress.clear': case 'task.progress.custom': case 'task.progress.publish': {
        const id = uuid(args.taskID)
        const save = () => {
          const chat = store.get('standalone_chats', id)
          const row = chat ?? requireTask(store, id)
          let patch
          if (command.startsWith('task.progress.')) patch = progress(command, args, row)
          else {
            if (typeof args.prompt === 'string') this.log(command === 'task.draft.save'
              ? 'task.draft.write.started' : 'task.prompt.write.started',
              {taskID:id, promptByteCount:Buffer.byteLength(args.prompt), submitted:!!args.submitted})
            patch = draft(command, args, row)
          }
          if (!chat && args.submitted && command === 'task.prompt.save') return require('./submission.cjs').submit(this,args,environment,patch)
          store.write(tx => tx.update(chat ? 'standalone_chats' : 'board_tasks', id, patch))
          if (command==='task.draft.save') {
            const previous = record(row)
            const current = record({...row,...patch})
            this.log('task.draft.write.'+(Object.keys(patch).length?'succeeded':'skipped'), {
              taskID:id, status:current.status, previousRevision:previous.draftRevision,expectedRevision:args.draftRevision!=null&&Number.isInteger(+args.draftRevision)?Number(args.draftRevision).toFixed(1):args.draftRevision,
              writeRevision:args.writeRevision,previousDraftBytes:Buffer.byteLength(previous.savedPrompt??''),
              storedDraftBytes:Buffer.byteLength(current.savedPrompt??'')
            })
          }
          return record({ ...row, ...patch })
        }
        return command.startsWith('task.progress.') ? save() :
          require('./allocation.cjs').locked(this,'task-operation',[id],save)
      }
      case 'task.delete.requires-confirmation': case 'task.delete': {
        const row = requireTask(store, args.taskID)
        const active = decode(row.repositoryWorktreesData).filter(tree => !tree.isPending)
        const conversation = row.codexThreadID || row.claudeSessionID || row.openCodeSessionID
        if (command === 'task.delete.requires-confirmation') {
          return { requiresConfirmation: !!(conversation || row.savedPrompt?.trim() || active.length) }
        }
        return require('./delete.cjs').remove(this,row.id,args.ifEmpty)
      }
      case 'task.roots.get': return { roots: decode(requireTask(store, args.taskID).workspaceRootPathsData) }
    }
    if (command.startsWith('task.todo.')) return todo(store, command, args)
    fail('unknown_command', 'Unknown command: ' + command)
  }
}

module.exports = { Runtime }

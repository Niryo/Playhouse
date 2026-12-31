const { blob, decode, seconds } = require('./store.cjs')
const { fail, invalid } = require('./errors.cjs')

const days = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
const pad = n => String(n).padStart(2, '0')

function summary(rule) {
  if (!rule) return ''
  if (rule.preset === 'hourly') return 'Every hour at :' + pad(rule.minute)
  const day = rule.preset === 'daily' ? 'Every day' : rule.preset === 'weekdays' ? 'Weekdays' : days[rule.weekday - 1] + 's'
  return day + ' at ' + pad(rule.hour) + ':' + pad(rule.minute)
}

function recurrence(args) {
  const preset = args.repeat ?? 'daily'
  if (!['hourly', 'daily', 'weekdays', 'weekly'].includes(preset)) invalid('Choose how often the task should repeat.')
  const time = args.time ?? '09:00'
  if (!/^\d{1,2}:\d{1,2}$/.test(time)) invalid('Argument time must be HH:MM.')
  const [hour, minute] = time.split(':').map(Number)
  if (hour > 23 || minute > 59) invalid('Argument time must be HH:MM.')
  const rule = { preset, hour, minute }
  if (args.minute != null) {
    if (!/^\d+$/.test(args.minute) || +args.minute > 59) invalid('Argument minute must be between 0 and 59.')
    rule.minute = +args.minute
  }
  if (args.weekday != null) {
    const raw = String(args.weekday).toLowerCase()
    rule.weekday = /^[1-7]$/.test(raw) ? +raw : days.findIndex(day => day.slice(0, 3).toLowerCase() === raw.slice(0, 3)) + 1
    if (!rule.weekday) invalid('Argument weekday must be a day name, such as mon.')
  }
  if (preset === 'weekly' && !rule.weekday) invalid('A weekly schedule needs --weekday.')
  return rule
}

function next(rule, after = Date.now()) {
  const date = new Date(after)
  if (rule.preset === 'hourly') {
    date.setMinutes(rule.minute, 0, 0)
    if (+date <= after) date.setHours(date.getHours() + 1)
  } else {
    date.setHours(rule.hour, rule.minute, 0, 0)
    if (+date <= after) date.setDate(date.getDate() + 1)
    for (let i = 0; i < 7; i++) {
      const day = date.getDay()
      if (rule.preset === 'daily' || (rule.preset === 'weekly' ? day + 1 === rule.weekday : day > 0 && day < 6)) break
      date.setDate(date.getDate() + 1)
    }
  }
  return seconds(+date)
}

const reset = {
  scheduleKindRawValue: null, scheduledAt: null, scheduleRecurrenceData: null, scheduledPrompt: null,
  scheduledImageDataURLsData: null, scheduledModeRawValue: null, scheduledModelID: null, schedulePaused: 0
}

function scheduleChanges(command, args, row, existing) {
  if (command === 'schedule.clear') {
    if (!row.scheduleKindRawValue) fail('invalid_transition', "This task isn't scheduled.")
    const changes = { ...reset }
    if (!row.hasUnsentDraft && row.scheduledPrompt) Object.assign(changes, {
      savedPrompt: row.scheduledPrompt, draftImageDataURLsData: row.scheduledImageDataURLsData, hasUnsentDraft: 1
    })
    return changes
  }
  if (command === 'schedule.pause' || command === 'schedule.resume') {
    const rule = decode(row.scheduleRecurrenceData, null)
    if (row.scheduleKindRawValue !== 'recurring' || !rule) fail('invalid_transition', 'Only a recurring task can be paused.')
    return command === 'schedule.pause' ? { schedulePaused: 1 } : { schedulePaused: 0, scheduledAt: next(rule) }
  }
  const changes = { ...reset, scheduleKindRawValue: args.kind ?? 'once' }
  if (args.title?.trim()) changes.title = args.title.trim()
  if (changes.scheduleKindRawValue === 'once') {
    const at = Date.parse(args.at)
    if (!Number.isFinite(at)) invalid('Choose when the task should run.')
    if (at <= Date.now()) invalid('Choose a time in the future.')
    changes.scheduledAt = seconds(at)
  } else if (changes.scheduleKindRawValue === 'recurring') {
    const rule = recurrence(args)
    if (!changes.title) invalid('A recurring task needs a title.')
    if (existing) fail('invalid_transition', 'An existing conversation can only have a one-time scheduled message.')
    changes.scheduleRecurrenceData = blob(rule)
    changes.scheduledAt = next(rule)
  } else invalid('Unknown schedule kind.')
  const keep = args.prompt == null && !args.images?.length
  const prompt = keep ? row.scheduledPrompt : args.prompt
  const images = keep ? decode(row.scheduledImageDataURLsData) : args.images ?? []
  if (images.length > 8 || images.some(image => !/^data:image\/(png|jpeg);base64,/.test(image) || Buffer.byteLength(image.split(',')[1], 'base64') > 10000000)) {
    invalid('Attach up to 8 valid PNG or JPEG images, each smaller than 10 MB.')
  }
  if (!prompt?.trim() && !images.length) invalid('A scheduled task needs a prompt.')
  changes.scheduledPrompt = prompt?.trim() ? prompt : null
  changes.scheduledImageDataURLsData = blob(images)
  changes.scheduledModeRawValue = (keep ? row.scheduledModeRawValue : args.mode) ?? 'default'
  changes.scheduledModelID = (keep ? row.scheduledModelID : args.model) ?? null
  if (!['default', 'plan'].includes(changes.scheduledModeRawValue)) invalid('Unknown mode.')
  if (!existing || !keep) Object.assign(changes, {
    savedPrompt: changes.scheduledPrompt, draftImageDataURLsData: changes.scheduledImageDataURLsData, hasUnsentDraft: 1
  })
  if (!existing && row.statusRawValue !== 'Backlog') Object.assign(changes, { statusRawValue: 'Backlog', statusMessage: null })
  return changes
}

module.exports = { scheduleChanges, summary, next, reset }

function launch(runtime,row,now,args,environment,manual=false) {
  const {store}=runtime
  const {taskRow,record}=require('./tasks.cjs')
  const recurring=row.scheduleKindRawValue==='recurring'
  const dropped=!manual&&seconds(now)-row.scheduledAt>3600
  const message=row.hasUnsentDraft?row.savedPrompt:row.scheduledPrompt
  const images=decode(row.hasUnsentDraft?row.draftImageDataURLsData:row.scheduledImageDataURLsData)
  const claim={statusRawValue:dropped?'Blocked':'In Progress',
    statusMessage:dropped?'Missed scheduled run by more than one hour.':null,
    savedPrompt:message,draftImageDataURLsData:blob(images),hasUnsentDraft:1,
    pendingSubmittedPrompt:dropped?null:message}
  let taskID=row.id
  store.write(tx=>{
    if(!recurring) return tx.update('board_tasks',taskID,{...reset,...claim})
    const template=record(row)
    const trees=template.repositoryWorktrees.map(({repositoryPath,branchFrom,mergeTarget})=>({
      repositoryPath,worktreePath:repositoryPath,branchFrom,mergeTarget,createdByPlayhouse:false,branch:'auto',isPending:true
    }))
    const run=taskRow({title:row.title,provider:template.conversationProvider},trees,template.contextFolders,runtime.settings.get())
    taskID=run.id
    tx.insert('board_tasks',{...run,...claim,scheduleSourceTaskID:row.id,
      conversationEffortRawValue:row.conversationEffortRawValue,conversationModelIDsData:row.conversationModelIDsData})
    tx.update('board_tasks',row.id,{lastScheduledRunAt:seconds(now),lastScheduledRunTaskID:taskID,
      ...(!manual&&{scheduledAt:next(decode(row.scheduleRecurrenceData),now)})})
  })
  if(!dropped) {
    const input={...args,taskID,message,images,model:row.scheduledModelID,mode:row.scheduledModeRawValue,
      composerSubmission:{text:message}}
    require('./turns.cjs').send(runtime,input,environment,()=>{}).catch(error=>{
      const task=store.get('board_tasks',taskID)
      if(!task||runtime.turns.has(taskID)||!task.pendingSubmittedPrompt) return
      require('./lifecycle.cjs').transition(store,taskID,'Blocked',"The scheduled run couldn't start. "+error.message,
        {pendingSubmittedPrompt:null,hasUnsentDraft:1})
    })
  }
  return {taskID,dropped}
}
function tick(runtime,now,args,environment) {
  const fired=[],dropped=[]
  const rows=runtime.store.db.prepare("SELECT * FROM board_tasks WHERE scheduleKindRawValue IS NOT NULL AND scheduledAt<=? AND schedulePaused=0 AND statusRawValue!='Done' ORDER BY scheduledAt").all(seconds(now))
  for(const row of rows) {
    if(runtime.turns.has(row.id)||row.pendingSubmittedPrompt) continue
    const run=launch(runtime,row,now,args,environment)
    ;(run.dropped?dropped:fired).push(run)
  }
  return {fired,dropped}
}
module.exports.tick=tick
module.exports.runNow=(runtime,args,environment)=>{
  const row=require('./tasks.cjs').requireTask(runtime.store,args.taskID)
  if(!row.scheduleKindRawValue||runtime.turns.has(row.id)) fail('invalid_transition','No available schedule.')
  return launch(runtime,row,Date.now(),args,environment,true)
}

function agent(runtime,command) {
  const needed=!!runtime.store.db.prepare(`SELECT EXISTS(SELECT 1 FROM monitors WHERE (enabled=1 AND completed=0) OR expires IS NOT NULL)
    OR EXISTS(SELECT 1 FROM board_tasks WHERE (scheduleKindRawValue IS NOT NULL AND NOT schedulePaused) OR limitContinueAt IS NOT NULL) needed`).get().needed
  let status='unavailable'
  if(command) runtime.log('scheduler.agent.sync',{command,needed})
  if(process.platform==='darwin'&&runtime.profile.applicationPath&&!runtime.profile.test) {
    const scheduler=!command?'status':needed?'enable':'disable'
    const result=JSON.parse(require('./preferences.node')(runtime.settings.suite,JSON.stringify({scheduler})))
    status=result.status??status
    if(result.error) runtime.log('scheduler.agent.failed',{error:result.error})
  }
  return {status,needsLoginItemsApproval:needed&&status==='requiresApproval'}
}
module.exports.agent=agent

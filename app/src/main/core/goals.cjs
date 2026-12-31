const { randomUUID } = require('node:crypto')
const { readdir, readFile, realpath } = require('node:fs/promises')
const { join } = require('node:path')
const { requireTask, record } = require('./tasks.cjs')
const { fail, invalid } = require('./errors.cjs')
const { transition } = require('./lifecycle.cjs')
const { configuration } = require('./turns.cjs')
const { selectedModel } = require('./selection.cjs')
const { context } = require('./context.cjs')

async function goalCheck(config, sessionID, objective) {
  const {env,profile}=config
  if (!sessionID || !/^[a-zA-Z0-9_-]+$/.test(sessionID)) return {}
  if (profile.test && !env.CLAUDE_CONFIG_DIR) return {}
  const root=await realpath(join(env.CLAUDE_CONFIG_DIR || join(env.HOME,'.claude'),'projects')).catch(()=>null)
  if (!root) return {}
  if (profile.test && !root.startsWith(await realpath(profile.request.dataDirectory)+'/')) return {}
  for (const folder of await readdir(root).catch(() => [])) {
    const path=join(root,folder,sessionID+'.jsonl')
    if (await realpath(path).catch(()=>null)!==path) continue
    const content = await readFile(path, 'utf8').catch(() => '')
    if (!content) continue
    for (const line of content.split('\n').reverse()) {
      let entry
      try { entry = JSON.parse(line).attachment } catch { continue }
      if (entry?.type !== 'goal_status' || entry.condition !== objective) continue
      return entry.met ? { status: 'complete', tokensUsed: entry.tokens, timeUsedSeconds: entry.durationMs / 1000 } : {}
    }
  }
  return {}
}

async function goal(runtime, args, environment, event) {
  const { store, transcript, turns, streams } = runtime
  let task = record(requireTask(store, args.taskID))
  const { id, conversationProvider: provider } = task
  const previous = transcript.state(id).goal
  const action = args.action
  const objective = action === 'set' ? args.objective?.trim() : previous?.objective
  const watcher = runtime.goalWatchers?.get(id)
  if (watcher && action === 'get') return watcher.get()
  if (watcher && action === 'clear') return watcher.clear()
  if (watcher && action === 'pause' && previous?.status === 'active') return watcher.pause()
  if (action === 'get') {
    const live=turns.get(id)
    if(provider==='codex' && live?.getGoal) return live.getGoal()
    if (provider !== 'codex' || !task.codexThreadID || turns.has(id) || runtime.profile.test && !args.__codexExecutable) return previous ?? null
    const config = configuration(runtime.profile,task,args,environment)
    const turn = { model:selectedModel(runtime.settings,provider,requireTask(store,id)),session(threadID) { this.threadID = threadID } }
    return require('./codex.cjs').codex(turn,{ ...config,session:task.codexThreadID,goal:{ action } })
  }
  if (provider === 'opencode') fail('invalid_transition', 'Goals are available only in Codex and Claude conversations.')
  if (action === 'set' && (!objective || [...objective].length > 4000)) invalid('A goal must contain 1 to 4,000 characters.')
  if (action === 'resume' && previous?.status !== 'paused') fail('invalid_transition', 'There is no paused goal.')
  if (action === 'pause' && previous?.status !== 'active') fail('invalid_transition', 'There is no active goal.')
  if (action === 'clear' && !previous) return null
  if (!['set', 'resume', 'pause', 'clear'].includes(action)) invalid('Unknown goal action.')
  const save = value => {
    const state = transcript.state(id)
    if (provider === 'codex') {
      if (value && state.goal?.objective !== value.objective) {
        const prior = state.goal?.timeUsedSeconds ?? state.lastGoalTime ?? 0
        state.goalGeneration = randomUUID()
        state.goalPriorTime = prior
        delete state.goalTimeBaseline
      }
      if (value && state.goalGeneration) {
        const prior = state.goalPriorTime ?? 0
        if (typeof value.timeUsedSeconds === 'number') state.goalTimeBaseline ??= value.timeUsedSeconds >= prior ? prior : 0
        runtime.settings.save({
          ['playhouse.codex.goal-generation.' + id]: state.goalGeneration,
          ['playhouse.codex.goal-generation-time-baseline.' + id]: state.goalTimeBaseline ?? 0
        })
      }
      if (value?.timeUsedSeconds != null) state.lastGoalTime = value.timeUsedSeconds
    }
    if (provider==='codex' && (state.goal?.objective!==value?.objective || state.goal?.status!==value?.status)) {
      streams.goal.stateRevision++
      streams.goal.stateThreadID=value?.threadId ?? state.goal?.threadId ?? task.codexThreadID
    }
    state.goal = value
    transcript.save(id, state)
    streams.changed(id)
    return value
  }
  const active = turns.get(id)
  const clearing = action === 'pause' || action === 'clear'
  if (active && !(clearing && active.goal)) fail('invalid_transition', 'A turn is already running.')
  if (provider === 'claude' && action === 'clear' && previous.status === 'paused') return save(null)
  if (active) {
    if (!active.interrupt) fail('invalid_transition', 'The goal is starting.')
    active.goalControl=true
    try { await active.interrupt() } catch(error) { delete active.goalControl; throw error }
    await (active.finished.promise ?? active.finished)
  }
  const finished = Promise.withResolvers()
  const message = '/goal ' + (clearing ? 'clear' : objective)
  const turn = {
    goal: true, finished: finished.promise, clearing,
    generation: clearing ? undefined : randomUUID(), provider, mode: 'default', effort: task.conversationEffort,
    model: selectedModel(runtime.settings, provider, requireTask(store, id)),
    items: [{ role: 'user', text: message, id: randomUUID(), provider }],
    session(threadId) {
      this.threadID = threadId
      const key = provider === 'claude' ? 'claudeSessionID' : 'codexThreadID'
      store.write(tx => tx.update('board_tasks', id, { [key]: threadId }))
      if (!clearing) save({ objective, threadId, status: 'active' })
    },
    delta(text) { event('text_delta', { text }) },
    assistant(text, phase, itemID) {
      const item = { role: 'assistant', text, phase, id: itemID ?? randomUUID(), provider }
      this.items.push(item)
      event(phase === 'commentary' ? 'assistant_progress' : 'assistant_final', item)
    },
    activity(item) {
      const previous=this.items.findLast(entry=>entry.role)
      // A command found in the completion envelope is work done before the final answer.
      const afterMessageID=previous?.phase==='final_answer' ? undefined : previous?.id
      this.items.push({ id:item.id || randomUUID(), title:item.command ?? item.type, status:item.status,
        output:item.aggregatedOutput, afterMessageID })
    }
  }
  turns.set(id, turn)
  try {
    if (!clearing) {
      task = await require('./title.cjs').title(runtime, task, objective, args, environment)
      if (task.title === 'Untitled task') {
        const title = objective.trim().split('\n')[0].slice(0, 200)
        store.write(tx => tx.update('board_tasks', id, { title }))
        task = { ...task, title }
      }
      task = await require('./worktrees.cjs').prepare(runtime, task)
      transition(store, id, 'In Progress')
    }
    const config = configuration(runtime.profile, task, args, environment)
    if (provider === 'codex') {
      config.goal = { action, objective }
      if (!clearing) config.observer = require('./codex-goal.cjs').observe(runtime, id, turn, save, args, environment)
      config.session = task.codexThreadID
      const result = await require('./codex.cjs').codex(turn, config)
      if (clearing) transition(store, id, 'Waiting Response')
      return save(result)
    }
    if (clearing || action === 'resume') config.session = task.claudeSessionID
    const claude = require('./claude.cjs').claude
    config.args = { message }
    const launch = async () => {
      if (!config.session && !clearing) {
        const page = transcript.history(id, { deferImages: true })
        const outline = page.messages.length && task.conversationContextMode === 'optimized' ?
          require('./positions.cjs').positions(transcript, id, {}, true, page) : undefined
        config.instructions += '\n' + context(task, page.messages, '', outline)
      }
      return claude(turn, config)
    }
    try { await launch() } catch (error) {
      if (!config.session || !error.message.includes('No conversation found with session ID')) throw error
      config.session = undefined
      await launch()
    }
    transition(store, id, 'Waiting Response')
    if (clearing) return save(action === 'clear' ? null : { ...previous, status: 'paused' })
    transcript.append(id, turn)
    // History must stop projecting the live rows before the asynchronous session lookup.
    turn.saved = true
    return save({ objective, threadId: turn.threadID, status: 'active', ...await goalCheck(config, turn.threadID, objective) })
  } catch (error) {
    save(previous ?? null)
    transition(store, id, 'Blocked', 'The provider goal failed.')
    throw error
  } finally {
    if ((!turn.settled || turn.saved) && turns.get(id)===turn) {
      turns.delete(id)
      streams.emit(id,null)
    }
    streams.changed(id)
    finished.resolve()
  }
}
module.exports = { goal,goalCheck }

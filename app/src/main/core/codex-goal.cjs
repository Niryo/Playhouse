const { randomUUID } = require('node:crypto')
const { transition } = require('./lifecycle.cjs')

function observe(runtime, id, turn, save, args, environment) {
  const { streams, turns, transcript, store } = runtime
  runtime.goalWatchers ??= new Map()
  const watchers = runtime.goalWatchers
  let close
  function item(value) {
    if (!turn.id || turn.saved || turn.items.some(item => item.id === value.id)) return
    if (value.type === 'agentMessage') turn.assistant(value.text, value.phase, value.id)
    else if (value.type !== 'userMessage') turn.activity(value)
    streams.changed(id, true)
  }
  function finish(result) {
    if (!turn.id || turn.saved || result.id !== turn.id) return
    // An interrupted envelope can repeat commentary that was never delivered.
    for (const entry of result.items ?? []) {
      if (entry.phase !== 'commentary' || result.status !== 'interrupted') item(entry)
    }
    transcript.append(id, turn)
    turn.saved = true
    if (turns.get(id) === turn) {
      turns.delete(id)
      streams.goal.turnCompletedRevision++
      streams.goal.turnCompletedTurnID=turn.id
      streams.emit(id,null)
    }
    transition(store, id, 'Waiting Response')
    streams.changed(id, true)
    turn.settled.resolve()
    if (result.status==='completed') require('./queue.cjs').startNext(runtime,id,args,environment)
  }
  function bind(rpc, disconnect, lines) {
    close = disconnect
    watchers.get(id)?.close()
    const params = { threadId: turn.threadID }
    function forget() {
      if (watchers.get(id)!==watcher) return
      watchers.delete(id)
      streams.goalThreads.delete(id)
    }
    const watcher = {
      async get() { return save((await rpc('thread/goal/get', params)).goal) },
      async pause() {
        const goal = await rpc('thread/goal/set', { ...params, status: 'paused' })
        if (turn.id && !turn.saved && await turn.settled.promise === false) throw Error('Goal observer disconnected.')
        return save(goal.goal)
      },
      async clear() {
        await rpc('thread/goal/clear', params)
        watcher.close()
        return save(null)
      },
      close() {
        forget()
        close()
      }
    }
    lines.once('close', () => {
      forget()
      if (turn.id && !turn.saved && turns.get(id) === turn) {
        turns.delete(id)
        streams.emit(id,null)
        turn.settled.resolve(false)
        streams.changed(id)
      }
    })
    watchers.set(id, watcher)
    streams.goalThreads.set(id,turn.threadID)
    turn.interrupt = () => watcher.pause()
    turn.detach = watcher.close
  }
  function receive(method, params) {
    if (method === 'thread/goal/cleared') save(null)
    if (method === 'thread/goal/updated') save(params.goal)
    if (method === 'turn/started') {
      if (turns.has(id) && turns.get(id) !== turn) return
      turn.id = params.turn.id
      turn.generation = randomUUID()
      turn.settled = Promise.withResolvers()
      turn.items = []
      turn.saved = false
      turns.set(id, turn)
      streams.goal.turnRevision++
      streams.changed(id)
    } else if (method === 'item/completed') item(params.item)
    else if (method === 'turn/completed') finish(params.turn)
  }
  return { bind, receive }
}
module.exports = { observe }

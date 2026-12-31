const { EventEmitter } = require('node:events')
const { requireTask } = require('./tasks.cjs')

class Streams extends EventEmitter {
  constructor(turns) {
    super()
    this.setMaxListeners(0)
    this.turns = turns
    this.goalThreads = new Map()
    this.goal = {turnRevision:0, turnCompletedRevision:0, stateRevision:0}
    this.interrupted = new Set()
    this.revisions = new Map()
    this.unstreamed = new Map()
  }

  snapshot() {
    const active = [...this.turns].filter(([, turn]) => turn.generation)
    return {
      interruptedThreadIDs: [...this.interrupted],
      activeTaskIDs: active.map(([id]) => id),
      interruptibleThreadIDs: active.filter(([,turn]) => turn.interrupt || turn.finished && turn.provider==='codex').map(([,turn]) => turn.threadID).filter(Boolean),
      activeThreadIDs: active.map(([, turn]) => turn.threadID).filter(Boolean),
      activeTurnGenerations: Object.fromEntries(active.map(([id, turn]) => [id, turn.generation])),
      conversationRevisions: Object.fromEntries(this.revisions),
      unstreamedHistoryRevisions: Object.fromEntries(this.unstreamed),
      pendingUserInput: Object.fromEntries(active.filter(([, t]) => t.question).map(([id,t]) => [id,t.question])),
      waitingReplyTurns: Object.fromEntries(active.filter(([, t]) => t.waitingBackground && t.id).map(([id,t]) => [id,t.id])),
      goal: { ...this.goal, observedThreadIDs:[...this.goalThreads.values()] }
    }
  }

  changed(id, outsideStream = false) {
    this.revisions.set(id, (this.revisions.get(id) ?? 0) + 1)
    if (outsideStream) this.unstreamed.set(id, this.revisions.get(id))
    this.emit('runtime', this.snapshot())
  }

  watch(store, args, event, signal,resuming) {
    const chat = store.get('standalone_chats', args.taskID)
    if (chat && !chat.authoredPluginID) require('./errors.cjs').invalid('Read standalone chats through their pages.')
    const id = (chat ?? requireTask(store, args.taskID)).id
    const running = this.turns.get(id)?.generation
    const held=!running && args.awaitHeldTurn && resuming?.has(id)
    if(held) event('awaiting_turn',{taskID:id})
    if (!running && !held && !args.awaitNextTurn) return { watched: false }
    return new Promise(resolve => {
      const end = () => {
        signal.removeEventListener('abort', end)
        this.off(id, update)
        resolve({ watched: true })
      }
      const update = (type, payload) => {
        if (type) event(type, payload)
        else end()
      }
      this.on(id, update)
      signal.addEventListener('abort', end, { once: true })
      if (running) event('watching', { taskID: id })
    })
  }
}
module.exports = { Streams }

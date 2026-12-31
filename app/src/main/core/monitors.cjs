const { randomUUID } = require('node:crypto')
const { AsyncLocalStorage } = require('node:async_hooks')
const { isAbsolute } = require('node:path')
const { fail, invalid, uuid } = require('./errors.cjs')
const { seconds, iso, transaction, blob, decode } = require('./store.cjs')
const { startTime } = require('./provider-io.cjs')
const events = new Set([...require('./event-names.cjs'), '*'])
const positive = n => Number.isSafeInteger(n) && n > 0
function names(trigger) {
  return trigger?.names ?? (trigger?.name ? [trigger.name] : [])
}
function validate(input) {
  const c = { deleteWhenDone: false, timeoutSeconds: 600, ...input }
  if (!positive(c.intervalSeconds)) invalid('Choose an interval of at least 1 second.')
  if (!c.name?.trim() || !isAbsolute(c.workingDirectory ?? '') ||
      !positive(c.timeoutSeconds) || c.ttlSeconds != null && !positive(c.ttlSeconds)) invalid('Invalid monitor settings.')
  if (c.effort && !['low','medium','high','xhigh'].includes(c.effort)) invalid('Invalid effort.')
  if (c.provider && !['claude','codex','opencode'].includes(c.provider)) invalid('Unknown provider.')
  if (c.model && c.provider === 'opencode' && !/^[^/]+\/.+/.test(c.model)) invalid('Expected provider/model.')
  for (const step of c.stopCondition ? [c.stopCondition, c.action] : [c.action]) {
    if (!['script','prompt'].includes(step?.kind) || !step.text?.trim()) invalid('Invalid monitor step.')
  }
  if (c.eventTrigger) {
    const list = names(c.eventTrigger)
    if (!Array.isArray(list) || !list.length) invalid('Choose at least one app event.')
    if (list.some(name => !events.has(name)) ||
        new Set(list).size !== list.length || list.length > 1 && list.includes('*')) invalid('Invalid event trigger.')
  }
  return c
}

class Monitors {
  context = new AsyncLocalStorage()
  runs = new Map()
  constructor(runtime) {
    this.runtime = runtime
    this.db = runtime.store.db
    this.owner = blob({ pid: process.pid, started: startTime(process.pid) })
    this.recover()
    this.timer = setInterval(() => {
      try { this.tick(seconds()) } catch { runtime.log('monitor.tick.failed', {}) }
    }, 500)
  }
  close() {
    clearInterval(this.timer)
    this.closed = true
    for (const run of this.runs.values()) run.abort()
  }
  changed() { this.runtime.events.emit('monitors') }
  get(id) {
    return this.db.prepare('SELECT * FROM monitors WHERE id=?').get(id) ?? fail('not_found', 'Monitor not found.')
  }
  report(row) {
    const history = this.db.prepare('SELECT COUNT(*) AS count, MAX(id) AS latest FROM monitor_notifications WHERE monitorID=? AND id>?').get(row.id, row.readThrough)
    return { id: row.id, configuration: decode(row.configuration), enabled: !!row.enabled,
      completed: !!row.completed, running: !!row.claim, nextRun: iso(row.due) ?? undefined,
      lastRun: iso(row.lastRun) ?? undefined, error: row.error ?? undefined,
      unreadCount: history.count, latestUnread: history.latest ? this.history(row.id, history.latest)[0] : undefined }
  }
  history(id, from = 0) {
    return this.db.prepare('SELECT id,created,message FROM monitor_notifications WHERE monitorID=? AND id>=? ORDER BY id DESC')
      .all(id, from).map(({ id, created, message }) => ({ id, createdAt: iso(created), message }))
  }
  async dispatch(command, args) {
    const db = this.db
    if (command === 'monitor.list') return db.prepare('SELECT * FROM monitors ORDER BY created').all().map(row => this.report(row))
    const create = command === 'monitor.create'
    const id = create ? randomUUID().toUpperCase() : uuid(args.monitorID, 'monitorID')
    const row = create ? null : this.get(id)
    const now = seconds()
    const configuration = create || command === 'monitor.edit' ? validate(args.configuration) : undefined
    if (['monitor.disable','monitor.remove','monitor.edit'].includes(command) && row?.claim) {
      const run = this.runs.get(id)
      if (!run) fail('not_runnable', 'Monitor is running in another application.')
      run.abort()
      await run.finished
    }
    switch (command) {
      case 'monitor.history': return this.history(id)
      case 'monitor.get': return this.report(row)
      case 'monitor.create': case 'monitor.edit': {
        const c = configuration
        transaction(db, () => {
          const due = c.eventTrigger ? null : now + c.intervalSeconds
          const values = [blob(c), c.intervalSeconds, due, c.ttlSeconds ? now + c.ttlSeconds : null, Number(c.deleteWhenDone)]
          if (create) db.prepare('INSERT INTO monitors(configuration,interval,due,expires,deleteWhenDone,created,id) VALUES(?,?,?,?,?,?,?)').run(...values, now, id)
          else db.prepare('UPDATE monitors SET configuration=?, interval=?,due=?,expires=?,deleteWhenDone=?,enabled=1,completed=0,error=NULL WHERE id=?').run(...values, id)
          db.prepare('DELETE FROM monitor_event_subscriptions WHERE monitorID=?').run(id)
          for (const name of names(c.eventTrigger)) db.prepare('INSERT INTO monitor_event_subscriptions VALUES(?,?)').run(id,name)
        })
        break
      }
      case 'monitor.remove':
        db.prepare('DELETE FROM monitors WHERE id=?').run(id)
        this.changed()
        return { removed: true }
      case 'monitor.notify':
        if (!args.message?.trim()) invalid('A message is required.')
        db.prepare('INSERT INTO monitor_notifications(monitorID,created,message) VALUES(?,?,?)').run(id,now,args.message)
        break
      case 'monitor.mark-read':
        db.prepare('UPDATE monitors SET readThrough=MAX(readThrough,?) WHERE id=?').run(args.through,id)
        break
      case 'monitor.disable': case 'monitor.enable': {
        const enabled = command === 'monitor.enable'
        db.prepare('UPDATE monitors SET enabled=?,completed=0,due=? WHERE id=?')
          .run(Number(enabled), enabled && !decode(row.configuration).eventTrigger ? now + row.interval : null, id)
        break
      }
      case 'monitor.run-now':
        if (!this.start(row, now)) fail('not_runnable','Monitor is not runnable.')
        break
      case 'monitor.control': {
        const run = this.runs.get(id)
        if (!run || run.token !== args.runToken || !['disable','stop','delete'].includes(args.disposition)) invalid('Invalid monitor control.')
        run.disposition = args.disposition
        break
      }
      default: fail('unknown_command','Unknown monitor command.')
    }
    this.changed()
    return this.report(this.get(id))
  }
  publish(name, payload) {
    if (!events.has(name) || name === '*') invalid('Unknown event.')
    const event = { name, payload }
    this.runtime.events.emit('domain', event)
    if(['app.focus','app.launched','task.statusChanged'].includes(name)) {
      this.runtime.log('plugin.event.published',{name,taskID:payload.taskID,from:payload.from,to:payload.to})
      const request=this.context.getStore()
      this.runtime.plugins.broadcast(name,payload,{args:request?.arguments,environment:request?.environment})
        .catch(error=>this.runtime.log('plugin.service.failed',{name,error:error.message}))
    }
    const rows = this.db.prepare("SELECT m.* FROM monitor_event_subscriptions s JOIN monitors m ON m.id=s.monitorID WHERE s.eventName IN (?, '*') AND enabled=1 AND completed=0 AND claim IS NULL").all(name)
    for (const row of rows) {
      const fields = decode(row.configuration).eventTrigger.fields ?? {}
      if (Object.entries(fields).every(([key, value]) => payload[key] === value)) this.start(row, seconds(), event)
    }
  }
  changes({ events }) {
    for (const change of events ?? []) {
      if (change.table !== 'board_tasks') continue
      const taskID = change.id
      if (change.action === 'delete') { this.publish('task.deleted', { taskID }); continue }
      const row = this.db.prepare('SELECT title,statusRawValue FROM board_tasks WHERE id=?').get(taskID)
      if (!row) continue
      const payload = { taskID, title: row.title, status: row.statusRawValue }
      if (change.action === 'insert') this.publish('task.created', payload)
      else if (change.fields.includes('statusRawValue') && change.before !== payload.status) {
        this.publish('task.statusChanged', { ...payload, from: change.before, to: payload.status })
        if (payload.status === 'Done') this.publish('task.done', payload)
      } else this.publish('task.updated', payload)
    }
  }
  tick(now) {
    const db = this.db
    if (db.prepare('DELETE FROM monitors WHERE expires<=? AND claim IS NULL').run(now).changes) this.changed()
    for (const row of db.prepare('SELECT * FROM monitors WHERE enabled=1 AND completed=0 AND claim IS NULL AND due<=?').all(now)) {
      if (now - row.due >= row.interval) {
        db.prepare("UPDATE monitors SET due=?,error='Missed polling interval' WHERE id=? AND due=?").run(now+row.interval,row.id,row.due)
        this.changed()
      } else this.start(row, now)
    }
  }
  recover() {
    for (const row of this.db.prepare('SELECT * FROM monitors WHERE claim IS NOT NULL').all()) {
      const owner = decode(row.owner, {})
      if (owner.started && startTime(owner.pid) === owner.started) continue
      const child = decode(row.process, {})
      if (Number.isSafeInteger(child.pid) && child.pid > 1 && child.started && startTime(child.pid) === child.started) {
        try { process.kill(-child.pid, 'SIGKILL') } catch {}
      }
      this.db.prepare("UPDATE monitors SET claim=NULL,owner=NULL,process=NULL,error='Poll interrupted' WHERE claim=?").run(row.claim)
    }
  }
  start(row, now, event) {
    const { id } = row
    const c = decode(row.configuration)
    const run = new AbortController()
    run.token = randomUUID()
    const query = this.db.prepare('UPDATE monitors SET claim=?,owner=?,lastRun=?,due=?,error=NULL WHERE id=? AND enabled=1 AND claim IS NULL AND completed=0 AND due IS ?')
    if (!query.run(run.token,this.owner,now,c.eventTrigger ? null : now+row.interval,id,row.due).changes) return false
    this.runs.set(id,run)
    this.changed()
    const timer = setTimeout(() => run.abort(Error('The monitor poll timed out.')), Math.min(c.timeoutSeconds*1000,2147483647))
    const request = this.context.getStore() ?? {}
    run.finished = require('./monitor-run.cjs').execute(this,run,id,c,event,request)
      .then(() => null, error => run.signal.aborted ? run.signal.reason.message : error.message)
      .then(error => {
        clearTimeout(timer)
        this.runs.delete(id)
        if (this.closed) return
        const completed = run.disposition === 'stop' || (!error && c.eventTrigger?.once === true)
        const disabled = completed || run.disposition === 'disable'
        if (run.disposition === 'delete' || completed && c.deleteWhenDone) {
          this.db.prepare('DELETE FROM monitors WHERE claim=?').run(run.token)
        } else {
          this.db.prepare('UPDATE monitors SET claim=NULL,owner=NULL,process=NULL,error=?,completed=?,enabled=?,due=CASE WHEN ? THEN NULL ELSE due END WHERE claim=?')
            .run(error,Number(completed),Number(!disabled),Number(disabled),run.token)
        }
        this.changed()
      })
    return true
  }
}
module.exports = { Monitors }

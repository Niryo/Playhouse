const { randomUUID } = require('node:crypto')
const { record, taskList } = require('./tasks.cjs')

// Store.write stamps rows and tombstones with one indexed revision per commit.
// Scope cursors to this connection: external writers can bypass Store.write.
const connections = new WeakMap()
function boardFeed(store, cursor) {
  const { db } = store
  if (!connections.has(db)) connections.set(db, { id: randomUUID() })
  const state = connections.get(db)
  const version = db.prepare('PRAGMA data_version').get().data_version
  const prefix = state.id + ':' + version + ':'
  const current = db.prepare("SELECT value FROM store_meta WHERE key='revision'").get().value
  const revision = prefix + current
  const since = typeof cursor === 'string' && cursor.startsWith(prefix) ? Number(cursor.slice(prefix.length)) : NaN
  if (!cursor || cursor !== state.cursor || !Number.isSafeInteger(since) || since < 0 || since > current) {
    const { tasks } = taskList(store, { active: true })
    state.ids = new Set(tasks.map(task => task.id))
    state.cursor = revision
    return { tasks, revision }
  }
  const tasks = [], removed = []
  if (since !== current) {
    for (const row of db.prepare('SELECT * FROM board_tasks WHERE revision>?').iterate(since)) {
      if (row.statusRawValue === 'Done' || row.scheduleKindRawValue === 'recurring') removed.push(row.id)
      else tasks.push(record(row, false))
    }
    for (const row of db.prepare("SELECT id FROM deleted_models WHERE entity='board_tasks' AND revision>?").iterate(since)) {
      removed.push(row.id)
    }
  }
  // createdAt is immutable. Only membership changes need SQLite's exact
  // fractional timestamp ordering (the public ISO timestamps lose precision).
  let order
  if (tasks.some(task => !state.ids.has(task.id)) || removed.some(id => state.ids.has(id))) {
    order = db.prepare(`SELECT id FROM board_tasks WHERE scheduleKindRawValue IS NOT 'recurring'
      AND statusRawValue!='Done' ORDER BY createdAt DESC, id`).all().map(row => row.id)
    state.ids = new Set(order)
  }
  state.cursor = revision
  return { revision, tasks, removed, order }
}
module.exports = { boardFeed }

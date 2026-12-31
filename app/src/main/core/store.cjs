const { DatabaseSync } = require('node:sqlite')
const { mkdirSync, chmodSync } = require('node:fs')
const { join } = require('node:path')
const schema = require('./schema.json')

// Existing Playhouse stores use seconds since 2001, including fractional seconds.
const epoch = Date.UTC(2001, 0, 1)
const seconds = (date = Date.now()) => (date - epoch) / 1000
const iso = value => value == null ? null : new Date(epoch + value * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z')
const blob = value => value == null ? null : Buffer.from(JSON.stringify(value))
const decode = (data, fallback = []) => data == null ? fallback : JSON.parse(Buffer.from(data).toString('utf8'))

function transaction(db, run) {
  db.exec('BEGIN IMMEDIATE')
  try {
    const value = run()
    if (value?.then) throw Error('Store transactions must be synchronous')
    db.exec('COMMIT')
    return value
  } catch (error) {
    db.exec('ROLLBACK')
    throw error
  }
}

function migrate(db) {
  const version = db.prepare('PRAGMA user_version').get().user_version
  if (version > 14) throw Error('This store requires a newer Playhouse version.')
  if (version === 14) return
  const previous=db.prepare('PRAGMA table_info(board_tasks)').all()
  const legacy=previous.length&&!previous.some(column=>column.name.toLowerCase()==='lifecyclerevision')
  db.exec(`
    CREATE TABLE IF NOT EXISTS store_meta (key TEXT PRIMARY KEY NOT NULL, value);
    INSERT OR IGNORE INTO store_meta (key, value) VALUES ('revision', 0);
    CREATE TABLE IF NOT EXISTS deleted_models (
      entity TEXT NOT NULL, id TEXT NOT NULL, revision INTEGER NOT NULL, PRIMARY KEY (entity, id)
    );
    CREATE INDEX IF NOT EXISTS deleted_models_by_revision ON deleted_models(revision);
    CREATE TABLE IF NOT EXISTS monitors (
      id TEXT PRIMARY KEY NOT NULL, configuration BLOB NOT NULL, created REAL NOT NULL,
      interval INTEGER NOT NULL, due REAL, expires REAL, lastRun REAL, error TEXT,
      enabled INTEGER NOT NULL DEFAULT 1, completed INTEGER NOT NULL DEFAULT 0,
      deleteWhenDone INTEGER NOT NULL, readThrough INTEGER NOT NULL DEFAULT 0,
      claim TEXT, owner BLOB, process BLOB, cancelled INTEGER NOT NULL DEFAULT 0, removing INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX IF NOT EXISTS monitors_due ON monitors(due) WHERE enabled = 1 AND completed = 0;
    CREATE INDEX IF NOT EXISTS monitors_claims ON monitors(claim) WHERE claim IS NOT NULL;
    CREATE INDEX IF NOT EXISTS monitors_expiry ON monitors(expires) WHERE expires IS NOT NULL;
    CREATE TABLE IF NOT EXISTS monitor_notifications (
      id INTEGER PRIMARY KEY AUTOINCREMENT, monitorID TEXT NOT NULL REFERENCES monitors(id) ON DELETE CASCADE,
      created REAL NOT NULL, message TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS monitor_notifications_history ON monitor_notifications(monitorID, id DESC);
  `)
  if (!db.prepare("SELECT 1 FROM sqlite_master WHERE name='monitor_event_subscriptions'").get()) {
    db.exec(`
      CREATE TABLE monitor_event_subscriptions (
        monitorID TEXT NOT NULL REFERENCES monitors(id) ON DELETE CASCADE,
        eventName TEXT NOT NULL, PRIMARY KEY (monitorID, eventName)
      );
      CREATE INDEX monitor_subscriptions_event ON monitor_event_subscriptions(eventName, monitorID);
    `)
    if (db.prepare('PRAGMA table_info(monitors)').all().some(col => col.name === 'eventName')) {
      db.exec(`INSERT INTO monitor_event_subscriptions (monitorID, eventName)
        SELECT id, eventName FROM monitors WHERE eventName IS NOT NULL;
        DROP INDEX IF EXISTS monitors_event;`)
    }
  }
  for (const [table, columns] of Object.entries(schema)) {
    db.exec(`CREATE TABLE IF NOT EXISTS ${table} (id TEXT PRIMARY KEY NOT NULL, revision INTEGER NOT NULL DEFAULT 0);
      CREATE INDEX IF NOT EXISTS ${table}_by_revision ON ${table}(revision);`)
    const existing = new Set(db.prepare(`PRAGMA table_info(${table})`).all().map(column => column.name.toLowerCase()))
    for (const [name, type] of Object.entries(columns)) {
      if (!existing.has(name.toLowerCase())) db.exec(`ALTER TABLE ${table} ADD COLUMN "${name}" ${type}`)
    }
  }
  db.exec(`
    CREATE INDEX IF NOT EXISTS board_tasks_by_status ON board_tasks(statusRawValue, createdAt);
    CREATE INDEX IF NOT EXISTS board_tasks_active_schedule ON board_tasks(id)
      WHERE scheduleKindRawValue IS NOT NULL AND NOT schedulePaused;
    CREATE INDEX IF NOT EXISTS board_tasks_pending_continue ON board_tasks(id) WHERE limitContinueAt IS NOT NULL;
    CREATE INDEX IF NOT EXISTS board_tasks_by_epic ON board_tasks(epicID);
    CREATE INDEX IF NOT EXISTS conversation_artifacts_by_task ON conversation_artifacts(taskID, createdAt);
    CREATE INDEX IF NOT EXISTS standalone_chats_by_parallel ON standalone_chats(parallelOfChatID);
    ${legacy?"INSERT OR IGNORE INTO store_meta(key,value) VALUES ('pendingLifecycleReset',1);":''}
    PRAGMA user_version = 14;
  `)
}

function checkedColumns(table, data) {
  const names = Object.keys(data)
  if (!Object.hasOwn(schema, table) || names.some(name => !Object.hasOwn(schema[table], name))) {
    throw Error('Unknown model or column')
  }
  return names
}

// Only used on the core worker. A write publishes one revision after commit,
// even when several records change (e.g. moving a task between epics).
class Store {
  constructor(directory, notify = () => {}) {
    mkdirSync(directory, { recursive: true, mode: 0o700 })
    this.path = join(directory, 'Playhouse-v3.sqlite')
    if (require('node:fs').lstatSync(this.path,{ throwIfNoEntry:false })?.isSymbolicLink()) {
      throw Error('Cannot use a linked task store.')
    }
    this.notify = notify
    this.db = new DatabaseSync(this.path)
    try {
      chmodSync(this.path, 0o600)
      this.db.exec('PRAGMA busy_timeout=30000; PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;')
      transaction(this.db, () => {
        migrate(this.db)
        if(require('node:fs').existsSync(join(directory,'task-lifecycle-v2-reset')))
          this.db.exec("DELETE FROM store_meta WHERE key='pendingLifecycleReset'")
      })
      this.db.exec('CREATE INDEX IF NOT EXISTS board_tasks_legacy_chat ON board_tasks(id) WHERE legacyStandaloneChatMarker=1')
      this.db.exec('CREATE INDEX IF NOT EXISTS board_tasks_drafting ON board_tasks(id) WHERE hasUnsentDraft AND draftEditedAt IS NOT NULL')
      for (const [table, columns] of Object.entries(schema)) {
        this.db.prepare(`SELECT ${Object.keys(columns).join(', ')} FROM ${table} LIMIT 0`)
      }
    } catch (error) {
      this.db.close()
      throw error
    }
  }

  readTask(id, read) {
    if (!this.log) return read()
    const fields = { taskID: id, readID: require('node:crypto').randomUUID(), storePath: this.path, operation: 'BoardTaskManager.requireTask' }
    const started = performance.now()
    this.log('persistence.read.started', fields)
    const value = read()
    this.log('persistence.read.succeeded', { ...fields, durationMilliseconds: Math.round(performance.now() - started) })
    return value
  }

  serializeWrite(id, write) {
    const result = (this.writing ?? Promise.resolve()).then(() => this.withWriteLock(id, write))
    this.writing = result.catch(() => {})
    return result
  }

  async withWriteLock(id, write) {
    const started = performance.now()
    const lock = await require('node:fs/promises').open(join(this.path, '../store-write.lock'),
      require('node:fs').constants.O_RDWR | require('node:fs').constants.O_CREAT | require('node:fs').constants.O_NOFOLLOW, 0o600)
      .catch(error=>{ throw Error("Couldn't open the task-store-write lock: " + error.message) })
    try {
      const { tryLock } = require('./peer.node')
      while (!tryLock(lock.fd)) await require('node:timers/promises').setTimeout(20)
      const fields = { writeID: require('node:crypto').randomUUID(), taskID: id, storePath: this.path,
        lockWaitMilliseconds: Math.round(performance.now() - started) }
      this.log?.('persistence.write.lock_acquired', fields)
      const result = write()
      this.log?.('persistence.write.succeeded', { ...fields, attemptCount: 1, retryCount: 0 })
      return result
    } finally { await lock.close() }
  }

  get(table, id) {
    checkedColumns(table, {})
    return this.db.prepare(`SELECT * FROM ${table} WHERE id=?`).get(id)
  }

  write(run) {
    const db = this.db
    const events = []
    let revision
    function mark(table, id, action, fields = []) {
      revision ??= db.prepare("UPDATE store_meta SET value=value+1 WHERE key='revision' RETURNING value").get().value
      events.push({ table, id, action, fields })
      return revision
    }
    const result = transaction(db, () => run({
      insert(table, row) {
        const names = checkedColumns(table, row)
        db.prepare(`INSERT INTO ${table} (revision, ${names.join(',')}) VALUES (?, ${names.map(() => '?').join(',')})`)
          .run(mark(table, row.id, 'insert'), ...Object.values(row))
        db.prepare('DELETE FROM deleted_models WHERE entity=? AND id=?').run(table, row.id)
      },
      update(table, id, changes) {
        const names = checkedColumns(table, changes)
        if (names.includes('id')) throw Error('Cannot change a model ID')
        if (!names.length) return
        const before = table === 'board_tasks' && names.includes('statusRawValue') ?
          db.prepare('SELECT statusRawValue FROM board_tasks WHERE id=?').get(id)?.statusRawValue : undefined
        const query = db.prepare(`UPDATE ${table} SET revision=?, ${names.map(key => key + '=?').join(',')} WHERE id=?`)
        if (!query.run(mark(table, id, 'update', names), ...Object.values(changes), id).changes) throw Error('Model no longer exists')
        if (before !== undefined) events.at(-1).before = before
        if (table === 'board_tasks' && (before !== undefined || names.includes('scheduleKindRawValue'))) {
          require('./groups.cjs').reopenForMember(db, this, id)
        }
      },
      remove(table, id) {
        checkedColumns(table, {})
        if (!db.prepare(`DELETE FROM ${table} WHERE id=?`).run(id).changes) return
        db.prepare('INSERT OR REPLACE INTO deleted_models (entity,id,revision) VALUES (?,?,?)')
          .run(table, id, mark(table, id, 'delete'))
      }
    }))
    if (events.length) this.notify({ revision, events })
    return result
  }

  close() { this.db.close() }
}

module.exports = { transaction, Store, seconds, iso, blob, decode }

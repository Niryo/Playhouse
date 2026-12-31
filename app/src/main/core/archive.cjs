const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { transaction } = require('./store.cjs')
const { record } = require('./tasks.cjs')
const { invalid } = require('./errors.cjs')

const fold = text => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()

class Archive {
  constructor(transcript) {
    this.db = transcript.db
    try {
      this.db.exec(readFileSync(join(__dirname, 'archive.sql'), 'utf8'))
      this.indexed = true
    } catch (error) {
      if (!/no such module|unrecognized|no such tokenizer/.test(error.message)) throw error
    }
  }

  remove(id) {
    if (!this.indexed) return
    this.db.prepare('DELETE FROM archive_message_fts WHERE rowid IN (SELECT rowid FROM archive_message_keys WHERE task_id=?)').run(id)
    this.db.prepare('DELETE FROM archive_message_keys WHERE task_id=?').run(id)
    this.db.prepare('DELETE FROM archive_indexed_tasks WHERE task_id=?').run(id)
  }

  refresh(id) {
    const db = this.db
    if (!this.indexed || db.prepare('SELECT 1 FROM archive_indexed_tasks WHERE task_id=? AND dirty=0').get(id)) return
    transaction(db, () => {
      this.remove(id)
      const key = db.prepare('INSERT INTO archive_message_keys(task_id,turn_id,message_id) VALUES(?,?,?)')
      const insert = db.prepare('INSERT INTO archive_message_fts(rowid,text) VALUES(?,?)')
      for (const row of db.prepare("SELECT id,turn_id,json_extract(payload,'$.text') AS text FROM conversation_messages WHERE task_id=?").iterate(id)) {
        if (!row.text) continue
        insert.run(key.run(id, row.turn_id, row.id).lastInsertRowid, fold(row.text))
      }
      db.prepare('INSERT INTO archive_indexed_tasks(task_id,dirty) VALUES(?,0)').run(id)
    })
  }

  search(store, { query, scope = 'all' }) {
    if (!query?.trim() || !['titles', 'content', 'all'].includes(scope)) invalid('Use a search term and scope all, titles or content.')
    const needle = fold(query.trim())
    const titles = [], contents = []
    const rows = store.db.prepare("SELECT id, title FROM board_tasks WHERE statusRawValue='Done' ORDER BY completedAt DESC, createdAt DESC").all()
    const requested = new Set()
    for (const row of rows) {
      if (fold(row.title).includes(needle)) {
        if (scope !== 'content') titles.push(row.id)
      } else if (scope !== 'titles') {
        this.refresh(row.id)
        requested.add(row.id)
      }
    }
    const points = Array.from(needle)
    let candidates
    if (this.indexed && points.length >= 3 && requested.size) {
      const phrases = []
      for (let i = 0; i + 2 < points.length && i < 96; i += 3) {
        phrases.push('"' + points.slice(i, i + 3).join('').replaceAll('"', '""') + '"')
      }
      candidates = new Set(this.db.prepare('SELECT DISTINCT task_id FROM archive_message_fts JOIN archive_message_keys ON archive_message_keys.rowid=archive_message_fts.rowid WHERE archive_message_fts MATCH ?')
        .all(phrases.join(' AND ')).map(row => row.task_id))
    }
    const read = this.db.prepare("SELECT json_extract(payload,'$.text') AS text FROM conversation_messages WHERE task_id=?")
    for (const id of requested) {
      if (candidates && !candidates.has(id)) continue
      for (const row of read.iterate(id)) {
        if (row.text && fold(row.text).includes(needle)) { contents.push(id); break }
      }
    }
    return [...titles, ...contents].map(id => record(store.get('board_tasks', id), false))
  }
}
module.exports = { Archive }

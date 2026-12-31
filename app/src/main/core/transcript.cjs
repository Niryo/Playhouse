const { DatabaseSync } = require('node:sqlite')
const { readFileSync, chmodSync } = require('node:fs')
const { join } = require('node:path')
const { randomUUID } = require('node:crypto')
const { seconds, iso, transaction } = require('./store.cjs')
const { fail, invalid } = require('./errors.cjs')

const tables = ['messages', 'activities', 'turns', 'item_aliases', 'call_usage', 'token_usage', 'state']

class Transcript {
  constructor(directory) {
    const file = join(directory, 'Conversations-v1.sqlite')
    const db = this.db = new DatabaseSync(file)
    chmodSync(file, 0o600)
    db.exec('PRAGMA busy_timeout=30000; PRAGMA journal_mode=WAL')
    transaction(db, () => {
      db.exec(readFileSync(join(__dirname, 'transcript.sql'), 'utf8'))
      for (const name of ['messages', 'activities']) {
        const columns = db.prepare('PRAGMA table_info(conversation_' + name + ')').all().map(c => c.name)
        if (!columns.includes('seq')) db.exec('ALTER TABLE conversation_' + name + ' ADD COLUMN seq INTEGER')
        if (name === 'activities' && !columns.includes('is_compaction')) {
          db.exec('ALTER TABLE conversation_activities ADD COLUMN is_compaction INTEGER NOT NULL DEFAULT 0')
        }
      }
      db.exec(readFileSync(join(__dirname, 'transcript-indexes.sql'), 'utf8'))
      db.exec('CREATE TABLE IF NOT EXISTS conversation_migrations(name TEXT PRIMARY KEY)')
      const name='queued-conversation-messages.json'
      if (!db.prepare('SELECT 1 FROM conversation_migrations WHERE name=?').get(name)) {
        let queues
        try { queues=JSON.parse(readFileSync(join(directory,name),'utf8')) }
        catch(error) { if (error.code!=='ENOENT') throw error }
        for (const [id,entries] of Object.entries(queues??{})) {
          const state=this.state(id)
          const pending=state.queuedMessages??=[]
          const known=new Set(pending.map(item=>item.id))
          for (const item of entries) {
            if (!item.id || item.taskID!==id) throw Error('Invalid legacy conversation queue')
            if (known.has(item.id)) continue
            // The old process may have delivered a request just before exit.
            // Preserve answers and attachments but let the user choose to retry.
            const {dispatchingProcessID,enqueuedProcessID,...message}=item
            pending.push({...message,imageDataURLs:item.imageDataURLs??[],state:'needsAction'})
            known.add(item.id)
          }
          this.save(id,state)
        }
        db.prepare('INSERT INTO conversation_migrations VALUES(?)').run(name)
      }
    })
  }

  close() { clearTimeout(this.orderTimer); this.db.close() }

  scheduleOrdering() {
    if (this.orderTimer) return
    this.orderTimer=setTimeout(()=>{
      try {
        const rows=this.db.prepare(`SELECT task_id FROM conversation_messages WHERE seq IS NULL
          UNION SELECT task_id FROM conversation_activities WHERE seq IS NULL`).all()
        for (const {task_id} of rows) this.ensureOrder(task_id,'background')
        this.log?.('conversation.order.background',{numberedConversationCount:rows.length})
      } catch(error) { this.log?.('conversation.order.failed',{code:error.code}) }
    },500)
  }

  remove(id) {
    transaction(this.db, () => {
      for (const name of tables) this.db.prepare('DELETE FROM conversation_' + name + ' WHERE task_id=?').run(id)
    })
  }

  state(id) {
    const row = this.db.prepare('SELECT payload FROM conversation_state WHERE task_id=?').get(id)
    return row ? JSON.parse(row.payload) : { version: 1, segments: [], turns: [] }
  }

  save(id, state) {
    this.db.prepare(`INSERT INTO conversation_state(task_id,payload) VALUES (?,?)
      ON CONFLICT(task_id) DO UPDATE SET payload=excluded.payload`).run(id, JSON.stringify(state))
  }

  hasHistory(id) {
    return !!this.db.prepare('SELECT 1 FROM conversation_turns WHERE task_id=? LIMIT 1').get(id) || !!this.state(id).pendingUserInputRequest
  }

  // Rows imported from releases before sequence numbers are assigned positions
  // once. While numbering, only read IDs and anchors, never message bodies.
  ensureOrder(id,trigger='read') {
    const db = this.db
    if (!['messages', 'activities'].some(table =>
      db.prepare('SELECT 1 FROM conversation_' + table + ' WHERE task_id=? AND seq IS NULL LIMIT 1').get(id))) return
    transaction(db, () => {
      const messages = db.prepare("SELECT id,json_extract(payload,'$.createdAt') created FROM conversation_messages WHERE task_id=? AND turn_id=? ORDER BY position")
      const activities = db.prepare(`SELECT id,json_extract(payload,'$.afterMessageID') AS anchor,json_extract(payload,'$.completedAt') completed
        FROM conversation_activities WHERE task_id=? AND turn_id=? ORDER BY position`)
      const message = db.prepare('UPDATE conversation_messages SET seq=? WHERE task_id=? AND turn_id=? AND id=?')
      const activity = db.prepare(`UPDATE conversation_activities SET seq=?,is_compaction=coalesce(json_extract(payload,'$.isContextCompaction'),0)
        WHERE task_id=? AND turn_id=? AND id=?`)
      let seq = 0
      for (const turn of db.prepare('SELECT id FROM conversation_turns WHERE task_id=? ORDER BY seq').all(id)) {
        const pending = new Map()
        const ordered=messages.all(id,turn.id)
        const time=value=>typeof value==='number'?value*1000+978307200000:Date.parse(value)
        for (const item of activities.all(id, turn.id)) {
          if (!item.anchor && item.completed) item.anchor=ordered.findLast(m=>time(m.created)<=time(item.completed))?.id
          if (!pending.has(item.anchor)) pending.set(item.anchor, [])
          pending.get(item.anchor).push(item.id)
        }
        for (const m of ordered) {
          message.run(++seq, id, turn.id, m.id)
          for (const key of pending.get(m.id) ?? []) activity.run(++seq, id, turn.id, key)
          pending.delete(m.id)
        }
        for (const items of pending.values()) for (const key of items) activity.run(++seq, id, turn.id, key)
      }
      this.log?.('conversation.order.assigned',{trigger,taskID:id,rowCount:seq})
    })
  }

  append(id, turn) {
    this.ensureOrder(id)
    const db = this.db
    transaction(db, () => {
      // Some provider processes restart their ID sequence on resume.
      if (db.prepare('SELECT 1 FROM conversation_turns WHERE task_id=? AND id=?').get(id, turn.id)) {
        turn.id = randomUUID()
      }
      const state = this.state(id)
      if (turn.generation) delete state.pendingPreview
      let segment = state.segments.at(-1)
      if (segment?.provider !== turn.provider) {
        segment = { id: randomUUID(), provider: turn.provider, startedAt: seconds(), codexTurnIDs: [], codexTurnModelIDs: {}, handoffDelivered: false }
        state.segments.push(segment)
      }
      delete segment.pendingBoundary
      if (turn.provider === 'codex') {
        segment.codexTurnIDs.push(turn.id)
        if (turn.model) (segment.codexTurnModelIDs ??= {})[turn.id] = turn.model
      }
      if (turn.mode === 'plan') (state.planTurnIDs ??= []).push(turn.id)
      if (turn.latestDiff) state.latestDiff = turn.latestDiff
      this.save(id, state)
      const sequence = table => db.prepare('SELECT coalesce(max(seq),0) AS n FROM conversation_' + table + ' WHERE task_id=?').get(id).n
      db.prepare('INSERT INTO conversation_turns(task_id,id,segment_id,seq) VALUES(?,?,?,?)').run(id, turn.id, segment.id, sequence('turns') + 1)
      let seq = Math.max(sequence('messages'), sequence('activities'))
      let m = 0, a = 0
      const known = db.prepare('SELECT 1 FROM conversation_messages WHERE task_id=? AND id=? UNION ALL SELECT 1 FROM conversation_activities WHERE task_id=? AND id=? LIMIT 1')
      // Maintenance runs before submission, although the draft already exists
      // in memory while the provider is preparing the turn.
      const beforePrompt=item=>item.isContextCompaction && ['model-switch','cold-resume'].includes(item.compaction?.trigger)
      const ordered=[...turn.items.filter(beforePrompt),...turn.items.filter(item=>!beforePrompt(item))]
      for (const item of ordered) {
        if(beforePrompt(item)) delete item.afterMessageID
        if (known.get(id, item.id, id, item.id)) item.id = randomUUID()
        const payload = { ...item, turnID: turn.id }
        if (item.role) {
          if (turn.reattached) payload.reattached = true
          payload.createdAt ??= seconds()
          payload.imageDataURLs = []
          db.prepare(`INSERT INTO conversation_messages(task_id,turn_id,id,position,payload,image_data_urls,seq)
            VALUES(?,?,?,?,?,?,?)`).run(id, turn.id, item.id, m++, JSON.stringify(payload),
              item.imageDataURLs?.length ? JSON.stringify(item.imageDataURLs) : null, ++seq)
        } else {
          db.prepare(`INSERT INTO conversation_activities(task_id,turn_id,id,position,payload,seq,is_compaction,background_task_id)
            VALUES(?,?,?,?,?,?,?,?)`).run(id, turn.id, item.id, a++, JSON.stringify(payload), ++seq,
              Number(!!item.isContextCompaction), item.backgroundTaskID ?? null)
        }
      }
    })
  }

  history(id, args = {}) {
    this.scheduleOrdering()
    this.ensureOrder(id)
    const db = this.db
    const state = this.state(id)
    const count = (sql, ...values) => db.prepare('SELECT count(*) AS n FROM conversation_messages WHERE task_id=? ' + sql).get(id, ...values).n
    const total = count('')
    const limit = args.limit == null ? total : Number(args.limit)
    if (args.limit != null && (!Number.isInteger(limit) || limit < 1 || !Number.isSafeInteger(limit))) invalid('The history limit must be a positive number of messages.')
    if (args.before && args.after) invalid('Choose before or after, not both.')
    let start = Math.max(0, total - limit), end = total
    if(args.pageTurnID) {
      const anchor=db.prepare('SELECT min(seq) seq FROM conversation_messages WHERE task_id=? AND turn_id=?').get(id,args.pageTurnID)
      if(anchor.seq!=null) {
        start=count('AND seq<?',anchor.seq)
        end=Math.min(total,start+limit)
      }
    }
    if (args.after || args.before) {
      const anchor = db.prepare('SELECT seq FROM conversation_messages WHERE task_id=? AND id=?').get(id, args.after ?? args.before)
      if (!anchor) fail('not_found', 'Conversation message was not found.')
      if (args.after) {
        start = count('AND seq<=?', anchor.seq)
        end = Math.min(total, start + limit)
      } else {
        end = count('AND seq<?', anchor.seq)
        start = Math.max(0, end - limit)
      }
    }
    const latest = args.visibleTurn ? '?' : `(SELECT turn_id FROM conversation_messages
      WHERE task_id=m.task_id AND json_extract(payload,'$.role')='user' AND coalesce(json_extract(payload,'$.internal'),0)=0
      ORDER BY seq DESC LIMIT 1)`
    const images = args.deferImages ? `CASE WHEN turn_id=${latest} THEN image_data_urls END AS image_data_urls,
      image_data_urls IS NOT NULL AND turn_id<>${latest} AS deferred` : 'image_data_urls'
    const rows = db.prepare(`SELECT payload,seq,${images} FROM conversation_messages m
      WHERE task_id=? ORDER BY seq LIMIT ? OFFSET ?`).all(...(args.visibleTurn&&args.deferImages?[args.visibleTurn,args.visibleTurn]:[]),id, end - start, start)
    const messages = rows.map(row => {
      const message = JSON.parse(row.payload)
      if (typeof message.createdAt === 'number') message.createdAt = iso(message.createdAt)
      message.timelineOrder = row.seq
      message.imageDataURLs = row.image_data_urls ? JSON.parse(row.image_data_urls) : []
      if (row.deferred) message.imagesDeferred = true
      if (args.presentation) message.display = require('./comments.cjs').presentation(message)
      return message
    })
    const first = start ? rows[0]?.seq : 0
    const last = end === total ? Number.MAX_SAFE_INTEGER :
      db.prepare('SELECT seq FROM conversation_messages WHERE task_id=? ORDER BY seq LIMIT 1 OFFSET ?').get(id, end).seq
    const providerBoundaries = []
    let previous
    if (state.segments.length>1) {
      const boundaries = db.prepare(`SELECT m.id,t.segment_id FROM conversation_turns t JOIN conversation_messages m
        ON t.task_id=m.task_id AND t.id=m.turn_id WHERE t.task_id=? ORDER BY m.seq`)
      const providers = new Map(state.segments.map(s=>[s.id,s.provider]))
      for (const message of boundaries.iterate(id)) {
        const provider = providers.get(message.segment_id)
        if (previous && provider && previous.provider !== provider) {
          providerBoundaries.push({id:message.id,provider,afterMessageID:previous.id})
        }
        previous = {id:message.id,provider}
      }
    }
    const pending = state.segments.at(-1)?.pendingBoundary
    if (pending && pending.afterMessageID===previous?.id) providerBoundaries.push(pending)
    const page = {messages, providerBoundaries, ...require('./tool-pages.cjs').activities(db,id,first,last,args.deferToolCalls),
      pendingUserInputRequest:state.pendingUserInputRequest,diff:state.latestDiff}
    if (args.limit != null || args.before || args.after) {
      page.earlierMessageCount=start
      page.laterMessageCount=total-end
    }
    if (args.checkSubmission != null) {
      const anchor = args.submittedAfter ? db.prepare('SELECT seq FROM conversation_messages WHERE task_id=? AND id=?').get(id, args.submittedAfter)?.seq : 0
      page.submissionIsRecorded = !!db.prepare(`SELECT 1 FROM conversation_messages WHERE task_id=? AND seq>?
        AND json_extract(payload,'$.role')='user' AND json_extract(payload,'$.text')=? LIMIT 1`).get(id, anchor ?? 0, args.checkSubmission)
    }
    return page
  }

  images(id, ids) {
    const query = this.db.prepare('SELECT image_data_urls,turn_id FROM conversation_messages WHERE task_id=? AND id=?')
    return ids.flatMap(key=>{
      const row=query.get(id,key)
      return row?.image_data_urls ? [{id:key,turnID:row.turn_id,imageDataURLs:JSON.parse(row.image_data_urls)}] : []
    })
  }
}

module.exports = { Transcript }

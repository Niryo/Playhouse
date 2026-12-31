const { invalid, fail } = require('./errors.cjs')
const budget = 2 * 1024 * 1024

function page(db,id,args) {
  const offset = Number(args.offset ?? 0)
  if (!Number.isSafeInteger(offset) || offset < 0) invalid('Invalid offset.')
  const bounds = db.prepare('SELECT seq FROM conversation_activities WHERE task_id=? AND turn_id=? AND id=?')
  const first = bounds.get(id,args.turn,args.first)?.seq
  const last = bounds.get(id,args.turn,args.last)?.seq
  if (first == null || last == null || last < first) fail('not_found','Tool calls not found.')
  const calls = []
  let size = 0
  for (const row of db.prepare(`SELECT payload,seq FROM conversation_activities WHERE task_id=? AND turn_id=?
    AND seq BETWEEN ? AND ? AND is_compaction=0 AND json_extract(payload,'$.childThreadID') IS NULL ORDER BY seq LIMIT -1 OFFSET ?`).iterate(id,args.turn,first,last,offset)) {
    size += Buffer.byteLength(row.payload)
    if (calls.length && size > budget) return { calls,nextOffset:offset+calls.length }
    calls.push({...JSON.parse(row.payload),...(args.timelineOrder && {timelineOrder:row.seq})})
  }
  return {calls}
}

function activities(db,id,first,last,defer) {
  const latest = db.prepare("SELECT turn_id FROM conversation_messages WHERE task_id=? AND coalesce(json_extract(payload,'$.internal'),0)=0 ORDER BY seq DESC LIMIT 1").get(id)?.turn_id
  const counts = Object.create(null)
  const groups = []
  const latestGroup = new Map()
  const result = {activities:[],timelineActivities:[]}
  if (first == null) return result
  const query = db.prepare(`SELECT id,turn_id,seq,is_compaction,json_extract(payload,'$.childThreadID') child,
    json_extract(payload,'$.afterMessageID') anchor,
    coalesce(json_extract(payload,'$.input'),json_extract(payload,'$.title')) LIKE '%playhouse-cli% chat page read %' recall,
    length(cast(payload AS BLOB)) bytes
    FROM conversation_activities WHERE task_id=? AND (is_compaction=1 OR (seq>=? AND seq<?) OR turn_id=?) ORDER BY seq`)
  const hydrate = db.prepare('SELECT payload FROM conversation_activities WHERE task_id=? AND turn_id=? AND id=?')
  const rows = query.all(id,first,last,latest??null)
  for (const row of rows) {
    // Page recalls are named timeline rows. Grouping across one would
    // hide it and return it a second time when the user expands the group.
    if (!row.anchor || row.is_compaction || row.child) continue
    if (row.recall) {
      latestGroup.delete(row.anchor)
      continue
    }
    const group = latestGroup.get(row.anchor)
    if (group && group[0].turn_id===row.turn_id) group.push(row)
    else {
      const items=[row]
      groups.push(items)
      latestGroup.set(row.anchor,items)
    }
  }
  let inlineBudget = budget
  for (const items of groups) {
    const anchor=items[0].anchor
    // A single call renders as a row. Defer only a group or an oversized
    // call, keeping the combined cost of inline rows bounded per page.
    if (defer && items.length === 1 && items[0].bytes <= inlineBudget) {
      inlineBudget -= items[0].bytes
      continue
    }
    let size = 0
    for (let i=items.length-1;i>=0;i--) {
      const item = items[i]
      if (defer) {
        if (i) item.skip = true
        else item.summary = {count:items.length,lastID:items.at(-1).id}
      } else if ((size+=item.bytes)>budget && i<items.length-1) {
        counts[anchor]=items.length
        item.skip=true
        if (item.turn_id===latest) result.omittedActivityCount=(result.omittedActivityCount??0)+1
      }
    }
  }
  for (const row of rows) {
    if (row.skip) continue
    const data = row.summary ? {id:row.id,turnID:row.turn_id,afterMessageID:row.anchor,title:'',detail:'',status:'completed'}
      : JSON.parse(hydrate.get(id,row.turn_id,row.id).payload)
    const entry = timeline => ({...data,...(timeline && {timelineOrder:row.seq}),
      ...(row.summary && {deferredToolCalls:{...row.summary,usesTimelineOrder:timeline}})})
    if (row.turn_id===latest || row.is_compaction) result.activities.push(entry(!!row.is_compaction))
    if ((row.seq>=first && row.seq<last) || (row.turn_id===latest && last===Number.MAX_SAFE_INTEGER)) result.timelineActivities.push(entry(true))
  }
  if (Object.keys(counts).length) result.toolCallCounts=counts
  return result
}
module.exports = {page,activities}

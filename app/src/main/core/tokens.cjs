const { decode, blob, seconds } = require('./store.cjs')
const { uuid, fail } = require('./errors.cjs')

const keys = ['inputTokens','outputTokens','cacheReadTokens','cacheCreationTokens']
const column = key => 'total'+key[0].toUpperCase()+key.slice(1)
const sum = values => values.reduce((n,value)=>n+(Number(value)||0),0)
const total = usage => sum(keys.map(k=>usage[k]))
function buckets(raw,provider) {
  const cacheReadTokens = raw.cache_read_input_tokens ?? raw.cached_input_tokens ?? raw.cachedInputTokens ?? raw.cacheReadTokens ?? 0
  return {
    inputTokens:Math.max(0,(raw.input_tokens ?? raw.inputTokens ?? 0)-(provider==='codex'?cacheReadTokens:0)),
    outputTokens:raw.output_tokens ?? raw.outputTokens ?? 0,
    cacheCreationTokens:raw.cache_creation_input_tokens ?? raw.cacheWriteInputTokens ?? raw.cacheCreationTokens ?? 0,
    cacheReadTokens
  }
}

function call(turn,id,agent,raw) {
  if (!raw || !id) return
  const usage = buckets(raw,turn.provider)
  if (!total(usage)) return
  turn.calls ??= new Map()
  turn.calls.set(id,{ agent,usage })
}

function mark(turn) {
  if (!turn.calls) return
  let finals = 0
  for (const item of turn.items) {
    if (item.phase === 'final_answer' && !item.asyncQuestions) {
      const previous = item.id
      item.id = turn.id+'-final-'+(++finals)
      for (const other of turn.items) if (other.afterMessageID === previous) other.afterMessageID = item.id
    }
  }
  for (const { target,usage,agent } of turn.calls.values()) {
    if (target && !agent && target.role !== 'user') {
      const mark = target.callTokenUsage ??= { calls:0,usage:buckets({}) }
      mark.calls++
      for (const k of keys) mark.usage[k] += usage[k]
    }
  }
}

function aggregate(calls) {
  const sent = calls.map(({usage})=>total(usage)-usage.outputTokens)
  return { calls:calls.length,sentTokens:sum(sent),outputTokens:sum(calls.map(c=>c.usage.outputTokens)),
    lastContextTokens:sent.at(-1) ?? 0,
    tokensExcludingCacheReads:sum(calls.map(c=>total(c.usage)-c.usage.cacheReadTokens)) }
}

function snapshot(turn) {
  const calls = [...(turn.calls?.values() ?? [])]
  const groups = Map.groupBy(calls,c=>c.agent ?? '')
  const main = aggregate(groups.get('') ?? [])
  groups.delete('')
  return { provider:turn.provider,updatedAt:seconds(),main,
    subagents:Object.fromEntries([...groups].map(([agent,list])=>[agent,aggregate(list)])) }
}

function summary(snapshots) {
  const rows = Object.values(snapshots).sort((a,b)=>a.updatedAt-b.updatedAt)
  const main = rows.map(r=>r.main).filter(Boolean)
  const subs = rows.flatMap(r=>Object.values(r.subagents ?? {}))
  function stats(items) {
    const result = { calls:sum(items.map(v=>v.calls)), sentTokens:sum(items.map(v=>v.sentTokens)),outputTokens:sum(items.map(v=>v.outputTokens)) }
    if (items.every(v=>v.tokensExcludingCacheReads != null)) result.tokensExcludingCacheReads = sum(items.map(v=>v.tokensExcludingCacheReads))
    return result
  }
  const all = stats([...main,...subs])
  const finalTranscriptTokens = main.at(-1)?.lastContextTokens ?? 0
  return { available:!!all.calls,totalCalls:all.calls,totalSentTokens:all.sentTokens,totalOutputTokens:all.outputTokens,
    finalTranscriptTokens,totalTokensExcludingCacheReads:all.calls ? all.tokensExcludingCacheReads : undefined,
    mainAgent:{ ...stats(main),finalTranscriptTokens },subagents:{ ...stats(subs),count:subs.length } }
}

function counter(row) {
  const totalTokens = sum(keys.map(k=>row[column(k)]))
  const { available, totalSentTokens,totalCalls,finalTranscriptTokens } = summary(decode(row.callUsageSnapshotsData,{}))
  if (totalTokens || available) return { totalTokens,hasCallUsage:available,totalSentTokens,totalCalls,finalTranscriptTokens,counterTokens:available?totalSentTokens:totalTokens }
}

function save(runtime,id,turn) {
  if (!turn.usage && !turn.calls?.size) return
  const { store } = runtime
  const chat = store.get('standalone_chats',id)
  const row = chat ?? store.get('board_tasks',id)
  if (!row) return
  const usage = turn.usage ?? buckets({},turn.provider)
  const stats = snapshot(turn)
  const snapshots = decode(row.callUsageSnapshotsData,{})
  const tools = [...new Set(turn.items.filter(item=>item.kind).map(item=>item.kind))]
  const data = { id:turn.id,sessionID:turn.threadID,provider:turn.provider,usage,totalTokens:total(usage),tools,createdAt:seconds(),modelID:turn.model }
  const db = runtime.transcript.db
  const position = db.prepare('SELECT coalesce(max(position),0)+1 n FROM conversation_token_usage WHERE task_id=?').get(id).n
  db.prepare('INSERT INTO conversation_token_usage(task_id,id,position,payload) VALUES(?,?,?,?)').run(id,turn.id,position,JSON.stringify(data))
  if (turn.calls?.size) snapshots[turn.provider+':'+turn.id] = stats
  const patch = { callUsageSnapshotsData:blob(snapshots) }
  for (const k of keys) patch[column(k)] = (row[column(k)] ?? 0)+usage[k]
  store.write(tx=>tx.update(chat?'standalone_chats':'board_tasks',id,patch))
  turn.calls = undefined
  turn.usage = undefined
}

async function read(runtime,args) {
  const id = uuid(args.taskID)
  const row = runtime.store.get('standalone_chats',id) ?? require('./tasks.cjs').requireTask(runtime.store,id)
  const turnID = args.turnID ?? args.turn
  const turns = runtime.transcript.db.prepare('SELECT payload FROM conversation_token_usage WHERE task_id=? ORDER BY position').all(id)
    .map(r=>JSON.parse(r.payload)).filter(t=>!turnID || t.id===turnID)
  if (turnID && !turns.length) fail('not_found','That turn is not in this conversation.')
  const usage = Object.fromEntries(keys.map(k=>[k,turnID?turns[0].usage[k]:row[column(k)] ?? 0]))
  const tools = new Map()
  for (const t of turns) for (const key of t.tools ?? []) {
    const value = tools.get(key) ?? { id:key,turnCount:0,totalTokens:0 }
    value.turnCount++
    value.totalTokens += t.totalTokens
    tools.set(key,value)
  }
  const snapshots = decode(row.callUsageSnapshotsData,{})
  let callUsage = summary(turnID ? [snapshots[turns[0].provider+':'+turnID]].filter(Boolean) : snapshots)
  if (turnID || row.claudeSessionID && !callUsage.available) {
    const logs = await require('./request-log.cjs').agents(runtime,args)
    if (logs.length) {
      const calls = logs.map(log=>aggregate(log.rowsByRequest.map(r=>({ usage:r.usage }))))
      callUsage = summary([{ main:calls[0],subagents:calls.slice(1) }])
    }
  }
  const {contextCompactions=[],promptCacheMisses=[]}=runtime.transcript.state(id)
  return { taskID:id,contextCompactions,promptCacheMisses,usage,totalTokens:total(usage),turns,callUsage,tools:[...tools.values()],
    tokensExcludingCacheReads:callUsage.totalTokensExcludingCacheReads ?? total(usage)-usage.cacheReadTokens }
}
module.exports = { mark,buckets,call,counter,save,read }

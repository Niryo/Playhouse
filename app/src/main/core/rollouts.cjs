const fs = require('node:fs/promises')
const { join } = require('node:path')
const { homedir } = require('node:os')
const { buckets } = require('./tokens.cjs')

async function parse(path,session,id,scope) {
  const file = await fs.open(path,'r')
  const deferred = [],pending = [],all = [],rowsByRequest = [],labels = new Map(),misses = []
  let history = [],instructions = '',compactions = 0,sentTokens = 0
  function item(kind,label,text,call) {
    const row = { id:all.length,agent:id,kind,label,text,call,textLength:text.length,requests:0,tokens:0,
      preview:text.slice(0,400).split(/[\r\n]+/).filter(Boolean).join(' ')+(text.length>400?'…':''),inFinalTranscript:false }
    all.push(row)
    return row
  }
  function convert(p) {
    if (p.type === 'message') {
      const text = p.content.map(c=>c.text ?? '').join('\n')
      return item(p.role+'Text',p.role[0].toUpperCase()+p.role.slice(1)+' message',text)
    }
    if (p.type.endsWith('_call_output')) {
      const call = labels.get(p.call_id)
      return item('toolResult',call?.label ?? 'Tool',typeof p.output==='string'?p.output:JSON.stringify(p.output ?? ''),call?.text)
    }
    if (p.type.endsWith('_call')) {
      const label = (p.namespace ? p.namespace.replace(/^mcp__/,'')+'/' : '')+p.name
      const text = label+' '+(p.input ?? p.arguments ?? '')
      labels.set(p.call_id,{label,text})
      return item('toolCall',label,text)
    }
    if (p.type==='reasoning') return item('thinking','Reasoning','[encrypted reasoning: '+(p.encrypted_content?.length ?? 0)+' characters]')
    return item('other',p.type==='compaction'?'Compaction summary':p.type,'')
  }
  const hidden = item('hiddenOverhead','Tool definitions and other context Codex does not save','')
  let system
  try {
    for await (const line of file.readLines()) {
      let event
      try { event = JSON.parse(line) } catch { continue }
      const p = event.payload
      if (event.type==='session_meta') {
        if (p.id !== session) return
        instructions = p.base_instructions?.text ?? ''
        system = item('systemPrompt','Codex base instructions',instructions)
      }
      if (event.type==='response_item') pending.push(p)
      if (event.type==='compacted') {
        compactions++
        history = []
        deferred.length = 0
        pending.splice(0,pending.length,...(p.replacement_history ?? []))
      }
      if (!system || event.type!=='token_usage_record') continue
      const usage = buckets(p.usage,'codex')
      const context = usage.inputTokens+usage.cacheReadTokens
      const previous = rowsByRequest.at(-1)?.context ?? 0
      if (previous && usage.cacheReadTokens < previous/2 && context >= previous) misses.push({agent:id,request:rowsByRequest.length+1})
      // The usage event follows the model output. That output first enters the next request.
      const output = pending.findIndex(p=>p.role==='assistant' || p.type==='reasoning' || p.type.endsWith('_call'))
      for (const payload of [...deferred.splice(0),...pending.splice(0,output<0?pending.length:output)]) history.push({payload,row:convert(payload)})
      deferred.push(...pending.splice(0))
      const rows = [hidden,system,...history.map(e=>e.row)]
      const fresh = rows.filter(row=>!row.requests)
      let remaining = Math.max(0,context-rows.reduce((n,r)=>n+r.tokens,0))
      if (!hidden.requests) {
        hidden.tokens = Math.max(0,remaining-Math.ceil(rows.reduce((n,r)=>n+r.textLength,0)/4))
        remaining -= hidden.tokens
      }
      let weight = fresh.reduce((n,r)=>n+Math.max(1,r.textLength),0)-Number(!hidden.requests)
      for (const row of fresh) if (row!==hidden) {
        row.tokens = Math.floor(remaining*Math.max(1,row.textLength)/weight)
        remaining -= row.tokens
        weight -= Math.max(1,row.textLength)
      }
      for (const row of rows) row.requests++
      if (scope && (Date.parse(event.timestamp)<scope.from || Date.parse(event.timestamp)>scope.to)) continue
      sentTokens += context
      rowsByRequest.push({rows,usage,context,r:{ body:{instructions,input:history.map(h=>h.payload)} }})
    }
  } finally { await file.close() }
  if (!rowsByRequest.length) return
  for (const row of rowsByRequest.at(-1).rows) row.inFinalTranscript = true
  return { agent:{id,compactions,sentTokens,requests:rowsByRequest.length,finalTranscriptTokens:rowsByRequest.at(-1).context},all,rowsByRequest,misses }
}

async function logs(runtime,args,row,turn,turns) {
  const session = turn?.sessionID ?? row.codexThreadID
  if (!session || (runtime.profile.test && !args.__codexHome)) return []
  const root = join(args.__codexHome ?? join(homedir(),'.codex'),'sessions')
  if (runtime.profile.test) {
    const resolved = await fs.realpath(root).catch(()=>null)
    if (!resolved?.startsWith(await fs.realpath(runtime.profile.request.dataDirectory)+'/')) return []
  }
  const result = []
  const snapshots = require('./store.cjs').decode(row.callUsageSnapshotsData,{})
  const children = new Set(Object.values(snapshots).flatMap(snapshot=>Object.keys(snapshot.subagents ?? {})))
  const previous = turn && turns[turns.indexOf(turn)-1]
  const scope = turn && { from:previous ? Date.UTC(2001,0,1)+previous.createdAt*1000 : 0,to:Date.UTC(2001,0,1)+turn.createdAt*1000 }
  async function scan(path,depth) {
    for (const entry of await fs.readdir(path,{withFileTypes:true}).catch(()=>[])) {
      if (entry.isDirectory() && depth<3 && /^\d+$/.test(entry.name)) await scan(join(path,entry.name),depth+1)
      if (!entry.isFile() || !entry.name.startsWith('rollout-') || !entry.name.endsWith('.jsonl')) continue
      const index = entry.name.indexOf('-'+session)
      if (index<0) continue
      const key = entry.name.slice(index+1,-6)
      if (key!==session && !children.has(key)) continue
      const parsed = await parse(join(path,entry.name),key,key===session?'codex':'codex/'+key,scope)
      if (parsed) result.push(parsed)
    }
  }
  await scan(root,0)
  return result.sort((a,b)=>a.agent.id.localeCompare(b.agent.id))
}
module.exports = { logs }

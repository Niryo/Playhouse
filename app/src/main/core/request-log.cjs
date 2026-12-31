const fs = require('node:fs/promises')
const { createHash } = require('node:crypto')
const { join } = require('node:path')
const { homedir } = require('node:os')
const { uuid,fail,invalid } = require('./errors.cjs')
const { buckets } = require('./tokens.cjs')
const sorted = x => Array.isArray(x) ? x.map(sorted) : x && typeof x === 'object'
  ? Object.fromEntries(Object.keys(x).sort().map(k=>[k,sorted(x[k])])) : x
const hash = message => createHash('sha256').update(JSON.stringify(sorted(message))).digest('hex')
const name = text => text.replace(/^mcp__([^_]+)__/,'$1/')
const sum = rows => rows.reduce((n,r)=>n+r.tokens,0)
const preview = text => text.slice(0,400).split(/[\r\n\v\f\x85\u2028\u2029]/).filter(Boolean).join(' ')+(text.length>400?'…':'')
const positive = (value,fallback,min=1) => {
  if (value == null) return fallback
  if (!Number.isSafeInteger(+value) || +value < min) invalid('Invalid page number or size.')
  return Number(value)
}

async function load(path,id,scope) {
  const file = await fs.open(path,'r')
  const blobs = new Map(), shapes = new Map(), requests = [], byID = new Map()
  let group = [], last
  function flush() {
    if (!group.length) return
    const message = { role:group[0].role,content:group.flatMap(m=>m.content) }
    blobs.set(hash(message),message)
    group = []
  }
  try {
    for await (const line of file.readLines()) {
      let row
      try { row = JSON.parse(line) } catch { continue }
      if (row.type === 'api-request-shape') shapes.set(row.shapeHash,row.shape)
      if (row.type === 'api-request-blob') blobs.set(row.hash,row.message)
      if (row.type === 'api-request') {
        flush()
        const base = byID.get(row.base)
        const request = { ...row,shape:shapes.get(row.shapeHash) ?? {}, chain:[...(base?.chain ?? []).slice(0,row.keep),...(row.tail ?? [])] }
        byID.set(row.id,request)
        requests.push(request)
        last = request
      }
      if (row.message && ['assistant','user'].includes(row.type)) {
        if (group.length && group[0].role !== row.message.role) flush()
        group.push(row.message)
        const request = byID.get(row.requestRef) ?? last
        if (request && row.message.usage) request.usage = buckets(row.message.usage,'claude')
      }
    }
  } finally { await file.close() }
  const selected = scope == null ? requests : requests.filter(r=>r.turn === scope)
  return { id,requests:selected,blobs }
}

function mapAgent({id,requests,blobs}) {
  const all = [], labels = new Map(), bases = new Map(), shapes = new Map(), rowsByRequest = []
  const misses = []
  let sentTokens = 0,compactions = 0,previous = 0
  function item(kind,label,text,call) {
    const row = { id:all.length,agent:id,kind,label,text,call,preview:preview(text),textLength:text.length,tokens:0,requests:0,inFinalTranscript:false }
    all.push(row)
    return row
  }
  function blockRow(block,role) {
    if (block.type === 'tool_use') {
      const label = name(block.name)
      const text = label+' '+JSON.stringify(block.input)
      labels.set(block.id,{label,text})
      return item('toolCall',label,text)
    }
    if (block.type === 'tool_result') {
      const call = labels.get(block.tool_use_id)
      return item('toolResult',call?.label ?? 'Tool',typeof block.content === 'string'?block.content:JSON.stringify(block.content ?? ''),call?.text)
    }
    const text = typeof block === 'string' ? block : block.text ?? JSON.stringify(block)
    const reminder = text.startsWith('<system-reminder>')
    return item(reminder?'systemReminder':role==='assistant'?'assistantText':'userText',
      preview(text.replace(/^<system-reminder>\s*|\s*<\/system-reminder>$/g,'')).slice(0,100),text)
  }
  for (const r of requests) {
    if (!shapes.has(r.shapeHash)) {
      const rows = []
      for (const block of r.shape.system ?? []) rows.push(item('systemPrompt','System prompt (part '+(rows.length+1)+')',block.text ?? String(block)))
      for (const tool of r.shape.tools ?? []) rows.push(item('toolDefinition','Tool definition: '+name(tool.name),JSON.stringify(tool)))
      shapes.set(r.shapeHash,rows)
    }
    const base = bases.get(r.base) ?? []
    if (r.keep < base.length) compactions++
    const chain = base.slice(0,r.keep)
    for (const digest of r.tail ?? []) {
      const message = blobs.get(digest)
      const blocks = message ? Array.isArray(message.content) ? message.content : [message.content] : []
      chain.push(blocks.map(b=>blockRow(b,message.role)))
    }
    bases.set(r.id,chain)
    const rows = [...shapes.get(r.shapeHash),...chain.flat()]
    const usage = r.usage ?? buckets({})
    const context = usage.inputTokens+usage.cacheReadTokens+usage.cacheCreationTokens
    if (previous && context >= previous && r.keep && r.keep === base.length && !usage.cacheReadTokens) misses.push({agent:id,request:rowsByRequest.length+1})
    previous = context
    sentTokens += context
    const fresh = rows.filter(row=>!row.requests)
    let remaining = Math.max(0,context-sum(rows)),weight = fresh.reduce((n,row)=>n+row.textLength,0)
    for (const row of fresh) {
      row.tokens = weight ? Math.floor(remaining*row.textLength/weight) : 0
      weight -= row.textLength
      remaining -= row.tokens
    }
    for (const row of rows) row.requests++
    rowsByRequest.push({ rows,usage,context,r })
  }
  const final = rowsByRequest.at(-1)
  for (const row of final?.rows ?? []) row.inFinalTranscript = true
  const agent = { id, requests:requests.length,sentTokens,finalTranscriptTokens:final?.context ?? 0,compactions }
  return {agent,all,rowsByRequest,misses,blobs}
}

async function agents(runtime,args) {
  const id = uuid(args.taskID)
  const row = runtime.store.get('standalone_chats',id) ?? require('./tasks.cjs').requireTask(runtime.store,id)
  const turns = runtime.transcript.db.prepare('SELECT payload FROM conversation_token_usage WHERE task_id=? ORDER BY position').all(id).map(t=>JSON.parse(t.payload))
  const turnID = args.turn ?? args.turnID
  const turn = turnID && turns.find(t=>t.id === turnID)
  if (turnID && !turn) fail('not_found','That turn is not in this conversation.')
  const provider = turn?.provider ?? row.conversationProviderRawValue
  if (provider === 'opencode') return require('./open-log.cjs').logs(runtime,row,turn,turns)
  if (provider === 'codex') return require('./rollouts.cjs').logs(runtime,args,row,turn,turns)
  if (provider !== 'claude') return []
  if (turn && !turn.sessionID && runtime.store.get('standalone_chats',id)) {
    const db = require('./chat.cjs').pages(runtime).db
    const pages = db.prepare('SELECT rowid,* FROM chat_pages WHERE chat_id=? ORDER BY rowid').all(id)
    const messages = db.prepare('SELECT DISTINCT turn_id,page_id FROM chat_messages JOIN chat_pages ON chat_pages.id=page_id WHERE chat_id=?').all(id)
    for (const t of turns) {
      const pageID = messages.find(m=>m.turn_id===t.id)?.page_id
      const index = pages.findIndex(p=>p.id===pageID)
      t.sessionID ??= pages[index]?.provider_session_id ?? pages[index-1]?.provider_session_id
    }
  }
  const session = turn?.sessionID ?? row.claudeSessionID
  if (!session || !/^[a-zA-Z0-9_-]+$/.test(session)) return []
  if (runtime.profile.test && !args.__claudeConfigDirectory) return []
  const root = join(args.__claudeConfigDirectory ?? join(homedir(),'.claude'),'projects')
  if (runtime.profile.test) {
    const resolved = await fs.realpath(root).catch(()=>null)
    const profile = await fs.realpath(runtime.profile.request.dataDirectory)
    if (!resolved || !resolved.startsWith(profile+'/')) return []
  }
  for (const dir of await fs.readdir(root,{ withFileTypes:true }).catch(()=>[])) {
    if (!dir.isDirectory()) continue
    const project = join(root,dir.name)
    const path = join(project,session+'.jsonl')
    if (!(await fs.lstat(path).catch(()=>null))?.isFile()) continue
    const log = await load(path,'claude')
    if (turn) {
      const groups = []
      for (const r of log.requests) {
        if (!r.base || !groups.length) groups.push([])
        groups.at(-1).push(r)
      }
      const index = turns.filter(t=>t.sessionID===session).findIndex(t=>t.id===turnID)
      log.requests = groups[index] ?? []
    }
    const result = [mapAgent(log)]
    if (!turn) {
      const folder = join(project,session,'subagents')
      if (await fs.realpath(folder).catch(()=>null) !== join(await fs.realpath(project),session,'subagents')) return result.filter(r=>r.agent.requests)
      for (const entry of await fs.readdir(folder,{withFileTypes:true}).catch(()=>[])) {
        const match = /^agent-(.+)\.jsonl$/.exec(entry.name)
        if (entry.isFile() && match) result.push(mapAgent(await load(join(folder,entry.name),'claude/'+match[1])))
      }
    }
    return result.filter(r=>r.agent.requests)
  }
  return []
}

function waste(logs) {
  const tools = new Map(),servers = new Map(),overhead = [],duplicates = []
  for (const {agent,all} of logs) {
    const seen = new Map()
    for (const row of all) {
      if (row.kind === 'systemPrompt' || row.kind === 'toolDefinition' || row.kind === 'hiddenOverhead') {
        if (agent !== logs[0].agent) continue
        const label = row.label.replace('Tool definition: ','')
        if (row.kind === 'toolDefinition' && label.includes('/')) {
          const id = label.split('/')[0]
          const server = servers.get(id) ?? { id,tools:0,calls:0,totalTokens:0,definitionTokens:0 }
          server.tools++
          server.definitionTokens += row.tokens
          servers.set(id,server)
        } else overhead.push({ ...row, text:undefined,everyRequest:row.requests === agent.requests })
      }
      if (!['toolCall','toolResult'].includes(row.kind)) continue
      const id = row.label
      const tool = tools.get(id) ?? { id,server:id.includes('/')?id.split('/')[0]:undefined,calls:0,totalTokens:0,resultTokens:0,largestResultTokens:0 }
      if (row.kind === 'toolCall') tool.calls++
      else {
        tool.resultTokens += row.tokens
        tool.largestResultTokens = Math.max(tool.largestResultTokens,row.tokens)
        if (row.textLength > 100) {
          const repeat = seen.get(row.text) ?? { agent:agent.id,label:id,copies:0,tokensPerCopy:row.tokens }
          repeat.copies++
          seen.set(row.text,repeat)
        }
      }
      tool.totalTokens += row.tokens
      tools.set(id,tool)
    }
    for (const value of seen.values()) if (value.copies>1) duplicates.push({...value,wastedTokens:(value.copies-1)*value.tokensPerCopy})
  }
  for (const server of servers.values()) {
    for (const tool of tools.values()) if (tool.server === server.id) {
      server.calls += tool.calls
      server.totalTokens += tool.totalTokens
    }
    const requests = logs[0].agent.requests
    overhead.push({ label:'MCP server '+server.id+' · '+server.tools+' tool definitions',tokens:server.definitionTokens,requests,everyRequest:true })
  }
  const wasters = logs.flatMap(log=>log.all.filter(row=>row.kind!=='hiddenOverhead').map(({text,call,...row})=>({ ...row,item:row.id,rentTokens:row.tokens*row.requests }))).sort((a,b)=>b.tokens-a.tokens)
  return { available:!!logs.length,agents:logs.map(l=>l.agent),wasters,tools:[...tools.values()].sort((a,b)=>b.totalTokens-a.totalTokens),
    servers:[...servers.values()],overhead,duplicates,cacheMisses:logs.flatMap(l=>l.misses) }
}

function requestPage(log,number) {
  const count = log.rowsByRequest.length
  const selected = log.rowsByRequest[number-1]
  if (!selected) fail('not_found','This agent made '+count+' requests.')
  const { rows,context,usage,r } = selected
  const positions = new Map()
  rows.forEach(({text,kind},i)=>{
    if (!text || kind==='hiddenOverhead') return
    if (!positions.has(text)) positions.set(text,[])
    positions.get(text).push(i)
  })
  const items = rows.map((row,position)=>{
    const copies = row.kind==='hiddenOverhead' ? [] : positions.get(row.text) ?? []
    const repeated = copies.length>1 ? { first:copies[0],copy:copies.indexOf(position)+1,copies:copies.length } : undefined
    return { ...row,position,repeated }
  })
  const exact = !r.body && r.chain.every(digest=>log.blobs.has(digest))
  return { items,r,request:{ number,count,latest:count,querySource:r.querySource,timestamp:r.timestamp,items:items.length,repeatedItems:items.filter(item=>item.repeated).length,
    exact,contextTokens:context,inputTokens:usage.inputTokens,outputTokens:usage.outputTokens,
    cacheReadTokens:usage.cacheReadTokens,cacheWriteTokens:r.body&&!r.openCode?undefined:usage.cacheCreationTokens,itemTokens:sum(items),
    note:r.openCode?"Reconstructed: OpenCode resends the session's messages before each answer.":r.body?'Reconstructed: Codex resends the whole history, excluding unsaved tool definitions.':exact?"Exact: rebuilt from Claude Code's request log.":'Some request messages are missing.',
    tokenNote:'Estimated item sizes add up to the input the provider reported.' } }
}

function exportPage(log,page,format) {
  const { items,request,r } = page
  let text
  if (format === 'json') {
    const body = r.body ?? structuredClone({ ...r.params,...r.shape,messages:r.chain.map(digest=>log.blobs.get(digest)) })
    for (const {path,value} of r.cacheControl ?? []) {
      let node = body
      for (const key of path) node = node && Object.hasOwn(node,key) ? node[key] : null
      if (node && typeof node === 'object') node.cache_control = value
    }
    text = JSON.stringify(body,null,2).replace(/^( +"(?:[^"\\]|\\.)*"):/gm,'$1 :')
  } else if (format === 'text') {
    text = 'Request '+request.number+' of '+request.count+' · Claude main agent\nReported input: '+request.contextTokens+
      ' tokens (uncached '+request.inputTokens+' · cache read '+request.cacheReadTokens+' · cache write '+request.cacheWriteTokens+')\n'
    for (const row of items) {
      const repeat = row.repeated ? ' · duplicate '+row.repeated.copy+' of '+row.repeated.copies : ''
      text += '\n===== #'+(row.position+1)+' · '+row.kind+' · '+row.label+' · '+row.tokens+' tokens'+repeat+' =====\n'+row.text+'\n'
    }
  } else invalid('Unknown export format.')
  return { format,text,request:request.number,items:items.length,exact:request.exact }
}

async function dispatch(runtime,command,args) {
  const logs = await agents(runtime,args)
  if (command === 'task.token-waste') return waste(logs)
  const log = args.agent ? logs.find(l=>l.agent.id===args.agent) : logs[0]
  const offset = positive(args.offset,0,0)
  const limit = positive(args.limit,100)
  const scope = args.scope ?? 'final',order = args.order ?? 'transcript'
  if (!['request','all','final'].includes(scope) || !['transcript','size'].includes(order)) invalid('Invalid scope or order.')
  if (!log) {
    if (!args.agent && command === 'task.raw-input') return { scope,order,offset,query:args.query??"",maxTokens:0,total:0,totalTokens:0,agents:[],rows:[] }
    fail('not_found','No matching model input.')
  }
  const agent = log.agent.id
  if (command === 'task.raw-input-text') {
    const row = log.all[positive(args.item,null,0)]
    if (!row) fail('not_found','Unknown input item.')
    const length = positive(args.length,16384)
    let end = Math.min(offset+length,row.text.length)
    if (end < row.text.length) {
      const newline = row.text.lastIndexOf('\n',end-1)
      if (newline >= offset) end = newline+1
    }
    return { agent,item:row.id,kind:row.kind,tokens:row.tokens,requests:row.requests,label:row.label,offset,totalLength:row.text.length,text:row.text.slice(offset,end),call:row.call,nextOffset:end<row.text.length?end:undefined }
  }
  const page = requestPage(log,positive(args.request,log.agent.requests))
  if (command === 'task.raw-input-export') return exportPage(log,page,args.format ?? 'text')
  let rows = scope==='request' ? page.items : log.all.filter(r=>scope==='all'||r.inFinalTranscript)
  if (order==='size') rows.sort((a,b)=>b.tokens-a.tokens)
  // Only a single request may repeat the same item at multiple positions.
  rows = rows.map(({text,call,...row})=>row)
  if (args.query) rows = rows.filter(r=>log.all[r.id].text.toLowerCase().includes(args.query.toLowerCase()))
  const focusPosition = args.focus == null ? undefined : rows.findIndex(r=>r.id===Number(args.focus))
  return { agent,agents:logs.map(l=>l.agent),scope,order,offset,query:args.query??"",maxTokens:rows.reduce((max,row)=>Math.max(max,row.tokens),0),focusPosition,total:rows.length,totalTokens:sum(rows),
    request:scope==='request'?page.request:undefined,rows:rows.slice(offset,offset+limit) }
}

module.exports = { dispatch,agents }

const fs=require('node:fs/promises')
const {join}=require('node:path')
const {guard,names,save}=require('./skills.cjs')
const valid=id=>id&&/^[A-Za-z0-9_-]+$/.test(id)
async function directory(profile) {
  const root=profile.request.dataDirectory
  const path=join(root,'opencode-request-logs')
  await guard(root,path)
  await fs.mkdir(path,{recursive:true,mode:0o700})
  return path
}
const usage=t=>({inputTokens:t.input,outputTokens:t.output,cacheReadTokens:t.cache?.read??0,cacheCreationTokens:t.cache?.write??0})
async function capture(config,api,id,turn,children) {
  if (!valid(id)||!config.run) return
  const folder=await directory(config.profile)
  async function store(session,name,child) {
    const messages=(await api('session/'+encodeURIComponent(session)+'/message?order=desc&limit=200')).reverse()
    const path=join(folder,name+'.jsonl')
    await guard(folder,path)
    const saved=new Map()
    if (messages.length===200) for (const item of await read(path)) saved.set(item.id,item)
    for (const item of messages) saved.set(item.id,item)
    if (child) for (const m of messages) if (m.tokens) require('./tokens.cjs').call(turn,m.id,session,usage(m.tokens))
    await save(path,[...saved.values()].map(item=>JSON.stringify(item)).join('\n')+'\n')
  }
  await store(id,id,false)
  if (children) for (const child of await api('session?parentID='+encodeURIComponent(id))) {
    if (child.parentID===id&&valid(child.id)) await store(child.id,id+'.subagent.'+child.id,true)
  }
}
async function read(path) {
  if (!(await fs.lstat(path).catch(()=>null))?.isFile()) return []
  const file=await fs.open(path,'r')
  const messages=[]
  try {for await (const line of file.readLines()) if (line) messages.push(JSON.parse(line))}
  finally {await file.close()}
  return messages
}
async function logs(runtime,row,turn,turns,remove=false) {
  const id=turn?.sessionID??row.openCodeSessionID
  if (!valid(id)) return []
  const folder=await directory(runtime.profile)
  const result=[]
  for (const name of await names(folder)) {
    const main=name===id+'.jsonl'
    if (!main && !(name.startsWith(id+'.subagent.')&&name.endsWith('.jsonl'))) continue
    const path=join(folder,name)
    if (remove) {await fs.unlink(path);continue}
    const agent=main?'opencode':'opencode/'+name.slice((id+'.subagent.').length,-6)
    const all=[],rowsByRequest=[],misses=[]
    let rows=[],body=[],sentTokens=0,compactions=0
    function add(kind,label,text,call) {
      const row={id:all.length,agent,kind,label,text,textLength:text.length,preview:text.slice(0,400),requests:0,tokens:0,inFinalTranscript:false,call}
      all.push(row)
      rows.push(row)
      return row
    }
    const hidden=add('hiddenOverhead','System prompt, tool definitions and other context OpenCode does not return','')
    const previous=turn&&turns[turns.indexOf(turn)-1]
    for (const m of await read(path)) {
      if (m.type==='compaction') {compactions++;rows=[hidden];body=[];continue}
      if (m.type==='user') {body.push(m.text);add('userText','User message',m.text??'');continue}
      if (m.type!=='assistant'||!m.tokens) continue
      const u=usage(m.tokens),context=u.inputTokens+u.cacheReadTokens+u.cacheCreationTokens
      const fresh=rows.filter(r=>r!==hidden&&!r.requests)
      let remaining=Math.max(0,context-rows.reduce((n,r)=>n+r.tokens,0))
      let weight=fresh.reduce((n,r)=>n+r.textLength,0)
      if (!hidden.requests) {
        hidden.tokens=Math.max(0,remaining-Math.floor(weight/4))
        remaining-=hidden.tokens
      }
      for (const r of fresh) {
        r.tokens=weight?Math.round(remaining*r.textLength/weight):0
        remaining-=r.tokens
        weight-=r.textLength
      }
      const date=(m.time?.created??0)/1000-978307200
      if (!turn||(!previous||date>=previous.createdAt)&&date<=turn.createdAt+1) {
        rowsByRequest.push({rows:[...rows],usage:u,context,r:{body:{messages:[...body]},openCode:true}})
        sentTokens+=context
      }
      for (const r of rows) r.requests++
      body.push(m)
      for (const item of m.content) {
        if (item.type==='text') add('assistantText','Assistant message',item.text)
        if (item.type==='tool') {
          const input=JSON.stringify(item.state.input??{})
          add('toolCall',item.name,input)
          add('toolResult',item.name,(item.state.content??[]).map(c=>c.text??'').join('\n'),input)
        }
      }
    }
    if (!rowsByRequest.length) continue
    const final=rowsByRequest.at(-1)
    for (const r of final.rows) r.inFinalTranscript=true
    result.push({agent:{id:agent,label:main?'OpenCode main agent':agent,isMain:main,requests:rowsByRequest.length,
      sentTokens,finalTranscriptTokens:final.context,compactions},all:all.filter(r=>r.requests),rowsByRequest,misses})
  }
  return result
}
module.exports={capture,logs}
module.exports.history=async function(runtime,row,activity) {
  const id=row.openCodeSessionID,child=activity.childThreadID
  if (!valid(id)||!valid(child)) require('./errors.cjs').fail('not_found','Unknown subagent.')
  const entries=await read(join(await directory(runtime.profile),id+'.subagent.'+child+'.jsonl'))
  const messages=[],activities=[]
  for (const entry of entries) {
    if (entry.type==='user') messages.push({id:entry.id,role:'user',text:entry.text})
    for (const part of entry.content??[]) {
      if (part.type==='text') messages.push({id:entry.id,role:'assistant',text:part.text})
      if (part.type==='tool') activities.push({id:part.id,kind:part.name,status:part.state.status,
        title:part.name==='read'?'Reading '+require('node:path').basename(part.state.input.filePath):part.name})
    }
  }
  return {messages,activities}
}

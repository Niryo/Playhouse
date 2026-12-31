const {randomUUID,createHash}=require('node:crypto')
const {fail,invalid}=require('./errors.cjs')
const {locked}=require('./allocation.cjs')
const unsupported=provider=>fail('unavailable',provider+" can't call MCP tools directly.")

function start(runtime,args,environment,provider,key) {
  const ready=Promise.withResolvers(),done=Promise.withResolvers()
  const trace={provider,bridgeRequestID:randomUUID()}
  const turn={persistent:true}
  const entry={ready:ready.promise,close(force=false) {
    if(runtime.toolSessions.get(key)!==entry) return
    runtime.toolSessions.delete(key)
    clearTimeout(entry.timer)
    if(force) turn.cancel?.()
    done.resolve()
    runtime.log('mcp.call.session.stopped',trace)
  }}
  runtime.toolSessions.set(key,entry)
  runtime.log('mcp.call.session.started',trace)
  require('./mcp-status.cjs').session(runtime,args,environment,provider,async(rpc,capabilities)=>{
    if(provider==='claude') {
      if(!capabilities?.includes('mcp_call_result_not_for_model_v1')) unsupported(provider)
      ready.resolve((tool,values)=>rpc('mcp_call',{tool,arguments:values,result_not_for_model:true}))
      await done.promise
    } else {
      const {thread}=await rpc('thread/start',{ephemeral:true,sandbox:'read-only',approvalPolicy:'never'})
      const threadId=thread.id
      ready.resolve((name,values)=>{
        const [,server,...parts]=name.split('__')
        return rpc('mcpServer/tool/call',{threadId,server,tool:parts.join('__'),arguments:values})
      })
      await done.promise
      await rpc('thread/unsubscribe',{threadId})
    }
  },turn).catch(ready.reject).finally(()=>entry.close())
  return entry
}

async function call(runtime,args,environment={}) {
  const {provider='claude',tool,pluginID}=args
  if(!['claude','codex'].includes(provider)) invalid('Unknown provider.')
  if(!/^mcp__[\w.-]+?__[\w.-]+$/.test(tool)) invalid('Expected mcp__server__tool.')
  if(pluginID!=null) {
    const plugin=(await runtime.plugins.dispatch('plugin.list',{})).plugins.find(p=>p.id===pluginID)
    if(!plugin?.enabled||!plugin.valid||plugin.mcpTools&&!plugin.mcpTools.includes(tool))
      fail('permission_denied','Tool not allowed by plugin mcpTools.')
  }
  const fixture=runtime.profile.test
  const executable=fixture?args['__'+provider+'Executable']:provider
  if(!executable||executable==='none') unsupported(provider)
  const key=JSON.stringify([provider,executable,args.__codexHome,args.__claudeConfigDirectory,args.taskID])
  runtime.toolSessions??=new Map()
  return locked(runtime,'mcp-call',[createHash('sha256').update(key).digest('hex')],async()=>{
    const entry=runtime.toolSessions.get(key)??start(runtime,args,environment,provider,key)
    clearTimeout(entry.timer)
    let timer
    try {
      const timeout=new Promise((_,reject)=>{
        timer=setTimeout(()=>reject(Object.assign(Error('MCP call timed out.'),{code:'timeout'})),1000*(args.timeout||60))
      })
      return await Promise.race([entry.ready.then(rpc=>rpc(tool,args.arguments??{})),timeout])
    } catch(error) {
      if(error.code==='timeout'||error.rpcCode===-32601||/disconnect/i.test(error.message)) entry.close(true)
      if(error.rpcCode===-32601) unsupported(provider)
      if(['timeout','unavailable'].includes(error.code)) throw error
      fail('tool_failed',error.message)
    } finally {
      clearTimeout(timer)
      if(runtime.toolSessions.get(key)===entry) {
        const idle=fixture&&Number(environment.PLAYHOUSE_E2E_MCP_SESSION_IDLE_SECONDS)||60
        entry.timer=setTimeout(()=>entry.close(),1000*idle)
      }
    }
  })
}
module.exports={call}

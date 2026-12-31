const {setTimeout:delay}=require('node:timers/promises')
const {record,requireTask}=require('./tasks.cjs')
const {invalid,uuid,fail}=require('./errors.cjs')
const providers=['claude','codex','opencode']

async function session(runtime,args,environment,provider,operation,turn={}) {
  const source=args.taskID?record(requireTask(runtime.store,uuid(args.taskID))):{repositoryWorktrees:[],contextFolders:[]}
  const task={...source,conversationProvider:provider}
  const config=require('./turns.cjs').configuration(runtime.profile,task,args,environment)
  if (provider==='opencode') return require('./opencode.cjs').connect(config,api=>operation(openCodeRPC(api,config.cwd)))
  config.metadata=true
  config.session=undefined
  config.mcpSession=operation
  if (provider==='claude') {
    await require('./mcp.cjs').configure(runtime,task,config)
    Object.assign(config.env,{MCP_SERVER_CONNECTION_BATCH_SIZE:'4',MCP_REMOTE_SERVER_CONNECTION_BATCH_SIZE:'4'})
  }
  const timeout=turn.persistent?null:setTimeout(()=>turn.cancel?.(),310000)
  try {return await require('./'+provider+'.cjs')[provider](turn,config)}
  finally {clearTimeout(timeout)}
}
async function check(provider,rpc,emit) {
  const statuses=new Map(),probing=new Set()
  let error
  function update() {
    const result={provider,statuses:[...statuses.values()],probing:[...probing],complete:!probing.size,error}
    emit(result)
    return result
  }
  if (provider==='opencode') {
    for (const {name,status} of await rpc('list')) statuses.set(name,{name,status:status.status,needsSignIn:status.status==='needs_auth'})
    return update()
  }
  if (provider==='claude') {
    const end=Date.now()+30000
    while (true) {
      const {mcpServers}=await rpc('mcp_status')
      probing.clear()
      for (const {name,status,scope} of mcpServers) {
        statuses.set(name,{name,status,scope,needsSignIn:status==='needs-auth'})
        if (status==='pending' && Date.now()<end) probing.add(name)
      }
      const answer=update()
      if (answer.complete) return answer
      await delay(350)
    }
  }
  const names=await rpc('config/read',{}).then(r=>Object.keys(r.config.mcp_servers??{})).catch(()=>[])
  async function probe(serverName) {
    let cursor
    do {
      const page=await rpc('mcpServerStatus/list',{serverName,cursor})
      for (const {name,authStatus:status} of page.data) statuses.set(name,{name,status,needsSignIn:status==='notLoggedIn'})
      cursor=page.nextCursor
    } while (cursor)
  }
  if (!names.length) {await probe();return update()}
  for (const name of names) probing.add(name)
  let result=update()
  const queue=[...names]
  await Promise.all(Array.from({length:Math.min(4,names.length)},async()=>{
    while (queue.length) {
      const name=queue.shift()
      try {await probe(name)} catch {error="Couldn't check "+name}
      probing.delete(name)
      result=update()
    }
  }))
  return result
}
async function status(runtime,args,environment,event) {
  runtime.probes ??= new Map()
  const report = {claude:[],codex:[],opencode:[],probing:{},errors:{}}
  const requested = args.provider ? [args.provider] : providers.filter(provider =>
    provider !== 'opencode' || !runtime.profile.test || (args.__opencodeExecutable && args.__opencodeExecutable !== 'none'))
  await Promise.all(requested.map(async provider => {
    // A returning view joins slow checks but refreshes providers that finished.
    const key = JSON.stringify([args.taskID, provider, args['__'+provider+'Executable']])
    let running = runtime.probes.get(key)
    if (!running) {
      const probe = {listeners:new Set()}
      const emit = value => {
        probe.latest = value
        for (const listener of probe.listeners) listener('mcp_status_provider',value)
      }
      probe.promise = session(runtime,args,environment,provider,rpc=>check(provider,rpc,emit))
        .catch(() => {
          const failure = {provider,complete:true,probing:[],statuses:[],error:'Could not check '+provider+' servers.'}
          emit(failure)
          return failure
        }).finally(() => runtime.probes.delete(key))
      runtime.probes.set(key,probe)
      running = probe
    }
    if (args.progress && event) {
      running.listeners.add(event)
      if (running.latest) event('mcp_status_provider',running.latest)
    }
    try {
      const result = await running.promise
      report[provider] = result.statuses
      if (result.error) report.errors[provider] = result.error
    } finally {
      running.listeners.delete(event)
    }
  }))
  return report
}
function dispatch(runtime,command,args,environment,event) {
  const {provider,name}=args
  if (provider&&!providers.includes(provider)) invalid('Unknown provider.')
  if (command==='mcp.status') return status(runtime,args,environment,event)
  if (!provider||!name?.trim()) invalid('Provide a server name and provider.')
  const key=JSON.stringify([args.taskID,provider,name])
  const pending=runtime.mcpLogins??=new Map()
  const previous=pending.get(key)
  if (command==='mcp.authenticate.wait') {
    if (!previous||previous.claimed) return {provider,name,signedIn:false,error:'No sign-in for '+name+'.'}
    previous.claimed=true
    const seconds = runtime.profile.test && Number(environment.PLAYHOUSE_E2E_MCP_LOGIN_TIMEOUT_SECONDS)
    if (seconds > 0) previous.deadline = Date.now() + seconds * 1000
    return previous.done.finally(()=>pending.delete(key))
  }
  if (previous?.active) return previous.started.promise
  const started=Promise.withResolvers()
  const login={started,active:true}
  pending.set(key,login)
  login.done=session(runtime,args,environment,provider,async rpc=>{
    const claude=provider==='claude'
    const answer=provider==='opencode'?await rpc('login',name):claude?await rpc('mcp_authenticate',{serverName:name}):await rpc('mcpServer/oauth/login',{name})
    const authorizationUrl=answer.authUrl??answer.authorizationUrl
    if (!/^https?:\/\//i.test(authorizationUrl)) throw Error('No sign-in URL.')
    started.resolve({provider,name,authorizationUrl})
    const end=Date.now()+(runtime.profile.test&&Number(environment.PLAYHOUSE_E2E_MCP_LOGIN_TIMEOUT_SECONDS)||300)*1000
    while (Date.now()<Math.min(end,login.deadline??Infinity)) {
      await delay(350)
      const status=provider==='opencode'?await rpc('check'):claude?(await rpc('mcp_status')).mcpServers.find(s=>s.name===name)?.status:
        (await rpc('mcpServerStatus/list',{serverName:name})).data.find(s=>s.name===name)?.authStatus
      if (status===(provider==='opencode'?'complete':claude?'connected':'oAuth')) return {provider,name,signedIn:true}
    }
    return {provider,name,signedIn:false,error:'Could not sign in to '+name+' in time.'}
  }).catch(()=>{
    started.reject(Error('Could not start sign-in for '+name))
    return {provider,name,signedIn:false,error:'Sign-in failed for '+name}
  }).finally(()=>{login.active=false})
  return started.promise
}
module.exports={dispatch,session}
function openCodeRPC(api,directory) {
  const list=()=>api('mcp?location%5Bdirectory%5D='+encodeURIComponent(directory))
  let callback
  return async (method,name)=>{
    if (method==='list') return list()
    if (method==='check') return (await api(callback)).status
    const server=(await list()).find(s=>s.name===name)
    if (!server?.integrationID) throw Error('Server has no integration.')
    const path='integration/'+encodeURIComponent(server.integrationID)
    const auth=(await api(path)).methods.find(m=>m.type==='oauth')
    if (!auth) throw Error('No browser sign-in method.')
    const attempt=await api(path+'/connect/oauth',{methodID:auth.id})
    callback=path+'/connect/oauth/'+encodeURIComponent(attempt.attemptID)
    return {authorizationUrl:attempt.url}
  }
}

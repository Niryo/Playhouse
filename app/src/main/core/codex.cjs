const { connect } = require('./codex-server.cjs')
const { createInterface } = require('node:readline')

async function codex(turn, config) {
  const { executable, cwd, env, instructions, roots, session, args } = config
  const child = await connect(config)
  const lines = createInterface({ input: child.stdout })
  child.stderr.resume()
  let retained = false
  let prediction,compact
  const partial=new Map()
  let sequence = 0
  const pending = new Map()
  let completedID
  let completion = Promise.withResolvers()
  completion.promise.catch(() => {})
  function stop(error) {
    for (const waiter of pending.values()) waiter.reject(error)
    pending.clear()
    completion.reject(error)
  }
  child.on('error', stop)
  child.stdin.on('error', stop)
  lines.on('close', () => stop(Error('Codex app-server disconnected.')))
  function send(message) {
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n')
  }
  function rpc(method, params, accepted) {
    if (child.stdin.destroyed) throw Error('Codex app-server disconnected.')
    const id = ++sequence
    const response = Promise.withResolvers()
    response.method = method
    response.accepted=accepted
    config.log?.('codex.rpc.request.started',{method,parameterNames:Object.keys(params??{}).join(','),
      ...(params?.threadId && {'parameter.threadId':params.threadId})})
    pending.set(id, response)
    send({ id, method, params })
    return response.promise
  }
  const background = config.recover && !turn.chat ? require('./background.cjs').terminals(turn,rpc,args) : null
  const children = new Set()
  const summaries = new Map()
  function receive({ id, result, error, method, params }) {
    if(compact&&params?.threadId===turn.threadID) {
      if(method==='turn/started') compact.id=params.turn.id
      if(method==='turn/completed'&&params.turn.id===compact.id) compact.resolve(params.turn.status==='completed')
      return
    }
    if (method === 'thread/started' && turn.threadID && params.thread?.parentThreadId === turn.threadID) children.add(params.thread.id)
    if (method === 'thread/tokenUsage/updated' && (params.threadId === turn.threadID || children.has(params.threadId))) {
      if(params.threadId===turn.threadID&&params.tokenUsage.last?.inputTokens) turn.contextTokens=params.tokenUsage.last.inputTokens
      const agent = children.has(params.threadId) ? params.threadId : undefined
      const callID = JSON.stringify([params.threadId,params.turnId,params.tokenUsage.total])
      if (!turn.calls?.has(callID)) {
        require('./tokens.cjs').call(turn,callID,agent,params.tokenUsage.last)
        const call = turn.calls?.get(callID)
        if (call) call.target = turn.items?.at(-1)
      }
      return
    }
    if (method && params?.threadId && params.threadId !== (turn.threadID ?? session)) {
      if (method.endsWith('/requestUserInput')) config.log?.('codex.user_input.unowned_ignored', { threadID: params.threadId })
      return
    }
    if(config.goal&&!config.observer&&method&&id==null) return
    if(method==='turn/started'&&config.continueTurn&&completedID&&turn.id===completedID&&params.turn.id!==completedID&&!turn.stopping) {
      completedID=undefined
      config.continueTurn(params.turn.id)
      child.track?.(turn.threadID,turn.id)
      completion=Promise.withResolvers()
      completion.promise.catch(()=>{})
      return
    }
    if(method==='turn/started' && !turn.id && turn.items?.[0]?.role==='user') {
      turn.id=params.turn.id
      turn.identifyPrompt?.()
    }
    if(method==='thread/prediction/updated') {
      if(prediction&&params.sourceTurnId===prediction.id) prediction.resolve(params.result?.type==='completed'?params.result.text:null)
      return
    }
    if (method?.endsWith('/delta') || method?.endsWith('/outputDelta')) {
      const total = summaries.get(method) ?? {method,notificationCount:0,payloadBytes:0}
      total.notificationCount++
      total.payloadBytes += Buffer.byteLength(params.delta??'')
      summaries.set(method,total)
    }
    if (method==='item/completed' && config.log) {
      const item=params.item
      const fields={method,itemType:item.type}
      if (item.type==='commandExecution') Object.assign(fields,{
        command:item.command?.slice(0,256),workingDirectory:item.cwd,outputBytes:Buffer.byteLength(item.aggregatedOutput??'')
      })
      if (item.type==='fileChange') Object.assign(fields,{
        changedPathCount:item.changes.length,changedPaths:item.changes.map(c=>c.path).join(','),
        changeKinds:item.changes.map(c=>c.kind?.type??c.kind).join(',')
      })
      config.log('codex.notification',fields)
    }
    if (method && id == null && config.observer) return config.observer.receive(method, params)
    if (method && params?.turnId && turn.id && params.turnId !== turn.id &&
        !turn.backgroundJobs?.some(job=>job.id===params.item?.id)) return
    if (!method) {
      const waiter = pending.get(id)
      pending.delete(id)
      if (waiter) config.log?.('codex.rpc.response.'+(error?'failed':'succeeded'),{method:waiter.method,...(error&&{errorCode:error.code,errorDescription:'Codex returned an RPC error.'})})
      if (error) waiter?.reject(Object.assign(Error(error.message),{rpcCode:error.code}))
      else { waiter?.accepted?.(); waiter?.resolve(result) }
    } else if (id != null) {
      if (method.endsWith('/requestUserInput')) {
        Promise.resolve().then(() => turn.ask(params)).then(values => {
          const answers = Object.fromEntries(params.questions.map(q => [q.id, { answers: values[q.id] }]))
          send({ id, result: { answers } })
        }).catch(stop)
      } else if (method.endsWith('/requestApproval')) send({ id, result: { decision: 'decline' } })
      else send({ id, error: { code: -32601, message: 'Unsupported request' } })
    } else if (config.login && method === 'account/login/completed') {
      if (!turn.loginId) turn.early = params
      else if (params.loginId === turn.loginId) completion.resolve(params.success)
    } else if (method === 'turn/diff/updated') {
      turn.diff?.(params.diff)
    } else if (method === 'item/plan/delta') {
      turn.delta(params.delta)
    } else if (method === 'item/agentMessage/delta') {
      const tag='<next-prompt>'
      const text=(partial.get(params.itemId)??'')+params.delta
      let split=text.indexOf(tag)
      if(split<0) {
        split=text.length
        for(let n=1;n<tag.length;n++) if(text.endsWith(tag.slice(0,n))) split=text.length-n
      }
      partial.set(params.itemId,text.slice(split))
      if(split) turn.delta(text.slice(0,split))
    } else if (method === 'item/started' && !['agentMessage','userMessage','plan'].includes(params.item.type)) {
      background?.started(params.item)
      turn.activity({ ...params.item,status:'inProgress' })
    } else if (method === 'item/completed') {
      const item = params.item
      background?.completed(item)
      if(item.type==='agentMessage') {
        const match=/\s*<next-prompt>([\s\S]*?)<\/next-prompt>\s*$/.exec(item.text)
        if(match) {
          turn.inline=match[1].trim()
          item.text=item.text.slice(0,match.index)
        }
        partial.delete(item.id)
      }
      if (item.type === 'agentMessage' || item.type === 'plan') turn.assistant(item.text, item.phase??'final_answer', item.id,item.delivery==='async'?item.questions:undefined)
      else if (item.type !== 'userMessage') turn.activity(item)
    } else if (method === 'turn/completed') {
      for (const summary of summaries.values()) config.log?.('codex.notification.summary',{...summary,flushReason:'turn_completed'})
      summaries.clear()
      if (params.usage) turn.usage = require('./tokens.cjs').buckets(params.usage,'codex')
      if(params.turn.status==='failed') require('./limits.cjs').codex(turn,params.turn.error)
      if (params.turn.status === 'failed') completion.reject(Error(params.turn.error?.message || 'Codex turn failed.'))
      else { completedID=params.turn.id; completion.resolve(params.turn) }
    }
  }
  lines.on('line', line => {
    try { receive(JSON.parse(line)) } catch (error) { stop(error) }
  })
  turn.cancel = () => child.kill()
  try {
    if (!child.resumed) await rpc('initialize', { clientInfo: { name: 'playhouse', title: 'Playhouse', version: '1' }, capabilities: { experimentalApi: true } })
    if (!child.resumed) send({ method: 'initialized', params: {} })
    // Inspect a loaded thread without changing its model. A cold provider
    // needs the task instructions and model before it can run goal turns.
    if (config.goal?.action==='get' && session && child.loaded && !config.observer)
      return (await rpc('thread/goal/get',{threadId:session})).goal ?? null
    if (config.mcpSession) return await config.mcpSession(rpc)
    if (config.login) {
      if (config.logout) {
        await rpc('account/logout', {})
        config.loggedOut()
      }
      const login = await rpc('account/login/start', { type: 'chatgpt' })
      if (!login.loginId || new URL(login.authUrl).protocol !== 'https:') throw Error('Invalid login response.')
      retained = true
      const timer = setTimeout(turn.cancel, 300000)
      completion.promise.then(config.login, () => config.login(false)).finally(() => {
        clearTimeout(timer)
        turn.cancel()
      }).catch(() => {})
      turn.loginId = login.loginId
      if (turn.early?.loginId === turn.loginId) completion.resolve(turn.early.success)
      return { loginURL: login.authUrl }
    }
    if (config.account) {
      const account = await rpc('account/read', { refreshToken: false }).catch(() => ({}))
      const limits = await rpc('account/rateLimits/read', {}).catch(() => null)
      return { provider: 'codex', account: account.account?.email, plan: account.account?.planType,
        rateLimits: limits?.rateLimits, rateLimitsByLimitId: limits?.rateLimitsByLimitId, loggedIn: 'account' in account ? !!account.account : undefined }
    }
    if (config.metadata) {
      const models = []
      let cursor
      do {
        const page = await rpc('model/list', { cursor })
        models.push(...page.data)
        cursor = page.nextCursor
      } while (cursor)
      return models
    }
    if (config.skills?.codexExtraRoots.length) await rpc('skills/extraRoots/set', { extraRoots: config.skills.codexExtraRoots })
    const options = { cwd, runtimeWorkspaceRoots: roots, developerInstructions: instructions, model: turn.model }
    const fullAccess = () => !config.pluginAgent && !config.title && !config.sideChat && turn.mode !== 'plan'
    if (fullAccess()) Object.assign(options, { sandbox: 'danger-full-access', approvalPolicy: 'never' })
    if (config.pluginAgent) Object.assign(options,{ephemeral:true,sandbox:'read-only',approvalPolicy:'never'})
    if (config.title) Object.assign(options,{developerInstructions:undefined,baseInstructions:instructions,sandbox:'read-only',approvalPolicy:'never',
      config:{project_doc_max_bytes:0,skills:{include_instructions:false},include_permissions_instructions:false,
        include_apps_instructions:false,include_environment_context:false,include_collaboration_mode_instructions:false,
        features:{shell_tool:false,unified_exec:false,multi_agent:false,apps:false,plugins:false,hooks:false}}})
    if(config.minimal) {
      options.ephemeral=true
      options.config.web_search='disabled'
    }
    if (config.skills?.disabledPaths?.length) options.config={skills:{config:config.skills.disabledPaths.map(path=>({path,enabled:false}))}}
    if (config.mcp) options.config={...options.config,mcp_servers:config.mcp}
    if (config.sideChat) Object.assign(options, { sandbox: 'read-only', approvalPolicy: 'never' })
    const { thread } = config.fork
      ? await rpc('thread/fork', { ...options, threadId: config.fork, excludeTurns: true })
      : child.resumed ? { thread:{ id:session } } : session ? await rpc('thread/resume', { ...options, threadId: session }).catch(error=>{
          if (/^(no rollout found for thread id |thread not found: )/i.test(error.message) && error.message.endsWith(session))
            error.missingThread=true
          throw error
        }) : await rpc('thread/start', options)
    if(turn.stopping && !child.resumed) {
      turn.beforeSubmission=true
      return 'interrupted'
    }
    turn.session(thread.id)
    await config.nameTask?.()
    turn.getGoal=async()=> (await rpc('thread/goal/get',{threadId:thread.id})).goal??null
    if (config.goal) {
      const { action, objective } = config.goal
      const params = { threadId: thread.id }
      if (action === 'clear') {
        await rpc('thread/goal/clear', params)
        return null
      }
      if (objective) params.objective = objective
      if (action !== 'get') params.status = action === 'pause' ? 'paused' : 'active'
      const result = await rpc(action === 'get' ? 'thread/goal/get' : 'thread/goal/set', params)
      if (config.observer) {
        config.observer.bind(rpc, () => child.finish(), lines)
        retained = true
      }
      return result.goal
    }
    let resumeTurn = config.run?.saved?.manifest.turnID
    if (config.run?.saved && !resumeTurn) {
      // The app exited between sending turn/start and saving its response.
      // Rejoin only an unambiguous active turn. Never resend the prompt.
      const page = await rpc('thread/turns/list', { threadId: thread.id, limit: 50 })
      const active = page.data.filter(item => item.status === 'inProgress')
      if (active.length !== 1 || !active[0].id) throw Error('Could not identify the interrupted Codex turn.')
      resumeTurn = active[0].id
      child.track?.(thread.id, resumeTurn)
    }
    async function start(request) {
      const input = [...(config.skills?.skillInputs ?? []), ...(request.message ? [{ type: 'text', text: request.message, text_elements: [] }] : []), ...(request.images ?? []).map(url => ({ type: 'image', url }))]
      const settings = { model: turn.model, reasoningEffort: turn.effort, developerInstructions: null }
      const resumed = resumeTurn
      resumeTurn = undefined
      if (resumed) turn.id = resumed
      else {
        child.track?.(thread.id, undefined)
        const started = await rpc('turn/start', { threadId: thread.id, input, cwd, runtimeWorkspaceRoots: roots, model: turn.model, effort: turn.effort,
          ...(fullAccess() && { sandboxPolicy: { type: 'dangerFullAccess' }, approvalPolicy: 'never' }),
          ...(config.pluginAgent && {outputSchema:args.jsonSchema,sandboxPolicy:{type:'readOnly'},approvalPolicy:'never'}),
          ...(config.sideChat && { sandboxPolicy: { type: 'readOnly', networkAccess: true }, approvalPolicy: 'never' }),
          collaborationMode: { mode: turn.mode, settings } })
        turn.id = started.turn.id
        if (turn.items?.[0]?.role==='user') turn.identifyPrompt?.()
        child.track?.(thread.id, turn.id)
      }
      turn.interrupt = async ({dismissQuestion} = {}) => {
        const ack = rpc('turn/interrupt', { threadId: thread.id, turnId: turn.id })
        if (turn.terminating || dismissQuestion) await Promise.race([ack,require('node:timers/promises').setTimeout(1500)])
        else await Promise.race([ack,completion.promise])
        turn.interrupted = true
        completion.resolve({ status:'interrupted' })
      }
      config.agentStarted?.(turn)
      turn.steer = (input,accepted) => rpc('turn/steer', { threadId: thread.id, expectedTurnId: turn.id,
        input: [...(input.message ? [{ type: 'text', text: input.message }] : []), ...(input.images ?? []).map(url => ({ type: 'image', url }))] },accepted)
      if (resumed) {
        const turns = await rpc('thread/turns/list', { threadId: thread.id, limit: 50 }).catch(() => null)
        const last = turns?.data?.find(item => item.id === resumed)
        if (last && ['completed','interrupted','failed'].includes(last.status)) completion.resolve(last)
      }
      let current,result
      do {
        current=completion
        result=await current.promise
        if(config.continueTurn&&result.status==='completed') await require('node:timers/promises').setTimeout(60)
      } while(current!==completion)
      if(result.status==='failed') {
        require('./limits.cjs').codex(turn,result.error)
        throw Error(result.error?.message||'Codex turn failed.')
      }
      if (resumed) {
        const page = await rpc('thread/items/list', { threadId:thread.id, limit:100 }).catch(() => null)
        for (const { turnId,item } of page?.data ?? []) {
          if (turnId === resumed && item.type === 'agentMessage' && !turn.items.some(entry=>entry.id === item.id)) {
            turn.assistant(item.text,item.phase,item.id)
          }
        }
      }
      if (config.reconcile && result.status === 'completed' && !turn.latestDiff) {
        const page = await rpc('thread/items/list', { threadId: thread.id, limit: 100, sortDirection: 'desc' }).catch(() => null)
        const changes = page?.data?.filter(entry => entry.turnId === turn.id && entry.item?.type === 'fileChange')
          .flatMap(entry => entry.item.changes ?? [])
        if (changes?.length) turn.diff(changes.map(change => change.diff).join('\n'))
      }
      if (config.pluginAgent && result.error) throw Error(result.error.message)
      return result.status
    }
    if(turn.maintenance) {
      const events=require('./compaction.cjs')
      events.begin(turn)
      compact=Promise.withResolvers()
      const timer=setTimeout(()=>compact.resolve(false),120000)
      let succeeded=false
      try {
        await rpc('thread/compact/start',{threadId:thread.id})
        succeeded=await compact.promise
      } catch {} finally {
        compact=undefined
        clearTimeout(timer)
        events.finish(turn,{},succeeded?'completed':'failed')
        delete turn.maintenance
      }
    }
    let status = await start(args)
    let delivered = false
    while (background && status === 'completed' && !turn.status) {
      const message = await background.wait(!delivered && config.run?.saved?.manifest.turnID,()=>{
        if (!config.suggest || turn.items[0]?.internal) return
        prediction={id:turn.id,...Promise.withResolvers()}
        const current=prediction
        const timer=setTimeout(()=>current.resolve(null),3500)
        turn.prediction=current.promise.finally(()=>clearTimeout(timer))
        turn.suggest?.()
        rpc('thread/prediction/request',{threadId:thread.id,sourceTurnId:turn.id}).catch(()=>current.resolve(null))
      })
      if (turn.interrupted) return 'interrupted'
      if (!message) break
      const followUp = typeof message==='object'
      if (!followUp) turn.nextPrivate(message)
      delivered = true
      completion = Promise.withResolvers()
      completion.promise.catch(()=>{})
      turn.id = undefined
      status = await start(followUp ? message : {message})
    }
    if (delivered && !turn.status && !turn.queued()) {
      turn.status = 'Blocked'
      turn.reason = 'The agent stopped without reporting a stopping outcome.'
    }
    if (!delivered && config.recover?.(status)) {
      completion = Promise.withResolvers()
      completion.promise.catch(() => {})
      turn.id = undefined
      try {
        turn.privateFailure = await start({ message: turn.items[0].text }) !== 'completed'
      } catch { turn.privateFailure = true }
    }
    child.reusable = !turn.privateFailure
    if (turn.interrupted || turn.stopping) return 'interrupted'
    const visible=turn.original??turn
    if(config.suggest&&status==='completed'&&!visible.inline&&!visible.items[0]?.internal) {
      prediction={id:turn.id,...Promise.withResolvers()}
      const timeout=setTimeout(()=>prediction.resolve(null),3500)
      child.releaseTurn?.()
      retained=true
      rpc('thread/prediction/request',{threadId:thread.id,sourceTurnId:prediction.id}).catch(()=>prediction.resolve(null))
      if(turn.original) visible.latestAnswer=turn.items.findLast(item=>item.role==='assistant')?.text
      visible.prediction=prediction.promise.finally(()=>{
        clearTimeout(timeout)
        require('./process.cjs').finish(child).catch(()=>{})
      })
    }
    return status
  } finally {
    if ((config.pluginAgent||config.minimal) && turn.threadID) await rpc('thread/unsubscribe',{threadId:turn.threadID}).catch(()=>{})
    if (!retained) await require('./process.cjs').finish(child)
  }
}
module.exports = { codex }

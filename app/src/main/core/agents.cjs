const fs=require('node:fs')
const {join}=require('node:path')
const {randomUUID}=require('node:crypto')
const {invalid,fail}=require('./errors.cjs')
const {record,startTime}=require('./provider-io.cjs')
function decode(text,validate) {
  if (!validate) return text
  let value
  try {value=JSON.parse(/\x60\x60\x60(?:json)?\s*([\s\S]*?)\x60\x60\x60/i.exec(text)?.[1]??text)}
  catch {throw Error("the answer isn't JSON.")}
  if (!validate(value)) {
    const e=validate.errors[0],path='$'+e.instancePath.replaceAll('/','.')
    if (e.keyword==='required') throw Error(path+' is missing the required property '+JSON.stringify(e.params.missingProperty)+'.')
    if (e.keyword==='type') {
      const actual=e.instancePath.split('/').slice(1).reduce((v,k)=>v[k],value)
      const article=t=>(/^[aeiou]/.test(t)?'an ':'a ')+t
      throw Error(path+' must be '+article(e.params.type)+', not '+article(typeof actual)+'.')
    }
    throw Error(path+' '+e.message+'.')
  }
  return value
}
async function openCode(config,job,validate) {
  const {args}=config
  const turn={items:[],mode:'default',model:args.model,provider:'opencode',session(id){config.session=id},
    assistant(text){this.text=text},delta(){},activity(){}}
  config.sideChat=true
  config.instructions='Answer the request without editing files or running shell commands.'
  job.stop=()=>turn.interrupt?.()
  try {
    if (validate) args.message+='\n\nAnswer with only a JSON value that matches this JSON Schema:\n'+JSON.stringify(args.jsonSchema)
    for (let attempt=0;attempt<2;attempt++) {
      await require('./open-turn.cjs').run(turn,config)
      try {return decode(turn.text,validate)} catch(error) {
        if (attempt) throw Error("OpenCode's answer didn't match the JSON schema: "+error.message)
        args.message="Your answer didn't match the JSON Schema: "+error.message+' Correct it and reply only with JSON.'
      }
    }
  } finally {
    if (config.session) await require('./opencode.cjs').connect(config,api=>api('session/'+encodeURIComponent(config.session),undefined,'DELETE'))
  }
}
async function claude(config,job) {
  const {args}=config
  const flags=['-p','--no-session-persistence','--output-format','json','--permission-mode','dontAsk']
  if (args.model) flags.push('--model',args.model)
  if (args.allowedTools) flags.push('--allowedTools',args.allowedTools.join(','))
  if (args.jsonSchema) flags.push('--json-schema',JSON.stringify(args.jsonSchema))
  const child=require('node:child_process').spawn(config.executable,flags,{env:config.env,cwd:config.cwd,detached:true,stdio:['pipe','pipe','ignore']})
  child.stdin.on('error',()=>{})
  const ended=require('node:events').once(child,'close')
  if (!child.pid) await ended
  job.process={pid:child.pid,started:startTime(child.pid)}
  job.persist()
  job.stop=()=>{if(child.exitCode===null&&!child.signalCode) try {process.kill(-child.pid,'SIGTERM')}catch{}}
  child.stdin.end(args.prompt)
  let output=''
  child.stdout.setEncoding('utf8')
  child.stdout.on('data',s=>{if (output.length<16000000) output+=s})
  await ended
  const data=JSON.parse(output)
  if (data.is_error) throw Error(data.result)
  return args.jsonSchema?data.structured_output:data.result
}
async function codex(config,job,validate) {
  const turn={items:[],mode:'default',model:config.args.model,provider:'codex',session(id){this.threadID=id},
    assistant(text){this.text=text},delta(){},activity(){}}
  config.pluginAgent=true
  config.agentStarted=turn=>{
    job.data.threadID=turn.threadID
    job.data.turnID=turn.id
    job.data.executable=config.executable
    job.data.codexHome=config.env.CODEX_HOME
    job.persist()
    if (job.status) job.stop()
  }
  config.instructions='Answer the request in a read-only session.'
  job.stop=()=>turn.interrupt?.().catch(()=>turn.cancel?.())
  await require('./codex.cjs').codex(turn,config)
  try {return decode(turn.text,validate)}
  catch {throw Error('Codex returned no structured output for the JSON schema.')}
}
function registry(runtime) {
  if (runtime.jobs) return runtime.jobs
  const jobs=new Map()
  const folder=join(runtime.profile.request.dataDirectory,'agent-runs')
  fs.mkdirSync(folder,{recursive:true,mode:0o700})
  jobs.folder=folder
  runtime.jobs=jobs
  return jobs
}
async function dispatch(runtime,command,args,environment) {
  const jobs=registry(runtime)
  if (command==='agent.runs') return {runs:[...jobs.values()].map(j=>({...j.data,running:true}))}
  if (command==='agent.cancel') {
    const job=jobs.get(args.runID)
    if (!job||job.data.pluginID!==args.pluginID) fail('not_found','Run not found.')
    job.cancel()
    return {cancelled:true}
  }
  const {pluginID,prompt,context}=args
  const provider=args.provider??'claude'
  if (!prompt?.trim()||!['claude','opencode','codex'].includes(provider)||!/^[\w-]+$/.test(pluginID)) invalid('Invalid agent request.')
  const plugin=await runtime.plugins.read(pluginID,false)
  if (!plugin.valid) fail('not_found','Plugin not found.')
  if (runtime.plugins.state().disabled.includes(pluginID)) fail('unavailable','Plugin disabled.')
  if (!plugin.events?.includes('agent.finished')) invalid('The plugin must handle agent.finished.')
  let validate
  if (args.jsonSchema) {
    try {validate=new (require('./ajv.cjs'))({strict:false}).compile(args.jsonSchema)}
    catch {invalid('Invalid JSON Schema.')}
  }
  if (runtime.profile.test && args['__'+provider+'Executable']==='none') fail('unavailable','Provider unavailable.')
  const config=require('./turns.cjs').configuration(runtime.profile,{conversationProvider:provider,repositoryWorktrees:[],contextFolders:[]},{...args,message:prompt},environment)
  const runID='agent-run-'+randomUUID(),file=join(jobs.folder,runID+'.json')
  const data={runID,pluginID,provider,context}
  const job={data,persist(){record(file,{...data,service:runtime.profile.service,process:job.process})},
    cancel(timeout=false){job.status=timeout?'failed':'cancelled';job.stop?.()}}
  job.persist()
  jobs.set(runID,job)
  const seconds=runtime.profile.test&&Number(environment.PLAYHOUSE_E2E_PLUGIN_AGENT_TIMEOUT_SECONDS)||600
  const timer=setTimeout(()=>job.cancel(true),seconds*1000)
  async function finish(status,result,error) {
    clearTimeout(timer)
    jobs.delete(runID)
    fs.rmSync(file,{force:true})
    if (job.status) {
      status=job.status
      error=status==='failed'?"The agent didn't finish within "+seconds+' seconds.':'The run was cancelled.'
    }
    if (!job.deleted) await runtime.plugins.notify(pluginID,'agent.finished',{...data,status,result,error})
  }
  ;({claude,codex,opencode:openCode})[provider](config,job,validate).then(result=>finish('done',result,null),
    e=>finish('failed',null,e.message)).catch(()=>runtime.log('agent.delivery.failed',{runID}))
  return {runID}
}
module.exports={dispatch}
module.exports.recover=function(runtime) {
  const jobs=registry(runtime)
  for (const file of fs.readdirSync(jobs.folder)) {
    if (!/^agent-run-[a-f0-9-]+\.json$/.test(file)) continue
    const path=join(jobs.folder,file)
    try {
      const data=JSON.parse(fs.readFileSync(path,'utf8'))
      if (data.service!==runtime.profile.service||!/^[-\w]+$/.test(data.pluginID)) continue
      const child=data.process
      if (child?.started&&Number.isSafeInteger(child.pid)&&child.pid>1&&child.started===startTime(child.pid)) {
        const cmd=require('node:child_process').execFileSync('/bin/ps',['-p',String(child.pid),'-o','command='],{encoding:'utf8'})
        if (cmd.includes('--no-session-persistence')&&cmd.includes('--output-format json')) {
          try {process.kill(-child.pid,'SIGTERM')}catch{}
        }
      }
      if (data.provider==='codex'&&data.threadID&&data.turnID) {
        const args={__codexExecutable:data.executable,__codexHome:data.codexHome}
        const config=require('./turns.cjs').configuration(runtime.profile,{conversationProvider:'codex',repositoryWorktrees:[],contextFolders:[]},args,{})
        config.mcpSession=async rpc=>{
          await rpc('turn/interrupt',{threadId:data.threadID,turnId:data.turnID})
          await rpc('thread/unsubscribe',{threadId:data.threadID})
        }
        require('./codex.cjs').codex({},config).catch(()=>{})
      }
      fs.unlinkSync(path)
      const {pluginID,runID,provider,context}=data
      setImmediate(()=>runtime.plugins.notify(pluginID,'agent.finished',{pluginID,runID,provider,context,status:'failed',error:'interrupted'}).catch(()=>{}))
    } catch {}
  }
}

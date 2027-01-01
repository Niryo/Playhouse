const fs=require('node:fs')
const {join}=require('node:path')
const {randomUUID,createHash}=require('node:crypto')
const {spawn}=require('node:child_process')
const {createInterface}=require('node:readline')
const {record,startTime}=require('./provider-io.cjs')
const active=new Map()
function live(server) {
  const {pid,started}=server.process
  return Number.isSafeInteger(pid)&&pid>1&&started&&startTime(pid)===started
}
function fileFor(profile,executable) {
  const key=createHash('sha256').update(JSON.stringify([profile.service,executable])).digest('hex').slice(0,24)
  return join(profile.request.dataDirectory,'opencode-runs',key+'.json')
}
function idle(entry) {
  clearTimeout(entry.timer)
  if (entry.users||Object.keys(entry.server.turns).length) return
  entry.timer=setTimeout(()=>{
    if (live(entry.server)) {
      try {processKill(entry.server)} catch {}
    }
    active.delete(entry.file)
    fs.rmSync(entry.file,{force:true})
  },entry.server.idle*1000)
  entry.timer.unref()
}
function processKill(server) {
  const cmd=require('node:child_process').execFileSync('/bin/ps',['-p',String(server.process.pid),'-o','command='],{encoding:'utf8'})
  if (cmd.includes('serve --hostname 127.0.0.1 --port 0')) process.kill(-server.process.pid,'SIGTERM')
}
async function launch(config,file) {
  const {stdout}=await require('node:util').promisify(require('node:child_process').execFile)(config.executable,['--version'],{env:config.env,timeout:10000})
  const [major,minor]=stdout.trim().replace(/^v/,'').split('.').map(Number)
  if (major<2||major===2&&minor<4) throw Error('OpenCode is too old for Playhouse. Install 2.4.0 or later.')
  const password=randomUUID()
  const child=spawn(config.executable,['serve','--hostname','127.0.0.1','--port','0'],{
    cwd:config.cwd,env:{...config.env,OPENCODE_PASSWORD:password,OPENCODE_DISABLE_AUTOUPDATE:'1'},
    stdio:['ignore','pipe','ignore'],detached:true})
  const ready=Promise.withResolvers()
  const lines=createInterface({input:child.stdout})
  child.once('error',ready.reject)
  child.once('exit',()=>ready.reject(Error('OpenCode exited.')))
  lines.on('line',line=>{
    const match=/Server listening on http:\/\/127\.0\.0\.1:(\d+)\s*$/.exec(line)
    if (match) ready.resolve(Number(match[1]))
  })
  const timer=setTimeout(()=>ready.reject(Error('OpenCode startup timed out.')),15000)
  try {
    const port=await ready.promise
    const server={port,password,serviceName:config.profile.service,executable:config.executable,
      process:{pid:child.pid,started:startTime(child.pid)},turns:{},
      idle:config.profile.test?Number(config.env.PLAYHOUSE_E2E_OPENCODE_SERVER_IDLE_SECONDS)||300:300}
    record(file,server)
    child.stdout.unref()
    child.unref()
    return {file,server,users:0}
  } catch(e) {child.kill();throw e}
  finally {clearTimeout(timer)}
}
async function use(config,operation) {
  const file=fileFor(config.profile,config.executable)
  fs.mkdirSync(join(file,'..'),{recursive:true,mode:0o700})
  let entry=await active.get(file)
  if (entry&&!live(entry.server)) {
    clearTimeout(entry.timer)
    if (await active.get(file)===entry) active.delete(file)
    entry=null
  }
  if (!entry) {
    if (!active.has(file)) active.set(file,launch(config,file).catch(e=>{active.delete(file);throw e}))
    entry=await active.get(file)
  }
  entry.users++
  clearTimeout(entry.timer)
  config.run?.started?.(entry.server.process.pid)
  try {return await operation(entry.server,()=>record(file,entry.server))}
  finally {entry.users--;idle(entry)}
}
function recover(runtime) {
  const profile=runtime.profile
  const base=join(profile.request.dataDirectory,'opencode-runs')
  if (!fs.existsSync(base)) return
  for (const name of fs.readdirSync(base)) {
    if (!/^[a-f0-9]{24}\.json$/.test(name)) continue
    const file=join(base,name)
    try {
      const server=JSON.parse(fs.readFileSync(file,'utf8'))
      if (server.serviceName!==profile.service || file!==fileFor(profile,server.executable) || !Number.isInteger(server.port)) continue
      const dead=!live(server)
      if (!dead) {
        const entry={server,file,users:0}
        active.set(file,Promise.resolve(entry))
        idle(entry)
      }
      for (const [session,manifest] of Object.entries(server.turns)) {
        const args={...manifest.input,taskID:manifest.taskID,__opencodeExecutable:server.executable}
        require('./turns.cjs').resume(runtime,args,{file,dead,manifest:{...manifest,provider:'opencode',session}}).catch(()=>runtime.log('opencode.resume.failed',{taskID:args.taskID}))
      }
      if (dead&&!Object.keys(server.turns).length) fs.rmSync(file,{force:true})
    } catch {runtime.log('opencode.manifest.failed',{})}
  }
}
module.exports={use,recover}

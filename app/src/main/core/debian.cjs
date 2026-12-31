// Package replacement is the only privileged operation. The installed polkit
// helper independently verifies both signatures and owns APT and rollback.
const fs=require('node:fs')
const {join}=require('node:path')
const {spawn}=require('node:child_process')
const {randomUUID}=require('node:crypto')
const {once}=require('node:events')
const {setTimeout:delay}=require('node:timers/promises')
const root='/usr/lib/playhouse-electron'
const application=join(root,'playhouse-electron')
const base='https://github.com/Niryo/Playhouse/releases'
const name='playhouse-electron-linux-release.json'
function configuration(profile) {
  if (profile.applicationPath!==root || profile.executablePath!==application) return {}
  const meta=require('./application.cjs').identity(profile)
  if(meta.channel!=='stable'||!/^\d+\.\d+\.\d+$/.test(meta.version)) return {}
  return {app:root,deb:true,version:meta.version,name,feed:base+'/latest/download/'+name,
    rollback:base+'/download/v'+meta.version+'/'+name,api:'https://api.github.com/repos/Niryo/Playhouse/releases/latest'}
}
function compatible(release) {
  const system=fs.readFileSync('/etc/os-release','utf8').match(/^VERSION_ID="?([\d.]+)/m)?.[1]
  const arch=process.arch==='x64'?'amd64':process.arch
  return system && release.platform==='linux' && release.architecture===arch &&
    release.asset?.name==='playhouse-electron_'+release.version+'_'+arch+'.deb' &&
    system.localeCompare(release.minimumSystemVersion,'en',{numeric:true})>=0
}
const archives=(folder,version)=>['.json','.deb'].map(ext=>join(folder,'packages',version+ext))
function start(runtime,folder,state,whenIdle,blockers) {
  const env={...process.env,ELECTRON_RUN_AS_NODE:'1'}
  delete env.PLAYHOUSE_UPDATE_HEALTH_MARKER
  const child=spawn(application,[__filename,folder,state.fromVersion,state.installing.version],{
    env,detached:true,stdio:['ignore','ignore','ignore','ipc']})
  let handedOff=false
  child.once('message',phase=>{
    const {activeTurns,unsentDrafts}=blockers()
    if(phase!=='prepare'||whenIdle&&(activeTurns||unsentDrafts)) {
      child.send(false)
      return
    }
    handedOff=true
    child.send(true)
    require('./application.cjs').quit(runtime)
  })
  const failed=()=>{if(!handedOff) runtime.installFailed('Package authorization failed or work resumed.')}
  child.once('error',failed)
  child.once('exit',failed)
}
module.exports={configuration,compatible,archives,start}

// A short-lived, unprivileged installer coordinator must survive the app it
// replaces. It exposes no socket, CLI or application services.
async function install(folder,fromVersion,toVersion) {
  const args=[...archives(folder,fromVersion),...archives(folder,toVersion)]
  const helper=spawn('/usr/bin/pkexec',['--disable-internal-agent',join(root,'resources/bin/playhouse-package-installer'),...args],
    {stdio:['pipe','pipe','ignore']})
  const log=join(folder,'last-install.json')
  const record=(status,message)=>{
    const temp=log+'.'+randomUUID()
    fs.writeFileSync(temp,JSON.stringify({status,fromVersion,toVersion,message,finishedAt:new Date().toISOString(),acknowledged:false}),{flag:'wx',mode:0o600})
    fs.renameSync(temp,log)
  }
  const launch=marker=>{
    const env={...process.env}
    delete env.ELECTRON_RUN_AS_NODE
    if(marker) env.PLAYHOUSE_UPDATE_HEALTH_MARKER=marker
    const app=spawn(application,[],{env,detached:true,stdio:'ignore'})
    app.on('error',()=>{})
    app.unref()
    return app
  }
  let closed=false
  const timer=setTimeout(()=>helper.kill(),600000)
  helper.stdin.on('error',()=>{})
  helper.on('error',()=>helper.stdout.destroy())
  const ack=value=>helper.stdin.write(Buffer.from([value?1:0]))
  try {
    const lines=require('node:readline').createInterface({input:helper.stdout})
    for await (const line of lines) {
      const msg=JSON.parse(line)
      if(msg.phase==='prepare') {
        const allowed=once(process,'message',{signal:AbortSignal.timeout(4000)})
        process.send('prepare')
        if(!(await allowed)[0]) { ack(false); return }
        const deadline=Date.now()+12000
        while(process.connected && Date.now()<deadline) await delay(100)
        closed=!process.connected
        ack(closed)
      } else if(msg.phase==='ready' && closed && msg.version===toVersion) {
        const marker=join(folder,'health-'+randomUUID())
        const app=launch(marker)
        const deadline=Date.now()+21000
        while(app.pid && app.exitCode===null && !app.signalCode && Date.now()<deadline && !fs.existsSync(marker)) await delay(100)
        const ready=fs.existsSync(marker) && fs.readFileSync(marker,'utf8')===toVersion
        fs.rmSync(marker,{force:true})
        if(!ready && app.pid) app.kill()
        ack(ready)
      } else if(msg.phase==='installed') return record('installed')
      else if(msg.phase==='rolled_back') {
        record('rolledBack',msg.error)
        if(closed) launch()
        return
      } else throw Error(msg.error||'Unexpected installer response.')
    }
    throw Error('The package installer exited early.')
  } catch(error) {
    if(closed) { record('failed',error.message); launch() }
  } finally { clearTimeout(timer); helper.stdin.end() }
}
if(require.main===module && process.send) install(...process.argv.slice(2)).catch(()=>{process.exitCode=1})

const {execFile}=require('node:child_process')
const run=require('node:util').promisify(execFile)
const {uuid}=require('./errors.cjs')
async function sample(runtime) {
  const active=[...runtime.turns.values()].filter(t=>t.agentPID&&t.threadID)
  const percentByThreadID=Object.create(null)
  if (!active.length) return {percentByThreadID}
  const {stdout}=await run('/bin/ps',['-axo','pid=,ppid=,time=,%cpu=,comm='],{maxBuffer:8*1024*1024})
  const now=performance.now()
  const processes=new Map()
  for (const line of stdout.trim().split('\n')) {
    const [pid,parent,time,cpu,...parts]=line.trim().split(/\s+/)
    // macOS ps reports accumulated CPU time in minutes:seconds.hundredths.
    // The instantaneous %cpu can still be zero during a busy child's startup.
    const [minutes,seconds]=time.split(':')
    const elapsed=process.platform==='darwin' ? (+minutes*60 + +seconds)*1000 : NaN
    processes.set(+pid,{parent:+parent,cpu:+cpu,elapsed,name:require('node:path').basename(parts.join(' '))})
  }
  const children=new Map()
  for (const [pid] of processes) {
    let next=pid
    const seen=new Set()
    while (next&&!seen.has(next)) {
      seen.add(next)
      const owners=active.filter(t=>t.agentPID===next)
      if (owners.length) {
        if (owners.length===1||pid!==next) children.set(pid,owners)
        break
      }
      next=processes.get(next)?.parent
    }
  }
  const shared=[...children].filter(([,owners])=>owners.length>1).map(([pid])=>pid)
  const cwd=new Map()
  if (shared.length) {
    const {stdout}=await run('/usr/sbin/lsof',['-nP','-a','-p',shared.join(','),'-d','cwd','-Fpn']).catch(e=>({stdout:e.stdout??''}))
    let pid
    for (const line of stdout.split('\n')) {
      if (line.startsWith('p')) pid=Number(line.slice(1))
      if (line.startsWith('n')) cwd.set(pid,line.slice(1))
    }
  }
  for (const t of active) percentByThreadID[t.threadID]=0
  const roots=await Promise.all(active.map(async turn=>({
    turn,paths:await Promise.all((turn.directories??[]).map(canonical))
  })))
  const assigned=new Map()
  function owner(pid) {
    if(assigned.has(pid)) return assigned.get(pid)
    assigned.set(pid,null)
    const candidates=children.get(pid)
    if(!candidates) return null
    const {parent,name}=processes.get(pid)
    const found=candidates.length===1?candidates[0]:
      /^codex(?:$|-)/.test(name)?null:owner(parent)??owningThread(cwd.get(pid),roots.filter(r=>candidates.includes(r.turn)))
    assigned.set(pid,found)
    return found
  }
  const samples=new Map(active.map(turn=>[turn,new Map()]))
  for(const pid of children.keys()) {
    const match=owner(pid)
    if(!match) continue
    const {elapsed,cpu}=processes.get(pid)
    samples.get(match).set(pid,elapsed)
    const previous=match.cpuBaseline
    const delta=elapsed-previous?.times.get(pid)
    const interval=now-previous?.at
    percentByThreadID[match.threadID]+=delta>=0 && interval>=100 ? 100*delta/interval : cpu
  }
  for (const t of active) {
    if (t.cpuBaseline && now-t.cpuBaseline.at<100) {
      // A second client can read immediately after a subscription tick.
      // Reuse that measurement rather than the OS startup estimate.
      if (t.cpuBaseline.percent == null) delete percentByThreadID[t.threadID]
      else percentByThreadID[t.threadID]=t.cpuBaseline.percent
      continue
    }
    if (!t.cpuBaseline) delete percentByThreadID[t.threadID]
    t.cpuBaseline={at:now,times:samples.get(t),percent:percentByThreadID[t.threadID]}
  }
  return {percentByThreadID}
}
function read(runtime) {
  if (!runtime.cpuReading) runtime.cpuReading=sample(runtime).finally(()=>{runtime.cpuReading=null})
  return runtime.cpuReading
}
async function dispatch(runtime,command,args,event,signal) {
  if (command==='task.cpu-usage') {
    const id=uuid(args.taskID)
    const threadID=runtime.turns.get(id)?.threadID
    const cpuPercent=threadID?(await read(runtime)).percentByThreadID[threadID]??null:null
    return {taskID:id,threadID,cpuPercent,reason:cpuPercent==null?'not_running':null}
  }
  if (!command.endsWith('.subscribe')) return read(runtime)
  while (!signal.aborted) {
    event('cpu_usage_state',await read(runtime))
    await require('node:timers/promises').setTimeout(1000,null,{signal}).catch(()=>{})
  }
  return {}
}
module.exports={dispatch}

async function canonical(path) {
  const {realpath}=require('node:fs/promises')
  const {dirname,basename,join,resolve}=require('node:path')
  const absolute=resolve(path)
  try { return await realpath(absolute) }
  catch {
    const parent=dirname(absolute)
    return parent===absolute?absolute:join(await canonical(parent),basename(absolute))
  }
}
function owningThread(cwd,roots) {
  if(!cwd) return
  let best,depth=-1,ambiguous=false
  for(const {turn,paths} of roots) for(const path of paths) {
    if(cwd!==path&&!cwd.startsWith(path==='/'?path:path+'/')) continue
    if(path.length>depth) { best=turn; depth=path.length; ambiguous=false }
    else if(path.length===depth&&best!==turn) ambiguous=true
  }
  return ambiguous?undefined:best
}
Object.assign(module.exports,{canonical,owningThread})

const { randomUUID } = require('node:crypto')
const { execFile } = require('node:child_process')
const execute = require('node:util').promisify(execFile)

function monitor(turn,config,flush) {
  const running = new Map()
  let pendingWake=false, parked=false, woken=false, resultsDue=1, deadline
  const grace = config.profile?.test ? Number(config.args.__wakeGrace)||4 : 5
  const silence = config.profile?.test ? Number(config.args.__wakeSilence)||30 : 90
  turn.confirmStop=async token=>{
    if (!turn.agentPID) return
    const {stdout}=await execute('ps',['-axo','pid=,ppid='])
    const pids=stdout.trim().split('\n').map(row=>row.trim().split(/\s+/).map(Number))
      .filter(([,parent])=>parent===turn.agentPID).map(([pid])=>pid)
    const key=JSON.stringify([...pids,...running.keys()])
    if (!pids.length && !running.size) return
    if (!token || turn.confirmation?.id!==token || turn.confirmation.key!==key) {
      turn.confirmation={id:randomUUID(),key}
      return {interrupted:false,confirmationID:turn.confirmation.id}
    }
    for (const pid of pids) {
      try {
        const parent=await execute('ps',['-p',String(pid),'-o','ppid='])
        if (Number(parent.stdout)===turn.agentPID) process.kill(pid,'SIGTERM')
      } catch(error) {
        if (error.code!==1 && error.code!=='ESRCH') throw error
      }
    }
  }
  return {
    launch(block) {
      if (block.input?.run_in_background) running.set(block.id,block)
    },
    pending(id) { return running.has(id) },
    async next(packets) {
      if (!deadline) return packets.next()
      let timer
      try {
        return await Promise.race([packets.next(),new Promise(resolve=>{
          timer=setTimeout(()=>resolve({done:true,expired:true}),Math.max(0,deadline-Date.now()))
        })])
      } finally { clearTimeout(timer) }
    },
    system(packet) {
      if (packet.subtype==='init' && (pendingWake || parked)) {
        resultsDue++
        pendingWake=false
        parked=false
        woken=true
        turn.status=undefined
        turn.reason=undefined
        deadline=Date.now()+silence*1000
        return
      }
      const id=packet.tool_use_id
      const activity=turn.items.find(item=>!item.role&&item.id===id)
      if (!activity) return
      if (packet.subtype==='task_started') {
        running.set(id,packet)
        activity.backgroundTaskID=packet.task_id
        activity.status='inProgress'
        turn.activityChanged(activity)
      } else if (packet.subtype==='task_notification' && packet.summary && running.has(id)) {
        running.delete(id)
        pendingWake=true
        activity.status=packet.status
        activity.detail=packet.summary
        activity.durationMs=Math.max(1,Date.now()-activity.started)
        if (activity.childThreadID) {
          activity.backgroundTaskSummary=packet.summary
          if (packet.status==='completed') {
            flush('commentary')
            turn.assistant(packet.summary,'subagent_report','claude-background-agent-result-'+activity.childThreadID)
          }
        }
        turn.activityChanged(activity)
        if (!running.size && parked) deadline=Date.now()+grace*1000
      }
    },
    request() {
      if (woken) deadline=undefined
      pendingWake=false
    },
    steer() {
      flush('commentary')
      if (parked) { parked=false; resultsDue++; deadline=undefined }
    },
    wait() {
      resultsDue--
      if (resultsDue>0) return true
      if (!pendingWake&&!running.size) return false
      parked=true
      const agentPending=turn.items.some(item=>item.childThreadID && running.has(item.id))
      flush(agentPending && !turn.items[0]?.internal ? 'final_answer':'commentary')
      deadline=turn.status||!running.size ? Date.now()+grace*1000 : undefined
      return true
    }
  }
}
module.exports={monitor}

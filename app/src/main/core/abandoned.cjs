// A crash between spawn and recording a manifest may leave a detached provider.
// Only consider a session leader writing stdout to its private run file.
const fs=require('node:fs/promises')
const {join}=require('node:path')
const exec=require('node:util').promisify(require('node:child_process').execFile)

async function owner(output,manifest) {
  const stat=await fs.lstat(output)
  if(!stat.isFile()||stat.nlink!==1||stat.uid!==process.getuid()||await fs.realpath(output)!==output) return
  try { await fs.lstat(manifest); return } catch(error) { if(error.code!=='ENOENT') throw error }
  const {stdout}=await exec('/usr/sbin/lsof',['-nP','-a','-u',String(process.getuid()),'-d','1','-Fpgfan','--',output],{timeout:3000})
  const lines=stdout.trim().split('\n')
  const pids=lines.filter(line=>line.startsWith('p'))
  if(pids.length!==1) return
  const pid=Number(pids[0].slice(1))
  if(pid<=1||pid===process.pid||!lines.includes('g'+pid)||!lines.includes('f1')||
      !lines.includes('n'+output)||!lines.some(line=>['aw','au'].includes(line))) return
  const identity=await exec('/bin/ps',['-p',String(pid),'-o','uid=,pgid=,lstart='])
  const [uid,pgid]=identity.stdout.trim().split(/\s+/).map(Number)
  if(uid!==process.getuid() || pgid!==pid) return
  try { await fs.lstat(manifest); return } catch(error) { if(error.code!=='ENOENT') throw error }
  return {pid,inode:stat.ino,identity:identity.stdout}
}

async function sweep(runtime) {
  if(process.platform!=='darwin') return
  for(const codex of [false,true]) {
    const root=join(runtime.profile.request.dataDirectory,codex?'codex-runs':'provider-runs')
    for(const entry of await fs.readdir(root,{withFileTypes:true}).catch(()=>[])) {
      if(codex?(!entry.isFile()||!entry.name.endsWith('.log')):!entry.isDirectory()) continue
      const path=join(root,entry.name)
      const output=codex?path:join(path,'agent.out')
      const manifest=codex?path.slice(0,-4)+'.json':join(path,'run.json')
      try {
        const first=await owner(output,manifest)
        if(!first) continue
        await require('node:timers/promises').setTimeout(800)
        const last=await owner(output,manifest)
        if(first.pid===last?.pid && first.inode===last.inode && first.identity===last.identity) {
          process.kill(first.pid,'SIGTERM')
          runtime.log('provider.untracked.stopped',{pid:first.pid})
        }
      } catch(error) {
        if(!['ENOENT','ESRCH',1].includes(error.code)) runtime.log('provider.untracked.check_failed',{code:error.code})
      }
    }
  }
}
module.exports={sweep}

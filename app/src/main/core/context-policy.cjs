function switched(previous, requested) {
  const normalize = value => (value ?? '').toLowerCase().replaceAll('[1m]', '')
  const from=normalize(previous), to=normalize(requested)
  if (!from || !to || to==='default' || to===from) return false
  if (to.startsWith('claude-')) return !from.startsWith(to) && !to.startsWith(from)
  return !('-'+from+'-').includes('-'+to+'-')
}
function eligible(prior, settings) {
  return settings.enabled && !prior?.compacted && prior?.tokens>=settings.minimumTokens
}
function idleDue(prior,settings,now,attempted) {
  if (!eligible(prior,settings) || attempted>=prior.at) return false
  const minutes=(now-prior.at)/60000
  return minutes>=settings.idleMinutes && minutes<60
}
function trigger(prior,settings,model,provider,now) {
  if (!eligible(prior,settings)) return
  if (switched(prior.model,model)) return 'model-switch'
  if (provider==='claude' && now-prior.at>=3600000) return 'cold-resume'
}
function cacheMiss(read,write) { return write>=20000 && read*10<write }

async function latest(file) {
  const {size}=await file.stat()
  let carry=Buffer.alloc(0)
  for(let end=size;end>0;) {
    const length=Math.min(end,128*1024)
    end-=length
    const chunk=Buffer.alloc(length)
    await file.read(chunk,0,length,end)
    const data=Buffer.concat([chunk,carry])
    let right=data.length
    for(let i=right-1;i>=-1;i--) {
      if(i>=0 && data[i]!==10) continue
      if(i<0 && end) break
      const line=data.toString('utf8',i+1,right)
      right=i
      if (!line) continue
      let row
      try { row=JSON.parse(line) } catch { continue }
      if (!row || row.isSidechain) continue
      const at=Date.parse(row.timestamp)
      if (row.subtype==='compact_boundary') return {at,compacted:true,tokens:row.compactMetadata?.postTokens,metadata:row.compactMetadata}
      const usage=row.message?.usage
      if(row.type==='assistant' && usage) return {model:row.message.model,at,
        tokens:(usage.input_tokens??0)+(usage.cache_read_input_tokens??0)+(usage.cache_creation_input_tokens??0)}
    }
    carry=data.subarray(0,right)
    if(carry.length>16*1024*1024) return
  }
}
module.exports={switched,idleDue,trigger,cacheMiss,latest}

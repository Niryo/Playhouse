const labels = { primary:'5h', secondary:'Weekly', five_hour:'5h', seven_day:'Weekly',
  seven_day_opus:'Weekly Opus', seven_day_sonnet:'Weekly Sonnet', overage:'Spend limit' }
const label = id => Object.hasOwn(labels,id) ? labels[id] : id.replaceAll('_',' ').replace(/\b\w/g,c=>c.toUpperCase())
const number = x => typeof x === 'number' || typeof x === 'string' && x.trim() ? Number(x) : NaN
function claudeEvent(info) {
  if (!info) return
  const rows = info.unifiedWindows ?? {}
  const changes = Object.create(null)
  const blocked = new Set()
  const limiting = info.rateLimitType
  for (const [key,row] of Object.entries(rows)) {
    const id = Array.isArray(rows) ? row?.type : key
    if (!row || typeof id !== 'string') continue
    changes[id] = row
    if (row.status === 'rejected') blocked.add(id)
  }
  if (typeof limiting === 'string') {
    blocked.add(limiting)
    changes[limiting] = {...changes[limiting], ...info}
  }
  for (const [id,row] of Object.entries(changes)) {
    const used = number(row.utilization), reset = number(row.resetsAt)
    changes[id] = { usedPercent:used <= 1 ? used*100 : used, resetsAt:reset > 1e11 ? reset/1000 : reset }
  }
  const status = new Map([['rejected','rejected'],['allowed_warning','warning'],['allowed','allowed']]).get(info.status)
  const resets = [...blocked].map(id=>changes[id].resetsAt)
  const blockingResetsAt = status==='rejected' && resets.length && resets.every(Number.isFinite) ? Math.max(...resets) : undefined
  return {changes, status, limiting, blockingResetsAt}
}

function codexWindows(main, others) {
  const changes = Object.create(null)
  function add(bucket,prefix='',name='') {
    if(!bucket) return
    for(const id of ['primary','secondary']) {
      const row=bucket[id]
      if(Number.isFinite(row?.usedPercent)) changes[prefix+id]={...row,label:name+label(id)}
    }
    const spend=bucket.individualLimit
    if(Number.isFinite(spend?.remainingPercent)) changes[prefix+'overage']={
      usedPercent:100-spend.remainingPercent,resetsAt:spend.resetsAt,label:name+label('overage')}
  }
  add(main)
  for(const [id,row] of Object.entries(others??{})) {
    if(id!==(main?.limitId??'codex')) add(row,id+'.',(row?.limitName||label(id))+' ')
  }
  return changes
}
module.exports={label,claudeEvent,codexWindows}

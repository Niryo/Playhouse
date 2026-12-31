const minute=60000
const months='jan feb mar apr may jun jul aug sep oct nov dec'.split(' ')
const duration={d:86400,h:3600,m:60,s:1}
function isLimit(text) {
  return /you.ve hit your (?:usage )?limit|(?:rate|usage|\d+-hour|weekly|daily) limit(?:ed| reached| exceeded)|429 Too Many Requests|exceeded your (?:current )?quota/i.test(text)
}
function parts(epoch,zone) {
  const f=new Intl.DateTimeFormat('en-US',{timeZone:zone,year:'numeric',month:'numeric',day:'numeric',hourCycle:'h23',hour:'numeric',minute:'numeric',second:'numeric'})
  return Object.fromEntries(f.formatToParts(epoch).filter(p=>p.type!=='literal').map(p=>[p.type,Number(p.value)]))
}
function localStamp(epoch,zone) {
  const {year,month,day,hour,minute,second}=parts(epoch,zone)
  return Date.UTC(year,month-1,day,hour,minute,second)
}
function inZone(wall,zone) {
  let guess=wall
  for(let i=0;i<3;i++) guess+=wall-localStamp(guess,zone)
  if(localStamp(guess,zone)===wall) return guess
}
function reset(text,now=Date.now(),zone) {
  const epoch=/\|(\d{10}|\d{13})\b/.exec(text)?.[1]
  if(epoch) return Number(epoch)*(epoch.length===10?1000:1)
  const stamp=/\b\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d(?:\.\d+)?)?(?:Z|[+-]\d\d:\d\d)/.exec(text)
  if(stamp&&Number.isFinite(Date.parse(stamp[0]))) return Date.parse(stamp[0])
  const relative=/try again in\s+([\d\w ,]+)/i.exec(text)?.[1]
  if(relative) {
    let seconds=0
    for(const match of relative.toLowerCase().matchAll(/(\d+)\s*(days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b/g))
      seconds+=Number(match[1])*duration[match[2][0]]
    if(seconds>0&&Number.isFinite(new Date(now+seconds*1000).getTime())) return now+seconds*1000
  }
  const match=/(?:resets?|try again at|until)\s+(?:([a-z]+)\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\s+)?(\d{1,2})(?::(\d{2}))?\s*([ap]m)?\b(?:\s*\(([\w+./-]+)\))?/i.exec(text)
  if(!match) return
  const [,month,day,year,h,m,period,named]=match
  if(+m>=60||(!period&&(!m||+h>23))||(period&&(+h>12||+h===0))) return
  const hour=period?+h%12+(period.toLowerCase()==='pm'?12:0):+h
  try {
    zone=named||zone
    const current=parts(now,zone)
    const index=month?months.indexOf(month.slice(0,3).toLowerCase()):current.month-1
    const wall=Date.UTC(year??current.year,index,day??current.day,hour,m??0)
    if(new Date(wall).getUTCMonth()!==index) return
    const instant=inZone(wall,zone)
    return !month&&instant<now?inZone(wall+86400000,zone):instant
  } catch { return }
}
function fromSnapshot(snapshot,now) {
  const windows=(snapshot?.windows??[]).filter(w=>w.resetsAt*1000>now)
  const exhausted=windows.filter(w=>w.usedPercent>=100)
  if(exhausted.length) return Math.max(...exhausted.map(w=>w.resetsAt*1000))
  if(snapshot?.status==='rejected'&&windows.length) return Math.min(...windows.map(w=>w.resetsAt*1000))
}
function apply(turn,message,reported,now=Date.now()) {
  turn.providerFailure=message||'Usage limit reached.'
  const at=reported||reset(message,now)||fromSnapshot(turn.limitSnapshot?.(),now)
  if(at&&Number.isFinite(new Date(at+minute).getTime())) turn.continueAt=Math.max(at,now)+minute
}
module.exports={isLimit,reset,fromSnapshot,apply}

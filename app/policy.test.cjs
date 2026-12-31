const {test}=require('node:test')
const assert=require('node:assert/strict')
const {reset,isLimit,fromSnapshot,apply}=require('./out/runtime/core/reset-time.cjs')
const {canonical,owningThread}=require('./out/runtime/core/cpu.cjs')
const {mkdtemp,rm,realpath}=require('node:fs/promises')
const now=Date.UTC(2026,11,1,10)
const at=(h,m=0,day=1)=>Date.UTC(2026,11,day,h,m)

test('usage limits exclude context, authentication and unrelated failures',()=>{
  for(const message of ["You've hit your limit · resets 3pm (UTC)",'5-hour limit reached','Claude AI usage limit reached|1796126400',
    "You've hit your usage limit. Upgrade to Pro or try again at 3:05 PM.",'Rate limit exceeded. Try again in 2 minutes.','429 Too Many Requests','You exceeded your current quota'])
    assert.equal(isLimit(message),true,message)
  for(const message of ['Prompt is too long','The context window limit was reached','Claude Code needs a valid sign-in.',"Codex couldn't complete this turn."])
    assert.equal(isLimit(message),false,message)
})
test('provider reset clocks, dated clocks, durations, zones and epochs',()=>{
  for(const [text,expected] of [
    ['resets 3pm (UTC)',at(15)],['resets 3:30pm',at(15,30)],['resets 9am',at(9,0,2)],['resets 12am',at(0,0,2)],
    ['Try again at 15:05.',at(15,5)],['try again at 3:05 PM.',at(15,5)],['try again at Dec 3rd, 2026 3:05 PM',at(15,5,3)],
    ['resets 3pm (Asia/Tokyo)',at(6,0,2)],['resets 2pm (Asia/Jerusalem)',at(12)],
    ['Claude AI usage limit reached|1796126400',1796126400000],['Usage limit reached|1796126400000',1796126400000],
    ['rate limited until 2026-12-01T12:30:00Z',at(12,30)],['Try again in 2 minutes.',at(10,2)],['try again in 2 hours 5 minutes',at(12,5)],
    ['Try again in 1 day, 3h and 10m',now+97800000],['try again in 5'],["You've hit your limit"],['429 Too Many Requests'],['resets 25:77']
  ]) assert.equal(reset(text,now,'UTC'),expected,text)
})
test('reported reset wins, exhausted windows use the last reset, rejected fallback uses first',()=>{
  const result={}
  apply(result,'resets 3pm',at(14),now)
  assert.equal(result.continueAt,at(14,1))
  apply(result,'limited',at(8),now)
  assert.equal(result.continueAt,now+60000)
  const windows=[at(9),at(11),at(15)].map(t=>({resetsAt:t/1000,usedPercent:100}))
  assert.equal(fromSnapshot({windows},now),at(15))
  for(const row of windows.slice(1)) row.usedPercent=40
  assert.equal(fromSnapshot({windows,status:'rejected'},now),at(11))
  assert.equal(fromSnapshot({windows},now),undefined)
  assert.equal(fromSnapshot(undefined,now),undefined)
})
test('process cwd maps to the deepest unambiguous canonical workspace',async t=>{
  const root=await mkdtemp('/tmp/playhouse-attribution-')
  t.after(()=>rm(root,{recursive:true,force:true}))
  const path=await realpath(root)
  const roots=[{turn:'a',paths:[await canonical(root+'/src'),path+'/secondary']},{turn:'b',paths:[path+'/src/app']}]
  for(const [dir,owner] of [['src','a'],['src2',undefined],['src/a','a'],['src/app/lib','b'],['secondary/lib','a']])
    assert.equal(owningThread(path+'/'+dir,roots),owner)
  roots.push({turn:'c',paths:[path+'/src']})
  assert.equal(owningThread(path+'/src',roots),undefined)
  assert.equal(owningThread(path+'/src/app',roots),'b')
})

const {claudeEvent,codexWindows,label}=require('./out/runtime/core/usage-windows.cjs')
test('Claude event fractions, percentages, multiple blocking windows and fallback resets',()=>{
  const unifiedWindows={five_hour:{utilization:'0.85',resetsAt:1900000000,status:'rejected'},
    seven_day_opus:{utilization:12,status:'rejected',resetsAt:1900500000000}}
  const rate=claudeEvent({unifiedWindows,status:'rejected',rateLimitType:'five_hour'})
  assert.equal(rate.changes.five_hour.usedPercent,85)
  assert.equal(rate.changes.seven_day_opus.usedPercent,12)
  assert.equal(rate.blockingResetsAt,1900500000)
  assert.equal(claudeEvent({unifiedWindows,status:'allowed_warning'}).status,'warning')
  assert.equal(claudeEvent({unifiedWindows,status:'rejected',rateLimitType:'seven_day'}).blockingResetsAt,undefined)
  assert.equal(claudeEvent({unifiedWindows:[{type:'seven_day',utilization:1}],status:'rejected'}).blockingResetsAt,undefined)
  assert.equal(label('weird_new_limit'),'Weird New Limit')
  assert.equal(label('seven_day_opus'),'Weekly Opus')
})
test('Codex names extra buckets, skips incomplete windows and inverts remaining spend',()=>{
  const primary={usedPercent:30},secondary={usedPercent:62}
  const rows=codexWindows({primary,secondary},{codex:{primary},codex_spark:{limitName:'Spark',primary,secondary:{}}})
  assert.deepEqual(Object.values(rows).map(row=>row.label),['5h','Weekly','Spark 5h'])
  assert.equal(codexWindows({individualLimit:{remainingPercent:89}}).overage.usedPercent,11)
})

const policy=require('./out/runtime/core/context-policy.cjs')
test('compaction respects cache lifetime, threshold, model family and prior attempts',()=>{
  const settings={enabled:true,minimumTokens:150000,idleMinutes:50}
  const prior={model:'claude-opus-5-5',at:1000,tokens:150000}
  const time=m=>prior.at+m*60000
  for(const [minutes,due] of [[49,false],[50,true],[59,true],[60,false]]) assert.equal(policy.idleDue(prior,settings,time(minutes)),due)
  assert.equal(policy.idleDue(prior,settings,time(51),prior.at),false)
  for(const change of [{compacted:true},{tokens:149999}]) assert.equal(policy.idleDue({...prior,...change},settings,time(55)),false)
  for(const model of ['opus','opus[1m]','Default','claude-opus-5-5-20251001'])
    assert.equal(policy.trigger(prior,settings,model,'claude',time(5)),undefined)
  assert.equal(policy.trigger(prior,settings,'sonnet','claude',time(5)),'model-switch')
  assert.equal(policy.trigger(prior,settings,'opus','claude',time(60)),'cold-resume')
  assert.equal(policy.trigger(prior,settings,'opus','codex',time(60)),undefined)
  assert.equal(policy.trigger(prior,{...settings,enabled:false},'sonnet','claude',time(60)),undefined)
  assert.equal(policy.cacheMiss(30000,600000),true)
  assert.equal(policy.cacheMiss(0,5000),false)
})
test('session tail skips subagents and follows the latest compact boundary',async()=>{
  const fs=require('node:fs/promises')
  const root=await mkdtemp('/tmp/compaction-')
  const file=await fs.open(root+'/session.jsonl','w+')
  try {
    const call={type:'assistant',timestamp:'2026-11-12T10:05:00.250Z',message:{model:'sonnet',usage:{
      input_tokens:3,cache_read_input_tokens:170000,cache_creation_input_tokens:10000,output_tokens:40}}}
    await file.writeFile([call,{...call,isSidechain:true,message:{usage:{input_tokens:99}}},{metadata:'x'.repeat(1200000)}].map(x=>JSON.stringify(x)).join('\n')+'\n')
    assert.equal((await policy.latest(file)).tokens,180003)
    await file.writeFile(JSON.stringify({subtype:'compact_boundary',compactMetadata:{postTokens:6200}})+'\n')
    assert.equal((await policy.latest(file)).tokens,6200)
  } finally { await file.close(); await rm(root,{recursive:true}) }
})

test('legacy follow-ups import once, keeping images and async answers without redispatch',async()=>{
  const fs=require('node:fs/promises')
  const {Transcript}=require('./out/runtime/core/transcript.cjs')
  const root=await mkdtemp('/tmp/legacy-followups-')
  const taskID=crypto.randomUUID().toUpperCase()
  const items=['queued','dispatching','needsAction'].map((state,i)=>({
    taskID,id:crypto.randomUUID().toUpperCase(),state,text:'Answer '+i,threadID:'prior',
    asyncAnswerMode:'plan',asyncQuestionItemID:'question-'+i,imageDataURLs:['data:image/png;base64,YQ==']
  }))
  try {
    await fs.writeFile(root+'/queued-conversation-messages.json',JSON.stringify({[taskID]:items}))
    for(let i=0;i<3;i++) {
      const store=new Transcript(root)
      try {
        const state=store.state(taskID)
        assert.deepEqual(state.queuedMessages,items.slice(i).map(item=>({...item,state:'needsAction'})))
        state.queuedMessages.shift()
        store.save(taskID,state)
      } finally { store.close() }
    }
  } finally { await rm(root,{recursive:true}) }
})

test('detached provider owns its process group and receives complete large stdin writes',{timeout:15000},async()=>{
  const {connect,startTime}=require('./out/runtime/core/provider-io.cjs')
  const {once}=require('node:events')
  const {execFileSync}=require('node:child_process')
  const root=await realpath(await mkdtemp('/tmp/provider-pipe-'))
  let pipe,pid
  try {
    pipe=connect({executable:'/bin/sh',cwd:root,env:process.env,run:{provider:'claude',turn:{},
      profile:{request:{dataDirectory:root}},started:id=>{pid=id}}},
      ['-c','pwd; IFS= read -r text; echo "${#text}"'])
    assert.ok(startTime(pid))
    assert.equal(startTime(99999999),null)
    assert.equal(Number(execFileSync('/bin/ps',['-p',String(pid),'-o','pgid='])),pid)
    let output=''
    pipe.stdout.on('data',data=>{output+=data})
    const end=once(pipe.stdout,'end')
    pipe.stdin.write('x'.repeat(128*1024)+'\n')
    await end
    assert.equal(output.trim(),root+'\n131072')
  } finally { await pipe?.finish(); await rm(root,{recursive:true}) }
})

test('a bounded waiter releases its partial locks after timing out',{timeout:5000},async()=>{
  const {locked}=require('./out/runtime/core/allocation.cjs')
  const dataDirectory=await mkdtemp('/tmp/lock-wait-')
  const profile={request:{dataDirectory}}
  try {
    await locked({profile},'task',['second'],async()=>{
      await assert.rejects(locked({profile},'task',['first','second'],()=>assert.fail(),undefined,50),/within/)
      await locked({profile},'task',['first'],()=>{},undefined,100)
    })
  } finally { await rm(dataDirectory,{recursive:true}) }
})

test('plugin nodes retain updated common and atom props on the same component',{timeout:10000},async()=>{
  const {Worker}=require('node:worker_threads')
  const {once}=require('node:events')
  const worker=new Worker(require.resolve('./out/runtime/core/script-engine.cjs'),{
    workerData:{directory:__dirname+'/out/runtime/Resources/PluginRuntime'}})
  try {
    worker.postMessage({props:{},source:`
      function Panel() {
        var state = React.useState("idle");
        return h(Button,{testID:"run", title:state[0], disabled:state[0]==="done",onPress:function(){state[1]("done")}})
      }
      Playhouse.render(h(Panel));
    `,events:['run:onPress']})
    const [result]=await once(worker,'message')
    assert.deepEqual(result.errors,[])
    assert.equal(result.tree.props.title,'done')
    assert.equal(result.tree.props.disabled,true)
    assert.equal(result.tree.updates,1)
  } finally { await worker.terminate() }
})

async function modelDirectory(t) {
  const root=await mkdtemp(require('node:path').join(require('node:os').tmpdir(),'playhouse-model-'))
  t.after(()=>rm(root,{recursive:true,force:true}))
  return root
}

test('schema 14 upgrades legacy rows once and rejects damaged or newer stores',async t=>{
  const {Store}=require('./out/runtime/core/store.cjs')
  const schema=require('./out/runtime/core/schema.json')
  // A new persisted field requires a migration even if its value is optional.
  assert.equal(require('node:crypto').createHash('sha256').update(JSON.stringify(schema)).digest('hex'),
    '971438d39c7fc6feeef6a31537ea4f71a54fa88e1204295febe796e03fdab0bb')
  const root=await modelDirectory(t)
  const file=require('node:path').join(root,'Playhouse-v3.sqlite')
  const db=new (require('node:sqlite').DatabaseSync)(file)
  db.exec(`CREATE TABLE board_tasks(id TEXT PRIMARY KEY,revision INTEGER,title TEXT);
    INSERT INTO board_tasks VALUES('existing',1,'Saved task'); PRAGMA user_version=13`)
  db.close()
  const upgraded=new Store(root)
  try {
    assert.equal(upgraded.db.prepare('PRAGMA user_version').get().user_version,14)
    const row=upgraded.get('board_tasks','existing')
    assert.equal(row.title,'Saved task')
    assert.equal(row.lifecycleRevision,null)
    upgraded.db.exec("DELETE FROM store_meta WHERE key='pendingLifecycleReset'")
  } finally { upgraded.close() }
  const reopened=new Store(root)
  try {
    assert.equal(reopened.db.prepare("SELECT value FROM store_meta WHERE key='pendingLifecycleReset'").get(),undefined)
    reopened.db.exec('ALTER TABLE board_tasks DROP COLUMN title; PRAGMA user_version=15')
  } finally { reopened.close() }
  assert.throws(()=>new Store(root),/newer Playhouse/)
  const damaged=new (require('node:sqlite').DatabaseSync)(file)
  damaged.exec('PRAGMA user_version=14')
  damaged.close()
  assert.throws(()=>new Store(root),/no such column: title/)
})

test('independent writers merge changed fields and publish only committed revisions',async t=>{
  const {Store}=require('./out/runtime/core/store.cjs')
  const root=await modelDirectory(t)
  const notifications=[]
  const a=new Store(root,event=>notifications.push(event)), b=new Store(root)
  try {
    a.write(tx=>tx.insert('board_tasks',{id:'a',title:'First'}))
    b.write(tx=>tx.update('board_tasks','a',{title:'Second'}))
    a.write(tx=>tx.update('board_tasks','a',{statusMessage:'Saved'}))
    assert.equal(a.get('board_tasks','a').title,'Second')
    assert.equal(b.get('board_tasks','a').statusMessage,'Saved')
    assert.throws(()=>a.write(tx=>{
      tx.remove('board_tasks','a')
      tx.update('board_tasks','missing',{title:'Missing'})
    }),/no longer exists/)
    assert.equal(b.get('board_tasks','a').title,'Second')
    a.write(tx=>tx.remove('board_tasks','a'))
    assert.equal(b.get('board_tasks','a'),undefined)
    assert.deepEqual(notifications.map(event=>event.revision),[1,3,4])
  } finally { a.close(); b.close() }
})

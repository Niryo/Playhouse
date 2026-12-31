const {iso}=require('./store.cjs')

function migrate(store) {
  const row=store.db.prepare('SELECT * FROM board_tasks WHERE legacyStandaloneChatMarker=1 LIMIT 1').get()
  if(!row) return
  const schema=require('./schema.json').standalone_chats
  const chat=Object.fromEntries(Object.entries(row).filter(([key])=>key!=='revision' && Object.hasOwn(schema,key)))
  store.write(tx=>{
    tx.insert('standalone_chats',chat)
    tx.remove('board_tasks',row.id)
  })
}

function begin(runtime,id,turn) {
  const {db}=require('./chat.cjs').pages(runtime)
  db.prepare('INSERT OR REPLACE INTO chat_inflight_turn(chat_id,started_at) VALUES(?,?)')
    .run(id,new Date().toISOString())
}
function restore(runtime,id,turn) {
  const {db,active}=require('./chat.cjs').pages(runtime)
  const inflight=db.prepare('SELECT started_at FROM chat_inflight_turn WHERE chat_id=?').get(id)
  turn.reattached=true
  if(!inflight) return
  const page=active(id)
  const signal=db.prepare('SELECT page_id FROM chat_turn_signals WHERE chat_id=? AND recorded_at>=? ORDER BY seq DESC LIMIT 1')
    .get(id,inflight.started_at)
  if(signal && signal.page_id===page?.id) {
    turn.page=page
    turn.status='Waiting Response'
    if(page.createdAt>=inflight.started_at) turn.originalPage={id:null}
  }
}
function lost(runtime,id,turn) {
  if(!turn.page) return
  require('./chat.cjs').fileTurn(runtime,id,{...turn,threadID:null,reattached:false})
  runtime.log('chat.page.turn_recovered',{taskID:id,pageID:turn.page.id,source:'close-turn',
    reason:turn.provider==='codex'?'startup':'reattach-lost'})
}
function startup(runtime,id) {
  const {db,active}=require('./chat.cjs').pages(runtime)
  const page=active(id)
  if(!page||page.messageCount||db.prepare('SELECT 1 FROM chat_inflight_turn WHERE chat_id=?').get(id)) return
  const transcript=runtime.transcript.db
  const row=transcript.prepare('SELECT id FROM conversation_turns WHERE task_id=? ORDER BY seq DESC LIMIT 1').get(id)
  if(!row || db.prepare('SELECT 1 FROM chat_messages WHERE turn_id=?').get(row.id)) return
  const items=transcript.prepare('SELECT payload FROM conversation_messages WHERE task_id=? AND turn_id=? ORDER BY seq')
    .all(id,row.id).map(entry=>JSON.parse(entry.payload))
  const first=items[0]
  if(!first || first.internal || first.role!=='user') return
  const time=value=>Date.parse(typeof value==='number'?iso(value):value)
  if(!(time(first.createdAt)<=time(page.createdAt) && time(page.createdAt)<=time(items.at(-1).createdAt))) return
  require('./chat.cjs').fileTurn(runtime,id,{page,items,id:row.id,provider:first.provider})
  runtime.log('chat.page.turn_recovered',{taskID:id,pageID:page.id,source:'page-opened-in-turn',reason:'startup'})
}
module.exports={migrate,begin,restore,lost,startup}

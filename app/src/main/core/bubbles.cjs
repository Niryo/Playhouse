const {randomUUID}=require('node:crypto')
const {seconds,iso,transaction}=require('./store.cjs')
const {fail,invalid,uuid}=require('./errors.cjs')
const {open,pages}=require('./chat.cjs')

function describe(runtime,row) {
  return {id:row.id,chatID:row.parallelOfChatID,anchorTurnID:row.parallelAnchorTurnID,
    prompt:row.parallelPrompt,createdAt:iso(row.createdAt),isRunning:runtime.turns.has(row.id)}
}
async function dispatch(runtime,command,args,environment,event) {
  const chat=open(runtime)
  const {store,transcript}=runtime
  if(command==='chat.bubble.list') {
    const rows=store.db.prepare('SELECT * FROM standalone_chats WHERE parallelOfChatID=? ORDER BY createdAt').all(chat.id)
    return {bubbles:rows.map(row=>describe(runtime,row))}
  }
  if(command==='chat.bubble.close') return close(runtime,chat,uuid(args.bubbleID))
  if(!args.message?.trim()&&!args.images?.length) invalid('Enter a message.')
  for(const pageID of args.contextPages??[]) if(pages(runtime).read(pageID).page.chatID!==chat.id) invalid('Unknown page.')
  const parent=store.get('standalone_chats',chat.id)
  const row={id:randomUUID().toUpperCase(),title:'Parallel chat',createdAt:seconds(),statusRawValue:'Waiting Response',
    conversationProviderRawValue:parent.conversationProviderRawValue,conversationEffortRawValue:parent.conversationEffortRawValue,
    conversationModelIDsData:parent.conversationModelIDsData,lifecycleRevision:0,hasUnsentDraft:0,totalInProgressSeconds:0,
    totalInputTokens:0,totalOutputTokens:0,totalCacheReadTokens:0,totalCacheCreationTokens:0,
    parallelOfChatID:chat.id,parallelPrompt:args.message,
    parallelAnchorTurnID:transcript.db.prepare('SELECT turn_id FROM conversation_messages WHERE task_id=? ORDER BY seq DESC LIMIT 1').get(chat.id)?.turn_id??null}
  store.write(tx=>tx.insert('standalone_chats',row))
  event('bubble_created',{...describe(runtime,row),isRunning:true})
  await require('./turns.cjs').send(runtime,{...args,taskID:row.id,newPage:true},environment,event)
  return {bubble:describe(runtime,row)}
}

function splice(transcript,source,target,afterTurnID) {
  const db=transcript.db
  transaction(db,()=>{
    const count=db.prepare('SELECT count(*) n FROM conversation_turns WHERE task_id=?').get(source).n
    if(!count) return
    const anchor=afterTurnID?db.prepare('SELECT seq FROM conversation_turns WHERE task_id=? AND id=?').get(target,afterTurnID)?.seq:0
    if(anchor==null) fail('not_found','Missing anchor turn.')
    db.prepare('UPDATE conversation_turns SET seq=-seq WHERE task_id=? AND seq>?').run(target,anchor)
    db.prepare('UPDATE conversation_turns SET seq=?-seq WHERE task_id=? AND seq<0').run(count,target)
    db.prepare('UPDATE conversation_turns SET task_id=?,seq=seq+? WHERE task_id=?').run(target,anchor,source)
    for(const table of ['messages','activities']) {
      db.prepare('UPDATE conversation_'+table+' SET task_id=?,seq=NULL WHERE task_id=?').run(target,source)
    }
    for(const table of ['item_aliases','call_usage','token_usage']) {
      db.prepare('UPDATE conversation_'+table+' SET task_id=? WHERE task_id=?').run(target,source)
    }
    const state=transcript.state(target)
    // A chosen provider's divider waits as the last segment, so the page's segments go before it.
    const end=state.segments.length-(state.segments.at(-1)?.pendingBoundary?1:0)
    state.segments.splice(end,0,...transcript.state(source).segments)
    transcript.save(target,state)
    db.prepare('DELETE FROM conversation_state WHERE task_id=?').run(source)
  })
  transcript.ensureOrder(target)
}

function close(runtime,chat,id) {
  const row=runtime.store.get('standalone_chats',id)
  if(row?.parallelOfChatID!==chat.id) fail('not_found','Unknown parallel chat.')
  if(runtime.turns.has(id)) fail('invalid_transition','Wait for the reply before closing.')
  const {db,archive}=pages(runtime)
  const list=owner=>db.prepare('SELECT id,closed_at FROM chat_pages WHERE chat_id=? ORDER BY coalesce(display_order,rowid)').all(owner)
  const current=list(chat.id)
  const pageIDs=list(id).map(p=>p.id)
  const anchor=row.parallelAnchorTurnID
  const anchorPage=db.prepare('SELECT page_id FROM chat_messages WHERE turn_id=? LIMIT 1').get(anchor)?.page_id
  const last=page=>db.prepare('SELECT turn_id FROM chat_messages WHERE page_id=? ORDER BY timeline_order DESC LIMIT 1').get(page)?.turn_id
  let position=current.findIndex(p=>p.id===anchorPage)
  if(position<0) position=0
  else if(current[position].closed_at&&last(anchorPage)===anchor) position++
  const afterTurnID=position?last(current[position-1].id):null
  splice(runtime.transcript,id,chat.id,afterTurnID)
  transaction(db,()=>{
    db.prepare('UPDATE chat_pages SET chat_id=?,closed_at=coalesce(closed_at,?) WHERE chat_id=?').run(chat.id,new Date().toISOString(),id)
    const order=current.map(p=>p.id)
    order.splice(position,0,...pageIDs)
    const update=db.prepare('UPDATE chat_pages SET display_order=? WHERE id=?')
    order.forEach((page,n)=>update.run(n+1,page))
    for(const table of ['chat_meta','chat_user_new_page','chat_turn_signals']) db.prepare('DELETE FROM '+table+' WHERE chat_id=?').run(id)
  })
  for(const page of pageIDs) archive(page)
  runtime.store.write(tx=>tx.remove('standalone_chats',id))
  runtime.streams.changed(chat.id)
  return {pageIDs,afterTurnID}
}
module.exports={dispatch}

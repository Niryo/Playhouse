const { randomUUID } = require('node:crypto')
const { seconds } = require('./store.cjs')
const { record } = require('./tasks.cjs')
const { uuid, fail } = require('./errors.cjs')

function open(runtime) {
  const { store, settings } = runtime
  let row = store.db.prepare('SELECT * FROM standalone_chats WHERE parallelOfChatID IS NULL AND authoredPluginID IS NULL ORDER BY createdAt LIMIT 1').get()
  if(!row) {
    require('./chat-recovery.cjs').migrate(store)
    row=store.db.prepare('SELECT * FROM standalone_chats WHERE parallelOfChatID IS NULL AND authoredPluginID IS NULL ORDER BY createdAt LIMIT 1').get()
  }
  if (!row) {
    row = { id: randomUUID().toUpperCase(), title: 'Chat', createdAt: seconds(), statusRawValue: 'Waiting Response',
      conversationProviderRawValue: settings.get().defaultProvider, lifecycleRevision: 0, hasUnsentDraft: 0,
      totalInProgressSeconds: 0, conversationEffortRawValue: 'medium', totalInputTokens: 0, totalOutputTokens: 0,
      totalCacheReadTokens: 0, totalCacheCreationTokens: 0 }
    store.write(tx => tx.insert('standalone_chats', row))
  }
  if(runtime.checkedChat!==row.id) {
    require('./chat-recovery.cjs').startup(runtime,row.id)
    runtime.checkedChat=row.id
  }
  return record(row)
}

const fs = require('node:fs')
const { join } = require('node:path')
const { DatabaseSync } = require('node:sqlite')
const { transaction, iso } = require('./store.cjs')
const { invalid } = require('./errors.cjs')
const now = () => new Date().toISOString()
const pageColumns = 'id,chat_id chatID,title,summary,created_at createdAt,closed_at closedAt,provider,provider_session_id providerSessionID,message_count messageCount'
const key = () => randomUUID().toUpperCase()

function pages(runtime) {
  if (runtime.pages) return runtime.pages
  const root = runtime.profile.request.dataDirectory
  const archiveDirectory = join(root, 'StandaloneChat-Pages')
  fs.mkdirSync(archiveDirectory, { recursive:true, mode:0o700 })
  const db = new DatabaseSync(join(root, 'StandaloneChat-v1.sqlite'))
  db.exec('PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL;')
  db.exec(fs.readFileSync(join(__dirname, 'chat.sql'), 'utf8'))
  if(!db.prepare('PRAGMA table_info(chat_pages)').all().some(c=>c.name==='display_order'))
    db.exec('ALTER TABLE chat_pages ADD COLUMN display_order INTEGER')
  for (const [table, cols] of [['chat_pages',['title','summary']],['chat_messages',['text']]]) {
    const fts = table + '_fts'
    const insert = 'INSERT INTO '+fts+'(rowid,'+cols+') VALUES(new.rowid,'+cols.map(c=>'new.'+c)+');'
    const remove = 'INSERT INTO '+fts+'('+fts+',rowid,'+cols+") VALUES('delete',old.rowid,"+cols.map(c=>'old.'+c)+');'
    for (const [name, action, body] of [['ai','INSERT',insert],['ad','DELETE',remove],['au','UPDATE',remove+insert]]) {
      db.exec('CREATE TRIGGER IF NOT EXISTS '+table+'_'+name+' AFTER '+action+' ON '+table+' BEGIN '+body+' END;')
    }
  }
  const active = id => db.prepare('SELECT '+pageColumns+' FROM chat_pages WHERE chat_id=? AND closed_at IS NULL ORDER BY rowid DESC LIMIT 1').get(id)
  function read(id) {
    const page = db.prepare('SELECT '+pageColumns+' FROM chat_pages WHERE id=?').get(uuid(id,'pageID'))
    if (!page) fail('not_found', 'No such chat page.')
    const messages = db.prepare('SELECT id,page_id pageID,turn_id turnID,role,text,created_at createdAt,timeline_order timelineOrder FROM chat_messages WHERE page_id=? ORDER BY timeline_order').all(page.id)
    return { page, messages, filePath: join(archiveDirectory, page.id+'.json') }
  }
  function archive(id) {
    const { page,messages,filePath } = read(id)
    const temp = filePath + '.' + key()
    fs.writeFileSync(temp,JSON.stringify({ page,messages }),{flag:'wx',mode:0o600})
    fs.renameSync(temp,filePath)
  }
  function create(chat,title) {
    if (!title?.trim()) invalid('Enter a title for the new page.')
    const previous = active(chat.id)
    transaction(db, () => {
      if (previous) db.prepare('UPDATE chat_pages SET closed_at=? WHERE id=?').run(now(),previous.id)
      db.prepare('INSERT INTO chat_pages(id,chat_id,title,created_at,provider) VALUES(?,?,?,?,?)').run(key(),chat.id,title.trim(),now(),chat.conversationProvider)
    })
    if (previous) archive(previous.id)
    const page = active(chat.id)
    archive(page.id)
    return page
  }
  function name(chat, title, reuse) {
    if (!title?.trim()) invalid('Enter a page title.')
    const page = active(chat.id)
    if (!page || !reuse || page.messageCount) return create(chat,title)
    db.prepare('UPDATE chat_pages SET title=? WHERE id=?').run(title.trim(),page.id)
    archive(page.id)
    return active(chat.id)
  }
  return runtime.pages = { db,archiveDirectory,read,active,create,archive,name }
}

function dispatch(runtime,command,args) {
  const main=open(runtime)
  const other=command==='chat.page.close-turn'&&runtime.store.get('standalone_chats',uuid(args.chatID,'chatID'))
  const chat=other?.parallelOfChatID===main.id?record(other):main
  const { db,archiveDirectory,read,active,create,archive } = pages(runtime)
  const id = chat.id
  const current = active(id)
  if (command === 'chat.page.read' && runtime.classifying) return runtime.classifying.then(()=>read(args.pageID))
  if (command === 'chat.status' && runtime.retryPage && !runtime.classifying) return runtime.retryPage().then(() => status())
  function status() {
    return { chatID:id, activePage:active(id), missedPreviousPageSignal:!!db.prepare('SELECT last_turn_missed_signal missed FROM chat_meta WHERE chat_id=?').get(id)?.missed }
  }
  if (command === 'chat.status' && runtime.classifying) {
    return require('./allocation.cjs').locked(runtime,'conversation-turn',[id],async () => {
      await runtime.classifying
      return status()
    })
  }
  switch (command) {
    case 'chat.status': return status()
    case 'chat.page.list': {
      if (!db.prepare('SELECT 1 FROM chat_archive_migrations WHERE version=1').get()) {
        for (const page of db.prepare('SELECT id FROM chat_pages').all()) archive(page.id)
        db.exec('INSERT OR IGNORE INTO chat_archive_migrations VALUES(1)')
      }
      return { archiveDirectory, pages: db.prepare('SELECT '+pageColumns+' FROM chat_pages WHERE chat_id=? AND instr(lower(title),lower(?))>0 ORDER BY coalesce(display_order,rowid) DESC LIMIT ?').all(id,args.title?.trim()??'',Number(args.limit ?? -1)).map(p=>({...p,providerSessionID:p.providerSessionID??undefined,chatID:'default'})) }
    }
    case 'chat.page.read':
      if(!/^[0-9a-f-]{36}$/i.test(args.pageID)) fail('operation_failed','No such chat page.')
      return read(args.pageID)
    case 'chat.page.turns': return { turns:Object.fromEntries(db.prepare('SELECT DISTINCT turn_id,page_id FROM chat_messages JOIN chat_pages ON chat_pages.id=page_id WHERE chat_id=?').all(id).map(m=>[m.turn_id,m.page_id])) }
    case 'chat.page.search': {
      const query = args.query.trim().split(/\s+/).map(word=>'"'+word.replaceAll('"','""')+'"').join(' AND ')
      const matches = db.prepare('SELECT id,rank,snippet(chat_pages_fts,-1,?,?,?,16) fragment FROM chat_pages_fts JOIN chat_pages p ON p.rowid=chat_pages_fts.rowid WHERE chat_pages_fts MATCH ? AND chat_id=?').all('','','…',query,id)
      const seen = new Set(matches.map(m=>m.id))
      for (const m of db.prepare("SELECT page_id id,rank,snippet(chat_messages_fts,0,'','','…',16) fragment FROM chat_messages_fts JOIN chat_messages m ON m.rowid=chat_messages_fts.rowid JOIN chat_pages p ON p.id=m.page_id WHERE chat_messages_fts MATCH ? AND p.chat_id=? ORDER BY rank").all(query,id)) {
        if (!seen.has(m.id)) matches.push(m)
        seen.add(m.id)
      }
      return { matches:matches.map(m=>({ page:read(m.id).page, snippet:m.fragment,rank:m.rank })) }
    }
    case 'chat.page.new':
      if (!args.title?.trim()) invalid('Enter a title for the new page.')
      runtime.finishClassification?.(id)
      return { page:create(chat,args.title) }
    case 'chat.page.close-turn': {
      if (uuid(args.chatID,'chatID') !== id) fail('not_found','No such chat.')
      const running = runtime.turns.get(id)
      const page = args.continues && current ? current : pages(runtime).name(chat,args.newTitle ?? (args.continues ? 'Chat' : ''),running?.newPage)
      db.prepare('INSERT INTO chat_turn_signals(chat_id,page_id,recorded_at) VALUES(?,?,?)').run(id,page.id,now())
      const turn = runtime.turns.get(id)
      if (turn) { if (!(turn.newPage && args.continues)) turn.page = page; turn.status = 'Waiting Response' }
      return { chatID:id,page }
    }
  }
}

// Pages hold what was typed: a mention's paths and task details would match unrelated page searches.
function pageText(item) {
  const text = item.text ?? ''
  return item.role === 'user' && text.includes('<playhouse-mentions>') ? require('./mentions.cjs').typed(text) : text
}

function fileTurn(runtime, id, turn) {
  const { db, active, create, archive } = pages(runtime)
  const page = turn.page ?? active(id) ?? create(record(runtime.store.get('standalone_chats',id)), 'Chat')
  transaction(db, () => {
    db.prepare('DELETE FROM chat_inflight_turn WHERE chat_id=?').run(id)
    if(db.prepare('SELECT 1 FROM chat_messages WHERE page_id=? AND turn_id=?').get(page.id,turn.id)) return
    let order = db.prepare('SELECT coalesce(max(timeline_order),0) n FROM chat_messages WHERE page_id=?').get(page.id).n
    const insert = db.prepare('INSERT INTO chat_messages(id,page_id,turn_id,role,text,created_at,timeline_order) VALUES(?,?,?,?,?,?,?)')
    for (const item of turn.items) {
      if (!item.role || item.internal || item.automaticSender) continue
      insert.run(key(),page.id,turn.id,item.role,pageText(item),typeof item.createdAt==='string'?item.createdAt:iso(item.createdAt) ?? now(),++order)
    }
    db.prepare('UPDATE chat_pages SET provider=?,provider_session_id=?,message_count=(SELECT count(*) FROM chat_messages WHERE page_id=?) WHERE id=?')
      .run(turn.provider,turn.originalPage && turn.originalPage.id !== page.id ? null : turn.threadID ?? null,page.id,page.id)
    db.prepare('INSERT INTO chat_meta(chat_id,last_turn_missed_signal) VALUES(?,?) ON CONFLICT(chat_id) DO UPDATE SET last_turn_missed_signal=excluded.last_turn_missed_signal')
      .run(id,Number(!turn.page))
  })
  db.prepare('DELETE FROM chat_user_new_page WHERE chat_id=? AND page_id=?').run(id,page.id)
  if(turn.reattached) runtime.log('chat.page.reattached_turn.filed',{taskID:id,pageID:page.id,signal:turn.classified?'missed':'close-turn'})
  archive(page.id)
}

module.exports = { open,dispatch,fileTurn,pages }

function prepare(runtime,task,args,config,turn) {
  const { db,active,create,read } = pages(runtime)
  const pending = db.prepare('SELECT page_id FROM chat_user_new_page WHERE chat_id=?').get(task.id)
  let page = active(task.id)
  if (pending && page?.id === pending.page_id && !page.messageCount && !args.newPage) {
    transaction(db, () => {
      db.prepare('DELETE FROM chat_pages WHERE id=?').run(page.id)
      db.prepare('DELETE FROM chat_user_new_page WHERE chat_id=?').run(task.id)
      db.prepare('UPDATE chat_pages SET closed_at=NULL WHERE rowid=(SELECT max(rowid) FROM chat_pages WHERE chat_id=?)').run(task.id)
    })
    fs.rmSync(join(pages(runtime).archiveDirectory,uuid(page.id)+'.json'),{ force:true })
    page = active(task.id)
    if (page) pages(runtime).archive(page.id)
  }
  if (args.newPage && (!page || pending?.page_id !== page.id || page.messageCount)) {
    page = create(task,'New page')
    db.prepare('INSERT OR REPLACE INTO chat_user_new_page(chat_id,page_id) VALUES(?,?)').run(task.id,page.id)
  }
  turn.originalPage = page
  turn.newPage = !!args.newPage
  config.session = page?.provider === turn.provider ? page.providerSessionID : undefined
  const label = p => JSON.stringify(p.title)+' (id: '+p.id+', '+p.createdAt+')'
  const parts = []
  const line = message => (message.role === 'user' ? 'User' : turn.provider === 'claude' ? 'Claude' : 'Codex')+': '+message.text
  if (!config.session && page) {
    parts.push("Playhouse chat page metadata, not part of the user's message.",
      'Current page: '+label(page))
    const latest = ['assistant','user'].map(role=>db.prepare('SELECT role,text FROM chat_messages WHERE page_id=? AND role=? ORDER BY timeline_order DESC LIMIT 1').get(page.id,role)).filter(Boolean)
    if (latest.length) parts.push('Its latest exchange, shortened:\n'+latest.reverse().map(line).map(t=>t.length>900?t.slice(0,900)+' […]':t).join('\n'))
    const recent = db.prepare('SELECT '+pageColumns+' FROM chat_pages WHERE chat_id=? AND id<>? ORDER BY rowid DESC LIMIT 8').all(task.id,page.id)
    if (recent.length) parts.push('Recent pages, newest first:\n'+recent.map(p=>'- '+label(p)).join('\n'))
    if (args.newPage) parts.push('The user started this new page for their message, so treat it as a new topic. Name it with --continues false --new-title "<short title>".')
    else parts.push("If the user's message continues a page, run chat page read <page-id> to load that page before answering.")
  }
  for (const id of args.contextPages ?? []) {
    const attached = read(id)
    if (attached.page.chatID !== (task.parallelOfChatID??task.id)) invalid('Page belongs to another chat.')
    parts.push('Playhouse page '+label(attached.page)+':\n\n'+attached.messages.map(line).join('\n').slice(-Math.floor(64000/args.contextPages.length)))
  }
  config.args.message = (parts.length ? '<playhouse-handoff-context>\n'+parts.join('\n\n')+'\n</playhouse-handoff-context>\n\n' : '') + args.message
}

function settle(runtime,task,turn,config) {
  const body = turn.original ?? turn
  body.page = turn.page
  body.originalPage = turn.originalPage
  if (turn.original && !turn.originalPage && turn.page) body.threadID = undefined
  const id = task.id
  if (turn.page) return fileTurn(runtime,id,body)
  if (config.args.contextPages?.length && turn.originalPage) { body.page = turn.originalPage; return fileTurn(runtime,id,body) }
  const { db,active,create } = pages(runtime)
  const page = active(id)
  const message = "Classify the latest user message for Playhouse's continuous chat page index. Return only JSON with continues (boolean) and title (short string for a new topic, null otherwise).\nCurrent page: "+JSON.stringify(page?.title ?? null)+'\nLatest user message:\n'+pageText(body.items[0])
  const run = turn.provider === 'claude' ? require('./claude.cjs').claude : require('./codex.cjs').codex
  runtime.log('chat.page.fallback.scheduled',{taskID:id})
  body.classified=true
  // An explicit page break must commit the previous exchange synchronously.
  // A late classifier result must never move it to the new page.
  let superseded=false
  runtime.finishClassification = chatID => {
    if (chatID!==id) return
    body.page=page
    fileTurn(runtime,id,body)
    superseded=true
    runtime.finishClassification=runtime.retryPage=runtime.classifying=undefined
  }
  const decide = async () => {
    for (let attempt = 0; attempt < 2; attempt++) {
      let answer
      const helper = { model:turn.provider === 'claude'?'haiku':'gpt-6-luna', effort:'low',mode:'default',items:[],
        session(value) { this.threadID = value }, assistant(text) { answer = text }, activity() {},delta() {} }
      try {
        await run(helper,{ ...config, run:undefined, recover:undefined, session:undefined, instructions:'Classify the chat message. Do not use tools.', args:{message} })
        if (superseded) return
        const value = JSON.parse(answer)
        if (Object.keys(value).length !== 2 || typeof value.continues !== 'boolean' || (value.continues ? value.title !== null : !value.title?.trim())) continue
        if (page && active(id)?.id !== page.id) body.page = page
        else body.page = value.continues && page ? page : pages(runtime).name(task,value.title ?? 'Chat',true)
        break
      } catch { if (superseded) return; runtime.log('chat.classification.failed',{ taskID:id }) }
    }
    if (!body.page) {
      db.prepare('INSERT INTO chat_meta(chat_id,last_turn_missed_signal) VALUES(?,1) ON CONFLICT(chat_id) DO UPDATE SET last_turn_missed_signal=1').run(id)
      runtime.retryPage = start
      return
    }
    fileTurn(runtime,id,body)
    runtime.finishClassification=runtime.retryPage=undefined
    runtime.streams.changed(id,true)
  }
  function start() {
    return runtime.classifying = decide().catch(()=>runtime.log('chat.filing.failed',{ taskID:id })).finally(()=>{ if (!superseded) runtime.classifying = undefined })
  }
  start()
}

module.exports.prepare = prepare
module.exports.settle = settle

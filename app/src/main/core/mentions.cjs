const fs=require('node:fs/promises')
const {join,basename,extname}=require('node:path')
const skills=require('./skills.cjs')
const mcp=require('./mcp.cjs')
const {uuid}=require('./errors.cjs')
const {record,requireTask}=require('./tasks.cjs')
const quote=s=>String.fromCharCode(96)+s+String.fromCharCode(96)
async function list(runtime,args) {
  const id=uuid(args.taskID)
  const chat=runtime.store.get('standalone_chats',id)
  const task=record(chat??requireTask(runtime.store,id))
  // A chat has no repositories of its own: it offers the global catalogs, like the Skills page without a task.
  const scope=chat?{...args,taskID:undefined}:args
  const {home,codex,repositories}=skills.roots(runtime,scope)
  const items=[],handles=new Set()
  function add(kind,key,title,detail,reference) {
    const name=title.replace(/[^\p{L}\p{N}_-]+/gu,'-').replace(/^-|-$/g,'')
    if (!name) return
    let handle=name
    for (let n=2;handles.has(handle);n++) handle=name+'-'+n
    handles.add(handle)
    items.push({kind,id:kind+':'+key,title,handle,detail:detail??'',reference})
  }
  const [library,servers]=await Promise.all([skills.catalog(runtime,scope),mcp.load(runtime,scope)])
  for (const s of skills.flatten(library)) if (s.enabled&&!s.issue&&s.folderPath)
    add('skill',s.id,s.name,s.description,'the skill '+quote(s.name)+' at '+quote(join(s.folderPath,'SKILL.md')))
  for (const s of mcp.flatten(servers.index)) if (s.enabled&&!s.issue)
    add('mcp',s.id,s.name,s.summary,'the MCP server '+quote(s.name))
  const agents=new Map()
  const labels={claude:'Claude Code subagent',codex:'Codex agent',opencode:'OpenCode agent'}
  for (const root of [...repositories.map(r=>r.rootPath),home]) {
    for (const provider of Object.keys(labels).sort((a,b)=>Number(b===task.conversationProvider)-Number(a===task.conversationProvider))) {
      const folder=root===home&&provider==='codex'?join(codex,'agents'):join(root,'.'+provider,'agents')
      for (const file of await skills.names(folder)) {
        if (extname(file)!==(provider==='codex'?'.toml':'.md')) continue
        const path=join(folder,file)
        if (!(await fs.lstat(path)).isFile()) continue
        const text=await fs.readFile(path,'utf8')
        const name=basename(file,extname(file))
        const detail=/^description\s*[:=]\s*["']?([^"'\n]+)/m.exec(text)?.[1]??''
        if (!agents.has(name)) agents.set(name,{detail,refs:[]})
        agents.get(name).refs.push('the '+labels[provider]+' '+quote(name)+' defined in '+quote(path))
      }
    }
  }
  for (const [name,{detail,refs}] of agents) add('agent',name,name,detail,refs.join(' and '))
  const paths=new Map(repositories.map(r=>[r.repositoryPath,r.rootPath]))
  const parent=runtime.settings.get().defaultParentFolder
  if (parent) for (const path of await require('./repositories.cjs').suggest(parent).catch(()=>[])) if(!paths.has(path)) paths.set(path,path)
  for (const [path,root] of paths) add('repository',path,basename(path),path,'the Git repository at '+quote(path)+(path===root?'':'; this task works on it in its worktree '+quote(root)))
  for (const t of runtime.store.db.prepare("SELECT id,title,statusRawValue FROM board_tasks WHERE id<>? AND statusRawValue<>'Done' ORDER BY createdAt DESC").all(id))
    add('task',t.id,t.title,t.statusRawValue,'the Playhouse board task '+JSON.stringify(t.title)+' (ID '+t.id+', status '+t.statusRawValue+'). Read it with '+quote('task get '+t.id)+'.')
  const byID=new Map(items.map(i=>[i.id,i]))
  const recentIDs=(runtime.settings.read(['recentMentions']).recentMentions??[]).filter(key=>byID.has(key))
  const q=args.query?.toLowerCase().trim()
  const suggestions=q?items.filter(i=>(i.handle+i.title+i.detail).toLowerCase().includes(q))
    .sort((a,b)=>Number(b.handle.toLowerCase().startsWith(q))-Number(a.handle.toLowerCase().startsWith(q))):
    recentIDs.length?recentIDs.map(key=>byID.get(key)):items
  return {items,recentIDs,suggestions}
}
async function expand(runtime,args) {
  const text=args.message
  const matches=[...text.matchAll(/(?:^|[^\p{L}\p{N}_@])@([\p{L}\p{N}_-]+)/gu)]
  if (!matches.length||text.includes('<playhouse-mentions>')) return {text}
  const {items,recentIDs}=await list(runtime,args)
  const handles=new Map(items.map(i=>[i.handle,i]))
  const found=[...new Set(matches.map(m=>handles.get(m[1])).filter(Boolean))]
  if (!found.length) return {text}
  const lines=found.map(i=>'- @'+i.handle+' ('+i.kind+'): '+i.reference)
  return {text:text.trimEnd()+'\n\n<playhouse-mentions>\n'+lines.join('\n')+'\n</playhouse-mentions>',
    remember:()=>runtime.settings.save({recentMentions:[...new Set([...found.map(i=>i.id),...recentIDs])].slice(0,10)})}
}
/** The text as the user typed it, without the block expand appended. */
const typed=text=>text.replace(/<playhouse-mentions>[\s\S]*?<\/playhouse-mentions>/,'').trim()
module.exports={list,expand,typed}

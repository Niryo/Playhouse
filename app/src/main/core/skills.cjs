const fs = require('node:fs/promises')
const {join,basename,dirname,resolve} = require('node:path')
const {homedir} = require('node:os')
const {createHash,randomUUID} = require('node:crypto')
const {record,requireTask} = require('./tasks.cjs')
const {fail,invalid,uuid} = require('./errors.cjs')
const fields = ['license','compatibility','allowed-tools']
const providers = ['claude','codex','opencode']
const digest = value=>createHash('sha256').update(value).digest('hex').slice(0,12)
// A missing folder, or a file where a folder was expected, lists nothing.
const names = async path=> (await fs.readdir(path).catch(e=>{if(e.code==='ENOENT'||e.code==='ENOTDIR') return []; throw e})).sort()
const exists = path=>fs.lstat(path).catch(e=>{if(e.code!=='ENOENT') throw e})
function roots(runtime,args) {
  const data = runtime.profile.request.dataDirectory
  const home = runtime.profile.test ? join(data,'skills-home') : homedir()
  const codex = runtime.profile.test ? join(data,'codex-home') : process.env.CODEX_HOME || join(home,'.codex')
  const task = args.taskID && record(requireTask(runtime.store,uuid(args.taskID)))
  // Pending worktrees point at the source checkout until allocation.
  const repositories = (task?.repositoryWorktrees ?? []).filter(tree=>!tree.isPending).map(({repositoryPath,worktreePath:rootPath})=>{
    const name = basename(repositoryPath)
    return {name,repositoryPath,rootPath,privateRoot:join(data,'private-skills',name+'-'+digest(repositoryPath))}
  })
  for (const rootPath of task?.contextFolders??[]) if (!repositories.some(r=>r.rootPath===rootPath))
    repositories.push({rootPath,name:basename(rootPath),repositoryPath:rootPath,privateRoot:join(data,'private-skills',basename(rootPath)+'-'+digest(rootPath))})
  return {data,home,codex,repositories}
}
async function guard(root,path) {
  const base = resolve(root)
  let current = resolve(path)
  if (!current.startsWith(base+'/')) invalid('Path outside selected root.')
  while (current!==base) {
    if ((await exists(current))?.isSymbolicLink()) invalid('Cannot write through a symbolic link.')
    current=dirname(current)
  }
  if ((await exists(base))?.isSymbolicLink()) invalid('Invalid root.')
}
function parse(text) {
  const match = /^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/.exec(text)
  if (!match) invalid('Missing skill frontmatter.')
  const lines = match[1].split(/\r?\n/)
  const manifest = {fields:{},preservedFrontmatter:[],body:text.slice(match[0].length).trim()}
  for (let i=0;i<lines.length;i++) {
    const line = lines[i]
    const key = /^([\w-]+):/.exec(line)?.[1]
    if (!['name','description',...fields].includes(key)) {manifest.preservedFrontmatter.push(line); continue}
    let value = line.slice(key.length+1).trim()
    const block = []
    while (/^\s+/.test(lines[i+1])) block.push(lines[++i].trim().replace(/^- /,''))
    if (block.length) value = block.join(key==='allowed-tools'?', ':' ')
    else if (value.startsWith('"')) {try {value=JSON.parse(value)} catch {invalid('Invalid quoted skill field.')}}
    else value=value.replace(/^'(.*)'$/,'$1')
    if (fields.includes(key)) manifest.fields[key]=value
    else manifest[key]=value
  }
  if (!manifest.name || !manifest.description?.trim()) invalid('The frontmatter needs a name and description.')
  return manifest
}
function encode(name,args,old={}) {
  const description=(args.description ?? old.description ?? '').trim()
  if (!description) invalid('A description is required.')
  const lines = ['---','name: '+name,'description: '+JSON.stringify(description)]
  for (const [key,value] of Object.entries({...old.fields,...args.fields})) {
    if (!fields.includes(key)) invalid('Unsupported skill field.')
    if (value.trim()) lines.push(key+': '+JSON.stringify(value))
  }
  return [...lines,...old.preservedFrontmatter??[],'---','',(args.body??old.body??'').trim(),''].join('\n')
}
async function catalog(runtime,args) {
  const {data,home,codex,repositories}=roots(runtime,args)
  const disabled=new Set(runtime.settings.read(['disabledSkills']).disabledSkills??[])
  const global=[],builtin=[],used=new Set()
  async function scan(list,scope,base,layout,repo,provider) {
    for (const name of await names(base)) {
      if (name.startsWith('.') || name==='synced') continue
      const folderPath=join(base,name),path=join(folderPath,'SKILL.md')
      const real=await fs.realpath(path).catch(()=>null)
      if (!real || runtime.profile.test && !real.startsWith(await fs.realpath(data)+'/')) continue
      const id=repo ? scope+':'+repo.repositoryPath+'#'+name : provider ? 'builtin:'+provider+':'+name : 'global:'+name
      const location={folderPath,path,layout,isSymlink:(await exists(folderPath))?.isSymbolicLink()}
      const prior=list.find(s=>s.id===id)
      if (prior) {
        prior.locations.push(location)
        prior.conflict=await fs.realpath(prior.locations[0].path)!==real
        if (prior.conflict) prior.issue='Different copies in .agents/skills and .claude/skills.'
        prior.availableOutsidePlayhouse=!prior.conflict
        continue
      }
      const skill={id,name,description:'',scope,folderPath,rootPath:repo?.rootPath,repositoryPath:repo?.repositoryPath,locations:[location],conflict:false,
        enabled:!disabled.has(id),editable:!provider,availableOutsidePlayhouse:false,providers:provider?[provider]:providers}
      if (layout==='codexLegacy' || scope==='private') {
        skill.providers=['claude','codex']
        skill.providerNote=scope==='private'?'Not on OpenCode. OpenCode reads only skills in the repository and your home folder.':"Not on OpenCode: it doesn't read Codex's skill folder."
      }
      if (scope==='repo'&&repo!==repositories[0]) {
        skill.providers=['claude','codex']
        skill.providerNote="Not on OpenCode: it reads skills only from the task's working folder."
      }
      if (!skill.enabled && skill.providers.includes('opencode')) skill.providerNote='OpenCode still uses it because it reads this skill directly.'
      try {skill.description=parse(await fs.readFile(path,'utf8')).description}
      catch(e) {skill.issue=e.message;skill.providers=[]}
      if (scope==='private' && list.some(s=>s.name===name)) {
        skill.shadowedBy=repo.name+"'s committed skills"
        skill.issue='The repository skill takes precedence.';skill.providers=[]
      }
      if (repo && used.has(name)) skill.invocationName=repo.name+':'+name
      list.push(skill)
      used.add(name)
    }
  }
  for (const repo of repositories) {
    repo.skills=[]
    for (const layout of ['agents','claude']) await scan(repo.skills,'repo',join(repo.rootPath,'.'+layout,'skills'),layout,repo)
    await scan(repo.skills,'private',join(repo.privateRoot,'.claude/skills'),'playhousePrivate',repo)
    delete repo.privateRoot
  }
  for (const layout of ['agents','claude']) await scan(global,'global',join(home,'.'+layout,'skills'),layout)
  await scan(global,'global',join(codex,'skills'),'codexLegacy')
  await scan(builtin,'builtin',join(codex,'skills/.system'),'codexSystem',null,'codex')
  const synced=join(home,'.claude/skills/synced')
  // claude.ai leaves an empty .bucket-<id> marker file beside each synced bucket folder.
  for (const bucket of await names(synced)) if (!bucket.startsWith('.')) await scan(builtin,'builtin',join(synced,bucket),'claudeSynced',null,'claude')
  for (const list of [global,builtin,...repositories.map(r=>r.skills)]) list.sort((a,b)=>a.name.localeCompare(b.name))
  return {repositories,global,builtin}
}
async function save(path,content) {
  const temp=path+'.'+randomUUID()
  await fs.writeFile(temp,content,{flag:'wx',mode:(await exists(path))?.mode??0o600})
  try {await fs.rename(temp,path)} finally {await fs.rm(temp,{force:true})}
}
const flatten=c=>[...c.repositories.flatMap(r=>r.skills),...c.global,...c.builtin]
async function dispatch(runtime,command,args,environment) {
  const {home,data,codex,repositories}=roots(runtime,args)
  const index=await catalog(runtime,args)
  if (command==='skills.bridge') return bridge(runtime,args,index)
  if (args.includeBundled && (command==='skills.list'||args.skillID?.startsWith('builtin:claude:'))) {
    const commands=await require('./models.cjs').discover(runtime,'claude',args,environment,index.repositories[0]?.rootPath,true)
    const disabled=runtime.settings.read(['disabledSkills']).disabledSkills??[]
    for (const {name,description,builtin} of commands??[]) if (builtin) {
      const id='builtin:claude:'+name
      index.builtin.push({id,name,description,scope:'builtin',locations:[{layout:'claudeBundled'}],providers:['claude'],enabled:!disabled.includes(id),editable:false})
    }
  }
  if (command==='skills.list') return index
  const all=flatten(index)
  function find(id) {
    const skill=all.find(s=>s.id===id)
    if(!skill) fail('not_found','Skill not found.')
    return skill
  }
  const selected=(args.skillIDs??(args.skillID?[args.skillID]:[])).map(find)
  const [skill]=selected
  if (command==='skills.fix') return repair(runtime,args,'skill',selected)
  if (command==='skills.get') {
    const content=await fs.readFile(skill.locations[0].path,'utf8')
    let manifest
    try {manifest=parse(content)} catch {}
    return {skill,content,manifest}
  }
  if (command==='skills.enable') {
    const disabled=new Set(runtime.settings.read(['disabledSkills']).disabledSkills??[])
    if (args.enabled) disabled.delete(skill.id)
    else disabled.add(skill.id)
    runtime.settings.save({disabledSkills:[...disabled]})
    return {...skill,enabled:args.enabled}
  }
  function rootFor(s) {
    return s.scope==='private'?data:s.scope==='global'?
      (s.locations[0].layout==='codexLegacy'?codex:home):repositories.find(r=>r.repositoryPath===s.repositoryPath).rootPath
  }
  for (const s of selected) {
    if (!s.editable || s.conflict) invalid('This skill cannot be edited.')
    for (const loc of s.locations) await guard(rootFor(s),loc.isSymlink?dirname(loc.folderPath):loc.path)
    if (!s.locations.some(loc=>!loc.isSymlink)) invalid('This skill is a link.')
  }
  const duplicate=()=>fail('already_exists','That skill name is taken.')
  const fresh=async id=>flatten(await catalog(runtime,args)).find(s=>s.id===id)
  if (command==='skills.create'||command==='skills.move') {
    const {scope}=args,name=skill?.name??args.name
    if (!['repo','private','global'].includes(scope) || !/^[a-z0-9]+(-[a-z0-9]+)*$/.test(name) || !name || name.length>64) invalid('Invalid skill scope or name.')
    const repo=repositories.find(r=>r.repositoryPath===args.root||r.rootPath===args.root)??(!args.root && repositories.length===1?repositories[0]:null)
    if (scope!=='global'&&!repo) invalid('Choose a repository.')
    const id=scope==='global'?'global:'+name:scope+':'+repo.repositoryPath+'#'+name
    if (skill?.id===id || skill && skill.locations.length!==1) invalid('Choose another location for an unlinked skill.')
    const content=skill?null:encode(name,args)
    if (all.some(s=>s!==skill && (s.id===id || scope==='private'&&s.scope!=='private'&&s.name===name))) duplicate()
    const base=scope==='global'?home:scope==='private'?repo.privateRoot:repo.rootPath
    const dest=join(base,scope==='private'?'.claude':'.agents','skills',name)
    await guard(scope==='private'?data:base,dest)
    if (await exists(dest)) duplicate()
    await fs.mkdir(dirname(dest),{recursive:true})
    if (scope==='private') await save(join(base,'repository'),repo.repositoryPath+'\n')
    if (skill) await fs.rename(skill.folderPath,dest)
    else {
      await fs.mkdir(dest)
      await fs.writeFile(join(dest,'SKILL.md'),content,{flag:'wx'})
    }
    return fresh(id)
  }
  if (command==='skills.delete') {
    for (const s of selected) for (const loc of s.locations) await fs.rm(loc.folderPath,{recursive:true})
    const ids=new Set(selected.map(s=>s.id))
    runtime.settings.save({disabledSkills:(runtime.settings.read(['disabledSkills']).disabledSkills??[]).filter(id=>!ids.has(id))})
    return {deleted:true}
  }
  const source=skill?.locations.find(l=>!l.isSymlink)
  if (command==='skills.update') {
    const content=args.content??encode(skill.name,args,parse(await fs.readFile(source.path,'utf8')))
    if (parse(content).name!==skill.name) invalid('A skill cannot be renamed.')
    await save(source.path,content)
  } else if (command==='skills.link') {
    if (skill.scope==='private'||source.layout==='codexLegacy') invalid('This skill cannot be linked.')
    const root=rootFor(skill),other=source.layout==='agents'?'.claude':'.agents'
    const target=join(root,other,'skills',skill.name)
    if (await exists(target)) fail('already_exists',target+' already exists.')
    await guard(root,target)
    await fs.mkdir(dirname(target),{recursive:true})
    await fs.symlink(skill.scope==='global'?source.folderPath:require('node:path').relative(dirname(target),source.folderPath),target)
  } else if (command==='skills.unlink') {
    const link=skill.locations.find(l=>l.isSymlink)
    if (!link) invalid('No outside link.')
    await fs.unlink(link.folderPath)
  } else invalid('Unknown skill operation.')
  return fresh(skill.id)
}
module.exports={dispatch,roots,catalog,flatten,names,guard,save,exists,digest}

async function bridge(runtime,args,index) {
  const data=runtime.profile.request.dataDirectory
  const base=join(data,'skill-bridge'),key=digest(uuid(args.taskID))
  const codexExtraRoots=[],codexLinks=[],claudeAddDirectories=[],invocations=[],disabledPaths=new Set()
  const disabled=new Set((runtime.settings.read(['disabledSkills']).disabledSkills??[]).filter(id=>id.startsWith('builtin:claude:')).map(id=>id.slice(15)))
  const groups=new Map()
  for (const skill of flatten(index)) {
    const {scope,locations,name,folderPath}=skill
    if (!skill.enabled) {
      if (scope!=='private') {
        if (skill.providers.includes('claude')) disabled.add(name)
        if (skill.providers.includes('codex')) disabledPaths.add(locations[0].path)
      }
      continue
    }
    if (skill.issue || scope==='builtin' || !skill.providers.length) continue
    if (args.message?.trim().split(/\s+/)[0]==='/'+(skill.invocationName??name))
      invocations.push({name,path:await fs.realpath(join(folderPath,'SKILL.md'))})
    for (const provider of ['claude','codex']) {
      if (scope!=='private' && locations.some(l=>provider==='claude'?l.layout==='claude':l.layout!=='claude')) continue
      const root=join(base,provider,key)
      const dir=scope!=='private'?root:provider==='claude'?join(root,basename(skill.repositoryPath)):root+'-'+digest(skill.repositoryPath)
      if (!groups.has(dir)) groups.set(dir,{provider,skills:new Map()})
      const target=groups.get(dir).skills
      if (!target.has(name)) target.set(name,skill)
    }
  }
  const active=new Set()
  for (const [dir,{provider,skills}] of groups) {
    const folder=provider==='claude'?join(dir,'.claude/skills'):dir
    await guard(data,folder)
    await fs.mkdir(folder,{recursive:true})
    if (provider==='claude') {
      claudeAddDirectories.push(dir)
      for (const name of await names(folder)) if (!skills.has(name) && (await exists(join(folder,name)))?.isSymbolicLink()) await fs.unlink(join(folder,name))
    }
    for (const [name,skill] of skills) {
      const link=join(folder,name),source=skill.folderPath
      const old=await exists(link)
      if (old?.isSymbolicLink() && await fs.readlink(link)!==source) await fs.unlink(link)
      if (!await exists(link)) await fs.symlink(source,link)
      if (provider==='codex') {
        codexLinks.push({name,link,source})
        active.add(await fs.realpath(join(link,'SKILL.md')))
      }
    }
  }
  for (const dir of await names(join(base,'codex'))) {
    const path=join(base,'codex',dir)
    await guard(data,path)
    if (!(await exists(path))?.isDirectory()) continue
    codexExtraRoots.push(path)
    for (const name of await names(path)) {
      const file=join(path,name,'SKILL.md')
      const target=await fs.realpath(file).catch(()=>null)
      if (target && !active.has(target)) disabledPaths.add(file)
    }
  }
  return {codexLinks,codexExtraRoots,claudeAddDirectories,claudeDisabledSkillNames:[...disabled].sort(),invocations,
    skillInputs:invocations.map(i=>({type:'skill',...i})),disabledPaths:[...disabledPaths]}
}
module.exports.configure=async function(runtime,task,args,config) {
  const input={taskID:task.id,message:args.message}
  config.skills=await require('./allocation.cjs').locked(runtime,'gallery',['skills'],async()=>bridge(runtime,input,await catalog(runtime,input)))
}

async function repair(runtime,args,kind,selected) {
  if (!selected.length || selected.some(s=>!s.editable || !s.issue)) invalid('Choose a problem to fix.')
  const source=record(requireTask(runtime.store,uuid(args.taskID)))
  const {repositories}=roots(runtime,args)
  const folders=new Set(),repos=new Set(),quote=value=>String.fromCharCode(96)+value+String.fromCharCode(96)
  const lines=selected.map(item=>{
    const repo=repositories.find(r=>r.repositoryPath===item.repositoryPath)
    if (repo) repos.add(repo.repositoryPath)
    const files=item.locations.map(location=>{
      const path=location.folderPath??location.path
      if (!repo) folders.add(dirname(path))
      return quote(repo?require('node:path').relative(repo.rootPath,path):path)
    })
    return quote(item.name)+(repo?' in '+repo.name:'')+': '+files.join(', ')+' — '+item.issue
  })
  const names=selected.map(s=>s.name).join(', ')
  const title='Fix '+(selected.length===1?kind+' '+names:kind==='skill'?'skills '+names:selected.length+' '+kind+'s')
  const prompt=[title,...lines,kind==='MCP server'?'Claude Code reads '+quote('mcpServers')+' and Codex reads [mcp_servers.<name>].':kind==='rule'?'Codex reads AGENTS.md and Claude reads CLAUDE.md.':'',
    repos.size?'Use the task worktrees for repository changes, then commit and push.':'',
    folders.size?'Global files are not tracked by Git: fix them directly in place.':''].filter(Boolean).join('\n')
  const task=await runtime.execute({command:'task.create',arguments:{title,prompt,provider:source.conversationProvider,
    roots:[...folders],repositories:[...repos].map(repositoryPath=>({repositoryPath}))}})
  return {task,prompt}
}
module.exports.repair=repair

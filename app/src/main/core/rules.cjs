const fs=require('node:fs/promises')
const {join,resolve,basename,dirname}=require('node:path')
const {roots,names,guard,save,exists,repair}=require('./skills.cjs')
const {invalid,fail}=require('./errors.cjs')
const order=['claude','codex','opencode']
const flatten=c=>[...c.global,...c.repositories.flatMap(r=>r.rules),...c.managed]
function parse(content) {
  const paths=[]
  let body=content.trim()
  if (/^---\r?\n/.test(body)) {
    const block=/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/.exec(body)
    if (!block) invalid('Unclosed frontmatter.')
    for (const [,value] of block[1].matchAll(/^\s*-\s*(.+)$/gm)) paths.push(value.trim().replace(/^["']|["']$/g,''))
    body=body.slice(block[0].length).trim()
  }
  if (!body) invalid('A rule needs text.')
  return {paths,summary:body.split('\n')[0].replace(/^#+\s*/,'').trim()}
}
const imports=text=>[...text.matchAll(/^@([^\s]+)\s*$/gm)]
function imported(home,path,name) {
  return name.startsWith('~/')?resolve(home,name.slice(2)):resolve(dirname(path),name)
}
async function catalog(runtime,args) {
  const {repositories,home,codex,data}=roots(runtime,args)
  const global=[],managed=[],disabled=new Set(runtime.settings.read(['disabledRules']).disabledRules??[])
  const realData=runtime.profile.test?await fs.realpath(data):null
  async function scan(list,scope,repo,files,topicDir) {
    const seen=new Map()
    async function topics(dir,prefix) {
      for (const item of await names(dir)) {
        const path=join(dir,item),name=prefix+'/'+item
        if ((await exists(path))?.isDirectory()) await topics(path,name)
        else if (item.endsWith('.md')) files.push([name,path,'claude',['claude']])
      }
    }
    if (topicDir) await topics(topicDir,repo?'.claude/rules':'claude/rules')
    for (const [key,filePath,layout,native] of files) {
      const stat=await fs.stat(filePath).catch(()=>null)
      if (!stat?.isFile()) continue
      const real=await fs.realpath(filePath)
      if (realData && !real.startsWith(realData+'/')) continue
      const location={layout,path:filePath,filePath,isSymlink:(await fs.lstat(filePath)).isSymbolicLink()}
      const prior=seen.get(real)
      if (prior) {
        prior.locations.push(location)
        if (!location.isSymlink && prior.locations[0].isSymlink) {
          prior.filePath=filePath
          prior.name=repo?key:filePath
          prior.id=repo?'repo:'+repo.repositoryPath+'#'+key:scope+':'+key
        }
        prior.nativeProviders=order.filter(p=>prior.nativeProviders.includes(p)||native.includes(p))
        continue
      }
      const id=repo?'repo:'+repo.repositoryPath+'#'+key:scope+':'+key
      const name=repo?key:scope!=='managed'&&filePath.startsWith(home+'/')?'~'+filePath.slice(home.length):filePath
      const rule={id,name,summary:'',filePath,scope,locations:[location],enabled:!disabled.has(id),editable:scope!=='managed',
        repositoryPath:repo?.repositoryPath,nativeProviders:[...native],paths:[]}
      try {
        const text=await fs.readFile(real,'utf8')
        Object.assign(rule,parse(text))
        for (const [,ref] of imports(text)) if (!await exists(imported(home,filePath,ref))) rule.issue='Missing import @'+ref
      } catch(e) {rule.issue=e.message}
      list.push(rule)
      seen.set(real,rule)
    }
    for (const r of list) {
      const native=r.nativeProviders
      const extra=repo && repo!==repositories[0]
      const allowed=scope==='managed'?['claude']:r.name==='AGENTS.override.md'?['codex']:
        r.name==='AGENTS.md'&&list.some(s=>s.name==='AGENTS.override.md')?['claude']:order
      r.nativeProviders=extra&&r.locations.length===1?[]:native.filter(p=>allowed.includes(p))
      r.alwaysOnFor=r.nativeProviders.filter(p=>p!=='claude'||scope==='managed')
      r.sharedWith=r.enabled?allowed.filter(p=>p!=='opencode'&&!r.nativeProviders.includes(p)):[]
      r.providers=r.enabled?order.filter(p=>r.nativeProviders.includes(p)||r.sharedWith.includes(p)):r.alwaysOnFor
      r.availableOutsidePlayhouse=['claude','codex'].every(p=>native.includes(p))
      r.linkable=!r.availableOutsidePlayhouse && (r.id==='global:agents/AGENTS.md'||r.name==='CLAUDE.md'&&!list.some(s=>s.name==='AGENTS.md'))
    }
  }
  for (const repo of repositories) {
    delete repo.privateRoot
    const dir=repo.rootPath
    const claude=await exists(join(dir,'CLAUDE.md'))
    const agents=await exists(join(dir,'AGENTS.md'))
    const files=[['AGENTS.md','agents',claude?['codex','opencode']:order],['AGENTS.override.md','codex',['codex']],
      ['CLAUDE.md','claude',agents?['claude']:['claude','opencode']],['.claude/CLAUDE.md','claude',['claude']],['CLAUDE.local.md','claudeLocal',['claude']]]
    repo.rules=[]
    await scan(repo.rules,'repo',repo,files.map(([name,...rest])=>[name,join(dir,name),...rest]),join(dir,'.claude/rules'))
  }
  await scan(global,'global',null,[['agents/AGENTS.md',join(home,'.agents/AGENTS.md'),'agents',[]],
    ['codex/AGENTS.md',join(codex,'AGENTS.md'),'codex',['codex']],['claude/CLAUDE.md',join(home,'.claude/CLAUDE.md'),'claude',await exists(join(home,'.config/opencode/AGENTS.md'))?['claude']:['claude','opencode']]],join(home,'.claude/rules'))
  const managedRoot=runtime.profile.test?join(home,'managed/ClaudeCode'):'/Library/Application Support/ClaudeCode'
  await scan(managed,'managed',null,[['claude/CLAUDE.md',join(managedRoot,'CLAUDE.md'),'claude',['claude']]])
  return {repositories,global,managed}
}

function bridge(index) {
  const all=flatten(index)
  const alongside=index.repositories[0]?.rules.find(r=>r.name==='AGENTS.md'&&r.sharedWith.includes('claude')&&r.nativeProviders.includes('codex'))
  return {claudeShared:all.filter(r=>r!==alongside && r.sharedWith.includes('claude')),
    codexShared:all.filter(r=>r.sharedWith.includes('codex')),claudeReadsAgentsAlongsideClaude:!!alongside,
    claudeMdExcludes:all.filter(r=>!r.enabled&&r.nativeProviders.includes('claude')).map(r=>r.filePath)}
}

async function configure(runtime,task,config) {
  const provider=task.conversationProvider
  if (!['claude','codex'].includes(provider)) return
  const args={taskID:task.id}
  const index=await catalog(runtime,args)
  const settings=bridge(index)
  const all=flatten(index),{home}=roots(runtime,args)
  const lines=[],quote=String.fromCharCode(96)
  const seen=new Set()
  if (provider==='claude') config.rules=settings
  async function expand(path,base,depth=0) {
    const real=await fs.realpath(path).catch(()=>null)
    const root=await fs.realpath(base).catch(()=>null)
    if (!real || !root || !real.startsWith(root+'/') || depth>5 || seen.has(real)) return ''
    seen.add(real)
    let text=await fs.readFile(real,'utf8')
    for (const [line,ref] of imports(text)) {
      const target=imported(home,path,ref)
      const known=all.find(r=>r.filePath===target)
      text=text.replace(line,()=>known?'':line)
      if (!known) {
        const value=await expand(target,base,depth+1)
        text=text.replace(line,()=>value)
      }
    }
    return text.trim()
  }
  for (const rule of settings[provider+'Shared']) {
    const repo=index.repositories.find(r=>r.repositoryPath===rule.repositoryPath)
    if (rule.paths.length) lines.push(rule.paths.map(p=>quote+p+quote).join(', ')+' in '+(repo?.name??'global')+': '+rule.filePath)
    else {
      const text=await expand(rule.filePath,repo?.rootPath??(rule.filePath.startsWith(home+'/')?home:dirname(rule.filePath)))
      if (text) lines.push(text)
    }
  }
  if (lines.length) config.instructions+='\n\n# Rules Playhouse shares with you\n\n'+lines.join('\n\n')
}

async function dispatch(runtime,command,args) {
  const index=await catalog(runtime,args)
  if (command==='rules.list') return index
  if (command==='rules.bridge') return bridge(index)
  const {home,codex,repositories}=roots(runtime,args)
  const all=flatten(index)
  const selected=(args.ruleIDs??(args.ruleID?[args.ruleID]:[])).map(id=>all.find(r=>r.id===id)??fail('not_found','Rule not found.'))
  const [rule]=selected
  if (command==='rules.get') return {rule,content:await fs.readFile(rule.filePath,'utf8')}
  if (command==='rules.fix') return repair(runtime,args,'rule',selected)
  const fresh=async path=>flatten(await catalog(runtime,args)).find(r=>r.filePath===path)
  const check=async path=>{
    const base=[home,codex,...repositories.map(r=>r.rootPath)].find(r=>path===r||path.startsWith(r+'/'))
    if (!base) invalid('Unknown rule location.')
    await guard(base,path===base?join(path,'.check'):path)
  }
  function duplicate(){fail('already_exists','A rule already exists here.')}
  for (const r of selected) {
    if (!r.editable) invalid('This rule is read-only.')
    for (const l of r.locations) await check(l.isSymlink?dirname(l.path):l.path)
  }
  if (command==='rules.enable') {
    const disabled=new Set(runtime.settings.read(['disabledRules']).disabledRules??[])
    if (args.enabled) disabled.delete(rule.id)
    else disabled.add(rule.id)
    runtime.settings.save({disabledRules:[...disabled]})
  } else if (command==='rules.create') {
    const {scope,name,body,paths=[]}=args
    const root=scope==='global'?home:scope==='repo'&&repositories.find(r=>r.rootPath===args.root||r.repositoryPath===args.root)?.rootPath
    if (!root || !body?.trim() || (name?!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(name):paths.length)) invalid('Invalid rule name, scope or body.')
    const path=join(root,name?'.claude/rules/'+name+'.md':scope==='global'?'.agents/AGENTS.md':'AGENTS.md')
    const content=(paths.length?'---\npaths:\n'+paths.map(p=>'  - '+JSON.stringify(p)).join('\n')+'\n---\n\n':'')+body.trim()+'\n'
    parse(content)
    await check(path)
    if (await exists(path)) duplicate()
    await fs.mkdir(dirname(path),{recursive:true})
    await fs.writeFile(path,content,{flag:'wx'})
    return fresh(path)
  } else if (command==='rules.update') {
    parse(args.content??'')
    await check(rule.filePath)
    await save(rule.filePath,args.content)
  } else if (command==='rules.delete') {
    for (const r of selected) for (const l of r.locations) await fs.unlink(l.path)
    return {deleted:true}
  } else if (command==='rules.link') {
    if (!rule.linkable) invalid('This rule has no outside link.')
    const repo=rule.scope==='repo'
    const paths=repo?[join(dirname(rule.filePath),'AGENTS.md')]:[join(home,'.claude/CLAUDE.md'),join(codex,'AGENTS.md')]
    for (const path of paths) {
      if (await exists(path)) duplicate()
      await check(path)
    }
    for (const path of paths) {
      await fs.mkdir(dirname(path),{recursive:true})
      await fs.symlink(repo?basename(rule.filePath):rule.filePath,path)
    }
  } else if (command==='rules.unlink') {
    const links=rule.locations.filter(l=>l.isSymlink)
    if (!links.length) invalid('No rule links.')
    for (const l of links) await fs.unlink(l.path)
  } else invalid('Unknown rule operation.')
  return fresh(rule.filePath)
}
module.exports={catalog,dispatch,configure}

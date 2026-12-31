const fs=require('node:fs/promises')
const {join,dirname}=require('node:path')
// TOML dictionaries have null prototypes. Compare their data, including nested tables.
const isDeepStrictEqual=(a,b)=>require('node:util').isDeepStrictEqual(structuredClone(a),structuredClone(b))
const {roots,guard,save,exists,repair}=require('./skills.cjs')
const {invalid,fail}=require('./errors.cjs')
const toml=require('./toml.cjs')
const providers=['claude','codex']
const flatten=index=>[...index.repositories.flatMap(r=>r.servers),...index.global,...index.managed]
const variable=name=>'$'+'{'+name+'}'
function normalize(raw) {
  const {command,url,args=[]}=raw
  const transport=raw.transport??raw.type??(url?'http':'stdio')
  if (transport==='stdio') {
    const env={...raw.env}
    for (const name of raw.env_vars??[]) env[name]=variable(name)
    return {transport,command,args,env}
  }
  const headers={...raw.headers,...raw.http_headers}
  if (raw.bearer_token_env_var) headers.Authorization='Bearer '+variable(raw.bearer_token_env_var)
  for (const [name,key] of Object.entries(raw.env_http_headers??{})) headers[name]=variable(key)
  return {transport,url,headers}
}
function convert(provider,config,previous={}) {
  const out={...previous}
  for (const key of ['type','command','args','env','env_vars','url','headers','http_headers','env_http_headers','bearer_token_env_var']) delete out[key]
  const {transport,command,url,args,env,headers}=config
  if (provider==='claude') {
    out.type=transport
    if (command) Object.assign(out,{command,args,env})
    else {
      out.url=url
      if (Object.keys(headers).length) out.headers=headers
    }
  } else if (command) {
    out.command=command
    if (args.length) out.args=args
    for (const [key,value] of Object.entries(env)) {
      if (value===variable(key)) (out.env_vars??=[]).push(key)
      else (out.env??=Object.create(null))[key]=value
    }
  } else {
    out.url=url
    for (const [key,value] of Object.entries(headers)) {
      const bearer=/^Bearer \$\{(\w+)\}$/.exec(value)
      const reference=/^\$\{(\w+)\}$/.exec(value)
      if (bearer && key.toLowerCase()==='authorization') out.bearer_token_env_var=bearer[1]
      else if (reference) (out.env_http_headers??=Object.create(null))[key]=reference[1]
      else (out.http_headers??=Object.create(null))[key]=value
    }
  }
  return out
}
function validate(name,config) {
  if (!/^[a-zA-Z0-9_-]+$/.test(name)) invalid('Invalid server name.')
  if (config.transport==='stdio') {
    if (!config.command?.trim() || !Array.isArray(config.args) || config.args.some(arg=>typeof arg!=='string')) invalid('Provide a command and arguments.')
    for (const [key,value] of Object.entries(config.env)) {
      if (typeof value!=='string'||value.includes('$'+'{') && value!==variable(key)) invalid('Use a matching environment variable.')
    }
  } else if (config.transport!=='http'||!URL.canParse(config.url)||!/^https?:\/\//i.test(config.url)) invalid('Provide an HTTP endpoint.')
}
function files(runtime,args) {
  const {home,codex,repositories}=roots(runtime,args)
  const managed=runtime.profile.test?join(home,'managed/ClaudeCode'):'/Library/Application Support/ClaudeCode'
  return {repositories,global:[],managed:[],problems:[],documents:[
    ...repositories.flatMap(repo=>[
      [repo.rootPath,'.mcp.json','projectJSON','claude',repo],
      [repo.rootPath,'.codex/config.toml','codexProject','codex',repo]]),
    [home,'.claude.json','claudeUser','claude'],[codex,'config.toml','codexGlobal','codex'],
    [managed,'managed-mcp.json','managed','claude']
  ]}
}
function section(text,name) {
  const headers=[...text.matchAll(/^\s*\[([^\n\]]+)\][ \t]*(?:#.*)?$/gm)]
  const index=headers.findIndex(h=>['mcp_servers.'+name,'mcp_servers.'+JSON.stringify(name)].includes(h[1]))
  if (index<0) return null
  let end=index+1
  while (headers[end]?.[1].startsWith(headers[index][1]+'.')) end++
  return [headers[index].index,headers[end]?.index??text.length]
}
async function load(runtime,args) {
  const {documents,...index}=files(runtime,args)
  const configs=new Map(),sources=new Map()
  const disabled=new Set(runtime.settings.read(['disabledMCPServers']).disabledMCPServers??[])
  for (const repo of index.repositories) {
    delete repo.privateRoot
    repo.servers=[]
  }
  for (const [base,file,layout,provider,repo] of documents) {
    const path=join(base,file),codex=provider==='codex'
    const scope=repo?'repo':layout==='managed'?'managed':'global'
    const list=repo?.servers??index[scope]
    try {
      await guard(base,path)
      const text=await fs.readFile(path,'utf8').catch(e=>{if (e.code==='ENOENT') return null;throw e})
      const parsed=text===null?{}:codex?toml.parse(text):JSON.parse(text)
      const entries=(codex?parsed.mcp_servers:parsed.mcpServers)??{}
      sources.set(path,{base,path,text,parsed,entries,provider,scope,repo})
      for (const [name,raw] of Object.entries(entries)) {
        const id=repo?'repo:'+repo.repositoryPath+'#'+name:scope+':'+name
        const config=normalize(raw)
        const {transport,command,args:argv,env,headers,url}=config
        const editable=scope!=='managed'&&(!codex||!!section(text,name))
        const location={layout,path,filePath:path,editable,provider}
        let server=list.find(s=>s.name===name)
        if (!server) {
          server={id,name,scope,repositoryPath:repo?.repositoryPath,enabled:!disabled.has(id),editable,locations:[],transport,
            summary:command?[command,...argv].join(' '):url,envNames:Object.keys(env??{}).sort(),headerNames:Object.keys(headers??{}).sort(),
            conflict:false,nativeProviders:[]}
          list.push(server)
          configs.set(id,config)
        } else if (!isDeepStrictEqual(configs.get(id),config)) {
          server.conflict=true
          server.issue='These files define this server differently.'
        }
        server.editable&&=editable
        server.locations.push(location)
        if (!server.nativeProviders.includes(provider)) server.nativeProviders.push(provider)
        // Codex always loads its global config, but may not trust repository TOML.
        // Claude auto-loads .mcp.json only from the working repository.
        const inLaunch = repo ? (repo===index.repositories[0] ? ['claude'] : []) : providers
        server.alwaysOnFor=scope==='repo'?[]:server.nativeProviders.filter(p=>p==='claude')
        let allowed=providers
        if (raw.enabled===false) {allowed=[];server.limitation='Codex sets enabled = false.'}
        else if (raw.cwd) {allowed=['codex'];server.limitation='Claude cannot set a working folder.'}
        else if (transport==='sse') {allowed=['claude'];server.limitation='Codex cannot use SSE.'}
        else if (scope==='managed') allowed=['claude']
        server.providers=server.enabled?allowed:server.alwaysOnFor
        server.sharedWith=server.enabled ? server.providers.filter(p=>!server.nativeProviders.includes(p)||!inLaunch.includes(p)) : []
        server.availableOutsidePlayhouse=server.locations.length===2&&!server.conflict
        server.linkable=editable&&allowed.length===2&&server.locations.length===1
      }
    } catch { index.problems.push({path,message:'Cannot read server configuration.'}) }
  }
  for (const list of [index.global,index.managed,...index.repositories.map(r=>r.servers)]) list.sort((a,b)=>a.name.localeCompare(b.name))
  return {index,configs,sources}
}

function render(source,name,config) {
  const {provider,parsed,entries}=source
  const previous=Object.hasOwn(entries,name)?entries[name]:undefined
  if (config) Object.defineProperty(entries,name,{value:convert(provider,config,previous),enumerable:true,configurable:true,writable:true})
  else delete entries[name]
  if (provider==='claude') return JSON.stringify({...parsed,mcpServers:entries},null,2)+'\n'
  let text=source.output??source.text??''
  const range=section(text,name)
  const block=config?toml.stringify({mcp_servers:{[name]:entries[name]}})
    .replace(/^\[mcp_servers\]\s*/,'')
    .replace(/^(args|env_vars) = \[ (.*) \]$/gm, '$1 = [$2]'):''
  text=range?text.slice(0,range[0])+'\n'+block+'\n'+text.slice(range[1]):text+'\n'+block+'\n'
  const check=toml.parse(text)
  if (!isDeepStrictEqual(check.mcp_servers??{},entries)) invalid('This TOML layout cannot be edited safely.')
  return text
}
async function write(sources) {
  const changed=[]
  try {
    for (const source of sources.values()) if (source.output!=null) {
      const {base,path,output,text}=source
      await guard(base,path)
      await fs.mkdir(dirname(path),{recursive:true})
      if (text===null) await fs.writeFile(path,output,{flag:'wx',mode:0o600})
      else {
        if (await fs.readFile(path,'utf8')!==text) invalid('Configuration changed. Reload before editing.')
        await save(path,output)
      }
      changed.push(source)
    }
  } catch(e) {
    for (const {path,text,output} of changed.reverse()) {
      if (await fs.readFile(path,'utf8')===output) {
        if (text===null) await fs.unlink(path)
        else await save(path,text)
      }
    }
    throw e
  }
}
function bridge(index) {
  const all=flatten(index).filter(s=>!s.conflict)
  return {claudeShared:all.filter(s=>s.sharedWith.includes('claude')),codexShared:all.filter(s=>s.sharedWith.includes('codex')),
    codexDisabled:all.filter(s=>!s.enabled&&s.nativeProviders.includes('codex')&&(!s.repositoryPath||s.repositoryPath===index.repositories[0]?.repositoryPath)).map(s=>s.name)}
}
async function configure(runtime,task,config) {
  const provider=task.conversationProvider
  if (!providers.includes(provider)) return
  const {index,configs}=await load(runtime,{taskID:task.id})
  const report=bridge(index)
  const servers=Object.create(null)
  for (const server of report[provider+'Shared']) servers[server.name]??=convert(provider,configs.get(server.id))
  if (provider==='codex') {
    for (const server of flatten(index)) if (report.codexDisabled.includes(server.name)) servers[server.name]={...convert(provider,configs.get(server.id)),enabled:false}
  } else {
    const project=index.repositories[0]?.servers.filter(s=>s.nativeProviders.includes('claude'))??[]
    const settings={}
    for (const s of project) (settings[s.enabled?'enabledMcpjsonServers':'disabledMcpjsonServers']??=[]).push(s.name)
    config.mcpSettings=settings
  }
  if (Object.keys(servers).length) config.mcp=servers
}
async function dispatch(runtime,command,args,environment) {
  const {index,configs,sources}=await load(runtime,args)
  if (command==='mcp.list') return index
  if (command==='mcp.bridge') return bridge(index)
  const all=flatten(index)
  const selected=(args.serverIDs??(args.serverID?[args.serverID]:[])).map(id=>all.find(s=>s.id===id)??fail('not_found','Server not found.'))
  const [server]=selected
  if (command==='mcp.get') return {server,config:configs.get(server.id)}
  if (command==='mcp.fix') return repair(runtime,args,'MCP server',selected)
  if (selected.some(s=>!s.editable)) invalid('Managed and inline servers are read-only.')
  const fresh=async id=>flatten((await load(runtime,args)).index).find(s=>s.id===id)
  if (command==='mcp.enable') {
    const disabled=new Set(runtime.settings.read(['disabledMCPServers']).disabledMCPServers??[])
    if (args.enabled) disabled.delete(server.id)
    else disabled.add(server.id)
    runtime.settings.save({disabledMCPServers:[...disabled]})
    return fresh(server.id)
  }
  if (command==='mcp.delete') {
    for (const s of selected) for (const loc of s.locations) {
      const source=sources.get(loc.path)
      source.output=render(source,s.name,null)
    }
    await write(sources)
    return {deleted:true}
  }
  const scope=server?.scope??args.scope,name=server?.name??args.name
  const repo=scope==='repo'?index.repositories.find(r=>server ? r.repositoryPath===server.repositoryPath :
    r.rootPath===args.root||r.repositoryPath===args.root):undefined
  if (!['repo','global'].includes(scope)||scope==='repo'&&!repo) invalid('Choose a valid scope.')
  const id=scope==='repo'?'repo:'+repo.repositoryPath+'#'+name:'global:'+name
  if (command==='mcp.create'&&configs.has(id)) fail('already_exists','Server already exists.')
  if (command==='mcp.link'&&!server.linkable) invalid('Cannot link this server.')
  const config=command==='mcp.link'?configs.get(id):normalize(args.config??{})
  validate(name,config)
  const targets=command==='mcp.create'?(repo?['claude']:providers):command==='mcp.link'?
    providers.filter(p=>!server.locations.some(l=>l.provider===p)):server.locations.map(l=>l.provider)
  for (const provider of targets) {
    const source=[...sources.values()].find(s=>s.provider===provider&&s.scope===scope&&s.repo===repo)
    if (!source) invalid('Cannot edit an unreadable configuration.')
    source.output=render(source,name,config)
  }
  await write(sources)
  return fresh(id)
}
module.exports={dispatch,configure,load,flatten}

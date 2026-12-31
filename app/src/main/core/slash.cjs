const titles=require('./placements.json')
const {randomUUID}=require('node:crypto')
const {invalid,fail,uuid}=require('./errors.cjs')
const {record,requireTask}=require('./tasks.cjs')
const pending=new Map()
function ask(args,event,signal,question) {
  if(!args.interactive) return !!args.confirm
  return new Promise(resolve=>{
    const questionID=randomUUID()
    const cancel=()=>finish(false)
    const timer=setTimeout(cancel,55000)
    function finish(value) {
      clearTimeout(timer)
      signal?.removeEventListener('abort',cancel)
      pending.delete(questionID)
      resolve(value===true)
    }
    pending.set(questionID,finish)
    signal?.addEventListener('abort',cancel,{once:true})
    event('slash_confirm',{questionID,question})
  })
}
function answer(args) {
  const finish=pending.get(args.questionID)
  if(!finish) fail('not_found','No such question.')
  finish(args.answer)
  return {}
}
async function dispatch(runtime,command,args,environment,event,signal) {
  const taskID=uuid(args.taskID)
  const task=record(requireTask(runtime.store,taskID))
  const provider=task.conversationProvider
  const {plugins}=await runtime.plugins.dispatch('plugin.list',{})
  const hostCalls=[],entries=[]
  const confirm=q=>ask(args,event,signal,q)
  const run=command==='slash.run'
  const query=(run?args.command:args.query??'').replace(/^\//,'').toLowerCase()
  const [name,...rest]=query.split(/\s+/)
  const filter=rest.join(' ').trim()
  const request={draft:args.draft??'',filter,complete:!!args.complete||!!args.button}
  for(const plugin of plugins) {
    if(!plugin.valid||!plugin.enabled||!plugin.commands?.length) continue
    let availability={},error
    if(plugin.builtIn) {
      if(provider==='opencode') availability.goal={enabled:false,reason:"Goal mode isn't supported by OpenCode"}
    } else {
      try { availability=await runtime.plugins.command(plugin,task,{name,phase:'available',request},[],confirm) }
      catch(e) {error=e.message}
    }
    for(const c of plugin.commands) {
      const status=availability[c.name]
      entries.push({...c,list:!!c.list,pluginID:plugin.id,icon:c.icon??plugin.icon,
        enabled:!error&&status?.enabled!==false,disabledReason:error??status?.reason})
    }
  }
  const entry=entries.find(c=>c.name===name)
  if(!run&&!entry?.list) return {commands:entries.filter(c=>c.name.startsWith(query))}
  if(!entry) fail('not_found','Unknown slash command.')
  if(!entry.enabled) fail('unavailable',entry.disabledReason??'Command disabled.')
  const plugin=plugins.find(p=>p.id===entry.pluginID)
  const invoke=phase=>plugin.builtIn?builtin(phase):runtime.plugins.command(plugin,task,{name,phase,request},hostCalls,confirm)
  if(run&&(entry.list!==!!args.item||args.button&&!args.item)) invalid('Invalid command item.')
  if(entry.list) {
    const list=await invoke('list')
    if(!Array.isArray(list.items)) fail('script_error','Missing command items.')
    if(!run) {
      list.items=list.items.filter(i=>[i.title,i.detail,...(i.keywords??[])].join(' ').toLowerCase().includes(filter))
      return {command:name,commandIcon:entry.icon,commands:[],filter,list}
    }
    request.item=list.items.find(i=>i.id===args.item)
    if(!request.item) fail('not_found','Unknown command item.')
    if(args.button) {
      const button=request.item.buttons?.find(b=>b.id===args.button)
      if(!button) fail('not_found','Unknown button.')
      if(button.disabled) fail('unavailable','Button disabled.')
      request.button=args.button
    }
  }
  const outcome=await invoke(args.button?'press':args.item?'choose':'run')
  return {outcome,hostCalls}

  function bridge(command,values) {
    hostCalls.push({kind:'bridge',name:command,arguments:values})
    const extra=Object.fromEntries(Object.entries(args).filter(([k])=>k.startsWith('__')))
    return runtime.dispatch({command,arguments:{...extra,...values},environment},event,signal)
  }
  function ui(name,values) {
    hostCalls.push({kind:'ui',name,arguments:values})
    if(name==='confirm') return confirm(values)
  }
  async function builtin(phase) {
    if(phase==='list') return menu()
    const {button,item}=request,data=item?.data
    if(phase==='run') ui('composer.setMode',{mode:name})
    else if(name==='login') {
      const login=await bridge('usage.login',{provider:data.provider})
      if(login.loginURL) ui('openURL',{url:login.loginURL})
    } else if(name==='plugin') {
      if(item.id==='create-plugin') await bridge('plugin.mode',{enabled:true})
      else if(button==='delete') {
        if(await ui('confirm',{title:'Delete the plugin '+item.title+'?',message:'Its folder is removed.',confirm:'Delete',destructive:true}))
          await bridge('plugin.delete',{pluginID:data.pluginID})
      } else ui('editPlugin',{pluginID:data.pluginID})
    } else if(!button) return {text:'@'+data.handle+' '}
    else if(name==='skill') ui('openSkills',{skillID:data.skillID})
    else if(button==='gear') ui('openSkills',{mcpServerID:data.serverID})
    else ui('openSkills',{signIn:{name:data.name,provider:button.slice(7)}})
    return {}
  }
  async function menu() {
    const gear={id:'gear',label:'Settings',icon:'gearshape'}
    const agents={claude:'Claude',codex:'Codex',opencode:'OpenCode'}
    if(name==='login') return {title:'Sign in',items:[provider,...Object.keys(agents).filter(p=>p!==provider)].map(p=>({
      id:'login-'+p,title:'Sign in to '+agents[p],detail:p===provider?"This task's agent":'',data:{provider:p},icon:'person.crop.circle'
    }))}
    if(name==='plugin') return {title:'Plugins',items:[
      {id:'create-plugin',title:'Create Plugin',icon:'plus'},
      ...plugins.filter(p=>!p.builtIn).map(p=>({id:'plugin-'+p.id,title:p.name,icon:p.icon,data:{pluginID:p.id},
        detail:(p.presentation==='headless'?'Headless (slash commands only)':titles[p.placement]??p.placement??p.id)+(p.enabled?'':' (Disabled)'),buttons:[{id:'edit',label:'Edit',icon:'pencil'},
          {id:'delete',label:'Delete',icon:'trash',destructive:true},{...gear,disabled:true}]}))
    ]}
    const mcp=name==='mcp'
    const mentions=await bridge('mentions.list',{taskID})
    const status=mcp&&request.complete?await bridge('mcp.status',{taskID}):null
    const items=mentions.items.filter(i=>i.kind===name).map(i=>{
      const id=i.id.slice(name.length+1)
      const buttons=[]
      for(const [agent,text] of Object.entries(agents)) {
        if(status?.[agent]?.some(s=>s.name===i.title&&s.needsSignIn))
          buttons.push({id:'signin-'+agent,text,label:'Sign in to '+text,icon:'person.crop.circle'})
      }
      buttons.push({...gear,disabled:!mcp&&id.startsWith('builtin:')})
      return {id:name+'-'+i.handle,title:'@'+i.handle,detail:i.detail,buttons,icon:entry.icon,
        data:{handle:i.handle,name:i.title,...(mcp?{serverID:id}:{skillID:id})}}
    })
    return {title:mcp?'MCP servers':'Skills',items,empty:mcp?'No MCP servers':'No skills',
      pending:mcp&&!status?'Checking sign-in…':undefined,noMatch:'No matches'}
  }
}
module.exports={dispatch,answer}

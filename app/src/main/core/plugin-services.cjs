const {invalid,fail}=require('./errors.cjs')
const events=new Set(['app.launched','app.focus','task.statusChanged','plugin.timer','plugin.stateChanged','agent.finished','task.pullRequestMerged'])
function validate(plugin,errors) {
  if(plugin.events!=null&&!Array.isArray(plugin.events)) invalid('Invalid events.')
  if(plugin.mcpTools!=null&&!Array.isArray(plugin.mcpTools)) invalid('Invalid mcpTools.')
  for(const [index,name] of (plugin.events??[]).entries()) {
    if(!events.has(name)) errors.push('Unknown event "'+name+'".')
    if(plugin.events.indexOf(name)!==index) errors.push(name+' is listed twice.')
  }
  for(const tool of plugin.mcpTools??[]) if(!/^mcp__[\w.-]+?__[\w.-]+$/.test(tool)) errors.push('Invalid "'+tool+'" in "mcpTools".')
}
async function report(plugins,args,source,run) {
  const result={events:[],errors:[],state:{},stateWritten:[],hostCalls:[]}
  for(const raw of args.events) {
    const [name,...parts]=raw.split(':')
    if(!events.has(name)) invalid('Unknown service event.')
    let payload={}
    try {if(parts.length) payload=JSON.parse(parts.join(':'))} catch {invalid('Invalid event payload.')}
    const props={state:result.state}
    const output=await run(plugins.resources,{source,props,service:{name,payload},mocks:args.mocks},call=>{
      if(call.kind==='ui') fail('unavailable','A service has no window.')
      if(call.name==='plugin.state.set') {
        const {key,value}=call.arguments
        result.stateWritten.push({key,value})
        result.state[key]=value
        return {}
      }
      const tool=call.name+':'+call.arguments?.tool
      if(Object.hasOwn(args.mocks??{},tool)) return args.mocks[tool]
      return plugins.host(props,call)
    })
    result.hostCalls.push(...output.hostCalls)
    result.events.push({name,handlers:output.service?.handlers??0})
    result.errors.push(...output.errors,...(output.service?.errors??[]))
  }
  return result
}
class Delivery {
  constructor(plugins) {
    this.plugins=plugins
    this.pending=new Map()
    this.focus=new Map()
    this.timers=new Set()
  }
  get busy() { return this.pending.size||this.timers.size }
  send(id,name,payload,context={}) {
    const {runtime}=this.plugins
    if(name==='app.focus') {
      const now=Date.now()
      const previous=this.focus.get(id)
      if(previous?.until>now) {
        if(!previous.timer) {
          previous.timer=setTimeout(()=>{
            this.timers.delete(previous.timer)
            this.focus.delete(id)
            this.send(id,name,payload,context)
          },previous.until-now)
          this.timers.add(previous.timer)
        }
        return
      }
      const cooldown=runtime.profile.test&&Number(context.environment?.PLAYHOUSE_E2E_PLUGIN_SERVICE_COOLDOWN_SECONDS)||20
      this.focus.set(id,{until:now+cooldown*1000})
    }
    const prior=this.pending.get(id)
    if(prior&&name==='plugin.timer'&&prior.timerRunning) {
      runtime.log('plugin.event.dropped',{target:id,reason:'previous-timer-running'})
      return
    }
    const next=Promise.resolve(prior).then(()=>this.plugins.handle(id,name,payload,context)).catch(error=>{
      runtime.log('plugin.service.failed',{pluginID:id,name,errors:error.message})
    }).finally(()=>{if(this.pending.get(id)===next) this.pending.delete(id)})
    next.timerRunning=name==='plugin.timer'||prior?.timerRunning
    this.pending.set(id,next)
    return next
  }
}
module.exports={Delivery,validate,report}

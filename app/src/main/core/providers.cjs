const {access,stat,realpath}=require('node:fs/promises')
const {join,delimiter,sep}=require('node:path')
const {execFile}=require('node:child_process')
const {fail,invalid}=require('./errors.cjs')
const products={
  claude:{productName:'Claude Code',installCommand:'curl -fsSL https://claude.ai/install.sh | bash'},
  codex:{productName:'Codex CLI',installCommand:'curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh'},
  opencode:{productName:'OpenCode',installCommand:'curl -fsSL https://opencode.ai/v2/install | bash'}
}
async function status(runtime,args,provider) {
  const paths=runtime.profile.test?[args['__'+provider+'Executable']]:
    require('./executables.cjs').candidates(provider)
  for(const file of paths) {
    if(!file||file==='none') continue
    try {
      await access(file,1)
      if((await stat(file)).isFile()) return {provider,...products[provider],isInstalled:true}
    } catch {}
  }
  return {provider,...products[provider],isInstalled:false}
}
async function install(runtime,args) {
  const provider=args.provider
  if(!Object.hasOwn(products,provider)) invalid('Unknown provider.')
  const before=await status(runtime,args,provider)
  if(before.isInstalled) return before
  const fixture=runtime.profile.test
  let file='/bin/bash',params=['-o','pipefail','-c',before.installCommand]
  if(fixture) {
    file=await realpath(args.__providerInstaller??'').catch(()=>null)
    if(!file?.startsWith(await realpath(runtime.profile.request.dataDirectory)+sep)) fail('operation_failed','Installer unavailable.')
    params=[provider]
  }
  runtime.log('provider.install.started',{provider,fixture:String(fixture)})
  try {
    await require('node:util').promisify(execFile)(file,params,{timeout:300000})
    const after=await status(runtime,args,provider)
    if(!after.isInstalled) fail('operation_failed',before.productName+" wasn't found after installation.")
    runtime.log('provider.install.succeeded',{provider})
    return after
  } catch(error) {
    runtime.log('provider.install.failed',{provider})
    if(!Number.isInteger(error.code)) throw error
    fail('operation_failed','Installing '+before.productName+' failed (exit '+error.code+'). '+(error.stderr||error.stdout||'').slice(-2000))
  }
}
module.exports={products,install,list:(runtime,args)=>Promise.all(Object.keys(products).map(provider=>status(runtime,args,provider)))}

// Read the active provider's bundled commands only. Listing capabilities must
// never launch a different provider behind the user's back.
module.exports.capabilities=async function(runtime,args,environment) {
  const {requireTask,record}=require('./tasks.cjs')
  const task=record(runtime.store.get('standalone_chats',args.taskID)??requireTask(runtime.store,args.taskID))
  const options=!runtime.store.get('standalone_chats',args.taskID) ? args : {...args,taskID:undefined}
  const skills=require('./skills.cjs')
  const mcp=require('./mcp.cjs')
  const available=await module.exports.list(runtime,args)
  const includeBundled=task.conversationProvider==='claude' && available.some(p=>p.provider==='claude'&&p.isInstalled)
  const [catalog,{index}]=await Promise.all([
    skills.dispatch(runtime,'skills.list',{...options,includeBundled},environment).catch(()=>skills.catalog(runtime,options)),
    mcp.load(runtime,options)
  ])
  return available.map(({provider,isInstalled})=>({
    provider,isAvailable:isInstalled,supportsGoals:provider!=='opencode',
    skills:skills.flatten(catalog).filter(s=>s.enabled&&!s.conflict&&s.providers.includes(provider)).map(s=>s.name),
    mcpServers:mcp.flatten(index).filter(s=>s.enabled&&!s.conflict&&
      (s.nativeProviders.includes(provider)||s.sharedWith.includes(provider))).map(s=>s.name)
  }))
}

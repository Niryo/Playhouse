const fs = require('node:fs')
const path = require('node:path')
const { Worker, MessageChannel } = require('node:worker_threads')
const { createHash, randomUUID } = require('node:crypto')
const { invalid, fail } = require('./errors.cjs')

const commands = [
  ['mcp', 'Mention an MCP server, manage it, or sign in to it', 'server.rack', true],
  ['plan', 'Turn on plan mode', 'list.bullet.clipboard'],
  ['goal', 'Turn on goal mode', 'scope'],
  ['skill', 'Mention a skill or open its editor', 'sparkles', true],
  ['login', 'Sign in to an agent', 'person.crop.circle', true],
  ['plugin', 'Create a plugin or manage yours', 'puzzlepiece.extension', true]
].map(([name, detail, icon, list]) => ({ name, detail, icon, list: !!list }))
const builtins = [
  ['changes', 'Changes', 'plusminus', 'conversationSidebar', 'inline'],
  ['pull-request-mode', 'Pull request mode', 'arrow.triangle.branch', 'taskItem', 'inline'],
  ['pull-requests', 'Pull requests', 'arrow.triangle.pull', 'taskItem', 'inline'],
  ['agents-info', 'Agents info', 'gauge.with.dots.needle.33percent', 'mainSidebarBottom', 'section'],
  ['scheduled-tasks', 'Scheduled Tasks', 'clock', 'mainSidebar', 'popover'],
  ['built-in-commands', 'Built-in Commands', 'command', 'composerActions', 'headless', commands]
].map(([id, name, icon, placement, presentation, commands]) => ({
  id, name, icon, placement, presentation, commands, builtIn: true, version: 1, valid: true, errors: []
}))

function engine(directory, host, live = false) {
  const { port1, port2 } = new MessageChannel()
  const worker = new Worker(path.join(__dirname, 'script-engine.cjs'), {
    workerData: { directory, live, port: host && port2 }, transferList: [port2],
    resourceLimits: { maxOldGenerationSizeMb: 128 }
  })
  const controller = new AbortController()
  worker.once('exit', () => { controller.abort(); port1.close() })
  if (host) port1.on('message', async ({ call, wake }) => {
    try { port1.postMessage({ ok: true, result: await host({ ...call, signal: controller.signal }) }) }
    catch (error) { port1.postMessage({ ok: false, error: { code: error.code ?? 'operation_failed', message: error.message } }) }
    Atomics.store(wake, 0, 1)
    Atomics.notify(wake, 0)
  })
  return worker
}

function run(directory, input, host, seconds) {
  return new Promise((resolve, reject) => {
    const worker = engine(directory, host)
    const timer = setTimeout(() => { worker.terminate(); reject(Error(seconds?"Plugin didn't finish within "+seconds+" seconds.":'Plugin timed out.')) }, seconds?seconds*1000:host ? 610000 : 8000)
    worker.once('message', result => { resolve(result); worker.terminate() })
    worker.once('error', reject)
    worker.once('exit', () => { clearTimeout(timer); reject(Error('Script engine exited.')) })
    worker.postMessage(input)
  })
}

function source(file) {
  const stat = fs.lstatSync(file)
  if (!stat.isFile() || stat.size > 5_000_000) invalid('Expected a plugin file smaller than 5 MB.')
  return fs.readFileSync(file, 'utf8')
}

const conversationPlacements = new Set(['composerActions','conversationSidebar','conversationToolbar'])

// Render validation runs before the surface has a real task or window.
function validationProps(plugin, appearance) {
  const props = {plugin, state:{}, app:{appearance}}
  if (plugin.placement === 'mainSidebar' && plugin.presentation === 'page') props.chat = {visible:false}
  const conversation = conversationPlacements.has(plugin.placement)
  if (conversation || plugin.placement === 'taskItem') {
    props.task = {id:'00000000-0000-0000-0000-000000000000',title:'Sample task',status:'In Progress',
      provider:'claude',isStandaloneChat:false,scheduleSourceTaskID:null}
    props.repositories = [{repositoryPath:'/tmp/sample-repository',worktreePath:'/tmp/sample-worktree',branch:'sample-branch',pullRequest:null}]
    props.contextFolders = []
    props.pastPullRequests = []
  }
  if (conversation) {
    props.workspace = {revision:0,openDiff:null}
    props.sidebar = {collapsed:false}
  }
  if (plugin.placement === 'composerActions') {
    props.composer = {draft:'Sample draft',selection:{location:0,length:6,text:'Sample'}}
  }
  return props
}

class Plugins {
  constructor(runtime) {
    this.runtime = runtime
    this.delivery=new (require('./plugin-services.cjs').Delivery)(this)
    this.surfaces = new Map()
    runtime.events.on('domain', event => this.deliver(event))
    runtime.events.on('usage', () => this.refreshSidebar('mainSidebarBottom'))
    this.directory = path.join(runtime.profile.request.dataDirectory, 'plugins')
    this.stateFile = path.join(this.directory, '.registry.json')
    this.resources = fs.existsSync(path.join(__dirname, '../../PluginRuntime')) ?
      path.resolve(__dirname, '../../PluginRuntime') : path.resolve(__dirname, '../Resources/PluginRuntime')
  }

  state() {
    return fs.existsSync(this.stateFile) ? JSON.parse(source(this.stateFile)) : { revision: 0, disabled: [], state: {}, enabled: false }
  }

  save(state) {
    fs.mkdirSync(this.directory, { recursive: true, mode: 0o700 })
    const file = this.stateFile + randomUUID()
    fs.writeFileSync(file, JSON.stringify(state), { flag: 'wx', mode: 0o600 })
    fs.renameSync(file, this.stateFile)
    this.runtime.events.emit('change', { plugins: true })
  }

  async read(id, validate = true, folder = path.join(this.directory, id)) {
    const errors = []
    const plugin = { id, name: id, icon: 'puzzlepiece.extension', version: 0, placement: 'composerActions', presentation: 'popover',
      folder, builtIn: false, errors }
    try {
      if (!fs.lstatSync(folder).isDirectory()) invalid('Invalid plugin folder.')
      const file = path.join(folder, 'plugin.json')
      if (!fs.existsSync(file)) throw Error('plugin.json is missing')
      const manifest = JSON.parse(source(file))
      if (manifest.id !== id) errors.push('Plugin id does not match its folder.')
      if (builtins.some(item => item.id === id)) errors.push(id + " is a built-in plugin's id.")
      for (const key of ['name','icon','version','placement','presentation','width','height','commands','events','mcpTools']) {
        if (manifest[key] != null) plugin[key] = manifest[key]
      }
      if (!['composerActions','conversationSidebar','taskItem','mainSidebar','mainSidebarBottom','taskSidebar','composer','conversationToolbar'].includes(plugin.placement)) errors.push('Unknown placement "' + plugin.placement + '"')
      if (!['popover','section','page','inline','headless','panel','sidebar','modal','sidePanel'].includes(plugin.presentation)) errors.push('Unknown presentation "' + plugin.presentation + '"')
      if (plugin.presentation === 'inline' && !['conversationSidebar','taskItem'].includes(plugin.placement)) errors.push('Inline is available only in the conversation sidebar and task items.')
      if (plugin.placement === 'mainSidebarBottom' && plugin.presentation !== 'section') errors.push('The Main sidebar bottom is always a collapsible section; its presentation must be "section".')
      if (plugin.presentation === 'section' && plugin.placement !== 'mainSidebarBottom') errors.push('Sections are available only at the Main sidebar bottom.')
      const entry = manifest.entry ?? 'index.js'
      if (typeof entry !== 'string' || !/^[\w.-]+\.js$/.test(entry)) invalid('Invalid entry.')
      plugin.entryPath = path.join(folder, entry)
      if (!fs.existsSync(plugin.entryPath)) throw Error(entry + ' is missing')
      const script = source(plugin.entryPath)
      plugin.sourceSignature = createHash('sha256').update(script).digest('hex').slice(0, 16)
      require('./plugin-services.cjs').validate(plugin,errors)
      if (plugin.presentation==='headless') {
        if(plugin.placement!=='composerActions') errors.push('For headless plugins its placement must be "composerActions".')
        if(!plugin.events?.length&&!plugin.commands?.length) errors.push('A headless plugin needs at least one command or an event in "events".')
      }
      if (!errors.length && validate) {
        const output=await run(this.resources,{source:script,props:validationProps(plugin,this.runtime.settings.get().appearance)})
        errors.push(...output.errors)
        for(const entry of plugin.commands??[]) {
          if(!/^[a-z0-9][a-z0-9-]{0,63}$/.test(entry.name)) errors.push('Invalid command name.')
          if(commands.some(c=>c.name===entry.name)) errors.push('/'+entry.name+' is a built-in command.')
          if(!output.names?.includes(entry.name)) errors.push('The plugin never calls Playhouse.commands.register("'+entry.name+'").')
        }
      }
    } catch (error) { errors.push(error.message) }
    plugin.valid = !errors.length
    return plugin
  }

  validateUI(props,name,args,context={}) {
    if(context.service) fail('unavailable','A service has no window.')
    const placement = props.plugin?.placement
    const board = ['taskItem','mainSidebar','mainSidebarBottom'].includes(placement)
    const conversation = conversationPlacements.has(placement)
    if (['moveTask','alert'].includes(name) && placement !== 'taskItem') fail('unavailable','This operation needs the task card.')
    if (['refreshWorkspace','openDiff'].includes(name) && (!conversation || !props.workspace)) fail('unavailable','This operation requires a task workspace.')
    if (['openSkills','editPlugin'].includes(name) && !conversation) fail('unavailable','This operation needs a conversation.')
    if (name === 'confirm' && !board && placement !== 'composerActions') fail('unavailable','Confirmation needs the board or composer.')
    if (['newTask','openLoginItems'].includes(name) && !board) fail('unavailable','This operation needs the board.')
    if (name === 'newTask' && args?.schedule != null && !['once','recurring'].includes(args.schedule)) invalid('Expected "once", "recurring" or null.')
    if (name === 'openURL' && !/^https?:\/\/[^/\s]+/i.test(args?.url)) invalid('Use an HTTP or HTTPS URL.')
    if (['showChat','hideChat','toggleChat'].includes(name)) {
      if (!props.chat) fail('unavailable','Chat requires a sidebar page.')
      if (args?.taskID != null) require('./tasks.cjs').requireTask(this.runtime.store,require('./errors.cjs').uuid(args.taskID))
    }
    if (name.startsWith('composer.') && !conversation) {
      fail('unavailable', 'This plugin has no composer.')
    }
    return null
  }

  async host(props, { kind, name, arguments: args, signal }, context={}) {
    if(kind==='bridge'&&['agent.run','mcp.call'].includes(name)) {
      if(!props.plugin?.id||!context.live) fail('unavailable','Provider calls require a running plugin.')
      const values={...args,pluginID:props.plugin.id}
      for(const key of Object.keys(values)) if(key.startsWith('__')) delete values[key]
      for(const [key,value] of Object.entries(context.args??{})) if(key.startsWith('__')) values[key]=value
      return this.runtime.dispatch({command:name,arguments:values,environment:context.environment??{}})
    }
    if (kind === 'net' && name === 'fetch') return require('./plugin-host.cjs').request(args, signal)
    if (kind === 'bridge' && name === 'shell.run') {
      return require('./plugin-host.cjs').shell(this.runtime, { ...args, pluginID: props.plugin?.id }, signal)
    }
    if (kind === 'bridge' && name === 'plugin.state.set' && props.plugin?.id) {
      return this.dispatch(name, { ...args, pluginID: args.pluginID??props.plugin.id },null,null,context)
    }
    if (kind === 'ui') return this.validateUI(props,name,args,context)
    if (kind !== 'bridge' || !['task.changes.list','task.create','task.list', 'task.get', 'task.rename', 'board.list'].includes(name)) {
      invalid('Unsupported plugin operation.')
    }
    return this.runtime.dispatch({ command: name, arguments: args ?? {}, environment: {} })
  }

  async command(plugin,task,command,hostCalls,confirm) {
    const props={plugin,state:plugin.state,task}
    const output=await run(this.resources,{source:source(plugin.entryPath),props,command},call=>{
      hostCalls.push({kind:call.kind,name:call.name,arguments:call.arguments})
      if(call.kind==='ui'&&call.name==='confirm') return confirm(call.arguments)
      return this.host(props,call)
    })
    if(!output.command?.ok) fail('script_error',output.command?.value?.message??output.errors[0]??'Command failed.')
    return output.command.value??{}
  }

  async broadcast(name,payload,context={}) {
    const folders = await fs.promises.readdir(this.directory,{ withFileTypes:true }).catch(() => [])
    for (const entry of folders) {
      if (entry.isDirectory() && !entry.name.startsWith('.')) this.notify(entry.name,name,payload,context)
    }
  }

  notify(id,name,payload,context) {
    return this.delivery.send(id,name,payload,context)
  }
  async handle(id,name,payload,context) {
    const state = this.state()
    if (state.disabled.includes(id)) return
    const plugin = await this.read(id, false)
    if (!plugin.valid || !plugin.events?.includes(name)) return
    const props = { plugin, state: state.state[id] ?? {} }
    const timeout=this.runtime.profile.test&&Number(context.environment?.PLAYHOUSE_E2E_PLUGIN_SERVICE_TIMEOUT_SECONDS)||120
    const output = await run(this.resources, { source: source(plugin.entryPath), props, service: { name, payload } },
      call => this.host(props, call,{...context,live:true,service:id,depth:(context.depth??0)+1}),timeout)
    if(!output.errors.length&&!output.service?.errors?.length) this.runtime.log('plugin.service.handled',{pluginID:id,name})
    for (const error of [...output.errors, ...(output.service?.errors ?? [])]) {
      this.runtime.log('plugin.service.failed', { pluginID: id, error })
    }
  }

  sidebar(placement) {
    if (placement === 'mainSidebar') {
      const sql = 'SELECT * FROM board_tasks WHERE scheduleKindRawValue IS NOT NULL ORDER BY scheduledAt NULLS LAST'
      const tasks = this.runtime.store.db.prepare(sql).all().map(row => require('./tasks.cjs').record(row,false))
      return { schedules: { tasks, needsLoginItemsApproval:false } }
    }
    if (placement !== 'mainSidebarBottom') return {}
    const runningTasks = {claude:0,codex:0,opencode:0}
    const sql = "SELECT conversationProviderRawValue AS provider,count(*) AS n FROM board_tasks WHERE statusRawValue='In Progress' GROUP BY provider"
    for (const row of this.runtime.store.db.prepare(sql).all()) runningTasks[row.provider]=row.n
    return { agents:{ runningTasks,usage:require('./usage.cjs').report(this.runtime) } }
  }

  refreshSidebar(placement) {
    let next
    for (const worker of this.surfaces.values()) {
      if (worker.context.plugin?.placement !== placement) continue
      next ??= this.sidebar(placement)
      worker.refresh(next)
    }
  }

  deliver({name,payload}) {
    if (name === 'app.launched') {
      if (this.launched) return
      this.launched = true
    }
    if (name.startsWith('task.') && this.surfaces.size && !this.refreshPending) {
      this.refreshPending = true
      setImmediate(() => {
        this.refreshPending = false
        if (!this.runtime.store.db.isOpen) return
        this.refreshSidebar('mainSidebar')
        this.refreshSidebar('mainSidebarBottom')
      })
    }
    for (const worker of this.surfaces.values()) {
      const props = worker.context
      if (!props.plugin) continue
      if (name === 'plugin.stateChanged') {
        if (props.plugin.id !== payload.pluginID) continue
        worker.refresh({ state: this.state().state[payload.pluginID] ?? {} })
      }
      if (name === 'task.pullRequestMerged' && !props.task) continue
      if (name.startsWith('task.') && props.task) {
        if (props.task.id !== payload.taskID) continue
        if (payload.status) worker.refresh({task:{...props.task,status:payload.status,title:payload.title ?? props.task.title}})
      }
      // The renderer sends app.focus only to surfaces visible in its window.
      if (['app.launched','task.statusChanged','task.pullRequestMerged','plugin.stateChanged'].includes(name))
        worker.postMessage({op:'emit',name,payload})
    }
  }

  async subscribe(input, event, signal, host) {
    const id = input.surfaceID
    if (!id || this.surfaces.has(id)) invalid('Invalid surface id.')
    const worker = engine(this.resources, host, true)
    worker.context = input.props
    worker.overrides = input.overrides ?? {}
    worker.refresh = changes => {
      const overrides = {...changes}
      for (const [key,value] of Object.entries(worker.overrides)) {
        overrides[key] = {...(changes[key] ?? input.props[key]),...value}
      }
      if (require('node:util').isDeepStrictEqual({...input.props,...overrides},input.props)) return
      Object.assign(input.props,overrides)
      worker.postMessage({op:'update',overrides})
    }
    this.surfaces.set(id, worker)
    const error = errors => event('plugin_surface_tree', { tree: null, errors, commit: null })
    worker.on('message', message => {
      if (message.type === 'plugin_surface_host_call') {
        try {
          this.validateUI(input.props,message.payload.name,message.payload.arguments)
        } catch (cause) {
          worker.postMessage({op:'answer',callID:message.payload.callID,ok:false,error:{code:cause.code,message:cause.message}})
          return
        }
      }
      if (message.type) event(message.type, message.payload)
      else error(message.errors)
    })
    worker.on('error', cause => error([cause.message]))
    event('plugin_surface_started', { surfaceID: id })
    worker.postMessage(input)
    if (this.launched && input.props.plugin) worker.postMessage({op:'emit',name:'app.launched',payload:{}})
    await new Promise(resolve => {
      signal.addEventListener('abort', () => worker.terminate(), { once: true })
      worker.once('exit', resolve)
      if (signal.aborted) worker.terminate()
    })
    this.surfaces.delete(id)
    return {}
  }

  async dispatch(command, args, event, signal,context={}) {
    const state = this.state()
    const id = args.pluginID
    if (id != null && (!/^[a-zA-Z0-9][\w.-]*$/.test(id) || id in Object.prototype)) invalid('Invalid plugin id.')
    const builtin = builtins.find(plugin => plugin.id === id)
    if (command.startsWith('plugin.state.') && !builtin && (!id || !fs.existsSync(path.join(this.directory,id)))) fail('not_found','Plugin not found.')
    const current = state.state[id] ?? {}
    const bump = () => { state.revision++; this.save(state) }
    const record = plugin => ({ ...plugin, enabled: !state.disabled.includes(plugin.id), state: state.state[plugin.id] ?? {} })
    if (command.startsWith('plugin.surface.') && command !== 'plugin.surface.subscribe') {
      const worker = this.surfaces.get(args.surfaceID)
      if (!worker) fail('not_found', 'Unknown plugin surface.')
      if (command === 'plugin.surface.update') {
        worker.overrides = args.overrides ?? worker.overrides
        worker.refresh({})
        return {}
      }
      worker.postMessage({ ...args, op: command.split('.').at(-1) })
      return {}
    }
    switch (command) {
      case 'plugin.service': return require('./plugin-services.cjs').report(this,args,source(args.file),run)
      case 'plugin.services': {
        const {plugins}=await this.dispatch('plugin.list',{})
        return {services:plugins.filter(p=>p.enabled&&p.valid&&p.events?.length).map(p=>({pluginID:p.id,events:p.events}))}
      }
      case 'plugin.mode':
        if (args.enabled != null) { state.enabled = !!args.enabled; this.save(state) }
        return { enabled: state.enabled, ...(args.includeRevision ? { revision: state.revision } : {}) }
      case 'plugin.state.set':
        if (!id || !args.key?.trim() || args.key in Object.prototype) invalid('Invalid plugin state key.')
        if (args.value == null) delete current[args.key]
        else current[args.key] = args.value
        state.state[id] = current
        bump()
        if (id === 'pull-request-mode') require('./pr-mode.cjs').schedule(this.runtime,args.key,'mode')
        this.runtime.monitors.publish('plugin.stateChanged', { pluginID: id, key: args.key, value: args.value })
        if(context.service!==id&&!(context.depth>=8)) this.notify(id, 'plugin.stateChanged', { pluginID: id, key: args.key, value: args.value },context)
          .catch(error => this.runtime.log('plugin.service.failed', { pluginID: id, error: error.message }))
        return { pluginID: id, state: current, revision: state.revision }
      case 'plugin.state.get': return { pluginID: id, state: current, enabled: !state.disabled.includes(id) }
      case 'plugin.refresh': case 'plugin.list': {
        if (command === 'plugin.refresh') bump()
        const plugins = builtins.map(record)
        const folders = (fs.existsSync(this.directory) ? fs.readdirSync(this.directory, { withFileTypes: true }) : []).filter(d => d.isDirectory() && !d.name.startsWith('.'))
        for (const folder of folders.map(d => d.name).sort()) plugins.push(record(await this.read(folder, !state.disabled.includes(folder))))
        return { directory: this.directory, revision: state.revision, plugins }
      }
      case 'plugin.edit': case 'plugin.author': case 'plugin.sessions': case 'plugin.save':
      case 'plugin.restore': case 'plugin.discard': case 'plugin.versions': case 'plugin.delete':
        if (builtin) invalid('Cannot change a built-in plugin.')
        return require('./plugin-editor.cjs').edit(this, command, args, deleted => {
          const latest = this.state()
          if (deleted) { delete latest.state[id]; latest.disabled=latest.disabled.filter(key=>key!==id) }
          latest.revision++
          this.save(latest)
          return latest.revision
        })
      case 'plugin.surface.subscribe': case 'plugin.render': {
        const catalog = path.join(this.resources, 'catalog')
        const input = { ...args, props: {} }
        if (args.page) {
          if (!/^[A-Za-z]+$/.test(args.page)) invalid('Invalid catalog page.')
          const file = path.join(catalog, args.page + '.js')
          if (!fs.existsSync(file)) invalid('Unknown catalog page.')
          input.source = source(file)
          for (const name of fs.readdirSync(catalog)) {
            if (/^sample-.*\.json$/.test(name)) Object.assign(input.props, JSON.parse(source(path.join(catalog, name))))
          }
        } else if (args.file) input.source = source(args.file)
        else {
          if (!id || builtin) invalid('Expected an installed plugin.')
          const folder = args.draft ? path.join(this.directory, '.drafts', 'plugins', id) : path.join(this.directory, id)
          if (!fs.existsSync(folder)) fail('not_found', 'Plugin not found.')
          const plugin = record(await this.read(id, false, folder))
          if (!plugin.enabled) fail('unavailable','Plugin is disabled.')
          if (!plugin.valid) invalid(plugin.errors.join(' '))
          const { name, version, placement, presentation } = plugin
          input.props = { plugin: { id, name, version, placement, presentation }, state: current, app: { appearance: 'dark' } }
          Object.assign(input.props,this.sidebar(placement))
          if (placement === 'mainSidebar' && presentation === 'page') input.props.chat = { visible:false }
          if (!placement.startsWith('mainSidebar') && args.taskID) {
            if (conversationPlacements.has(placement)) input.props.workspace = {revision:0}
            input.props.sidebar = {collapsed:false}
            const { record, requireTask } = require('./tasks.cjs')
            const chat = this.runtime.store.get('standalone_chats', args.taskID)
            const task = record(chat ?? requireTask(this.runtime.store, args.taskID))
            input.props.task = { id: task.id, title: task.title, status: task.status, provider: task.conversationProvider,
              isStandaloneChat: !!chat, scheduleSourceTaskID: task.scheduleSourceTaskID ?? null }
            input.props.contextFolders = task.contextFolders
            input.props.pastPullRequests = task.pastPullRequests ?? []
            input.props.repositories = task.repositoryWorktrees.map(tree => ({ ...tree, pullRequest: tree.pullRequest ?? null }))
          }
          input.source = source(plugin.entryPath)
        }
        if (args.props) {
          try { Object.assign(input.props, JSON.parse(args.props)) } catch { invalid('Invalid plugin props.') }
        }
        for (const [key,value] of Object.entries(args.overrides ?? {}))
          input.props[key] = {...input.props[key],...value}
        const host = call => this.host(input.props, call,{...context,live:command==='plugin.surface.subscribe'})
        if (command === 'plugin.surface.subscribe') return this.subscribe(input, event, signal, host)
        const rendered = await run(this.resources, input, host)
        if (rendered.invalid) invalid(rendered.invalid)
        return rendered
      }
    }
    if (!id) invalid('A plugin id is required.')
    const folder = path.join(this.directory, id)
    if (!builtin && !fs.existsSync(folder)) fail('not_found', 'Plugin not found.')
    if (['plugin.enable', 'plugin.disable'].includes(command)) {
      state.disabled = state.disabled.filter(key => key !== id)
      if (command === 'plugin.disable') state.disabled.push(id)
      bump()
      return { pluginID: id, enabled: command === 'plugin.enable', revision: state.revision }
    }
    invalid('Unknown plugin operation.')
  }
}
module.exports = { Plugins }

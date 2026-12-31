const { readFileSync } = require('node:fs')
const { commands } = require('./catalog.cjs')

function image(path) {
  if (require('node:fs').statSync(path).size > 10000000) throw Error('Each image must be smaller than 10 MB.')
  const data = readFileSync(path)
  const mime = data.subarray(0, 8).toString('hex') === '89504e470d0a1a0a' ? 'png'
    : data.subarray(0, 3).toString('hex') === 'ffd8ff' ? 'jpeg' : null
  if (!mime) throw Error('Images must be PNG or JPEG files.')
  return 'data:image/' + mime + ';base64,' + data.toString('base64')
}

function keyed(values = []) {
  return new Map(values.map(value => {
    const i = value.indexOf('=')
    if (i < 1) throw Error('Use <repository-path>=<value> for branch options.')
    if (i === value.length - 1) throw Error("Branch options can't be empty.")
    return [value.slice(0, i), value.slice(i + 1)]
  }))
}

function parse(argv) {
  const entries = commands.filter(entry => entry.matches(argv))
  if (!entries.length) {
    const group = argv[0]
    if (!commands.some(entry => entry.group === group)) throw Error("Unknown command group '" + group + "'. Run `playhouse help` to see every command.")
    throw Error("Unknown command '" + argv.slice(0, 3).join(' ') + "'. Run `playhouse help " + group + "` to see the " + group + " commands.")
  }
  const entry = entries[0]
  const path = argv.slice(0, entry.words.length).join('.').replace(/\.show$/, '.get')
  const tail = argv.slice(entry.words.length)
  const usage = () => { throw Error('Use: playhouse ' + entry.usage) }
  const take = () => {
    if (!tail.length || tail[0].startsWith('--')) usage()
    return tail.shift()
  }
  const result = (args = {}, command = path) => {
    if (tail.length) usage()
    return { command, arguments: args }
  }
  // Repeated values are retained until the command selects first, last or all.
  function flags(switches = [], extra = []) {
    const allowed = new Set([...entries.flatMap(e => e.args.match(/--[a-z0-9-]+/g) ?? []), ...extra])
    const values = Object.create(null)
    const args = {}
    while (tail.length) {
      const flag = tail.shift()
      if (!allowed.has(flag)) throw Error('Unexpected argument ' + flag + '. Use: playhouse ' + entry.usage)
      const name = flag.slice(2).replace(/-([a-z])/g, (_, c) => c.toUpperCase())
      const toggle = switches.includes(name)
      if (toggle && name in values) usage()
      if (!toggle && (!tail.length || tail[0].startsWith('--'))) throw Error('Expected a value after ' + flag + '.')
      const value = toggle ? true : tail.shift()
      ;(values[name] ??= []).push(value)
      args[name] = value
    }
    const requireFlags = (...names) => {
      for (const name of names) if (!values[name]) usage()
      return args
    }
    return { args, values, requireFlags }
  }

  if (entry.group === 'epic' || entry.group === 'label') {
    const id = ['list', 'create'].includes(argv[1]) ? {} : { [entry.group + 'ID']: take() }
    const { args, values, requireFlags } = flags(['all', 'deleteTasks'])
    if (path === 'epic.list') return result({ includeDone: !!args.all })
    if (path === 'epic.delete') return result({ ...id, deleteTasks: !!args.deleteTasks })
    if (['create', 'rename'].includes(argv[1])) requireFlags(entry.group === 'epic' ? 'title' : 'name')
    if (['add', 'remove'].includes(argv[1])) requireFlags('task')
    if (argv[1] === 'create' || values.task) {
      args.taskIDs = values.task ?? []
      delete args.task
    }
    return result({ ...id, ...args })
  }

  switch (path) {
    case 'status': case 'board.list': case 'version': return result()
    case 'archive.search': return result({ query: take(), ...flags().args })
    case 'task.list': return result(flags(['active']).args)
    case 'task.new': return result(flags().args)
    case 'task.import-conversation': return result({ path: flags().requireFlags('file').file })
    case 'task.create': {
      const { values: v, requireFlags } = flags()
      requireFlags('title', 'prompt')
      const branch = keyed(v.branch), from = keyed(v.branchFrom), target = keyed(v.mergeTarget)
      return result({
        title: v.title[0], prompt: v.prompt[0], roots: v.root ?? [],
        repositories: (v.repo ?? []).map(repositoryPath => ({
          repositoryPath, branch: branch.get(repositoryPath) ?? null,
          branchFrom: from.get(repositoryPath) ?? null, mergeTarget: target.get(repositoryPath) ?? null
        })),
        ...(v.provider && { provider: v.provider[0] }),
        ...(v.prMode && { pullRequestMode: v.prMode.at(-1) })
      })
    }
    case 'task.dependency.start-ready': return result()
  }

  if (entry.group === 'task') {
    const taskID = take()
    const send = (args, command) => result({ taskID, ...args }, command)
    switch (path) {
      case 'task.move': {
        const status = take()
        const { args } = flags(['allowUnmerged', 'discardChanges', 'skipMergeCheck'])
        return send({ status, allowUnmergedPullRequests: !!args.allowUnmerged,
          allowDiscardingUncommittedChanges: !!args.discardChanges, skipMergeVerification: !!args.skipMergeCheck })
      }
      case 'task.dependency.add': case 'task.dependency.remove': {
        const f = flags()
        f.requireFlags('on')
        return send({ dependencyIDs: f.values.on })
      }
      case 'task.dependency.choices': return send({ search: flags().args.search ?? '' })
      case 'task.delete': return send({ ifEmpty: !!flags(['ifEmpty']).args.ifEmpty })
      case 'task.delete-check': return send({}, 'task.delete.requires-confirmation')
      case 'task.rename': return send(flags().requireFlags('title'))
      case 'task.title': return send(flags().requireFlags('prompt'), 'task.title.generate')
      case 'task.raw-input-text': return send(flags().requireFlags('item'))
      case 'task.draft-title': return send({}, 'task.draft.title')
      case 'task.prompt': case 'task.draft': {
        const f = flags([], ['--image'])
        const { text, status, submitted, ifDraftRevision, writeRevision } = f.requireFlags('text')
        const args = { prompt: text }
        if (f.values.image || path === 'task.draft') args.images = (f.values.image ?? []).map(image)
        if (status !== undefined) args.status = status
        if (submitted !== undefined && !['true', 'false'].includes(submitted)) usage()
        if (submitted === 'true') {
          if (status !== 'In Progress' || !text.trim()) usage()
          args.submitted = true
        }
        if (ifDraftRevision !== undefined) args.draftRevision = ifDraftRevision
        if (writeRevision !== undefined) args.writeRevision = writeRevision
        return send(args, path + '.save')
      }
      case 'task.comments': {
        if (tail[0] === 'list') { take(); return send({}, path + '.list') }
        if (tail[0] === 'edit') {
          take()
          return send({ commentID: take(), ...flags().requireFlags('text') }, path + '.edit')
        }
        const { json, append } = flags(['append']).requireFlags('json')
        return send({ comments: json, append: !!append }, path + '.save')
      }
      case 'task.roots.get': return send()
      case 'task.roots.set': return send({ roots: flags().values.root ?? [] })
      case 'task.changes.diff': return send(flags().requireFlags('repository', 'path', 'group'))
      case 'task.changes.mark-viewed': case 'task.changes.mark-unviewed':
        return send(flags().requireFlags('repository', 'path'))
      case 'task.progress.publish': return send(flags().requireFlags('type'))
      case 'task.progress.custom': return send(flags().requireFlags('label'))
      case 'task.todo.add': {
        const f = flags()
        f.requireFlags('title')
        return send({ titles: f.values.title })
      }
      case 'task.todo.start': case 'task.todo.complete': case 'task.todo.cancel': case 'task.todo.unset':
        return send({ todoID: take() })
      case 'task.outcome': return send({ outcome: take(), ...flags().args })
      case 'task.repository.add-batch': case 'task.repository.replace': case 'task.repository.select': {
        const f = flags()
        f.requireFlags('repo')
        return send({ repositoryPaths: f.values.repo })
      }
      case 'task.repository.add': case 'task.repository.add-worktree': {
        const { repo, existingBranch, ...args } = flags().requireFlags('repo')
        if (existingBranch !== undefined) {
          if ('branch' in args || 'branchFrom' in args) usage()
          args.branch = existingBranch
          args.existingBranch = true
        }
        return send({ repositoryPath: repo, ...args })
      }
      case 'task.repository.edit': case 'task.repository.remove': case 'task.repository.renew':
      case 'task.repository.resolve': case 'task.pr.link': {
        const f = flags(['allWorktrees'])
        const { repo, worktree, ...args } = f.args
        if (args.allWorktrees && (!repo || worktree !== undefined || 'worktreeBranch' in args)) usage()
        if (path === 'task.pr.link') f.requireFlags('url')
        else if (!repo && !worktree) usage()
        if (repo) args.repositoryPath = repo
        if (worktree) args.worktreePath = worktree
        if (path === 'task.repository.edit') {
          f.requireFlags('branch', 'branchFrom')
          args.mergeTarget ??= ''
        }
        return send(args)
      }
      case 'task.pr.mode':
        if (!tail.length) return send({}, path + '.get')
        if (take() !== 'set') usage()
        return send({ mode: take() }, path + '.set')
      case 'task.pr.create': return send({ ifNeeded: false, ...flags(['ifNeeded']).args })
      case 'task.pr.autopilot': return send({ merge: false, resetAttempts: false, ...flags(['merge', 'resetAttempts']).args })
      case 'task.pr.unlink': return send(flags().requireFlags('url'))
      case 'task.pr.resolve': return send({ action: take() })
      case 'task.pr.status': return send({ reviewThreads: false, shared: false, all: true, ...flags(['reviewThreads', 'shared']).args })
      default: return send(flags().args)
    }
  }

  if (entry.group === 'monitor') {
    const args = {}
    if (!['list', 'create', 'models'].includes(argv[1])) {
      args.monitorID = take()
      if (!uuid.test(args.monitorID)) throw Error('A monitor ID is required.')
    }
    switch (path) {
      case 'monitor.models': {
        const { provider, directory } = flags().requireFlags('provider')
        args.provider = provider
        if (directory) args.workingDirectory = directory
        break
      }
      case 'monitor.create': case 'monitor.edit': {
        const { config } = flags().requireFlags('config')
        const data = readFileSync(config === '-' ? 0 : config, 'utf8')
        try { args.configuration = JSON.parse(data) }
        catch { throw Error('The monitor configuration must contain valid JSON.') }
        break
      }
      case 'monitor.control':
        args.disposition = take()
        if (process.env.PLAYHOUSE_MONITOR_RUN_TOKEN) args.runToken = process.env.PLAYHOUSE_MONITOR_RUN_TOKEN
        break
      case 'monitor.notify': args.message = flags().requireFlags('message').message; break
      case 'monitor.mark-read':
        args.through = Number(flags().requireFlags('through').through)
        if (!Number.isSafeInteger(args.through) || args.through <= 0) usage()
    }
    return result(args)
  }

  switch (path) {
    case 'diagnostics.record': {
      const f = flags()
      const { event, action } = f.requireFlags('event')
      if (action && !uuid.test(action)) throw Error('Action must be a UUID.')
      const fields = Object.fromEntries((f.values.field ?? []).map(pair => {
        const index = pair.indexOf('=')
        if (index < 0) usage()
        return [pair.slice(0, index), pair.slice(index + 1)]
      }))
      return { ...result({ event, fields }), ...(action && { actionID: action.toUpperCase() }) }
    }
    case 'schedule.list': case 'schedule.agent': case 'chat.open': case 'chat.status':
    case 'chat.page.turns': case 'chat.bubble.list': return result()
    case 'schedule.tick': case 'chat.page.list': return result(flags().args)
    case 'schedule.clear': case 'schedule.pause': case 'schedule.resume': case 'schedule.run-now':
      return result({ taskID: take() })
    case 'schedule.set': {
      const taskID = take()
      const { args, values } = flags()
      if (('once' in args) === ('repeat' in args)) usage()
      if (!('prompt' in args) && ['image', 'mode', 'model'].some(k => k in args)) {
        throw Error('--image, --mode and --model need --prompt; without it, schedule set only moves an existing schedule.')
      }
      if ('once' in args) args.at = args.once
      delete args.once
      delete args.image
      return result({ taskID, kind: 'at' in args ? 'once' : 'recurring', images: (values.image ?? []).map(image), ...args })
    }
    case 'chat.page.search': return result({ query: take() })
    case 'chat.page.read': return result({ pageID: take() })
    case 'chat.page.new': return result(flags().requireFlags('title'))
    case 'chat.page.close-turn': {
      const chatID = take()
      const { continues, ...args } = flags().requireFlags('continues')
      if (!['true', 'false'].includes(continues)) usage()
      return result({ chatID, continues: continues === 'true', ...args })
    }
    case 'chat.bubble.close': return result({ bubbleID: take() })
    case 'chat.bubble.send': {
      const { values } = flags()
      return result({ contextPages: values.contextPage ?? [], message: values.message?.[0] ?? '', images: images(values.image) })
    }
    case 'conversation.runtime': case 'conversation.cpu-usage':
      return result({}, path.replace('cpu-usage', 'cpuUsage') + (flags(['watch']).args.watch ? '.subscribe' : ''))
  }

  if (entry.group === 'conversation') {
    const taskID = take()
    const send = (args, command) => result({ taskID, ...args }, command)
    switch (path) {
      case 'conversation.artifact.begin': {
        const { title, format, url } = flags().requireFlags('title', 'format')
        return send({ title, format, ...(url && { sourceURL: url }) })
      }
      case 'conversation.artifact.publish': return send({ artifactID: take() })
      case 'conversation.watch': return send(flags(['awaitHeldTurn', 'awaitNextTurn']).args, 'conversation.events.subscribe')
      case 'conversation.history': {
        const { args } = flags(['deferImages', 'deferToolCalls', 'includeTask', 'presentation'])
        if ('submittedAfter' in args && !('checkSubmission' in args)) throw Error('--submitted-after requires --check-submission.')
        return send(args)
      }
      case 'conversation.tool-calls':
        return send({ timelineOrder: false, offset: '0', ...flags(['timelineOrder']).requireFlags('turn', 'first', 'last') })
      case 'conversation.images': {
        const f = flags()
        f.requireFlags('message')
        return send({ messages: f.values.message })
      }
      case 'conversation.present-image': {
        const { image, caption = '' } = flags().requireFlags('image')
        if (!image) usage()
        return send({ images: images([image]), caption })
      }
      case 'conversation.models': {
        if (!tail.length) return send()
        const { cached, ...args } = flags(['cached']).requireFlags('cached')
        return send(args, path + '.cached')
      }
      case 'conversation.model': case 'conversation.effort': case 'conversation.context-mode': case 'conversation.provider': {
        if (!tail.length) return send({}, path + '.get')
        const action = take()
        if (action === 'capabilities' && argv[1] === 'provider') return send({}, path + '.capabilities')
        if (action !== 'set') usage()
        const key = { model: 'modelID', 'context-mode': 'mode' }[argv[1]] ?? argv[1]
        const args = { [key]: take() }
        if (key === 'provider') args.remembersDefault = !flags(['keepDefault']).args.keepDefault
        return send(args, path + '.set')
      }
      case 'conversation.suggestion': {
        if (!tail.length) return send()
        const action = tail.shift()
        if (!['--edit', '--send', '--recover', '--dismiss'].includes(action)) usage()
        const args = {}
        if (action === '--edit') {
          args.replaceDraft = tail[0] === '--replace-draft'
          if (args.replaceDraft) tail.shift()
        }
        return send(args, path + '.' + action.slice(2))
      }
      case 'conversation.read': {
        const { args, values } = flags(['includeTools'])
        for (const key of ['at', 'kinds']) {
          const list = (values[key] ?? []).flatMap(value => value.split(',')).map(s => s.trim()).filter(Boolean)
          if (list.length) args[key] = list
          else delete args[key]
        }
        return send(args)
      }
      case 'conversation.stop': return send(tail.length ? { confirmationID: flags().requireFlags('confirmBackgroundWork').confirmBackgroundWork } : {})
      case 'conversation.goal': {
        const action = take()
        const { text } = flags().args
        if (!['get', 'set', 'pause', 'resume', 'clear'].includes(action)) usage()
        return send({ action, ...(text !== undefined && { objective: text }) })
      }
      case 'conversation.queue': case 'conversation.steer': case 'conversation.send': {
        const { values, args } = flags(['newPage', 'deferImages'])
        const payload = { message: args.message ?? '', images: images(values.image) }
        if (path === 'conversation.send') {
          payload.mode = args.mode ?? 'default'
          payload.answers = answers(values.answer)
          if (values.contextPage) payload.contextPages = values.contextPage
          for (const key of ['model', 'newPage', 'deferImages']) if (key in args) payload[key] = args[key]
          if ('submitDraft' in args) payload.composerSubmission = { text: args.submitDraft }
          if ('draftRevision' in args) {
            if (!payload.composerSubmission || !args.draftRevision.trim() || !Number.isFinite(+args.draftRevision)) usage()
            payload.composerSubmission.draftRevision = +args.draftRevision
          }
        }
        return send(payload)
      }
      case 'conversation.subagent-history':
        return send({ activity: JSON.parse(flags().requireFlags('activity').activity) }, 'conversation.subagent_history')
      case 'conversation.answered-async': return send({}, 'conversation.answered_async')
      case 'conversation.queue-list': return send({}, 'conversation.queue.list')
      case 'conversation.queue-retry': case 'conversation.queue-steer': case 'conversation.queue-remove':
        return send({ messageID: take() }, path.replace('-', '.'))
      case 'conversation.queue-edit': return send({ messageID: take(), ...flags().requireFlags('message') }, 'conversation.queue.edit')
      case 'conversation.repair-user-input':
        return send({ sourceTaskID: flags().requireFlags('fromTask').fromTask }, 'conversation.repair_user_input')
      case 'conversation.answer-async': {
        const itemID = take()
        const { values, args } = flags()
        return send({ itemID, answers: values.answer ?? [], ...(args.mode && { mode: args.mode }) }, 'conversation.answer_async')
      }
      case 'conversation.answer-user-input': {
        const requestID = take()
        const f = flags()
        f.requireFlags('answer')
        return send({ requestID, answers: answers(f.values.answer) }, 'conversation.answer_user_input')
      }
      case 'conversation.side-chat': {
        const { sideChat, ...args } = flags().requireFlags('message')
        if ((sideChat !== undefined) === ('selection' in args) || ('source' in args && !('selection' in args))) usage()
        if (sideChat !== undefined) args.sideChatID = sideChat
        return send(args, 'conversation.side_chat')
      }
      case 'conversation.side-chats': return send({}, 'conversation.side_chats.list')
      case 'conversation.side-chat-close': return send({ sideChatID: take() }, 'conversation.side_chat.close')
      default: return send()
    }
  }

  switch (path) {
    case 'workspace.repos.list': return result({}, 'workspace.repositories.list')
    case 'workspace.suggest': return result(flags().requireFlags('parent'))
    case 'plugin.mode': {
      const { on, off } = flags(['on', 'off']).args
      if (on && off) usage()
      return result(on || off ? { enabled: !!on } : {})
    }
    case 'plugin.state': {
      const { id, key, value } = flags().requireFlags('id')
      if (key === undefined && value === undefined) return result({ pluginID: id }, path + '.get')
      if (!key || value === undefined) usage()
      return result({ pluginID: id, key, value: JSON.parse(value) }, path + '.set')
    }
    case 'plugin.event': return result({ name: take(), payload: JSON.parse(flags().args.payload ?? '{}') })
    case 'plugin.restore': {
      const { id, version } = flags().requireFlags('id', 'version')
      return result({ pluginID: id, version: integer(version) })
    }
    case 'plugin.author': return result(flags().requireFlags('placement'))
    case 'plugin.delete': case 'plugin.enable': case 'plugin.disable': case 'plugin.edit':
    case 'plugin.save': case 'plugin.discard': case 'plugin.versions':
      return result({ pluginID: flags().requireFlags('id').id })
    case 'plugin.render': case 'plugin.service': {
      const { values, args } = flags()
      if (['file', 'plugin', 'page'].filter(key => key in args).length !== 1) usage()
      if (args.task && !args.plugin || path === 'plugin.service' && !values.event) usage()
      const payload = {}
      if (args.file) payload.file = resolve(args.file)
      if (args.plugin) payload.pluginID = args.plugin
      if (args.task) payload.taskID = args.task
      if (args.page) payload.page = args.page
      if (args.props) payload.props = args.props
      if (values.event) payload.events = values.event
      if (values.mock) payload.mocks = pairs(values.mock, JSON.parse)
      if ('advance' in args) {
        if (!Number.isFinite(+args.advance) || +args.advance < 0) usage()
        payload.advance = +args.advance
      }
      return result(payload)
    }
    case 'agent.cancel': {
      const { plugin, run } = flags().requireFlags('plugin', 'run')
      return result({ pluginID: plugin, runID: run })
    }
    case 'agent.run': case 'agent.runs': case 'shell.run': case 'mcp.call': {
      const f = flags()
      if (path === 'agent.run') f.requireFlags('prompt', 'plugin')
      if (path === 'shell.run') f.requireFlags('command')
      if (path === 'mcp.call') f.requireFlags('tool')
      const { plugin, arg, allowedTool, ...args } = f.args
      if (plugin) args.pluginID = plugin
      if (args.cwd) args.cwd = resolve(args.cwd.replace(/^~(?=\/|$)/, require('node:os').homedir()))
      if (f.values.arg) args.args = f.values.arg
      if (f.values.allowedTool) args.allowedTools = f.values.allowedTool
      if (f.values.env) args.env = pairs(f.values.env)
      for (const key of ['jsonSchema', 'context']) if (key in args) args[key] = JSON.parse(args[key])
      if ('arguments' in args) args.arguments = objectJSON(args.arguments, '--arguments')
      if ('timeout' in args) {
        if (!Number.isFinite(+args.timeout) || +args.timeout <= 0) usage()
        args.timeout = +args.timeout
      }
      return result(args)
    }
    case 'usage.get': {
      const { watch, refresh } = flags(['watch', 'refresh']).args
      if (watch && refresh) usage()
      return watch ? result({}, 'usage.subscribe') : result({ refresh: !!refresh })
    }
    case 'providers.install': case 'usage.login': case 'usage.switch-account':
    case 'settings.set-default-provider': return result({ provider: take() })
    case 'settings.set-appearance': return result({ appearance: take() })
    case 'settings.set-cpu-usage-color-max': case 'settings.set-token-usage-color-max':
      return result({ max: integer(take()) })
    case 'settings.set-status-sounds': case 'settings.set-prompt-suggestions': {
      const value = take()
      if (!['on', 'off'].includes(value)) usage()
      return result({ enabled: value === 'on' })
    }
    case 'settings.set-auto-compaction': {
      if (!tail.length) usage()
      const { args } = flags()
      if ('enabled' in args) {
        if (!['true', 'false'].includes(args.enabled)) usage()
        args.enabled = args.enabled === 'true'
      }
      if ('idleMinutes' in args) args.idleMinutes = integer(args.idleMinutes)
      if ('minimum' in args) args.minimumTokens = integer(args.minimum)
      delete args.minimum
      return result(args)
    }
    case 'settings.set-prompt': {
      const prompt = take()
      const { text, file } = flags().args
      if ((text === undefined) === (file === undefined)) usage()
      return result({ prompt, text: text ?? readFileSync(file, 'utf8') })
    }
    case 'settings.reset-prompt': return result({ prompt: take() })
    case 'settings.set-parent': return result({ path: take() })
    case 'settings.set-last-repositories': return result({ repositories: flags().values.repo ?? [] })
    case 'update.verify-bundle': {
      const f = flags()
      f.requireFlags('bundle')
      return result(f.args)
    }
    case 'update.check': {
      const { automatic, atLaunch } = flags().args
      if (automatic === 'true' && atLaunch === 'true') usage()
      return result({ kind: atLaunch === 'true' ? 'launch' : automatic === 'true' ? 'automatic' : 'manual' })
    }
    case 'update.install': return result({ whenIdle: flags().args.whenIdle === 'true' })
  }

  if (['skills', 'rules', 'mcp'].includes(entry.group)) {
    const key = { skills: 'skill', rules: 'rule', mcp: 'server' }[entry.group]
    const op = argv[1]
    const extra = entry.group === 'mcp' && op === 'update' ? ['--env', '--arg', '--header']
      : entry.group === 'skills' ? ['--include-bundled'] : []
    const f = flags([], extra)
    const { values: v, args: a, requireFlags } = f
    const data = {}
    if ('task' in a) data.taskID = a.task
    if ('root' in a) data.root = a.root
    if ('includeBundled' in a) data.includeBundled = a.includeBundled === 'true'
    if (['fix', 'bridge'].includes(op)) requireFlags('task')
    if (['get', 'move', 'update', 'enable', 'disable', 'link', 'unlink'].includes(op)) {
      data[key + 'ID'] = requireFlags(key)[key]
    }
    if (['delete', 'fix'].includes(op)) {
      requireFlags(key)
      data[key + 'IDs'] = v[key]
    }
    if (['enable', 'disable'].includes(op)) return result({ ...data, enabled: op === 'enable' }, entry.group + '.enable')
    if (op === 'create' || op === 'move') data.scope = requireFlags('scope').scope
    if (op === 'create' && key !== 'rule') requireFlags('name')
    for (const name of ['name', 'description', 'body', 'message', 'provider']) if (name in a) data[name] = a[name]
    if (v.path) data.paths = v.path
    if (v.field) data.fields = pairs(v.field)
    if (path === 'rules.create') data.body ??= ''
    if (path === 'skills.create') data.description ??= ''
    if (op === 'update' && key !== 'server') {
      if ('content' in a) data.content = a.content
      else if ('contentFile' in a) data.content = readFileSync(a.contentFile, 'utf8')
      else if (!['description', 'body', 'fields'].some(name => name in data)) usage()
    }
    if (key === 'server' && ['create', 'update'].includes(op)) {
      if ('configJson' in a) data.config = objectJSON(a.configJson, '--config-json')
      else if ('url' in a) data.config = { transport: 'http', url: a.url, headers: pairs(v.header, s => s.trim(), ':') }
      else data.config = { transport: 'stdio', command: requireFlags('command').command,
        args: v.arg ?? [], env: pairs(v.env, s => s.trim()) }
    }
    if ('progress' in a) {
      if (!['true', 'false'].includes(a.progress)) usage()
      data.progress = a.progress === 'true'
    }
    if (op.startsWith('authenticate')) requireFlags('name', 'provider')
    return result(data, path.replace('authenticate-wait', 'authenticate.wait'))
  }
  if (['slash-commands', 'mentions'].includes(entry.group)) {
    const f = flags(['complete', 'confirm', 'status'], path === 'slash-commands.list' ? ['--status'] : [])
    const { task, status, ...args } = f.requireFlags('task')
    if (argv[1] === 'run') f.requireFlags('command')
    if (status) args.complete = true
    return result({ taskID: task, ...args }, path.replace('slash-commands', 'slash'))
  }
  if (entry.args === '') return result()
  usage()
}

const { resolve } = require('node:path')
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

function objectJSON(text, flag) {
  try {
    const value = JSON.parse(text)
    if (value && !Array.isArray(value) && typeof value === 'object') return value
  } catch {}
  throw Error(flag + ' must be a JSON object.')
}

function integer(value) {
  if (!/^[+-]?\d+$/.test(value) || !Number.isSafeInteger(+value)) throw Error('Expected an integer.')
  return +value
}

function images(paths = []) {
  return paths.map(image)
}

function pairs(entries = [], convert = s => s, separator = '=') {
  return Object.fromEntries(entries.map(entry => {
    const split = entry.indexOf(separator)
    if (split < 1) throw Error('Expected a name and value separated by ' + separator)
    return [entry.slice(0, split).trim(), convert(entry.slice(split + 1))]
  }))
}

function answers(entries = []) {
  const result = Object.create(null)
  for (const pair of entries) {
    const index = pair.indexOf('=')
    if (index < 1) throw Error('Use --answer <question-id>=<answer>.')
    const answer = pair.slice(index + 1)
    if (!answer.trim()) throw Error("Question answers can't be blank.")
    const key = pair.slice(0, index)
    ;(result[key] ??= []).push(answer)
  }
  return result
}

module.exports = { parse }

const { uuid, invalid, fail } = require('./errors.cjs')
const { record, requireTask } = require('./tasks.cjs')

function catalogKey(provider) { return 'conversation.models.' + provider }

function version(id) {
  const gpt = /^gpt-(\d+(?:\.\d+)*)(-.*)?$/.exec(id)
  if (gpt) return { family: 'gpt' + (gpt[2] ?? ''), numbers: gpt[1].split('.').map(Number) }
  const claude = /^(?:claude-)?(opus|sonnet|haiku)(?:-(\d+)(?:-(\d{1,3}))?)?(?:-\d{8})?$/.exec(id)
  if (claude) return { family: claude[1], numbers: [+claude[2] || 0, +claude[3] || 0] }
  return { family: id, numbers: [] }
}

function newer(candidate, selected) {
  const a = version(candidate), b = version(selected)
  if (a.family !== b.family) return false
  for (let i = 0; i < Math.max(a.numbers.length, b.numbers.length); i++) {
    const diff = (a.numbers[i] ?? 0) - (b.numbers[i] ?? 0)
    if (diff) return diff > 0
  }
  return false
}

function latest(models) {
  const families = new Map()
  for (const model of models) {
    const { family } = version(model.id)
    const old = families.get(family)
    if (!old || newer(model.id, old.id)) families.set(family, { ...model, isDefault: model.isDefault || !!old?.isDefault })
    else if (model.isDefault) old.isDefault = true
  }
  return [...families.values()]
}

function claudeModels(models) {
  return latest(models.filter(model => model.value !== 'default' &&
    (model.resolvedModel || !['opus','sonnet','haiku'].includes(model.value))).map(model => {
    const id = model.resolvedModel || model.value
    return { id, name: model.displayName || id, isDefault: version(id).family === 'sonnet' }
  }))
}

async function discover(runtime, provider, args, environment, root, commands=false) {
  const task = { conversationProvider: provider, contextFolders: root ? [root] : [], repositoryWorktrees: [] }
  const config = require('./turns.cjs').configuration(runtime.profile, task, args, environment)
  config.metadata = true
  const turn = {}
  const timeout = setTimeout(() => turn.cancel?.(), 55000)
  try {
    if (provider === 'claude') {
      const metadata = await require('./claude.cjs').claude(turn, config)
      return commands ? metadata.commands : claudeModels(metadata.models)
    }
    if (provider === 'codex') {
      const data = await require('./codex.cjs').codex(turn, config)
      return data.filter(model => !model.hidden).map(model => ({
        id: model.id, name: model.displayName || model.id, isDefault: !!model.isDefault,
        supportedEfforts: model.supportedReasoningEfforts?.map(value => value.reasoningEffort ?? value)
      }))
    }
    return await require('./opencode.cjs').models(config)
  } finally { clearTimeout(timeout) }
}

async function models(runtime, command, args, environment) {
  const { store, settings } = runtime
  let provider = args.provider, root = args.workingDirectory
  if (args.taskID) {
    const id = uuid(args.taskID)
    const task = record(store.get('standalone_chats', id) ?? requireTask(store, id))
    provider ??= task.conversationProvider
    root = task.contextFolders[0] ?? task.workspaceRoots[0]
  }
  if (!['claude','codex','opencode'].includes(provider)) invalid('Unknown provider.')
  const key = catalogKey(provider)
  if (command.endsWith('.cached')) return { models: settings.read([key])[key] ?? [] }
  if (root && !require('node:fs').statSync(root, { throwIfNoEntry: false })?.isDirectory()) fail('operation_failed', 'Workspace unavailable.')
  runtime.catalogs ??= new Map()
  if (!runtime.catalogs.has(provider)) {
    const pending = discover(runtime, provider, args, environment, root).then(data => {
      const models = latest(data)
      if (models.length) settings.save({ [key]: models })
      return { models }
    }).finally(() => runtime.catalogs.delete(provider))
    runtime.catalogs.set(provider, pending)
  }
  const result = await runtime.catalogs.get(provider)
  runtime.log('conversation.models.read.succeeded',{taskID:args.taskID,provider})
  return command === 'monitor.models' ? result.models : result
}
module.exports = { models, catalogKey, newer, discover }

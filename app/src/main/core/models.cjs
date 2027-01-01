const { uuid, invalid, fail } = require('./errors.cjs')
const { record, requireTask } = require('./tasks.cjs')

function catalogKey(provider) { return 'conversation.models.' + provider }

// Keep OpenCode routes and variant suffixes in the key. Dates rank snapshots
// in the menu only, never advance a persisted pin at the same release.
function version(id, provider) {
  const split = id.lastIndexOf('/') + 1
  const route = id.slice(0, split)
  const name = id.slice(split)
  const date = /-(\d{4}-?\d{2}-?\d{2})$/.exec(name)
  const base = date ? name.slice(0, date.index) : name
  const gpt = /^gpt-(\d+(?:\.\d+)*)(-.*)?$/.exec(base)
  const canonical = provider === 'claude' && !base.startsWith('claude-') ? 'claude-' + base : base
  const claude = /^claude-([a-z][a-z\d]*(?:-[a-z][a-z\d]*)*)-(\d+(?:[.-]\d+)*)(.*)$/.exec(canonical)
  const legacy = /^claude-(\d+(?:[.-]\d+)*)-([a-z][\w-]*)$/.exec(base)
  const alias = /^(?:claude-)?([a-z]+)$/.exec(base)
  let family, release
  if (gpt) [family, release] = ['gpt' + (gpt[2] ?? ''), gpt[1]]
  else if (claude) [family, release] = ['claude-' + claude[1] + claude[3], claude[2]]
  else if (legacy) [family, release] = ['claude-' + legacy[2], legacy[1]]
  else if (alias && provider === 'claude') family = 'claude-' + alias[1]
  else return { family: id, numbers: [] }
  return { family: route + family, numbers: release?.split(/[.-]/).map(Number) ?? [],
    snapshot: date ? Number(date[1].replaceAll('-', '')) : Infinity }
}

function compareRelease(a, b) {
  for (let i = 0; i < Math.max(a.numbers.length, b.numbers.length); i++) {
    const diff = (a.numbers[i] ?? 0) - (b.numbers[i] ?? 0)
    if (diff) return diff
  }
  return 0
}

function newer(candidate, selected, provider) {
  const a = version(candidate, provider), b = version(selected, provider)
  return a.family === b.family && compareRelease(a, b) > 0
}

function latest(models, provider) {
  const families = new Map()
  for (const model of models) {
    const current = version(model.id, provider)
    const old = families.get(current.family)
    const order = old ? compareRelease(current, old.version) : 1
    if (order > 0 || (order === 0 && current.snapshot > old.version.snapshot)) {
      families.set(current.family, { version: current, model: { ...model, isDefault: model.isDefault || !!old?.model.isDefault } })
    } else if (model.isDefault) old.model.isDefault = true
  }
  return [...families.values()].map(entry => entry.model)
}

function claudeModels(models) {
  const choices = []
  let fallback
  for (const model of models) {
    const id = model.resolvedModel || model.value
    if (!id || id === 'default' || /^[a-z]+$/.test(id)) continue
    const choice = { id, name: model.displayName || id, isDefault: version(id, 'claude').family === 'claude-sonnet' }
    if (model.value === 'default') fallback = { ...choice, name: id }
    else choices.push(choice)
  }
  // Default can be the only advertisement of a release. Prefer a named
  // entry when both resolve to it, retaining Playhouse's Sonnet default.
  if (fallback) choices.push(fallback)
  return choices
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
  // Keep the stored catalog provider-authored. Recheck access per caller,
  // including cached reads and callers sharing an in-flight discovery.
  const visible = models => provider === 'claude'
    ? require('./opus-access.cjs').compatible(models, runtime.profile, args, environment) : models
  if (command.endsWith('.cached')) return { models: await visible(latest(settings.read([key])[key] ?? [], provider)) }
  if (root && !require('node:fs').statSync(root, { throwIfNoEntry: false })?.isDirectory()) fail('operation_failed', 'Workspace unavailable.')
  runtime.catalogs ??= new Map()
  if (!runtime.catalogs.has(provider)) {
    const pending = discover(runtime, provider, args, environment, root).then(data => {
      const models = latest(data, provider)
      if (models.length) settings.save({ [key]: models })
      return { models }
    }).finally(() => runtime.catalogs.delete(provider))
    runtime.catalogs.set(provider, pending)
  }
  const result = await runtime.catalogs.get(provider)
  runtime.log('conversation.models.read.succeeded',{taskID:args.taskID,provider})
  const choices = await visible(result.models)
  return command === 'monitor.models' ? choices : { models: choices }
}
module.exports = { models, catalogKey, newer, latest, discover }

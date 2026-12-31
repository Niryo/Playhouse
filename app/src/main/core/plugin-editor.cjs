const fs = require('node:fs')
const { join, dirname } = require('node:path')
const { randomUUID, createHash } = require('node:crypto')
const { invalid, fail } = require('./errors.cjs')
const { record } = require('./tasks.cjs')
const { seconds } = require('./store.cjs')

function directory(path) {
  fs.mkdirSync(path, { recursive: true, mode: 0o700 })
  if (!fs.lstatSync(path).isDirectory()) invalid('Expected a plugin directory.')
}

function digest(path) {
  const stat = fs.lstatSync(path)
  const hash = createHash('sha256')
  if (stat.isDirectory()) {
    for (const name of fs.readdirSync(path).sort()) hash.update(JSON.stringify([name, digest(join(path, name))]))
  } else if (stat.isFile()) hash.update(fs.readFileSync(path))
  else invalid('Plugin folders cannot contain links or special files.')
  return hash.digest('hex')
}

function replaceDraft(source, target) {
  digest(source)
  const stage = target + '.' + randomUUID()
  const backup = stage + '.old'
  try {
    fs.cpSync(source, stage, { recursive: true })
    if (fs.existsSync(target)) fs.renameSync(target, backup)
    try { fs.renameSync(stage, target) }
    catch (error) {
      if (fs.existsSync(backup)) fs.renameSync(backup, target)
      throw error
    }
    fs.rmSync(backup, { recursive: true, force: true })
  } finally { fs.rmSync(stage, { recursive: true, force: true }) }
}

function sessions(store) {
  return store.db.prepare('SELECT * FROM standalone_chats WHERE authoredPluginID IS NOT NULL ORDER BY createdAt').all().map(row => record(row))
}

async function edit(library, command, args, bump) {
  const { store, settings } = library.runtime
  const root = library.directory
  if (command === 'plugin.sessions') {
    const entries = sessions(store)
    for (const task of entries) {
      const folder = join(root, '.drafts', 'plugins', task.authoredPluginID)
      if (!fs.existsSync(folder)) continue
      const plugin = await library.read(task.authoredPluginID, false, folder)
      if (plugin.valid) Object.assign(task, { title: plugin.name, pluginPlacement: plugin.placement })
    }
    return { sessions: entries }
  }
  const author = command === 'plugin.author'
  const id = author ? randomUUID().toLowerCase() : args.pluginID
  if (!id) invalid('Missing plugin id.')
  const installed = join(root, id)
  const parent = join(root, '.drafts', 'plugins')
  const draft = join(parent, id)
  const versions = join(root, '.versions', id)
  const existing = sessions(store).find(task => task.authoredPluginID === id)
  const saved = fs.existsSync(installed)
  if (!saved && !existing && !author) fail('not_found', 'Plugin not found.')
  const titles = { mainSidebarBottom:'Main sidebar bottom', mainSidebar: 'Main sidebar', conversationSidebar: 'Conversation sidebar',
    conversationToolbar: 'Conversation sidebar toolbar', composerActions: 'Chat input actions' }
  if (author) {
    if (!Object.hasOwn(titles, args.placement)) invalid('Unknown placement.')
    if ((args.name == null) !== (args.presentation == null)) invalid('Choose both a name and a presentation.')
    if (args.name != null && !args.name.trim()) invalid('Expected a plugin name.')
    if (args.placement === 'mainSidebarBottom' && args.presentation && args.presentation !== 'section') invalid('The Main sidebar bottom is always a collapsible section.')
    if (args.presentation === 'section' && args.placement !== 'mainSidebarBottom') invalid('Sections are available only at the Main sidebar bottom.')
    if (args.presentation === 'inline' && !['conversationSidebar','taskItem'].includes(args.placement)) invalid('Inline is available only in the conversation sidebar and task items.')
    if (args.presentation && !['popover','section','inline','panel','modal'].includes(args.presentation)) invalid('Invalid presentation.')
  }
  for (const folder of [root, dirname(parent), parent]) directory(folder)
  if (command === 'plugin.edit' || author) {
    if (existing) return { task: existing }
    const plugin = saved ? await library.read(id, false) : args
    const opened = sessions(store).find(task => task.authoredPluginID === id)
    if (opened) return { task: opened }
    if (saved && !fs.existsSync(draft)) replaceDraft(installed, draft)
    const row = { id: randomUUID().toUpperCase(), title: plugin.name || titles[plugin.placement] || 'New plugin', createdAt: seconds(),
      statusRawValue: 'Backlog', authoredPluginID: id, pluginContextFolder: parent,
      pluginPlacement: plugin.placement, pluginAuthoringName: plugin.name ?? null,
      pluginAuthoringPresentation: plugin.presentation ?? null, lifecycleRevision: 0, hasUnsentDraft: 0,
      conversationProviderRawValue: (args.provider || settings.get().defaultProvider)==='opencode'?'codex':args.provider || settings.get().defaultProvider,
      totalInProgressSeconds: 0, conversationEffortRawValue: 'medium', totalInputTokens: 0, totalOutputTokens: 0,
      totalCacheReadTokens: 0, totalCacheCreationTokens: 0 }
    store.write(tx => tx.insert('standalone_chats', row))
    bump()
    return { task: record(row), prompt: '' }
  }
  for (const folder of [dirname(versions), versions]) {
    if (fs.existsSync(folder) && !fs.lstatSync(folder).isDirectory()) invalid('Invalid version folder.')
  }
  if (command === 'plugin.discard' || command === 'plugin.delete') {
    const deleted = !saved || command === 'plugin.delete'
    if (deleted) {
      const moved = []
      try {
        for (const path of [installed, draft, versions]) {
          if (!fs.existsSync(path)) continue
          const backup = join(dirname(path), '.deleted-' + randomUUID())
          fs.renameSync(path, backup)
          moved.push({ path, backup })
        }
        if (existing) store.write(tx => tx.remove('standalone_chats', existing.id))
      } catch (error) {
        for (const { path, backup } of moved.reverse()) fs.renameSync(backup, path)
        throw error
      }
      for (const { backup } of moved) fs.rmSync(backup, { recursive: true })
    } else replaceDraft(installed, draft)
    const revision = bump(deleted)
    if (command === 'plugin.delete') return { deleted: id, revision }
    return { discarded: id, deleted: deleted || undefined, revision }
  }
  const history = fs.existsSync(versions) ? fs.readdirSync(versions).filter(v => /^\d+$/.test(v)).map(Number).sort((a,b) => b-a) : []
  const changed = fs.existsSync(draft) && (!saved || digest(draft) !== digest(installed))
  if (command === 'plugin.versions') {
    const state = { versions: history, hasChanges: changed }
    if (args.__guiRuntime) {
      state.installed = saved
      if (fs.existsSync(draft)) {
        state.draft = await library.read(id, false, draft)
        state.draftSignature = digest(draft)
      }
    }
    return state
  }
  const restore = command === 'plugin.restore'
  if (restore && !history.includes(args.version)) fail('operation_failed', 'Version not found.')
  if (!restore && !changed) invalid('No draft changes to save.')
  const source = restore ? join(versions, String(args.version)) : draft
  const initial = fs.existsSync(draft) ? digest(draft) : null
  const installedHash = saved ? digest(installed) : null
  digest(source)
  const stage = fs.mkdtempSync(join(root, '.publish-'))
  try {
    fs.cpSync(source, stage, { recursive: true })
    const plugin = await library.read(id, true, stage)
    if (!plugin.valid) fail('operation_failed', plugin.errors.join(' '))
    const current = saved ? await library.read(id, false) : null
    const version = current?.version ?? 0
    if (!Number.isSafeInteger(version) || version < 0 || history.includes(version)) invalid('Invalid current version.')
    const file = join(stage, 'plugin.json')
    const manifest = JSON.parse(fs.readFileSync(file, 'utf8'))
    manifest.version = version + 1
    fs.writeFileSync(file, JSON.stringify(manifest, null, 2))
    const previous = join(versions, String(version))
    if (existing && store.get('standalone_chats', existing.id)?.authoredPluginID !== id) fail('operation_failed', 'Editor closed during save.')
    if (!restore && (!fs.existsSync(draft) || digest(draft) !== initial)) fail('operation_failed', 'Draft changed during save.')
    if (installedHash !== (fs.existsSync(installed) ? digest(installed) : null)) fail('operation_failed', 'Plugin changed during save.')
    if (saved) {
      directory(versions)
      fs.renameSync(installed, previous)
    }
    try { fs.renameSync(stage, installed) }
    catch (error) {
      if (saved) fs.renameSync(previous, installed)
      throw error
    }
    if (saved) {
      const oldFile = join(previous, 'plugin.json')
      try {
        const original = JSON.parse(fs.readFileSync(oldFile, 'utf8'))
        if (original.version == null) fs.writeFileSync(oldFile, JSON.stringify({ ...original, version }))
      } catch (error) {
        fs.renameSync(installed, stage)
        fs.renameSync(previous, installed)
        throw error
      }
    }
    let draftSyncFailed = false
    if (!restore || !changed) {
      try {
        if (initial === (fs.existsSync(draft) ? digest(draft) : null)) replaceDraft(installed, draft)
        else draftSyncFailed = true
      }
      catch { draftSyncFailed = true }
    }
    return { plugin: await library.read(id, false), draftSyncFailed, revision: bump() }
  } finally { fs.rmSync(stage, { recursive: true, force: true }) }
}
module.exports = { edit }

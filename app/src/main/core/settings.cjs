const { existsSync, statSync } = require('node:fs')
const { join, resolve } = require('node:path')
const { cpus } = require('node:os')
const native = process.platform==='darwin' ? require('./preferences.node') : filePreferences
function filePreferences(file, encoded) {
  const fs=require('node:fs')
  const {get,set,taskKeys}=JSON.parse(encoded)
  let values={}
  try { values=JSON.parse(fs.readFileSync(file,'utf8')) }
  catch (error) { if (error.code!=='ENOENT') throw error }
  if (taskKeys) return JSON.stringify({taskKeys:Object.keys(values).filter(key=>
    key.startsWith('conversationMode.')||key.startsWith('playhouse.codex.goal-generation.'))})
  if (get) return JSON.stringify(Object.fromEntries(get.map(key=>[key,values[key]])))
  for (const [key,value] of Object.entries(set)) {
    if(value===null) delete values[key]
    else values[key]=value
  }
  const temp=file+'.'+require('node:crypto').randomUUID()
  fs.writeFileSync(temp,JSON.stringify(values),{mode:0o600,flag:'wx'})
  fs.renameSync(temp,file)
  return '{}'
}
const prompts = require('./prompts.json')
const { invalid, fail } = require('./errors.cjs')

const keys = {
  defaultParentFolder: 'defaultWorkspaceParentFolderPath', defaultProvider: 'defaultConversationProvider',
  statusSounds: 'statusSoundsEnabled', promptSuggestions: 'promptSuggestionsEnabled',
  idleMinutes: 'autoCompactionIdleMinutes', minimumTokens: 'autoCompactionMinimumTokens', enabled: 'autoCompactionEnabled'
}
const names = ['appearance', 'lastSelectedRepositories', 'recentRepositories', 'tokenUsageColorMax', 'cpuUsageColorMax',
  'conversationContextMode', ...Object.keys(keys)]
const nativeKey = name => keys[name] ?? name
const colorMax = cpus().length * 100
const valid = (n, low, high) => Number.isInteger(n) && n >= low && n <= high

class Settings {
  constructor(profile, changed) {
    this.suite = process.platform==='darwin' ? profile.request.defaultsSuite ?? profile.bundleIdentifier :
      join(profile.request.dataDirectory,'preferences.json')
    if (!this.suite) throw Error('Missing application preference domain.')
    this.changed = changed
  }

  read(get) { return JSON.parse(native(this.suite, JSON.stringify({ get }))) }

  cleanDeleted(store) {
    const {taskKeys=[]}=JSON.parse(native(this.suite,JSON.stringify({taskKeys:true})))
    const removed={}
    for (const key of taskKeys) {
      const id=key.split('.').at(-1)
      if (/^[a-f0-9-]{36}$/i.test(id) && !store.get('board_tasks',id) && !store.get('standalone_chats',id)) removed[key]=null
    }
    if (Object.keys(removed).length) this.save(removed)
  }

  save(values) {
    const set = Object.fromEntries(Object.entries(values).map(([key, value]) => [nativeKey(key), value]))
    const current = this.read(Object.keys(set))
    if (Object.entries(set).every(([key,value])=>JSON.stringify(current[key] ?? null) === JSON.stringify(value))) return values
    native(this.suite, JSON.stringify({ set }))
    this.changed(values.appearance)
    return values
  }

  get() {
    const raw = this.read(names.map(nativeKey))
    const values = Object.fromEntries(names.map(key => [key, raw[nativeKey(key)]]))
    const defaultParentFolder = values.defaultParentFolder || null
    return {
      defaultParentFolder, defaultParentAvailable: !!defaultParentFolder && !!statSync(defaultParentFolder, { throwIfNoEntry: false })?.isDirectory(),
      appearance: values.appearance === 'light' ? 'light' : 'dark',
      defaultProvider: values.defaultProvider ?? 'codex',
      conversationContextMode: values.conversationContextMode ?? 'full',
      recentRepositories: values.recentRepositories ?? [], lastSelectedRepositories: values.lastSelectedRepositories ?? [],
      tokenUsageColorMax: values.tokenUsageColorMax > 0 ? values.tokenUsageColorMax : 20000000,
      cpuUsageColorMax: values.cpuUsageColorMax > 0 ? values.cpuUsageColorMax : colorMax,
      statusSounds: values.statusSounds ?? true, promptSuggestions: values.promptSuggestions ?? true,
      autoCompaction: {
        enabled: values.enabled ?? true, idleMinutes: valid(values.idleMinutes, 5, 55) ? values.idleMinutes : 50,
        minimumTokens: valid(values.minimumTokens, 10000, 1000000) ? values.minimumTokens : 150000
      }
    }
  }

  parent() {
    const settings = this.get()
    if (!settings.defaultParentAvailable) fail('settings_required',
      'Choose the folder Playhouse suggests repositories from (Settings › Suggestions from) before sending a conversation.')
    return settings.defaultParentFolder
  }

  prompt(id) {
    const prompt = prompts.find(p => p.id === id)
    if (!prompt) invalid('Unknown system prompt: ' + id)
    const key = 'systemPrompt.' + id
    const custom = this.read([key])[key]
    return { ...prompt, text: custom ?? prompt.defaultText, custom: custom != null }
  }

  select(paths) {
    const selected = [...new Set(paths.map(path => resolve(path)))]
    for (const path of selected) if (!existsSync(join(path, '.git'))) invalid('Workspace root is unavailable: ' + path)
    const recentRepositories = [...new Set([...selected, ...this.get().recentRepositories])].slice(0, 20)
    this.save({ lastSelectedRepositories: selected, recentRepositories })
    return { lastSelectedRepositories: selected }
  }

  dispatch(command, args) {
    switch (command) {
      case 'settings.get': return this.get()
      case 'settings.set-parent':
        return require('./repositories.cjs').directory(resolve(args.path))
          .then(defaultParentFolder => this.save({ defaultParentFolder }))
      case 'settings.clear-parent':
        this.save({ defaultParentFolder: '' })
        return { defaultParentFolder: null }
      case 'settings.set-last-repositories': return this.select(args.repositories)
      case 'settings.set-default-provider':
        if (!['codex', 'claude', 'opencode'].includes(args.provider)) invalid("Unknown conversation provider '" + args.provider + "'. Valid providers: codex, claude, opencode.")
        return this.save({ defaultProvider: args.provider })
      case 'settings.set-appearance':
        if (!['light', 'dark'].includes(args.appearance)) invalid("Appearance must be 'dark' or 'light'.")
        return this.save({ appearance: args.appearance })
      case 'settings.set-status-sounds': case 'settings.set-prompt-suggestions':
        if (typeof args.enabled !== 'boolean') invalid('Give enabled as true or false.')
        return this.save({ [command.endsWith('sounds') ? 'statusSounds' : 'promptSuggestions']: args.enabled })
      case 'settings.set-token-usage-color-max': case 'settings.set-cpu-usage-color-max': {
        const cpu = command.includes('cpu')
        if (!Number.isSafeInteger(args.max) || args.max <= 0) invalid('The ' + (cpu ? 'CPU' : 'token') + ' usage color maximum must be greater than zero.')
        return this.save({ [cpu ? 'cpuUsageColorMax' : 'tokenUsageColorMax']: args.max })
      }
      case 'settings.set-auto-compaction': {
        const { enabled, idleMinutes, minimumTokens } = args
        if (enabled == null && idleMinutes == null && minimumTokens == null) invalid('Give at least one of enabled, idleMinutes or minimumTokens.')
        if (enabled != null && typeof enabled !== 'boolean') invalid('Give enabled as true or false.')
        if (idleMinutes != null && !valid(idleMinutes, 5, 55)) invalid('The idle wait must be from 5 to 55 minutes, so it fires before the one-hour prompt cache expires.')
        if (minimumTokens != null && !valid(minimumTokens, 10000, 1000000)) invalid('The minimum context must be from 10,000 to 1,000,000 tokens.')
        this.save({ enabled, idleMinutes, minimumTokens })
        return { autoCompaction: this.get().autoCompaction }
      }
      case 'settings.prompts': return { prompts: prompts.map(p => this.prompt(p.id)) }
      case 'settings.reset-prompt': case 'settings.set-prompt': {
        const prompt = this.prompt(args.prompt)
        const text = command === 'settings.reset-prompt' ? prompt.defaultText : args.text?.trim()
        if (!text || [...text].length > 8000) invalid('A system prompt must contain 1 to 8,000 characters. Reset it to go back to the default.')
        this.save({ ['systemPrompt.' + prompt.id]: text === prompt.defaultText ? null : text })
        return this.prompt(prompt.id)
      }
      default: fail('unknown_command', 'Unknown settings command.')
    }
  }
}

module.exports = { Settings }

const { invalid, uuid, fail } = require('./errors.cjs')
const { requireTask, record } = require('./tasks.cjs')
const { seconds, decode, blob } = require('./store.cjs')
const { randomUUID } = require('node:crypto')

const defaults = { codex: 'gpt-6-luna', claude: 'sonnet', opencode: 'default' }

function selectedModel(settings, provider, row, store) {
  const key = 'conversation.model.selected.' + provider
  const { catalogKey, latest, newer: isNewer } = require('./models.cjs')
  const catalog = catalogKey(provider)
  const values = settings.read([key, catalog])
  if (values[key] === '') settings.save({ [key]: null })
  const remembered = decode(row?.conversationModelIDsData, {})
  const selected = remembered[provider] || values[key]
  const choices = latest(values[catalog] ?? [], provider)
  const newer = selected && choices.find(model => isNewer(model.id, selected, provider))
  if (selected && newer) {
    if (values[key] === selected) settings.save({ [key]: newer.id })
    if (store && remembered[provider] === selected) {
      const table = Object.hasOwn(row, 'workspaceRootPathsData') ? 'board_tasks' : 'standalone_chats'
      store.write(tx => tx.update(table, row.id, { conversationModelIDsData: blob({ ...remembered, [provider]: newer.id }) }))
    }
    return newer.id
  }
  return selected || choices.find(model => model.isDefault)?.id || defaults[provider]
}

// Shows where the chosen provider takes over: a divider after the last saved message.
function recordSwitch(transcript, id, provider, page) {
  if (!transcript.hasHistory(id)) return
  const state = transcript.state(id)
  const last = page.messages.at(-1)
  if (state.segments.at(-1)?.pendingBoundary) {
    state.segments.pop()
    page.providerBoundaries.pop()
  }
  if (last && last.provider !== provider) {
    const divider = {id:randomUUID(),provider,afterMessageID:last.id}
    page.providerBoundaries.push(divider)
    state.segments.push({ pendingBoundary:divider, id: randomUUID(), provider, startedAt: seconds(), codexTurnIDs: [], codexTurnModelIDs: {}, handoffDelivered: false })
  }
  transcript.save(id, state)
}

function select({ store, settings, transcript, turns }, command, args, page) {
  const id = uuid(args.taskID)
  const chat = store.get('standalone_chats', id)
  const table = chat ? 'standalone_chats' : 'board_tasks'
  const row = chat ?? requireTask(store, id)
  const task = record(row)
  const provider = task.conversationProvider
  const changes = {}
  switch (command) {
    case 'conversation.provider.get': return { provider, supportsGoals: provider !== 'opencode' }
    case 'conversation.provider.set': {
      if (!Object.hasOwn(defaults, args.provider)) invalid("Unknown conversation provider '" + args.provider + "'. Valid providers: codex, claude, opencode.")
      if (task.authoredPluginID && args.provider==='opencode') invalid("Plugin editors can't use OpenCode.")
      if (args.provider === provider) return task
      if (task.status === 'Done') invalid('Done tasks are closed. Create a new task to use another provider.')
      if (transcript.state(id).queuedMessages?.length) fail('invalid_transition','Resolve queued follow-ups before switching providers.')
      // The standalone chat can switch while it answers: the running turn keeps its provider, and
      // the choice applies to its parallel pages and its next turn.
      const switchesMidTurn = chat && !chat.parallelOfChatID && !chat.authoredPluginID
      if (turns.has(id) && !switchesMidTurn || transcript.state(id).pendingUserInputRequest) fail('invalid_transition', 'Wait for the current turn to finish before switching providers.')
      // Mid-turn the divider waits for the running turn's messages (turns.cjs records it then).
      if (!turns.has(id)) recordSwitch(transcript, id, args.provider, page)
      changes.conversationProviderRawValue = args.provider
      if (args.remembersDefault !== false) settings.save({ defaultProvider: args.provider })
      break
    }
    case 'conversation.model.get': {
      if (!decode(row.conversationModelIDsData,{})[provider]) {
        const history = transcript.db.prepare(`SELECT json_extract(payload,'$.modelID') AS model FROM conversation_messages
          WHERE task_id=? AND json_extract(payload,'$.role')='assistant' AND json_extract(payload,'$.provider')=?
          AND json_extract(payload,'$.modelID') IS NOT NULL ORDER BY seq DESC LIMIT 1`).get(id,provider)
        if (history?.model) return {modelID:history.model}
      }
      return { modelID: selectedModel(settings, provider, row, store) }
    }
    case 'conversation.model.set':
      if (typeof args.modelID !== 'string' || !/^[A-Za-z0-9._/:-]{1,100}$/.test(args.modelID)) invalid('Invalid model ID.')
      store.write(tx => tx.update(table, id, {
        conversationModelIDsData: blob({ ...decode(row.conversationModelIDsData, {}), [provider]: args.modelID })
      }))
      settings.save({ ['conversation.model.selected.' + provider]: args.modelID })
      return { modelID: args.modelID }
    case 'conversation.effort.get': return { effort: task.conversationEffort }
    case 'conversation.effort.set':
      if (!['low', 'medium', 'high', 'xhigh'].includes(args.effort)) invalid('Unknown reasoning effort.')
      changes.conversationEffortRawValue = args.effort
      break
    case 'conversation.context-mode.get': return { mode: task.conversationContextMode }
    case 'conversation.context-mode.set':
      if (chat) invalid('Chat already splits its context into pages.')
      if (!['full', 'optimized'].includes(args.mode)) invalid('Unknown context mode. Valid modes: full, optimized.')
      store.write(tx => {
        for (const name of ['board_tasks']) {
          for (const item of store.db.prepare('SELECT id FROM ' + name + ' WHERE conversationContextModeRawValue IS NOT ?').all(args.mode)) {
            tx.update(name, item.id, { conversationContextModeRawValue: args.mode })
          }
        }
      })
      settings.save({ conversationContextMode: args.mode })
      return record(store.get(table, id))
  }
  store.write(tx => tx.update(table, id, changes))
  return record({ ...row, ...changes })
}
module.exports = { select, selectedModel, recordSwitch }

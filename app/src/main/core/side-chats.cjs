const { randomUUID } = require('node:crypto')
const { uuid, invalid, fail } = require('./errors.cjs')
const { record, requireTask } = require('./tasks.cjs')
const { decode, blob } = require('./store.cjs')
const { selectedModel } = require('./selection.cjs')

async function dispatch(runtime, command, args, environment, event) {
  const id = uuid(args.taskID)
  const store = runtime.store
  const table = store.get('standalone_chats', id) ? 'standalone_chats' : 'board_tasks'
  const current = () => store.get(table, id) ?? requireTask(store, id)
  const row = current()
  const list = decode(row.sideChatsData)
  if (command === 'conversation.side_chats.list') return list
  const prior = list.find(item => item.id === args.sideChatID)
  if (args.sideChatID != null && !prior) fail('not_found', 'Unknown side chat.')
  if (command === 'conversation.side_chat.close') return { closed: !!prior }
  if (!args.message?.trim() || (!prior && !args.selection?.trim())) invalid('Select text and enter a message.')
  let source
  if (args.source !== undefined) {
    try { source = require('./comments.cjs').sourceRange(JSON.parse(args.source)) }
    catch { invalid('Invalid side chat selection.') }
  }
  const task = record(row)
  const provider = prior?.provider ?? task.conversationProvider
  const sourceID = prior?.threadID ?? { codex: task.codexThreadID, claude: task.claudeSessionID, opencode: task.openCodeSessionID }[provider]
  if (!sourceID) fail('invalid_transition', 'Start a conversation before opening a side chat.')
  const model = args.model ?? prior?.modelID ?? selectedModel(runtime.settings, provider, row, store)
  const effort = args.effort ?? prior?.effort ?? task.conversationEffort
  if (!/^[a-zA-Z0-9][\w./:-]*$/.test(model) || !['none','minimal','low','medium','high','xhigh','max'].includes(effort)) invalid('Invalid model or effort.')
  if (args.effort && provider === 'codex') {
    const { models } = await require('./models.cjs').models(runtime,'conversation.models',{ ...args,provider },environment)
    const supported = models.find(entry=>entry.id === model)?.supportedEfforts
    if (supported?.length && !supported.includes(effort)) invalid('Unsupported reasoning effort for this model.')
  }
  const sideChatID = prior?.id ?? randomUUID().toUpperCase()
  runtime.sideRequests ??= new Set()
  if (runtime.sideRequests.has(sideChatID)) fail('invalid_transition', 'This side chat is answering.')
  const config = require('./turns.cjs').configuration(runtime.profile, { ...task, conversationProvider: provider }, args, environment)
  if(provider==='claude' && !config.roots.length)
    config.cwd=await require('./turns.cjs').sessionFolder(runtime,id,sourceID,runtime.settings.parent()??config.cwd,prior?.cwd)
  config.sideChat = true
  config.session = prior?.threadID
  if (!prior) config.fork = sourceID
  config.cli = "'" + config.env.PLAYHOUSE_CLI_EXECUTABLE.replaceAll("'", "'\\''") + "'"
  config.instructions = `You are now in a Playhouse side chat, a read-only fork of task ${id}.
Discuss the selected text briefly. Never write files or modify the workspace.
Ignore previous reporting instructions and never run task progress, task outcome or task todo.
Use only the board commands listed by
${config.cli} help --for side-chat
Run one command per shell call. When asked to create a task, give it a self-contained prompt.`
  config.args = { ...args, message: prior ? args.message : '<selected-text>\n' + args.selection + '\n</selected-text>\n\n' + args.message }
  const turn = {
    id: undefined, items: [], model, effort, mode: 'default', provider,
    session(value) { this.threadID = value },
    delta(text) { event('text_delta', { text }) },
    assistant(text) { this.items.push({ role:'assistant', text }) },
    activity() {}, ask() { return Promise.reject(Error('Side chats cannot request input.')) }
  }
  const run = { codex: require('./codex.cjs').codex, claude: require('./claude.cjs').claude, opencode: require('./open-turn.cjs').run }[provider]
  if (!run) fail('operation_failed', 'Provider cannot fork this session.')
  runtime.sideRequests.add(sideChatID)
  try {
    await run(turn, config)
    const reply = turn.items.map(item => item.text).join('\n\n')
    if (!reply || !turn.threadID) fail('operation_failed', 'No side chat answer received.')
    const sideChat = {
      id: sideChatID, provider, source: prior?.source ?? source, selectedText: prior?.selectedText ?? args.selection,
      threadID: turn.threadID, modelID: model, effort,
      ...(provider==='claude' && !config.roots.length && {cwd:config.cwd}),
      messages: [...(prior?.messages ?? []), { isUser: true, text: args.message }, { isUser: false, text: reply }]
    }
    const chats = decode(current().sideChatsData)
    if (prior) chats[chats.findIndex(item => item.id === sideChatID)] = sideChat
    else chats.push(sideChat)
    store.write(tx => tx.update(table, id, { sideChatsData: blob(chats) }))
    return { taskID: id, provider, sideChatID, sideChat, reply }
  } finally { runtime.sideRequests.delete(sideChatID) }
}

module.exports = { dispatch }
